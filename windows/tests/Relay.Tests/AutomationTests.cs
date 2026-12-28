using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Automation;
using Xunit;

namespace Relay.Tests;

/// <summary>Stands in for the network, MIDI and the app, so no test reaches real gear.</summary>
public sealed class FakeOutput : IAutomationOutput, IAutomationHost
{
    public List<string> Sent { get; } = [];
    public bool Works { get; set; } = true;

    public Task<bool> SendOsc(string host, int port, byte[] message)
    {
        if (Works) Sent.Add("osc " + SendText.Osc(OscMessage.Parse(message).Single(), host, port));
        return Task.FromResult(Works);
    }

    public bool SendMidi(byte[] message, int? destination)
    {
        if (Works) Sent.Add("midi " + Convert.ToHexString(message));
        return Works;
    }

    public Task<(bool, string)> SendHttp(HttpSend request)
    {
        Sent.Add($"http {request.Method} {request.Url} {request.Body}");
        return Task.FromResult(Works ? (true, "HTTP 200") : (false, "HTTP 404 (not found)"));
    }

    public void Notify(string title, string message, double seconds) => Sent.Add($"notify {message}");

    public Func<string, string?> OnRun { get; set; } = _ => null;
    public string? Run(string command)
    {
        Sent.Add("run " + command);
        return OnRun(command);
    }
}

/// <summary>A dashboard with a board to wire up, and a clock the test moves.</summary>
public sealed class AutomationBench
{
    private readonly List<(DateTime Due, TaskCompletionSource Done)> waits = [];
    public DateTime Clock { get; private set; } = new(2026, 12, 25, 8, 59, 30);
    public DashboardSession Session { get; } = new();
    public FakeOutput Gear { get; } = new();
    public AutomationSandbox Sandbox { get; } = new();
    public AutomationRuntime Runtime { get; }

    public AutomationBench(DashboardFile? file = null)
    {
        Runtime = new(Session, Gear, Gear, Sandbox) { Now = () => Clock, Wait = Wait, HoldsWhenNotLive = false };
        if (file is null) Session.New();
        else Session.Open(file, null);
    }

    private Task Wait(TimeSpan time, CancellationToken stop)
    {
        var done = new TaskCompletionSource();
        stop.Register(() => done.TrySetCanceled());
        waits.Add((Clock + time, done));
        return done.Task;
    }

    public void Advance(double ms)
    {
        var until = Clock.AddMilliseconds(ms);
        while (waits.Where(w => w.Due <= until && !w.Done.Task.IsCompleted).OrderBy(w => w.Due).FirstOrDefault() is { Done: not null } next)
        {
            Clock = next.Due;
            waits.Remove(next);
            next.Done.TrySetResult();
        }
        Clock = until;
    }

    public string Add(string key, params (string Key, JsonNode? Value)[] settings)
    {
        string id = "";
        Session.EditBoard("x", g =>
        {
            var node = g.Add(key, 0, 0);
            id = node.Id;
            foreach (var (name, value) in settings) g.SettingsToEdit(node)[name] = value;
        });
        return id;
    }

    /// <summary>An action that shows what ran, by its message.</summary>
    public string Note(string text) => Add("action.notify", ("message", text));
    public string Osc(string address) => Add("action.oscSend", ("address", address));

    public void Link(string from, string to, string? port = null) =>
        Session.EditBoard("x", g => g.Link(g.Nodes[from], port ?? Ports.Node(from), g.Nodes[to]));

    public JsonObject Settings(string id) => Session.Board!.Settings(Session.Board.Nodes[id]);

    /// <summary>Fires a trigger, past the moment in which a second press counts as a bounce.</summary>
    public void Fire(string id)
    {
        Advance(250);
        _ = Runtime.Fire(id);
    }

    public string Ran => string.Join(' ', Gear.Sent.Select(s => s.Replace("notify ", "").Replace("osc ", "").Replace(" to 127.0.0.1:9000", "")));
}

public class AutomationGraphTests
{
    [Fact]
    public void A_board_reads_back_what_it_wrote()
    {
        var bench = new AutomationBench();
        string trigger = bench.Add("moduleGroup.manualTrigger"), action = bench.Osc("/go");
        bench.Session.EditBoard("Move", g => g.Move(action, 300, -40));
        bench.Link(trigger, action);

        var root = JsonNode.Parse(bench.Session.File!.ToBytes())!.AsObject();
        var graph = new AutomationGraph(root.Obj("universalGraph")!);
        Assert.Equal((300, -40), graph.Positions()[action]);
        Assert.Equal(action, graph.Downstream(trigger).Single().Target.Id);
        Assert.Equal("automation", graph.Links.Single().Kind);
        // Swift writes a dictionary keyed by ids as id, value, id, value.
        Assert.Equal(4, root.Obj("universalGraph")!.Arr("tileLayouts")!.Count);
        bench.Session.Undo();
        Assert.Empty(bench.Session.Board!.Links);
    }

