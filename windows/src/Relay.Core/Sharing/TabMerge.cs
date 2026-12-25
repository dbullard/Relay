using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>Compares tabs written by different apps, where the same value can be written in different ways.</summary>
public static class TabCompare
{
    /// <summary>What Planning Center fills in by itself. A change to these isn't anyone's edit.</summary>
    private static readonly HashSet<string> Automatic =
    [
        "pcoPositionAssignments", "pcoAllPositionAssignments", "pcoPositionAssignmentCandidates", "pcoTeamPositionsByTeamName",
        "pcoPositionToTeamName", "pcoRundownSnapshotTitles", "pcoSnapshotKey", "pcoCachedRundownRows", "pcoCachedTeamAssignments",
        "pcoServiceWindows", "rosterCopy",
    ];

    private static readonly HashSet<string> NotContent = [.. SharedTab.Fields, "id", "lanMirrorShareId", "lanMirrorDeviceName", "canvasSize"];

    /// <summary>Nothing, an empty list and a missing value are the same; so are 1 and 1.0.</summary>
    public static bool Same(JsonNode? a, JsonNode? b, bool editsOnly = false)
    {
        if (ReferenceEquals(a, b)) return true;
        if (IsEmpty(a) || IsEmpty(b)) return IsEmpty(a) && IsEmpty(b);
        switch (a, b)
        {
            case (JsonObject x, JsonObject y):
                return x.All(p => Skips(p.Key, editsOnly) || Same(p.Value, y[p.Key], editsOnly))
                    && y.All(p => Skips(p.Key, editsOnly) || x.ContainsKey(p.Key) || IsEmpty(p.Value));
            case (JsonArray x, JsonArray y):
                return x.Count == y.Count && x.Zip(y).All(p => Same(p.First, p.Second, editsOnly));
            case (JsonValue x, JsonValue y):
                if (Json.Num(x) is { } n && Json.Num(y) is { } m) return n == m;
                if (x.TryGetValue(out string? s) && y.TryGetValue(out string? t)) return s == t || (Guid.TryParse(s, out var g) && Guid.TryParse(t, out var h) && g == h);
                return JsonNode.DeepEquals(x, y);
            default:
                return false;
        }
    }

    /// <summary>Whether two tabs show the same thing, whoever shares them and whichever version they are.</summary>
    public static bool SameTab(JsonObject a, JsonObject b, bool editsOnly = false) => SameKeys(a, b, editsOnly, k => NotContent.Contains(k));

    /// <summary>The same without the tiles: the tab's own settings.</summary>
    public static bool SameSettings(JsonObject a, JsonObject b) => SameKeys(a, b, true, k => k == "tiles" || NotContent.Contains(k));

    private static bool SameKeys(JsonObject a, JsonObject b, bool editsOnly, Func<string, bool> skip) =>
        a.Select(p => p.Key).Union(b.Select(p => p.Key)).All(k => skip(k) || Skips(k, editsOnly) || Same(a[k], b[k], editsOnly));

    private static bool Skips(string key, bool editsOnly) => editsOnly && Automatic.Contains(key);

