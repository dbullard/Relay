using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>Nodes that send to consoles, receivers and lights, and the settings of that gear.</summary>
public sealed partial class WindowTests
{
    [AvaloniaFact]
    public async Task A_console_takes_actions_names_and_a_plan()
    {
        OpenAutomation();
        SendingTests.GivePlan(Session.Tab!);
        var x32 = AddDevice(DeviceProfile.Console, "FOH", "10.0.0.9");
        (x32.ModelId, x32.Endpoint) = ("Behringer_X32", new("10.0.0.9", 10023));
        Saved.Put("devices", x32);
        string go = AddNode("moduleGroup.manualTrigger", 200, 200), people = AddNode(People.Node, 200, 500), plan = AddNode(People.Plan, 200, 1000), console = AddNode(ConsoleNode.Key, 900, 200);
        foreach (string from in new[] { go, people, plan }) Link(from, console);
        Board.Fit();
        Settle();
        Snapshot("automation-console-new");
        Choose("Console", "FOH");
        Assert.True(ShowsPart("No actions yet."));
        Click(WithText("Add Action"));
        Settle();
        Choose("Action", "Mute");
        Snapshot("automation-console-actions");
        var action = Assert.Single(ConsoleNode.List(Graph, ConsoleNode.Standard, console));
        Assert.Equal("mute", action.Str("kind"));
        Assert.Empty(gear.Heard);
        Click(WithText("Test 1 Action"));
        await Until(() => gear.Heard.Any(h => h.StartsWith("/ch/01/mix/on")));

        Click(WithText("Assignments 3"));
        Settle();
        Assert.True(ShowsPart("Mary Jones"));
        Click(WithText("Auto"));
        Settle();
        Snapshot("automation-console-names");
        Assert.Equal(3, Saved.Device(x32.Id)!.Json.Obj("consoleChannelAssignments")!.Count);
        Click(Find<Button>("Test assignments"));
        await Until(() => gear.Heard.Count(h => h.Contains("/config/name")) == 3);

        Click(WithText("Snapshots 3"));
        Settle();
        Assert.True(ShowsPart("Amazing Grace"));
        Type("Name of snapshot 2", "Offering");
        Click(WithText("Settings"));
        Click(Named("Append key"));
        await Until(() => Find<TextBox>("Name of snapshot 2").Text == "Offering - G");
        Snapshot("automation-console-snapshots");
        Click(Find<Button>("Test snapshots"));
        await Until(() => gear.Heard.Count(h => h.StartsWith("/add")) == 3);
        Assert.Single(gear.Heard, h => h.StartsWith("/add") && h.Contains("Offering - G"));
        Click(WithText("Reset from Rundown"));
        Settle();
        Assert.Equal("Amazing Grace - G", Find<TextBox>("Name of snapshot 2").Text);
    }

    [AvaloniaFact]
    public async Task Qu_and_Digico_consoles_have_their_own_actions()
    {
        OpenAutomation();
        var qu = AddDevice(DeviceProfile.Console, "Qu", "10.0.0.10");
        (qu.ModelId, qu.Endpoint) = ("AH_Qu", new("10.0.0.10", 51325));
        Saved.Put("devices", qu);
        var digico = AddDevice(DeviceProfile.Console, "Digico", "10.0.0.11");
        (digico.ModelId, digico.Endpoint) = ("DiGiCo", new("10.0.0.11", 9000));
        Saved.Put("devices", digico);
        gear.Tcp["10.0.0.10:51325"] = _ => [];
        string node = AddNode(ConsoleNode.Key, 300, 200);
        Board.Fit();
        Settle();
        Choose("Console", "Qu");
        Click(WithText("Add Action"));
        Settle();
        Snapshot("automation-console-qu");
        Click(WithText("Test 1 Action"));
        await Until(() => gear.Heard.Count == 1);
        Choose("Console", "Digico");
        Click(WithText("Add Action"));
        Settle();
        Click(WithText("Add"));
        Settle();
        Snapshot("automation-console-digico");
        Assert.Equal((1, 1), (ConsoleNode.List(Graph, ConsoleNode.Digico, node).Count, ConsoleNode.List(Graph, ConsoleNode.DigicoMidi, node).Count));
        // The Qu's action waits for it.
        Assert.Single(ConsoleNode.List(Graph, ConsoleNode.Qu, node));
    }