    [Fact]
    public void Links_follow_the_mac_rules()
    {
        GraphNode Node(string key) => new(Json.NewId(), NodeCatalog.Info(key));
        string? Why(string from, string to) => LinkPolicy.Refusal(Node(from), Node(to), "A", "B");
        Assert.Null(Why("moduleGroup.time", "action.oscSend"));
        Assert.Null(Why("source.staticLabel", "utility.variable"));
        Assert.Null(Why("utility.condition", "utility.condition"));
        Assert.Equal("A can’t connect to B.", Why("source.staticLabel", "action.oscSend"));
        Assert.Equal("A can’t connect to B.", Why("utility.repeater", "utility.toggle"));
        Assert.Equal("B doesn’t accept incoming links.", Why("action.oscSend", "moduleGroup.time"));
        var same = Node("utility.merge");
        Assert.Equal("a node can’t link to itself.", LinkPolicy.Refusal(same, same, "A", "A"));
    }

    [Fact]
    public void A_variable_takes_one_input_and_forgets_it_when_unlinked()
    {
        var bench = new AutomationBench();
        string one = bench.Add("source.staticLabel", ("label", "One")), two = bench.Add("source.staticLabel", ("label", "Two"));
        string variable = bench.Add("utility.variable", ("name", "Key"), ("manualTextValue", "manual"));
        bench.Link(one, variable);
        bench.Link(two, variable);
        string Value() => GraphValues.Variable(bench.Session.Board!, bench.Session.Board!.Nodes[variable], bench.Clock, bench.Runtime.Sources);
        Assert.Single(bench.Session.Board!.Links);
        Assert.Equal("Two", Value());
        bench.Session.EditBoard("Unlink", g => g.Unlink(_ => true));
        Assert.Equal("manual", Value());
    }

    [Fact]
    public void Removing_a_node_takes_its_links_and_settings()
    {
        var bench = new AutomationBench();
        string trigger = bench.Add("moduleGroup.manualTrigger"), delay = bench.Add("utility.delay"), action = bench.Osc("/x");
        bench.Link(trigger, delay);
        bench.Link(delay, action);
        bench.Session.EditBoard("Remove Node", g => g.Remove([delay]));
        Assert.Empty(bench.Session.Board!.Links);
        Assert.DoesNotContain(delay, bench.Session.File!.Root.Obj("universalGraph")!.ToJsonString());
    }

    [Fact]
    public void Copies_keep_their_links_and_what_they_point_at()
    {
        var bench = new AutomationBench();
        string trigger = bench.Add("moduleGroup.manualTrigger"), check = bench.Add("utility.condition"), action = bench.Osc("/x");
        string variable = bench.Add("utility.variable", ("name", "Song"));
        bench.Session.EditBoard("x", g => g.SettingsToEdit(g.Nodes[check])["variableNodeId"] = variable);
        bench.Link(trigger, check);
        bench.Link(check, action, Ports.Condition(check, false));
        IReadOnlyList<string> made = [];
        bench.Session.EditBoard("Duplicate", g => made = g.Copy(new((JsonObject)g.Json.DeepClone()), [trigger, check, action, variable], 40, 40));
        var graph = bench.Session.Board!;
        string newCheck = made.Single(id => graph.Nodes[id].Kind.Key == "utility.condition"), newVariable = made.Single(id => graph.Nodes[id].Kind.Key == "utility.variable");
        Assert.Equal(Ports.Condition(newCheck, false), graph.Downstream(newCheck).Single().Port);
        Assert.Equal(newVariable, graph.Settings(graph.Nodes[newCheck]).Str("variableNodeId"));
        Assert.Equal("Song 2", graph.VariableName(graph.Nodes[newVariable]));
        Assert.Equal(4, graph.Links.Count);
    }

