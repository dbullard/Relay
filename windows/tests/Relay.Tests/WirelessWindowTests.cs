using System.Text;
using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless.XUnit;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>Wireless and mixer tiles and their settings, against pretend gear.</summary>
public sealed partial class WindowTests
{
    private DeviceProfile AddDevice(string kind, string name, string host, string? model = null)
    {
        var device = DeviceProfile.Create(kind, name, host, model);
        Saved.Put("devices", device);
        return device;
    }

    private DeviceProfile AddRack()
    {
        gear.AddShure();
        return AddDevice(DeviceProfile.Shure, "Rack A", "10.0.0.20", "AD4Q");
    }

    [AvaloniaFact]
    public async Task Shure_and_Sennheiser_tiles_show_one_channel()
    {
        window.New(1920, 1080);
        var rack = AddRack();
        gear.Udp["10.0.0.21:45"] = _ => ["""{"rx1":{"name":"Lead","frequency":550125},"mates":{"tx1":{"battery":{"gauge":15}}},"m":{"rx1":{"rsqi":80}}}"""u8.ToArray()];
        var other = AddDevice(DeviceProfile.Sennheiser, "Rack B", "10.0.0.21", "EW-DX EM 2");
        AddTile("Pastor", 40, 40, 420, 420, Module(ModuleModel.CreateShure(), "shureConfig", ("selectedChannel", new ChannelRef(rack.Id, 1).ToJson()), ("showIPPort", true)));
        AddTile("Vocal", 500, 40, 420, 420, Module(ModuleModel.CreateShure(), "shureConfig", ("selectedChannel", new ChannelRef(rack.Id, 4).ToJson())));
        AddTile("Lead", 960, 40, 420, 420, Module(ModuleModel.CreateSennheiser(), "sennheiserConfig", ("externalDeviceID", other.Id)));
        AddTile("None", 1420, 40, 420, 420, ModuleModel.CreateShure());
        DrawTiles();
        Assert.True(Shows("Live data paused — enter Live Mode to update."));
        Assert.True(Shows("No channel chosen."));
        // Showing the tiles went through Live Mode for a moment.
        gear.Heard.Clear();
        await Task.Delay(100);
        Settle();
        Assert.Empty(gear.Heard);

        Session.SetLive(true);
        await Until(() => Shows("554.125 MHz") && Shows("5:30") && Shows("Interference") && Shows("550.125 MHz") && Shows("LOW"));
        Assert.True(Shows("10.0.0.20:2202"));
        Snapshot("wireless");
        // The name stays once the receiver has said it.
        Session.SetLive(false);
        Settle();
        Assert.True(Shows("Pastor"));

        gear.Tcp.Clear();
        Session.SetLive(true);
        await Until(() => Shows("Offline"));
        Snapshot("wireless-offline");
    }

    [AvaloniaFact]
    public async Task The_overview_lists_every_channel_with_problems_first()
    {
        window.New(1920, 1080);
        AddRack();
        gear.Tcp["10.0.0.50:2202"] = _ => [Encoding.ASCII.GetBytes("< REP 0 MODEL {SBC220} >< REP 1 BATT_DETECTED YES >< REP 1 BATT_CHARGE 080 >< REP 2 BATT_DETECTED NO >")];
        var charger = ChargerProfile.Create();
        (charger["name"], charger["host"]) = ("Shelf", "10.0.0.50");
        (string, JsonNode)[] all = [("audioActivityMode", 2), ("showLastUpdatedTimestamp", true), ("alertsEnabled", true), ("chargers", new JsonArray(charger))];
        AddTile("List", 40, 40, 900, 460, Module(ModuleModel.CreateShureOverview(), "shureOverviewConfig", all));
        AddTile("Cards", 980, 40, 860, 460, Module(ModuleModel.CreateShureOverview(), "shureOverviewConfig", ("displayStyle", "cards")));
        Session.Tab!.Json["pcoServiceWindows"] = new JsonArray(new JsonObject
        {
            ["id"] = "1", ["label"] = "9:00 AM", ["startsAt"] = PcoText.ToSaved(gear.Now), ["endsAt"] = PcoText.ToSaved(gear.Now.AddMinutes(80)),
        });
        DrawTiles();
        Assert.True(Shows("Live data paused"));
        Assert.True(Shows("Paused"));

        Session.SetLive(true);
        await Until(() => Shows("Syncing") || Shows("On"));
        gear.Now += TimeSpan.FromSeconds(5);
        await Until(() => Shows("Critical") && Shows("Off") && Shows("Warning") && Shows("1 frequency conflict") && Shows("1 charging · 0 full") && Shows("1 to check"));
        Assert.True(ShowsPart("wireless alerts") && ShowsPart("Host: battery critical"));
        Snapshot("overview");

        void OpenChip(string words) => Click(Find<Button>(words));
        OpenChip("1 to check");
        await Until(() => ShowsPart("needs 50 min more"));
        Snapshot("overview-batteries");
    }