    [AvaloniaFact]
    public void Receivers_people_and_lights_have_the_Macs_settings()
    {
        OpenAutomation();
        SendingTests.GivePlan(Session.Tab!);
        AddRack();
        var desk = AddDevice(DeviceProfile.Vista, "Vista 3", "10.0.0.7");
        string people = AddNode(People.Node, 100, 200), plan = AddNode(People.Plan, 100, 800), shure = AddNode(WirelessSend.Shure, 700, 200), sennheiser = AddNode(WirelessSend.Sennheiser, 1300, 200),
            vista = AddNode(VistaCommand.Key, 1900, 200, ("selectedDeviceID", desk.Id)), all = AddNode("action.sendAllConsoles", 1300, 900);
        Link(people, shure);
        Board.Fit();
        Settle();
        Choose("Device", "Rack A");
        Assert.NotNull(Graph.Settings(Graph.Nodes[shure]).Str("deviceId"));
        Settle();
        Snapshot("automation-senders");
        foreach (var (id, name) in new[] { (people, "people"), (plan, "plan"), (shure, "shure"), (sennheiser, "sennheiser"), (vista, "vista"), (all, "all-consoles") })
        {
            Session.EditBoard("Leave One", g => g.Remove(new[] { people, plan, shure, sennheiser, vista, all }.Where(other => other != id && !(id == shure && other == people))));
            Settle();
            Board.Fit();
            Settle();
            Snapshot($"automation-{name}");
            Session.Undo();
        }
        Assert.True(ShowsPart("Mary Jones"));
        Assert.True(ShowsPart("Amazing Grace"));
        Assert.Empty(gear.Heard);
    }

    [AvaloniaFact]
    public async Task Settings_has_what_each_console_needs()
    {
        window.New(1920, 1080);
        window.OpenSettings("External Devices");
        await Until(() => ShowsPart("No Devices Yet."));
        Click(ScrolledTo(WithText("Add Device")));
        Type("Name", "FOH");
        Choose("Device Type", "Audio Console");
        Choose("Model", "Allen & Heath dLive · Preview");
        Type("Host / IP Address", "10.0.0.9");
        Click(Find<ToggleButton>("Use TLS"));
        Settle();
        Choose("Connection Target", "Surface");
        Type("TLS Password", "secret");
        Choose("MIDI Channel", "3");
        Snapshot("settings-dlive");
        Click(ScrolledTo(WithText("Save")));
        Settle();
        var saved = Assert.Single(Saved.Devices);
        Assert.Equal(("AH_dLive", 51329, "dlive_surface", true, 2), (saved.ModelId, saved.Endpoint.Port, saved.Json.Str("consoleSubmodelIdentifier"), saved.Json.Bool("consoleUseTLS"), saved.Json.Int("consoleBaseMidiChannel")));
        Assert.Equal("secret", Saved.Secret(saved.Id));
        Assert.DoesNotContain("secret", saved.Json.ToJsonString());

        Click(ScrolledTo(WithText("Add Device")));
        Type("Name", "S6L");
        Choose("Device Type", "Audio Console");
        Choose("Model", "Avid VENUE S6L · Preview");
        Type("Mute address", "/ch/{channel}/mute");
        Choose("Transport", "UDP (ECx network only)");
        Type("Host / IP Address", "10.0.0.12");
        Snapshot("settings-venue");
        Click(ScrolledTo(WithText("Save")));
        Settle();
        Assert.Equal("/ch/{channel}/mute", Saved.Devices.Single(d => d.Name == "S6L").Json.Str("venueMuteAddressTemplate"));

        Click(ScrolledTo(WithText("Add Device")));
        Type("Name", "CL5");
        Choose("Device Type", "Audio Console");
        Choose("Model", "Yamaha CL/QL · Preview");
        Click(ScrolledTo(WithText("Add Mapping")));
        Type("Scene 1", "4.00");
        Type("Program 1", "7");
        Type("Host / IP Address", "10.0.0.13");
        Snapshot("settings-yamaha");
        Click(ScrolledTo(WithText("Save")));
        Settle();
        var mapping = Saved.Devices.Single(d => d.Name == "CL5").Json.Arr("yamahaProgramChangeMappings")!.Single() as JsonObject;
        Assert.Equal((7, "4.00"), (mapping!.Int("program"), mapping!.Str("sceneNumber")));

        Click(ScrolledTo(WithText("Add Device")));
        Type("Name", "Monitors");
        Choose("Device Type", "Audio Console");
        Choose("Model", "Behringer X32");
        Choose("Send the rundown as", "Snippets");
        Type("Keep snapshots already on the console", "4");
        Type("Host / IP Address", "10.0.0.14");
        Snapshot("settings-x32");
        Click(ScrolledTo(WithText("Save")));
        Settle();
        var x32 = Saved.Devices.Single(d => d.Name == "Monitors");
        Assert.Equal((4, true, "snippets"), (x32.Json.Int("consoleExistingSnapshotCount"), x32.Json.Bool("consoleExistingSnapshots"), Saved.Settings("x32ShowSendMode")?.Str(x32.Id)));
        Snapshot("settings-consoles");
        Assert.True(ShowsPart("Ready to send"));
        Assert.DoesNotContain(gear.Heard, h => h.StartsWith("/add") || h.StartsWith("/load"));
    }