    [Fact]
    public void Nodes_and_boards_this_app_does_not_know_stay_as_they_are()
    {
        const string text = """
        { "version": 5, "tabs": [
          { "id": "0A000000-0000-4000-8000-000000000001", "name": "Old", "tiles": [], "graph": { "id": "G", "tileLayouts": [], "links": [], "future": 1,
              "moduleGroupNodeInstances": [{ "id": "0B000000-0000-4000-8000-000000000001", "groupKey": "action.fromTheFuture" }] } },
          { "id": "0A000000-0000-4000-8000-000000000002", "name": "New", "tiles": [], "automationMode": "universal" } ],
          "universalGraph": { "id": "U", "links": [], "moduleGroupNodeInstances": [], "enabledModuleGroupKeys": ["moduleGroup.pco"], "tileLayouts": [], "klangActionConfigByNodeId": { "X": { "secret": true } } } }
        """;
        var file = DashboardFile.Parse(Encoding.UTF8.GetBytes(text));
        var session = new DashboardSession();
        session.Open(file, null);
        Assert.False(session.Board!.Nodes.Values.Single().Kind.OnWindows);
        Assert.Equal(2, AutomationBoards.Running(file).Count);
        session.SelectTab(1);
        Assert.Equal("moduleGroup.pco", session.Board!.Nodes.Values.Single().Kind.Key);
        Assert.True(JsonNode.DeepEquals(JsonNode.Parse(text)!["universalGraph"], JsonNode.Parse(file.ToBytes())!["universalGraph"]));
    }

    [Fact]
    public void Button_tiles_get_a_node_and_take_it_with_them()
    {
        var bench = new AutomationBench();
        bench.Session.AddTile(null, ModuleModel.CreateButton());
        string module = bench.Session.SelectedTile!.Modules.Single().Id;
        Assert.Equal(NodeCatalog.Button, bench.Session.Board!.Nodes[module].Kind.Key);
        string action = bench.Osc("/x");
        bench.Link(module, action);
        bench.Session.DuplicateSelectedTiles();
        string copy = bench.Session.SelectedTile!.Modules.Single().Id;
        Assert.NotEqual(module, copy);
        Assert.Empty(bench.Session.Board!.Downstream(copy));
        bench.Session.SelectTile(bench.Session.Tab!.Tiles.First().Id);
        bench.Session.DeleteSelectedTiles();
        Assert.False(bench.Session.Board!.Nodes.ContainsKey(module));
        Assert.Empty(bench.Session.Board!.Links);
        bench.Session.Undo();
        Assert.Equal(action, bench.Session.Board!.Downstream(module).Single().Target.Id);
    }
}

public class AutomationRuntimeTests
{
    private static (AutomationBench Bench, string Trigger) Start(DashboardFile? file = null)
    {
        var bench = new AutomationBench(file);
        return (bench, bench.Add("moduleGroup.manualTrigger"));
    }

    [Fact]
    public void Actions_run_in_link_order_and_a_delay_does_not_hold_up_the_rest()
    {
        var (bench, trigger) = Start();
        string delay = bench.Add("utility.delay", ("delayMs", 500));
        bench.Link(trigger, delay);
        bench.Link(delay, bench.Osc("/late"));
        bench.Link(trigger, bench.Osc("/now"));
        bench.Fire(trigger);
        Assert.Equal("/now", bench.Ran);
        bench.Advance(499);
        Assert.Equal("/now", bench.Ran);
        bench.Advance(1);
        Assert.Equal("/now /late", bench.Ran);
    }

    [Fact]
    public void A_repeater_steps_through_its_outputs()
    {
        var (bench, trigger) = Start();
        string repeater = bench.Add("utility.repeater", ("repeatCount", 2), ("delayMs", 100), ("outputCount", 3));
        bench.Link(trigger, repeater);
        bench.Link(repeater, bench.Osc("/a"), Ports.Repeater(repeater, 0));
        bench.Link(repeater, bench.Osc("/b"), Ports.Repeater(repeater, 2));
        bench.Fire(trigger);
        Assert.Equal("/a", bench.Ran);
        bench.Advance(100);
        Assert.Equal("/a /b", bench.Ran);
        bench.Advance(1000);
        Assert.Equal("/a /b /a /b", bench.Ran);
    }

    [Fact]
    public void A_repeater_waits_for_a_delay_inside_a_step()
    {
        var (bench, trigger) = Start();
        string repeater = bench.Add("utility.repeater", ("repeatCount", 1), ("delayMs", 100)), delay = bench.Add("utility.delay", ("delayMs", 300));
        bench.Link(trigger, repeater);
        bench.Link(repeater, delay, Ports.Repeater(repeater, 0));
        bench.Link(delay, bench.Osc("/a"));
        bench.Link(repeater, bench.Osc("/b"), Ports.Repeater(repeater, 1));
        bench.Fire(trigger);
        bench.Advance(300);
        Assert.Equal("/a", bench.Ran);
        bench.Advance(100);
        Assert.Equal("/a /b", bench.Ran);
    }

