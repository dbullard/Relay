using System.Globalization;
using System.Text.Json.Nodes;
using Relay.Core.Gear;

namespace Relay.Core.Automation;

/// <param name="Names">Takes channel names.</param>
/// <param name="Scenes">Recalls scenes.</param>
/// <param name="Mixes">Takes mutes, levels and pans.</param>
/// <param name="Stores">Has snapshots or cues Relay can make from a plan.</param>
public sealed record ConsoleAbilities(string Name, bool Names, bool Scenes, bool Mixes, bool Stores, int Channels = 128)
{
    public static ConsoleAbilities Of(DeviceProfile? device) => device?.Model?.Id switch
    {
        "DiGiCo" => new("DiGiCo", true, false, false, true), "Behringer_X32" => new("Behringer X32", true, true, true, true, 32), "Midas_M32" => new("Midas M32", true, true, true, true, 32),
        "Behringer_Wing" => new("Behringer Wing", true, true, true, false, 40), "AH_dLive" => new("Allen & Heath dLive", true, true, false, false),
        "AH_Avantis" => new("Allen & Heath Avantis", true, true, false, false), "AH_SQ" => new("Allen & Heath SQ", false, true, false, false), "AH_Qu" => new("Allen & Heath Qu", false, true, false, false),
        "Yamaha_DM7" => new("Yamaha DM7", true, true, true, false, 120), "Yamaha_Rivage" => new("Yamaha Rivage", true, true, true, false, 144),
        "Yamaha_CL_QL" => new("Yamaha CL/QL", false, true, false, false), "Avid_VenueS6L" => new("Avid VENUE S6L", false, true, true, false), _ => new("This console", false, false, false, false),
    };

    public IEnumerable<string> StandardKinds => (Scenes ? new[] { "sceneRecall" } : []).Concat(Mixes ? ["mute", "level", "pan"] : []);
}

/// <summary>What a Console node sends: its actions, channel names for the people linked to it, and snapshots for the plan linked to it.</summary>
public static class ConsoleNode
{
    public const string Key = "destination.console", Devices = "consoleDeviceIdByNodeId", Triggers = "consoleTriggerSendConfigByNodeId", Standard = "standardConsoleActionsByNodeId", Qu = "quConsoleActionsByNodeId",
        Digico = "digicoConsoleActionsByNodeId", DigicoMidi = "digicoSnapshotMIDIActionsByNodeId";

    public static readonly (string Value, string Name)[] StandardKinds = [("sceneRecall", "Scene Recall"), ("mute", "Mute"), ("level", "Level"), ("pan", "Pan")];
    public static readonly (string Value, string Name)[] DigicoKinds = [("mute", "Mute"), ("solo", "Solo"), ("fader", "Fader"), ("macro", "Recall Macro")];
    public static readonly (string Value, string Name, string Path)[] DigicoChannels = [("inputChannel", "Input Channel", "/Input_Channels"), ("controlGroup", "Control Group", "/Control_Groups"),
        ("groupOutput", "Group Output", "/Group_Outputs"), ("auxOutput", "Aux Output", "/Aux_Outputs"), ("matrixOutput", "Matrix Output", "/Matrix_Outputs")];
    public static readonly (string Value, string Name)[] SnapshotMoves = [("next", "Next snapshot"), ("previous", "Previous snapshot"), ("fire", "Fire snapshot")];

    /// <summary>The kind of action list a console uses.</summary>
    public static string TableFor(DeviceProfile? device) => device?.Model?.Id switch { "AH_Qu" => Qu, "DiGiCo" => Digico, _ => Standard };

    public static bool IsYamaha(DeviceProfile? device) => device?.Model?.Id.StartsWith("Yamaha", StringComparison.Ordinal) == true;