    /// <summary>
    /// <paramref name="other"/> with what <paramref name="longer"/> adds to <paramref name="from"/>, or null when
    /// longer changes anything instead of only adding, or adds what other has differently. Relay for Mac writes
    /// every setting when it sends a tab, also ones nobody touched, and those must not count as a change to a tile.
    /// </summary>
    public static JsonObject? WithAdditions(JsonObject from, JsonObject longer, JsonObject other)
    {
        var result = (JsonObject)other.DeepClone();
        return Add(from, longer, result) ? result : null;

        static bool Add(JsonObject from, JsonObject longer, JsonObject into)
        {
            if (from.Any(p => !IsEmpty(p.Value) && IsEmpty(longer[p.Key]) && !Skips(p.Key, true))) return false;
            foreach (var (key, value) in longer)
            {
                if (IsEmpty(value) || Same(value, from[key], true)) continue;
                if (IsEmpty(from[key]))
                {
                    if (IsEmpty(into[key])) into[key] = value!.DeepClone();
                    else if (!Same(into[key], value, true)) return false;
                }
                else if (value is JsonObject l && from[key] is JsonObject f && into[key] is JsonObject i)
                {
                    if (!Add(f, l, i)) return false;
                }
                else if (value is JsonArray la && from[key] is JsonArray fa && into[key] is JsonArray ia && la.Count == fa.Count && ia.Count == fa.Count)
                {
                    for (int n = 0; n < la.Count; n++)
                    {
                        if (Same(la[n], fa[n], true)) continue;
                        if (la[n] is not JsonObject lo || fa[n] is not JsonObject fo || ia[n] is not JsonObject io) return false;
                        if (!Json.SameId(lo.Str("id") ?? "", io.Str("id") ?? "") || !Add(fo, lo, io)) return false;
                    }
                }
                else return false;
            }
            return true;
        }
    }

    public static bool IsEmpty(JsonNode? node) => node switch
    {
        null => true,
        JsonObject o => o.All(p => IsEmpty(p.Value)),
        JsonArray a => a.Count == 0,
        JsonValue v => v.GetValueKind() == JsonValueKind.Null || (v.TryGetValue(out string? s) && s == ""),
        _ => false,
    };
}

/// <summary>What another computer's version replaced here.</summary>
public sealed record ReplacedWork(IReadOnlyList<string> TileIds, bool TabSettings, bool IsWholeTab = false)
{
    public static readonly ReplacedWork None = new([], false), WholeTab = new([], true, true);
    public bool IsEmpty => TileIds.Count == 0 && !TabSettings && !IsWholeTab;
}

/// <summary>
/// Combines two versions of a tab that two computers changed at the same moment, tile by tile. The same
/// rules as SyncedTabMerge on the Mac, so both computers end up with the same tab.
/// </summary>
public static class TabMerge
{
    public sealed record Result(JsonObject Tab, ReplacedWork Replaced, bool KeptLocalWork);

    /// <summary>Whether the incoming version would throw away an edit made here.</summary>
    public static bool HasOwnWork(JsonObject local, JsonObject incoming, string thisDevice)
    {
        var (mine, theirs) = (SharedTab.Stamps(local), SharedTab.Stamps(incoming));
        return mine.Count > 0 && theirs.Count > 0 && mine.GetValueOrDefault(thisDevice) > theirs.GetValueOrDefault(thisDevice);
    }

    public static Result Merge(JsonObject from, JsonObject local, JsonObject incoming)
    {
        bool localChanged = !TabCompare.SameSettings(local, from);
        bool incomingChanged = !TabCompare.SameSettings(incoming, from) && AddsSettings(from, incoming, local) is null;
        var tab = (JsonObject)(localChanged && !incomingChanged ? local : incoming).DeepClone();
        bool settingsReplaced = localChanged && incomingChanged && !TabCompare.SameSettings(local, incoming);

        var replaced = new List<string>();
        var tiles = new JsonArray();
        foreach (var tile in Tiles(incoming)) Keep(Id(tile));
        foreach (var tile in Tiles(local).Where(t => Find(incoming, Id(t)) is null)) Keep(Id(tile));
        tab["tiles"] = tiles;
        SharedTab.SetVersion(tab, SharedTab.Version(incoming), incoming.Str("syncLastEditedByDeviceName") ?? "");
        SharedTab.SetStamps(tab, SharedTab.Newest(SharedTab.Stamps(local), SharedTab.Stamps(incoming)));
        return new(tab, new(replaced, settingsReplaced), !TabCompare.SameTab(tab, incoming, editsOnly: true));

        void Keep(string id)
        {
            if (Resolve(id) is { } kept) tiles.Add(kept.DeepClone());
        }

        JsonObject? Resolve(string id)
        {
            var (b, l, i) = (Find(from, id), Find(local, id), Find(incoming, id));
            if (SameTile(l, i) || SameTile(l, b)) return i;
            if (SameTile(i, b)) return l;
            if (b is not null && l is not null && i is not null)
            {
                if (TabCompare.WithAdditions(b, i, l) is { } mine) return mine;
                if (TabCompare.WithAdditions(b, l, i) is { } theirs) return theirs;
            }
            replaced.Add(id);
            return i;
        }
    }