    [Fact]
    public void Toggle_counter_sequence_and_latch_remember()
    {
        var (bench, trigger) = Start();
        string toggle = bench.Add("utility.toggle"), counter = bench.Add("utility.counter", ("threshold", 2)), sequence = bench.Add("utility.sequence", ("stepCount", 2));
        foreach (string node in new[] { toggle, counter, sequence }) bench.Link(trigger, node);
        bench.Link(toggle, bench.Osc("/on"), Ports.Toggle(toggle, true));
        bench.Link(toggle, bench.Osc("/off"), Ports.Toggle(toggle, false));
        bench.Link(counter, bench.Osc("/second"));
        bench.Link(sequence, bench.Osc("/1"), Ports.Sequence(sequence, 0));
        bench.Link(sequence, bench.Osc("/2"), Ports.Sequence(sequence, 1));
        for (int i = 0; i < 3; i++) bench.Fire(trigger);
        Assert.Equal("/on /1 /off /second /2 /on /1", bench.Ran);
        Assert.True(bench.Settings(toggle).Bool("currentState"));
        Assert.Equal(1, bench.Settings(counter).Int("currentCount"));
        Assert.True(bench.Session.HasUnsavedChanges);
    }

    [Fact]
    public void A_latch_opens_and_closes_from_its_own_triggers()
    {
        var (bench, trigger) = Start();
        string open = bench.Add("moduleGroup.manualTrigger"), close = bench.Add("moduleGroup.manualTrigger"), latch = bench.Add("utility.latch");
        bench.Session.EditBoard("x", g =>
        {
            g.SettingsToEdit(g.Nodes[latch])["enableTriggerNodeId"] = open;
            g.SettingsToEdit(g.Nodes[latch])["disableTriggerNodeId"] = close;
        });
        foreach (string from in new[] { trigger, open, close }) bench.Link(from, latch);
        bench.Link(latch, bench.Osc("/go"));
        bench.Fire(close);
        bench.Fire(trigger);
        Assert.Equal("", bench.Ran);
        bench.Fire(open);
        bench.Fire(trigger);
        Assert.Equal("/go", bench.Ran);
    }

    [Theory]
    [InlineData("payloadText", "contains", "GO", "yes")]
    [InlineData("payloadText", "equals", "go now", "no")]
    [InlineData("payloadNumber", "greaterThan", "", "yes")]
    [InlineData("payloadBoolean", "isTrue", "", "no")]
    [InlineData("payloadText", "isTrue", "", "no")]
    public void If_else_picks_a_branch(string source, string comparison, string text, string expected)
    {
        var bench = new AutomationBench();
        string osc = bench.Add("moduleGroup.oscReceive", ("addressFilter", "/cue"));
        string check = bench.Add("utility.condition", ("sourceKind", source), ("operator", comparison), ("comparisonText", text), ("comparisonNumber", 5));
        bench.Link(osc, check);
        bench.Link(check, bench.Note("yes"), Ports.Condition(check, true));
        bench.Link(check, bench.Note("no"), Ports.Condition(check, false));
        _ = bench.Runtime.Osc(new("/cue", ["Go now", 7, false]), 8000, true);
        Assert.Equal(expected, bench.Ran);
        Assert.Equal(comparison == "isTrue" && source == "payloadText" ? "'Is True' doesn't apply to text values" : null, bench.Runtime.LastCheck(check)!.Problem);
    }

    [Fact]
    public void Osc_triggers_listen_on_their_own_port_or_the_main_one()
    {
        var bench = new AutomationBench();
        string main = bench.Add("moduleGroup.oscReceive", ("addressFilter", "/a")), custom = bench.Add("moduleGroup.oscReceive", ("useCustomPort", true), ("customListenPort", 7001));
        bench.Link(main, bench.Note("main"));
        bench.Link(custom, bench.Note("custom"));
        Assert.Equal([7001], bench.Runtime.OscPorts);
        _ = bench.Runtime.Osc(new("/a", []), 7001, false);
        _ = bench.Runtime.Osc(new("/b", []), 8000, true);
        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        Assert.Equal("custom main", bench.Ran);
        // Meters can send the same address many times a second.
        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        Assert.Equal("custom main", bench.Ran);
    }

