using System.Globalization;
using System.Text.Json.Nodes;
using Relay.Core.Gear;
using Relay.Core.SharedValues;

namespace Relay.Core.Automation;

/// <summary>What automations ask of the app itself.</summary>
public interface IAutomationHost
{
    void Notify(string title, string message, double seconds);

    /// <summary>Runs an In-App Action. The answer is why it couldn't, or null.</summary>
    string? Run(string command);
}

/// <summary>Sends to the gear and apps this computer is connected to, for the nodes and buttons that control them.</summary>
public interface IAutomationGear
{
    /// <summary>What it would do, in words. Says so when it couldn't.</summary>
    string Describe(string actionKey, JsonObject settings);

    /// <param name="source">What asked for it, for gear that keeps a list of what Relay changed.</param>
    Task<(string? Failure, string Detail)> Send(string actionKey, JsonObject settings, string source = "Automation");
}

public enum NodeRun { Sending, Sent, Failed, NotSent }

/// <summary>What a node last did, shown under its title.</summary>
public sealed record NodeStatus(NodeRun Run, string Detail, DateTime At);

[Flags]
public enum KeyModifiers { None = 0, Ctrl = 1, Shift = 2, Alt = 4 }

/// <summary>
/// Runs the open dashboard's automations. Everything happens on the UI thread; a Delay or a Repeater waits
/// without holding it up. Every send to the outside goes through <see cref="Perform"/>, which is where Hold,
/// Live Mode and Sandbox Mode stop it.
/// </summary>
public sealed class AutomationRuntime
{
    public const string HeldReason = "Automations are held", NotLiveReason = "Live Mode is off";
    private static readonly TimeSpan shortest = TimeSpan.FromSeconds(0.2);
    private const string ManualPress = "manual.trigger", TilePress = "canvas.button";

    private readonly DashboardSession session;
    private readonly IAutomationOutput output;
    private readonly IAutomationHost host;
    private readonly AutomationSandbox sandbox;

    private readonly Dictionary<string, NodeStatus> statuses = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, (int Count, DateTime Last)> fires = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, ConditionResult> conditions = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, DateTime> lastFire = new(StringComparer.OrdinalIgnoreCase), lastMatch = new(StringComparer.OrdinalIgnoreCase),
        heardHere = new(StringComparer.OrdinalIgnoreCase), passedHere = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> atTime = new(StringComparer.OrdinalIgnoreCase);
    private readonly List<(string Message, DateTime At)> sentMidi = [];
    private readonly Dictionary<(string? Tab, string Node), JsonObject> beforeSandbox = [];
    private IReadOnlyList<Board>? boards;
    private CancellationTokenSource flows = new();
    private bool wasLive, launched;
    private string? shownTab;

    public AutomationRuntime(DashboardSession session, IAutomationOutput output, IAutomationHost host, AutomationSandbox? sandbox = null, SharedValueStore? values = null)
    {
        Sources = new(values) { File = () => session.File, Shown = () => session.Tab };
        (this.session, this.output, this.host, this.sandbox) = (session, output, host, sandbox ?? AutomationSandbox.Shared);
        session.Opened += OnOpened;
        session.Changed += OnSessionChanged;
        this.sandbox.Switched += OnSandboxSwitched;
    }

    public Func<DateTime> Now { get; init; } = () => DateTime.Now;
    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = Task.Delay;

    /// <summary>The snapshot names typed for each console.</summary>
    public SnapshotEdits Snapshots { get; } = new();

    /// <summary>The “When Not Live” setting: sends wait until Live Mode is on.</summary>
    public bool HoldsWhenNotLive { get; set; } = true;

    /// <summary>
    /// Set by whatever shares a dashboard between computers: why this one doesn't send now, such as another
    /// computer running the automations. Presses here still send. Null when this computer sends.
    /// </summary>
    public Func<string?>? RunnerHold { get; set; }

    /// <summary>Shared Values, rosters and channel names, for what automations read.</summary>
    public GraphSources Sources { get; }

    /// <summary>ProPresenter, Resolume, KLANG and the music players. Null when there are none to send to.</summary>
    public IAutomationGear? Equipment { get; set; }

    /// <summary>Shows a notice on linked computers. Null when there's no sharing to send it with.</summary>
    public Func<LanNotice, Task<(string? Failure, string Detail)>>? Notices { get; set; }

    public bool IsHeld { get; private set; }

    /// <summary>Hold went on or off.</summary>
    public event Action? HeldChanged;

    /// <summary>A trigger that only this computer got came in while another one sends.</summary>
    public event Action<HeardTrigger>? HeardForAnother;

    /// <summary>A node's status, count or last result changed. The argument is the node.</summary>
    public event Action<string>? NodeChanged;

    /// <summary>A node couldn't do what it's for: the node, what kind of send it was, and why.</summary>
    public event Action<string, string, string>? SendFailed;

    public NodeStatus? Status(string id) => statuses.GetValueOrDefault(id);
    public (int Count, DateTime Last)? Fires(string id) => fires.TryGetValue(id, out var f) ? f : null;
    public ConditionResult? LastCheck(string id) => conditions.GetValueOrDefault(id);

    public void Dismiss(string id)
    {
        if (statuses.Remove(id)) NodeChanged?.Invoke(id);
    }

    private void Report(string id, NodeRun run, string detail = "")
    {
        statuses[id] = new(run, detail, Now());
        NodeChanged?.Invoke(id);
        if (run == NodeRun.Failed) SendFailed?.Invoke(id, SourceName(BoardOf(id)?.Graph.Nodes[id].Kind.Key), detail);
    }

    private static string SourceName(string? key) => key switch
    {
        ConsoleNode.Key => "Console action", "action.sendAllConsoles" => "Console send", "action.proPresenterTrigger" => "ProPresenter", "action.appControl" => "App control", LightAction.Key => "Smart light", _ => "Action",
    };

    private SharedValueStore Values => Sources.Values;
    private readonly ValueTriggers valueTriggers = new();

    private IReadOnlyList<Board> Boards => boards ??= session.File is { } file ? AutomationBoards.Running(file) : [];

    private Board? BoardOf(string nodeId) => Boards.FirstOrDefault(b => b.Graph.Nodes.ContainsKey(nodeId));

    // What stops what

    public void SetHeld(bool held)
    {
        if (held == IsHeld) return;
        IsHeld = held;
        if (held) StopWaiting();
        HeldChanged?.Invoke();
    }

    /// <summary>Drops whatever is waiting in a Delay or a Repeater, so nothing sends later as a surprise.</summary>
    private void StopWaiting()
    {
        flows.Cancel();
        flows = new();
    }

