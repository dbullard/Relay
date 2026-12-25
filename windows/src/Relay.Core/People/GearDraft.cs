using System.Text.Json.Nodes;

namespace Relay.Core;

public enum GearSource { Mic, Iem, Roster, Text }

/// <summary>A wireless channel that can be given to someone.</summary>
public sealed record GearChannel(string Vendor, string DeviceId, string Device, int Channel, string? Name, bool IsIem)
{
    public string Label => Name is { Length: > 0 } ? Name : $"{Device} CH {Channel}";

    public JsonObject Item()
    {
        var wireless = new JsonObject { ["vendor"] = Vendor, ["deviceID"] = DeviceId, ["channelIndex"] = Channel, ["deviceName"] = Device };
        if (Name is { Length: > 0 }) wireless["channelName"] = Name;
        return new() { ["kind"] = "wireless", ["wireless"] = wireless };
    }

    public bool Is(JsonObject wireless) => wireless.Str("vendor") == Vendor && Json.SameId(wireless.Str("deviceID"), DeviceId) && wireless.Int("channelIndex") == Channel;
}

/// <summary>A type of gear: a mic, an in-ear channel, a column of the equipment roster, or notes.</summary>
public sealed record GearType(string Id, string Title, GearSource Source, string Hint, IReadOnlyList<(string Name, JsonObject Item)> Choices)
{
    public string Short => Id == GearItem.Mic ? "Mic" : Title;

    /// <summary>In the order they're shown.</summary>
    public static IReadOnlyList<GearType> All(RosterModel? equipment)
    {
        var types = new List<GearType> { new(GearItem.Mic, "Microphone", GearSource.Mic, "Choose mic", []), new(GearItem.Iem, "IEM", GearSource.Iem, "Choose IEM", []) };
        foreach (var column in equipment?.Columns ?? [])
        {
            var values = equipment!.Rows.Select(r => (Row: r, Value: r.Value(column.Id))).Where(v => v.Value.Length > 0).DistinctBy(v => v.Value.ToLowerInvariant());
            types.Add(new($"roster.{column.Id.ToUpperInvariant()}", column.Title, GearSource.Roster, $"Choose {column.Title}", [.. values.Select(v => (v.Value, new JsonObject
            {
                ["kind"] = "rosterColumn", ["columnID"] = column.Id, ["columnTitle"] = column.Title, ["rowID"] = v.Row.Id, ["text"] = v.Value,
            }))]));
        }
        types.Add(new(GearItem.Notes, "Notes", GearSource.Text, "Enter assignment note", []));
        return types;
    }

    public static GearType Unknown(string id) => new(id, new GearItem(new JsonObject { ["assignmentTypeID"] = id }).Title, GearSource.Text, "Enter value", []);
}

public enum GearBoxKind { Gear, Empty, TurnedOff, Text }

/// <summary>One box in a person's or position's row. <paramref name="Own"/> is a choice made for this person, or for the position itself.</summary>
public sealed record GearBox(GearType Type, GearBoxKind Kind, GearItem? Item = null, bool Own = false, GearItem? Usual = null);

/// <summary>
/// A copy of a tile's gear being edited, kept apart from the dashboard until it's saved. The rules are those of the
/// Gear sheet in Relay for Mac.
/// </summary>
public sealed class GearDraft
{
    public JsonObject Extras { get; }
    private JsonObject People => Extras.Obj("byKey")!;
    private JsonObject Positions => Extras.Obj("roleRulesByPosition")!;

    public GearDraft(JsonObject? extras)
    {
        var holder = new JsonObject();
        if (extras is not null) holder["teamExtras"] = extras.DeepClone();
        Extras = TeamGear.Extras(holder);
        holder.Remove("teamExtras");
        foreach (var group in new[] { People, Positions })
            foreach (var entry in group.Select(p => p.Value).OfType<JsonObject>()) Modernize(entry);
    }

    /// <summary>Turns the one mic and one in-ear channel of older dashboards into entries of the list.</summary>
    private static void Modernize(JsonObject entry)
    {
        var list = entry.Arr("assignments") ?? [];
        foreach (string type in new[] { GearItem.Mic, GearItem.Iem })
        {
            if (entry.Obj(type) is { } wireless && !list.OfType<JsonObject>().Select(a => new GearItem(a)).Any(a => a.Type == type && a.IsSet))
                list.Add(Assignment(type, new JsonObject { ["kind"] = "wireless", ["wireless"] = wireless.DeepClone() }));
            entry.Remove(type);
        }
        if (list.Parent is null) entry["assignments"] = list;
    }