    public static JsonObject NewStandard(DeviceProfile device) => new()
    {
        ["id"] = Json.NewId(), ["isEnabled"] = true, ["kind"] = ConsoleAbilities.Of(device).StandardKinds.FirstOrDefault() ?? "sceneRecall", ["channelIndex"] = 1,
        ["sceneNumber"] = IsYamaha(device) ? "1.00" : "1", ["muteMode"] = "on", ["levelDb"] = 0.0, ["panValue"] = 0.0,
    };
    public static JsonObject NewDigico() => new() { ["id"] = Json.NewId(), ["isEnabled"] = true, ["kind"] = "mute", ["channelType"] = "inputChannel", ["channelIndex"] = 1, ["boolValue"] = true, ["faderDb"] = 0.0 };
    public static JsonObject NewSnapshotMove(int? port)
    {
        var made = new JsonObject { ["id"] = Json.NewId(), ["isEnabled"] = true, ["operation"] = "next", ["snapshotNumber"] = 1 };
        if (port is { } p) made["destinationUniqueID"] = p;
        return made;
    }

    public static IReadOnlyList<JsonObject> List(AutomationGraph graph, string table, string id) => [.. (graph.Part(table, id) as JsonArray ?? []).OfType<JsonObject>()];

    // What to send, put together from the board and the plan

    /// <summary>Everything a send needs from the board, so the board can change while it waits.</summary>
    /// <param name="source">The node that set it off, for the names and snapshots that follow one. Null for a press of Run or Test.</param>
    /// <param name="part">What a press asked for: "actions", "names" or "snapshots". Run sends the actions, or what's linked when there are none.</param>
    public static JsonObject Ask(AutomationGraph graph, GraphNode node, string? source, string? part, Func<GraphNode, TabModel?> tabOf, Connections? connections, SnapshotEdits? edits = null)
    {
        var config = graph.Settings(node);
        bool Follows(string key) => source is not null && Json.SameId(config.Str(key), source);
        var tables = new[] { Standard, Qu, Digico, DigicoMidi }.Where(t => List(graph, t, node.Id).Count > 0).ToList();
        bool isRun = source is null && part is null;
        var ask = AskNames(graph, node, tabOf, connections, part == "names" || Follows("assignmentsTriggerNodeId") || isRun && tables.Count == 0 && Linked(graph, node, People.Node),
            part == "snapshots" || Follows("snapshotsTriggerNodeId") || isRun && tables.Count == 0 && Linked(graph, node, People.Plan), edits);
        if (part is null or "actions")
            foreach (string table in tables) ask[table] = graph.Part(table, node.Id)!.DeepClone();
        return ask;
    }

    public static JsonObject AskNames(AutomationGraph graph, GraphNode node, Func<GraphNode, TabModel?> tabOf, Connections? connections, bool names, bool snapshots, SnapshotEdits? edits = null)
    {
        var ask = new JsonObject { ["deviceId"] = Device(graph, node, connections) };
        if (names) ask["people"] = new JsonArray([.. Members(graph, node, tabOf).Select(m => (JsonNode)m.Label)]);
        if (snapshots)
        {
            var items = PlanItems(graph, node, tabOf);
            ask["titles"] = new JsonArray([.. items.Select(i => (JsonNode)i.Title)]);
            if (ask.Str("deviceId") is { } device) edits?.Fill(ask, device, items);
        }
        return ask;
    }

    /// <summary>The console a node is for. Nodes from before there was a choice have an id made from their console's.</summary>
    public static string? Device(AutomationGraph graph, GraphNode node, Connections? connections) =>
        graph.Part(Devices, node.Id) is JsonValue v && v.TryGetValue(out string? id) ? id : connections?.Devices.FirstOrDefault(d => Json.SameId(AutomationGraph.DeviceNodeId(d.Id), node.Id))?.Id;

    public static IEnumerable<GraphNode> Into(AutomationGraph graph, GraphNode node, string kind) =>
        graph.Links.Where(l => l.IsEnabled && Json.SameId(graph.ToNode(l), node.Id)).Select(l => graph.FromNode(l) is { } id ? graph.Nodes.GetValueOrDefault(id) : null).OfType<GraphNode>().Where(n => n.Kind.Key == kind);

    public static bool Linked(AutomationGraph graph, GraphNode node, string kind) => Into(graph, node, kind).Any();

