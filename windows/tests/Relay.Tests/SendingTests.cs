using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>The nodes that send to consoles, receivers and lighting desks: what they work out, and what goes to a stand-in.</summary>
public class SendingTests
{
    private readonly FakeGear gear = new();
    private readonly AutomationBench bench = new();
    private readonly Recorder sent = new();

    /// <summary>Keeps what the runtime hands over.</summary>
    private sealed class Recorder : IAutomationGear
    {
        public List<(string Key, JsonObject Settings)> Sent { get; } = [];
        public string Describe(string actionKey, JsonObject settings) => $"{actionKey} {settings.Str("deviceId")}";
        public Task<(string? Failure, string Detail)> Send(string actionKey, JsonObject settings, string source = "Automation")
        {
            Sent.Add((actionKey, settings));
            return Task.FromResult<(string?, string)>((null, "ok"));
        }
    }

    public SendingTests() => bench.Runtime.Equipment = sent;

    /// <summary>Gives a tab a plan, as a load from Planning Center leaves it.</summary>
    internal static void GivePlan(TabModel tab)
    {
        (tab.Json["serviceTypeID"], tab.Json["planID"], tab.Json["serviceTypeName"]) = ("1", "2", "Sunday");
        tab.Json["pcoAllPositionAssignments"] = new JsonObject { ["Vocals"] = "Mary Jones", ["Drums"] = "Sam Lee", ["Pastor"] = "David Smith-Williamson", ["Bass"] = " " };
        tab.Json["pcoPositionToTeamName"] = new JsonObject { ["Vocals"] = "Band", ["Drums"] = "Band", ["Pastor"] = "Speakers" };
        tab.Json["pcoRundownSnapshotTitles"] = new JsonArray("welcome", "Amazing Grace\n__KEY__:G", "Amazing Grace\n__KEY__:G", "message, part 1");
        tab.Json["pcoSnapshotKey"] = PcoSnapshot.Key(tab.Json);
    }

    private static DeviceProfile Console(string model) => DeviceProfile.Create(DeviceProfile.Console, "FOH", "10.0.0.9", model);
    private JsonObject Last => sent.Sent[^1].Settings;
    private static string Texts(JsonNode? list) => string.Join('|', (list as JsonArray ?? []).Select(v => v!.GetValue<string>()));

    [Theory]
    [InlineData("Mary", 8, "Mary")]
    [InlineData("Call To Worship Bridge", 12, "CW Bridge")]
    [InlineData("Christopher", 8, "Chrstphr")]
    public void Names_are_shortened_as_on_the_mac(string name, int limit, string expected) => Assert.Equal(expected, NameShortener.Shorten(name, limit));

    [Fact]
    public void Names_that_come_out_the_same_get_a_number() => Assert.Equal(["Song", "Song(2)", "Song(3)"], NameShortener.Unique(["Song", "Song", "Song"], 8));

    [Fact]
    public void Long_names_with_a_number_stay_within_the_limit() => Assert.All(NameShortener.Unique(Enumerable.Repeat("Christopher Robinson", 12), 8), n => Assert.InRange(n.Length, 1, 8));

    [Fact]
    public void People_come_from_the_plan_or_from_the_node()
    {
        var tab = bench.Session.Tab!;
        GivePlan(tab);
        string people = bench.Add(People.Node);
        IEnumerable<string> Labels() => People.Of(bench.Session.Board!, bench.Session.Board!.Nodes[people], tab).Select(m => m.Label);
        Assert.Equal(["Drums — Sam Lee", "Pastor — David Smith-Williamson", "Vocals — Mary Jones"], Labels());
        bench.Session.EditBoard("x", g => g.SetPart(People.Teams, people, new JsonArray("Band")));
        Assert.Equal(["Drums — Sam Lee", "Vocals — Mary Jones"], Labels());
        bench.Session.EditBoard("x", g =>
        {
            g.SetPart(People.Source, people, "custom");
            g.SetPart(People.Custom, people, new JsonArray(new JsonObject { ["id"] = Json.NewId(), ["position"] = "Host", ["name"] = "Ann" }, new JsonObject { ["id"] = Json.NewId(), ["position"] = "", ["name"] = "No one" }));
        });
        Assert.Equal(["Host — Ann"], Labels());
        // Another plan was chosen and hasn't loaded: these aren't its people.
        tab.Json["planID"] = "3";
        Assert.Empty(People.Scheduled(tab));
        Assert.Empty(People.Titles(tab));
    }

