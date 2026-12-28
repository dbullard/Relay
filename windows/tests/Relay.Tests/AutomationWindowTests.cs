using System.Net;
using System.Net.Sockets;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.SharedValues;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>MIDI devices that aren't there.</summary>
public sealed class FakeMidi : IMidiPorts
{
    private readonly List<Action<string, byte[], TimeSpan>> listeners = [];

    public IReadOnlyList<MidiPort> Inputs { get; } = WindowsMidiPorts.Ports(["Test Keys", "Pro Tools"]);
    public IReadOnlyList<MidiPort> Outputs { get; } = [new(2, "Test Desk")];
    public bool IsListening => listeners.Count > 0;
    public bool Send(byte[] message, int? destination) => throw new InvalidOperationException("The app sends through its output, which the tests replace.");

    public IDisposable Listen(Action<string, byte[], TimeSpan> received)
    {
        listeners.Add(received);
        return new Stop(() => listeners.Remove(received));
    }

    public void Play(params byte[] message) => PlayFrom("Test Keys", message);

    public void PlayFrom(string port, params byte[] message)
    {
        foreach (var received in listeners.ToList()) received(port, message, TimeSpan.Zero);
    }

    public void Refresh() { }
    public void Dispose() { }

    private sealed class Stop(Action stop) : IDisposable
    {
        public void Dispose() => stop();
    }
}

public sealed partial class WindowTests
{
    private Automations Automations => window.Modules.Automations;
    private AutomationView Board => window.GetVisualDescendants().OfType<AutomationView>().Single();
    private NodeCard Card(string id) => Board.GetVisualDescendants().OfType<NodeCard>().Single(c => c.Node.Id == id);
    private AutomationGraph Graph => Session.Board!;

    private void OpenAutomation()
    {
        window.New(1920, 1080);
        Settle();
        Click(Find<Button>("Automation"));
        Assert.True(Board.IsVisible);
    }

    private string AddNode(string kind, double x, double y, params (string Key, JsonNode Value)[] settings)
    {
        string id = Json.NewId();
        Session.EditBoard("Add Node", g =>
        {
            var node = g.Add(kind, x, y, id);
            foreach (var (key, value) in settings) g.SettingsToEdit(node)[key] = value;
        });
        Settle();
        return id;
    }

    private void Link(string from, string to) => Session.EditBoard("Link Nodes", g => g.Link(g.Nodes[from], g.Outputs(g.Nodes[from])[0].Port, g.Nodes[to]));

    private Point Output(string id, int index = 0) => Middle(Card(id).GetVisualDescendants().OfType<Border>().Where(b => b.Tag is string).ElementAt(index));
    private Point Header(string id) => Card(id).TranslatePoint(new(200, 8), window)!.Value;

    [AvaloniaFact]
    public void Builds_an_automation_by_hand_and_fires_it()
    {
        OpenAutomation();
        Assert.True(Shows("Add a trigger to get started: double-click the canvas or use Add Node."));
        Snapshot("automation-empty");
        Click(WithText("Add Node"));
        Snapshot("automation-add-node");
        window.KeyTextInput("manual");
        Press(Key.Enter);
        var trigger = Assert.Single(Graph.Nodes.Values);
        Assert.Equal("moduleGroup.manualTrigger", trigger.Kind.Key);
        Assert.Equal([trigger.Id], Board.Selected);
        Assert.Equal(["moduleGroup.manualTrigger"], settings.RecentNodes);

        // Its dot dropped on empty canvas asks what to link to.
        Board.ZoomTo(0.8);
        Settle();
        var from = Output(trigger.Id);
        Drag(from, from + new Vector(90, 60));
        Assert.True(Shows("Links from Manual Trigger"));
        Assert.False(Shows("Static Label"));
        window.KeyTextInput("osc");
        Press(Key.Enter);
        var send = Graph.Nodes.Values.Single(n => n.Kind.Key == "action.oscSend");
        Assert.Equal(send.Id, Assert.Single(Graph.Downstream(trigger.Id)).Target.Id);
        Board.Fit();
        Snapshot("automation-linked");

        Click(WithText("Fire Trigger"));
        Assert.StartsWith("osc ", Assert.Single(output.Sent));
        Assert.True(Shows("Sent"));
        Press(Key.Z, RawInputModifiers.Control);
        Assert.Single(Graph.Nodes);
        Press(Key.Z, RawInputModifiers.Control);
        Assert.Empty(Graph.Nodes);
    }

