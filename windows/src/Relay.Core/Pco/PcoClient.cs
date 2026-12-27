using System.Collections.Concurrent;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core;

public sealed record PcoServiceType(string Id, string Name, string Folder);
public sealed record PcoPlanChoice(string Id, string? Title, DateTimeOffset? Date);

/// <summary>Reads from Planning Center. It only ever asks; nothing here changes a plan or touches LIVE's controls.</summary>
public sealed class PcoClient(HttpClient http, PcoAuth auth)
{
    private const string Root = "https://api.planningcenteronline.com", Services = Root + "/services/v2";
    private const int PageSize = 100, MaxPages = 20, LookupLimit = 12;
    private static readonly TimeSpan NormalGap = TimeSpan.FromSeconds(0.5), LookupLife = TimeSpan.FromMinutes(30);

    private readonly SemaphoreSlim turn = new(1, 1);
    private readonly ConcurrentDictionary<string, (DateTimeOffset At, (string Name, string? Team)? Value)> positions = [];
    private readonly ConcurrentDictionary<string, (DateTimeOffset At, PcoLeader? Value)> people = [];
    private DateTimeOffset nextAt;
    private double offsetSeconds;
    private bool knowsOffset;

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = Task.Delay;

    /// <summary>How far Planning Center's clock is ahead of this computer's. LIVE's times are on theirs.</summary>
    public TimeSpan ClockOffset => TimeSpan.FromSeconds(Volatile.Read(ref offsetSeconds));

    public async Task<JsonNode?> Get(string url, CancellationToken stop = default)
    {
        string? refused = null;
        for (int limited = 0; ;)
        {
            string token = await auth.AccessToken(refused).ConfigureAwait(false);
            using var response = await Send(url, token, stop).ConfigureAwait(false);
            if (response.StatusCode == HttpStatusCode.Unauthorized && refused is null)
            {
                refused = token;
                continue;
            }
            if (response.StatusCode == HttpStatusCode.TooManyRequests && limited++ < 2) continue;
            string body;
            try { body = await response.Content.ReadAsStringAsync(stop).ConfigureAwait(false); }
            catch (Exception e) when (e is HttpRequestException or IOException) { throw new PcoException(0, "Can't reach Planning Center", e); }
            if (!response.IsSuccessStatusCode)
                throw new PcoException((int)response.StatusCode, $"HTTP {(int)response.StatusCode} {new Uri(url).AbsolutePath}");
            try { return JsonNode.Parse(body); }
            catch (JsonException e) { throw new PcoException(-1, "Planning Center's answer couldn't be read.", e); }
        }
    }

    /// <summary>One request at a time, spaced to stay inside the limit Planning Center reports.</summary>
    private async Task<HttpResponseMessage> Send(string url, string token, CancellationToken stop)
    {
        await turn.WaitAsync(stop).ConfigureAwait(false);
        try
        {
            if (nextAt - Now() is { Ticks: > 0 } early) await Wait(early, stop).ConfigureAwait(false);
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            request.Headers.UserAgent.ParseAdd("Relay-Windows/1.0");
            request.Headers.Accept.ParseAdd("application/json");
            var sent = Now();
            nextAt = sent + NormalGap;
            HttpResponseMessage response;
            try { response = await http.SendAsync(request, stop).ConfigureAwait(false); }
            catch (Exception e) when (e is HttpRequestException or IOException || e is TaskCanceledException && !stop.IsCancellationRequested)
            {
                throw new PcoException(0, "Can't reach Planning Center", e);
            }
            var got = Now();
            nextAt = got + (response.StatusCode == HttpStatusCode.TooManyRequests ? RetryAfter(response, got) : Gap(response));
            if (response.Headers.Date is { } theirs)
            {
                // The header has whole seconds, so on average it's half a second behind.
                double offset = (theirs + TimeSpan.FromSeconds(0.5) - (sent + (got - sent) / 2)).TotalSeconds;
                Volatile.Write(ref offsetSeconds, knowsOffset ? offsetSeconds * 0.8 + offset * 0.2 : offset);
                knowsOffset = true;
            }
            return response;
        }
        finally { turn.Release(); }
    }