    [Fact]
    public void A_trigger_sends_only_what_follows_it()
    {
        GivePlan(bench.Session.Tab!);
        string go = bench.Add("moduleGroup.manualTrigger"), other = bench.Add("moduleGroup.manualTrigger"), people = bench.Add(People.Node), plan = bench.Add(People.Plan), console = bench.Add(ConsoleNode.Key, ("assignmentsTriggerNodeId", go));
        foreach (string from in new[] { go, other, people, plan }) bench.Link(from, console);
        bench.Session.EditBoard("x", g =>
        {
            g.SetPart(ConsoleNode.Devices, console, "D1");
            g.SetPart(ConsoleNode.Standard, console, new JsonArray(new JsonObject { ["id"] = "A", ["kind"] = "mute" }));
        });
        bench.Fire(go);
        Assert.Equal(("D1", "Drums — Sam Lee|Pastor — David Smith-Williamson|Vocals — Mary Jones", false, 1), (Last.Str("deviceId"), Texts(Last["people"]), Last.ContainsKey("titles"), Last.Arr(ConsoleNode.Standard)!.Count));
        bench.Fire(other);
        Assert.Equal((false, false, true), (Last.ContainsKey("people"), Last.ContainsKey("titles"), Last.ContainsKey(ConsoleNode.Standard)));
        // Run is for the actions, and each Test for its own part.
        _ = bench.Runtime.RunAction(console);
        Assert.Equal((false, true), (Last.ContainsKey("people"), Last.ContainsKey(ConsoleNode.Standard)));
        _ = bench.Runtime.RunAction(console, "snapshots");
        Assert.Equal(("welcome|Amazing Grace|message, part 1", false, false), (Texts(Last["titles"]), Last.ContainsKey("people"), Last.ContainsKey(ConsoleNode.Standard)));
    }

    [Fact]
    public void Nothing_reaches_a_console_while_held_or_in_the_sandbox()
    {
        string go = bench.Add("moduleGroup.manualTrigger"), key = bench.Add("moduleGroup.oscReceive"), all = bench.Add("action.sendAllConsoles"), console = bench.Add(ConsoleNode.Key), shure = bench.Add(WirelessSend.Shure), vista = bench.Add(VistaCommand.Key);
        foreach (string to in new[] { console, all, shure, vista })
        {
            bench.Link(go, to);
            bench.Link(key, to);
        }
        bench.Sandbox.SetOn(true);
        bench.Fire(go);
        Assert.Empty(sent.Sent);
        Assert.All(new[] { console, all, shure, vista }, id => Assert.StartsWith("Sandbox: ", bench.Runtime.Status(id)!.Detail));
        bench.Sandbox.SetOn(false);
        bench.Runtime.SetHeld(true);
        bench.Advance(1000);
        _ = bench.Runtime.Osc(new("/x", []), 9000, true);
        Assert.Empty(sent.Sent);
        Assert.All(new[] { console, all, shure, vista }, id => Assert.Equal((NodeRun.NotSent, AutomationRuntime.HeldReason), (bench.Runtime.Status(id)!.Run, bench.Runtime.Status(id)!.Detail)));
    }

    [Fact]
    public void Send_to_all_goes_down_the_board_with_a_wait_between()
    {
        GivePlan(bench.Session.Tab!);
        var connections = new Connections(null);
        bench.Runtime.Sources.Connections = () => connections;
        var low = Console("Behringer_X32");
        var high = Console("DiGiCo");
        var unlinked = Console("DiGiCo");
        foreach (var device in new[] { low, high, unlinked })
        {
            device.Json["consoleChannelAssignments"] = new JsonObject { ["Drums — Sam Lee"] = 4 };
            connections.Put("devices", device);
        }
        string plan = bench.Add(People.Plan), all = bench.Add("action.sendAllConsoles", ("staggerMs", 500));
        string Node(DeviceProfile device, double y, bool link)
        {
            string id = bench.Add(ConsoleNode.Key);
            bench.Session.EditBoard("x", g => { g.SetPart(ConsoleNode.Devices, id, device.Id); g.Move(id, 0, y); });
            if (link) bench.Link(plan, id);
            return id;
        }
        Node(low, 500, true);
        Node(high, 100, true);
        Node(unlinked, 0, false);
        _ = bench.Runtime.RunAction(all);
        Assert.Equal([high.Id], sent.Sent.Select(s => s.Settings.Str("deviceId")));
        bench.Advance(600);
        Assert.Equal([high.Id, low.Id], sent.Sent.Select(s => s.Settings.Str("deviceId")));
        Assert.Equal("welcome|Amazing Grace|message, part 1", Texts(Last["titles"]));
        Assert.Equal((NodeRun.Sent, "Sent to 2 consoles"), (bench.Runtime.Status(all)!.Run, bench.Runtime.Status(all)!.Detail));
        // Holding part-way keeps it from the rest.
        _ = bench.Runtime.RunAction(all);
        bench.Runtime.SetHeld(true);
        bench.Advance(600);
        Assert.Equal(3, sent.Sent.Count);
        Assert.Equal("Stopped after 1 of 2 consoles.", bench.Runtime.Status(all)!.Detail);
    }