    [AvaloniaFact]
    public void Drags_a_link_selects_it_and_deletes_it()
    {
        OpenAutomation();
        string trigger = AddNode("moduleGroup.manualTrigger", 300, 300), delay = AddNode("utility.delay", 900, 320), label = AddNode("source.staticLabel", 300, 700);
        Board.Fit();
        Settle();
        Drag(Output(trigger), Header(delay));
        Assert.Equal("Link Nodes", Session.UndoName);
        Assert.Single(Graph.Downstream(trigger));

        // A label holds a value, which a Delay can't take.
        Drag(Output(label), Header(delay));
        Assert.Single(Graph.Links);
        Assert.Contains(window.GetVisualDescendants().OfType<TextBlock>(), t => t.IsEffectivelyVisible && t.Text!.StartsWith("Can’t link: ", StringComparison.Ordinal));
        Snapshot("automation-refused");

        var a = Board.ToScreen(Board.OutputPoint(trigger, Graph.Outputs(Graph.Nodes[trigger])[0].Port));
        var b = Board.ToScreen(Board.InputPoint(delay));
        Click(Board.TranslatePoint((a + b) / 2, window)!.Value);
        Assert.True(Shows("Delete Link"));
        Press(Key.Delete);
        Assert.Empty(Graph.Links);
        Assert.Equal(3, Graph.Nodes.Count);
    }

    [AvaloniaFact]
    public void Moves_copies_and_removes_nodes()
    {
        OpenAutomation();
        string one = AddNode("utility.delay", 300, 300), two = AddNode("utility.merge", 900, 300);
        Board.ZoomTo(0.7);
        Board.Fit();
        Settle();
        Drag(Header(one), Header(one) + new Vector(0, 70));
        Assert.Equal("Move Node", Session.UndoName);
        Assert.InRange(Graph.Positions()[one].Y, 300 + 70 / Board.Zoom - 2, 300 + 70 / Board.Zoom + 2);
        double x = Graph.Positions()[one].X;
        Press(Key.Right, RawInputModifiers.Shift);
        Assert.Equal(x + 40, Graph.Positions()[one].X);

        Press(Key.C, RawInputModifiers.Control);
        Press(Key.V, RawInputModifiers.Control);
        Assert.Equal(3, Graph.Nodes.Count);
        Assert.DoesNotContain(one, Board.Selected);
        Press(Key.Delete);
        Assert.Equal([one, two], Graph.Nodes.Keys);
        Press(Key.A, RawInputModifiers.Control);
        Assert.Equal(2, Board.Selected.Count);
        Press(Key.X, RawInputModifiers.Control);
        Assert.Empty(Graph.Nodes);
        Press(Key.Z, RawInputModifiers.Control);
        Assert.Equal(2, Graph.Nodes.Count);
        // The canvas's own shortcuts leave tiles alone here.
        Assert.Empty(Session.Tab!.Tiles);
    }

    [AvaloniaFact]
    public void Every_node_has_a_card_that_edits_it()
    {
        OpenAutomation();
        int i = 0;
        foreach (var kind in NodeCatalog.Addable)
        {
            AddNode(kind.Key, 300 + 560 * (i % 6), 300 + 560 * (i / 6));
            i++;
        }
        Board.Fit();
        Snapshot("automation-all-brief");
        Board.ZoomTo(1);
        Settle();
        Assert.Equal(i, Board.GetVisualDescendants().OfType<NodeCard>().Count());
        // Drawing a card never changes the file.
        string before = Session.File!.Root.ToJsonString();
        Board.RebuildCards();
        Settle();
        Assert.Equal(before, Session.File.Root.ToJsonString());
        Press(Key.A, RawInputModifiers.Control);
        Board.TidyUp();
        Board.ZoomTo(0.66);
        Snapshot("automation-all");
    }