    [AvaloniaFact]
    public async Task The_overview_keeps_a_history()
    {
        window.New(1920, 1080);
        AddRack();
        AddTile("List", 40, 40, 900, 460, Module(ModuleModel.CreateShureOverview(), "shureOverviewConfig", ("alertsEnabled", true)));
        DrawTiles();
        Click(Find<Button>("Wireless history"));
        Assert.True(Shows("History is recorded while Live mode is on, for the last 12 hours.") && Shows("No readings yet"));
        Assert.False(WithText("Export CSV…").IsEffectivelyEnabled);
        Click(WithText("Done"));
        Assert.False(Shows("No readings yet"));

        Session.SetLive(true);
        await Until(() => Shows("Pastor") && Shows("82%"));
        for (int i = 0; i < 6; i++)
        {
            gear.Now += TimeSpan.FromSeconds(31);
            int seen = window.Modules.Gear.History.Version;
            await Until(() => window.Modules.Gear.History.Version > seen);
        }
        Click(Find<Button>("Wireless history"));
        Assert.True(ShowsPart("Readings every 30 seconds") && ShowsPart("82% · "));
        Snapshot("wireless-history");
        Click(WithText("Events"));
        await Until(() => Shows("Host: battery critical"));
        Snapshot("wireless-history-events");
        (string Name, string Text)? saved = null;
        window.Modules.SaveText = (_, name, text) => { saved = (name, text); return Task.CompletedTask; };
        Click(WithText("Export CSV…"));
        Assert.StartsWith("Wireless history 20", saved!.Value.Name);
        Assert.Contains("Critical alert,", saved.Value.Text);
        Assert.Contains("Reading,", saved.Value.Text);
    }

    [AvaloniaFact]
    public async Task A_channels_gain_changes_only_once_that_is_allowed()
    {
        window.New(1920, 1080);
        AddRack();
        AddTile("List", 40, 40, 900, 460, ModuleModel.CreateShureOverview());
        DrawTiles();
        Session.SetLive(true);
        await Until(() => Shows("Pastor") && Shows("82%"));
        gear.Now += TimeSpan.FromSeconds(5);
        await Until(() => Shows("On"));
        Click(Find<Button>("Pastor, On"));
        await Until(() => Shows("+12 dB") && Shows("Antenna A"));
        Assert.False(Find<Button>("Raise gain 1 dB").IsEffectivelyEnabled);
        Click(Find<ToggleButton>("Allow changes"));
        await Until(() => Find<Button>("Raise gain 1 dB").IsEffectivelyEnabled);
        Assert.DoesNotContain(gear.Heard, l => l.Contains("SET 1 AUDIO"));
        Click(Find<Button>("Raise gain 1 dB"));
        await Until(() => Shows("+13 dB"));
        Assert.Contains(gear.Heard, l => l.Contains("SET 1 AUDIO_GAIN 31"));
        Snapshot("overview-channel");
    }

    [AvaloniaFact]
    public async Task Console_meters_move_and_say_when_they_stop()
    {
        window.New(1920, 1080);
        gear.AddX32();
        gear.AddKlang();
        AddDevice(DeviceProfile.Console, "FOH", "10.0.0.30", "Behringer_X32");
        var klang = AddDevice(DeviceProfile.Klang, "Monitors", "10.0.0.40");
        var foh = Saved.Devices.First(d => d.Name == "FOH");
        ConsoleTile("Bridge", 40, 40, 900, 420, foh.Id);
        ConsoleTile("Rows", 980, 40, 420, 620, foh.Id);
        ConsoleTile("Mixes", 1440, 40, 420, 300, klang.Id);
        ConsoleTile("Gone", 1440, 380, 420, 300, Json.NewId());
        DrawTiles();
        await Until(() => Shows("FOH") && Shows("Monitors") && Shows("Console removed") && window.Modules.Gear.Consoles.Running.Any(c => c.Frame is not null && c.Names.Count == 4));
        gear.Now += TimeSpan.FromSeconds(9);
        await Until(() => window.Modules.Gear.Consoles.Running.First().Frame!.Dynamics?[1].Compressor is not null && !Shows("Connecting to FOH…"));
        await Task.Delay(200);
        Snapshot("console-meters");
        gear.Now += TimeSpan.FromSeconds(3);
        await Until(() => ShowsPart("Meters stopped. Check FOH"));

        void ConsoleTile(string name, double x, double y, double w, double h, string device)
        {
            var module = ModuleModel.CreateConsoleMeters();
            module.Obj("kind")!.Obj("consoleMeters")!["deviceID"] = device;
            AddTile(name, x, y, w, h, module);
        }
    }