    [AvaloniaFact]
    public async Task Companion_is_set_up_pressed_and_read()
    {
        const string at = "10.0.0.6:8000/api/";
        gear.Web[at + "connections"] = """[{"id":"1","label":"atem","enabled":true,"status":{"category":"good"}}]""";
        gear.Web[at + "variable/atem/pgm1_input/value"] = "3";
        gear.Web[at + "location/1/0/3/press"] = "ok";
        gear.Web[at + "custom-variable/camera/value?value=Camera%203"] = "ok";
        OpenAutomation();
        window.OpenSettings("Companion");
        await Until(() => ShowsPart("turn on HTTP API"));
        Click(WithText("Add Companion"));
        Type("Address", "http://10.0.0.6:8000/tablet");
        Type("Companion variable", "$(atem:pgm1_input)");
        Click(WithText("Add Value"));
        await Until(() => Shows("3"));
        Snapshot("settings-companion-edit");
        Click(ScrolledTo(WithText("Save")));
        await Until(() => ShowsPart("Connected"));
        await Until(() => ShowsPart("1 device"));
        Snapshot("settings-companion");
        var profile = Assert.Single(Saved.Companions);
        Assert.Equal("10.0.0.6:8000", profile.Endpoint.ToString());
        Assert.DoesNotContain(gear.Asked, a => a.Method == "POST");
        Click(WithText("Done"));

        string go = AddNode("moduleGroup.manualTrigger", 200, 300), press = AddNode(CompanionAction.Key, 700, 300);
        Link(go, press);
        Board.Fit();
        Settle();
        Assert.True(ShowsPart("Enter the button's position"));
        Fill("Page/row/column", "1/0/3");
        Snapshot("automation-companion");
        await Until(() => window.Modules.Values.Store.Text("companion_atem_pgm1_input") == "3");
        string set = AddNode(CompanionAction.Key, 1200, 300, ("kind", "setVariable"), ("variableName", "camera"), ("variableValue", "Camera #{companion_atem_pgm1_input}"));
        Link(go, set);
        Session.SetLive(true);
        AutomationSandbox.Shared.SetOn(true);
        await Automations.Runtime.Fire(go);
        Assert.Equal(("Sandbox: Press 1/0/3", "Sandbox: Set camera to “Camera 3”"), (Status(press)!.Value.Detail, Status(set)!.Value.Detail));
        Assert.DoesNotContain(gear.Asked, a => a.Method == "POST");
        AutomationSandbox.Shared.SetOn(false);
        await Task.Delay(300);
        await Automations.Runtime.Fire(go);
        await Until(() => Status(press)?.Run == NodeRun.Sent && Status(set)?.Run == NodeRun.Sent);
        Assert.Equal("Pressed 1/0/3 on Companion", Status(press)!.Value.Detail);
        Assert.Equal(2, gear.Asked.Count(a => a.Method == "POST"));

        // A Button tile's command, which uses the same queue.
        Assert.Null(await Automations.Runtime.RunButton(new() { ["type"] = "companion", ["companion"] = new JsonObject { ["kind"] = "press", ["button"] = "1/0/3" } }, false));
        Assert.Equal(3, gear.Asked.Count(a => a.Method == "POST"));

        // A device it controls stops, and one automation can't send.
        Assert.False(ShowsPart(" offline"));
        gear.Web[at + "connections"] = """[{"id":"1","label":"atem","enabled":true,"status":{"category":"error","level":"Disconnected","message":"No route to host"}},{"id":"2","label":"x32","enabled":true,"status":{"category":"good","level":"ok"}}]""";
        gear.Now += TimeSpan.FromSeconds(6);
        Session.SetLive(false);
        await Until(() => Shows("1 offline"));
        await Automations.Runtime.RunAction(AddNode("action.httpRequest", 1700, 300));
        await Until(() => Shows("1 offline · 1 failed"));
        Click(Named("Connections: 1 offline · 1 failed"));
        await Until(() => ShowsPart("Companion device · Offline · No route to host · since") && Shows("Enter a URL before sending."));
        Snapshot("connection-health");
        Click(WithText("Clear"));
        await Until(() => Shows("1 offline"));
        Click(Named("Connections: 1 offline"));
        window.OpenSettings("Companion");
        const string row = "10.0.0.6:8000 · 2 devices · Reading 1 value";
        await Until(() => Shows(row) && ShowsPart("Connected · "));
        Click(WithText(row));
        ScrolledTo(Named("Show problems with atem"));
        Snapshot("settings-companion-devices");
        Click(Named("Show problems with atem"));
        Click(ScrolledTo(WithText("Save")));
        await Until(() => !Shows("1 offline"));
        Assert.Equal(["1"], Saved.Companions.Single().IgnoredDevices);
    }

