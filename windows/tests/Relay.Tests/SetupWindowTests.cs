using System.Net;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>Finding gear from Settings and the Setup Wizard, sharing a console with an iPad, and the wireless history.</summary>
public sealed partial class WindowTests
{
    /// <summary>A receiver, an in-ear transmitter, an X32 and a WING, on a network of their own.</summary>
    private void AddNetwork()
    {
        gear.Networks.Add(Subnet.Of(IPAddress.Parse("10.0.0.2"), 24));
        gear.AddShure();
        var talk = gear.Tcp["10.0.0.20:2202"];
        gear.Tcp["10.0.0.20:2202"] = data => System.Text.Encoding.ASCII.GetString(data).Contains("DEVICE_ID") ? ["< REP DEVICE_ID {MIC3.101   } >"u8.ToArray()] : talk(data);
        gear.Udp["10.0.0.20:8427"] = _ => [GearScanTests.Shure("AD4Q_RX", "AD4Q-A")];
        gear.Udp["10.0.0.22:8427"] = _ => [GearScanTests.Shure("P10T_TX", "IEM3.107", "0AEB1A47-62E7-4D3C-B6FA-0C9B7A2D1F12")];
        gear.AddX32();
        gear.Udp["10.0.0.31:2223"] = _ => [new Relay.Core.Automation.OscMessage("/?", ["WING,10.0.0.31,Monitor Wing,WING,SN1,3.0.6"]).ToBytes()];
    }

    [AvaloniaFact]
    public async Task Settings_finds_devices_on_the_network()
    {
        window.New(1920, 1080);
        AddNetwork();
        // One that's saved already, and one that had another address when it was.
        Saved.Put("devices", DeviceProfile.Create(DeviceProfile.Console, "Front of House", "10.0.0.30", "Behringer_X32"));
        var moved = DeviceProfile.Create(DeviceProfile.Shure, "Drum ears", "10.0.0.99", "P10T");
        moved.Json["shureDiscoveryCID"] = "0AEB1A47-62E7-4D3C-B6FA-0C9B7A2D1F12";
        Saved.Put("devices", moved);
        window.OpenSettings("External Devices");
        Click(WithText("Scan Network…"));
        await Until(() => Shows("MIC3.101") && Shows("Monitor Wing") && Shows("IEM3.107") && Shows("FOH"));
        Assert.True(Shows("Select devices to add") && Shows("New IP") && Shows("Added") && ShowsPart("was 10.0.0.99"));
        Click(Find<Button>("Select MIC3.101"));
        Assert.True(Shows("Add 1 Device"));
        Click(WithText("Select All"));
        Assert.True(Shows("Add 2, Update 1"));
        await Until(() => Shows("Scan complete"));
        Snapshot("network-scan");
        Click(WithText("Add 2, Update 1"));
        Assert.Equal(["Drum ears 10.0.0.22", "Front of House 10.0.0.30", "MIC3.101 10.0.0.20", "Monitor Wing 10.0.0.31"], Saved.Devices.Select(d => $"{d.Name} {d.Endpoint.Host}").Order());
        // Its channels have their names without a tile ever having shown them.
        await Until(() => Saved.Devices.Single(d => d.Name == "MIC3.101").HeardName(1) == "Pastor");

        Click(WithText("Scan Network…"));
        await Until(() => Shows("Everything found is already added"));
        Click(WithText("Add by IP…"));
        Assert.True(Shows("Add Device"));
    }

    [AvaloniaFact]
    public async Task Settings_finds_propresenter()
    {
        window.New(1920, 1080);
        gear.AddProPresenter();
        gear.Services.Add(new("_pro7proremote._tcp", "Lyrics PC", IPEndPoint.Parse(FakeGear.Slides), new Dictionary<string, string>()));
        window.OpenSettings("ProPresenter");
        await Until(() => Shows("Scan complete") && Shows("Connected ✓"));
        Snapshot("propresenter-found");
        Click(Find<Button>("Add as Profile"));
        Assert.Equal(("Lyrics PC", "10.0.0.6"), (Find<TextBox>("Name").Text, Find<TextBox>("Host / IP").Text));
        Click(WithText("Save"));
        await Until(() => Shows("Already saved as Lyrics PC"));
        Assert.Equal(1025, Assert.Single(Saved.ProPresenter).Endpoint.Port);
    }

