using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>A table of people or equipment kept with the dashboard and shared by its tabs.</summary>
public sealed class RosterModel(JsonObject json) : JsonModel(json)
{
    public const string General = "general", Equipment = "equipment", People = "people";
    public const int MostColumns = 12, MostRows = 250;

    /// <summary>The kinds, in the order both apps list them, with what each is for.</summary>
    public static readonly IReadOnlyList<(string Kind, string Title, string Use)> Kinds =
    [
        (General, "General", "General rosters fill Picker tiles."),
        (Equipment, "Equipment", "Equipment rosters use column headers as assignment categories and the column values as the equipment to choose from."),
        (People, "People", "People rosters fill Roster Team Assignments tiles."),
    ];

    private static readonly string[] PeopleColumns = ["Name", "Position", "Team"];

    public string Name { get => Json.Str("name") ?? ""; set => Json["name"] = value; }
    public string Kind { get => Json.Str("kind") ?? General; set => Json["kind"] = value; }

    private JsonArray List(string key)
    {
        if (Json.Arr(key) is { } list) return list;
        var created = new JsonArray();
        Json[key] = created;
        return created;
    }

    public JsonArray ColumnArray => List("columns");
    public JsonArray RowArray => List("rows");
    public IReadOnlyList<RosterColumn> Columns => RosterColumn.From(Json.Arr("columns"));
    public IReadOnlyList<RosterRow> Rows => RosterRow.From(Json.Arr("rows"));

    /// <summary>The columns Roster Team Assignments looks for can't be deleted from a People roster.</summary>
    public bool Keeps(RosterColumn column) => Kind == People && PeopleColumns.Contains(column.Title, StringComparer.CurrentCultureIgnoreCase);

    public void AddColumn(string? title = null)
    {
        if (ColumnArray.Count >= MostColumns) return;
        string id = Relay.Core.Json.NewId();
        ColumnArray.Add(Column(id, title ?? $"Column {ColumnArray.Count + 1}"));
        foreach (var row in Rows) row.Set(id, "");
    }

    public void DeleteColumn(string id)
    {
        if (Columns.FirstOrDefault(c => c.Id == id) is not { } column) return;
        ColumnArray.Remove(column.Json);
        foreach (var row in Rows) row.Clear(id);
    }

    public void AddRow()
    {
        if (RowArray.Count < MostRows) RowArray.Add(Row(Columns.Select(c => (c.Id, ""))));
    }

    private static JsonObject Column(string id, string title) => new() { ["id"] = id, ["title"] = title };

    private static JsonObject Row(IEnumerable<(string Column, string Value)> values) => new()
    {
        ["id"] = Relay.Core.Json.NewId(),
        ["values"] = new JsonObject(values.Select(v => KeyValuePair.Create(v.Column, (JsonNode?)v.Value))),
    };

    public static JsonObject Create(string kind, string name)
    {
        string[] titles = kind switch { People => [.. PeopleColumns, "Notes"], General => ["Column 1"], _ => [] };
        var columns = titles.Select(t => Column(Relay.Core.Json.NewId(), t)).ToList();
        return new JsonObject
        {
            ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["kind"] = kind,
            ["rows"] = kind == Equipment ? new JsonArray() : new JsonArray(Row(columns.Select(c => (c.Str("id")!, "")))),
            ["columns"] = new JsonArray([.. columns]),
        };
    }

    /// <summary>Takes in a table from a file, up to the limits. Replacing drops what was here; appending adds new columns after it.</summary>
    public void Import(IReadOnlyList<string> titles, IEnumerable<IReadOnlyList<string>> rows, bool replace)
    {
        if (replace)
        {
            ColumnArray.Clear();
            RowArray.Clear();
        }
        var before = Columns;
        var added = titles.Take(MostColumns - before.Count).Select(t => (Id: Relay.Core.Json.NewId(), Title: t)).ToList();
        foreach (var (id, title) in added)
        {
            ColumnArray.Add(Column(id, title));
            foreach (var row in Rows) row.Set(id, "");
        }
        foreach (var values in rows.Take(MostRows - RowArray.Count).ToList())
            RowArray.Add(Row(before.Select(c => (c.Id, "")).Concat(added.Select((c, i) => (c.Id, i < values.Count ? values[i] : "")))));
    }
}