    private void OnOpened()
    {
        boards = null;
        StopWaiting();
        foreach (var table in new System.Collections.IDictionary[] { statuses, fires, conditions, lastFire, lastMatch, heardHere, passedHere, words, passedWords }) table.Clear();
        atTime.Clear();
        beforeSandbox.Clear();
        Snapshots.Clear();
        wasLive = false;
        shownTab = session.Tab?.Id;
        if (!session.IsOpen) return;
        foreach (var board in Boards)
            foreach (var node in board.Graph.Nodes.Values)
                if (board.Graph.Saved(node) is { } settings && settings.Bool("resetOnLaunch") == true)
                    session.StoreAutomation(board.TabId, node.Id, s => Reset(node.Kind.Key, s), isUnsavedChange: false);
        if (sandbox.IsOn) Remember();
        if (launched) return;
        launched = true;
        AppState("appLaunch");
    }

    public static void Reset(string kind, JsonObject settings)
    {
        switch (kind)
        {
            case "utility.toggle": settings["currentState"] = false; break;
            case "utility.counter": settings["currentCount"] = 0; break;
            case "utility.sequence": settings["currentStep"] = 0; break;
            case "utility.latch": settings["isEnabled"] = true; break;
        }
    }

    private void OnSessionChanged(SessionChange change)
    {
        boards = null;
        if (!session.IsOpen) return;
        if (session.IsLive != wasLive)
        {
            wasLive = session.IsLive;
            if (!wasLive && HoldsWhenNotLive) StopWaiting();
            AppState(wasLive ? "enterLiveMode" : "exitLiveMode");
        }
        if (Json.SameId(shownTab, session.Tab?.Id)) return;
        shownTab = session.Tab?.Id;
        AppState("tabSwitch");
    }

    private static bool KeepsState(GraphNode node) => node.Kind.Key is "utility.toggle" or "utility.counter" or "utility.sequence" or "utility.latch";

    private void Remember()
    {
        beforeSandbox.Clear();
        foreach (var board in Boards)
            foreach (var node in board.Graph.Nodes.Values.Where(KeepsState))
                beforeSandbox[(board.TabId, node.Id)] = (JsonObject)board.Graph.Settings(node).DeepClone();
    }

    /// <summary>Trying things out leaves no trace: toggles, counters, sequences and latches go back as they were.</summary>
    private void OnSandboxSwitched(bool on)
    {
        StopWaiting();
        if (on)
        {
            Remember();
            return;
        }
        foreach (var ((tab, id), before) in beforeSandbox)
        {
            if (session.File is null || AutomationBoards.Find(session.File, tab) is not { } graph || !graph.Nodes.TryGetValue(id, out var node)) continue;
            string field = node.Kind.Key switch { "utility.toggle" => "currentState", "utility.counter" => "currentCount", "utility.sequence" => "currentStep", _ => "isEnabled" };
            if (before[field] is not { } value || JsonNode.DeepEquals(graph.Settings(node)[field], value)) continue;
            session.StoreAutomation(tab, id, s => s[field] = value.DeepClone());
            NodeChanged?.Invoke(id);
        }
        beforeSandbox.Clear();
    }

    // Triggers

    /// <summary>The Fire Trigger button.</summary>
    public Task Fire(string nodeId) => Trigger(nodeId, ManualPress, new(nodeId));

    /// <summary>A Button tile was pressed. The port says which of its buttons, when it has more than one.</summary>
    public Task Press(string moduleId, string buttonId, int buttonCount) =>
        Trigger(moduleId, TilePress, new(moduleId), ButtonPort(moduleId, buttonId, buttonCount));

    private Task Trigger(string nodeId, string source, Payload payload, string? port = null)
    {
        if (BoardOf(nodeId) is not { } board) return Task.CompletedTask;
        var now = Now();
        // A bounced press or two reports of one event count once.
        string key = $"{nodeId}|{port}";
        if (lastFire.TryGetValue(key, out var last) && now - last < shortest && now >= last) return Task.CompletedTask;
        lastFire[key] = now;
        if (HeardTrigger.KindOf(source) is { } heard)
        {
            // Already sent for a linked computer that got the same one first.
            if (IsRecent(passedHere, nodeId, now)) return Task.CompletedTask;
            heardHere[nodeId] = now;
            if (!sandbox.IsOn && RunnerHold?.Invoke() is not null) HeardForAnother?.Invoke(new(nodeId, heard, payload.Text, payload.Number, payload.Boolean));
        }
        fires[nodeId] = (fires.GetValueOrDefault(nodeId).Count + 1, now);
        Values.HearTrigger(nodeId, payload.Text, payload.Number, payload.Boolean, now);
        NodeChanged?.Invoke(nodeId);

        var node = board.Graph.Nodes[nodeId];
        if (sandbox.IsOn && board.Graph.Downstream(nodeId, port).Any())
            sandbox.Log(SandboxEntryKind.Trigger, source == TilePress ? "Button tile" : node.Kind.Title, payload.Text ?? "");
        return Start(board, source, payload, flow => Branches(nodeId, port, [], flow));
    }

    private static bool IsRecent(Dictionary<string, DateTime> times, string id, DateTime now) =>
        times.TryGetValue(id, out var at) && now >= at && now - at < TimeSpan.FromSeconds(1);

    /// <summary>
    /// Runs a trigger a linked computer heard, unless this one heard the same a moment ago. False when it isn't on
    /// this dashboard. It can be one this app doesn't listen for itself, such as a spoken word.
    /// </summary>
    public bool TakeTrigger(HeardTrigger trigger)
    {
        if (BoardOf(trigger.NodeId) is not { } board || !HeardTrigger.CanBe(board.Graph.Nodes[trigger.NodeId].Kind.Key)) return false;
        var now = Now();
        string? port = null;
        if (trigger.RuleId is { } id)
        {
            if (board.Graph.Json.Obj("wordTriggerConfigByNodeId")?.Obj(trigger.NodeId)?.Arr("rules")?.OfType<JsonObject>().FirstOrDefault(r => Json.SameId(r.Str("id"), id)) is not { } rule) return false;
            if (words.TryGetValue(id, out var heard) && now >= heard.Fired && now - heard.Fired < SameWord(rule)
                || passedWords.TryGetValue(id, out var passed) && now >= passed && now - passed < WordCooldown(rule)) return true;
            passedWords[id] = now;
            port = WordPort(board, trigger.NodeId, id);
        }
        else if (IsRecent(heardHere, trigger.NodeId, now)) return true;
        else passedHere[trigger.NodeId] = now;
        _ = Trigger(trigger.NodeId, "forwarded." + trigger.Kind, new(trigger.NodeId, trigger.Text, trigger.Number, trigger.Boolean), port);
        return true;
    }

    private static string? ButtonPort(string moduleId, string buttonId, int buttonCount) => buttonCount > 1 ? Ports.Button(moduleId, buttonId) : null;

    /// <summary>Whether a press of this button starts anything here.</summary>
    public bool HasAutomation(string moduleId, string buttonId, int buttonCount) =>
        BoardOf(moduleId)?.Graph.Downstream(moduleId, ButtonPort(moduleId, buttonId, buttonCount)).Any() == true;

    /// <summary>In Sandbox Mode, notes a press that would have gone to another computer. False when it's off.</summary>
    public bool LogInsteadOfPressing(string what)
    {
        if (sandbox.IsOn) sandbox.Log(SandboxEntryKind.NotSent, "Button tile", what);
        return sandbox.IsOn;
    }

