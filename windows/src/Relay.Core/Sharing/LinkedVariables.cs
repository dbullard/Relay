using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Relay.Core;

/// <summary>
/// A variable as computers tell each other about it: its value and what kind it is, never where it comes from.
/// The Mac's LinkedDeviceVariable reads the same.
/// </summary>
/// <param name="Payload">{"type":"text","text":"…"}, or number, boolean or payload the same way. Null before there's a value.</param>
/// <param name="UpdatedAt">Seconds since 2001, as Swift writes a date.</param>
public sealed record LinkedVariable(string Id, string Name, JsonObject? Payload, string Status, double? UpdatedAt = null, string? Kind = null)
{
    private static readonly string[] Statuses = ["live", "stale", "disconnected", "neverReceived"];

    public static string Normalize(string name)
    {
        var result = new StringBuilder();
        bool gap = false;
        foreach (char c in name.Trim().ToLowerInvariant())
        {
            if (!char.IsLetterOrDigit(c)) { gap = true; continue; }
            if (gap && result.Length > 0) result.Append('_');
            gap = false;
            result.Append(c);
        }
        return result.ToString();
    }

    public static JsonObject Text(string text) => new() { ["type"] = "text", ["text"] = text };

    /// <summary>The value as text puts it, or null when there's none.</summary>
    public string? Shown => Payload?.Str("type") switch
    {
        "text" => Payload.Str("text"),
        "payload" => Payload.Str("payload"),
        "boolean" => Payload.Bool("boolean") is { } on ? on ? "true" : "false" : null,
        "number" => Payload.Num("number") is { } n ? n == Math.Truncate(n) && Math.Abs(n) < 9e18 ? ((long)n).ToString(CultureInfo.InvariantCulture) : n.ToString("R", CultureInfo.InvariantCulture) : null,
        _ => null,
    };

    public JsonObject ToJson()
    {
        var json = new JsonObject { ["id"] = Id, ["name"] = Name, ["status"] = Status };
        if (Payload is not null) json["payload"] = Payload.DeepClone();
        if (UpdatedAt is not null) json["updatedAt"] = UpdatedAt;
        if (Kind is not null) json["kind"] = Kind;
        return json;
    }

    public static LinkedVariable? From(JsonNode? node)
    {
        if (node is not JsonObject o || o.Str("id") is not { } id || !Guid.TryParse(id, out _) || o.Str("name") is not { Length: > 0 } name || o.Str("status") is not { } status || !Statuses.Contains(status)) return null;
        var read = new LinkedVariable(id, name, (JsonObject?)o.Obj("payload")?.DeepClone(), status, o.Num("updatedAt"), o.Str("kind"));
        return read.Payload is not null && read.Shown is null ? null : read;
    }

    internal bool Fits => Encoding.UTF8.GetByteCount(Name) <= 128 && Encoding.UTF8.GetByteCount(Shown ?? "") <= 16_384;
}

/// <summary>One of this computer's variables, with what decides who may have it.</summary>
/// <param name="SystemKey">What a built-in one follows, such as "planningcenter:TAB:next". Null for the rest.</param>
/// <param name="Expression">What a computed one is worked out from.</param>
public sealed record SourceVariable(LinkedVariable Value, string? SystemKey = null, string? Expression = null);

/// <summary>A variable from a linked computer, or from the one that shares a tab.</summary>
/// <param name="From">The computer's id, or the shared tab's.</param>
/// <param name="Token">The name that stands for it here, which can't be mistaken for one of this computer's own.</param>
public sealed record LinkedVariableEntry(string From, bool IsForTab, string DeviceName, string? TabName, LinkedVariable Value, string Token, bool IsDisconnected)
{
    public string Status => IsDisconnected ? "disconnected" : Value.Status;
}

/// <summary>
/// The variables linked computers have, and which of this computer's they get. Someone who joined a tab also gets
/// the ones that tab uses, whether or not variables are shared.
/// </summary>
public sealed partial class LinkedVariables
{
    private const int MaxShared = 2_000, MaxForTab = 500;
    private readonly Dictionary<(bool IsForTab, string From), (byte[] Data, List<LinkedVariableEntry> Entries)> received = [];

    /// <summary>This computer's own variables. Whoever keeps them sets it; the people on its tabs come from the tabs.</summary>
    public Func<IEnumerable<SourceVariable>> Here { get; set; } = () => [];
    /// <summary>The open dashboard's tabs.</summary>
    public Func<IEnumerable<TabModel>> Tabs { get; set; } = () => [];

    /// <summary>A value came in, or its computer left.</summary>
    public event Action? Changed;

    public IReadOnlyList<LinkedVariableEntry> Entries => received.Values.SelectMany(r => r.Entries).OrderBy(e => e.Token, StringComparer.Ordinal).ToList();

    public LinkedVariableEntry? Find(string name)
    {
        name = LinkedVariable.Normalize(name);
        return received.Values.SelectMany(r => r.Entries).FirstOrDefault(e => e.Token == name);
    }