    [Fact]
    public void Midi_triggers_match_their_filters_and_ignore_our_own_echo()
    {
        var bench = new AutomationBench();
        string program = bench.Add("moduleGroup.midiReceive", ("programFilter", 5), ("channelFilter", 2)), note = bench.Add("moduleGroup.midiReceive", ("messageType", "noteOn"));
        string sysex = bench.Add("moduleGroup.midiReceive", ("messageType", "sysex"), ("sysexPrefixHex", "F0 7F"));
        bench.Link(program, bench.Note("program"));
        bench.Link(note, bench.Add("action.midiSend", ("note", 64)));
        bench.Link(sysex, bench.Note("sysex"));
        foreach (byte[] m in new byte[][] { [0xC0, 5], [0xC1, 6], [0xC1, 5], [0xF0, 0x7F, 1, 0xF7], [0x90, 60, 0] }) _ = bench.Runtime.MidiReceived(m);
        Assert.Equal("program sysex", bench.Ran);
        _ = bench.Runtime.MidiReceived([0x90, 60, 100]);
        bench.Advance(250);
        _ = bench.Runtime.MidiReceived([0x90, 64, 100]);
        Assert.Equal("program sysex midi 904064", bench.Ran);
    }

    [Fact]
    public void Time_triggers_fire_on_their_interval_and_once_at_their_time()
    {
        var bench = new AutomationBench();
        string every = bench.Add("moduleGroup.time", ("intervalSeconds", 2.0)), at = bench.Add("moduleGroup.time", ("mode", "atTime"), ("timeOfDay", "09:00"));
        bench.Link(every, bench.Note("tick"));
        bench.Link(at, bench.Note("nine"));
        for (int i = 0; i < 5; i++, bench.Advance(1000)) _ = bench.Runtime.Tick();
        Assert.Equal("tick tick tick", bench.Ran);
        bench.Gear.Sent.Clear();
        for (int i = 0; i < 120; i++, bench.Advance(1000)) _ = bench.Runtime.Tick();
        Assert.Equal(1, bench.Gear.Sent.Count(s => s == "notify nine"));
    }

    [Fact]
    public void Shortcuts_need_exactly_their_keys()
    {
        var bench = new AutomationBench();
        string key = bench.Add("moduleGroup.keystrokeTrigger", ("keyEquivalent", "g"), ("requiresShift", true)), plain = bench.Add("moduleGroup.keystrokeTrigger", ("keyEquivalent", "1"), ("requiresCommand", false));
        bench.Link(key, bench.Note("go"));
        bench.Link(plain, bench.Note("one"));
        Assert.False(bench.Runtime.Key("G", KeyModifiers.Ctrl, false, false));
        Assert.True(bench.Runtime.Key("G", KeyModifiers.Ctrl | KeyModifiers.Shift, false, true));
        bench.Advance(300);
        Assert.True(bench.Runtime.Key("G", KeyModifiers.Ctrl | KeyModifiers.Shift, true, false));
        Assert.False(bench.Runtime.Key("1", KeyModifiers.None, false, true));
        Assert.True(bench.Runtime.Key("1", KeyModifiers.None, false, false));
        Assert.Equal("go one", bench.Ran);
        Assert.Equal("Ctrl+Shift+G", AutomationRuntime.Shortcut(bench.Settings(key)));
    }

    [Fact]
    public void Planning_center_triggers_match_a_title()
    {
        var bench = new AutomationBench();
        string any = bench.Add("moduleGroup.pcoItemChanged"), sermon = bench.Add("moduleGroup.pcoItemChanged", ("titleFilter", "sermon"), ("event", "liveItemOverran"));
        bench.Link(any, bench.Note("next"));
        bench.Link(sermon, bench.Note("over"));
        Assert.True(bench.Runtime.WantsLive);
        _ = bench.Runtime.LiveItem("Welcome", false);
        _ = bench.Runtime.LiveItem("Welcome", true);
        _ = bench.Runtime.LiveItem("Sermon", true);
        _ = bench.Runtime.PlanUpdated(["Sermon"]);
        Assert.Equal("next over", bench.Ran);
    }

    [Fact]
    public void Outside_live_mode_only_presses_and_things_that_stay_here_go()
    {
        var bench = new AutomationBench();
        bench.Runtime.HoldsWhenNotLive = true;
        string osc = bench.Add("moduleGroup.oscReceive"), send = bench.Osc("/x");
        bench.Link(osc, send);
        bench.Link(osc, bench.Note("here"));
        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        Assert.Equal("here", bench.Ran);
        Assert.Equal((NodeRun.NotSent, "Live Mode is off"), (bench.Runtime.Status(send)!.Run, bench.Runtime.Status(send)!.Detail));
        bench.Fire(osc);
        Assert.Equal("here /x here", bench.Ran);
        bench.Session.SetLive(true);
        bench.Advance(300);
        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        Assert.Equal("here /x here /x here", bench.Ran);
    }

