using System.Globalization;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>A rundown column, under the name both apps save it by.</summary>
public sealed record RundownColumn(
    string Name, string Header, double Width, double Min, double Max, double HardMin, bool Wraps, string? ShowKey, bool Shown, string? WidthKey)
{
    private static RundownColumn Col(string name, string header, double width, double min, double max, double hard, bool wraps, string? key = null, bool shown = false) =>
        new(name, header, width, min, max, hard, wraps, key is null ? null : $"showRundown{key}Column", shown,
            key is null ? null : $"rundown{(key == "ServiceTime" ? "Time" : key)}ColumnWidth");

    // Sizes and order match PCORundownColumnWidthKey in Relay for Mac.
    public static readonly RundownColumn
        Time = Col("time", "Time", 80, 56, 180, 40, false, "ServiceTime", true),
        Item = Col("item", "Item", 320, 160, 700, 120, true) with { Shown = true, WidthKey = "rundownItemColumnWidth" },
        Leader = Col("leader", "Leader", 140, 80, 320, 56, true, "Leader"),
        Key = Col("key", "Key", 50, 40, 120, 28, false, "Key", true),
        Type = Col("type", "Type", 70, 54, 160, 40, true, "Type", true),
        Length = Col("length", "Length", 60, 50, 120, 36, false, "Length", true),
        Arrangement = Col("arrangement", "Arrangement", 110, 80, 260, 56, true, "Arrangement"),
        Bpm = Col("bpm", "BPM", 56, 44, 120, 32, false, "BPM"),
        Ccli = Col("ccli", "CCLI", 72, 56, 160, 42, false, "CCLI"),
        Sequence = Col("sequence", "Sequence", 120, 80, 280, 56, true, "Sequence"),
        Notes = Col("notes", "Notes", 180, 100, 420, 84, true, "Notes"),
        MyNotes = Col("myNotes", "My Notes", 200, 100, 420, 84, true, "MyNotes"),
        Description = Col("itemDescription", "Description", 200, 100, 480, 84, true),
        People = Col("people", "People", 200, 100, 480, 84, true),
        Author = Col("author", "Author", 140, 70, 320, 56, true),
        Meter = Col("meter", "Meter", 90, 56, 180, 44, true);

    public static readonly IReadOnlyList<RundownColumn> All =
        [Time, Item, Leader, Key, Type, Length, Arrangement, Bpm, Ccli, Sequence, Notes, MyNotes, Description, People, Author, Meter];

    public string Title => this == Time ? "Service times" : this == MyNotes ? "My notes" : Header;
    public override string ToString() => Name;
}

/// <summary>A rundown tile's settings. Anything missing, or that a newer Relay saved, reads as its usual value.</summary>
public sealed class RundownConfig(JsonObject? json)
{
    public const double SmallestScale = 0.3;
    private readonly JsonObject json = json ?? [];

    /// <summary>These settings, to try something out on.</summary>
    public JsonObject Copy() => (JsonObject)json.DeepClone();

    private bool Flag(string key, bool usual) => json.Bool(key) ?? usual;
    private string One(string key, params string[] known) => json.Str(key) is { } v && known.Contains(v) ? v : known[0];
    private IEnumerable<string> Names(string key) => (json.Arr(key) ?? []).Select(n => (n as JsonValue)?.TryGetValue(out string? s) == true ? s : null).OfType<string>();

