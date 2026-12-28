using System.Globalization;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Relay.Core.Gear;
using Relay.Core.SharedValues;

namespace Relay.Core.Automation;

/// <summary>Where automations read from, besides their own board: Shared Values, rosters, and the names of channels.</summary>
public sealed class GraphSources(SharedValueStore? values = null)
{
    public SharedValueStore Values { get; } = values ?? new();
    public Func<DashboardFile?> File { get; set; } = () => null;
    public Func<Connections?> Connections { get; set; } = () => null;

    /// <summary>The tab on screen.</summary>
    public Func<TabModel?> Shown { get; set; } = () => null;

    /// <summary>The tab whose people and plan a node uses: the one its tiles made it, or the board's own, or the one on screen.</summary>
    public TabModel? TabOf(string? boardTab, GraphNode node) =>
        File()?.Tabs.FirstOrDefault(t => Json.SameId(AutomationGraph.TileNodeId(t.Id, node.Kind.Key), node.Id)) ?? (boardTab is null ? Shown() : File()?.Tabs.FirstOrDefault(t => Json.SameId(t.Id, boardTab)));

    /// <summary>What a receiver's channel is called, or null when that isn't known.</summary>
    public Func<DeviceProfile, int, string?> WirelessName { get; set; } = (device, channel) => device.ChannelName(channel);

    /// <summary>The texts a source gives: one for a single value, several for a whole column or every channel.</summary>
    public IReadOnlyList<string> Texts(AutomationGraph graph, GraphNode node, DateTime now, int depth = 0)
    {
        var s = graph.Settings(node);
        switch (node.Kind.Key)
        {
            case "source.staticLabel":
                string label = Values.Render(s.Str("label") ?? "");
                return s.Str("mode") == "labelList" ? Filled(label.Split('\n')) : Filled([label]);
            case "source.currentTime": return [GraphValues.CurrentTime(s.Str("format"), now)];
            case "utility.variable": return Filled([GraphValues.Variable(graph, node, now, this, depth + 1)]);
            case "source.roster":
                string? column = s.Str("selectedColumnID");
                if (Roster(column) is not { } tab) return [];
                var rows = RosterRow.From(tab.Json.Arr("rosterRows"));
                return Filled((s.Str("mode") == "wholeColumn" ? rows : rows.Where(r => Json.SameId(r.Id, s.Str("selectedRowID")))).Select(r => r.Value(column)));
            case "source.consoleImport":
                if (Connections()?.Device(s.Str("deviceId")) is not { Kind: DeviceProfile.Console } console) return [];
                return Filled((IEnumerable<string?>)(s.Str("mode") == "singleChannel" ? [ConsoleName(console, s.Int("channelIndex") ?? 1)] : ConsoleNames(console).OrderBy(n => n.Key).Select(n => (string?)n.Value).ToArray()));
            case "source.wirelessImport":
                if (Connections()?.Device(s.Str("deviceId")) is not { } receiver || receiver.Kind != (s.Str("deviceKind") == "sennheiser" ? DeviceProfile.Sennheiser : DeviceProfile.Shure)) return [];
                return Filled(s.Str("mode") == "singleChannel" ? [WirelessName(receiver, s.Int("channelIndex") ?? 1)]
                    : Enumerable.Range(1, receiver.Channels).Select(n => WirelessName(receiver, n)));
            default: return [];
        }
    }

    private static IReadOnlyList<string> Filled(IEnumerable<string?> texts) => [.. texts.Select(t => t?.Trim() ?? "").Where(t => t.Length > 0)];

    /// <summary>The tab whose roster has this column.</summary>
    public TabModel? Roster(string? column) =>
        column is null ? null : File()?.Tabs.FirstOrDefault(t => RosterColumn.From(t.Json.Arr("rosterColumns")).Any(c => Json.SameId(c.Id, column)));

    private const string SentNames = "consoleChannelNames";

    /// <summary>The input names a console last gave, or that Relay last sent it.</summary>
    public IReadOnlyDictionary<int, string> ConsoleNames(DeviceProfile device)
    {
        var names = new Dictionary<int, string>();
        foreach (var (key, _) in Connections()?.Settings(SentNames)?.Obj(device.Id) ?? [])
            if (int.TryParse(key, out int n) && Connections()!.Settings(SentNames)!.Obj(device.Id)!.Str(key)?.Trim() is { Length: > 0 } name) names[n] = name;
        foreach (var channel in (device.Json.Arr("digicoInputChannels") ?? []).OfType<JsonObject>())
            if (channel.Int("channel") is { } n && channel.Str("name")?.Trim() is { Length: > 0 } name) names[n] = name;
        return names;
    }

