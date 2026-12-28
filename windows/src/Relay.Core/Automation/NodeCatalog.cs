using System.Text.Json.Nodes;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.SharedValues;

namespace Relay.Core.Automation;

public enum NodeCategory { Sources, Triggers, Actions, Destinations, Utility, Unknown }

/// <summary>What a node may be linked to, as in Relay for Mac's GraphLinkPolicy.</summary>
public enum NodeRole
{
    Trigger, Action, ActionWithResults, DestinationAction, ConsoleDestination, VistaDestination,
    Repeater, Delay, Condition, Variable, Merge, Source, Unknown,
}

/// <param name="Table">The graph's dictionary that holds this kind's settings, by node id.</param>
/// <param name="Defaults">Every setting a new node has. Relay for Mac can't open a file that leaves one out.</param>
/// <param name="Also">Other dictionaries it keeps things in, such as a console's actions. They start out empty.</param>
/// <param name="OnWindows">Nodes that don't work here yet are shown and kept, but say so and never send.</param>
public sealed record NodeKind(
    string Key, string Title, string Subtitle, NodeCategory Category, string Icon, string? Table = null,
    Func<JsonObject>? Defaults = null, bool OnWindows = true, string? AddTitle = null, string? AddSubtitle = null, bool Preview = false, IReadOnlyList<string>? Also = null)
{
    /// <summary>Every dictionary of the graph that this kind keeps something in.</summary>
    public IEnumerable<string> Tables => (Table is null ? [] : new[] { Table }).Concat(Also ?? []);

    /// <summary>The name in the Add Node list, which differs from the node's own title in a few places.</summary>
    public string ListTitle => AddTitle ?? Title;
    public string ListSubtitle => AddSubtitle ?? Subtitle;

    public NodeRole Role => Key switch
    {
        "destination.console" => NodeRole.ConsoleDestination,
        "destination.vista" => NodeRole.VistaDestination,
        "utility.repeater" or "utility.toggle" or "utility.counter" or "utility.sequence" or "utility.latch" => NodeRole.Repeater,
        "utility.delay" => NodeRole.Delay,
        "utility.condition" => NodeRole.Condition,
        "utility.variable" => NodeRole.Variable,
        "utility.merge" => NodeRole.Merge,
        "action.smartLightControl" => NodeRole.ActionWithResults,
        _ when Category == NodeCategory.Triggers => NodeRole.Trigger,
        _ when Key.StartsWith("action.", StringComparison.Ordinal) =>
            Category == NodeCategory.Destinations ? NodeRole.DestinationAction : NodeRole.Action,
        _ when Key.StartsWith("moduleGroup.", StringComparison.Ordinal) || Key.StartsWith("source.", StringComparison.Ordinal) => NodeRole.Source,
        _ => NodeRole.Unknown,
    };
}

/// <summary>Every kind of node in Automation View, with the Mac app's names and settings.</summary>
public static class NodeCatalog
{
    public const string Button = "moduleGroup.button", Transcription = "moduleGroup.transcription", Words = "moduleGroup.wordTrigger";

    private static JsonObject New(params (string Key, JsonNode? Value)[] fields)
    {
        var json = new JsonObject { ["id"] = Json.NewId() };
        foreach (var (key, value) in fields)
            if (value is not null) json[key] = value;
        return json;
    }

    private const NodeCategory T = NodeCategory.Triggers, A = NodeCategory.Actions, D = NodeCategory.Destinations, U = NodeCategory.Utility, S = NodeCategory.Sources;