    public bool ShowsTitle => Flag("showHeader", true);
    public bool ShowsSummary => Flag("showSummaryLine", true);
    public bool ShowsList => Flag("showRundownList", true);
    public bool ShowsIcons => Flag("showRundownItemTypeIcons", true);
    public bool Dots => json.Str("rundownServiceTimeCellStyle") is "dots" or "timeFirstThenDots";
    public string LeaderStyle => One("rundownLeaderStyle", "fullName", "firstName", "lastName", "initials", "photo");
    public bool LeaderBadges => LeaderStyle is "initials" or "photo";
    public bool LeaderPhotos => Flag("rundownLeaderShowsPhotoWithName", true);
    public string PhotoSource => One("rundownLeaderPhotoSource", "planningCenter", "localFolder", "localThenPlanningCenter");
    public string Marker => One("rundownNowMarkerSource", "off", "pcoLive", "timecode", "pcoLiveThenTimecode");
    public bool FollowsLive => Marker is "pcoLive" or "pcoLiveThenTimecode";
    public bool FollowsTimecode => Marker is "timecode" or "pcoLiveThenTimecode";
    public JsonObject? Timecode => json.Obj("rundownNowMarkerTimecode");
    public bool TimecodeFromStart => json.Str("rundownNowMarkerTimecodeMode") == "fromServiceStart";
    public int TimecodeOffset => Math.Max(0, json.Int("rundownNowMarkerTimecodeOffsetSeconds") ?? 0);
    public bool Compact => json.Str("rundownRowDensity") == "compact";
    public double RowSpacing => Compact ? 0 : 2;
    public double TitleFactor => Compact ? 0.62 : 0.7;
    public string SectionHeaders => One("rundownSectionHeaderStyle", "fullRow", "compact", "hidden");
    public string Overflow => One("rundownOverflowBehavior", "shrink", "scroll", "startAtCurrent");
    public double MinimumScale => Math.Clamp(json.Num("rundownMinimumScale") ?? 0.55, SmallestScale, 1);
    public string? ServiceTimes => json.Str("serviceTimeNames") is { Length: > 0 } times ? times : null;
    public IReadOnlySet<string>? NoteCategories => PcoText.Labels(json.Str("rundownVisibleNoteCategories")) is { Count: > 0 } c ? c.ToHashSet() : null;

    // The summary line

    public static readonly IReadOnlyList<(string Field, string Title)> SummaryFields =
        [("serviceType", "Service"), ("planTitle", "Plan"), ("planDate", "Date"), ("serviceTime", "Time")];

    public IReadOnlyList<string> SummaryOrder
    {
        get
        {
            var usual = SummaryFields.Select(f => f.Field).ToList();
            return Names("summaryLineOrder").Where(usual.Contains).Union(usual).ToList();
        }
    }

    public IReadOnlySet<string> SummaryHidden => Names("summaryLineHidden").ToHashSet();

    // Columns

    public IReadOnlyList<RundownColumn> Order =>
        Names("rundownColumnOrder").Select(n => RundownColumn.All.FirstOrDefault(c => c.Name == n)).OfType<RundownColumn>().Union(RundownColumn.All).ToList();

    public bool Shows(RundownColumn c) =>
        c == RundownColumn.Item || (c.ShowKey is { } key ? Flag(key, c.Shown) : Names("rundownShownExtraColumns").Contains(c.Name));

    public double Width(RundownColumn c) => (c.WidthKey is { } key ? json.Num(key) : json.Obj("rundownExtraColumnWidths")?.Num(c.Name)) ?? c.Width;
    public string WidthMode(RundownColumn c) => json.Obj("rundownColumnWidthModes")?.Str(c.Name) is "auto" or "fill" ? json.Obj("rundownColumnWidthModes")!.Str(c.Name)! : "fixed";
    public bool Wraps(RundownColumn c) => c.Wraps && Names("rundownWrappedColumns").Contains(c.Name);
    public bool HasCustomWidths => RundownColumn.All.Any(c => Width(c) != c.Width);

    // Changes. Usual values are left out, so an untouched tile saves nothing new.

    private void SetNames(string key, IEnumerable<string> names) => json[key] = new JsonArray([.. names.Select(n => (JsonNode)n!)]);

    private void SetListed(string key, string name, bool on) => SetNames(key, on ? Names(key).Union([name]) : Names(key).Where(n => n != name).ToList());