    [Fact]
    public void Names_and_snapshots_become_commands()
    {
        var x32 = Console("Behringer_X32");
        x32.Json["consoleChannelAssignments"] = new JsonObject { ["Vocals — Mary Jones"] = 3, ["Drums — Sam Lee"] = 40, ["Pastor — David Smith"] = 1 };
        x32.Json["consoleNameCasing"] = "upper";
        var ask = new JsonObject { ["deviceId"] = x32.Id, ["people"] = new JsonArray("Vocals — Mary Jones", "Drums — Sam Lee", "Pastor — David Smith", "Keys — No One"), ["titles"] = new JsonArray("amazing grace", "welcome") };
        Assert.Equal("Channel 1 name “DAVID”\nChannel 3 name “MARY”\nCreate cue 0 “Amazing Grace”\nCreate cue 1 “Welcome”", ConsoleNode.Prepare(ask, x32).Text);
        Assert.StartsWith("Create snippet 0", string.Join('\n', ConsoleNode.Prepare(ask, x32, true).Commands.Skip(2).Select(c => c.Describe())));
        var digico = Console("DiGiCo");
        (digico.Json["consoleExistingSnapshots"], digico.Json["consoleExistingSnapshotCount"]) = (true, 5);
        ask.Remove("people");
        Assert.Equal("Create snapshot 5\nSnapshot 5 name “Amazing Grace”\nCreate snapshot 6\nSnapshot 6 name “Welcome”", ConsoleNode.Prepare(ask, digico).Text);
        Assert.Equal("Allen & Heath Qu doesn’t take snapshots from a plan", ConsoleNode.Prepare(ask, Console("AH_Qu")).Problem);
        Assert.Equal("Linked console device was removed", ConsoleNode.Prepare(ask, null).Problem);
        Assert.Equal(["1.0.1", "1.0.9", "1.1"], new[] { 0, 8, 9 }.Select(ConsoleNode.CueNumber));
    }

    [Fact]
    public void Typed_snapshot_names_stay_with_their_item_and_the_key_is_never_cut()
    {
        var x32 = Console("Behringer_X32");
        (string, string)[] plan = [("welcome", ""), ("call to worship bridge", "Bb"), ("welcome", "G")];
        var edits = new SnapshotEdits();
        string Names(params (string Title, string Key)[] items)
        {
            var ask = new JsonObject { ["deviceId"] = x32.Id, ["titles"] = new JsonArray([.. items.Select(i => (JsonNode)i.Title)]) };
            edits.Fill(ask, x32.Id, items);
            return string.Join('|', ConsoleNode.Prepare(ask, x32).Commands.Select(c => c.Describe().Split('“', '”')[1]));
        }
        Assert.Equal("Welcome|Call To Worship Bridge|Welcome", Names(plan));
        edits.Rename(x32.Id, plan, 2, "good NIGHT");
        Assert.Equal("Welcome|Call To Worship Bridge|good NIGHT", Names(plan));
        edits.AppendKey(x32, plan, true);
        x32.Json["consoleSnapshotShortenEnabled"] = true;
        edits.Reformat(x32, plan);
        Assert.Equal("Welcome|CW Bridge - Bb|Good Night - G", Names(plan));
        // The song moved, and the name went with it.
        Assert.Equal("CW Bridge - Bb|Welcome|Good Night - G", Names(plan[1], plan[0], plan[2]));
        x32.Json["consoleSnapshotNameCasing"] = "upper";
        edits.Reformat(x32, plan);
        edits.AppendKey(x32, plan, false);
        Assert.EndsWith("|GOOD NIGHT", Names(plan));
        edits.Rename(x32.Id, plan, 2, " ");
        Assert.False(edits.HasNames(x32.Id));
    }