    [Fact]
    public void Leaving_live_mode_drops_what_was_waiting_but_still_runs_its_own_trigger()
    {
        var bench = new AutomationBench();
        bench.Runtime.HoldsWhenNotLive = true;
        string osc = bench.Add("moduleGroup.oscReceive"), delay = bench.Add("utility.delay"), exit = bench.Add("moduleGroup.appState", ("eventKind", "exitLiveMode"));
        string later = bench.Add("utility.delay");
        bench.Link(osc, delay);
        bench.Link(delay, bench.Osc("/late"));
        bench.Link(exit, later);
        bench.Link(later, bench.Osc("/bye"));
        bench.Session.SetLive(true);
        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        bench.Session.SetLive(false);
        bench.Advance(5000);
        Assert.Equal("/bye", bench.Ran);
    }

    [Fact]
    public void Hold_stops_automations_but_not_presses_and_can_be_resumed_by_one()
    {
        var bench = new AutomationBench();
        string osc = bench.Add("moduleGroup.oscReceive"), send = bench.Osc("/x"), delay = bench.Add("utility.delay"), late = bench.Osc("/late");
        bench.Link(osc, send);
        bench.Link(osc, delay);
        bench.Link(delay, late);
        string resume = bench.Add("moduleGroup.oscReceive", ("addressFilter", "/resume")), command = bench.Add("action.appControl");
        bench.Session.EditBoard("x", g => Choices.SetAppCommand(g.SettingsToEdit(g.Nodes[command]), "resumeAutomations"));
        bench.Link(resume, command);
        Assert.Equal(("resyncDeviceNames", "resumeAutomations"), (bench.Settings(command).Str("actionKind"), bench.Settings(command).Str("holdCommand")));

        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        bench.Runtime.SetHeld(true);
        bench.Advance(5000);
        Assert.Equal("/x", bench.Ran);
        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        Assert.Equal("Automations are held", bench.Runtime.Status(send)!.Detail);
        bench.Fire(osc);
        Assert.Equal("/x /x", bench.Ran);
        _ = bench.Runtime.Osc(new("/resume", []), 8000, true);
        Assert.False(bench.Runtime.IsHeld);
    }

    [Fact]
    public void Another_computer_can_hold_this_one_back()
    {
        var bench = new AutomationBench();
        bench.Runtime.RunnerHold = () => "Booth Mac runs the automations";
        string osc = bench.Add("moduleGroup.oscReceive"), send = bench.Osc("/x");
        bench.Link(osc, send);
        _ = bench.Runtime.Osc(new("/a", []), 8000, true);
        Assert.Equal("Booth Mac runs the automations", bench.Runtime.Status(send)!.Detail);
        Assert.Empty(bench.Gear.Sent);
    }

    [Fact]
    public void Sandbox_logs_instead_of_sending_and_leaves_no_trace()
    {
        var (bench, trigger) = Start();
        string toggle = bench.Add("utility.toggle"), http = bench.Add("action.httpRequest", ("urlString", "http://light.local/on"), ("body", "{}"));
        string osc = bench.Add("action.oscSend", ("address", "/a"), ("arguments", new JsonArray(new JsonObject
        {
            ["id"] = Json.NewId(), ["value"] = new JsonObject { ["type"] = "string", ["string"] = "Hi" },
        })));
        bench.Link(trigger, toggle);
        bench.Link(trigger, osc);
        bench.Link(trigger, bench.Add("action.midiSend"));
        bench.Link(trigger, http);
        bench.Link(trigger, bench.Add("action.appControl"));
        bench.Link(trigger, bench.Note("shown"));
        bench.Sandbox.SetOn(true);
        bench.Fire(trigger);
        _ = bench.Runtime.RunAction(osc);
        _ = bench.Runtime.RunButton(new() { ["type"] = "midi", ["midi"] = new JsonObject { ["kind"] = "programChange", ["channel"] = 1, ["program"] = 4 } }, false);
        Assert.Equal(["notify shown"], bench.Gear.Sent);
        Assert.Equal([
            "Fired Manual Trigger: ", "Not sent OSC Send: /a “Hi” to 127.0.0.1:9000", "Not sent MIDI Send: Note On 60, velocity 100, channel 1 (90 3C 64)",
            "Not sent HTTP Request: POST http://light.local/on\n{}", "Not sent In-App Action: Select next tab", " Notify: Automation: shown",
            "Not sent OSC Send: /a “Hi” to 127.0.0.1:9000", "Not sent Button tile: Program Change 4, channel 1 (C0 04)",
        ], bench.Sandbox.Entries.Select(e => $"{e.Label} {e.Title}: {e.Detail}"));
        Assert.True(bench.Settings(toggle).Bool("currentState"));
        bench.Sandbox.SetOn(false);
        Assert.False(bench.Settings(toggle).Bool("currentState"));
        bench.Fire(trigger);
        Assert.Contains("osc /a “Hi” to 127.0.0.1:9000", bench.Gear.Sent);
    }