    /// <summary>The Test button on a utility: what it does when a trigger reaches it.</summary>
    public Task Test(string nodeId)
    {
        if (BoardOf(nodeId) is not { } board || !board.Graph.Nodes.TryGetValue(nodeId, out var node)) return Task.CompletedTask;
        return Start(board, ManualPress, new(nodeId), flow => Reach(new("", "", node), [], flow));
    }

    /// <summary>The Run button on an action.</summary>
    /// <param name="part">For a Console node's Test buttons: "actions", "names" or "snapshots".</param>
    public Task RunAction(string nodeId, string? part = null)
    {
        if (BoardOf(nodeId) is not { } board || !board.Graph.Nodes.TryGetValue(nodeId, out var node)) return Task.CompletedTask;
        var flow = new Flow(board.TabId, board.Graph, new(nodeId), null, true, sandbox.IsOn, flows.Token);
        return Perform(node, flow, null, part);
    }

    private Task Match(Board board, GraphNode node, string source, Payload payload, double cooldown = 0)
    {
        var now = Now();
        if (lastMatch.TryGetValue(node.Id, out var last) && now >= last && now - last < Longer(shortest, cooldown)) return Task.CompletedTask;
        lastMatch[node.Id] = now;
        if (!board.Graph.Downstream(node.Id).Any(c => c.Target.Kind.Category is NodeCategory.Actions or NodeCategory.Destinations or NodeCategory.Utility))
            return Task.CompletedTask;
        return Trigger(node.Id, source, payload);
    }

    private static TimeSpan Longer(TimeSpan least, double seconds) => TimeSpan.FromSeconds(Math.Clamp(seconds, least.TotalSeconds, 86400 * 7));

    private IEnumerable<(Board Board, GraphNode Node, JsonObject Settings)> Triggers(string kind) =>
        from board in Boards from node in board.Graph.Nodes.Values where node.Kind.Key == kind select (board, node, board.Graph.Settings(node));

    /// <summary>Runs time triggers. Called once a second.</summary>
    public Task Tick()
    {
        var now = Now();
        var running = new List<Task>();
        foreach (var (board, node, settings) in Triggers("moduleGroup.time").ToList())
        {
            double cooldown = settings.Num("cooldownSeconds") ?? 0;
            if (settings.Str("mode") == "atTime")
            {
                bool matches = now.ToString("HH:mm", CultureInfo.InvariantCulture) == settings.Str("timeOfDay");
                bool begins = matches && !atTime.Contains(node.Id);
                if (matches) atTime.Add(node.Id);
                else atTime.Remove(node.Id);
                if (begins) running.Add(Match(board, node, "runtime.time", new(node.Id), cooldown));
                continue;
            }
            // The clock is only looked at once a second, so without some slack a 1-second timer would fire every 2.
            double every = Math.Max(1, settings.Num("intervalSeconds") ?? 60);
            if (lastMatch.TryGetValue(node.Id, out var last) && now >= last && (now - last).TotalSeconds < Math.Max(every, cooldown) - Math.Min(0.25, every * 0.25)) continue;
            running.Add(Match(board, node, "runtime.time", new(node.Id)));
        }
        // Relay's own values only count while it's listening for them, which is in Live Mode.
        if (!session.IsLive) valueTriggers.Clear();
        else
            foreach (var (node, value) in valueTriggers.Check([.. Watching("moduleGroup.valueTrigger").Select(t => (t.NodeId, ValueRule.From(t.Settings)))], now, Values.Reading))
                running.Add(Happened(node, "value", value.Display, value.AsNumber, 0, value.AsBoolean));
        return Task.WhenAll(running);
    }

    /// <summary>The custom ports OSC Receive nodes listen on, besides the one in Settings.</summary>
    public IReadOnlySet<int> OscPorts => Triggers("moduleGroup.oscReceive").Where(t => t.Settings.Bool("useCustomPort") == true)
        .Select(t => t.Settings.Int("customListenPort") ?? 0).Where(p => p is > 0 and <= 65535).ToHashSet();

    /// <param name="isMainPort">It came in on the port set in Settings.</param>
    public Task Osc(OscMessage message, int port, bool isMainPort)
    {
        var (text, number, boolean) = message.Values();
        Values.HearOsc(message.Address, text, number, boolean, Now());
        return Task.WhenAll(Triggers("moduleGroup.oscReceive").Where(t =>
            (t.Settings.Bool("useCustomPort") == true ? t.Settings.Int("customListenPort") == port : isMainPort)
            && (t.Settings.Str("addressFilter")?.Trim() is not { Length: > 0 } address || address == message.Address.Trim()))
            .ToList().Select(t => Match(t.Board, t.Node, "runtime.osc", new(t.Node.Id, text, number, boolean))));
    }

    /// <summary>One complete MIDI message, such as 90 3C 64 or a whole SysEx.</summary>
    public Task MidiReceived(byte[] message)
    {
        if (message.Length == 0) return Task.CompletedTask;
        // A message this app just sent can come straight back through a loop. It isn't a new one.
        var now = Now();
        sentMidi.RemoveAll(s => now - s.At > TimeSpan.FromSeconds(0.3) || s.At > now);
        if (sentMidi.Any(s => s.Message == Convert.ToHexString(message))) return Task.CompletedTask;
        return Task.WhenAll(Triggers("moduleGroup.midiReceive").Where(t => MidiMatches(t.Settings, message)).ToList()
            .Select(t => Match(t.Board, t.Node, "runtime.midi", new(t.Node.Id))));
    }

    private static bool MidiMatches(JsonObject settings, byte[] m)
    {
        int status = m[0] < 0xF0 ? m[0] & 0xF0 : m[0];
        int first = m.Length > 1 ? m[1] : 0, second = m.Length > 2 ? m[2] : 0;
        string? kind = status switch
        {
            0x90 when second > 0 => "noteOn", 0x80 or 0x90 => "noteOff", 0xC0 => "programChange", 0xB0 => "controlChange", 0xF0 => "sysex", _ => null,
        };
        string wanted = settings.Str("messageType") ?? "programChange";
        if (kind is null || wanted != "any" && wanted != kind) return false;
        if (wanted == "any") return true;
        bool Is(string filter, int value) => settings.Int(filter) is not { } f || f == value;
        if (kind == "sysex")
            return (settings.Str("sysexPrefixHex")?.Trim() is not { Length: > 0 } prefix) || Midi.Hex(prefix) is { } bytes && m.AsSpan().StartsWith(bytes);
        return Is("channelFilter", (m[0] & 0x0F) + 1) && kind switch
        {
            "programChange" => Is("programFilter", first),
            "controlChange" => Is("ccNumberFilter", first) && Is("ccValueFilter", second),
            _ => Is("noteFilter", first),
        };
    }

