using System.Globalization;

namespace Relay.Core;

/// <summary>What Planning Center LIVE says right now. Relay only follows it, and never moves it.</summary>
public sealed record PcoLiveState(
    string? ItemId, DateTimeOffset? StartedAt, string? PlanTimeId, int? ItemTimeLength, string? NextId, string? Controller)
{
    public bool IsRunning => ItemId is not null;

    public static PcoLiveState From(PcoPage page)
    {
        var live = page.Data.FirstOrDefault();
        PcoResource? One(string relation, string type) => page.Find(type, live?.RelatedId(relation));
        var current = One("current_item_time", "ItemTime");
        // A stopped session can still name a next item; without a current one, LIVE isn't running.
        string? item = current?.RelatedId("item");
        var person = One("controller", "Person");
        string? controller = person is null ? null : person.Text("full_name") ?? $"{person.Text("first_name")} {person.Text("last_name")}".Trim();
        return item is null
            ? new(null, null, null, null, null, controller)
            : new(item, current!.Date("live_start_at"), current.RelatedId("plan_time"), current.Int("length"), One("next_item_time", "ItemTime")?.RelatedId("item"), controller);
    }
}

/// <summary>The plan's items and times, for LIVE's titles and sums.</summary>
public sealed class PcoOutline
{
    public sealed record Item(string Id, string Title, bool IsHeader, int Length, string Detail, string Position, string Type = "");
    public sealed record ServiceTime(string Id, string? Label, DateTimeOffset? StartsAt, DateTimeOffset? LiveStartsAt,
        IReadOnlyList<string> Items, IReadOnlyDictionary<string, DateTimeOffset> Starts);

    private readonly Dictionary<string, Item> items;
    public IReadOnlyList<ServiceTime> Times { get; }

    public Item? Find(string? id) => id is null ? null : items.GetValueOrDefault(id);

    public PcoOutline(PcoPlan plan, PcoLocale locale)
    {
        var all = plan.Items.Data.Select(i => new Item(i.Id, i.Text("title") ?? "Untitled", PcoText.Same(i.Text("item_type"), "header"),
            Math.Max(0, i.Int("length") ?? 0), i.Text("description") ?? "", i.Text("service_position")?.ToLowerInvariant() ?? "during", i.Text("item_type") ?? "")).ToList();
        items = all.DistinctBy(i => i.Id).ToDictionary(i => i.Id);
        var pairs = plan.Items.Included.Where(r => r.Type == "ItemTime" && !r.Flag("exclude"))
            .Select(r => (Item: r.RelatedId("item"), Time: r.RelatedId("plan_time"))).Where(p => p.Item is not null && p.Time is not null).ToHashSet();
        Times = plan.Times.Data.Where(t => PcoText.Same(t.Text("time_type") ?? "service", "service")).Select(t =>
        {
            var mine = all.Where(i => !i.IsHeader && (pairs.Count == 0 || pairs.Contains((i.Id, t.Id)))).ToList();
            var start = t.Date("starts_at");
            return new ServiceTime(t.Id, t.Text("name") ?? (start is { } s ? locale.Time(s) : null), start, t.Date("live_starts_at"), mine.Select(i => i.Id).ToList(),
                start is { } from ? PcoSchedule.Starts(mine.Select(i => (i.Id, (string?)i.Position, i.Length)).ToList(), from) : new Dictionary<string, DateTimeOffset>());
        }).OrderBy(t => t.StartsAt ?? DateTimeOffset.MaxValue).ToList();
    }
}

/// <summary>What a LIVE tile shows at one moment. Seconds left go below zero once an item runs over.</summary>
public sealed record PcoLiveReadout(
    string Title, string Detail, (string Title, int Length)? Next, int? Remaining, int? Elapsed, string? ServiceTime, int? ServiceElapsed, int? ServiceRemaining, int? Drift)
{
    /// <param name="now">On Planning Center's clock.</param>
    public static PcoLiveReadout? At(PcoLiveState state, PcoOutline? outline, string mode, DateTimeOffset now)
    {
        if (state.ItemId is not { } id) return null;
        int Until(DateTimeOffset date) => (int)Math.Floor((date - now).TotalSeconds);
        int Since(DateTimeOffset date) => (int)Math.Floor((now - date).TotalSeconds);
        var item = outline?.Find(id);
        var time = outline?.Times.FirstOrDefault(t => t.Id == state.PlanTimeId) ?? outline?.Times.FirstOrDefault(t => t.Items.Contains(id));
        int? length = item?.Length > 0 ? item.Length : state.ItemTimeLength > 0 ? state.ItemTimeLength : null;
        int at = time?.Items.ToList().IndexOf(id) ?? -1;
        var later = at < 0 ? [] : time!.Items.Skip(at + 1).ToList();
        string? nextId = state.NextId ?? later.FirstOrDefault();
        var next = outline?.Find(nextId);

        int? elapsed = state.StartedAt is { } started ? Since(started) : null;
        int? full = length - elapsed;
        int rest = later.Select(i => outline!.Find(i)!).Where(During).Sum(i => i.Length);
        DateTimeOffset? end = time?.Items.Select(i => outline!.Find(i)!).Where(i => During(i) && time.Starts.ContainsKey(i.Id))
            .Select(i => (DateTimeOffset?)time.Starts[i.Id].AddSeconds(i.Length)).Max();
        int? remaining = mode switch
        {
            "endItemOnTime" when length is { } l && time?.Starts.TryGetValue(id, out var planned) == true => Until(planned.AddSeconds(l)),
            "endServiceOnTime" when end is { } finish && (item is null || During(item)) => Until(finish) - rest,
            _ => full,
        };
        return new(item?.Title ?? $"Item {id}", item?.Detail ?? "",
            nextId is null ? null : (next?.Title ?? $"Item {nextId}", next?.Length ?? 0),
            remaining, elapsed, time?.Label, (time?.LiveStartsAt ?? time?.StartsAt) is { } began ? Since(began) : null,
            end is { } e ? Until(e) : null,
            end is { } due ? (int)Math.Round((now.AddSeconds(Math.Max(0, full ?? 0) + rest) - due).TotalSeconds) : null);

        static bool During(PcoOutline.Item i) => i.Position is not ("pre" or "post");
    }

    /// <summary>"4:05", "1:02:03", or "+0:12" once over.</summary>
    public static string Format(int seconds)
    {
        var t = TimeSpan.FromSeconds(Math.Abs((long)seconds));
        return (seconds < 0 ? "+" : "") + (t.TotalHours >= 1 ? $"{(int)t.TotalHours}:{t.Minutes:00}:{t.Seconds:00}" : $"{t.Minutes}:{t.Seconds:00}");
    }
}