    private static JsonObject Assignment(string type, JsonObject? item)
    {
        var assignment = new JsonObject { ["id"] = Json.NewId(), ["assignmentTypeID"] = type };
        if (item is not null) assignment["itemRef"] = item.Parent is null ? item : item.DeepClone();
        return assignment;
    }

    private static JsonObject Entry(JsonObject group, string key)
    {
        if (group.Obj(key) is not { } entry) group[key] = entry = [];
        entry["assignments"] ??= new JsonArray();
        return entry;
    }

    private static void Put(JsonObject entry, string type, string? replacing, JsonObject? item)
    {
        var list = entry.Arr("assignments")!;
        if (replacing is not null && list.OfType<JsonObject>().FirstOrDefault(a => Json.SameId(a.Str("id"), replacing)) is { } old)
        {
            old["assignmentTypeID"] = type;
            if (item is null) old.Remove("itemRef");
            else old["itemRef"] = item.DeepClone();
        }
        else list.Add(Assignment(type, item));
    }

    private static void Drop(JsonObject entry, Func<JsonObject, bool> which)
    {
        var list = entry.Arr("assignments")!;
        foreach (var gone in list.OfType<JsonObject>().Where(which).ToList()) list.Remove(gone);
    }

    private static List<string> Off(JsonObject? entry) =>
        (entry?.Arr("suppressedTypeIDs") ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : null).OfType<string>().Distinct().ToList();

    private static void SetOff(JsonObject entry, string type, bool off)
    {
        var types = Off(entry).Where(t => t != type).ToList();
        if (off) types.Add(type);
        if (types.Count == 0) entry.Remove("suppressedTypeIDs");
        else entry["suppressedTypeIDs"] = new JsonArray([.. types.Select(t => (JsonNode)t)]);
    }

    /// <summary>Keeps an entry only while it says something. It can also hold where the person's picture sits.</summary>
    private static bool IsEmpty(JsonObject entry) => entry.Arr("assignments")!.Count == 0 && Off(entry).Count == 0 && entry.Str("personID") is null
        && !(entry.Obj("imagePlacement") is { } p && ((p.Num("scale") ?? 1) != 1 || (p.Num("offsetX") ?? 0) != 0 || (p.Num("offsetY") ?? 0) != 0));

    private void Tidy(string person)
    {
        if (People.Obj(person) is { } entry && IsEmpty(entry)) People.Remove(person);
    }

    // People

    /// <summary>Gives someone gear of their own. It turns the type back on if they had it off.</summary>
    public void SetPerson(TeamMember m, string type, string? replacing, JsonObject? item)
    {
        var entry = Entry(People, m.Key);
        SetOff(entry, type, false);
        Put(entry, type, replacing, item);
    }

    /// <summary>Drops someone's own choices of this type, so their position's applies again.</summary>
    public void UsePosition(TeamMember m, string type)
    {
        if (People.Obj(m.Key) is null) return;
        var entry = Entry(People, m.Key);
        Drop(entry, a => a.Str("assignmentTypeID") == type);
        SetOff(entry, type, false);
        Tidy(m.Key);
    }

    /// <summary>Gives someone none of this type, whatever their position has.</summary>
    public void TurnOff(TeamMember m, string type)
    {
        var entry = Entry(People, m.Key);
        Drop(entry, a => a.Str("assignmentTypeID") == type);
        SetOff(entry, type, true);
    }

    public void SetPersonText(TeamMember m, string type, string text) =>
        SetPerson(m, type, TeamGear.PersonEntry(Extras, m)?.Arr("assignments")?.OfType<JsonObject>().FirstOrDefault(a => a.Str("assignmentTypeID") == type)?.Str("id"), Text(text));

    private static JsonObject? Text(string text) => text.Length == 0 ? null : new() { ["kind"] = "text", ["text"] = text };

    // Positions

    public void SetPosition(string position, string type, string? replacing, JsonObject? item) => Put(Entry(Positions, TeamGear.Normal(position)), type, replacing, item);

    public void RemovePosition(string position, string id)
    {
        string key = TeamGear.Normal(position);
        if (Positions.Obj(key) is null) return;
        var entry = Entry(Positions, key);
        Drop(entry, a => Json.SameId(a.Str("id"), id));
        if (entry.Arr("assignments")!.Count == 0) Positions.Remove(key);
    }