    [AvaloniaFact]
    public async Task Klang_buttons_cue_in_Live_Mode_once_control_is_on()
    {
        window.New(1920, 1080);
        gear.AddKlang();
        var klang = AddDevice(DeviceProfile.Klang, "Monitors", "10.0.0.40");
        AddTile("Cue", 40, 40, 600, 420, ModuleModel.CreateKlangCue());
        DrawTiles();
        await Until(() => Shows("Drums") && Shows("Cue off"));
        Assert.True(Shows("Cue buttons work in Live Mode."));
        Session.SetLive(true);
        await Until(() => ShowsPart("Control is off for Monitors."));
        Assert.False(Find<Button>("Drums").IsEffectivelyEnabled);
        Saved.EditSettings("klangControl", o => o[klang.Id] = new JsonObject { ["isEnabled"] = true });
        await Until(() => Find<Button>("Drums").IsEffectivelyEnabled);
        Click(Find<Button>("Drums"));
        await Until(() => Shows("Cueing Drums"));
        Snapshot("klang-cue");
        Assert.Contains(gear.Heard, m => m.StartsWith("/KLANGfabrik/control/AssignCueOut"));
        Click(Find<Button>("Drums"));
        await Until(() => Shows("Cue off"));
    }

    [AvaloniaFact]
    public void Gear_modules_have_the_Macs_settings()
    {
        window.New(1920, 1080);
        AddRack();
        AddDevice(DeviceProfile.Console, "FOH", "10.0.0.30", "Behringer_X32");
        AddDevice(DeviceProfile.Klang, "Monitors", "10.0.0.40");
        OpenSidebar();
        ModuleModel Added(JsonObject module)
        {
            Session.AddTile(module: module);
            Settle();
            return Session.SelectedTile!.Modules[0];
        }

        var mic = Added(ModuleModel.CreateShure());
        Choose("Source", "Rack A — CH 2");
        Assert.Equal(2, mic.Json.Obj("shureConfig")!.Obj("selectedChannel")!.Int("channelIndex"));
        Snapshot("inspector-shure");

        var all = Added(ModuleModel.CreateShureOverview());
        Snapshot("inspector-overview");
        Click(ScrolledTo(WithText("Show channels")));
        Choose("Name for CH 1", "Custom");
        Fill("Custom name for CH 1", "Lead");
        Assert.Equal("Lead", new OverviewSettings(all.Json.Obj("shureOverviewConfig")!).GivenName("Rack A", 1, ""));
        Snapshot("inspector-overview-names");

        var meters = Added(ModuleModel.CreateConsoleMeters());
        Snapshot("inspector-meters");
        Click(ScrolledTo(Find<Button>("Channels 9 to 16")));
        Assert.Equal((9, 8), (meters.Settings.Int("firstChannel"), meters.Settings.Int("channelCount")));
        Click(ScrolledTo(Find<Button>("Channel 1")));
        Assert.Equal(9, meters.Settings.Arr("pickedChannels")!.Count);

        var cue = Added(ModuleModel.CreateKlangCue());
        Click(ScrolledTo(Find<ToggleButton>("Every mix")));
        Click(ScrolledTo(Find<ToggleButton>("Mix 2")));
        Assert.Equal(15, cue.Settings.Arr("mixes")!.Count);
        Snapshot("inspector-klang");
    }