    public string? ConsoleName(DeviceProfile device, int channel) => ConsoleNames(device).GetValueOrDefault(channel);

    /// <summary>Remembers the names a console took.</summary>
    public void KeepConsoleNames(DeviceProfile device, IEnumerable<(int Channel, string Name)> names)
    {
        var list = names.ToList();
        if (list.Count == 0) return;
        Connections()?.EditSettings(SentNames, all =>
        {
            if (all.Obj(device.Id) is not { } known) all[device.Id] = known = [];
            foreach (var (channel, name) in list) known[channel.ToString(CultureInfo.InvariantCulture)] = name;
        });
        if (device.Json.Arr("digicoInputChannels") is not { } digico) return;
        foreach (var (channel, name) in list)
            if (digico.OfType<JsonObject>().FirstOrDefault(c => c.Int("channel") == channel) is { } found) found["name"] = name;
        Connections()?.Put("devices", device);
    }

    // Texts on tiles

    private static readonly Regex tileTokens = new(@"\{([^}]*:[^}]+)\}|#\{([^}]+)\}|#([A-Za-z0-9_]+)", RegexOptions.CultureInvariant);

    /// <summary>
    /// Puts values into a tile's text: Shared Values, the board's variables, and channel names such as
    /// "{FOH:3}". What nothing answers to stays as it was typed.
    /// </summary>
    /// <param name="sharedTab">For a tab from another computer, its group. The variables there go before this computer's own.</param>
    public string RenderTile(string text, AutomationGraph? graph, DateTime now, string? sharedTab = null) => text.Contains('#') || text.Contains('{')
        ? tileTokens.Replace(text, m => TileValue(m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Success ? m.Groups[2].Value : m.Groups[3].Value, graph, now, sharedTab) ?? m.Value) : text;

    /// <summary>Puts values into a tile's text, each with the look of the token it takes the place of.</summary>
    public void RenderTile(RichText text, AutomationGraph? graph, DateTime now, string? sharedTab = null)
    {
        foreach (var m in tileTokens.Matches(text.Text).Reverse())
            if (TileValue(m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Success ? m.Groups[2].Value : m.Groups[3].Value, graph, now, sharedTab) is { } value) text.Replace(m.Index, m.Length, value, text.FormatAt(m.Index));
    }

    private string? TileValue(string token, AutomationGraph? graph, DateTime now, string? sharedTab)
    {
        token = token.Trim();
        if (token.Length == 0) return null;
        if (ChannelName(token) is { } channel) return channel;
        string name = token.ToLowerInvariant();
        var variable = graph?.Variables.LastOrDefault(v => graph.Settings(v).Str("name")?.Trim().ToLowerInvariant() is { Length: > 0 } n && (n == name || "graph:" + n == name));
        if (variable is not null) return GraphValues.Variable(graph!, variable, now, this);
        string? there = sharedTab is null ? null : Values.Text($"synced_{sharedTab}_{ValueTokens.Inside(token)}");
        return there is { Length: > 0 } ? there : Values.Text(token) is { Length: > 0 } here ? here : null;
    }

    private string? ChannelName(string token)
    {
        int colon = token.LastIndexOf(':');
        if (colon <= 0 || Connections() is not { } connections || !int.TryParse(string.Concat(token[(colon + 1)..].Where(char.IsAsciiDigit)), out int channel)) return null;
        string who = token[..colon].Trim();
        var devices = connections.Devices;
        var named = devices.FirstOrDefault(d => d.Kind == DeviceProfile.Console && string.Equals(d.Name, who, StringComparison.CurrentCultureIgnoreCase))
            ?? devices.FirstOrDefault(d => IsWireless(d) && string.Equals(d.Name, who, StringComparison.CurrentCultureIgnoreCase));
        if (named is not null) return Name(named);
        // "console:3", "mic:3", or "console:foh:3" where there's more than one.
        string[] parts = who.Split(':', 2);
        string kind = parts[0].ToLowerInvariant();
        if (kind is not ("console" or "mic" or "wireless")) return null;
        var all = devices.Where(d => kind == "console" ? d.Kind == DeviceProfile.Console : IsWireless(d)).ToList();
        var device = parts.Length == 1 ? all.Count == 1 ? all[0] : null : all.FirstOrDefault(d => SharedValue.Normalize(d.Name) == SharedValue.Normalize(parts[1]));
        return device is null ? null : Name(device);

        string? Name(DeviceProfile d) => d.Kind == DeviceProfile.Console ? ConsoleName(d, channel) : WirelessName(d, channel);
        static bool IsWireless(DeviceProfile d) => d.Kind is DeviceProfile.Shure or DeviceProfile.Sennheiser;
    }
}