    /// <summary>
    /// While a tile's settings are open here, a version that changed that tile waits until they close, so
    /// they don't change under the person's hands.
    /// </summary>
    public static bool Waits(JsonObject incoming, JsonObject local, JsonObject? from, string? editingTile)
    {
        if (editingTile is null) return false;
        var (theirs, before) = (Find(incoming, editingTile), Find(from ?? local, editingTile));
        if (SameTile(theirs, before)) return false;
        return theirs is null || before is null || TabCompare.WithAdditions(before, theirs, before) is null;
    }

    /// <summary>Undo: the current tab with this computer's version of what was replaced put back.</summary>
    public static JsonObject Restoring(ReplacedWork replaced, JsonObject mine, JsonObject current)
    {
        var tab = (JsonObject)(replaced.TabSettings || replaced.IsWholeTab ? mine : current).DeepClone();
        foreach (string field in SharedTab.Fields)
        {
            if (current[field] is { } value) tab[field] = value.DeepClone();
            else tab.Remove(field);
        }
        if (replaced.IsWholeTab) return tab;
        var tiles = (JsonArray)(current.Arr("tiles")?.DeepClone() ?? new JsonArray());
        tab["tiles"] = tiles;
        foreach (string id in replaced.TileIds)
        {
            var before = Find(mine, id);
            int at = Enumerable.Range(0, tiles.Count).FirstOrDefault(n => tiles[n] is JsonObject t && Json.SameId(Id(t), id), -1);
            if (at >= 0) tiles.RemoveAt(at);
            if (before is null) continue;
            if (at < 0) at = Math.Min(mine.Arr("tiles")!.IndexOf(before), tiles.Count);
            tiles.Insert(at, before.DeepClone());
        }
        return tab;
    }

    /// <summary>
    /// Brings an undo step up to date: it gets what <paramref name="after"/> changed, and keeps what the step
    /// itself would put back. So undo takes back this person's change, never another computer's.
    /// </summary>
    public static JsonObject Rebase(JsonObject step, JsonObject before, JsonObject after)
    {
        var tab = (JsonObject)step.DeepClone();
        foreach (string key in before.Select(p => p.Key).Union(after.Select(p => p.Key)).ToList())
        {
            if (key == "tiles") continue;
            if (!SharedTab.Fields.Contains(key) && !TabCompare.Same(step[key], before[key])) continue;
            if (after[key] is { } value) tab[key] = value.DeepClone();
            else tab.Remove(key);
        }
        var tiles = new JsonArray();
        foreach (var tile in Tiles(after))
        {
            var (s, b) = (Find(step, Id(tile)), Find(before, Id(tile)));
            // A tile the step doesn't have was either added there since, or is one this undo takes away.
            if (s is null ? b is null : SameTile(s, b)) tiles.Add(tile.DeepClone());
            else if (s is not null) tiles.Add(s.DeepClone());
        }
        foreach (var tile in Tiles(step).Where(t => Find(after, Id(t)) is null))
            if (!SameTile(tile, Find(before, Id(tile)))) tiles.Add(tile.DeepClone());
        tab["tiles"] = tiles;
        return tab;
    }

    private static JsonObject? AddsSettings(JsonObject from, JsonObject incoming, JsonObject local) =>
        TabCompare.WithAdditions(Settings(from), Settings(incoming), Settings(local));