    [Fact]
    public void Turning_sandbox_on_or_off_drops_what_was_waiting()
    {
        var (bench, trigger) = Start();
        string delay = bench.Add("utility.delay");
        bench.Link(trigger, delay);
        bench.Link(delay, bench.Osc("/x"));
        bench.Fire(trigger);
        bench.Sandbox.SetOn(true);
        bench.Fire(trigger);
        bench.Sandbox.SetOn(false);
        bench.Advance(5000);
        Assert.Empty(bench.Gear.Sent);
        Assert.DoesNotContain(bench.Sandbox.Entries, e => e.Kind == SandboxEntryKind.NotSent);
    }

    [Fact]
    public void A_set_variable_reaches_an_if_else_and_undo_does_not_bring_the_old_value_back()
    {
        var (bench, trigger) = Start();
        string variable = bench.Add("utility.variable", ("name", "Ready"), ("valueType", "boolean"));
        string set = bench.Add("action.setVariable", ("booleanValue", true)), check = bench.Add("utility.condition", ("sourceKind", "variable"));
        bench.Session.EditBoard("x", g =>
        {
            g.SettingsToEdit(g.Nodes[set])["targetVariableNodeId"] = variable;
            g.SettingsToEdit(g.Nodes[check])["variableNodeId"] = variable;
        });
        bench.Link(trigger, check);
        bench.Link(check, bench.Note("ready"), Ports.Condition(check, true));
        bench.Fire(trigger);
        Assert.Equal("", bench.Ran);
        _ = bench.Runtime.RunAction(set);
        bench.Session.EditBoard("x", g => g.Move(set, 5, 5));
        bench.Session.Undo();
        bench.Fire(trigger);
        Assert.Equal("ready", bench.Ran);
    }

    [Fact]
    public void A_variable_in_the_path_takes_the_payload_first()
    {
        var bench = new AutomationBench();
        string osc = bench.Add("moduleGroup.oscReceive"), variable = bench.Add("utility.variable", ("valueType", "number"));
        string check = bench.Add("utility.condition", ("sourceKind", "variable"), ("operator", "equals"), ("comparisonNumber", 7.0), ("variableNodeId", variable));
        bench.Link(osc, check);
        bench.Link(osc, variable);
        bench.Link(check, bench.Note("seven"), Ports.Condition(check, true));
        _ = bench.Runtime.Osc(new("/n", [7.9f]), 8000, true);
        Assert.Equal("seven", bench.Ran);
        Assert.Equal(osc, bench.Settings(variable).Str("sourceNodeId"));
    }

    [Fact]
    public void Failures_say_why_and_nothing_goes_out_half_filled()
    {
        var bench = new AutomationBench();
        string Run(string id)
        {
            _ = bench.Runtime.RunAction(id);
            return bench.Runtime.Status(id)!.Run + " " + bench.Runtime.Status(id)!.Detail;
        }
        Assert.Equal("Failed Set a target host before sending.", Run(bench.Add("action.oscSend", ("targetIP", " "))));
        Assert.Equal("Failed Enter a URL before sending.", Run(bench.Add("action.httpRequest")));
        Assert.Equal("Failed “nope” isn't a valid URL.", Run(bench.Add("action.httpRequest", ("urlString", "nope"))));
        Assert.StartsWith("Failed There's no MIDI message", Run(bench.Add("action.midiSend", ("messageKind", "sysex"), ("sysexHex", "zz"))));
        Assert.Equal("Failed Choose a variable to set.", Run(bench.Add("action.setVariable")));
        Assert.Equal("NotSent Step isn’t on Windows yet", Run(bench.Add("action.fromANewerMac")));
        Assert.Equal("Failed Linked Computers is turned off in Settings.", Run(bench.Add("action.lanNotify")));
        Assert.Empty(bench.Gear.Sent);
        bench.Gear.Works = false;
        Assert.StartsWith("Failed The MIDI destination isn't available.", Run(bench.Add("action.midiSend")));
        Assert.StartsWith("Failed The OSC message couldn't be sent.", Run(bench.Osc("/x")));
    }

