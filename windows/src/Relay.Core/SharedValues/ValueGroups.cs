using System.Globalization;

namespace Relay.Core.SharedValues;

/// <summary>Some variables shown together: a receiver, a roster, a slide feed. The Mac's SharedValueGroups.</summary>
public sealed record ValueGroup(string Id, string Title, IReadOnlyList<ValueGroup.Row> Rows, IReadOnlyList<ValueGroup> Groups)
{
    /// <param name="Label">A short name within the group, such as "Battery %".</param>
    public sealed record Row(SharedValue Value, string Label);

    public int Count => Rows.Count + Groups.Sum(g => g.Count);
}

/// <summary>Sorts variables into the Variables window's categories and groups.</summary>
/// <param name="Device">A device's name, or null once it's deleted.</param>
/// <param name="Channel">A receiver channel's name.</param>
/// <param name="Tab">A tab's name.</param>
/// <param name="Tile">A module's own name and its tab's.</param>
public sealed record ValueGroups(Func<string, string?> Device, Func<string, int, string?> Channel, Func<string, string?> Tab, Func<string, (string? Name, string Tab)?> Tile)
{
    public static readonly (string Id, string Title)[] Categories =
    [
        ("syncedData", "From Shared Tabs"), ("clock", "Clock"), ("computers", "From Linked Computers"), ("integrations", "Integrations"), ("planningCenter", "Planning Center"), ("consoles", "Consoles"),
        ("proPresenter", "ProPresenter"), ("transcription", "Transcription"), ("rosters", "Rosters"), ("wireless", "Wireless"), ("osc", "OSC"), ("automation", "Automation"),
        ("computed", "Computed"), ("manual", "Manual"),
    ];

    private static readonly Dictionary<string, string> consoleTypes = new()
    {
        ["input"] = "Input", ["inputChannel"] = "Input", ["controlGroup"] = "Control Group", ["groupOutput"] = "Group", ["auxOutput"] = "Aux", ["matrixOutput"] = "Matrix",
    };

    private static readonly string[] pcoFields =
    [
        "service_type_name", "plan_title", "plan_date", "service_time", "team_name", "service_type_id", "plan_id", "order", "title", "time", "type", "key", "length", "arrangement",
        "bpm", "ccli", "sequence", "notes", "is_header", "person", "position", "team", "status", "service_times",
    ];

    /// <summary>What a value comes from, as linked computers call it.</summary>
    public static string Kind(ValueBinding binding) => binding switch
    {
        ValueBinding.Computed => "computed", ValueBinding.Wireless => "wireless", ValueBinding.Osc => "osc", ValueBinding.Trigger => "automation", ValueBinding.Linked linked => linked.Kind,
        ValueBinding.System system => system.Key.Split(':')[0] switch
        {
            "clock" => "clock", "computer" => "computers", "integration" => "integrations", "planningcenter" => "planningCenter", "roster" => "rosters", "propresenter" => "proPresenter",
            "transcription" => "transcription", "console" => "consoles", _ => "other",
        },
        _ => "manual",
    };

    private static string KindTitle(string kind) => kind switch
    {
        "computers" => "Computers", "people" => "People", _ => Categories.FirstOrDefault(c => c.Id == kind && kind != "syncedData").Title ?? "Other",
    };

    public static string Category(SharedValue value) => value.Binding switch
    {
        ValueBinding.Linked linked => linked.IsForTab ? "syncedData" : "computers",
        ValueBinding.Computed => "computed", ValueBinding.Wireless => "wireless", ValueBinding.Osc => "osc", ValueBinding.Trigger => "automation",
        ValueBinding.System system => system.Key.Split(':')[0] switch
        {
            "clock" => "clock", "computer" => "syncedData", "planningcenter" => "planningCenter", "roster" => "rosters", "propresenter" => "proPresenter",
            "transcription" => "transcription", "console" => "consoles", _ => "integrations",
        },
        _ => "manual",
    };