    [AvaloniaFact]
    public async Task Smart_lights_are_paired_chosen_and_switched()
    {
        SmartLightTests.SetUp(gear);
        gear.Web[$"{SmartLightTests.Host}/api"] = """[{"error":{"type":101}}]""";
        OpenAutomation();
        window.OpenSettings("Smart Lights");
        await Until(() => ShowsPart("No Smart Light connections yet"));
        Click(WithText("Add Connection"));
        Type("Bridge IP or Host", SmartLightTests.Host);
        Click(WithText("Pair Hue Bridge"));
        await Until(() => ShowsPart("Press the bridge link button and try again"));
        gear.Web[$"{SmartLightTests.Host}/api"] = """[{"success":{"username":"new-key"}}]""";
        Click(WithText("Pair Hue Bridge"));
        await Until(() => ShowsPart("paired successfully"));
        Assert.Empty(Saved.Lights);
        Click(WithText("Validate"));
        await Until(() => ShowsPart("validated successfully"));
        Click(WithText("2 devices · 2 scenes"));
        Settle();
        Snapshot("settings-lights-edit");
        Click(ScrolledTo(WithText("Save")));
        Settle();
        Snapshot("settings-lights");
        var profile = Assert.Single(Saved.Lights);
        Assert.Equal(("new-key", SmartLightTests.BridgeId, 2), (Saved.Secret(profile.SecretId), profile.Bridge, profile.Lights.Count));
        Assert.DoesNotContain(gear.Asked, a => a.Method == "PUT");
        Click(WithText("Done"));

        string go = AddNode("moduleGroup.manualTrigger", 200, 300), light = AddNode(LightAction.Key, 700, 300);
        Link(go, light);
        Board.Fit();
        Settle();
        Choose("Connection", "New Smart Light");
        Click(WithText("Pulpit"));
        Settle();
        JsonObject Set() => Graph.Settings(Graph.Nodes[light]);
        Assert.Equal(["l1"], LightAction.LightsOf(Set()));
        Click(WithText("Lamp Plug"));
        Settle();
        Assert.True(ShowsPart("Action options are limited"));
        Snapshot("automation-lights-several");
        Click(WithText("Lamp Plug"));
        Settle();
        Choose("Action", "Set Brightness");
        Snapshot("automation-lights-level");
        Click(WithText("Worship"));
        Settle();
        Assert.Equal(("activateScene", "s2", "Worship"), (Set().Obj("action")!.Str("kind"), Set().Obj("action")!.Str("sceneID"), Set().Str("sceneName")));
        Click(WithText("Advanced"));
        Settle();
        Snapshot("automation-lights-scene");
        Session.SetLive(true);
        AutomationSandbox.Shared.SetOn(true);
        await Automations.Runtime.Fire(go);
        Assert.Equal("Sandbox: Activate Scene Worship (1 light)", Status(light)!.Value.Detail);
        Assert.DoesNotContain(gear.Asked, a => a.Method == "PUT");
        AutomationSandbox.Shared.SetOn(false);
        await Task.Delay(300);
        await Automations.Runtime.Fire(go);
        await Until(() => Status(light)?.Run == NodeRun.Sent);
        Assert.Equal("New Smart Light scene activated.", Status(light)!.Value.Detail);
        Assert.EndsWith("resource/scene/s2", Assert.Single(gear.Asked, a => a.Method == "PUT").Url);
    }

    /// <summary>Lets time pass for the gear too, until something is so.</summary>
    private Task Passing(Func<bool> so) => Until(() =>
    {
        gear.Now += TimeSpan.FromSeconds(0.2);
        return so();
    });