    [Fact]
    public void A_notice_to_other_computers_waits_for_live_mode_and_the_sandbox()
    {
        var bench = new AutomationBench();
        List<LanNotice> sent = [];
        bench.Runtime.Notices = n =>
        {
            sent.Add(n);
            return Task.FromResult<(string?, string)>((null, "Shown on Stage"));
        };
        string trigger = bench.Add("moduleGroup.oscReceive"), notice = bench.Add(LanNotice.Key, ("title", "Now"), ("message", "Go"), ("durationSeconds", 90.0));
        bench.Link(trigger, notice);
        bench.Runtime.HoldsWhenNotLive = true;
        _ = bench.Runtime.Osc(new("/go", []), 8000, true);
        Assert.Equal((NodeRun.NotSent, AutomationRuntime.NotLiveReason), (bench.Runtime.Status(notice)!.Run, bench.Runtime.Status(notice)!.Detail));
        bench.Sandbox.SetOn(true);
        _ = bench.Runtime.RunAction(notice);
        Assert.Equal("Sandbox: Now: Go (to All Peers)", bench.Runtime.Status(notice)!.Detail);
        Assert.Empty(sent);
        bench.Sandbox.SetOn(false);
        _ = bench.Runtime.RunAction(notice);
        Assert.Equal(("Shown on Stage", 30), (bench.Runtime.Status(notice)!.Detail, sent.Single().Seconds));
    }

    [Fact]
    public void Nodes_set_to_reset_do_so_when_the_dashboard_opens()
    {
        var bench = new AutomationBench();
        string reset = bench.Add("utility.counter", ("currentCount", 2), ("resetOnLaunch", true)), keep = bench.Add("utility.counter", ("currentCount", 2));
        var opened = new AutomationBench(DashboardFile.Parse(bench.Session.File!.ToBytes()));
        Assert.Equal((0, 2), (opened.Settings(reset).Int("currentCount"), opened.Settings(keep).Int("currentCount")));
        Assert.False(opened.Session.HasUnsavedChanges);
    }

    [Fact]
    public void A_loop_ends()
    {
        var (bench, trigger) = Start();
        string one = bench.Add("utility.condition", ("operator", "isFalse")), two = bench.Add("utility.condition");
        bench.Link(trigger, one);
        foreach (bool side in new[] { true, false })
        {
            bench.Link(one, two, Ports.Condition(one, side));
            bench.Link(two, one, Ports.Condition(two, side));
        }
        bench.Fire(trigger);
        Assert.NotNull(bench.Runtime.LastCheck(two));
    }

    [Fact]
    public void Osc_survives_the_round_trip_and_nonsense()
    {
        var message = new OscMessage("/a/b", [1, -2.5f, "héllo", true, false, null, OscMessage.Impulse, new byte[] { 1, 2, 3 }, 9UL]);
        var back = OscMessage.Parse(message.ToBytes()).Single();
        Assert.Equal(message.Address, back.Address);
        Assert.Equal(message.Arguments, back.Arguments);
        byte[] one = message.ToBytes(), bundle = [.. "#bundle\0"u8, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, (byte)one.Length, .. one];
        Assert.Single(OscMessage.Parse(bundle));
        var random = new Random(1);
        for (int i = 0; i < 2000; i++)
        {
            var bytes = (byte[])(i % 2 == 0 ? one : bundle).Clone();
            for (int j = 0; j < 3; j++) bytes[random.Next(bytes.Length)] = (byte)random.Next(256);
            OscMessage.Parse(bytes[..random.Next(bytes.Length + 1)]);
        }
    }

    /// <summary>Only reads the names Windows gives, and asks for a destination that can't exist. Nothing is opened or sent.</summary>
    [Fact]
    public void Real_midi_ports_can_be_listed()
    {
        using var midi = new Relay.Desktop.WindowsMidiPorts();
        midi.Refresh();
        Assert.All(midi.Inputs.Concat(midi.Outputs), p => Assert.NotEmpty(p.Name));
        Assert.False(midi.Send([0x90, 60, 100], -1));
    }
}