    [AvaloniaFact]
    public void Editing_a_node_keeps_the_field_and_can_be_undone()
    {
        OpenAutomation();
        string send = AddNode("action.oscSend", 300, 300);
        Board.Fit();
        var field = Find<TextBox>("OSC address");
        Click(field);
        field.SelectAll();
        window.KeyTextInput("/go/1");
        Settle();
        Assert.Same(field, Find<TextBox>("OSC address"));
        Assert.Equal("/go/1", Graph.Settings(Graph.Nodes[send]).Str("address"));
        Assert.Equal("Edit Node", Session.UndoName);
        Click(WithText("Add Argument"));
        Click(Find<TextBox>("Argument 1 value"));
        Find<TextBox>("Argument 1 value").SelectAll();
        window.KeyTextInput("7");
        Settle();
        Click(Find<Button>("Run OSC Send"));
        Assert.Equal("osc /go/1 7 to 127.0.0.1:9000", Assert.Single(output.Sent));
        Snapshot("automation-osc");
    }

    [AvaloniaFact]
    public void Records_a_shortcut_that_then_fires()
    {
        OpenAutomation();
        string key = AddNode("moduleGroup.keystrokeTrigger", 300, 300), note = AddNode("action.notify", 900, 300, ("title", "Cue"), ("message", "Lights up"));
        Link(key, note);
        Board.Fit();
        Click(WithText("Record"));
        Assert.True(Shows("Press the shortcut to assign it. Esc cancels."));
        Press(Key.G, RawInputModifiers.Control | RawInputModifiers.Shift);
        Assert.Equal("Ctrl+Shift+G", AutomationRuntime.Shortcut(Graph.Settings(Graph.Nodes[key])));
        Assert.Null(Automations.Runtime.Fires(key));
        Press(Key.G, RawInputModifiers.Control | RawInputModifiers.Shift);
        Assert.Equal(1, Automations.Runtime.Fires(key)!.Value.Count);
        Assert.True(Shows("Lights up"));
        Snapshot("automation-shortcut");
    }

    [AvaloniaFact]
    public void Automations_wait_for_Live_and_can_be_held()
    {
        OpenAutomation();
        string midiIn = AddNode("moduleGroup.midiReceive", 300, 300, ("messageType", "noteOn")), send = AddNode("action.oscSend", 900, 300, ("address", "/a"));
        Assert.True(midi.IsListening);
        Link(midiIn, send);
        midi.Play(0x90, 60, 100);
        Settle();
        Assert.Empty(output.Sent);
        Assert.Equal(NodeRun.NotSent, Automations.Runtime.Status(send)!.Run);

        window.ToggleLive();
        Settle();
        Assert.False(Board.IsVisible);
        Thread.Sleep(300);
        midi.Play(0x90, 60, 100);
        Settle();
        Assert.Single(output.Sent);

        Press(Key.H, RawInputModifiers.Control | RawInputModifiers.Alt);
        Assert.True(Shows("Automations Held"));
        Snapshot("automations-held");
        Thread.Sleep(300);
        midi.Play(0x90, 60, 100);
        Settle();
        Assert.Single(output.Sent);
        Click(WithText("Resume"));
        Assert.False(Automations.Runtime.IsHeld);

        Session.EditBoard("x", g => g.Remove([midiIn]));
        Assert.True(midi.IsListening);
        window.ToggleLive();
        Session.EditBoard("x", g => g.Remove([midiIn]));
        Assert.False(midi.IsListening);
    }

