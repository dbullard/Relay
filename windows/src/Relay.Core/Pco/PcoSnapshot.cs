using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>A service time on a plan, with the label both apps know it by.</summary>
public sealed record PcoTime(string Id, string Label, DateTimeOffset? StartsAt)
{
    public static IReadOnlyList<PcoTime> From(PcoPage times, PcoLocale locale) => times.Data.Select((t, i) =>
    {
        var start = t.Date("starts_at");
        var parts = new[] { t.Text("name"), start is { } s ? locale.Time(s) : null }.Where(p => p is not null).ToList();
        return new PcoTime(t.Id, parts.Count == 0 ? $"Time {i + 1}" : string.Join(" — ", parts), start);
    }).ToList();

    /// <summary>The ids behind a saved selection. A label that no longer matches counts as every time, so nothing goes missing.</summary>
    public static IReadOnlySet<string> Ids(IReadOnlyList<PcoTime> times, string? selection)
    {
        var labels = PcoText.Labels(selection);
        return (labels.Count == 0 ? times : labels.SelectMany(l => times.Where(t => PcoText.SameLabel(t.Label, l)).ToList() is { Count: > 0 } found ? found : times))
            .Select(t => t.Id).ToHashSet();
    }
}

/// <summary>When each item starts: Planning Center gives only lengths until LIVE has run.</summary>
public static class PcoSchedule
{
    public static Dictionary<string, DateTimeOffset> Starts(IReadOnlyList<(string Id, string? Position, int Length)> items, DateTimeOffset service)
    {
        static string Where(string? p) => p?.ToLowerInvariant() is "pre" or "post" ? p.ToLowerInvariant() : "during";
        var starts = new Dictionary<string, DateTimeOffset>();
        long at = -items.Where(i => Where(i.Position) == "pre").Sum(i => (long)Math.Max(0, i.Length));
        // "Pre" items count back from the start, so they end at 0, where the service begins.
        foreach (string part in new[] { "pre", "during", "post" })
            foreach (var item in items.Where(i => Where(i.Position) == part))
            {
                starts[item.Id] = service.AddSeconds(at);
                at += Math.Max(0, item.Length);
            }
        return starts;
    }
}

/// <summary>
/// Turns a plan into what a dashboard tab saves, field for field as Relay for Mac writes it, so either
/// app can show the plan the other one loaded.
/// </summary>
public static class PcoSnapshot
{
    public static string Key(JsonObject tab) => Key(tab.Str("serviceTypeID"), tab.Str("planID"), tab.Str("serviceTimeName"));
    public static string Key(string? type, string? plan, string? times) => string.Join('|', "pco-rundown-v2", type, plan, times);

    /// <summary>Fields to set on the tab; one with no value is removed.</summary>
    public static Dictionary<string, JsonNode?> Fields(string type, string plan, string? selection, PcoPlan data, IReadOnlyList<PcoMember> members,
        IReadOnlyDictionary<string, IReadOnlyList<PcoLeader>> leaders, IReadOnlyDictionary<string, IReadOnlyList<string>>? positions, PcoLocale locale)
    {
        var times = PcoTime.From(data.Times, locale);
        var ids = PcoTime.Ids(times, selection);
        var mine = members.Where(m => m.IsIn(ids)).ToList();
        JsonObject people = [], teams = [], candidates = [];
        foreach (var m in mine.Where(m => m.Position.Length > 0))
        {
            if (m.Team.Length > 0) teams.TryAdd(m.Position, m.Team);
            if (m.Person.Length == 0) continue;
            people.TryAdd(m.Position, m.Person);
            foreach (string key in m.Team.Length > 0 ? new[] { $"{m.Team}||{m.Position}", m.Position } : [m.Position])
            {
                if (candidates.Arr(key) is not { } names) candidates[key] = names = [];
                if (!names.Any(n => PcoText.Same((string?)n, m.Person))) names.Add(m.Person);
            }
        }
        var rows = Rows(data, times, selection, leaders, locale);
        var fields = new Dictionary<string, JsonNode?>
        {
            ["pcoAllPositionAssignments"] = people,
            ["pcoPositionAssignmentCandidates"] = candidates.Count > 0 ? candidates : null,
            ["pcoPositionToTeamName"] = teams.Count > 0 ? teams : null,
            ["pcoRundownSnapshotTitles"] = new JsonArray([.. rows.Where(r => r.Bool("isHeader") != true).Select(r =>
                (JsonNode)(r.Str("keyText") is { Length: > 0 } k ? $"{r.Str("title")}\n__KEY__:{k}" : r.Str("title"))!)]),
            ["pcoSnapshotKey"] = Key(type, plan, selection),
            ["pcoCachedRundownRows"] = new JsonArray([.. rows]),
            ["pcoCachedTeamAssignments"] = Team(mine, times, ids),
            ["pcoServiceWindows"] = Windows(data, times, selection),
        };
        if (positions is not null)
            fields["pcoTeamPositionsByTeamName"] = positions.Count == 0 ? null
                : new JsonObject(positions.Select(p => KeyValuePair.Create(p.Key, (JsonNode?)new JsonArray([.. p.Value.Select(n => (JsonNode)n!)]))));
        return fields;
    }