    public static IReadOnlyList<NodeKind> All { get; } =
    [
        // Triggers
        new("moduleGroup.manualTrigger", "Manual Trigger", "Manually fire a trigger event for testing.", T, "hand", AddSubtitle: "Tap a button to fire a trigger event"),
        new("moduleGroup.keystrokeTrigger", "Keystroke Trigger", "Emit events when a Relay keyboard shortcut is pressed.", T, "keyboard", "keystrokeTriggerConfigByNodeId",
            () => New(("keyEquivalent", ""), ("requiresCommand", true), ("requiresShift", false), ("requiresOption", false),
                ("requiresControl", false), ("allowsRepeat", false), ("cooldownSeconds", 0.0)),
            AddSubtitle: "Trigger automations from Relay keyboard shortcuts"),
        new("moduleGroup.oscReceive", "OSC Receive", "Emit events when OSC messages are received to drive actions.", T, "wireless", "oscReceiveConfigByNodeId",
            () => New(("listenPort", 9000), ("useCustomPort", false), ("customListenPort", 9000), ("emitEventKind", "osc.received")),
            AddSubtitle: "Receive OSC to trigger automations"),
        new("moduleGroup.midiReceive", "MIDI Receive", "Emit events when MIDI messages are received.", T, "piano", "midiReceiveConfigByNodeId",
            () => New(("messageType", "programChange"), ("emitEventKind", "midi.programChange")),
            AddSubtitle: "Receive MIDI Program Change to trigger automations"),
        new("moduleGroup.time", "Time", "Emit events on a schedule or at specific times.", T, "clock", "timeTriggerConfigByNodeId",
            () => New(("mode", "interval"), ("intervalSeconds", 60.0), ("timeOfDay", "09:00"), ("cooldownSeconds", 0.0)),
            AddSubtitle: "Time-based triggers"),
        new("moduleGroup.appState", "App State", "Emit events on app launch, live mode changes, or tab switches.", T, "app", "appStateTriggerConfigByNodeId",
            () => New(("eventKind", "enterLiveMode"), ("cooldownSeconds", 0.0)),
            AddSubtitle: "Fire on app launch, live mode changes, or tab switches"),
        new("moduleGroup.pcoItemChanged", "Planning Center",
            "Fires when Planning Center LIVE moves to the next item or an item runs over, or when the plan is loaded or refreshed in Relay.", T, "refresh",
            "pcoItemChangedConfigByNodeId", () => New(("cooldownSeconds", 2.0), ("titleFilter", ""), ("event", "liveItemChanged")),
            AddSubtitle: "Fire when LIVE moves to the next item or runs over, or the plan reloads"),
        new(Button, "Canvas Button", "Fires when this canvas button is pressed.", T, "button"),
        new("moduleGroup.valueTrigger", "Value", "Fires when one of Relay’s live values changes, matches something, or crosses a number.", T, "number", "valueTriggerConfigByNodeId", ValueRule.Create),
        new("moduleGroup.timecodeTrigger", "Timecode", "Fires when MIDI timecode reaches a set time, starts, or stops.", T, "timer", "timecodeTriggerConfigByNodeId",
            () => New(("event", "atTimecode"), ("timecode", "01:00:00:00"), ("sourceID", -1), ("cooldownSeconds", 0.0)),
            AddSubtitle: "Fire when MIDI timecode reaches a set time, starts, or stops", Preview: true),
        new("moduleGroup.dbThreshold", "dB Threshold", "Emit events when a SPL Meter crosses the selected threshold.", T, "speaker", "dbThresholdConfigByNodeId",
            () => New(("metric", "spl"), ("comparison", "above"), ("threshold", 70.0), ("cooldownSeconds", 2.0)), AddSubtitle: "Trigger events when a SPL Meter crosses a threshold"),
        new(Words, "Word Trigger", "Emit events when specific words are spoken.", T, "message", "wordTriggerConfigByNodeId", () => New(("rules", new JsonArray()))),
        new(Transcription, "Word Trigger", "Emit events when specific words are spoken.", T, "message", "wordTriggerConfigByNodeId", () => New(("rules", new JsonArray()))),
        new("moduleGroup.shure", "Shure Wireless", "Emit events from Shure wireless state (battery/RF/audio) to drive actions.", T, "mic", "shureTriggerConfigByNodeId", WirelessTrigger.Create),
        new("moduleGroup.sennheiser", "Sennheiser Wireless", "Emit events from Sennheiser wireless state (battery/RF/audio) to drive actions.", T, "mic", "sennheiserTriggerConfigByNodeId", WirelessTrigger.Create),
        new("moduleGroup.musicPlayer", "Music Player", "Fires when Spotify or Apple Music changes track, starts, pauses or closes.", T, "music", "musicTriggerConfigByNodeId",
            () => new JsonObject { ["app"] = "spotify", ["event"] = "trackChanged", ["cooldownSeconds"] = 1.0 }),
        new("moduleGroup.dawTransportTrigger", "DAW Transport", "Fires when a DAW Transport tile’s DAW starts or stops playing or recording.", T, "record", "dawTransportTriggerConfigByNodeId",
            () => New(("event", "playStarted"), ("cooldownSeconds", 0.0))),
        new("moduleGroup.proPresenterTrigger", "ProPresenter State", "Emit events when the ProPresenter slide, presentation, message, or timer changes.", T, "tv", "proPresenterTriggerConfigByNodeId",
            () => New(("event", "slideChanged"), ("filter", ""), ("cooldownSeconds", 0.5))),

        // Actions
        new("action.oscSend", "OSC Send", "Send a custom OSC message", A, "send", "oscSendActionConfigByNodeId",
            () => New(("targetIP", "127.0.0.1"), ("targetPort", 9000), ("address", "/"), ("arguments", new JsonArray()))),
        new("action.midiSend", "MIDI Send", "Send MIDI note, CC, PC, or SysEx", A, "piano", "midiSendActionConfigByNodeId",
            () => New(("messageKind", "noteOn"), ("channel", 1), ("note", 60), ("velocity", 100), ("program", 0), ("control", 1), ("value", 0), ("sysexHex", "")),
            AddSubtitle: "Send a MIDI note, CC, PC, or SysEx message"),
        new("action.httpRequest", "HTTP Request", "Send a GET, POST, or other HTTP request to any URL", A, "network", "httpRequestActionConfigByNodeId",
            () => New(("urlString", ""), ("method", "POST"), ("headersJSON", ""), ("body", ""), ("timeoutSeconds", 10.0))),
        new("action.notify", "Notify", "Post an in-app notification", A, "bell", "notifyActionConfigByNodeId",
            () => New(("title", "Automation"), ("message", ""), ("durationSeconds", 3.0))),
        new("action.appControl", "In-App Action", "Control Relay UI and document actions", A, "window", "appControlActionConfigByNodeId",
            () => New(("actionKind", "selectNextTab"), ("refreshDeviceOptions", RefreshOptions("allDevices")))),
        new("action.setVariable", "Set Variable", "Set a Variable node to a fixed value", A, "equal", "setVariableActionConfigByNodeId",
            () => New(("valueType", "text"), ("textValue", ""), ("numberValue", 0.0), ("booleanValue", false))),
        new(LanNotice.Key, "LAN Notification", "Send a notification to Relay peers on LAN", A, "wifi", LanNotice.Table, LanNotice.Create, AddTitle: "Send LAN Notification"),
        new("action.sendAllConsoles", "Send to All Consoles", "Send snapshots/assignments to all connected consoles", A, "bolt", "sendAllConsolesActionConfigByNodeId",
            () => New(("includeAssignments", true), ("includeSnapshots", true), ("staggerMs", 0))),
        new("action.smartLightControl", "Smart Light Control", "Control smart lights, plugs, and scenes", A, "bulb", LightAction.Table, LightAction.Create, Preview: true),

        // Destinations
        new("destination.console", "Console", "Send assignments, snapshots, and cues to a console", D, "sliders", ConsoleNode.Triggers, () => [],
            Also: [ConsoleNode.Devices, ConsoleNode.Standard, ConsoleNode.Qu, ConsoleNode.Digico, ConsoleNode.DigicoMidi]),
        new("destination.vista", "Vista", "Export cue lists and trigger basic Vista OSC commands", D, "bulb", "vistaNodeConfigByNodeId", VistaCommand.Create, Preview: true),
        new("action.proPresenterTrigger", "ProPresenter Trigger", "Trigger a ProPresenter action", D, "tv", "proPresenterTriggerActionConfigByNodeId", () => New(("triggerPath", "/v1/trigger/next"))),
        new("action.resolumeTrigger", "Resolume", "Fire a Resolume clip or column", D, "grid", "resolumeTriggerActionConfigByNodeId",
            () => New(("target", "clip"), ("targetName", ""), ("layerName", ""))),
        new("action.shureSend", "Shure Wireless", "Send control commands to a Shure receiver", D, "wireless", "shureSendActionConfigByNodeId", WirelessSend.CreateShure),
        new("action.sennheiserSend", "Sennheiser Wireless", "Send control commands to a Sennheiser receiver", D, "wireless", "sennheiserSendActionConfigByNodeId", WirelessSend.CreateSennheiser),
        new("action.klang", "KLANG", "Cue, mute, level or snapshot commands for a KLANG processor", D, "headphones", "klangActionConfigByNodeId", () => KlangAction.Create()),
        new("action.musicPlayer", "Music Player", "Play, pause, skip, volume or fade Spotify or Apple Music", D, "music", "musicActionConfigByNodeId", MusicAction.Create),
        new("action.companion", "Companion", "Press a Companion button or set a Companion variable", D, "grid", "companionActionConfigByNodeId", () => CompanionAction.Create(), Preview: true),

        // Utilities
        new("utility.repeater", "Repeater", "Repeat downstream actions with a delay.", U, "repeat", "repeaterActionConfigByNodeId",
            () => New(("outputCount", 2), ("repeatCount", 1), ("delayMs", 250)), AddSubtitle: "Repeat downstream actions with a delay"),
        new("utility.delay", "Delay", "Wait before passing a trigger downstream.", U, "clock", "delayActionConfigByNodeId",
            () => New(("delayMs", 500)), AddSubtitle: "Pause a trigger before continuing"),
        new("utility.merge", "Merge", "Combine multiple trigger inputs into a single output", U, "merge"),
        new("utility.toggle", "Toggle", "Alternates between two outputs on each trigger fire", U, "toggle", "toggleNodeConfigByNodeId",
            () => New(("currentState", false), ("resetOnLaunch", false))),
        new("utility.counter", "Counter", "Fire downstream only after receiving N triggers", U, "number", "counterNodeConfigByNodeId",
            () => New(("threshold", 3), ("currentCount", 0), ("resetAfterFire", true), ("resetOnLaunch", false))),
        new("utility.sequence", "Sequence", "Cycle through outputs in order on each trigger fire", U, "list", "sequenceNodeConfigByNodeId",
            () => New(("stepCount", 3), ("currentStep", 0), ("resetOnLaunch", false))),
        new("utility.latch", "Latch / Gate", "Block or allow triggers based on an enabled/disabled state", U, "unlock", "latchNodeConfigByNodeId",
            () => New(("isEnabled", true), ("resetOnLaunch", false))),
        new("utility.condition", "If / Else", "Branch downstream flow using payload or variable values.", U, "branch", "conditionNodeConfigByNodeId",
            () => New(("sourceKind", "payloadBoolean"), ("operator", "isTrue"), ("comparisonText", ""), ("comparisonNumber", 0.0), ("comparisonBoolean", true)),
            AddSubtitle: "Branch flow using payload or variable values", Preview: true),
        new("utility.variable", "Variable", "Store a text, number, or boolean value for reuse", U, "text", "variableNodeConfigByNodeId",
            () => New(("name", ""), ("valueType", "text"), ("manualTextValue", ""), ("manualNumberValue", 0.0), ("manualBooleanValue", false))),

        // Sources
        new("source.staticLabel", "Static Label", "Use a fixed text label", S, "tag", "staticLabelSourceConfigByNodeId", () => New(("mode", "singleValue"), ("label", ""))),
        new("source.currentTime", "Current Time", "Provides the current time of day as text or a number", S, "clock", "currentTimeSourceConfigByNodeId",
            () => New(("format", "timeOfDay"))),
        new("source.roster", "Roster Value", "Use a value from the tab roster", S, "table", "rosterSourceConfigByNodeId", () => New(("mode", "singleValue"))),
        new("source.consoleImport", "Console Channel Name", "Use a synced/imported console channel name", S, "sliders", "consoleLabelSourceConfigByNodeId",
            () => New(("mode", "allChannels"), ("channelIndex", 1))),
        new("source.wirelessImport", "Wireless Channel Name", "Use a cached wireless channel name", S, "wireless", "wirelessLabelSourceConfigByNodeId",
            () => New(("mode", "allChannels"), ("deviceKind", "shure"), ("channelIndex", 1))),
        new(People.Plan, "Planning Center", "Service plan, items, schedule, and LIVE", S, "list"),
        new(People.Node, "People", "Team members and assignments", S, "people", Also: [People.Source, People.Teams, People.Custom]),
    ];