public sealed class RosterColumn(JsonObject json) : JsonModel(json)
{
    public string Title { get => Json.Str("title") ?? ""; set => Json["title"] = value; }
    public static IReadOnlyList<RosterColumn> From(JsonArray? list) => (list ?? []).OfType<JsonObject>().Select(c => new RosterColumn(c)).ToList();
}

public sealed class RosterRow(JsonObject json) : JsonModel(json)
{
    private string? Key(string column) => Json.Obj("values")?.FirstOrDefault(v => Relay.Core.Json.SameId(v.Key, column)).Key;

    /// <summary>What's in a column, without the spaces around it.</summary>
    public string Value(string? column) => Raw(column).Trim();
    public string Raw(string? column) => column is not null && Key(column) is { } key ? Json.Obj("values")!.Str(key) ?? "" : "";

    public void Set(string column, string value)
    {
        if (Json.Obj("values") is not { } values) Json["values"] = values = [];
        values[Key(column) ?? column] = value;
    }

    public void Clear(string column)
    {
        if (Key(column) is { } key) Json.Obj("values")!.Remove(key);
    }

    public static IReadOnlyList<RosterRow> From(JsonArray? list) => (list ?? []).OfType<JsonObject>().Select(r => new RosterRow(r)).ToList();
}

/// <summary>The dashboard's rosters, which tabs use them and which each tab uses by default.</summary>
public static class Rosters
{
    /// <summary>Everything about rosters that a tab saves.</summary>
    private static readonly string[] TabKeys =
        ["attachedRosterIDs", "defaultGeneralRosterID", "defaultEquipmentRosterID", "defaultPeopleRosterID", "rosterColumns", "rosterRows"];

    public static IReadOnlyList<RosterModel> In(DashboardFile file) =>
        (file.Root.Arr("rosters") ?? []).OfType<JsonObject>().Select(r => new RosterModel(r)).ToList();

    public static RosterModel? Find(DashboardFile file, string? id) => In(file).FirstOrDefault(r => Json.SameId(r.Id, id));

    private static string DefaultKey(string kind) => kind switch
    {
        RosterModel.Equipment => "defaultEquipmentRosterID", RosterModel.People => "defaultPeopleRosterID", _ => "defaultGeneralRosterID",
    };

    public static bool IsAttached(TabModel tab, string roster) => Attached(tab).Any(id => Json.SameId(id, roster));

    private static IEnumerable<string> Attached(TabModel tab) =>
        (tab.Json.Arr("attachedRosterIDs") ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : "").Where(s => s.Length > 0);

    public static bool IsDefault(TabModel tab, RosterModel roster) => Json.SameId(tab.Json.Str(DefaultKey(roster.Kind)), roster.Id);

    /// <summary>The roster a tab uses for this kind: its default, or else the first one attached to it.</summary>
    public static RosterModel? For(DashboardFile file, TabModel tab, string kind)
    {
        var all = In(file).Where(r => r.Kind == kind).ToList();
        return all.FirstOrDefault(r => IsDefault(tab, r)) ?? all.FirstOrDefault(r => IsAttached(tab, r.Id));
    }

    public static void Attach(TabModel tab, string roster, bool attached)
    {
        var ids = Attached(tab).Where(id => !Json.SameId(id, roster)).ToList();
        if (attached) ids.Add(roster);
        tab.Json["attachedRosterIDs"] = new JsonArray([.. ids.Select(id => (JsonNode)id!)]);
        if (attached) return;
        foreach (var (kind, _, _) in RosterModel.Kinds)
            if (Json.SameId(tab.Json.Str(DefaultKey(kind)), roster)) tab.Json.Remove(DefaultKey(kind));
    }

    public static void SetDefault(TabModel tab, RosterModel roster, bool on)
    {
        if (on)
        {
            if (!IsAttached(tab, roster.Id)) Attach(tab, roster.Id, true);
            tab.Json[DefaultKey(roster.Kind)] = roster.Id;
        }
        else if (IsDefault(tab, roster)) tab.Json.Remove(DefaultKey(roster.Kind));
    }