    /// <summary>Item id, then plan time id, then LIVE's own start once it has one. Times the item is left out of aren't here.</summary>
    private static Dictionary<string, Dictionary<string, DateTimeOffset?>> ItemTimes(PcoPage items)
    {
        var result = new Dictionary<string, Dictionary<string, DateTimeOffset?>>();
        foreach (var t in Included(items))
            if (t.RelatedId("item") is { } item && t.RelatedId("plan_time") is { } time)
                (result.TryGetValue(item, out var known) ? known : result[item] = [])[time] = Started(t);
        return result;
    }

    private static IEnumerable<PcoResource> Included(PcoPage items) => items.Included.Where(r => r.Type == "ItemTime" && !r.Flag("exclude"));
    private static DateTimeOffset? Started(PcoResource t) => t.Date("live_start_at") ?? t.Date("starts_at") ?? t.Date("actual_time");
    private static bool IsHeader(PcoResource item) => PcoText.Same(item.Text("item_type"), "header");

    public static List<JsonObject> Rows(PcoPlan data, IReadOnlyList<PcoTime> times, string? selection,
        IReadOnlyDictionary<string, IReadOnlyList<PcoLeader>> leaders, PcoLocale locale)
    {
        var labels = PcoText.Labels(selection);
        var active = labels.Count == 0 ? times : times.Where(t => labels.Any(l => PcoText.SameLabel(l, t.Label))).ToList();
        // Rows are looked up by the labels the tab has saved, which may be spaced differently.
        string Saved(string label) => labels.FirstOrDefault(l => PcoText.SameLabel(l, label)) ?? label;
        var itemTimes = ItemTimes(data.Items);
        var planned = active.Where(t => t.StartsAt is not null).ToDictionary(t => t.Id, t => PcoSchedule.Starts(
            data.Items.Data.Where(i => itemTimes.GetValueOrDefault(i.Id)?.ContainsKey(t.Id) == true)
                .Select(i => (i.Id, i.Text("service_position"), i.Int("length") ?? 0)).ToList(), t.StartsAt!.Value));
        var notes = data.Items.Included.Where(r => r.Type == "ItemNote" && r.Scalar("content") is not null && r.RelatedId("item") is not null)
            .ToLookup(r => r.RelatedId("item")!);

        var rows = new List<JsonObject>();
        int order = 1;
        foreach (var item in data.Items.Data)
        {
            bool header = IsHeader(item);
            var mine = itemTimes.GetValueOrDefault(item.Id) ?? [];
            if (!header && active.Count > 0 && !active.Any(t => mine.ContainsKey(t.Id))) continue;
            JsonObject texts = [], starts = [];
            if (!header)
                foreach (var time in active.Where(t => mine.ContainsKey(t.Id)))
                {
                    DateTimeOffset? start = mine[time.Id] ?? (planned.TryGetValue(time.Id, out var plan) && plan.TryGetValue(item.Id, out var at) ? at : time.StartsAt);
                    texts[Saved(time.Label)] = start is { } s ? locale.Time(s) : time.Label;
                    if (start is { } known) starts[Saved(time.Label)] = PcoText.ToSaved(known);
                }
            string kind = item.Text("item_type") ?? "", description = item.Text("description") ?? "";
            var song = header ? null : data.Items.Find("Song", item.RelatedId("song"));
            var arrangement = header ? null : data.Items.Find("Arrangement", item.RelatedId("arrangement"));
            var byCategory = new SortedDictionary<string, List<string>>(Categories);
            if (!header)
            {
                foreach (var note in notes[item.Id])
                    (byCategory.TryGetValue(note.Scalar("category_name") ?? "General", out var known) ? known : byCategory[note.Scalar("category_name") ?? "General"] = [])
                        .Add(note.Scalar("content")!);
                if (description.Length > 0)
                {
                    if (!byCategory.TryGetValue("General", out var general)) byCategory["General"] = general = [];
                    if (!general.Contains(description)) general.Insert(0, description);
                }
            }
            var leading = header ? [] : leaders.GetValueOrDefault(item.Id) ?? [];
            var row = new JsonObject
            {
                ["id"] = item.Id,
                ["title"] = item.Text("title") ?? "Untitled",
                ["keyText"] = PcoText.Same(kind, "song") ? item.Text("key_name") ?? "" : "",
                ["type"] = kind,
                ["lengthText"] = PcoText.Length(item.Int("length")),
                ["arrangementText"] = arrangement?.Scalar("name") ?? arrangement?.Scalar("title") ?? "",
                ["bpmText"] = arrangement?.Scalar("bpm") ?? "",
                ["ccliText"] = song?.Scalar("ccli_number") ?? "",
                ["sequenceText"] = header ? "" : Sequence(item, arrangement),
                ["notesText"] = NotesText(byCategory),
                ["noteTextsByCategory"] = new JsonObject(byCategory.Select(c => KeyValuePair.Create(c.Key, (JsonNode?)new JsonArray([.. c.Value.Select(v => (JsonNode)v!)])))),
                ["timeTextsByLabel"] = texts,
                ["isHeader"] = header,
                ["leaderText"] = string.Join(", ", leading.Select(l => l.Name)),
                ["leaders"] = new JsonArray([.. leading.Select(l => l.ToJson())]),
                ["startDatesByLabel"] = starts,
                ["descriptionText"] = header ? "" : description,
                ["authorText"] = song?.Scalar("author") ?? "",
                ["meterText"] = arrangement?.Scalar("meter") ?? "",
            };
            if (!header)
            {
                row["order"] = order++;
                if (item.Int("length") is { } length) row["lengthSeconds"] = length;
            }
            rows.Add(row);
        }
        return rows;
    }