/// <summary>Follows LIVE for the plans on screen. Everything that shows a plan shares one check of it.</summary>
public sealed class PcoLiveStatus(
    Func<string, string, CancellationToken, Task<PcoLiveState>> fetchState, Func<string, string, CancellationToken, Task<PcoOutline>> fetchOutline)
{
    public const int Fastest = 2, Usual = 5, Idle = 10, AfterFailure = 30;
    private static readonly TimeSpan OutlineAge = TimeSpan.FromSeconds(120), OutlineRetry = TimeSpan.FromSeconds(20);

    public sealed class Following
    {
        internal readonly Dictionary<object, int> Wanted = [];
        internal readonly CancellationTokenSource Stop = new();
        internal DateTimeOffset OutlineAt;
        public PcoLiveState? State { get; internal set; }
        public PcoOutline? Outline { get; internal set; }
        public string? Error { get; internal set; }
        public DateTimeOffset? SucceededAt { get; internal set; }

        /// <summary>The item to mark in a rundown. Nothing once LIVE can't be reached, so an old one isn't trusted.</summary>
        public string? CurrentItem => Error is null ? State?.ItemId : null;
        public int Interval => Wanted.Count == 0 ? Usual : Math.Max(Fastest, Wanted.Values.Min());
    }

    private readonly Dictionary<(string, string), Following> plans = [];

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = Task.Delay;
    public event Action? Changed;

    public Following? Get(string? type, string? plan) => type is null || plan is null ? null : plans.GetValueOrDefault((type, plan));

    /// <summary>Follows a plan until the result is disposed.</summary>
    public IDisposable Follow(string type, string plan, int seconds = Usual)
    {
        var key = (type, plan);
        var owner = new object();
        bool starting = !plans.TryGetValue(key, out var follow);
        if (starting) plans[key] = follow = new Following();
        follow!.Wanted[owner] = seconds;
        if (starting) _ = Run(type, plan, follow);
        return new Ending(() =>
        {
            follow.Wanted.Remove(owner);
            if (follow.Wanted.Count > 0) return;
            follow.Stop.Cancel();
            if (plans.GetValueOrDefault(key) == follow) plans.Remove(key);
        });
    }

    private async Task Run(string type, string plan, Following follow)
    {
        while (!follow.Stop.IsCancellationRequested)
        {
            int seconds = await Poll(type, plan, follow);
            try { await Wait(TimeSpan.FromSeconds(seconds), follow.Stop.Token); }
            catch (OperationCanceledException) { }
        }
    }

    /// <summary>One check. The answer is how many seconds to leave before the next.</summary>
    internal async Task<int> Poll(string type, string plan, Following follow)
    {
        var stop = follow.Stop.Token;
        try
        {
            var state = await fetchState(type, plan, stop);
            var age = Now() - follow.OutlineAt;
            bool known = new[] { state.ItemId, state.NextId }.All(i => i is null || follow.Outline?.Find(i) is not null);
            if (follow.Outline is null && age >= OutlineRetry || !known && age >= OutlineRetry || state.IsRunning && age >= OutlineAge)
            {
                follow.OutlineAt = Now();
                try { follow.Outline = await fetchOutline(type, plan, stop); }
                catch (PcoException) { }
            }
            if (stop.IsCancellationRequested) return Usual;
            (follow.State, follow.Error, follow.SucceededAt) = (state, null, Now());
            Changed?.Invoke();
            return state.IsRunning ? follow.Interval : Math.Max(Idle, follow.Interval);
        }
        catch (OperationCanceledException) { return Usual; }
        catch (PcoException e)
        {
            follow.Error = e.Status switch
            {
                401 or 403 => "Planning Center refused the request. Sign in again, or check you can view this plan's LIVE.",
                404 => "Planning Center has no LIVE for this plan.",
                429 => "Planning Center asked Relay to slow down; it'll retry.",
                _ => e.Reason,
            };
            Changed?.Invoke();
            return AfterFailure;
        }
    }

    private sealed class Ending(Action end) : IDisposable
    {
        private Action? end = end;
        public void Dispose()
        {
            end?.Invoke();
            end = null;
        }
    }
}
