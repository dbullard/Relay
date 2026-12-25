using System.Security.Cryptography;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core;

// What computers send each other about tabs they edit together. The names and shapes are the ones in
// SyncedTabModels.swift on the Mac: change both together.

/// <summary>Which of two versions of a shared tab is newer. Every computer has to answer this the same way.</summary>
public readonly record struct TabVersion(long Revision, double EditedAt, string EditedBy) : IComparable<TabVersion>
{
    public int CompareTo(TabVersion other) =>
        Revision != other.Revision ? Revision.CompareTo(other.Revision)
        : EditedAt != other.EditedAt ? EditedAt.CompareTo(other.EditedAt)
        : string.CompareOrdinal(EditedBy, other.EditedBy);

    public static bool operator >(TabVersion a, TabVersion b) => a.CompareTo(b) > 0;
    public static bool operator <(TabVersion a, TabVersion b) => a.CompareTo(b) < 0;

    public JsonObject ToJson() => new() { ["revision"] = Revision, ["editedAt"] = EditedAt, ["editedByDeviceID"] = EditedBy };

    public static TabVersion? From(JsonObject? json) =>
        json?.Long("revision") is { } revision && json.Num("editedAt") is { } at && json.Str("editedByDeviceID") is { } by
            ? new(revision, at, by) : null;
}

/// <summary>One shared tab as a computer lists it for others.</summary>
public sealed record TabManifest(string GroupId, string TabName, string DeviceId, string DeviceName, TabVersion Version, int TileCount, IReadOnlyList<string> ModuleTypes)
{
    public JsonObject ToJson() => new()
    {
        ["groupID"] = GroupId,
        ["tabName"] = TabName,
        ["deviceID"] = DeviceId,
        ["deviceName"] = DeviceName,
        ["version"] = Version.ToJson(),
        ["summary"] = SharedTab.Summary(TileCount, ModuleTypes),
    };

    public static TabManifest? From(JsonNode? node) =>
        node is JsonObject o && o.Str("groupID") is { Length: > 0 } group && o.Str("deviceID") is { } device && TabVersion.From(o.Obj("version")) is { } version
            ? new(group, o.Str("tabName") ?? "", device, o.Str("deviceName") ?? "", version, o.Obj("summary")?.Int("tileCount") ?? 0,
                (o.Obj("summary")?.Arr("moduleTypes") ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : "").ToList())
            : null;
}

/// <summary>A whole shared tab on its way between computers.</summary>
public sealed record TabSnapshot(string GroupId, string TabName, byte[] TabJson, TabVersion Version, string EditedByName)
{
    private const int SchemaVersion = 1;

    /// <summary>The tab inside, or null when it can't be read.</summary>
    public JsonObject? Tab()
    {
        try
        {
            return JsonNode.Parse(TabJson, documentOptions: new JsonDocumentOptions { MaxDepth = 256, AllowDuplicateProperties = false }) is JsonObject tab
                && tab.Arr("tiles") is not null ? tab : null;
        }
        catch (Exception e) when (e is JsonException or ArgumentException or InvalidOperationException) { return null; }
    }

    public static TabSnapshot Of(JsonObject tab) => new(
        SharedTab.Group(tab)!, tab.Str("name") ?? "", SharedTab.Bytes(tab), SharedTab.Version(tab), tab.Str("syncLastEditedByDeviceName") ?? "");

    public JsonObject ToJson() => new()
    {
        ["groupID"] = GroupId,
        ["tabName"] = TabName,
        ["exportedTabJSON"] = Convert.ToBase64String(TabJson),
        ["schemaVersion"] = SchemaVersion,
        ["version"] = Version.ToJson(),
        ["lastEditedByDeviceName"] = EditedByName,
        ["hash"] = Convert.ToHexStringLower(SHA256.HashData(TabJson)),
    };

    public static TabSnapshot? From(JsonNode? node)
    {
        if (node is not JsonObject o || o.Str("groupID") is not { Length: > 0 } group || TabVersion.From(o.Obj("version")) is not { } version) return null;
        try { return new(group, o.Str("tabName") ?? "", Convert.FromBase64String(o.Str("exportedTabJSON") ?? ""), version, o.Str("lastEditedByDeviceName") ?? ""); }
        catch (FormatException) { return null; }
    }
}

/// <summary>The fields a tab carries while computers edit it together.</summary>
public static class SharedTab
{
    public static readonly IReadOnlySet<string> Fields = new HashSet<string>
    {
        "syncGroupID", "syncIsOwner", "syncOwnerDeviceID", "syncOwnerDeviceName", "syncDeviceTargetsEnabled", "syncRevision",
        "syncLastEditedAt", "syncLastEditedByDeviceID", "syncLastEditedByDeviceName", "syncEditStamps",
    };