    [AvaloniaFact]
    public async Task Klang_mixes_are_read_allowed_and_changed()
    {
        OpenAutomation();
        var fake = gear.AddKlang();
        var klang = AddDevice(DeviceProfile.Klang, "Monitors", "10.0.0.40");
        window.OpenSettings("External Devices");
        await Passing(() => ShowsPart("Connected ·"));
        Click(WithText("Monitors"));
        await Passing(() => ShowsPart("Out −3.0 dB") && !Shows("Not read yet") && !Shows("Reading…"));
        Assert.True(ShowsPart("Relay only reads from the processor"));
        Click(Find<Button>("Channels"));
        await Passing(() => Shows("KICK"));
        Assert.False(Shows("Talkback"));
        Snapshot("settings-klang-channels");
        Click(Find<Button>("Channels"));
        await Until(() => !Shows("KICK"));
        Click(ScrolledTo(Find<ToggleButton>("Let Relay Control This Processor")));
        await Until(() => Shows("Snapshot Recall"));
        Click(ScrolledTo(Find<ToggleButton>("Levels")));
        await Until(() => Saved.Settings("klangControl")!.Obj(klang.Id)!.Bool("allowsLevels") == true);
        Settle();
        Click(ScrolledTo(Find<ToggleButton>("Allow changes to mix 1, Drums")));
        await Until(() => window.Modules.Gear.KlangControl(klang).Mixes.Count == 1);
        Settle();
        Snapshot("settings-klang-control");
        Assert.Empty(fake.Told);
        Click(ScrolledTo(WithText("Cancel")));
        Click(WithText("Done"));

        string go = AddNode("moduleGroup.manualTrigger", 200, 300), mute = AddNode("action.klang", 700, 300, ("deviceId", klang.Id), ("kind", "mute")), nudge = AddNode("action.klang", 1200, 300, ("deviceId", klang.Id), ("kind", "nudgeMix"), ("mix", 2));
        Link(go, mute);
        Link(go, nudge);
        Board.Fit();
        await Passing(() => window.Modules.Gear.Klang.Running.Any(k => k.Mix(4)?.ReadAt is not null && k.Mix(1)?.ReadAt is not null));
        await Until(() => Find<ComboBox>("Input").Items.Contains("5 · Vox"));
        Choose("Input", "5 · Vox");
        Choose("Action", "Toggle");
        Choose("Direction", "Lower");
        Type("Amount", "1.5");
        Settle();
        JsonObject Set(string id) => Graph.Settings(Graph.Nodes[id]);
        Assert.Equal((5, "Vox", "toggle", -1.5), (Set(mute).Int("input"), Set(mute).Str("channelName"), Set(mute).Str("muteMode"), Set(nudge).Num("nudgeDB")));
        Assert.True(ShowsPart("Relay isn’t allowed to change mix 2 on Monitors."));
        Snapshot("automation-klang");

        Session.SetLive(true);
        AutomationSandbox.Shared.SetOn(true);
        await Automations.Runtime.Fire(go);
        Assert.Equal("Sandbox: Toggle, mix 1, input 5", Status(mute)!.Value.Detail);
        Assert.Empty(fake.Told);
        AutomationSandbox.Shared.SetOn(false);
        await Task.Delay(300);
        await Automations.Runtime.Fire(go);
        await Until(() => Status(mute)?.Run == NodeRun.Sent && Status(nudge)?.Run == NodeRun.Failed);
        Assert.Equal("Muted 5 Vox in Drums", Status(mute)!.Value.Detail);
        Assert.True(fake.Inputs[(1, 5)].Muted);
        Assert.Single(fake.Told);
        await Passing(() => window.Modules.Gear.KlangLog(klang) is [{ Status: KlangChangeStatus.Confirmed, Source: "Automation" }]);

        // The values other parts of Relay can use.
        window.Modules.Values.Update();
        var values = window.Modules.Values.Store;
        Assert.Equal(("yes", "Drums", "2", "Vox"), (values.Text("klang_monitors_connected") is "true" or "yes" or "Yes" ? "yes" : values.Text("klang_monitors_connected"), values.Text("klang_monitors_mix_1_name"),
            values.Text("klang_monitors_mix_1_muted_count"), values.Text("klang_monitors_input_5_name")));
        Assert.NotNull(values.Text("integration_monitors_online"));
        Assert.Equal("-5", values.Text("klang_monitors_mix_1_input_5_gain_db"));

        window.OpenSettings("External Devices");
        Settle();
        Click(WithText("Monitors"));
        await Until(() => Shows("Changes Relay Sent (1)"));
        Click(ScrolledTo(Find<Button>("Changes Relay Sent (1)")));
        await Until(() => Shows("Muted 5 Vox in Drums"));
        ScrolledTo(WithText("Clear Changes"));
        Snapshot("settings-klang-changes");
        Click(WithText("Clear Changes"));
        await Until(() => !ShowsPart("Changes Relay Sent"));
    }
}