    [Fact]
    public void Actions_a_console_has_nothing_for_are_counted()
    {
        JsonObject Action(string kind, params (string, JsonNode?)[] fields)
        {
            var made = ConsoleNode.NewStandard(Console("Behringer_X32"));
            made["kind"] = kind;
            foreach (var (key, value) in fields) made[key] = value;
            return made;
        }
        var ask = new JsonObject
        {
            ["deviceId"] = "x", [ConsoleNode.Standard] = new JsonArray(Action("mute", ("channelIndex", 4)), Action("mute", ("muteMode", "toggle")), Action("level", ("isEnabled", false)), Action("level", ("levelDb", -5.5))),
        };
        var plan = ConsoleNode.Prepare(ask, Console("Behringer_X32"));
        Assert.Equal(("Mute channel 4\nChannel 1 level -5.5 dB", 1), (plan.Text, plan.Skipped));
        Assert.Equal("No valid commands could be built for the configured actions", ConsoleNode.Prepare(ask, Console("AH_dLive")).Problem);
        Assert.Equal("This node's actions don't apply to the linked console", ConsoleNode.Prepare(ask, Console("DiGiCo")).Problem);
        var venue = Console("Avid_VenueS6L");
        venue.Json["venueMuteAddressTemplate"] = "/ch/{channel}/mute";
        Assert.Equal(("/ch/4/mute true", 2), (ConsoleNode.Prepare(ask, venue).Text, ConsoleNode.Prepare(ask, venue).Skipped));
    }

    [Theory]
    [InlineData("next", 1, "BF137F")]
    [InlineData("previous", 1, "BF137E")]
    [InlineData("fire", 1, "BF1001")]
    [InlineData("fire", 127, "BF107F")]
    [InlineData("fire", 128, "BF1100")]
    [InlineData("fire", 509, "BF137D")]
    [InlineData("fire", 510, null)]
    [InlineData("fire", 0, null)]
    public void Digico_snapshots_over_midi(string kind, int number, string? bytes) => Assert.Equal(bytes, ConsoleNode.SnapshotMidi(kind, number) is { } b ? Convert.ToHexString(b) : null);

    [Theory]
    [InlineData("channelMute", "input", 1, "lr", 1, "B06300B06200B00600B02601")]
    [InlineData("channelMute", "dca", 8, "lr", 1, "B06302B06207B00600B02601")]
    [InlineData("channelMute", "group", 1, "lr", 1, null)]
    [InlineData("channelLevel", "input", 4, "lr", 1, "B06340B06203B00662B02600")]
    [InlineData("channelLevel", "input", 1, "mix", 1, "B06340B06244B00662B02600")]
    [InlineData("channelLevel", "input", 6, "mix", 1, "B06341B06200B00662B02600")]
    [InlineData("channelLevel", "mix", 3, "lr", 1, "B0634FB06203B00662B02600")]
    [InlineData("channelLevel", "input", 1, "fxSend", 2, "B0634CB06215B00662B02600")]
    [InlineData("channelPan", "input", 1, "mix", 2, "B06350B06244B00662B02600")]
    [InlineData("channelPan", "input", 1, "fxSend", 1, null)]
    [InlineData("mixAssign", "input", 1, "mix", 1, null)]
    public void Qu_parameters(string kind, string source, int index, string to, int number, string? bytes)
    {
        var action = QuMidi.Create();
        (action["kind"], action["sourceKind"], action["sourceIndex"], action["destinationKind"], action["destinationIndex"], action["value"]) = (kind, source, index, to, number, QuMidi.FromDb(0));
        Assert.Equal(bytes, QuMidi.Bytes(action, 1) is { } b ? Convert.ToHexString(b) : null);
        Assert.Equal(bytes is null, QuMidi.Problem(action) is not null);
    }

    [Fact]
    public void Qu_scenes_keys_and_scales()
    {
        var action = QuMidi.Create();
        QuMidi.SetScene(action, 130);
        Assert.Equal("B20001C201", Convert.ToHexString(QuMidi.Bytes(action, 3)!));
        action["program"] = 60;
        action["bank"] = 3;
        Assert.Null(QuMidi.Bytes(action, 1));
        Assert.Equal("Qu scenes run from 1 to 300.", QuMidi.Problem(action));
        action["kind"] = "softKey";
        Assert.Equal("90307F803000", Convert.ToHexString(QuMidi.Bytes(action, 1)!));
        (action["kind"], action["muteMode"]) = ("channelMute", "toggle");
        Assert.Equal("B06300B06200B06000", Convert.ToHexString(QuMidi.Bytes(action, 1)!));
        Assert.All(new[] { -100, -37, 0, 50, 100 }, p => Assert.Equal(p, QuMidi.PanPercent(QuMidi.PanValue(p))));
        Assert.All(new[] { -80.0, -60, -10, 0, 5, 10 }, db => Assert.Equal(db, QuMidi.ToDb(QuMidi.FromDb(db))));
    }