    [AvaloniaFact]
    public async Task Shares_a_digico_console_with_an_ipad()
    {
        window.New(1920, 1080);
        var desk = DeviceProfile.Create(DeviceProfile.Console, "SD12", "10.0.0.70", "DiGiCo");
        Saved.Put("devices", desk);
        window.OpenSettings("External Devices");
        await Until(() => Shows("SD12"));
        Click(WithText("SD12"));
        Click(ScrolledTo(Find<Avalonia.Controls.Primitives.ToggleButton>("Share this console with a DiGiCo iPad")));
        Assert.True(Shows("Enter the iPad's IP address."));
        Assert.False(awake);
        var address = ScrolledTo(Find<TextBox>("iPad IP address"));
        address.Focus();
        address.Text = "10.0.0.71";
        // Not before it's finished: on the way there it's another device's address.
        Assert.Null(window.Modules.Gear.Sharing.Status(desk.Id));
        Press(Avalonia.Input.Key.Enter);
        await Until(() => window.Modules.Gear.Sharing.Status(desk.Id)?.Phase == RelayPhase.Running);
        Assert.True(awake);
        await Until(() => gear.Deliver(8000, "10.0.0.70:9000", "/Console/Name\0\0\0,\0\0\0"u8.ToArray()) && gear.Packets.Any(p => p.To == "10.0.0.71:8001"));
        await Until(() => ShowsPart("From console: "));
        ScrolledTo(Find<Avalonia.Controls.Primitives.ToggleButton>("Announce this PC to the DiGiCo iPad as the console"));
        await Until(() => Shows("Relaying"));
        Snapshot("digico-sharing");

        // Quitting now would leave the iPad without its console.
        window.Close();
        await Until(() => Shows("Quit Relay while sharing SD12 with a DiGiCo iPad?"));
        Click(WithText("Cancel"));
        Assert.True(window.IsVisible);
        Saved.Remove("devices", desk.Id);
        Assert.False(awake);
        Assert.Empty(window.Modules.Gear.Sharing.Sharing);
    }

    [AvaloniaFact]
    public async Task The_setup_wizard_builds_a_dashboard()
    {
        AddNetwork();
        Assert.True(Shows("Guided"));
        Snapshot("home-guided");
        Click(WithText("Start Setup…"));
        Assert.True(Shows("Connect your services") && Shows("0 of 3 connected"));
        Snapshot("setup-services");

        // A service opens its page of Settings in place.
        Click(WithText("ProPresenter"));
        Assert.True(Shows("Add Profile") && Shows("Connect your services"));
        Press(Key.OemOpenBrackets, RawInputModifiers.Control);
        Assert.False(Shows("Add Profile"));
        Saved.Put("proPresenter", ProPresenterProfile.Create("Slides", "10.0.0.10"));
        Settle();
        Assert.True(Shows("Host set") && Shows("1 of 3 connected"));

        Press(Key.Enter);
        Assert.True(Shows("Find your devices"));
        await Until(() => Shows("MIC3.101") && Shows("Monitor Wing") && Shows("IEM3.107") && Shows("FOH"));
        await Until(() => Shows("Found 4 devices"));
        Click(Find<Button>("Add FOH"));
        Assert.Equal("FOH", Saved.Devices.Single().Name);
        Assert.True(Shows("1 device added") && Shows("Added"));
        Snapshot("setup-devices");
        Click(WithText("Add All"));
        Assert.True(Shows("4 devices added"));
        // The receiver's channel names come a moment later and redraw the wizard, which would take a button from under this test.
        await Until(() => Saved.Devices.Any(d => d.HeardName(1) is not null));
        Click(WithText("Add by IP…"));
        Assert.True(Shows("Add Device") && Shows("Find your devices"));
        Click(WithText("Cancel"));
        Assert.True(Shows("Found 4 devices"));

        Click(WithText("Continue"));
        Assert.True(Shows("Build your dashboard") && Shows("2 consoles are saved for Automation. Consoles don't get a tile.") && Shows("2 tiles · This Display"));
        Click(ScrolledTo(Find<Button>("Time")));
        Click(ScrolledTo(Find<Button>("IEM3.107")));
        Click(Find<Button>("4K, 3840 by 2160"));
        Assert.True(Shows("2 tiles · 4K"));
        // Choices last while going back and forth.
        Click(WithText("Back"));
        Click(WithText("Continue"));
        Assert.True(Shows("2 tiles · 4K"));
        var name = Find<TextBox>("Tab name");
        name.Text = "Sunday";
        Settle();
        Snapshot("setup-build");
        Click(WithText("Create Dashboard"));

        Assert.False(Shows("Build your dashboard"));
        var tab = Session.Tab!;
        Assert.Equal("Sunday", tab.Name);
        Assert.Equal((3840, 2160), Session.File!.CanvasSize(tab));
        Assert.Equal(["MIC3.101 shureWireless", "Time time"], tab.Tiles.Select(t => $"{t.Name} {t.Modules.Single().Type}"));
        Assert.Equal((3840, 2160), (tab.Tiles.Max(t => t.X + t.Width), tab.Tiles.Max(t => t.Height)));
        Assert.True(Shows("MIC3.101"));
    }

    [AvaloniaFact]
    public async Task The_setup_wizard_waits_while_it_asks()
    {
        window.New(1920, 1080);
        Session.AddTile();
        window.ShowSetup();
        Settle();
        for (int i = 0; i < 2; i++) Click(WithText("Continue"));
        Assert.True(Shows("Pick tiles to see them here."));
        Click(ScrolledTo(Find<Button>("Text")));
        Click(WithText("Create Dashboard"));
        // The open dashboard isn't saved. Cancel goes back to the wizard as it was.
        Assert.True(Shows("Unsaved Dashboard"));
        Click(WithText("Cancel"));
        await Until(() => Shows("1 tile · This Display"));
        Click(WithText("Create Dashboard"));
        Click(WithText("Don’t Save"));
        await Until(() => Session.Tab!.Tiles.Single().Name == "Text");

        // Nothing is made when it's closed, and without a dashboard Home comes back.
        Session.Close();
        window.ShowSetup();
        Settle();
        Press(Key.Escape);
        Assert.True(Shows("Guided"));
        Assert.False(Session.IsOpen);
    }