    /// <summary>General first, then by name.</summary>
    public static readonly IComparer<string> Categories = Comparer<string>.Create((a, b) =>
        a == b ? 0 : a == "General" ? -1 : b == "General" ? 1
        : StringComparer.CurrentCultureIgnoreCase.Compare(a, b) is var c and not 0 ? c : string.CompareOrdinal(a, b));

    public static string NotesText(IEnumerable<KeyValuePair<string, List<string>>> notes) => string.Join(" • ", notes.Where(n => n.Value.Count > 0)
        .Select(n => n.Key == "General" ? string.Join(" • ", n.Value) : $"{n.Key}: {string.Join(" / ", n.Value)}"));

    private static string Sequence(PcoResource item, PcoResource? arrangement)
    {
        // Sections come as text, numbers, or things like {"label":"Verse","number":1}.
        static string Section(JsonNode? n) => n is JsonObject o
            ? PcoText.Scalar(o["name"]) ?? (PcoText.Scalar(o["label"]) is { } label ? $"{label} {PcoText.Scalar(o["number"])}".Trim() : "")
            : PcoText.Scalar(n) ?? "";
        static string Join(JsonNode? list) => list is JsonArray a ? string.Join(' ', a.Select(Section).Where(s => s.Length > 0)) : "";
        foreach (string name in new[] { "short", "full", "" })
            if (Join(item["custom_arrangement_sequence" + (name.Length > 0 ? "_" + name : "")]) is { Length: > 0 } custom) return custom;
        foreach (string name in new[] { "sequence_short", "sequence_full", "sequence" })
            if (Join(arrangement?[name]) is { Length: > 0 } usual) return usual;
        return item.Int("sequence")?.ToString() ?? "";
    }