    private void SetEntry(string key, string name, JsonNode? value)
    {
        if (json.Obj(key) is not { } group)
        {
            if (value is null) return;
            json[key] = group = [];
        }
        if (value is null) group.Remove(name);
        else group[name] = value;
    }

    public void SetOrder(IReadOnlyList<RundownColumn> order)
    {
        if (order.SequenceEqual(RundownColumn.All)) json.Remove("rundownColumnOrder");
        else SetNames("rundownColumnOrder", order.Select(c => c.Name).ToList());
    }

    public void Move(RundownColumn c, int to)
    {
        var order = Order.Where(o => o != c).ToList();
        order.Insert(Math.Clamp(to, 0, order.Count), c);
        SetOrder(order);
    }

    public void SetShown(RundownColumn c, bool on)
    {
        if (c.ShowKey is { } key) json[key] = on;
        else if (c != RundownColumn.Item) SetListed("rundownShownExtraColumns", c.Name, on);
    }

    public void SetWidth(RundownColumn c, double width)
    {
        width = Math.Clamp(width, c.Min, c.Max);
        if (c.WidthKey is { } key) json[key] = width;
        else SetEntry("rundownExtraColumnWidths", c.Name, width == c.Width ? null : width);
    }

    public void ResetWidths()
    {
        foreach (var c in RundownColumn.All.Where(c => Width(c) != c.Width)) SetWidth(c, c.Width);
    }

    public void SetWidthMode(RundownColumn c, string mode) => SetEntry("rundownColumnWidthModes", c.Name, mode == "fixed" ? null : mode);
    public void SetWraps(RundownColumn c, bool on) => SetListed("rundownWrappedColumns", c.Name, on);

    /// <summary>Drops a column on another one: it takes that one's place, and the ones between move up or down.</summary>
    public void Drop(RundownColumn c, RundownColumn onto) => Move(c, Order.ToList().IndexOf(onto));

    public void SetSummaryHidden(string field, bool hidden) => SetListed("summaryLineHidden", field, hidden);

    public void MoveSummary(string field, int to)
    {
        var order = SummaryOrder.Where(f => f != field).ToList();
        order.Insert(Math.Clamp(to, 0, order.Count), field);
        SetNames("summaryLineOrder", order);
    }
}

/// <summary>A line of the order of service, from the copy saved in the dashboard.</summary>
public sealed class RundownRow(JsonObject json)
{
    private string Text(string key) => json.Str(key) ?? "";

    public string Id => Text("id");
    public string Title => Text("title");
    public string Type => Text("type");
    public string Key => Text("keyText");
    public string Length => Text("lengthText");
    public string Description => Text("descriptionText");
    public bool IsHeader { get; } = json.Bool("isHeader") ?? false;
    public string LeaderText => Text("leaderText");

    /// <summary>When it starts in each service, and how long it's planned to last.</summary>
    public IEnumerable<KeyValuePair<string, DateTimeOffset>> Starts =>
        from start in json.Obj("startDatesByLabel") ?? [] let at = PcoText.FromSaved(json.Obj("startDatesByLabel")!.Num(start.Key)) where at is not null select KeyValuePair.Create(start.Key, at.Value);
    public int Seconds => Math.Max(0, json.Int("lengthSeconds") ?? 0);

    public IReadOnlyList<PcoLeader> Leaders { get; } =
        (json.Arr("leaders") ?? []).OfType<JsonObject>().Select(PcoLeader.From).Where(l => l.Name.Length > 0).ToList() is { Count: > 0 } saved ? saved
        // Rundowns saved before leaders were kept one by one only have their names.
        : (json.Str("leaderText") ?? "").Split(", ", StringSplitOptions.RemoveEmptyEntries).Select(n => new PcoLeader(n)).ToList();

    /// <summary>When the item starts in the service with this label, or null when it isn't in that service.</summary>
    public string? Time(string label)
    {
        if (json.Obj("timeTextsByLabel") is not { } times) return null;
        if (times.Str(label) is { } exact) return exact;
        string? key = times.Select(t => t.Key).FirstOrDefault(k => PcoText.SameLabel(k, label));
        return key is null ? null : times.Str(key);
    }