    public static string Field(string field) => field switch { "batteryPercent" => "Battery %", "rf" => "RF", "audio" => "Audio", _ => "Connected" };

    /// <summary>What a variable comes from, in a few words.</summary>
    public string Source(SharedValue value) => value.Binding switch
    {
        ValueBinding.Computed computed => $"Computed: {computed.Expression}",
        ValueBinding.Wireless w => $"{Device(w.DeviceId) ?? (w.IsShure ? "Shure" : "Sennheiser")} CH {w.Channel} {Field(w.Field)}",
        ValueBinding.Osc osc => $"OSC {osc.Address}", ValueBinding.Trigger => "Automation",
        ValueBinding.Linked linked => linked.Tab is { } tab ? $"{tab} • {linked.Computer}" : linked.Computer,
        ValueBinding.System => Categories.First(c => c.Id == Category(value)).Title.Replace("From Shared Tabs", "Linked computer"),
        _ => "Manual",
    };

    private static string[] Words(SharedValue value) => value.Binding switch
    {
        ValueBinding.Linked linked => ["linked", "computer", .. KindTitle(linked.Kind).ToLowerInvariant().Split(' ')],
        ValueBinding.Computed => ["computed", "formula", "expression"], ValueBinding.Osc => ["osc"], ValueBinding.Trigger => ["automation", "trigger"],
        ValueBinding.Wireless w => [w.IsShure ? "shure" : "sennheiser", "wireless", "mic", .. Field(w.Field).ToLowerInvariant().Split(' ')],
        ValueBinding.System system => system.Key.Split(':')[0] switch
        {
            "clock" => ["clock", "time", "date"], "planningcenter" => ["pco", "planning", "center", "plan", "services"], "roster" => ["roster"],
            "propresenter" => ["propresenter", "pro7", "slide", "lyrics"], "transcription" => ["transcription", "captions", "subtitles"], "console" => ["console", "mixer", "digico"],
            "computer" => ["computer", "synced"], "companion" => ["companion", "bitfocus", "stream", "deck"], "integration" => ["integration", "device"], _ => [],
        },
        _ => ["manual", "custom"],
    };

    public bool Matches(SharedValue value, string query)
    {
        query = query.Trim();
        if (query.Length == 0) return true;
        bool Has(string text) => text.Contains(query, StringComparison.CurrentCultureIgnoreCase);
        return Has(value.Name) || Has(value.Name.Replace('_', ' ')) || Has(value.Display) || Has(Source(value))
            || query.Split(' ', StringSplitOptions.RemoveEmptyEntries).All(q => Words(value).Any(w => w.StartsWith(q, StringComparison.OrdinalIgnoreCase)));
    }