    [AvaloniaFact]
    public void Osc_ports_open_only_while_a_node_listens()
    {
        // Loopback only: this port is on the computer running the test.
        using var probe = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        int port = ((IPEndPoint)probe.Client.LocalEndPoint!).Port;
        probe.Dispose();
        OpenAutomation();
        Automations.SetOscPort(port);
        Assert.False(Automations.IsOscOpen);
        string receive = AddNode("moduleGroup.oscReceive", 300, 300, ("addressFilter", "/cue")), note = AddNode("action.notify", 900, 300, ("message", "Heard"));
        Link(receive, note);
        Assert.True(Automations.IsOscOpen);
        using var sender = new UdpClient();
        byte[] packet = new OscMessage("/cue", [1]).ToBytes();
        sender.Send(packet, new IPEndPoint(IPAddress.Loopback, port));
        for (int i = 0; i < 100 && Automations.Runtime.Fires(receive) is null; i++)
        {
            Thread.Sleep(20);
            Settle();
        }
        Assert.Equal(1, Automations.Runtime.Fires(receive)!.Value.Count);
        Session.EditBoard("Remove Node", g => g.Remove([receive]));
        Assert.False(Automations.IsOscOpen);
        // A variable that follows an address needs the port too.
        var values = Automations.Runtime.Sources.Values;
        values.Create("fader", new ValueBinding.Osc("/fader", Relay.Core.SharedValues.ValueType.Number));
        Settle();
        Assert.True(Automations.IsOscOpen);
        values.Delete([.. values.Values.Select(v => v.Id)]);
        Settle();
        Assert.False(Automations.IsOscOpen);
    }

    [AvaloniaFact]
    public void Live_Mode_asks_before_a_run_and_locks_editing()
    {
        OpenAutomation();
        AddNode("action.httpRequest", 400, 300, ("urlString", "https://example.com/go"));
        window.ToggleLive();
        window.ShowAutomation(true);
        Board.Fit();
        Click(Find<Button>("Run HTTP Request"));
        Assert.True(Shows("Run “HTTP Request” in Live Mode?"));
        Snapshot("automation-live-question");
        Assert.Empty(output.Sent);
        Click(WithText("Cancel"));
        Assert.Empty(output.Sent);
        Click(Find<Button>("Run HTTP Request"));
        Click(window.GetVisualDescendants().OfType<ModalHost>().Single(m => m.IsOpen).GetVisualDescendants().OfType<Button>().Last());
        Assert.Single(output.Sent);
        Press(Key.A, RawInputModifiers.Control);
        Press(Key.Delete);
        Assert.Single(Graph.Nodes);
    }

    private string AddButton(Action<JsonObject>? edit = null)
    {
        window.New(1920, 1080);
        Session.AddTile();
        Session.AddModule(ModuleModel.CreateButton());
        var module = Session.SelectedTile!.Modules.Single();
        Session.Edit("x", () => edit?.Invoke((JsonObject)module.Settings.Arr("buttons")![0]!), SessionChange.Structure);
        Settle();
        return module.Id;
    }

    [AvaloniaFact]
    public void A_button_runs_its_commands_and_its_automation_in_Live()
    {
        string id = AddButton(b =>
        {
            b["title"] = "Walk-in";
            b.Arr("actions")!.Add(ButtonModel.CreateAction("osc"));
            b.Arr("actions")!.Add(ButtonModel.CreateAction("midi"));
        });
        string note = AddNode("action.notify", 900, 300, ("message", "Pressed"));
        Assert.Contains(id, Graph.Nodes.Keys, StringComparer.OrdinalIgnoreCase);
        Session.EditBoard("Link Nodes", g => g.Link(g.Nodes[id], g.Outputs(g.Nodes[id])[0].Port, g.Nodes[note]));
        Click(Find<Button>("Walk-in"));
        Assert.Empty(output.Sent);

        window.ToggleLive();
        Settle();
        Click(Find<Button>("Walk-in"));
        Assert.Equal(["osc /relay/button to 127.0.0.1:8000", "midi 903C64"], output.Sent);
        Assert.Equal(1, Automations.Runtime.Fires(id)!.Value.Count);
        Assert.True(Shows("Done"));

        output.Works = false;
        Thread.Sleep(300);
        Click(Find<Button>("Walk-in"));
        Click(Find<Button>("Action failed"));
        Snapshot("button-failed");
    }