    /// <summary>Adds an empty roster that every tab can use. Its name is one nothing else has.</summary>
    public static RosterModel Add(DashboardFile file, string kind)
    {
        string title = $"{RosterModel.Kinds.First(k => k.Kind == kind).Title} Roster", name = title;
        var names = In(file).Select(r => r.Name.Trim()).ToHashSet(StringComparer.CurrentCultureIgnoreCase);
        for (int i = 2; names.Contains(name); i++) name = $"{title} {i}";
        if (file.Root.Arr("rosters") is not { } rosters) file.Root["rosters"] = rosters = [];
        var roster = new RosterModel(RosterModel.Create(kind, name));
        rosters.Add(roster.Json);
        foreach (var tab in Editable(file)) Attach(tab, roster.Id, true);
        return roster;
    }

    public static void Delete(DashboardFile file, RosterModel roster)
    {
        file.Root.Arr("rosters")?.Remove(roster.Json);
        foreach (var tab in Editable(file).Where(t => IsAttached(t, roster.Id))) Attach(tab, roster.Id, false);
    }

    /// <summary>A roster of another kind can't stay the default for the kind it was.</summary>
    public static void SetKind(DashboardFile file, RosterModel roster, string kind)
    {
        if (roster.Kind == kind) return;
        foreach (var tab in Editable(file)) SetDefault(tab, roster, false);
        roster.Kind = kind;
    }

    /// <summary>Tabs this app may write to. A linked one is shared with another computer.</summary>
    public static IEnumerable<TabModel> Editable(DashboardFile file) => file.Tabs.Where(t => !t.IsLinked);

    /// <summary>Puts the rosters, and what each tab says about them, from a copy that was being edited.</summary>
    public static void Take(DashboardFile file, DashboardFile edited)
    {
        file.Root["rosters"] = (edited.Root.Arr("rosters") ?? []).DeepClone();
        foreach (var tab in Editable(file))
        {
            if (edited.Tabs.FirstOrDefault(t => Json.SameId(t.Id, tab.Id)) is not { } from) continue;
            foreach (string key in TabKeys)
            {
                if (from.Json[key] is { } value) tab.Json[key] = value.DeepClone();
                else tab.Json.Remove(key);
            }
            // Older Picker tiles read the tab's own copy of its general roster.
            if (tab.Json.Str("defaultGeneralRosterID") is { } id && Find(file, id) is { } general)
            {
                tab.Json["rosterColumns"] = general.ColumnArray.DeepClone();
                tab.Json["rosterRows"] = general.RowArray.DeepClone();
            }
        }
    }

    public static bool Same(DashboardFile a, DashboardFile b) =>
        JsonNode.DeepEquals(a.Root["rosters"], b.Root["rosters"])
        && a.Tabs.Zip(b.Tabs).All(t => TabKeys.All(k => JsonNode.DeepEquals(t.First.Json[k], t.Second.Json[k])));
}

/// <summary>What a Picker tile shows: one value from a roster.</summary>
public sealed record PickerValue(string Text, string? Column, int? Row, string? Hint)
{
    /// <summary>The columns and rows a Picker chooses from: the roster itself, the copy the tile keeps, or the tab's own.</summary>
    public static (IReadOnlyList<RosterColumn> Columns, IReadOnlyList<RosterRow> Rows) Source(DashboardFile? file, TabModel tab, JsonObject settings)
    {
        if (settings.Str("selectedRosterID") is { } id)
        {
            if (file is not null && Rosters.Find(file, id) is { } roster) return (roster.Columns, roster.Rows);
            if (settings.Arr("cachedRosterColumns") is { Count: > 0 } saved) return (RosterColumn.From(saved), RosterRow.From(settings.Arr("cachedRosterRows")));
        }
        return (RosterColumn.From(tab.Json.Arr("rosterColumns")), RosterRow.From(tab.Json.Arr("rosterRows")));
    }