    /// <summary>A key went down. True when a Keystroke Trigger uses it.</summary>
    /// <param name="isTyping">A text field has the keyboard, so only shortcuts with Ctrl count.</param>
    public bool Key(string key, KeyModifiers held, bool isRepeat, bool isTyping)
    {
        bool used = false;
        foreach (var (board, node, settings) in Triggers("moduleGroup.keystrokeTrigger").ToList())
        {
            if (settings.Str("keyEquivalent")?.Trim() is not { Length: > 0 } wanted || !string.Equals(wanted, key, StringComparison.OrdinalIgnoreCase)) continue;
            if (ShortcutKeys(settings) != held || isTyping && !held.HasFlag(KeyModifiers.Ctrl)) continue;
            used = true;
            if (isRepeat && settings.Bool("allowsRepeat") != true) continue;
            _ = Match(board, node, "runtime.keystroke", new(node.Id, Shortcut(settings), null, true), settings.Num("cooldownSeconds") ?? 0);
        }
        return used;
    }

    /// <summary>Command on the Mac is Ctrl here. Its Control key has no match on Windows, so that's Ctrl too.</summary>
    private static KeyModifiers ShortcutKeys(JsonObject s) =>
        ((s.Bool("requiresCommand") ?? true) || s.Bool("requiresControl") == true ? KeyModifiers.Ctrl : 0)
        | (s.Bool("requiresShift") == true ? KeyModifiers.Shift : 0) | (s.Bool("requiresOption") == true ? KeyModifiers.Alt : 0);

    public static string Shortcut(JsonObject settings)
    {
        var keys = ShortcutKeys(settings);
        var parts = new[] { KeyModifiers.Ctrl, KeyModifiers.Shift, KeyModifiers.Alt }.Where(k => keys.HasFlag(k)).Select(k => k.ToString());
        return settings.Str("keyEquivalent")?.Trim() is { Length: > 0 } key ? string.Join('+', parts.Append(key.ToUpperInvariant())) : "";
    }

    private void AppState(string kind)
    {
        foreach (var (board, node, settings) in Triggers("moduleGroup.appState").ToList())
            if (settings.Str("eventKind") == kind)
                _ = Match(board, node, "runtime.appState." + kind, new(node.Id), settings.Num("cooldownSeconds") ?? 0);
    }

    /// <summary>A plan was loaded or refreshed.</summary>
    public Task PlanUpdated(IReadOnlyList<string> titles) => Plan("planUpdated", titles.FirstOrDefault() ?? "",
        filter => titles.Any(t => string.Equals(t.Trim(), filter, StringComparison.OrdinalIgnoreCase)));

    /// <summary>Planning Center LIVE moved to an item, or the item it's on ran over.</summary>
    public Task LiveItem(string title, bool overran) => Plan(overran ? "liveItemOverran" : "liveItemChanged", title,
        filter => string.Equals(title.Trim(), filter, StringComparison.OrdinalIgnoreCase));

    private Task Plan(string kind, string text, Func<string, bool> matches) => Task.WhenAll(Triggers("moduleGroup.pcoItemChanged").Where(t =>
        (t.Settings.Str("event") ?? "planUpdated") == kind && (t.Settings.Str("titleFilter")?.Trim() is not { Length: > 0 } filter || matches(filter)))
        .ToList().Select(t => Match(t.Board, t.Node, "runtime.pco", new(t.Node.Id, text), t.Settings.Num("cooldownSeconds") ?? 0)));

    /// <summary>Planning Center triggers that follow LIVE, which the app has to keep checking for them.</summary>
    public bool WantsLive => Triggers("moduleGroup.pcoItemChanged").Any(t => t.Settings.Str("event") is "liveItemChanged" or "liveItemOverran" && t.Board.Graph.Downstream(t.Node.Id).Any());

    // Gear and other apps. What watches them asks which triggers there are, and says what happened.

    /// <summary>The triggers of a kind that are linked to something.</summary>
    public IReadOnlyList<(string NodeId, JsonObject Settings)> Watching(string kind) =>
        [.. Triggers(kind).Where(t => t.Board.Graph.Downstream(t.Node.Id).Any()).Select(t => (t.Node.Id, t.Settings))];

    /// <param name="cooldown">Null for the trigger's own setting.</param>
    public Task Happened(string nodeId, string source, string? text = null, double? number = null, double? cooldown = null, bool? boolean = null) =>
        BoardOf(nodeId) is { } board && board.Graph.Nodes.TryGetValue(nodeId, out var node)
            ? Match(board, node, "runtime." + source, new(nodeId, text, number, boolean), cooldown ?? board.Graph.Settings(node).Num("cooldownSeconds") ?? 0) : Task.CompletedTask;

    /// <summary>The gear nodes automations can send to, with their settings.</summary>
    public IEnumerable<JsonObject> Actions(string kind) =>
        from board in Boards from node in board.Graph.Nodes.Values where node.Kind.Key == kind select board.Graph.Settings(node);