    /// <summary>The people linked to a node, or everyone on the plan when none are.</summary>
    public static IReadOnlyList<Member> Members(AutomationGraph graph, GraphNode node, Func<GraphNode, TabModel?> tabOf) => Linked(graph, node, People.Node)
        ? [.. Into(graph, node, People.Node).SelectMany(n => People.Of(graph, n, tabOf(n))).DistinctBy(m => m.Label).Take(180)] : People.Scheduled(tabOf(node));

    /// <summary>The items of the plan linked to a node. None without a link.</summary>
    public static IReadOnlyList<string> Titles(AutomationGraph graph, GraphNode node, Func<GraphNode, TabModel?> tabOf) => [.. PlanItems(graph, node, tabOf).Select(i => i.Title)];

    /// <summary>The same, with the key each song is in.</summary>
    public static IReadOnlyList<(string Title, string Key)> PlanItems(AutomationGraph graph, GraphNode node, Func<GraphNode, TabModel?> tabOf) =>
        Into(graph, node, People.Plan).FirstOrDefault() is { } plan ? People.Items(tabOf(plan)) : [];

    // Names and snapshots

    /// <summary>The channel names that go to a console, from who has which channel in its settings.</summary>
    public static IReadOnlyList<(int Channel, string Name)> ChannelNames(DeviceProfile device, IEnumerable<string> people)
    {
        var channels = device.Json.Obj("consoleChannelAssignments");
        int most = device.Model?.Id is "Behringer_X32" or "Midas_M32" ? 32 : int.MaxValue;
        var names = new SortedDictionary<int, string>();
        foreach (string label in people)
            if (channels?.Int(label) is { } channel && channel > 0 && channel <= most && new Member(label, null).Shown(device.Json.Str("consoleNameFormat"), device.Json.Str("consoleNameCasing")).Trim() is { Length: > 0 } name)
                names[channel] = name;
        return [.. names.Select(n => (n.Key, n.Value))];
    }

    /// <summary>The snapshots a plan makes on a console. They start after the ones it's said to have already.</summary>
    /// <param name="keys">The key of each song, to end its name with. It comes after shortening, so it's never cut.</param>
    /// <param name="typed">The names typed on the node, which go as they are. Empty ones follow the plan.</param>
    public static IReadOnlyList<(int Index, string Name)> SnapshotNames(DeviceProfile device, IEnumerable<string> titles, IReadOnlyList<string>? keys = null, IReadOnlyList<string>? typed = null)
    {
        var names = titles.Select(t => device.Json.Str("consoleSnapshotNameCasing") switch { "upper" => t.ToUpper(CultureInfo.CurrentCulture), "lower" => t.ToLower(CultureInfo.CurrentCulture), _ => Member.Capitalized(t) }).ToList();
        IReadOnlyList<string> shown = device.Json.Bool("consoleSnapshotShortenEnabled") == true ? NameShortener.Unique(names, Math.Max(6, device.Json.Int("consoleSnapshotShortenLimit") ?? 12)) : names;
        int first = device.Json.Bool("consoleExistingSnapshots") == true ? Math.Max(0, device.Json.Int("consoleExistingSnapshotCount") ?? 0) : 0;
        return [.. shown.Select((name, i) => (first + i, typed?.ElementAtOrDefault(i) is { Length: > 0 } own ? own : name + SnapshotEdits.Suffix(keys?.ElementAtOrDefault(i) ?? "")))];
    }

    /// <summary>An X32 numbers cues 1.0.1 to 1.0.9, then 1.1.</summary>
    public static string CueNumber(int index)
    {
        int n = 101 + Math.Max(0, index);
        return n % 10 == 0 ? $"{n / 100}.{n / 10 % 10}" : $"{n / 100}.{n / 10 % 10}.{n % 10}";
    }