    private static readonly JsonSerializerOptions Compact = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping, MaxDepth = 256 };
    public static byte[] Bytes(JsonNode node) => JsonSerializer.SerializeToUtf8Bytes(node, Compact);

    public static string? Group(JsonObject tab) => tab.Str("syncGroupID") is { Length: > 0 } id ? id : null;
    public static bool IsOwner(JsonObject tab) => tab.Bool("syncIsOwner") ?? false;
    public static string? OwnerId(JsonObject tab) => tab.Str("syncOwnerDeviceID") is { Length: > 0 } id ? id : null;
    public static string OwnerName(JsonObject tab) => tab.Str("syncOwnerDeviceName") ?? "";

    public static TabVersion Version(JsonObject tab) =>
        new(tab.Long("syncRevision") ?? 0, tab.Num("syncLastEditedAt") ?? 0, tab.Str("syncLastEditedByDeviceID") ?? "");

    public static void SetVersion(JsonObject tab, TabVersion version, string byName)
    {
        tab["syncRevision"] = version.Revision;
        tab["syncLastEditedAt"] = version.EditedAt;
        tab["syncLastEditedByDeviceID"] = version.EditedBy;
        tab["syncLastEditedByDeviceName"] = byName;
    }

    /// <summary>When each computer last edited the tab, in milliseconds.</summary>
    public static Dictionary<string, long> Stamps(JsonObject tab)
    {
        var stamps = new Dictionary<string, long>();
        if (tab.Obj("syncEditStamps") is { } json)
            foreach (var (device, _) in json)
                if (json.Long(device) is { } at) stamps[device] = at;
        return stamps;
    }

    public static void SetStamps(JsonObject tab, IReadOnlyDictionary<string, long> stamps)
    {
        var json = new JsonObject();
        foreach (var (device, at) in stamps.OrderBy(s => s.Key, StringComparer.Ordinal)) json[device] = at;
        tab["syncEditStamps"] = json;
    }

    public static Dictionary<string, long> Newest(IReadOnlyDictionary<string, long> a, IReadOnlyDictionary<string, long> b)
    {
        var all = new Dictionary<string, long>(a);
        foreach (var (device, at) in b) all[device] = Math.Max(at, all.GetValueOrDefault(device));
        return all;
    }

    /// <summary>Starts sharing <paramref name="tab"/> from this computer.</summary>
    public static void Share(JsonObject tab, string deviceId, string deviceName, DateTimeOffset now)
    {
        tab.Remove("lanMirrorShareId");
        tab.Remove("lanMirrorDeviceName");
        tab["syncGroupID"] = Json.NewId();
        tab["syncIsOwner"] = true;
        tab["syncOwnerDeviceID"] = deviceId;
        tab["syncOwnerDeviceName"] = deviceName;
        SetVersion(tab, new(1, Seconds(now), deviceId), deviceName);
        SetStamps(tab, new Dictionary<string, long> { [deviceId] = now.ToUnixTimeMilliseconds() });
    }

    /// <summary>Makes it an ordinary tab again.</summary>
    public static void Leave(JsonObject tab)
    {
        foreach (string field in Fields) tab.Remove(field);
    }

    /// <summary>The tab as another computer sent it, with who shares it and which tab it is here kept.</summary>
    public static JsonObject Applying(TabSnapshot snapshot, JsonObject incoming, JsonObject current)
    {
        var tab = (JsonObject)incoming.DeepClone();
        foreach (string field in new[] { "id", "lanMirrorShareId", "lanMirrorDeviceName", "syncGroupID", "syncIsOwner", "syncOwnerDeviceID" })
            Take(field);
        if (OwnerName(current) != "") Take("syncOwnerDeviceName");
        // The canvas belongs to the computer that shares the tab.
        if (IsOwner(current)) Take("canvasSize");
        SetVersion(tab, snapshot.Version, snapshot.EditedByName);
        return tab;

        void Take(string field)
        {
            if (current[field] is { } value) tab[field] = value.DeepClone();
            else tab.Remove(field);
        }
    }

    public static double Seconds(DateTimeOffset time) => time.ToUnixTimeMilliseconds() / 1000.0;

    public static JsonObject Summary(int tileCount, IEnumerable<string> moduleTypes) =>
        new() { ["tileCount"] = tileCount, ["moduleTypes"] = new JsonArray(moduleTypes.Select(t => (JsonNode)t).ToArray()) };

    /// <summary>The kinds of module on a tab, by the names the Mac uses for them in lists.</summary>
    public static IReadOnlyList<string> ModuleTypes(TabModel tab) => tab.Tiles.SelectMany(t => t.Modules).Select(m => m.Type switch
    {
        "pcoRundown" => "pco",
        "shureWireless" => "shure",
        "sennheiserWireless" => "sennheiser",
        "proPresenter" => "propresenter",
        var type => type,
    }).Where(t => t != "").Distinct().Order(StringComparer.Ordinal).ToList();

    public static TabManifest Manifest(TabModel tab, string deviceId, string deviceName) =>
        new(Group(tab.Json)!, tab.Name, deviceId, deviceName, Version(tab.Json), tab.Tiles.Count(), ModuleTypes(tab));
}