    /// <summary>A receiver's channel names come in when they like, also while the mouse button is down.</summary>
    [AvaloniaFact]
    public void The_setup_wizard_keeps_a_click_when_news_comes_in()
    {
        window.ShowSetup();
        Settle();
        var at = Middle(WithText("Continue"));
        window.MouseMove(at);
        window.MouseDown(at, MouseButton.Left);
        Saved.Put("devices", DeviceProfile.Create(DeviceProfile.Shure, "Rack", "10.0.0.20", "AD4Q"));
        Settle();
        window.MouseUp(at, MouseButton.Left);
        Settle();
        Assert.True(Shows("Find your devices") && Shows("1 device added"));

        // Let go of somewhere else, it isn't a click, and the news still shows.
        at = Middle(WithText("Continue"));
        window.MouseMove(at);
        window.MouseDown(at, MouseButton.Left);
        Saved.Put("devices", DeviceProfile.Create(DeviceProfile.Shure, "Rack 2", "10.0.0.21", "AD4Q"));
        window.MouseMove(new(5, 5));
        window.MouseUp(new(5, 5), MouseButton.Left);
        Settle();
        Assert.True(Shows("Find your devices") && Shows("2 devices added"));
    }

    [AvaloniaFact]
    public async Task The_setup_wizard_says_when_nothing_is_found()
    {
        gear.Networks.Add(Subnet.Of(IPAddress.Parse("10.0.0.2"), 24));
        window.ShowSetup();
        Settle();
        Click(Find<Button>("Step 2, Devices, Mixers and wireless receivers"));
        Assert.True(Shows("Scanning this network…"));
        Snapshot("setup-scanning");
        await Until(() => Shows("No devices found"));
        Snapshot("setup-nothing");
        Click(WithText("Add by IP…"));
        var address = ScrolledTo(Find<TextBox>("Host / IP Address"));
        address.Text = "10.0.0.44";
        Settle();
        Click(ScrolledTo(WithText("Save")));
        Assert.True(Shows("1 device added") && Shows("Find your devices"));
        Assert.Equal("10.0.0.44", Saved.Devices.Single().Endpoint.Host);
    }

    [AvaloniaFact]
    public void A_setup_plan_has_a_tile_for_what_is_set_up()
    {
        var shure = DeviceProfile.Create(DeviceProfile.Shure, "Rack", "10.0.0.20", "AD4Q");
        var off = DeviceProfile.Create(DeviceProfile.Shure, "Off", "10.0.0.21", "AD4Q");
        off.IsEnabled = false;
        var sennheiser = DeviceProfile.Create(DeviceProfile.Sennheiser, "EW", "10.0.0.22");
        foreach (var device in new[] { shure, off, sennheiser, DeviceProfile.Create(DeviceProfile.Console, "FOH", "10.0.0.30", "Behringer_X32") }) Saved.Put("devices", device);
        var mic = Relay.Core.Audio.AudioInput.Create("Room");
        Saved.Put(Relay.Core.Audio.AudioInput.Kind, mic);

        Desktop.SetupPlan Plan(string[]? left = null, string[]? starters = null, double width = 1920, double height = 1080) => new(Saved, (left ?? []).ToHashSet(), (starters ?? []).ToHashSet(), (width, height));
        var plan = Plan();
        Assert.Equal(["Rack", "EW", "Room"], plan.Picked.Select(t => t.Title));
        Assert.Equal((1, 12, true), (plan.WithoutTile, plan.Starters.Count, plan.Fits));
        Assert.Equal(3, plan.Places.Count);
        var modules = plan.Create(" ").Tabs[0].Tiles.Select(t => t.Modules.Single().Json.ToJsonString()).ToList();
        Assert.Contains($"\"selectedChannel\":{{\"deviceID\":\"{shure.Id}\",\"channelIndex\":1}}", modules[0]);
        Assert.Contains($"\"externalDeviceID\":\"{sennheiser.Id}\"", modules[1]);
        Assert.Contains($"\"inputID\":\"{mic.Id}\"", modules[2]);
        Assert.Equal("Tab 1", plan.Create(" ").Tabs[0].Name);

        plan = Plan([$"device:{shure.Id}", $"device:{sennheiser.Id}", $"input:{mic.Id}"], ["time"]);
        Assert.Equal(new Relay.Core.TileRect(0, 0, 1920, 1080), Assert.Single(plan.Places));
        plan = Plan([$"device:{shure.Id}", $"device:{sennheiser.Id}", $"input:{mic.Id}"]);
        Assert.True(plan.Fits && plan.Places.Count == 0);
        Assert.False(Plan(starters: ["time", "text", "image"], width: 100, height: 100).Fits);
    }
}