    [AvaloniaFact]
    public void Gear_is_given_to_positions_and_people()
    {
        window.New(1920, 1080);
        AddRack();
        AddDevice(DeviceProfile.Shure, "Ears", "10.0.0.22", "P10T");
        PeopleTests.Schedule(Session.Tab!, PeopleTests.Member("Vocals", "Sam Lee", "Band", "confirmed", "7", "9:00 AM"), PeopleTests.Member("Vocals", "Jo Park", "Band", "pending", null, "9:00 AM"),
            PeopleTests.Member("Drums", "Kit Ray", "Band", "confirmed", null, "9:00 AM"), PeopleTests.Member("Audio", "Alex Kim", "Production", "confirmed", null, "9:00 AM"));
        Session.Tab!.Json["pcoTeamPositionsByTeamName"] = new JsonObject { ["Band"] = new JsonArray("Vocals", "Keys") };
        Session.AddTile(module: ModuleModel.CreatePcoTeam());
        OpenSidebar();
        Assert.True(Shows("0 of 4 people have gear"));
        Click(ScrolledTo(Find<Button>("Edit gear")));

        void PickFrom(string box, string choice)
        {
            var button = Find<Button>(box);
            Click(button);
            var item = ((MenuFlyout)button.Flyout!).Items.OfType<MenuItem>().First(i => Avalonia.Automation.AutomationProperties.GetName(i) == choice);
            item.RaiseEvent(new Avalonia.Interactivity.RoutedEventArgs(MenuItem.ClickEvent));
            button.Flyout.Hide();
            Settle();
        }

        Click(WithText("Position Defaults"));
        Assert.True(Shows("Not scheduled this plan (1)"));
        PickFrom("Mic for Vocals", "CH 1");
        Assert.True(Shows("Rack A CH 1"));
        Snapshot("gear-positions");
        Click(WithText("People"));
        Assert.True(Shows("Also Jo Park"));
        Assert.True(Shows("Clashes (2)"));
        PickFrom("Mic for Jo Park", "CH 2");
        Assert.True(Shows("Set for Jo · replaces Rack A CH 1"));
        Assert.False(ShowsPart("Clashes"));
        PickFrom("Add gear for Kit Ray", "Notes");
        Fill("Notes for Kit Ray", "Brushes");
        PickFrom("Mic for Sam Lee", "No Mic for Sam");
        Snapshot("gear-people");
        Click(WithText("Save"));
        Assert.True(Shows("1 of 4 people have gear"));
        var extras = Session.SelectedTile!.Modules[0].Json.Obj("pcoConfig")!.Obj("teamExtras")!;
        Assert.Equal(["name:jo park", "name:kit ray", "pid:7"], extras.Obj("byKey")!.Select(p => p.Key).Order());
        Session.Undo();
        Assert.True(Session.Tab!.Tiles.Last().Modules[0].Json.Obj("pcoConfig")!.Obj("teamExtras")!.Obj("byKey") is null or { Count: 0 });
    }

    [AvaloniaFact]
    public async Task Settings_adds_and_tests_a_receiver()
    {
        window.New(1920, 1080);
        gear.AddShure();
        window.OpenSettings("External Devices");
        await Until(() => ShowsPart("No Devices Yet."));
        Click(WithText("Add Device"));
        Type("Name", "Rack A");
        Type("Host / IP Address", "10.0.0.20");
        Snapshot("settings-device");
        Click(WithText("Save"));
        await Until(() => ShowsPart("Connected"));
        Snapshot("settings-devices");
        Assert.Equal("AD4Q", Assert.Single(Saved.Devices).Model?.Id);
    }

    [AvaloniaFact]
    public async Task An_automation_keeps_the_battery_level_in_a_name_and_passes_on_a_mics_new_one()
    {
        window.New(1920, 1080);
        var rack = AddRack();
        gear.AddX32();
        var desk = AddDevice(DeviceProfile.Console, "FOH", "10.0.0.30", "Behringer_X32");
        desk.Json["consoleChannelAssignments"] = new JsonObject { ["Vocals — John Smith"] = 1, ["Host — Amy Jones"] = 2 };
        desk.Json["digicoInputChannels"] = new JsonArray(new JsonObject { ["channel"] = 1, ["name"] = "Old" });
        BatteryMapping Pair(int channel, string name) => new(Relay.Core.Json.NewId(), channel, rack.Id, channel, name);
        desk.SetBatteryNames(new() { IsEnabled = true, LinksByName = false, Mappings = [Pair(1, "Wes"), Pair(2, "Host")] });
        Saved.Put("devices", desk);
        Session.SetLive(true);
        bool Sent(string name) => gear.Heard.Any(h => h.Contains("/config/name", StringComparison.Ordinal) && h.Contains(name, StringComparison.Ordinal));
        for (int i = 0; i < 100 && !(Sent("Wes 82%") && Sent("Host 12%")); i++)
        {
            Settle();
            await Task.Delay(100);
        }
        var names = new JsonObject { ["deviceId"] = desk.Id, ["people"] = new JsonArray("Vocals — John Smith", "Host — Amy Jones") };
        Assert.Null((await window.Modules.GearAutomation.Send(ConsoleNode.Key, names)).Failure);
        var bases = Saved.Device(desk.Id)!.BatteryNames()!.Mappings.Select(m => m.BaseName).ToList();
        Assert.All(bases.Zip(["82%", "12%"]), b => Assert.True(Sent($"{b.First} {b.Second}"), $"{b.First} {b.Second}"));
        Assert.True(bases[0].Contains("John", StringComparison.OrdinalIgnoreCase) && bases[1].Contains("Amy", StringComparison.OrdinalIgnoreCase), string.Join(", ", bases));
        // What the console shows without the level.
        Assert.Equal(bases[0], window.Modules.Automations!.Runtime.Sources.ConsoleName(Saved.Device(desk.Id)!, 1));

        // A receiver that takes a new name for a mic pairs it with the input of that name at once.
        window.Modules.Batteries.Names.Edit(desk.Id, s => s with { LinksByName = true, Mappings = [] });
        var mic = WirelessSend.CreateShure();
        (mic["deviceId"], mic["channelIndex"], mic["channelName"]) = (rack.Id, 3, bases[0]);
        Assert.Null((await window.Modules.GearAutomation.Send(WirelessSend.Shure, mic)).Failure);
        Assert.Contains(gear.Heard, h => h.Contains($"SET 3 CHAN_NAME {{{bases[0]}}}", StringComparison.Ordinal));
        for (int i = 0; i < 100 && Saved.Device(desk.Id)!.BatteryNames()!.Mappings.All(m => m.ShureChannel != 3); i++)
        {
            Settle();
            await Task.Delay(100);
        }
        Assert.Equal(1, Saved.Device(desk.Id)!.BatteryNames()!.Mappings.First(m => m.ShureChannel == 3).Input);
    }