    private static TimeSpan RetryAfter(HttpResponseMessage response, DateTimeOffset now)
    {
        var wait = response.Headers.RetryAfter is { } header ? header.Delta ?? header.Date - now : null;
        return wait is { } w ? TimeSpan.FromSeconds(Math.Clamp(w.TotalSeconds, 1, 300)) : TimeSpan.FromSeconds(10);
    }

    /// <summary>Slows down for the last fifth of the allowance.</summary>
    public static TimeSpan Gap(HttpResponseMessage response)
    {
        string? Header(string name) => response.Headers.TryGetValues("X-PCO-API-Request-Rate-" + name, out var v) ? v.FirstOrDefault()?.Trim() : null;
        if (!int.TryParse(Header("Limit"), out int limit) || limit <= 0 || !int.TryParse(Header("Count"), out int count) || count < limit * 0.8) return NormalGap;
        double period = double.TryParse(Header("Period")?.Split(' ')[0], CultureInfo.InvariantCulture, out double p) ? Math.Clamp(p, 1, 300) : 20;
        return TimeSpan.FromSeconds(Math.Max(NormalGap.TotalSeconds, period / Math.Max(1, limit - count)));
    }

    private async Task<PcoPage> Page(string url, CancellationToken stop) => PcoPage.Parse(await Get(url, stop).ConfigureAwait(false));

    private async Task<PcoPage> All(string url, string query, CancellationToken stop)
    {
        var data = new List<PcoResource>();
        var included = new List<PcoResource>();
        for (int page = 0; page < MaxPages; page++)
        {
            var part = await Page($"{url}?per_page={PageSize}&offset={data.Count}{(query.Length > 0 ? "&" + query : "")}", stop).ConfigureAwait(false);
            data.AddRange(part.Data);
            included.AddRange(part.Included);
            if (part.Data.Count == 0 || !part.HasMore && part.Data.Count < PageSize) break;
        }
        return new(data, included);
    }

    // The ids come from the dashboard file, so they can't be trusted to be plain numbers.
    private static string Type(string id) => $"{Services}/service_types/{Uri.EscapeDataString(id)}";
    private static string Plan(string type, string plan) => $"{Type(type)}/plans/{Uri.EscapeDataString(plan)}";

    /// <summary>The name on the account, to show who's signed in.</summary>
    public async Task<string?> AccountName(CancellationToken stop = default)
    {
        var me = (await Page(Root + "/people/v2/me", stop).ConfigureAwait(false)).Data.FirstOrDefault();
        return new[] { "name", "full_name", "display_name", "preferred_name" }.Select(k => me?.Text(k)).FirstOrDefault(n => n is not null);
    }

    public async Task<IReadOnlyList<PcoPerson>> FindPeople(string name, CancellationToken stop = default) =>
        (await Page($"{Root}/people/v2/people?per_page=10&where%5Bsearch_name%5D={Uri.EscapeDataString(name)}", stop).ConfigureAwait(false))
            .Data.Select(PcoPerson.From).OfType<PcoPerson>().ToList();