    public string NotesText(IReadOnlySet<string>? categories, bool withoutDescription)
    {
        string all = Text("notesText"), description = Description.Trim();
        var saved = json.Obj("noteTextsByCategory");
        if (saved is null or { Count: 0 }) return withoutDescription && all.Trim() == description ? "" : all;
        var notes = saved.Where(c => categories is null || categories.Contains(c.Key)).OrderBy(c => c.Key, PcoSnapshot.Categories)
            .Select(c => KeyValuePair.Create(c.Key, (c.Value as JsonArray ?? []).Select(PcoText.Scalar).OfType<string>()
                .Where(v => !(withoutDescription && c.Key == "General" && v == description)).ToList()));
        return PcoSnapshot.NotesText(notes);
    }

    /// <summary>A plain column's text. Notes, leaders and times are worked out from the tile's settings.</summary>
    public string Cell(RundownColumn c) => c.Name switch
    {
        "key" => Key,
        "type" => Type,
        "length" => Length,
        "arrangement" => Text("arrangementText"),
        "bpm" => Text("bpmText"),
        "ccli" => Text("ccliText"),
        "sequence" => Text("sequenceText"),
        "itemDescription" => Description,
        "people" => string.Join(", ", Leaders.Select(l => l.NameWithRole)),
        "author" => Text("authorText"),
        "meter" => Text("meterText"),
        _ => "",
    };

    /// <summary>The saved rows, unless they're from a plan the tab has since moved on from.</summary>
    public static IReadOnlyList<RundownRow> From(TabModel tab) => tab.Json.Str("pcoSnapshotKey") is { } key && key != PcoSnapshot.Key(tab.Json) ? [] :
        (tab.Json.Arr("pcoCachedRundownRows") ?? []).OfType<JsonObject>().Select(r => new RundownRow(r)).ToList();

    public static IReadOnlyList<string> Categories(TabModel tab) =>
        (tab.Json.Arr("pcoCachedRundownRows") ?? []).OfType<JsonObject>().SelectMany(r => r.Obj("noteTextsByCategory")?.Select(c => c.Key) ?? [])
            .Distinct().Order(PcoSnapshot.Categories).ToList();

    /// <summary>Service times in the order they happen.</summary>
    public static IReadOnlyList<string> SortLabels(IEnumerable<string> labels) => labels
        .Select(l => (Label: l, Time: DateTime.TryParseExact(l.Replace('\u202F', ' '), "h:mm tt", CultureInfo.InvariantCulture, 0, out var t) ? t : DateTime.MaxValue))
        .OrderBy(l => l.Time).ThenBy(l => l.Label, StringComparer.Ordinal).Select(l => l.Label).ToList();

    /// <summary>The rows to draw: no section headers when they're hidden, and nothing before <paramref name="start"/> but its own heading.</summary>
    public static IReadOnlyList<RundownRow> Visible(IReadOnlyList<RundownRow> rows, string? start, bool headers)
    {
        int at = start is null ? -1 : rows.ToList().FindIndex(r => !r.IsHeader && r.Id == start);
        while (at > 0 && rows[at - 1].IsHeader) at--;
        return rows.Skip(Math.Max(0, at)).Where(r => headers || !r.IsHeader).ToList();
    }

    /// <summary>The operator's own note on an item.</summary>
    public static string? MyNote(TabModel tab, string item) => tab.Json.Str("planID") is { } plan
        && tab.Json.Obj("pcoItemNotes")?.Obj("notesByPlanID")?.Obj(plan)?.Str(item) is { Length: > 0 } note ? note : null;

    public static readonly TimeSpan NotesKeptFor = TimeSpan.FromDays(60);