    private static readonly Dictionary<string, NodeKind> byKey = All.ToDictionary(k => k.Key);

    public static JsonObject RefreshOptions(string scope) => new() { ["targetScope"] = scope, ["selectedDeviceIDs"] = new JsonArray() };

    public static NodeKind Info(string key) => byKey.GetValueOrDefault(key) ?? new(key, "Step", "", Category(key), "cube", OnWindows: false);

    private static NodeCategory Category(string key) => key.Split('.')[0] switch
    {
        "action" => A, "destination" => D, "utility" => U, "source" or "moduleGroup" => S, _ => NodeCategory.Unknown,
    };

    /// <summary>The Add Node list: what can be made here. A Canvas Button or Word Trigger node comes from its tile.</summary>
    public static IEnumerable<NodeKind> Addable => All.Where(k => k.OnWindows && k.Key is not (Button or Transcription or Words))
        .OrderBy(k => k.ListTitle, StringComparer.CurrentCultureIgnoreCase);
}

public static class LinkPolicy
{
    private static readonly HashSet<NodeRole> none = [];

    public static IReadOnlySet<NodeRole> SourcesFor(NodeRole receiver) => receiver switch
    {
        NodeRole.ConsoleDestination or NodeRole.DestinationAction or NodeRole.VistaDestination => new HashSet<NodeRole>
            { NodeRole.Trigger, NodeRole.Source, NodeRole.Repeater, NodeRole.Delay, NodeRole.Condition, NodeRole.Merge, NodeRole.ActionWithResults },
        NodeRole.Action or NodeRole.ActionWithResults => new HashSet<NodeRole>
            { NodeRole.Trigger, NodeRole.Repeater, NodeRole.Delay, NodeRole.Condition, NodeRole.Merge, NodeRole.ActionWithResults },
        NodeRole.Merge => new HashSet<NodeRole> { NodeRole.Trigger, NodeRole.Condition, NodeRole.Repeater, NodeRole.Delay, NodeRole.ActionWithResults },
        NodeRole.Repeater => new HashSet<NodeRole> { NodeRole.Trigger, NodeRole.Condition, NodeRole.Delay, NodeRole.Merge, NodeRole.ActionWithResults },
        NodeRole.Delay => new HashSet<NodeRole> { NodeRole.Trigger, NodeRole.Condition, NodeRole.Repeater, NodeRole.Merge, NodeRole.ActionWithResults },
        NodeRole.Condition => new HashSet<NodeRole>
            { NodeRole.Trigger, NodeRole.Condition, NodeRole.Repeater, NodeRole.Delay, NodeRole.Merge, NodeRole.ActionWithResults },
        NodeRole.Variable => new HashSet<NodeRole>
        {
            NodeRole.Trigger, NodeRole.Repeater, NodeRole.Delay, NodeRole.Condition, NodeRole.Source, NodeRole.Variable, NodeRole.Merge, NodeRole.ActionWithResults,
        },
        _ => none,
    };

    public static bool Allows(NodeRole source, NodeRole receiver) => SourcesFor(receiver).Contains(source);

    /// <summary>Why a link was refused, to follow “Can’t link: ”. Null when it's allowed.</summary>
    public static string? Refusal(GraphNode source, GraphNode receiver, string sourceName, string receiverName)
    {
        if (Json.SameId(source.Id, receiver.Id)) return "a node can’t link to itself.";
        if (SourcesFor(receiver.Kind.Role).Count == 0) return $"{receiverName} doesn’t accept incoming links.";
        return Allows(source.Kind.Role, receiver.Kind.Role) ? null : $"{sourceName} can’t connect to {receiverName}.";
    }
}