    /// <summary>
    /// Gives everyone without a channel the next free one, after the channels set for their position, which come first
    /// even for people who already have one.
    /// </summary>
    public static JsonObject AutoAssign(DeviceProfile device, IEnumerable<Member> members)
    {
        static string Plain(string text) => string.Join(' ', text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)).ToLowerInvariant();
        var channels = (JsonObject)(device.Json.Obj("consoleChannelAssignments")?.DeepClone() ?? new JsonObject());
        var saved = device.Json.Obj("consolePositionChannelDefaults") ?? [];
        var defaults = saved.Select(d => (Key: Plain(d.Key), Channel: saved.Int(d.Key) ?? 0)).Where(d => d.Channel > 0).DistinctBy(d => d.Key).ToDictionary(d => d.Key, d => d.Channel);
        var people = members.ToList();
        foreach (var member in people)
            if (defaults.TryGetValue(Plain(member.Position), out int fixedTo)) channels[member.Label] = fixedTo;
        var used = channels.Select(c => channels.Int(c.Key)).ToHashSet();
        var free = new Queue<int>(((device.Json.Arr("digicoInputChannels") ?? []).OfType<JsonObject>().Select(c => c.Int("channel") ?? 0).Where(c => c > 0).ToList() is { Count: > 0 } known
            ? known : Enumerable.Range(1, ConsoleAbilities.Of(device).Channels)).Where(c => !used.Contains(c)));
        foreach (var member in people)
            if (!channels.ContainsKey(member.Label) && free.TryDequeue(out int next)) channels[member.Label] = next;
        return channels;
    }

    // Putting it into commands

    /// <param name="Problem">Why nothing can go out.</param>
    /// <param name="Midi">What goes to a MIDI output on this computer: the bytes, the output, and the words for it. Null bytes are a snapshot number a console doesn't have.</param>
    /// <param name="Skipped">How many actions the console has nothing for.</param>
    public sealed record Plan(string? Problem, IReadOnlyList<ConsoleCommand> Commands, IReadOnlyList<(byte[]? Bytes, int? Port, string Text, int Number)> Midi, int Skipped, IReadOnlyList<(int Channel, string Name)> Named)
    {
        public string Text => string.Join("\n", Midi.Select(m => m.Text).Concat(Commands.Select(c => c.Describe())));
    }

    public static Plan Prepare(JsonObject ask, DeviceProfile? device, bool sendsSnippets = false)
    {
        static Plan Refuse(string why) => new(why, [], [], 0, []);
        if (ask.Str("deviceId") is null) return Refuse("Not linked to a console device");
        if (device is not { Kind: DeviceProfile.Console }) return Refuse("Linked console device was removed");
        var commands = new List<ConsoleCommand>();
        var midi = new List<(byte[]?, int?, string, int)>();
        IReadOnlyList<(int, string)> named = [];

        // The names and snapshots first, as the Mac sends them.
        var abilities = ConsoleAbilities.Of(device);
        if (abilities.Names && ask.Arr("people") is { } people)
        {
            named = ChannelNames(device, Strings(people));
            commands.AddRange(named.Select(n => new ConsoleCommand.ChannelName(n.Item1, n.Item2)));
        }
        if (abilities.Stores && ask.Arr("titles") is { } titles)
            foreach (var (index, name) in SnapshotNames(device, Strings(titles), InRows(ask, "snapshotKeys"), InRows(ask, "snapshotNames")))
                commands.AddRange(device.Model?.Id switch
                {
                    "DiGiCo" => [new ConsoleCommand.NewSnapshot(index), new ConsoleCommand.SnapshotName(index, name)],
                    _ when sendsSnippets => [new ConsoleCommand.NewSnippet(index, name)],
                    _ => (ConsoleCommand[])[new ConsoleCommand.NewCue(index, name)],
                });

        string table = TableFor(device);
        var actions = (ask.Arr(table) ?? []).OfType<JsonObject>().Where(a => a.Bool("isEnabled") != false).ToList();
        int before = commands.Count;
        foreach (var action in actions)
            if ((table switch { Qu => QuCommand(action, device), Digico => DigicoCommand(action), _ => StandardCommand(action, device) }) is { } command) commands.Add(command);
        int built = commands.Count - before;
        if (table == Digico)
            foreach (var move in (ask.Arr(DigicoMidi) ?? []).OfType<JsonObject>().Where(a => a.Bool("isEnabled") != false))
            {
                int number = move.Int("snapshotNumber") ?? 1;
                string kind = move.Str("operation") ?? "next";
                midi.Add((SnapshotMidi(kind, number), move.Int("destinationUniqueID"), SnapshotMoves.FirstOrDefault(m => m.Value == kind).Name + (kind == "fire" ? $" {number}" : ""), number));
            }

        if (commands.Count + midi.Count > 0) return new(null, commands, midi, actions.Count - built, named);
        if (actions.Count > 0) return Refuse("No valid commands could be built for the configured actions");
        if (new[] { Standard, Qu, Digico, DigicoMidi }.Any(t => t != table && ask.Arr(t) is { Count: > 0 })) return Refuse("This node's actions don't apply to the linked console");
        if (ask.ContainsKey("people") && !abilities.Names) return Refuse($"{abilities.Name} doesn’t take channel names from Relay");
        if (ask.ContainsKey("people")) return Refuse("No one on the plan has a channel on this console");
        if (ask.ContainsKey("titles")) return Refuse(abilities.Stores ? "No plan is linked to this console, or it has no items yet" : $"{abilities.Name} doesn’t take snapshots from a plan");
        return Refuse("No actions configured on this node");
    }

    /// <summary>One text for each of the plan's items, empty ones included, or null when nothing was asked.</summary>
    public static IReadOnlyList<string>? InRows(JsonObject ask, string key) => ask.Arr(key) is { } list ? [.. list.Select(v => v is JsonValue text && text.TryGetValue(out string? s) ? s : "")] : null;

    private static IEnumerable<string> Strings(JsonArray list) => list.OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : "").Where(s => s.Length > 0);

    private static ConsoleCommand.RawMidi? QuCommand(JsonObject action, DeviceProfile device) =>
        QuMidi.Bytes(action, device.Json.Int("consoleBaseMidiChannel") is { } first ? first + 1 : action.Int("midiChannel") is >= 1 and <= 16 and var own ? own : 1) is { } bytes ? new(bytes) : null;

    private static ConsoleCommand.Osc DigicoCommand(JsonObject action)
    {
        int channel = action.Int("channelIndex") ?? 1;
        string kind = action.Str("kind") ?? "mute";
        if (kind == "macro") return new($"/Macros/Recall_Macro/{Math.Max(0, channel)}", Math.Max(0, channel));
        string path = DigicoChannels.FirstOrDefault(c => c.Value == action.Str("channelType")).Path ?? DigicoChannels[0].Path;
        return new($"{path}/{Math.Max(1, channel)}/{kind}", kind == "fader" ? (float)(action.Num("faderDb") ?? 0) : action.Bool("boolValue") == false ? 0f : 1f);
    }

    private static ConsoleCommand? StandardCommand(JsonObject action, DeviceProfile device)
    {
        string kind = action.Str("kind") ?? "sceneRecall", scene = (action.Str("sceneNumber") ?? "").Trim();
        int channel = action.Int("channelIndex") ?? 1;
        double level = action.Num("levelDb") ?? 0, pan = action.Num("panValue") ?? 0;
        if (!ConsoleAbilities.Of(device).StandardKinds.Contains(kind) || kind == "sceneRecall" && scene.Length == 0 || kind == "mute" && action.Str("muteMode") == "toggle") return null;
        bool on = action.Str("muteMode") != "off";
        if (device.Model?.Id != "Avid_VenueS6L")
            return kind switch
            {
                "mute" => new ConsoleCommand.Mute(channel, on), "level" => new ConsoleCommand.Level(channel, level), "pan" => new ConsoleCommand.Pan(channel, pan), _ => new ConsoleCommand.Scene(scene),
            };
        // VENUE has no fixed addresses: each one is set up on the console, and copied into the device's settings.
        string? address = device.Json.Str(VenueAddress(kind))?.Trim();
        return string.IsNullOrEmpty(address) ? null : new ConsoleCommand.Osc(address.Replace("{scene}", scene, StringComparison.Ordinal).Replace("{channel}", channel.ToString(CultureInfo.InvariantCulture), StringComparison.Ordinal), kind switch
        {
            "mute" => on, "level" => (int)Math.Round(Math.Clamp(level, -90, 10), MidpointRounding.AwayFromZero), "pan" => (int)Math.Round(Math.Clamp(pan, -1, 1) * 100, MidpointRounding.AwayFromZero), _ => true,
        });
    }

    public static string VenueAddress(string kind) => kind switch { "mute" => "venueMuteAddressTemplate", "level" => "venueLevelAddressTemplate", "pan" => "venuePanAddressTemplate", _ => "venueSceneRecallAddressTemplate" };

    /// <summary>A DiGiCo's snapshots over MIDI, on channel 16. Null for a number it can't fire.</summary>
    public static byte[]? SnapshotMidi(string kind, int number) => kind switch
    {
        "next" => [0xBF, 19, 127], "previous" => [0xBF, 19, 126],
        // 128 to a controller, from 16, with snapshot 1 as value 1.
        _ => number is >= 1 and <= 509 ? [0xBF, (byte)(16 + number / 128), (byte)(number % 128)] : null,
    };

    // In words

    public static string Summary(JsonObject action, DeviceProfile device)
    {
        int channel = action.Int("channelIndex") ?? 1;
        string kind = action.Str("kind") ?? "";
        static string Db(double? value) => (value ?? 0).ToString("0.#", CultureInfo.CurrentCulture) + " dB";
        if (TableFor(device) == Qu) return QuMidi.Summary(action);
        if (TableFor(device) == Digico)
            return kind == "macro" ? $"Macro #{channel}" : $"{(device.Json.Arr("digicoInputChannels") ?? []).OfType<JsonObject>().FirstOrDefault(c => action.Str("channelType") is "inputChannel" or null && c.Int("channel") == channel)?.Str("name") switch
            {
                { Length: > 0 } name => $"#{channel} — {name}", _ => $"{DigicoChannels.FirstOrDefault(c => c.Value == action.Str("channelType")).Name ?? "Input Channel"} {channel}",
            }} · {(kind == "fader" ? Db(action.Num("faderDb")) : action.Bool("boolValue") == false ? "Off" : "On")}";
        return kind switch
        {
            "mute" => $"Ch {channel} · {action.Str("muteMode") switch { "off" => "Unmute", "toggle" => "Toggle", _ => "Mute" }}", "level" => $"Ch {channel} · {Db(action.Num("levelDb"))}",
            "pan" => $"Ch {channel} · {QuMidi.PanName((int)Math.Round((action.Num("panValue") ?? 0) * 100, MidpointRounding.AwayFromZero))}",
            _ => $"Scene {(action.Str("sceneNumber")?.Trim() is { Length: > 0 } scene ? scene : IsYamaha(device) ? "1.00" : "1")}",
        };
    }

    /// <summary>Why an action won't send, or null.</summary>
    public static string? Problem(JsonObject action, DeviceProfile device)
    {
        if (TableFor(device) == Qu) return QuMidi.Problem(action);
        if (TableFor(device) == Digico || action.Str("kind") == "sceneRecall" && device.Model?.Id != "Avid_VenueS6L") return null;
        var abilities = ConsoleAbilities.Of(device);
        if (action.Str("kind") != "sceneRecall" && (action.Int("channelIndex") ?? 1) is var channel && (channel < 1 || channel > abilities.Channels)) return $"{abilities.Name} has channels 1–{abilities.Channels}, so this action won’t send.";
        return device.Model?.Id == "Avid_VenueS6L" && string.IsNullOrWhiteSpace(device.Json.Str(VenueAddress(action.Str("kind") ?? ""))) ? "Add this control’s OSC address in Settings › External Devices, so this action can send." : null;
    }
}
