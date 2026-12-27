using System.Net;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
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
}