    /// <summary>Saves the note, or forgets it when there's no text. Notes on other plans go once they're 60 days old, as on the Mac.</summary>
    public static void SetMyNote(JsonObject tab, string plan, string item, string text, DateTimeOffset now)
    {
        if (tab.Obj("pcoItemNotes") is not { } store) tab["pcoItemNotes"] = store = [];
        // The Mac can't open a tab where either of these is missing.
        if (store.Obj("notesByPlanID") is not { } notes) store["notesByPlanID"] = notes = [];
        if (store.Obj("updatedAtByPlanID") is not { } dates) store["updatedAtByPlanID"] = dates = [];
        if (notes.Obj(plan) is not { } own) notes[plan] = own = [];
        text = text.Trim().ReplaceLineEndings("\n");
        if (text.Length > 0) own[item] = text;
        else own.Remove(item);
        if (own.Count > 0) dates[plan] = PcoText.ToSaved(now);
        else
        {
            notes.Remove(plan);
            dates.Remove(plan);
        }
        foreach (string other in notes.Select(n => n.Key).Union(dates.Select(d => d.Key)).Where(k => k != plan).ToList())
        {
            if (PcoText.FromSaved(dates.Num(other)) is { } changed && changed >= now - NotesKeptFor) continue;
            notes.Remove(other);
            dates.Remove(other);
        }
    }

    public static string SingleLine(string text) =>
        string.Join(" · ", text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries));
}

/// <summary>Shortens "Mary Ann van der Berg Jr." the way the Leader column shows it.</summary>
public static class PcoName
{
    private static readonly HashSet<string> Suffixes = ["jr", "sr", "ii", "iii", "iv", "phd", "md", "dds", "esq"];
    private static readonly HashSet<string> Particles =
        ["van", "von", "der", "den", "de", "del", "della", "da", "di", "du", "la", "le", "bin", "al", "ter", "ten"];

    private static List<string> Words(string name)
    {
        int depth = 0;
        var clean = new string(name.Select(c =>
        {
            if (c is '(') depth++;
            if (c is ')') depth = Math.Max(0, depth - 1);
            return c is '(' or ')' or ',' || char.IsWhiteSpace(c) ? ' ' : depth == 0 ? c : '\0';
        }).Where(c => c != '\0').ToArray());
        var words = clean.Split(' ', StringSplitOptions.RemoveEmptyEntries).ToList();
        while (words.Count > 1 && Suffixes.Contains(words[^1].ToLowerInvariant().Trim('.'))) words.RemoveAt(words.Count - 1);
        return words;
    }

    public static string First(string name) => Words(name) is [var first, ..] ? first : name.Trim();

    public static string Last(string name)
    {
        var words = Words(name);
        if (words.Count < 2) return words.FirstOrDefault() ?? name.Trim();
        int start = words.Count - 1;
        while (start > 1 && Particles.Contains(words[start - 1])) start--;
        return string.Join(' ', words[start..]);
    }

    /// <summary>Everything before the last name.</summary>
    public static string Given(string name)
    {
        var words = Words(name);
        return words.Count < 2 ? words.FirstOrDefault() ?? "" : string.Join(' ', words[..^Last(name).Split(' ').Length]);
    }

    public static string Initials(string name)
    {
        static string Letter(string word) => StringInfo.GetNextTextElement(word);
        var words = Words(name);
        if (words.Count == 0) return "?";
        if (words.Count == 1) return Letter(words[0]).ToUpperInvariant();
        var last = Last(name).Split(' ');
        return (Letter(words[0]) + Letter(last.FirstOrDefault(w => !Particles.Contains(w)) ?? last[^1])).ToUpperInvariant();
    }

    public static string Show(PcoLeader leader, string style) => leader.IsUnfilled ? style is "initials" or "photo" ? "?" : leader.Name : style switch
    {
        "firstName" => First(leader.Name),
        "lastName" => Last(leader.Name),
        "initials" or "photo" => Initials(leader.Name),
        _ => leader.Name,
    };
}