    [Fact]
    public void Everyone_gets_a_channel_and_positions_come_first()
    {
        var console = Console("Behringer_X32");
        console.Json["consolePositionChannelDefaults"] = new JsonObject { ["Vocals "] = 10 };
        console.Json["consoleChannelAssignments"] = new JsonObject { ["Drums — Sam"] = 2 };
        var made = ConsoleNode.AutoAssign(console, [new("Drums — Sam", null), new("Vocals — Mary", null), new("Keys — Jo", null), new("Bass — Al", null)]);
        Assert.Equal((2, 10, 1, 3), (made.Int("Drums — Sam"), made.Int("Vocals — Mary"), made.Int("Keys — Jo"), made.Int("Bass — Al")));
    }

    // Receivers

    private static DeviceProfile Receiver(string model) => DeviceProfile.Create(model.StartsWith("EW") ? DeviceProfile.Sennheiser : DeviceProfile.Shure, "Rack A", "10.0.0.8", model);

    private async Task<string> Send(string key, DeviceProfile device, JsonObject settings)
    {
        settings["deviceId"] = device.Id;
        Assert.Null(WirelessSend.Plan(key, settings, device).Problem);
        return await WirelessSend.Send(key, settings, device, gear.Network, r => { gear.Heard.Enqueue($"{r.Method} {r.Url} {r.Body}"); return Task.FromResult((true, "200")); }, TestContext.Current.CancellationToken);
    }

    [Fact]
    public async Task Shure_receivers_take_names()
    {
        gear.Tcp["10.0.0.8:2202"] = _ => [];
        var s = WirelessSend.CreateShure();
        s[WirelessSend.Linked] = new JsonArray("Mary", "Sam}", "Christopher", "Four", "Five");
        s["channelIndex"] = 2;
        Assert.Equal("Sent 3 channel names to Rack A", await Send(WirelessSend.Shure, Receiver("ULXD4Q"), s));
        Assert.Equal("< SET 2 CHAN_NAME {Mary} >\r\n< SET 3 CHAN_NAME {Sam)} >\r\n< SET 4 CHAN_NAME {Christop} >\r\n", string.Concat(gear.Heard));
        // The ones that were given a channel go there, and the rest nowhere.
        s["channelAssignments"] = new JsonObject { ["Five"] = 1, ["Four"] = 9 };
        Assert.Equal([(1, "Five")], WirelessSend.Names(s, 4));
        s.Remove(WirelessSend.Linked);
        (s["channelName"], s["channelNameSource"]) = ("Vocals — Christopher Jones", "people");
        Assert.Equal([(2, "CHRSTPHR")], WirelessSend.Names(s, 4));
        gear.Heard.Clear();
        (s["commandKind"], s["rawCommand"]) = ("rawCommand", "SET 1 AUDIO_MUTE ON");
        Assert.Equal("Sent to Rack A", await Send(WirelessSend.Shure, Receiver("ULXD4Q"), s));
        Assert.Equal("< SET 1 AUDIO_MUTE ON >\r\n", string.Concat(gear.Heard));
    }

    [Fact]
    public async Task Sennheiser_receivers_take_names_mutes_gains_and_requests()
    {
        var device = Receiver("EW-DX EM 2");
        var s = WirelessSend.CreateSennheiser();
        s["channelName"] = "Pastor";
        await Send(WirelessSend.Sennheiser, device, s);
        (s["commandKind"], s["muteEnabled"], s["channelIndex"]) = ("setMute", true, 2);
        await Send(WirelessSend.Sennheiser, device, s);
        (s["commandKind"], s["gainDb"]) = ("setGain", 10.0);
        await Send(WirelessSend.Sennheiser, device, s);
        (s["commandKind"], s["method"], s["path"], s["jsonBody"]) = ("advanced", "PUT", "api/x", "{}");
        await Send(WirelessSend.Sennheiser, device, s);
        Assert.Equal(["""{"rx1":{"name":"Pastor"}}""", """{"rx2":{"mute":true}}""", """{"rx2":{"gain":9}}""", "PUT http://10.0.0.8:45/api/x {}"], gear.Heard);
        s["commandKind"] = "setRfMute";
        Assert.Equal("Rack A doesn’t support this command.", WirelessSend.Plan(WirelessSend.Sennheiser, s, device).Problem);
        Assert.Equal("Select a Shure device.", WirelessSend.Plan(WirelessSend.Shure, WirelessSend.CreateShure(), null).Problem);
    }

