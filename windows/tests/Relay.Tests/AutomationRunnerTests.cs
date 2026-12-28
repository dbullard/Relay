using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Automation;
using Xunit;

namespace Relay.Tests;

/// <summary>One dashboard open on two computers: only one of them sends.</summary>
public class AutomationRunnerTests
{
    private static readonly OscMessage Go = new("/go", []);

    /// <summary>An OSC trigger that sends OSC.</summary>
    private static (DashboardFile File, string Trigger, string Send) Board()
    {
        var bench = new AutomationBench();
        string trigger = bench.Add("moduleGroup.oscReceive", ("addressFilter", "/go")), send = bench.Osc("/sent");
        bench.Link(trigger, send);
        return (bench.Session.File!, trigger, send);
    }

    private static async Task<(TestComputer Mac, TestComputer Pc, string Send)> Open(TestNetwork network)
    {
        var (mac, pc) = (new TestComputer(network, "Booth Mac"), new TestComputer(network, "Stage PC"));
        await SharingPeerTests.LinkUp(mac, pc);
        var (file, _, send) = Board();
        mac.Automate(file);
        await SharingPeerTests.Until(() => mac.Runner.State == RunnerState.RunsHere, "the first one runs them");
        // Two that start within the same millisecond are told apart by their ids.
        await SharingPeerTests.Until(() => pc.Link.AutomationPeers.Any(p => p.Ad.Claim is not null), "the second one hears it");
        pc.Automate(file);
        await SharingPeerTests.Until(() => pc.Runner.State == RunnerState.HeldBy && mac.Runner.AlsoOpenOn.Count == 1, "the second one holds");
        return (mac, pc, send);
    }

    private static string Sent(TestComputer computer) => string.Join(' ', computer.Gear.Sent);

    [AvaloniaFact]
    public async Task Whoever_ran_them_first_sends_and_the_other_passes_on_what_it_hears()
    {
        var (mac, pc, send) = await Open(new TestNetwork());
        using (mac)
        using (pc)
        {
            Assert.Equal(("Booth Mac", "Booth Mac sends instead", "Stage PC"), (pc.Runner.Runner!.Name, pc.Runner.HoldReason, mac.Runner.AlsoOpenOn.Single()));
            _ = pc.Runtime.Osc(Go, 8000, true);
            await SharingPeerTests.Until(() => mac.Gear.Sent.Count == 1, "passed on");
            Assert.Equal(("", "Booth Mac sends instead"), (Sent(pc), pc.Runtime.Status(send)!.Detail));
            // The same message reached both. It's sent once.
            _ = mac.Runtime.Osc(Go, 8000, true);
            await Task.Delay(100);
            Assert.Single(mac.Gear.Sent);
            Assert.Null(pc.Runner.TriggerProblem);

            // A press here is meant to send from here.
            _ = pc.Runtime.RunAction(send);
            Assert.Single(pc.Gear.Sent);

            pc.Sandbox.SetOn(true);
            await Task.Delay(1100);
            _ = pc.Runtime.Osc(Go, 8000, true);
            await Task.Delay(100);
            Assert.Single(mac.Gear.Sent);
        }
    }

    [AvaloniaFact]
    public async Task They_can_be_moved_and_move_by_themselves_when_the_other_computer_goes()
    {
        var (mac, pc, _) = await Open(new TestNetwork());
        using (mac)
        using (pc)
        {
            pc.Runner.RunHere();
            await SharingPeerTests.Until(() => mac.Runner.State == RunnerState.HeldBy, "moved to the PC");
            Assert.Equal(RunnerState.RunsHere, pc.Runner.State);
            mac.Runner.RunHere();
            await SharingPeerTests.Until(() => pc.Runner.State == RunnerState.HeldBy, "and back");
            mac.Link.SetOn(false);
            await SharingPeerTests.Until(() => pc.Runner.State == RunnerState.RunsHere, "takes over");
            Assert.Equal(RunnerState.RunsHere, mac.Runner.State);

            mac.Link.SetOn(true);
            await SharingPeerTests.Until(() => mac.Runner.State != pc.Runner.State && RunnerState.Looking is var l && mac.Runner.State != l, "one again");
            // Another dashboard is nobody else's.
            var held = mac.Runner.State == RunnerState.HeldBy ? mac : pc;
            held.Automate(Board().File);
            await SharingPeerTests.Until(() => mac.Runner.State == RunnerState.RunsHere && pc.Runner.State == RunnerState.RunsHere, "both run their own");
        }
    }