    private static JsonObject Settings(JsonObject tab) =>
        new(tab.Where(p => p.Key is not ("tiles" or "id" or "canvasSize" or "lanMirrorShareId" or "lanMirrorDeviceName") && !SharedTab.Fields.Contains(p.Key))
            .Select(p => KeyValuePair.Create(p.Key, p.Value?.DeepClone())));

    internal static IEnumerable<JsonObject> Tiles(JsonObject tab) => (tab.Arr("tiles") ?? []).OfType<JsonObject>();
    internal static JsonObject? Find(JsonObject tab, string id) => Tiles(tab).FirstOrDefault(t => Json.SameId(Id(t), id));
    internal static string Id(JsonObject item) => item.Str("id") ?? "";
    private static bool SameTile(JsonObject? a, JsonObject? b) => a is null || b is null ? a is null && b is null : TabCompare.Same(a, b, editsOnly: true);
}

/// <summary>What to do when a joined computer finds the computer that shares the tab again.</summary>
public enum ReconnectOutcome { TakeHost, KeepLocal, Ask }

public static class TabReconnect
{
    /// <param name="host">The host's version as it would look here, with this computer's own gear.</param>
    public static ReconnectOutcome Outcome(JsonObject local, JsonObject host, string thisDevice, string? hostDevice, bool isViewOnly = false)
    {
        if (SharedTab.Version(local) == SharedTab.Version(host) || TabCompare.SameTab(local, host, editsOnly: true)) return ReconnectOutcome.TakeHost;
        var (mine, theirs) = (SharedTab.Stamps(local), SharedTab.Stamps(host));
        bool known = mine.Count > 0 && theirs.Count > 0;
        bool hasOwnEdit = known ? mine.GetValueOrDefault(thisDevice) > theirs.GetValueOrDefault(thisDevice) : SharedTab.Version(local).EditedBy == thisDevice;
        if (isViewOnly && !hasOwnEdit) return ReconnectOutcome.TakeHost;
        if (!known)
        {
            // Relay 2.4.0 and older keep no edit times, so only the last editor of each side is known.
            if (hostDevice is not null && SharedTab.Version(local).EditedBy == hostDevice) return ReconnectOutcome.TakeHost;
            return SharedTab.Version(host).EditedBy == thisDevice && SharedTab.Version(local).Revision > SharedTab.Version(host).Revision
                ? ReconnectOutcome.KeepLocal : ReconnectOutcome.Ask;
        }
        if (Holds(theirs, mine)) return ReconnectOutcome.TakeHost;
        return Holds(mine, theirs) ? ReconnectOutcome.KeepLocal : ReconnectOutcome.Ask;
    }

    private static bool Holds(Dictionary<string, long> stamps, Dictionary<string, long> other) =>
        other.All(s => stamps.GetValueOrDefault(s.Key) >= s.Value);
}

/// <summary>Which gear a module uses stays each computer's own choice, on a tab that is otherwise the same everywhere.</summary>
public static class LocalGear
{
    // (settings, field, only when this computer has chosen one)
    private static readonly (string Config, string Field, bool OnlyIfSet)[] BesideKind =
    [
        ("proPresenterConfig", "connectionProfileID", false),
        ("shureConfig", "selectedChannel", false),
        ("shureOverviewConfig", "deviceScope", true), ("shureOverviewConfig", "selectedDeviceIDs", true),
        ("sennheiserConfig", "externalDeviceID", false), ("sennheiserConfig", "channelRemoteID", false), ("sennheiserConfig", "channelIndex", false),
        ("resolumeConfig", "profileID", false), ("resolumeConfig", "endpoint", false),
        ("dawTransportConfig", "dawType", true), ("dawTransportConfig", "connectionName", true),
        ("dawTransportConfig", "midiInputSourceID", true), ("dawTransportConfig", "midiOutputDestinationID", true),
    ];