    public void SetPositionText(string position, string type, string text) =>
        SetPosition(position, type, TeamGear.PositionEntry(Extras, position)?.Arr("assignments")?.OfType<JsonObject>().FirstOrDefault(a => a.Str("assignmentTypeID") == type)?.Str("id"), Text(text));

    // Everything

    public bool HasGear => Positions.Count > 0 || People.Select(p => p.Value).OfType<JsonObject>().Any(e => e.Arr("assignments") is { Count: > 0 } || Off(e).Count > 0);

    /// <summary>Removes all gear and keeps where people's pictures sit.</summary>
    public void Clear()
    {
        Positions.Clear();
        foreach (string key in People.Select(p => p.Key).ToList())
        {
            var entry = Entry(People, key);
            entry["assignments"] = new JsonArray();
            entry.Remove("suppressedTypeIDs");
            Tidy(key);
        }
    }

    /// <summary>What to save: the draft without the boxes left empty.</summary>
    public JsonObject Finished()
    {
        foreach (var group in new[] { People, Positions })
            foreach (var (key, node) in group.ToList())
            {
                if (node is not JsonObject entry) continue;
                Drop(entry, a => !new GearItem(a).IsSet);
                if (IsEmpty(entry)) group.Remove(key);
            }
        return Extras;
    }

    public bool Uses(string type) => new[] { People, Positions }.SelectMany(g => g.Select(p => p.Value)).OfType<JsonObject>()
        .Any(e => e.Arr("assignments")?.OfType<JsonObject>().Any(a => a.Str("assignmentTypeID") == type) == true);

    // Boxes

    /// <param name="always">Types that show a box even when there's nothing in it.</param>
    public IReadOnlyList<GearBox> For(TeamMember m, IReadOnlyList<GearType> types, IReadOnlyList<string> always)
    {
        var entry = TeamGear.PersonEntry(Extras, m);
        var usual = TeamGear.Saved(TeamGear.PositionEntry(Extras, m.Position), m.Position);
        GearItem? Usual(string type) => usual.FirstOrDefault(u => u.Type == type);
        var boxes = TeamGear.For(Extras, m).Select(g => new GearBox(Find(types, g.Type), GearBoxKind.Gear, g, g.FromPosition is null, Usual(g.Type))).ToList();
        foreach (var item in (entry?.Arr("assignments") ?? []).OfType<JsonObject>().Select(a => new GearItem(a)))
            if (!item.IsSet && boxes.All(b => b.Type.Id != item.Type) && Find(types, item.Type) is { Source: GearSource.Text } type) boxes.Add(new(type, GearBoxKind.Text, item, true));
        foreach (string off in Off(entry))
            if (Usual(off) is { } hidden) boxes.Add(new(Find(types, off), GearBoxKind.TurnedOff, hidden, false, hidden));
        return Order(boxes, types, always);
    }

    public IReadOnlyList<GearBox> For(string position, IReadOnlyList<GearType> types, IReadOnlyList<string> always) =>
        Order((TeamGear.PositionEntry(Extras, position)?.Arr("assignments") ?? []).OfType<JsonObject>().Select(a => new GearItem(a, position))
            .Select(g => (Item: g, Type: Find(types, g.Type))).Where(g => g.Item.IsSet || g.Type.Source == GearSource.Text)
            .Select(g => new GearBox(g.Type, g.Item.IsSet ? GearBoxKind.Gear : GearBoxKind.Text, g.Item, true)).ToList(), types, always);

    private static List<GearBox> Order(List<GearBox> boxes, IReadOnlyList<GearType> types, IReadOnlyList<string> always)
    {
        boxes.AddRange(always.Where(id => boxes.All(b => b.Type.Id != id)).Select(id => new GearBox(Find(types, id), GearBoxKind.Empty)).ToList());
        int At(GearBox box) => types.ToList().FindIndex(t => t.Id == box.Type.Id) is >= 0 and var i ? i : int.MaxValue;
        return [.. boxes.OrderBy(At)];
    }

    private static GearType Find(IReadOnlyList<GearType> types, string id) => types.FirstOrDefault(t => t.Id.Equals(id, StringComparison.OrdinalIgnoreCase)) ?? GearType.Unknown(id);
}