    [AvaloniaFact]
    public async Task Two_versions_are_noticed_and_can_be_made_separate()
    {
        var (mac, pc, send) = await Open(new TestNetwork());
        using (mac)
        using (pc)
        {
            await Task.Delay(1000);
            Assert.Empty(pc.Runner.DifferentOn);
            // Another place or setting isn't another version.
            pc.Session.EditBoard("x", g => g.SettingsToEdit(g.Nodes[send])["address"] = "/other");
            await Task.Delay(1000);
            Assert.Empty(pc.Runner.DifferentOn);
            pc.Session.EditBoard("x", g => g.Add("utility.toggle", 0, 0));
            await SharingPeerTests.Until(() => pc.Runner.DifferentOn.SequenceEqual(["Booth Mac"]) && mac.Runner.DifferentOn.SequenceEqual(["Stage PC"]), "noticed");
            Assert.Equal((RunnerState.HeldBy, RunnerState.RunsHere), (pc.Runner.State, mac.Runner.State));
            pc.Runner.MakeSeparate();
            await SharingPeerTests.Until(() => pc.Runner.State == RunnerState.RunsHere && mac.Runner.AlsoOpenOn.Count == 0, "separate");
            Assert.Empty(pc.Runner.DifferentOn);
            Assert.Empty(mac.Runner.DifferentOn);
        }
    }

    [AvaloniaFact]
    public async Task Hold_works_from_either_computer()
    {
        var (mac, pc, _) = await Open(new TestNetwork());
        using (mac)
        using (pc)
        {
            pc.Runtime.SetHeld(true);
            await SharingPeerTests.Until(() => mac.Runtime.IsHeld, "held on the one that sends");
            await Task.Delay(200);
            Assert.True(pc.Runtime.IsHeld);
            Assert.Null(pc.Runner.HoldProblem);
            mac.Runtime.SetHeld(false);
            await SharingPeerTests.Until(() => !pc.Runtime.IsHeld, "resumed on both");

            // One that can't be told says so, and the hold isn't shown as if it worked.
            mac.Link.HoldAsked = (_, _) => false;
            pc.Runtime.SetHeld(true);
            await SharingPeerTests.Until(() => pc.Runner.HoldProblem is not null, "problem");
            Assert.False(pc.Runtime.IsHeld);
            Assert.Equal("Booth Mac Isn’t Held", pc.Runner.HoldProblem!.Title);
            pc.Runner.HoldHere();
            Assert.True(pc.Runtime.IsHeld && pc.Runner.State == RunnerState.RunsHere);
            await SharingPeerTests.Until(() => mac.Runner.State == RunnerState.HeldBy && mac.Runtime.IsHeld, "both held");
        }
    }

    [AvaloniaFact]
    public async Task A_dashboard_just_opened_waits_to_hear_from_linked_computers()
    {
        var network = new TestNetwork();
        using var pc = new TestComputer(network, "Stage PC");
        var (file, _, _) = Board();
        pc.Automate(file);
        Assert.Equal(RunnerState.RunsHere, pc.Runner.State);

        pc.Store.SetSecret("AWAY", new byte[32]);
        pc.Store.Save(new("AWAY", "Booth Mac", "mac", false, DateTimeOffset.UtcNow));
        pc.Link.SetOn(false);
        pc.Session.Close();
        pc.Link.SetOn(true);
        pc.Automate(file);
        Assert.Equal((RunnerState.Looking, "Finding linked computers"), (pc.Runner.State, pc.Runner.HoldReason));
        _ = pc.Runtime.Osc(Go, 8000, true);
        Assert.Empty(pc.Gear.Sent);
        await SharingPeerTests.Until(() => pc.Runner.State == RunnerState.RunsHere, "nobody answered");
    }

