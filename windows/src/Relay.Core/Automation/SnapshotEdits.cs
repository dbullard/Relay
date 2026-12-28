using System.Text.Json.Nodes;
using Relay.Core.Gear;

namespace Relay.Core.Automation;

/// <summary>
/// The snapshot names typed on a Console node, and whether names end with the song's key. As on the Mac, they last until
/// another dashboard opens. A name stays with its item when the plan is put in another order.
/// </summary>
public sealed class SnapshotEdits
{
    private readonly Dictionary<string, Dictionary<(string Title, int Time), string>> names = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> withKeys = new(StringComparer.OrdinalIgnoreCase);

    public void Clear()
    {
        names.Clear();
        withKeys.Clear();
    }

    public bool AppendsKey(string device) => withKeys.Contains(device);

    public bool HasNames(string device) => names.ContainsKey(device);

    /// <summary>Goes back to the plan's own names.</summary>
    public void Reset(string device) => names.Remove(device);

    /// <summary>Gives one item its own name, exactly as typed. Nothing typed goes back to the plan's.</summary>
    public void Rename(string device, IReadOnlyList<(string Title, string Key)> items, int row, string name)
    {
        if (row < 0 || row >= items.Count) return;
        if (!names.TryGetValue(device, out var own)) names[device] = own = [];
        if (name.Trim() is { Length: > 0 } typed) own[Slots(items)[row]] = typed;
        else own.Remove(Slots(items)[row]);
        if (own.Count == 0) names.Remove(device);
    }

    public void AppendKey(DeviceProfile device, IReadOnlyList<(string Title, string Key)> items, bool on)
    {
        if (on) withKeys.Add(device.Id);
        else withKeys.Remove(device.Id);
        Reformat(device, items);
    }

    /// <summary>Writes the typed names again after the casing, the length or the key setting changed.</summary>
    public void Reformat(DeviceProfile device, IReadOnlyList<(string Title, string Key)> items)
    {
        if (!names.TryGetValue(device.Id, out var own)) return;
        var slots = Slots(items);
        var mixed = items.Select((item, i) =>
        {
            string title = own.GetValueOrDefault(slots[i]) ?? item.Title, end = Suffix(item.Key);
            return end.Length > 0 && title.EndsWith(end, StringComparison.Ordinal) ? title[..^end.Length].Trim() : title;
        });
        var written = ConsoleNode.SnapshotNames(device, mixed, AppendsKey(device.Id) ? [.. items.Select(i => i.Key)] : null);
        for (int i = 0; i < slots.Count; i++)
            if (own.ContainsKey(slots[i])) own[slots[i]] = written[i].Name;
    }

    /// <summary>Puts a console's own names and the keys into what's asked of it, next to the plan's titles.</summary>
    public void Fill(JsonObject ask, string device, IReadOnlyList<(string Title, string Key)> items)
    {
        if (AppendsKey(device)) ask["snapshotKeys"] = new JsonArray([.. items.Select(i => (JsonNode)i.Key)]);
        if (names.TryGetValue(device, out var own)) ask["snapshotNames"] = new JsonArray([.. Slots(items).Select(s => (JsonNode)own.GetValueOrDefault(s, ""))]);
    }

    /// <summary>What goes at the end of a name for a song in a key.</summary>
    public static string Suffix(string key) => key.Trim() is { Length: > 0 } text ? " - " + text : "";

    /// <summary>Each item by its title, and which one of that title it is.</summary>
    private static List<(string, int)> Slots(IReadOnlyList<(string Title, string Key)> items)
    {
        var seen = new Dictionary<string, int>();
        return [.. items.Select(i => (i.Title, seen[i.Title] = seen.GetValueOrDefault(i.Title) + 1))];
    }
}