    public async Task<IReadOnlyList<PcoServiceType>> ServiceTypes(CancellationToken stop = default)
    {
        var page = await All(Services + "/service_types", "order=name&include=service_type_folder,folder", stop).ConfigureAwait(false);
        // Every page repeats the folders its types are in.
        static Dictionary<string, string?> Names(IEnumerable<PcoResource> all) => all.DistinctBy(r => r.Id).ToDictionary(r => r.Id, r => r.Text("name"));
        var folders = Names(page.Included.Where(r => r.Type.Contains("folder", StringComparison.OrdinalIgnoreCase)));
        foreach (string list in new[] { "service_type_folders", "folders" })
        {
            if (folders.Count > 0) break;
            // Folders only group the menu, so the list still opens without them.
            try { folders = Names((await All($"{Services}/{list}", "", stop).ConfigureAwait(false)).Data); }
            catch (PcoException) { }
        }
        return page.Data.Select(t => new PcoServiceType(t.Id, t.Text("name") ?? "Untitled",
            new[] { "parent", "service_type_folder", "folder" }.Select(t.RelatedId).Where(id => id is not null)
                .Select(id => folders.GetValueOrDefault(id!)).FirstOrDefault(n => n is not null) ?? "Other"))
            .OrderBy(t => t.Folder, StringComparer.CurrentCultureIgnoreCase).ThenBy(t => t.Name, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    public async Task<IReadOnlyList<PcoPlanChoice>> Plans(string serviceType, CancellationToken stop = default) =>
        (await Page($"{Type(serviceType)}/plans?filter=future&order=sort_date&per_page=20", stop).ConfigureAwait(false))
            .Data.Select(p => new PcoPlanChoice(p.Id, p.Text("title"), p.Date("sort_date"))).ToList();

    public async Task<PcoPlan> PlanItems(string serviceType, string plan, CancellationToken stop = default) => new(
        await All(Plan(serviceType, plan) + "/items", "include=item_times,song,arrangement,item_notes,item_assignments", stop).ConfigureAwait(false),
        await Page(Plan(serviceType, plan) + "/plan_times?per_page=50", stop).ConfigureAwait(false));

    public async Task<IReadOnlyList<PcoMember>> Members(string serviceType, string plan, CancellationToken stop = default) => PcoMember.From(
        await All(Plan(serviceType, plan) + "/team_members", "include=person,team,plan_time,plan_times,service_times,times", stop).ConfigureAwait(false));

    /// <summary>Every position in each team, so a Person tile can offer ones nobody fills this week.</summary>
    public async Task<IReadOnlyDictionary<string, IReadOnlyList<string>>> TeamPositions(string serviceType, CancellationToken stop = default)
    {
        var teams = await All(Type(serviceType) + "/teams", "order=name", stop).ConfigureAwait(false);
        var page = await All(Type(serviceType) + "/team_positions", "include=team", stop).ConfigureAwait(false);
        var result = teams.Data.Select(t => t.Text("name")).OfType<string>().Distinct().ToDictionary(n => n, _ => (IReadOnlyList<string>)[]);
        foreach (var team in page.Data.Where(p => p.Text("name") is not null).GroupBy(p => page.Find("Team", p.RelatedId("team"))?.Text("name")))
            if (team.Key is not null)
                result[team.Key] = team.OrderBy(p => p.Int("sequence") ?? int.MaxValue).ThenBy(p => p.Text("name"), StringComparer.CurrentCultureIgnoreCase)
                    .Select(p => p.Text("name")!).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        return result;
    }

    public async Task<PcoLiveState> Live(string serviceType, string plan, CancellationToken stop = default) => PcoLiveState.From(
        await Page(Plan(serviceType, plan) + "/live?include=current_item_time,next_item_time,controller", stop).ConfigureAwait(false));

    /// <summary>Who leads each item. People and positions the plan's team doesn't name are looked up, a few at a time.</summary>
    public async Task<IReadOnlyDictionary<string, IReadOnlyList<PcoLeader>>> Leaders(
        string serviceType, PcoPlan plan, IReadOnlyList<PcoMember> members, IReadOnlySet<string> times, CancellationToken stop = default)
    {
        var assignments = PcoLeaders.Assignments(plan.Items);
        var known = members.Where(m => m.PersonId is not null && m.Person.Length > 0).Select(m => m.PersonId!).ToHashSet();
        var wanted = assignments.Values.SelectMany(a => a).Distinct().ToList();
        int budget = LookupLimit;
        bool Fresh(DateTimeOffset at) => Now() - at < LookupLife;
        foreach (var (isPerson, id) in wanted.OrderBy(w => w.IsPerson))
        {
            if (isPerson ? known.Contains(id) || people.TryGetValue(id, out var p) && Fresh(p.At) : positions.TryGetValue(id, out var q) && Fresh(q.At)) continue;
            if (budget-- <= 0) break;
            if (isPerson) people[id] = (Now(), await Person(id, stop).ConfigureAwait(false));
            else positions[id] = (Now(), await Position(serviceType, id, stop).ConfigureAwait(false));
        }
        return PcoLeaders.Resolve(assignments, members, times, id => positions.GetValueOrDefault(id).Value, id => people.GetValueOrDefault(id).Value);
    }

    private async Task<(string, string?)?> Position(string serviceType, string id, CancellationToken stop)
    {
        try
        {
            var page = await Page($"{Type(serviceType)}/team_positions/{Uri.EscapeDataString(id)}?include=team", stop).ConfigureAwait(false);
            var position = page.Data.FirstOrDefault();
            return position?.Text("name") is { } name ? (name, page.Find("Team", position.RelatedId("team"))?.Text("name")) : null;
        }
        catch (PcoException) { return null; }
    }

    private async Task<PcoLeader?> Person(string id, CancellationToken stop)
    {
        try
        {
            var person = (await Page($"{Services}/people/{Uri.EscapeDataString(id)}", stop).ConfigureAwait(false)).Data.FirstOrDefault();
            string name = person?.Text("full_name") ?? $"{person?.Text("first_name")} {person?.Text("last_name")}".Trim();
            return name.Length > 0 ? new(name, person?.Text("photo_thumbnail_url")) : null;
        }
        catch (PcoException) { return null; }
    }
}

/// <summary>Item leaders ("Song leader"): people, or positions that resolve to whoever is scheduled in them.</summary>
public static class PcoLeaders
{
    public static IReadOnlyDictionary<string, IReadOnlyList<(bool IsPerson, string Id)>> Assignments(PcoPage items)
    {
        var byId = new Dictionary<string, (bool, string)>();
        var byItem = new Dictionary<string, List<string>>();
        foreach (var a in items.Included.Where(r => r.Type == "ItemAssignment"))
        {
            if (a.Related("assignable") is not [var target, ..]) continue;
            string kind = (a.Text("assignable_type") ?? target.Type).ToLowerInvariant();
            if (kind is not ("person" or "teamposition" or "team_position")) continue;
            byId[a.Id] = (kind == "person", target.Id);
            if (a.RelatedId("item") is { } item) (byItem.TryGetValue(item, out var ids) ? ids : byItem[item] = []).Add(a.Id);
        }
        var result = new Dictionary<string, IReadOnlyList<(bool, string)>>();
        foreach (var item in items.Data)
        {
            IEnumerable<string> ids = item.Related("item_assignments").Select(r => r.Id);
            if (!ids.Any()) ids = byItem.GetValueOrDefault(item.Id) ?? [];
            var found = ids.Where(byId.ContainsKey).Select(id => byId[id]).Distinct().ToList();
            if (found.Count > 0) result[item.Id] = found;
        }
        return result;
    }

    public static IReadOnlyDictionary<string, IReadOnlyList<PcoLeader>> Resolve(
        IReadOnlyDictionary<string, IReadOnlyList<(bool IsPerson, string Id)>> assignments, IReadOnlyList<PcoMember> members, IReadOnlySet<string> times,
        Func<string, (string Name, string? Team)?> position, Func<string, PcoLeader?> person)
    {
        var active = members.Where(m => m.Status != "declined" && (times.Count == 0 || m.IsIn(times))).ToList();
        string? Role(string id) => string.Join(" / ", active.Where(m => m.PersonId == id && m.Position.Length > 0).Select(m => m.Position)
            .Distinct(StringComparer.OrdinalIgnoreCase)) is { Length: > 0 } roles ? roles : null;

        var result = new Dictionary<string, IReadOnlyList<PcoLeader>>();
        foreach (var (item, list) in assignments)
        {
            var leaders = new List<PcoLeader>();
            foreach (var (isPerson, id) in list)
            {
                if (isPerson)
                {
                    var mine = members.Where(m => m.PersonId == id && m.Person.Length > 0).ToList();
                    var known = mine.FirstOrDefault(m => m.Photo is not null) ?? mine.FirstOrDefault();
                    if (known is not null) leaders.Add(new(known.Person, known.Photo, Role: Role(id)));
                    else if (person(id) is { } looked) leaders.Add(looked with { Role = Role(id) });
                }
                else if (position(id) is { } p)
                {
                    var filled = active.Where(m => m.Person.Length > 0 && PcoText.Same(m.Position, p.Name)
                        && (string.IsNullOrEmpty(p.Team) || m.Team.Length == 0 || PcoText.Same(m.Team, p.Team))).ToList();
                    if (filled.Count == 0) leaders.Add(new(p.Name, IsUnfilled: true));
                    else leaders.AddRange(filled.Select(m => new PcoLeader(m.Person, m.Photo, Role: p.Name)));
                }
            }
            if (leaders.Count > 0) result[item] = leaders.DistinctBy(l => l.Name).ToList();
        }
        return result;
    }
}