    [Fact]
    public void Destinations_get_what_is_linked_and_what_their_texts_name()
    {
        string label = bench.Add("source.staticLabel", ("mode", "labelList"), ("label", "Mary\nSam")), shure = bench.Add(WirelessSend.Shure);
        bench.Link(label, shure);
        _ = bench.Runtime.RunAction(shure);
        Assert.Equal("Mary|Sam", Texts(Last[WirelessSend.Linked]));
        // Only for the send: the board doesn't keep it.
        Assert.False(bench.Settings(shure).ContainsKey(WirelessSend.Linked));
    }

    // Vista

    [Fact]
    public async Task Vista_buttons_come_back_up_and_the_fader_follows_the_trigger()
    {
        var desk = DeviceProfile.Create(DeviceProfile.Vista, "Lights", "10.0.0.7");
        var s = VistaCommand.Create();
        Assert.Equal("Choose a Vista console first.", VistaCommand.Plan(s, null).Problem);
        s["selectedDeviceID"] = desk.Id;
        await VistaCommand.Send(s, desk, gear.Network, TestContext.Current.CancellationToken);
        (s["commandKind"], s["payload"]) = ("gmFader", 0.25);
        desk.Json["vistaConsoleTarget"] = "ex2";
        await VistaCommand.Send(s, desk, gear.Network, TestContext.Current.CancellationToken);
        Assert.Equal(["/V3/console/EX/1/spbPlay True", "/V3/console/EX/1/spbPlay False", "/V3/console/EX/2/gmFader 0.25"],
            gear.Heard.Select(h => OscMessage.Parse(Encoding.Latin1.GetBytes(h)).Single()).Select(m => $"{m.Address} {m.Arguments[0]}"));
    }

    [Fact]
    public void Vista_cue_lists_quote_what_needs_it()
    {
        var s = VistaCommand.Create();
        Assert.Equal("Cuelist ID,Cuelist Label,ID,Label,Notes,Timecode\n900,Sunday,1,Welcome,Generated by Relay,\n900,Sunday,2,\"Message, \"\"One\"\"\",Key: G,", VistaCommand.Csv(s, [new("Welcome"), new("Message, \"One\"", "Key: G")], "Sunday"));
        Assert.Equal("Vista-Sunday - 12-27.csv", VistaCommand.FileName(s, "Sunday - 12/27"));
    }

    // What a node keeps

    [Fact]
    public void A_copied_console_node_has_its_own_actions_and_a_deleted_one_leaves_nothing()
    {
        string go = bench.Add("moduleGroup.manualTrigger"), console = bench.Add(ConsoleNode.Key, ("assignmentsTriggerNodeId", go));
        bench.Link(go, console);
        bench.Session.EditBoard("x", g =>
        {
            g.SetPart(ConsoleNode.Devices, console, "D1");
            g.SetPart(ConsoleNode.Qu, console, new JsonArray(QuMidi.Create()));
        });
        IReadOnlyList<string> made = [];
        bench.Session.EditBoard("Copy", g => made = g.Copy(g, [go, console], 40, 40));
        var board = bench.Session.Board!;
        string copy = made.Single(id => board.Nodes[id].Kind.Key == ConsoleNode.Key), trigger = made.Single(id => id != copy);
        Assert.Equal(("D1", trigger), (ConsoleNode.Device(board, board.Nodes[copy], null), board.Settings(board.Nodes[copy]).Str("assignmentsTriggerNodeId")));
        Assert.NotEqual(ConsoleNode.List(board, ConsoleNode.Qu, console)[0].Str("id"), ConsoleNode.List(board, ConsoleNode.Qu, copy)[0].Str("id"));
        bench.Session.EditBoard("Delete", g => g.Remove([copy]));
        Assert.DoesNotContain(copy, bench.Session.Board!.Json.ToJsonString());
        Assert.Contains(console, bench.Session.Board!.Json.ToJsonString());
    }
}