    [AvaloniaFact]
    public void Sandbox_Mode_logs_a_press_and_sends_nothing()
    {
        AddButton(b =>
        {
            b["title"] = "Walk-in";
            b.Arr("actions")!.Add(ButtonModel.CreateAction("osc"));
        });
        AutomationSandbox.Shared.SetOn(true);
        Settle();
        Assert.True(Shows("Fire a trigger or press a Button tile. What it would send shows here."));
        window.ToggleLive();
        Settle();
        Assert.True(Shows("You’re Live in Sandbox Mode"));
        Click(WithText("Stay in Sandbox"));
        Click(Find<Button>("Walk-in"));
        Assert.Empty(output.Sent);
        Assert.Contains(AutomationSandbox.Shared.Entries, e => e.Kind == SandboxEntryKind.NotSent && e.Detail.Contains("/relay/button", StringComparison.Ordinal));
        Snapshot("sandbox");
        Click(WithText("Turn Off"));
        Click(Find<Button>("Walk-in"));
        Assert.Single(output.Sent);
    }

    [AvaloniaFact]
    public void The_inspector_edits_a_button_tile()
    {
        AddButton();
        Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);
        JsonObject First() => (JsonObject)Session.SelectedTile!.Modules.Single().Settings.Arr("buttons")![0]!;
        var label = ScrolledTo(Find<TextBox>("Label"));
        Click(label);
        label.SelectAll();
        window.KeyTextInput("House lights");
        Settle();
        Assert.Equal("House lights", First().Str("title"));
        Snapshot("button-inspector");
        Click(ScrolledTo(WithText("Add button")));
        Assert.Equal(2, Session.SelectedTile!.Modules.Single().Settings.Arr("buttons")!.Count);
        // Each button of a tile has its own output.
        Click(Find<Button>("Automation"));
        var card = Board.GetVisualDescendants().OfType<NodeCard>().Single();
        Assert.Equal(["House lights", "Button 2"], card.Outputs.Select(o => o.Label));
        Snapshot("automation-button");
        Click(Find<Button>("Canvas"));
        Press(Key.Z, RawInputModifiers.Control);
        Assert.Single(Session.SelectedTile!.Modules.Single().Settings.Arr("buttons")!);
    }

    [AvaloniaFact]
    public void Settings_choose_whether_automations_send_outside_Live()
    {
        window.New(1920, 1080);
        window.OpenSettings("General");
        Find<ComboBox>("When Not Live").SelectedIndex = 1;
        Settle();
        Assert.False(settings.HoldsAutomationsWhenNotLive);
        Assert.False(Automations.Runtime.HoldsWhenNotLive);
        Snapshot("settings-general");
        window.OpenSettings("MIDI, OSC & Timecode");
        Settle();
        Assert.True(ShowsPart("Sources: Test Keys"));
        Snapshot("settings-midi-osc");
    }

    [AvaloniaFact]
    public void Tidy_up_puts_linked_nodes_in_columns()
    {
        var size = new Rect(0, 0, 100, 50);
        var rects = new Dictionary<string, Rect> { ["c"] = size, ["a"] = size, ["b"] = size, ["loose"] = size };
        var places = TidyLayout.Place(rects, [("a", "b"), ("b", "c"), ("c", "a")]);
        Assert.Equal(4, places.Count);
        places = TidyLayout.Place(rects, [("a", "b"), ("b", "c")]);
        Assert.Equal([new Point(50, 25), new(250, 25), new(450, 25), new(50, 155)], new[] { "a", "b", "c", "loose" }.Select(k => places[k]));
    }

    [AvaloniaFact]
    public void Midi_ports_with_one_name_stay_apart()
    {
        var ports = WindowsMidiPorts.Ports(["Desk", "Keys", "Desk"]);
        Assert.Equal(["Desk", "Keys", "Desk (2)"], ports.Select(p => p.Name));
        Assert.Equal(3, ports.Select(p => p.Id).Distinct().Count());
        Assert.Equal(WindowsMidiPorts.IdOf("Desk"), ports[0].Id);
        Assert.Equal([3, 2, 3, 1], new byte[] { 0x90, 0xC0, 0xF2, 0xF8 }.Select(b => WindowsMidiPorts.LengthOf(b)));
    }
}