    private static readonly (string Kind, string Field, bool OnlyIfSet)[] InsideKind =
    [
        ("ndi", "sourceID", false), ("ndi", "sourceName", false), ("ndi", "interfaceSelection", false),
        ("rta", "inputID", false), ("rta", "additionalInputIDs", false), ("rta", "hiddenSourceIDs", false),
        ("spectrograph", "inputID", false), ("dbReader", "inputID", false),
        ("consoleMeters", "deviceID", true), ("klangCue", "deviceID", true),
        ("resolume", "profileID", false), ("resolume", "endpoint", false),
    ];

    /// <summary>Puts this computer's gear back on the modules both versions have.</summary>
    public static void Keep(JsonObject incoming, JsonObject local)
    {
        foreach (var tile in TabMerge.Tiles(incoming))
        {
            if (TabMerge.Find(local, TabMerge.Id(tile)) is not { } mine) continue;
            foreach (var module in (tile.Arr("modules") ?? []).OfType<JsonObject>())
            {
                if ((mine.Arr("modules") ?? []).OfType<JsonObject>().FirstOrDefault(m => Json.SameId(m.Str("id"), module.Str("id"))) is not { } old) continue;
                foreach (var (config, field, onlyIfSet) in BesideKind) Take(module.Obj(config), old.Obj(config), field, onlyIfSet);
                if (module.Obj("kind") is not { } kind || old.Obj("kind") is not { } oldKind || kind.Str("type") != oldKind.Str("type")) continue;
                foreach (var (name, field, onlyIfSet) in InsideKind) Take(kind.Obj(name), oldKind.Obj(name), field, onlyIfSet);
                foreach (var source in (kind.Obj("liveTranscription")?.Arr("sources") ?? []).OfType<JsonObject>())
                {
                    var before = (oldKind.Obj("liveTranscription")?.Arr("sources") ?? []).OfType<JsonObject>().FirstOrDefault(s => Json.SameId(s.Str("id"), source.Str("id")));
                    foreach (string field in new[] { "kind", "deviceUID", "channelIndex", "transInputID" }) Take(source, before, field, false);
                }
            }
        }
    }

    private static void Take(JsonObject? into, JsonObject? from, string field, bool onlyIfSet)
    {
        if (into is null || from is null || (onlyIfSet && TabCompare.IsEmpty(from[field]))) return;
        if (from[field] is { } value) into[field] = value.DeepClone();
        else into.Remove(field);
    }
}

/// <summary>Changes a tab where it stands, so whoever holds one of its tiles still holds the right one.</summary>
public static class TabPatch
{
    public static void Apply(JsonObject target, JsonObject source)
    {
        foreach (string key in target.Select(p => p.Key).Where(k => !source.ContainsKey(k)).ToList()) target.Remove(key);
        foreach (var (key, value) in source)
        {
            switch (target[key], value)
            {
                case (JsonObject a, JsonObject b): Apply(a, b); break;
                // Other lists are replaced, never edited: the canvas sees by that when to draw them again.
                case (JsonArray a, JsonArray b) when key is "tiles" or "modules" && HasIds(a) && HasIds(b): Apply(a, b); break;
                case var (a, b) when a is null ? b is null && target.ContainsKey(key) : JsonNode.DeepEquals(a, b): break;
                default: target[key] = value?.DeepClone(); break;
            }
        }
    }

    private static void Apply(JsonArray target, JsonArray source)
    {
        var old = target.OfType<JsonObject>().ToList();
        var result = new List<JsonObject>();
        foreach (var item in source.OfType<JsonObject>())
        {
            var match = old.FirstOrDefault(o => Json.SameId(o.Str("id"), item.Str("id")) && !result.Contains(o));
            if (match is null) result.Add((JsonObject)item.DeepClone());
            else
            {
                Apply(match, item);
                result.Add(match);
            }
        }
        if (result.SequenceEqual(old)) return;
        target.Clear();
        foreach (var item in result) target.Add(item);
    }

    private static bool HasIds(JsonArray a) => a.All(n => n is JsonObject o && o.Str("id") is { Length: > 0 });
}