    private static JsonArray Team(IReadOnlyList<PcoMember> members, IReadOnlyList<PcoTime> times, IReadOnlySet<string> selected)
    {
        var chosen = times.Where(t => selected.Contains(t.Id)).ToList();
        return new([.. members.Where(m => m.Position.Length > 0 && m.Person.Length > 0).GroupBy(m => (m.Position, m.Person, m.Team, m.Status)).Select(g =>
        {
            var labels = g.SelectMany(m => m.TimeIds.Count > 0 ? m.TimeIds.Select(id => chosen.FirstOrDefault(t => t.Id == id)?.Label)
                : chosen.Count == 1 ? [chosen[0].Label] : []).OfType<string>().Distinct();
            var row = new JsonObject
            {
                ["id"] = Json.NewId(), ["positionName"] = g.Key.Position, ["personName"] = g.Key.Person, ["status"] = g.Key.Status ?? "unknown",
                ["serviceTimeLabels"] = new JsonArray([.. labels.Select(l => (JsonNode)l!)]),
            };
            if (g.Key.Team.Length > 0) row["teamName"] = g.Key.Team;
            if (g.Select(m => m.Photo).FirstOrDefault(p => p is not null) is { } photo) row["photoURL"] = photo;
            return (JsonNode)row;
        })]);
    }

    private static JsonArray Windows(PcoPlan data, IReadOnlyList<PcoTime> times, string? selection)
    {
        var labels = PcoText.Labels(selection);
        var itemTimes = Included(data.Items).ToLookup(t => t.RelatedId("plan_time"));
        long total = data.Items.Data.Where(i => !IsHeader(i)).Sum(i => (long)Math.Max(0, i.Int("length") ?? 0));
        var windows = new List<(DateTimeOffset Start, JsonObject Json)>();
        foreach (var (time, raw) in times.Zip(data.Times.Data))
        {
            if (time.StartsAt is not { } start || !PcoText.Same(raw.Text("time_type") ?? "service", "service")) continue;
            if (labels.Count > 0 && !labels.Any(l => PcoText.SameLabel(l, time.Label))) continue;
            DateTimeOffset? last = itemTimes[time.Id].Where(t => t.Int("length") > 0 && Started(t) is not null).Select(t => Started(t)!.Value.AddSeconds(t.Int("length")!.Value))
                .Select(d => (DateTimeOffset?)d).Max();
            var end = last > start ? last : raw.Date("ends_at") is { } own && own > start ? own : total > 0 ? start.AddSeconds(total) : null;
            if (end is null) continue;
            windows.Add((start, new JsonObject
            {
                ["id"] = time.Id, ["label"] = time.Label, ["startsAt"] = PcoText.ToSaved(start), ["endsAt"] = PcoText.ToSaved(end.Value),
            }));
        }
        return new([.. windows.OrderBy(w => w.Start).Select(w => (JsonNode)w.Json)]);
    }
}

/// <summary>Moving a tab on to next week's plan.</summary>
public static class PcoAutoAdvance
{
    /// <summary>The last time the weekly check came due. <paramref name="weekday"/> is 1 for Sunday.</summary>
    public static DateTime Checkpoint(int weekday, int minutes, DateTime now)
    {
        if (weekday is < 1 or > 7) weekday = 2;
        var due = now.Date.AddDays(-(((int)now.DayOfWeek + 1 - weekday + 7) % 7)).AddMinutes(Math.Clamp(minutes, 0, 1439));
        // The Mac app waits for the next check later the same day; so does this.
        return due <= now ? due : due.AddDays(-7);
    }

    /// <summary>The first plan on or after the check, unless the tab's own plan is still ahead of it.</summary>
    public static PcoPlanChoice? Next(IReadOnlyList<PcoPlanChoice> plans, string current, DateTimeOffset check)
    {
        if (plans.FirstOrDefault(p => p.Id == current)?.Date >= check) return null;
        var next = plans.Where(p => p.Date >= check).MinBy(p => p.Date);
        return next?.Id == current ? null : next;
    }
}