/// <summary>
/// Numbers the edits made here. Undo puts back a tab with the number it had then, and counting on from
/// that could give an edit a lower number than the others already hold; so each counts on from the
/// highest seen.
/// </summary>
public sealed class RevisionLedger
{
    private readonly Dictionary<string, long> highest = [];
    private readonly Dictionary<string, Dictionary<string, long>> stamps = [];

    public void Note(long revision, string group) => highest[group] = Math.Max(revision, highest.GetValueOrDefault(group, revision));

    /// <summary>Call with every version shown here: a later edit replaces that work.</summary>
    public void Hold(JsonObject tab)
    {
        if (SharedTab.Group(tab) is not { } group) return;
        Note(SharedTab.Version(tab).Revision, group);
        stamps[group] = SharedTab.Newest(stamps.GetValueOrDefault(group) ?? [], SharedTab.Stamps(tab));
    }

    public void Forget(string group)
    {
        highest.Remove(group);
        stamps.Remove(group);
    }

    /// <summary>
    /// Marks the tab as edited here. When it doesn't count as an edit (a plan that refreshed itself) it's
    /// sent like any other change, but never stands in the way of someone's work.
    /// </summary>
    public void StampEdit(JsonObject tab, string deviceId, string deviceName, DateTimeOffset now, bool countsAsEdit = true)
    {
        if (SharedTab.Group(tab) is not { } group) return;
        Note(SharedTab.Version(tab).Revision, group);
        SharedTab.SetVersion(tab, new(++highest[group], SharedTab.Seconds(now), deviceId), deviceName);
        if (countsAsEdit)
        {
            var all = SharedTab.Newest(SharedTab.Stamps(tab), stamps.GetValueOrDefault(group) ?? []);
            all[deviceId] = Math.Max(now.ToUnixTimeMilliseconds(), all.GetValueOrDefault(deviceId) + 1);
            SharedTab.SetStamps(tab, all);
        }
        Hold(tab);
    }
}

/// <summary>The last few versions of each shared tab, to find the one another computer's copy was built on.</summary>
public sealed class TabHistory
{
    private const int Limit = 8;
    private readonly Dictionary<string, List<JsonObject>> versions = [];
    /// <summary>The last version received is kept even after many edits here: the others had it.</summary>
    private readonly Dictionary<string, JsonObject> received = [];

    public void Record(JsonObject tab, bool isReceived = false)
    {
        if (SharedTab.Group(tab) is not { } group) return;
        var copy = (JsonObject)tab.DeepClone();
        if (isReceived) received[group] = copy;
        if (!versions.TryGetValue(group, out var list)) versions[group] = list = [];
        if (list.Count > 0 && SameStamps(list[^1], tab)) list[^1] = copy;
        else list.Add(copy);
        if (list.Count > Limit) list.RemoveAt(0);
    }

    public void Forget(string group)
    {
        versions.Remove(group);
        received.Remove(group);
    }

    public int Count(string group) => versions.GetValueOrDefault(group)?.Count ?? 0;

    /// <summary>The newest version holding no edit that either side lacks.</summary>
    public JsonObject? Base(JsonObject local, JsonObject incoming)
    {
        if (SharedTab.Group(local) is not { } group) return null;
        var mine = SharedTab.Stamps(local);
        var theirs = SharedTab.Stamps(incoming);
        IEnumerable<JsonObject> all = (versions.GetValueOrDefault(group) ?? []).AsEnumerable().Reverse();
        if (received.TryGetValue(group, out var last)) all = all.Append(last);
        return all.FirstOrDefault(v => SharedTab.Stamps(v).All(s => mine.GetValueOrDefault(s.Key) >= s.Value && theirs.GetValueOrDefault(s.Key) >= s.Value));
    }

    private static bool SameStamps(JsonObject a, JsonObject b)
    {
        var (x, y) = (SharedTab.Stamps(a), SharedTab.Stamps(b));
        return x.Count == y.Count && x.All(s => y.TryGetValue(s.Key, out long at) && at == s.Value);
    }
}