    public static PickerValue From(DashboardFile? file, TabModel tab, JsonObject settings)
    {
        const string choose = "Choose a column and row in this tile's settings.";
        var (columns, rows) = Source(file, tab, settings);
        var column = columns.FirstOrDefault(c => Json.SameId(c.Id, settings.Str("selectedColumnID")));
        int at = rows.ToList().FindIndex(r => Json.SameId(r.Id, settings.Str("selectedRowID")));
        int? row = at < 0 ? null : at + 1;
        if (columns.Count == 0) return new("No roster columns", null, null, "Add columns and rows in Rosters.");
        if (rows.Count == 0) return new("No roster rows", null, null, "Add columns and rows in Rosters.");
        if (column is null) return new("Choose a column", null, row, choose);
        if (row is null) return new("Choose a row", column.Title, null, choose);
        return rows[at].Value(column.Id) is { Length: > 0 } text ? new(text, column.Title, row, null)
            : new("No value", column.Title, row, "This row has nothing in that column.");
    }
}

/// <summary>One person on a Roster Team Assignments tile.</summary>
public sealed record RosterPerson(string Id, string Name, string Position, string? Team, string? Notes);

/// <summary>The settings of a Roster Team Assignments tile, and the people they lead to.</summary>
public sealed class RosterTeam(JsonObject? config)
{
    private readonly JsonObject json = config ?? [];

    public static readonly (string, string)[] Sorts = [("rosterOrder", "Roster order"), ("position", "Position"), ("personName", "Person"), ("teamName", "Team")];
    /// <summary>What each column is for: the setting that names it, and the title it has when nothing is set.</summary>
    public static readonly (string Key, string Title, bool Optional)[] Columns =
        [("nameColumnID", "Name", false), ("positionColumnID", "Position", false), ("teamColumnID", "Team", true), ("notesColumnID", "Notes", true)];

    public string? RosterId => json.Str("selectedRosterID");
    public string Sort => json.Str("sortMode") ?? "rosterOrder";
    public bool Groups => json.Bool("groupByTeam") ?? false;
    public bool ShowsTitle => json.Bool("showHeader") ?? true;
    public bool ShowsAvatars => json.Obj("extras")?.Bool("showPersonAvatars") ?? false;

    /// <summary>The roster the tile is set to, from this dashboard's own.</summary>
    public RosterModel? RosterHere(DashboardFile file, TabModel tab) => RosterId is { } id
        ? Rosters.Find(file, id) is { Kind: RosterModel.People } chosen ? chosen : null
        : Rosters.For(file, tab, RosterModel.People) ?? Rosters.In(file).FirstOrDefault(r => r.Kind == RosterModel.People);

    /// <summary>
    /// The roster to show. A tab linked to another computer shows the copy that came with it, so every computer
    /// shows the same people. A roster that isn't here is never swapped for another.
    /// </summary>
    public RosterModel? Roster(DashboardFile file, TabModel tab)
    {
        var copy = json.Obj("rosterCopy") is { } saved && saved.Obj("roster") is { } roster
            && (saved.Str("selection") is null ? RosterId is null : Json.SameId(saved.Str("selection"), RosterId)) ? new RosterModel(roster) : null;
        bool linked = !string.IsNullOrEmpty(tab.Json.Str("syncGroupID"));
        if (copy is null) return linked && tab.Json.Bool("syncIsOwner") != true && RosterId is null ? null : RosterHere(file, tab);
        return linked || Rosters.Find(file, copy.Id) is null ? copy : RosterHere(file, tab);
    }

    public string? ColumnId(string key, string title, RosterModel roster) =>
        (roster.Columns.FirstOrDefault(c => Json.SameId(c.Id, json.Str(key))) ?? roster.Columns.FirstOrDefault(c => PcoText.Same(c.Title, title)))?.Id;

    public IReadOnlyList<RosterPerson> People(RosterModel roster)
    {
        var ids = Columns.Select(c => ColumnId(c.Key, c.Title, roster)).ToList();
        static string? Some(string s) => s.Length > 0 ? s : null;
        var people = roster.Rows.Select(r => new RosterPerson(r.Id, r.Value(ids[0]), r.Value(ids[1]), Some(r.Value(ids[2])), Some(r.Value(ids[3]))));
        var order = StringComparer.CurrentCultureIgnoreCase;
        return (Sort switch
        {
            "position" => people.OrderBy(p => p.Position, order),
            "personName" => people.OrderBy(p => p.Name, order),
            "teamName" => people.OrderBy(p => p.Team ?? "", order),
            _ => people,
        }).ToList();
    }
}