    /// <summary>A category's variables in groups. Those that need none are rows of the first, which has no title.</summary>
    public IReadOnlyList<ValueGroup> In(string category, IEnumerable<SharedValue> values)
    {
        var all = values.ToList();
        return category switch
        {
            "wireless" => Sorted(all.GroupBy(v => (ValueBinding.Wireless)v.Binding is var w ? (w.DeviceId, w.IsShure) : default).Select(d => new ValueGroup($"wireless:{d.Key.DeviceId}",
                Device(d.Key.DeviceId) ?? (d.Key.IsShure ? "Shure receiver" : "Sennheiser receiver"), [],
                [.. d.GroupBy(v => ((ValueBinding.Wireless)v.Binding).Channel).OrderBy(c => c.Key).Select(c => new ValueGroup($"wireless:{d.Key.DeviceId}:{c.Key}",
                    Channel(d.Key.DeviceId, c.Key)?.Trim() is { Length: > 0 } name ? $"CH {c.Key} · {name}" : $"CH {c.Key}",
                    [.. c.OrderBy(v => Array.IndexOf(ValueBinding.WirelessFields, FieldOf(v))).Select(v => new ValueGroup.Row(v, Field(FieldOf(v))))], []))]))),
            "rosters" => Sorted(all.GroupBy(v => Part(v, 1)).Select(t => new ValueGroup($"roster:{t.Key}", Tab(t.Key) ?? "Roster", [],
                [.. t.GroupBy(v => Part(v, 2)).Select(r => (Number: r.Select(v => RowNumber(v.Name)).FirstOrDefault(n => n is not null), Row: r)).OrderBy(r => r.Number ?? int.MaxValue)
                    .Select(r => new ValueGroup($"roster:{t.Key}:{r.Row.Key}", r.Number is { } n ? $"Row {n}" : "Row",
                        [.. r.Row.OrderBy(v => Part(v, 3) == "json").ThenBy(v => v.Name, StringComparer.CurrentCulture).Select(v => new ValueGroup.Row(v, Part(v, 3) == "json" ? "Whole row (JSON)" : ColumnLabel(v.Name)))], []))]))),
            "proPresenter" => Fields(all, "ProPresenter", [("connected", "Connected"), ("presentation", "Presentation"), ("slide_number", "Slide number"), ("slide_total", "Slide count"),
                ("slide_text", "Slide text"), ("group", "Group")]),
            "transcription" => Fields(all, "Transcription", [("text", "Latest text"), ("source", "Source"), ("final", "Is final"), ("input_level", "Input level")]),
            "consoles" => Sorted(all.GroupBy(v => Part(v, 1)).Select(c => new ValueGroup($"console:{c.Key}", Device(c.Key) ?? "Console",
                [.. c.OrderBy(v => Part(v, 2), StringComparer.Ordinal).ThenBy(v => int.TryParse(Part(v, 3), out int n) ? n : 0)
                    .Select(v => new ValueGroup.Row(v, $"{consoleTypes.GetValueOrDefault(Part(v, 2), Part(v, 2))} {Part(v, 3)}"))], []))),
            "planningCenter" => Sorted(all.GroupBy(v => Part(v, 1)).Select(t => new ValueGroup($"pco:{t.Key}", Tab(t.Key) ?? $"Tab {Short(t.Key)}", [],
                [.. Plan(t.Key, "", "Plan Details", t), .. Plan(t.Key, "live", "Live", t), .. Plan(t.Key, "rundown", "Rundown Items", t), .. Plan(t.Key, "assignment", "Team Assignments", t)]))),
            "computers" or "syncedData" => [.. All(all.Where(v => v.Binding is not ValueBinding.Linked)), .. Sorted(all.Where(v => v.Binding is ValueBinding.Linked).Select(v => (Value: v, From: (ValueBinding.Linked)v.Binding))
                .GroupBy(v => v.From.IsForTab ? v.From.Computer : v.From.Source).Select(c => new ValueGroup($"{category}:{c.Key}", c.First().From.Computer, [], Sorted(c.GroupBy(v => v.From.Kind)
                    .Select(k => new ValueGroup($"{category}:{c.Key}:{k.Key}", KindTitle(k.Key), [.. k.OrderBy(v => v.From.Name, StringComparer.CurrentCultureIgnoreCase).Select(v => new ValueGroup.Row(v.Value, v.From.Name))], []))))))],
            _ => All(all),
        };

        static IReadOnlyList<ValueGroup> All(IEnumerable<SharedValue> some) => some.Select(v => new ValueGroup.Row(v, v.Name)).ToList() is { Count: > 0 } rows ? [new("", "", rows, [])] : [];
    }

    private static string FieldOf(SharedValue value) => ((ValueBinding.Wireless)value.Binding).Field;
    private static string Part(SharedValue value, int index) => ((ValueBinding.System)value.Binding).Key.Split(':').ElementAtOrDefault(index) ?? "";
    private static string Short(string id) => id[..Math.Min(8, id.Length)];
    private static IReadOnlyList<ValueGroup> Sorted(IEnumerable<ValueGroup> groups) =>
        [.. groups.OrderBy(g => g.Title, StringComparer.Create(CultureInfo.CurrentCulture, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering))];