    /// <summary>What the variables on a joined tab stand for on the computer that shares it.</summary>
    public IReadOnlyDictionary<string, string> ForTab(string groupId) => received.TryGetValue((true, groupId), out var found)
        ? found.Entries.Where(e => e.Value.Shown is not null).GroupBy(e => e.Value.Name).ToDictionary(g => g.Key, g => g.Last().Value.Shown!) : new Dictionary<string, string>();

    // What others get

    private static bool IsLocal(TabModel tab) => tab.SyncGroup is null || SharedTab.IsOwner(tab.Json);

    /// <summary>
    /// Everything a linked computer gets. It learns nothing about the computers linked with this one, nor again
    /// about a tab that someone else shares.
    /// </summary>
    public JsonArray ForComputers()
    {
        var tabs = Tabs().ToList();
        var local = tabs.Where(IsLocal).ToList();
        bool Goes(SourceVariable v)
        {
            string[] key = v.SystemKey?.Split(':') ?? [];
            return key is not (["computer", ..] or ["roster"] or ["planningcenter"]) && (key is not ["roster" or "planningcenter", var tab, ..] || local.Any(t => Json.SameId(t.Id, tab)));
        }
        return List(Here().Where(Goes).Select(v => v.Value).Concat(local.SelectMany(People)), MaxShared);
    }

    private static IEnumerable<LinkedVariable> People(TabModel tab) =>
        from module in tab.Tiles.SelectMany(t => t.Modules).Where(m => m.Type == "person")
        let name = PersonCard.From(module, tab).FullName
        where name.Length > 0 && !name.Equals("person", StringComparison.OrdinalIgnoreCase) && module.Id.Length >= 8
        select new LinkedVariable(module.Id, LinkedVariable.Normalize($"person_{name}_{module.Id[..8]}"), LinkedVariable.Text(name), "live", null, "people");

    [GeneratedRegex(@"#\{(?:shared:)?([a-zA-Z0-9_]+)(?:\.[^}]*)?\}")]
    private static partial Regex Token();
    private static IEnumerable<string> Names(string text) => Token().Matches(text).Select(m => LinkedVariable.Normalize(m.Groups[1].Value));

    /// <summary>The variables a shared tab uses, and those they're worked out from.</summary>
    public JsonArray ForTab(byte[] tab)
    {
        var here = Here().GroupBy(v => v.Value.Name).ToDictionary(g => g.Key, g => g.First());
        var names = Names(Encoding.UTF8.GetString(tab)).ToHashSet();
        var pending = new Stack<string>(names);
        while (pending.TryPop(out string? name))
            if (here.TryGetValue(name, out var value) && value.Expression is { } expression)
                foreach (string other in Names(expression).Where(names.Add)) pending.Push(other);
        return List(names.Where(here.ContainsKey).Order(StringComparer.Ordinal).Select(n => here[n].Value), MaxForTab);
    }

    private static JsonArray List(IEnumerable<LinkedVariable> values, int most) => new(values.Where(v => v.Fits).Take(most).Select(v => (JsonNode)v.ToJson()).ToArray());

    // What others have

    internal void Receive(bool forTab, string from, string deviceName, string? tabName, int status, byte[] body)
    {
        if (status is 401 or 403 or 404) Clear(forTab, from);
        else if (status != 200 || body.Length > (forTab ? 1_000_000 : 2_000_000)) Disconnected(forTab, from);
        else if (!received.TryGetValue((forTab, from), out var last) || !last.Data.AsSpan().SequenceEqual(body) || last.Entries.Any(e => e.IsDisconnected || e.DeviceName != deviceName || e.TabName != tabName))
        {
            JsonArray? list = null;
            try { list = JsonNode.Parse(body) as JsonArray; }
            catch (System.Text.Json.JsonException) { }
            var values = list?.Select(LinkedVariable.From).ToList();
            if (values is null || values.Count > (forTab ? MaxForTab : MaxShared) || values.Contains(null))
            {
                Disconnected(forTab, from);
                return;
            }
            string start = $"{(forTab ? "synced" : "linked")}_{LinkedVariable.Normalize(from)}_";
            received[(forTab, from)] = (body, values.Select(v => new LinkedVariableEntry(from, forTab, deviceName, tabName, v!, start + v!.Name, false)).ToList());
            Changed?.Invoke();
        }
    }

    /// <summary>The last values stay, marked as old.</summary>
    internal void Disconnected(bool forTab, string from)
    {
        if (!received.TryGetValue((forTab, from), out var found) || found.Entries.All(e => e.IsDisconnected)) return;
        received[(forTab, from)] = (found.Data, found.Entries.Select(e => e with { IsDisconnected = true }).ToList());
        Changed?.Invoke();
    }

    internal void Clear(bool forTab, string from)
    {
        if (received.Remove((forTab, from))) Changed?.Invoke();
    }

    /// <summary>For every computer or shared tab that isn't among these any more.</summary>
    internal void Keep(bool forTab, Func<string, bool> isHere)
    {
        foreach (var (key, _) in received.Where(r => r.Key.IsForTab == forTab && !isHere(r.Key.From)).ToList()) Disconnected(forTab, key.From);
    }
}