    [AvaloniaFact]
    public async Task A_button_on_a_shared_tab_starts_the_automation_where_the_tab_comes_from()
    {
        var network = new TestNetwork();
        using var mac = new TestComputer(network, "Booth Mac");
        using var pc = new TestComputer(network, "Stage PC");
        await SharingPeerTests.LinkUp(mac, pc);
        var bench = new AutomationBench();
        bench.Session.AddTile();
        bench.Session.AddModule(ModuleModel.CreateButton());
        string module = bench.Session.SelectedTile!.Modules.Single().Id;
        bench.Link(module, bench.Osc("/pressed"));
        mac.Automate(bench.Session.File!);
        pc.Automate(new AutomationBench().Session.File!);
        mac.Sharing.Share(0);
        await SharingPeerTests.Until(() => pc.Link.SharedBy(mac.Id).Count == 1, "listed");
        Assert.Equal(FetchProblem.None, await pc.Sharing.Open(pc.Link.SharedBy(mac.Id)[0]));

        var button = new ButtonGroup(pc.Session.File!.Tabs.First(t => t.RunsElsewhere).Tiles.Single().Modules.Single()).Buttons.Single();
        await SharingPeerTests.Until(() => pc.Link.IsAutomated(mac.Id, SharedTab.Group(pc.Shared!)!, button.Id) == true, "says which buttons do something");
        Assert.Null(await pc.Runner.PressOnHost(module, button, 1)!);
        await SharingPeerTests.Until(() => mac.Gear.Sent.Count == 1, "pressed there");
        Assert.Empty(pc.Gear.Sent);
        Assert.Null(mac.Runner.PressOnHost(module, button, 1));

        mac.Link.SetOn(false);
        await SharingPeerTests.Until(() => pc.Link.Nearby.Count == 0, "gone");
        Assert.Equal("Booth Mac isn’t on the network. This button’s automation runs there, so it didn’t run.", await pc.Runner.PressOnHost(module, button, 1)!);
    }

    [Fact]
    public void Claims_are_written_and_ranked_like_the_macs()
    {
        var claim = new RunnerClaim(2, 1766635200.125);
        Assert.Equal("2:1766635200.125", claim.ToString());
        Assert.Equal(claim, RunnerClaim.Parse("2:1766635200.125"));
        Assert.Equal(new(0, 1766635200), RunnerClaim.Parse("0:1766635200.0"));
        foreach (string? bad in new[] { null, "", "1", "x:1", "1:nan", "1:2:3" }) Assert.Null(RunnerClaim.Parse(bad));
        Assert.True(RunnerClaim.Outranks(new(1, 9), "B", new(0, 1), "A"));
        Assert.True(RunnerClaim.Outranks(new(0, 1), "B", new(0, 9), "A"));
        Assert.True(RunnerClaim.Outranks(new(0, 1), "A", new(0, 1), "B"));

        var ad = new AutomationAd("ID", claim, true, "abcd");
        Assert.Equal(["ad=ID", "af=abcd", "ac=2:1766635200.125", "ah=1"], ad.ToTexts());
        Assert.Equal(ad, AutomationAd.From(ad.ToTexts().Select(t => t.Split('=')).ToDictionary(t => t[0], t => t[1])));
        Assert.Equal(["ad=ID"], new AutomationAd("ID", null, true).ToTexts());
    }

    [Fact]
    public void A_dashboard_is_known_by_the_board_the_mac_would_make_of_it()
    {
        static JsonObject Graph(string id, bool linked) => new() { ["id"] = id, ["links"] = linked ? new JsonArray(new JsonObject()) : new JsonArray() };
        static string? Id(JsonObject? shared, params JsonObject[] tabs)
        {
            var session = new DashboardSession();
            session.New();
            var root = session.File!.Root;
            if (shared is not null) root["universalGraph"] = shared;
            root["tabs"] = new JsonArray([.. tabs]);
            return AutomationRunner.IdOf(session.File);
        }
        static JsonObject Tab(string? mode, JsonObject? graph = null, bool joined = false)
        {
            var tab = new JsonObject { ["id"] = Json.NewId(), ["name"] = "T", ["tiles"] = new JsonArray() };
            if (mode is not null) tab["automationMode"] = mode;
            if (graph is not null) tab["graph"] = graph;
            if (joined) (tab["syncGroupID"], tab["syncIsOwner"]) = ("G", false);
            return tab;
        }
        Assert.Equal("S", Id(Graph("s", true), Tab("universal")));
        Assert.Null(Id(Graph("s", false), Tab("universal")));
        Assert.Null(Id(null, Tab(null)));
        // Boards on tabs move into the shared one, which keeps its id, or takes the first tab's.
        Assert.Equal("S", Id(Graph("s", false), Tab("universal"), Tab("perTab", Graph("t", true))));
        Assert.Equal("A", Id(null, Tab(null, Graph("a", false)), Tab(null, Graph("b", true))));
        Assert.Null(Id(null, Tab("perTab", Graph("a", true), joined: true)));
    }
}