    private IReadOnlyList<ValueGroup> Fields(List<SharedValue> values, string kind, (string Key, string Label)[] fields) =>
        Sorted(values.GroupBy(v => Part(v, 1)).Select(o => new ValueGroup($"{kind}:{o.Key}", Tile(o.Key) is { } tile ? tile.Name ?? $"{kind} · {tile.Tab}" : $"{kind} {Short(o.Key)}",
            [.. o.OrderBy(v => Array.FindIndex(fields, f => f.Key == Part(v, 2)) is >= 0 and var at ? at : 99)
                .Select(v => new ValueGroup.Row(v, fields.FirstOrDefault(f => f.Key == Part(v, 2)).Label ?? Pretty(Part(v, 2))))], [])));

    private static IEnumerable<ValueGroup> Plan(string tab, string kind, string title, IEnumerable<SharedValue> values)
    {
        var some = values.Where(v => (Part(v, 2) is "live" or "rundown" or "assignment" ? Part(v, 2) : "") == kind).ToList();
        if (some.Count == 0) return [];
        string id = $"pco:{tab}:{kind}";
        ValueGroup.Row Row(SharedValue v) => new(v, FieldName(((ValueBinding.System)v.Binding).Key.Split(':')[^1]));
        IReadOnlyList<ValueGroup.Row> Rows(IEnumerable<SharedValue> of) =>
            [.. of.OrderBy(v => Array.IndexOf(pcoFields, ((ValueBinding.System)v.Binding).Key.Split(':')[^1]) is >= 0 and var at ? at : 99).ThenBy(v => v.Name, StringComparer.Ordinal).Select(Row)];
        if (kind is "" or "live") return [new(id, title, Rows(some), [])];
        string? Text(IEnumerable<SharedValue> of, string field) => of.FirstOrDefault(v => ((ValueBinding.System)v.Binding).Key.EndsWith(":" + field, StringComparison.Ordinal))?.Display;
        var items = some.GroupBy(v => kind == "rundown" ? Part(v, 3) : $"{Part(v, 3)}:{Part(v, 4)}").Select(i => (
            Order: Text(i, "order") is { } order && int.TryParse(order, out int n) ? n : int.MaxValue, Team: Text(i, "team") ?? "",
            Group: new ValueGroup($"{id}:{i.Key}", kind == "rundown" ? Text(i, "title") ?? "Item" : $"{Text(i, "position") ?? "Position"} • {Text(i, "person") ?? "Unassigned"}", Rows(i), [])));
        return [new(id, title, [], [.. items.OrderBy(i => i.Order).ThenBy(i => i.Team, StringComparer.CurrentCulture).ThenBy(i => i.Group.Title, StringComparer.CurrentCulture).Select(i => i.Group)])];
    }

    private static string FieldName(string field) => field switch
    {
        "bpm" => "BPM", "ccli" => "CCLI", "is_header" => "Header",
        _ => string.Join(' ', field.Split('_', StringSplitOptions.RemoveEmptyEntries).Select(w => char.ToUpperInvariant(w[0]) + w[1..])),
    };

    private static string AfterRow(string name) => name.LastIndexOf("_row_", StringComparison.Ordinal) is >= 0 and var at ? name[(at + 5)..] : "";
    private static int? RowNumber(string name) => int.TryParse(string.Concat(AfterRow(name).TakeWhile(char.IsDigit)), out int n) ? n : null;
    private static string ColumnLabel(string name) => AfterRow(name).TrimStart("0123456789".ToCharArray()).TrimStart('_') is { Length: > 0 } column ? Pretty(column) : name;

    private static string Pretty(string name)
    {
        string spaced = name.Replace('_', ' ');
        return spaced.Length == 0 ? spaced : char.ToUpperInvariant(spaced[0]) + spaced[1..];
    }
}