    [AvaloniaFact]
    public async Task Battery_levels_go_into_channel_names_live_and_come_out_again()
    {
        window.New(1920, 1080);
        AddRack();
        gear.AddX32();
        var desk = AddDevice(DeviceProfile.Console, "FOH", "10.0.0.30", "Behringer_X32");
        // A pair that Match by Name can't find: the console calls it something else.
        desk.SetBatteryNames(new() { LinksByName = false });
        Saved.Put("devices", desk);
        window.OpenSettings("External Devices");
        await Until(() => Shows("FOH"));
        Click(WithText("FOH"));
        Snapshot("battery-names-first");
        Assert.True(Shows("Battery in Channel Names") && Shows("No mics linked yet"));
        ScrolledTo(Find<Button>("Add Mic"));
        await Until(() => window.Modules.Batteries.Names.ConsoleNames(Saved.Device(desk.Id)!).Count == 4 && window.Modules.Batteries.Mics().Any(m => m.Name == "Pastor"));
        Click(Find<Button>("Match by Name"));
        Snapshot("battery-names-matched");
        var linked = Saved.Device(desk.Id)!.BatteryNames()!;
        Assert.NotEmpty(linked.Mappings);
        Click(ScrolledTo(Find<ToggleButton>("Show Shure battery levels in channel names")));
        Assert.True(Shows("Waiting for Live mode: renaming starts when you go Live"));
        var first = linked.Mappings[0];
        Click(ScrolledTo(window.GetVisualDescendants().OfType<Button>().First(b => Avalonia.Automation.AutomationProperties.GetName(b)?.StartsWith($"Input {first.Input}, ", StringComparison.Ordinal) == true)));
        Settle();
        Snapshot("battery-names-editor");
        Press(Avalonia.Input.Key.Escape);
        // Closing the editor draws the card again.
        ScrolledTo(Find<Button>("Options"));
        Click(Find<Button>("Options"));
        Snapshot("battery-names-options");
        Click(WithText("Cancel"));
        Click(WithText("Done"));

        bool Sent(string name) => gear.Heard.Any(h => h.Contains("/config/name", StringComparison.Ordinal) && h.Contains(name, StringComparison.Ordinal));
        Assert.False(Sent("%"));
        // Relay looks every two seconds, and that takes longer when all tests run at once.
        async Task Look(Func<bool> done)
        {
            for (int i = 0; i < 100 && !done(); i++)
            {
                Settle();
                await Task.Delay(100);
            }
            Assert.True(done());
        }
        AutomationSandbox.Shared.SetOn(true);
        Session.SetLive(true);
        await Task.Delay(2500);
        Settle();
        Assert.False(Sent("%"));
        AutomationSandbox.Shared.SetOn(false);
        await Look(() => Sent("82%"));
        await Until(() => Saved.Device(desk.Id)!.BatteryNames()!.Mappings.Any(m => m.LastSent is not null));
        gear.Heard.Clear();
        Session.SetLive(false);
        await Look(() => Sent(first.BaseName));
        await Until(() => Saved.Device(desk.Id)!.BatteryNames()!.Mappings.All(m => m.LastSent is null));
    }
}