    /// <summary>An SPL Meter measured something.</summary>
    public Task Measured(string moduleId, Audio.SplSample sample)
    {
        if (session.File is not { } file) return Task.CompletedTask;
        var triggers = Triggers("moduleGroup.dbThreshold").ToList();
        if (triggers.Count == 0) return Task.CompletedTask;
        var running = new List<Task>();
        foreach (var tab in file.Tabs.Where(t => !t.IsMirror))
        {
            if (tab.Tiles.FirstOrDefault(t => t.Modules.Any(m => Json.SameId(m.Id, moduleId))) is not { } tile) continue;
            string? boardTab = AutomationBoards.HasOwnBoard(tab) ? tab.Id : null;
            bool isOnlyMeter = tab.Tiles.Count(t => t.Modules.Any(m => m.Type == "dbReader")) == 1;
            // Another tab's own node hears that tab's meters.
            var others = file.Tabs.Where(t => !Json.SameId(t.Id, tab.Id)).Select(t => AutomationGraph.TileNodeId(t.Id, "moduleGroup.dbThreshold")).ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var (board, node, settings) in triggers)
            {
                if (!(board.TabId is null ? boardTab is null : Json.SameId(board.TabId, boardTab)) || others.Contains(node.Id)) continue;
                if (boardTab is not null && !isOnlyMeter && !board.Graph.Links.Any(l => l.IsEnabled && Json.SameId(board.Graph.ToNode(l), node.Id) && Json.SameId(board.Graph.FromNode(l), tile.Id))) continue;
                double value = settings.Str("metric") switch { "peak" => sample.Peak, "rawDbFS" => sample.Raw, "rawPeakDbFS" => sample.RawPeak, _ => sample.Level };
                double limit = settings.Num("threshold") ?? 70;
                if (settings.Str("comparison") == "below" ? value <= limit : value >= limit)
                    running.Add(Match(board, node, "runtime.dbReader", new(node.Id, null, value), settings.Num("cooldownSeconds") ?? 2));
            }
        }
        return Task.WhenAll(running);
    }

    // Words. The rules are the ones Relay for Mac's Word Trigger nodes hold.

    private readonly Dictionary<string, (DateTime Fired, DateTime Matched, string Line, int Count)> words = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>When a linked computer last passed each word on.</summary>
    private readonly Dictionary<string, DateTime> passedWords = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The Word Trigger rules a Live Transcription module can set off, each with its board and node.</summary>
    private IEnumerable<(Board Board, string NodeId, JsonObject Rule)> WordRules(string moduleId)
    {
        if (session.File is not { } file) yield break;
        foreach (var tab in file.Tabs.Where(t => !t.IsMirror))
        {
            if (tab.Tiles.FirstOrDefault(t => t.Modules.Any(m => Json.SameId(m.Id, moduleId))) is not { } tile) continue;
            string own = AutomationGraph.TileNodeId(tab.Id, NodeCatalog.Transcription);
            string? boardTab = AutomationBoards.HasOwnBoard(tab) ? tab.Id : null;
            if (Boards.FirstOrDefault(b => b.TabId == boardTab) is not { } board || board.Graph.Json.Obj("wordTriggerConfigByNodeId") is not { } saved) continue;
            // Another tab's words belong to that tab's transcript.
            var others = file.Tabs.Where(t => !Json.SameId(t.Id, tab.Id)).Select(t => AutomationGraph.TileNodeId(t.Id, NodeCatalog.Transcription)).ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var (id, value) in saved.OrderBy(e => e.Key, StringComparer.Ordinal))
            {
                if (value is not JsonObject config || others.Contains(id) || !board.Graph.Nodes.ContainsKey(id)) continue;
                // On a tab's own board, the tile has to be linked to the node.
                if (boardTab is not null && !Json.SameId(id, own) && !board.Graph.Links.Any(l => l.IsEnabled && Json.SameId(board.Graph.ToNode(l), id)
                        && (Json.SameId(board.Graph.FromNode(l), tile.Id) || Json.SameId(board.Graph.FromNode(l), own)))) continue;
                foreach (var rule in (config.Arr("rules") ?? []).OfType<JsonObject>())
                    if (!string.IsNullOrWhiteSpace(rule.Str("phrase"))) yield return (board, id, rule);
            }
        }
    }

    /// <summary>The words a Live Transcription module underlines.</summary>
    public IReadOnlyList<(string Phrase, bool WholeWord)> WordsHeard(string moduleId) => [.. WordRules(moduleId).Select(r => (r.Rule.Str("phrase")!, r.Rule.Str("matchMode") == "wholeWord")).Distinct()];

    /// <summary>A line of a transcript was heard, in full or so far.</summary>
    public Task Said(string moduleId, Speech.TranscriptLine line)
    {
        var fired = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var running = new List<Task>();
        foreach (var (board, nodeId, rule) in WordRules(moduleId).ToList())
        {
            if (!Matches(rule, line) || !fired.Add(rule.Str("phrase")!.Trim())) continue;
            string id = rule.Str("id") ?? "";
            if (!sandbox.IsOn && RunnerHold?.Invoke() is not null)
                HeardForAnother?.Invoke(new(nodeId, "word", line.Text, RuleId: id) { Phrase = rule.Str("phrase")!, SourceId = line.SourceId, Source = line.Source });
            running.Add(Trigger(nodeId, "runtime.words", new(nodeId), WordPort(board, nodeId, id)));
        }
        return Task.WhenAll(running);
    }

    /// <summary>Older boards link the node instead of its words.</summary>
    private static string? WordPort(Board board, string nodeId, string ruleId) =>
        Ports.Rule(nodeId, ruleId) is var port && board.Graph.Downstream(nodeId, port).Any() ? port : null;

    /// <summary>Half a second more than asked, so a word doesn't count again when its line is finished.</summary>
    private static TimeSpan WordCooldown(JsonObject rule) => TimeSpan.FromSeconds((rule.Num("cooldownSeconds") ?? 2) + 0.5);

    /// <summary>Two computers that hear a word within this time heard the same one.</summary>
    private static TimeSpan SameWord(JsonObject rule) => WordCooldown(rule) is var time && time.TotalSeconds > 3 ? time : TimeSpan.FromSeconds(3);

    private bool Matches(JsonObject rule, Speech.TranscriptLine line)
    {
        if ((rule.Bool("finalOnly") ?? true) && !line.IsFinal) return false;
        if (rule.Arr("sourceIds") is { Count: > 0 } sources && !sources.OfType<JsonValue>().Any(v => v.TryGetValue(out string? id) && Json.SameId(id, line.SourceId))) return false;
        var now = Now();
        string key = rule.Str("id") ?? "";
        bool known = words.TryGetValue(key, out var last);
        if (known && now >= last.Fired && now - last.Fired < WordCooldown(rule)) return false;
        // Already sent for a linked computer that heard it first.
        if (passedWords.TryGetValue(key, out var passed) && now >= passed && now - passed < SameWord(rule)) return false;
        if (known && now >= last.Matched && (now - last.Matched).TotalSeconds < (rule.Num("debounceSeconds") ?? 0)) return false;
        string phrase = rule.Str("phrase")!;
        bool whole = rule.Str("matchMode") == "wholeWord";
        // What was heard and what is shown: a masked word still counts, and so does a corrected one.
        int count = Math.Max(Speech.TranscriptPhrase.Find(line.Raw, phrase, whole).Count, Speech.TranscriptPhrase.Find(line.Text, phrase, whole).Count);
        if (count == 0 || known && last.Line == line.Id && count <= last.Count) return false;
        words[key] = (now, now, line.Id, count);
        return true;
    }

    // Flows

    /// <param name="Hold">Why outside sends don't go now, or null.</param>
    /// <param name="Graph">The board as it was when this started: rewiring it doesn't change what's already running.</param>
    private sealed record Flow(string? TabId, AutomationGraph Graph, Payload Payload, string? Hold, bool RunsHoldCommands, bool IsSandboxed, CancellationToken Stop);

    /// <summary>What's left to do after a wait.</summary>
    private delegate Task Later();

    private async Task Start(Board board, string source, Payload payload, Func<Flow, List<Later>> begin)
    {
        bool isPress = source is ManualPress or TilePress;
        bool isDeliberate = isPress || source is "runtime.appState.enterLiveMode" or "runtime.appState.exitLiveMode";
        string? hold = null;
        // Nothing leaves in Sandbox Mode, so there's no reason to wait for Live Mode or another computer.
        if (!isDeliberate && !sandbox.IsOn) hold = RunnerHold?.Invoke() ?? (HoldsWhenNotLive && !session.IsLive ? NotLiveReason : null);
        bool runsHoldCommands = true;
        if (IsHeld && !isPress) (runsHoldCommands, hold) = (hold is null, HeldReason);
        else if (hold is not null) runsHoldCommands = false;
        var graph = new AutomationGraph((JsonObject)board.Graph.Json.DeepClone(), board.Graph.Nodes.Values.Where(n => n.FromTile).ToList());
        await Finish(begin(new(board.TabId, graph, payload, hold, runsHoldCommands, sandbox.IsOn, flows.Token)));
    }

    private static Task Finish(List<Later> waits) => Task.WhenAll(waits.Select(w => w()));

    private async Task<bool> Paused(TimeSpan time, Flow flow)
    {
        try { await Wait(time, flow.Stop); }
        catch (OperationCanceledException) { return false; }
        return !flow.Stop.IsCancellationRequested;
    }

    /// <summary>Runs everything after a node that doesn't have to wait, in link order. The rest is returned.</summary>
    private List<Later> Branches(string nodeId, string? port, HashSet<string> visited, Flow flow)
    {
        var waits = new List<Later>();
        if (flow.Stop.IsCancellationRequested || visited.Contains($"{nodeId}|{port}")) return waits;
        visited = new(visited, StringComparer.OrdinalIgnoreCase) { $"{nodeId}|{port}" };
        var next = flow.Graph.Downstream(nodeId, port).ToList();
        // Variables first, so anything after them already sees the new value.
        foreach (var connection in next.Where(c => c.Target.Kind.Key == "utility.variable"))
            Store(flow, connection.Target, s => GraphValues.Update(s, flow.Payload, Now()));
        foreach (var connection in next)
        {
            // An earlier branch held the automations or left Live Mode: the rest stops too.
            if (flow.Stop.IsCancellationRequested) break;
            waits.AddRange(Reach(connection, visited, flow));
        }
        return waits;
    }

    private List<Later> Reach(Connection connection, HashSet<string> visited, Flow flow)
    {
        var node = connection.Target;
        List<Later> On(string? port = null) => Branches(node.Id, port, visited, flow);
        switch (node.Kind.Key)
        {
            case "utility.merge": return On();
            case "utility.delay":
                int delay = Math.Max(0, flow.Graph.Settings(node).Int("delayMs") ?? 0);
                return delay == 0 ? On() : [async () => { if (await Paused(TimeSpan.FromMilliseconds(delay), flow)) await Finish(On()); }];
            case "utility.repeater":
                var ports = flow.Graph.Downstream(node.Id).Select(c => c.Port).Distinct().ToList();
                var settings = flow.Graph.Settings(node);
                int steps = Math.Clamp(settings.Int("repeatCount") ?? 1, 1, 1000) * ports.Count;
                return Repeat(0, steps, TimeSpan.FromMilliseconds(Math.Max(0, settings.Int("delayMs") ?? 0)), step => On(ports[step % ports.Count]), flow);
            case "utility.condition":
                var check = GraphValues.Check(flow.Graph, node, flow.Payload, Now(), Sources);
                conditions[node.Id] = check;
                NodeChanged?.Invoke(node.Id);
                if (flow.IsSandboxed) sandbox.Log(SandboxEntryKind.Done, node.Kind.Title, check.Result ? "true" : "false");
                return On(Ports.Condition(node.Id, check.Result));
            case "utility.toggle":
                bool isOn = !(Latest(flow, node).Bool("currentState") ?? false);
                Store(flow, node, s => s["currentState"] = isOn);
                return On(Ports.Toggle(node.Id, isOn));
            case "utility.counter":
                var counter = Latest(flow, node);
                int count = (counter.Int("currentCount") ?? 0) + 1;
                bool fires = count >= Math.Max(1, counter.Int("threshold") ?? 3);
                Store(flow, node, s => s["currentCount"] = fires && (counter.Bool("resetAfterFire") ?? true) ? 0 : count);
                return fires ? On() : [];
            case "utility.sequence":
                var sequence = Latest(flow, node);
                int length = Math.Max(1, sequence.Int("stepCount") ?? 3), at = Math.Max(0, sequence.Int("currentStep") ?? 0) % length;
                Store(flow, node, s => s["currentStep"] = (at + 1) % length);
                return On(Ports.Sequence(node.Id, at));
            case "utility.latch":
                var latch = Latest(flow, node);
                if (Json.SameId(latch.Str("enableTriggerNodeId"), connection.SourceId)) Store(flow, node, s => s["isEnabled"] = true);
                else if (Json.SameId(latch.Str("disableTriggerNodeId"), connection.SourceId)) Store(flow, node, s => s["isEnabled"] = false);
                else if (latch.Bool("isEnabled") ?? true) return On();
                return [];
            case "utility.variable" or "utility": return [];
            default:
                if (node.Kind.Category is NodeCategory.Actions or NodeCategory.Destinations) _ = Perform(node, flow, connection.SourceId, visited: visited);
                return [];
        }
    }

    /// <summary>Runs a Repeater's steps until one has to wait: for the time between them, or for a Delay inside one.</summary>
    private List<Later> Repeat(int from, int steps, TimeSpan between, Func<int, List<Later>> run, Flow flow)
    {
        for (int step = from; step < steps; step++)
        {
            var waits = run(step);
            int next = step + 1;
            if (next >= steps) return waits;
            if (waits.Count == 0 && between == TimeSpan.Zero) continue;
            return [async () =>
            {
                await Finish(waits);
                if (flow.Stop.IsCancellationRequested || between > TimeSpan.Zero && !await Paused(between, flow)) return;
                await Finish(Repeat(next, steps, between, run, flow));
            }];
        }
        return [];
    }

    /// <summary>A Toggle, Counter, Sequence or Latch as it is now: other automations may have moved it during a wait.</summary>
    private JsonObject Latest(Flow flow, GraphNode node) =>
        session.File is { } file && AutomationBoards.Find(file, flow.TabId) is { } graph && graph.Nodes.ContainsKey(node.Id) ? graph.Settings(node) : flow.Graph.Settings(node);

    private void Store(Flow flow, GraphNode node, Action<JsonObject> change)
    {
        change(flow.Graph.SettingsToEdit(node));
        session.StoreAutomation(flow.TabId, node.Id, change);
        NodeChanged?.Invoke(node.Id);
    }

    // Actions

    /// <summary>These only show or keep something here, so nothing holds them back.</summary>
    private static bool StaysHere(string key) => key is "action.setVariable" or "action.notify";

    /// <param name="source">The node that set it off, or null for a press of Run.</param>
    /// <param name="visited">What this run went through to get here, for a node that goes on to others.</param>
    private async Task Perform(GraphNode node, Flow flow, string? source = null, string? part = null, HashSet<string>? visited = null)
    {
        string key = node.Kind.Key;
        var settings = Filled(node, flow, source, part);
        string command = key == "action.appControl" ? Choices.AppCommand(settings) : "";
        bool isHoldCommand = command is "holdAutomations" or "resumeAutomations" or "toggleHoldAutomations";
        if (flow.Hold is { } hold && !StaysHere(key) && !(isHoldCommand && flow.RunsHoldCommands))
        {
            Report(node.Id, NodeRun.NotSent, hold);
            return;
        }
        if (!node.Kind.OnWindows)
        {
            Report(node.Id, NodeRun.NotSent, $"{node.Kind.Title} isn’t on Windows yet");
            if (flow.IsSandboxed) sandbox.Log(SandboxEntryKind.NotSent, node.Kind.Title, "Not on Windows yet");
            return;
        }
        if (key == "action.sendAllConsoles")
        {
            await SendAll(node, settings, flow);
            return;
        }
        var send = PreparedSend.From(key, settings, Values);
        // Checked again here, so turning Sandbox Mode on stops an automation that's already running.
        if ((flow.IsSandboxed || sandbox.IsOn) && !StaysHere(key))
        {
            string text = send?.Text ?? (key == LanNotice.Key ? LanNotice.From(settings, Values.Render).Describe() : IsGear(key) ? Equipment?.Describe(key, settings) ?? "" : Choices.Name(Choices.AppCommands, command));
            sandbox.Log(SandboxEntryKind.NotSent, node.Kind.Title, text);
            Report(node.Id, NodeRun.NotSent, "Sandbox: " + text);
            // No light answers, so go on as if it did what it was told.
            if (key == LightAction.Key) await After(LightAction.From(settings).Problem, text);
            return;
        }
        // What's linked to a smart light's outputs, once it's known how it went.
        async Task After(string? failure, string text)
        {
            var next = flow with { Payload = new(node.Id, failure ?? text), IsSandboxed = flow.IsSandboxed || sandbox.IsOn };
            var before = visited ?? new(StringComparer.OrdinalIgnoreCase);
            foreach (string outcome in failure is null ? ["success", "currentState"] : new[] { "failure" })
                await Finish(Branches(node.Id, Ports.Light(node.Id, outcome), before, next));
        }
        switch (key)
        {
            case "action.notify":
                string title = Values.Render(settings.Str("title") ?? ""), message = Values.Render(settings.Str("message") ?? "");
                if (flow.IsSandboxed) sandbox.Log(SandboxEntryKind.Done, node.Kind.Title, $"{title}: {message}");
                host.Notify(title, message, Math.Clamp(settings.Num("durationSeconds") ?? 3, 1, 60));
                Report(node.Id, NodeRun.Sent);
                break;
            case "action.setVariable":
                settings = (JsonObject)settings.DeepClone();
                settings["textValue"] = Values.Render(settings.Str("textValue") ?? "");
                var target = settings.Str("targetVariableNodeId") is { } id && flow.Graph.Nodes.GetValueOrDefault(id) is { Kind.Key: "utility.variable" } found ? found : null;
                if (flow.IsSandboxed)
                    sandbox.Log(SandboxEntryKind.Done, node.Kind.Title, target is null ? "No variable chosen"
                        : $"{flow.Graph.VariableName(target)} = {GraphValues.SetText(flow.Graph.Settings(target), settings)}");
                if (target is null)
                {
                    Report(node.Id, NodeRun.Failed, "Choose a variable to set.");
                    break;
                }
                if (GraphValues.FollowedValue(flow.Graph.Settings(target)) is not null)
                {
                    Report(node.Id, NodeRun.Failed, $"{flow.Graph.VariableName(target)} follows a variable from the Variables window, so it can’t be set here.");
                    break;
                }
                Store(flow, target, s => GraphValues.Set(s, settings, Now()));
                Report(node.Id, NodeRun.Sent);
                break;
            case "action.appControl":
                Finished(node, RunCommand(command), "");
                break;
            case LanNotice.Key:
                Report(node.Id, NodeRun.Sending);
                var (unseen, seen) = Notices is null ? ("Linked Computers is turned off in Settings.", "") : await Notices(LanNotice.From(settings, Values.Render));
                Finished(node, unseen, seen);
                break;
            default:
                Report(node.Id, NodeRun.Sending);
                var (failure, detail) = send is not null ? await Send(send) : Equipment is not null ? await Equipment.Send(key, settings) : ("There’s nothing to send this to.", "");
                Finished(node, failure, detail);
                if (key == LightAction.Key) await After(failure, detail);
                break;
        }
    }

    /// <summary>A node's settings with what they stand for now: who's linked to it, the plan's items, and the values its texts name.</summary>
    private JsonObject Filled(GraphNode node, Flow flow, string? source, string? part)
    {
        var settings = flow.Graph.Settings(node);
        if (node.Kind.Key == ConsoleNode.Key) return ConsoleNode.Ask(flow.Graph, node, source, part, n => Sources.TabOf(flow.TabId, n), Sources.Connections(), Snapshots);
        if (node.Kind.Key == LightAction.Key) return LightAction.WithInput(settings, LinkedTexts(flow.Graph, node).FirstOrDefault(t => t.Trim().Length > 0));
        if (node.Kind.Key == CompanionAction.Key) return WithText(settings, "variableValue");
        if (node.Kind.Key is not (WirelessSend.Shure or WirelessSend.Sennheiser or VistaCommand.Key)) return settings;
        settings = (JsonObject)settings.DeepClone();
        if (node.Kind.Key == VistaCommand.Key)
        {
            if ((flow.Payload.Number ?? (double.TryParse(flow.Payload.Text, CultureInfo.InvariantCulture, out double typed) ? typed : null)) is { } number) settings["payload"] = number;
            return settings;
        }
        settings[WirelessSend.Linked] = new JsonArray([.. LinkedTexts(flow.Graph, node).Select(t => (JsonNode)t)]);
        foreach (string field in new[] { "rawCommand", "path" })
            if (settings.Str(field) is { } text) settings[field] = Values.Render(text);
        if (settings.Str("jsonBody") is { } body) settings["jsonBody"] = Values.RenderJson(body);
        return settings;
    }

    /// <summary>The settings with one text's variables filled in, leaving the board's own alone.</summary>
    private JsonObject WithText(JsonObject settings, string field)
    {
        if (settings.Str(field) is not { } text || Values.Render(text) is var filled && filled == text) return settings;
        settings = (JsonObject)settings.DeepClone();
        settings[field] = filled;
        return settings;
    }

    /// <summary>What the first source linked to a destination says.</summary>
    public IReadOnlyList<string> LinkedTexts(AutomationGraph graph, GraphNode node) => graph.DataInput(node.Id) is { } input ? Sources.Texts(graph, input.Node, Now()) : [];

    /// <summary>Sends everyone's names and the plan's snapshots to each console linked on the board, from the top down.</summary>
    private async Task SendAll(GraphNode node, JsonObject settings, Flow flow)
    {
        bool names = settings.Bool("includeAssignments") != false, snapshots = settings.Bool("includeSnapshots") != false;
        var positions = flow.Graph.Positions();
        var linked = flow.Graph.Links.Where(l => l.IsEnabled).Select(flow.Graph.ToNode).OfType<string>().ToHashSet(StringComparer.OrdinalIgnoreCase);
        var asks = flow.Graph.Nodes.Values.Where(n => n.Kind.Key == ConsoleNode.Key && linked.Contains(n.Id))
            .OrderBy(n => positions.GetValueOrDefault(n.Id).Y).ThenBy(n => positions.GetValueOrDefault(n.Id).X).ThenBy(n => n.Id, StringComparer.Ordinal)
            .Select(n => ConsoleNode.AskNames(flow.Graph, n, from => Sources.TabOf(flow.TabId, from), Sources.Connections(), names, snapshots, Snapshots))
            .Where(a => a.Str("deviceId") is not null).DistinctBy(a => a.Str("deviceId")!.ToUpperInvariant()).ToList();
        string? problem = !names && !snapshots ? "Turn on Assignments or Snapshots first." : asks.Count == 0 ? "No console is linked on this board." : null;
        // One that has nothing to take is passed over, as long as another has something.
        var ready = asks.Where(a => ConsoleNode.Prepare(a, Sources.Connections()?.Device(a.Str("deviceId"))).Problem is null).ToList();
        if (problem is null && ready.Count == 0) problem = "There’s nothing to send: no one has a channel on these consoles, and there’s no plan linked to them.";
        if (flow.IsSandboxed || sandbox.IsOn)
        {
            string text = problem is not null ? $"Would fail. {problem}" : "Names and snapshots to the linked consoles\n" + string.Join("\n", ready.Select(a => Equipment?.Describe(ConsoleNode.Key, a)));
            sandbox.Log(SandboxEntryKind.NotSent, node.Kind.Title, text);
            Report(node.Id, NodeRun.NotSent, "Sandbox: " + text);
            return;
        }
        if (problem is not null || Equipment is null)
        {
            Finished(node, problem ?? "There’s nothing to send this to.", "");
            return;
        }
        Report(node.Id, NodeRun.Sending);
        var stagger = TimeSpan.FromMilliseconds(Math.Clamp(settings.Int("staggerMs") ?? 0, 0, 60000));
        var sending = new List<Task<(string? Failure, string Detail)>>();
        foreach (var ask in ready)
        {
            // Hold, or leaving Live Mode, stops the consoles that haven't had theirs.
            if (sending.Count > 0 && stagger > TimeSpan.Zero && !await Paused(stagger, flow) || sandbox.IsOn) break;
            sending.Add(Equipment.Send(ConsoleNode.Key, ask));
        }
        var results = await Task.WhenAll(sending);
        var failures = results.Select(r => r.Failure).OfType<string>().ToList();
        if (results.Length < ready.Count) failures.Add($"Stopped after {results.Length} of {ready.Count} consoles.");
        Finished(node, failures.Count > 0 ? string.Join(" ", failures) : null, $"Sent to {ready.Count} console{(ready.Count == 1 ? "" : "s")}");
    }

    /// <summary>For gear reached through this computer's MIDI outputs. Only while it's sending what <see cref="Perform"/> let through.</summary>
    public bool SendMidi(byte[] bytes, int? port)
    {
        sentMidi.Add((Convert.ToHexString(bytes), Now()));
        return output.SendMidi(bytes, port);
    }

    /// <summary>The same for a request to gear.</summary>
    public Task<(bool Ok, string Text)> SendHttp(HttpSend request) => output.SendHttp(request);

    private static bool IsGear(string key) => key is ConsoleNode.Key or WirelessSend.Shure or WirelessSend.Sennheiser or VistaCommand.Key or "action.proPresenterTrigger" or "action.resolumeTrigger" or CompanionAction.Key or LightAction.Key or "action.klang" or "action.musicPlayer";

    private void Finished(GraphNode node, string? failure, string detail) =>
        Report(node.Id, failure is null ? NodeRun.Sent : NodeRun.Failed, failure ?? detail);

    private string? RunCommand(string command)
    {
        switch (command)
        {
            case "holdAutomations": SetHeld(true); return null;
            case "resumeAutomations": SetHeld(false); return null;
            case "toggleHoldAutomations": SetHeld(!IsHeld); return null;
            default:
                return Choices.CommandsNotOnWindows.Contains(command) ? $"{Choices.Name(Choices.AppCommands, command)} isn’t on Windows yet." : host.Run(command);
        }
    }

    private async Task<(string? Failure, string Detail)> Send(PreparedSend send)
    {
        switch (send)
        {
            case PreparedSend.Refused refused: return (refused.Why, "");
            case PreparedSend.Osc osc:
                return await output.SendOsc(osc.Host, osc.Port, osc.Message.ToBytes())
                    ? (null, $"Sent to {osc.Host}:{osc.Port}") : ("The OSC message couldn't be sent. Check the address and target.", "");
            case PreparedSend.MidiMessage midi:
                return SendMidi(midi.Bytes, midi.Destination)
                    ? (null, "") : ("The MIDI destination isn't available. Reconnect it or pick another destination.", "");
            case PreparedSend.Http http:
                var (sent, text) = await output.SendHttp(http.Request);
                return sent ? (null, text) : (text, "");
            default: throw new InvalidOperationException(send.GetType().Name);
        }
    }

    // Button tiles

    /// <summary>
    /// Runs one command of a Button tile. A press always sends, held or not, except in Sandbox Mode, where
    /// only Relay's own commands run. The answer is what went wrong, or null.
    /// </summary>
    public async Task<string?> RunButton(JsonObject action, bool isSandboxed)
    {
        string? kind = action.Str("type");
        if (kind == "internalCommand") return RunCommand(ButtonCommand(action.Str("internalCommand")));
        PreparedSend? send = kind switch
        {
            "osc" when action.Obj("osc") is { } osc => PreparedSend.FromOsc(osc.Obj("endpoint")?.Str("host") ?? "", osc.Obj("endpoint")?.Int("port") ?? 0,
                osc.Str("address") ?? "", ButtonArgument(osc.Obj("argument"))),
            "midi" when action.Obj("midi") is { } midi => PreparedSend.FromMidi(Midi.Bytes(midi, "kind"), midi.Int("destinationID")),
            _ => null,
        };
        string? gear = kind switch { "klang" => "action.klang", "companion" => CompanionAction.Key, "music" => "action.musicPlayer", _ => null };
        var settings = kind is null || gear is null ? [] : action.Obj(kind) ?? [];
        if (kind == "companion") settings = WithText(settings, "variableValue");
        if (isSandboxed || sandbox.IsOn)
        {
            sandbox.Log(SandboxEntryKind.NotSent, "Button tile", send?.Text ?? (gear is null ? null : Equipment?.Describe(gear, settings)) ?? "Not on Windows yet");
            return null;
        }
        if (gear is not null && Equipment is not null) return (await Equipment.Send(gear, settings, "Button")).Failure;
        if (send is null) return "This command isn’t on Windows yet.";
        return (await Send(send)).Failure switch
        {
            null => null,
            _ when send is PreparedSend.Osc osc => $"OSC {osc.Message.Address} wasn't sent: check the address, host and port.",
            _ when send is PreparedSend.MidiMessage => "MIDI wasn't sent: the destination isn't available.",
            var failure => failure,
        };
    }

    /// <summary>A few commands have another name in a button than in an In-App Action.</summary>
    public static string ButtonCommand(string? command) => command switch
    {
        "resetSpl" => "clearSplMeters", "clearLiveTranscription" => "clearLiveTranscript", _ => command ?? "",
    };

    private static List<object?> ButtonArgument(JsonObject? argument) => argument?.Str("type") switch
    {
        "int" => [argument.Int("int") ?? 0], "float" => [(float)(argument.Num("float") ?? 0)],
        "string" => [argument.Str("string") ?? ""], "bool" => [argument.Bool("bool") ?? false], _ => [],
    };
}
