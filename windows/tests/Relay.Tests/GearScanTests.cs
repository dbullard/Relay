using System.Net;
using System.Text;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>Finding gear, against pretend gear that answers as each maker's does.</summary>
public sealed class GearScanTests
{
    private const string Cid = "0AEB1A47-62E7-4D3C-B6FA-0C9B7A2D1F11";
    private static readonly Subnet Home = Subnet.Of(IPAddress.Parse("10.0.0.2"), 24);

    private static byte[] Osc(string address, params object?[] values) => new OscMessage(address, values).ToBytes();
    private static byte[] Text(string text) => Encoding.ASCII.GetBytes(text);

    /// <summary>A registration as a Shure receiver sends it.</summary>
    internal static byte[] Slp(string attributes)
    {
        static byte[] Sized(string s) => [(byte)(s.Length >> 8), (byte)s.Length, .. Text(s)];
        byte[] rest = [0, 2, (byte)'e', (byte)'n', 0, 0, 60, .. Sized("service:acn.esta"), .. Sized("service:acn"), .. Sized("DEFAULT"), .. Sized(attributes), 0];
        return [2, 3, 0, 0, (byte)(12 + rest.Length), 0, 0, 0, 0, 0, 0, 7, .. rest];
    }

    internal static byte[] Shure(string model, string name, string cid = Cid) =>
        Slp($"(cid={cid}),(acn-fctn={model}),(acn-uacn={name}),(csl-esta.dmp=esta.sdt/:5568;esta.dmp),(device-description=$:tftp://10.0.0.20/x.ddl)");

    private static async Task<IReadOnlyList<FoundDevice>> Scan(FakeGear gear, Connections? connections = null)
    {
        using var scan = new DeviceScan(gear.Network, connections ?? new());
        scan.Start();
        for (int i = 0; i < 2000 && scan.IsRunning; i++) await Task.Delay(10, TestContext.Current.CancellationToken);
        Assert.False(scan.IsRunning);
        return scan.Found;
    }

    [Fact]
    public void Networks_are_only_ever_private_and_never_too_big()
    {
        Assert.Equal(253, Home.Hosts.Count());
        Assert.DoesNotContain("10.0.0.2", Home.Hosts);
        Assert.Equal("10.0.0.255", $"{Home.Broadcast}");
        var wide = Subnet.Of(IPAddress.Parse("172.20.5.9"), 16);
        Assert.Equal(("172.20.5.1", "172.20.5.254", 253), (wide.Hosts.First(), wide.Hosts.Last(), wide.Hosts.Count()));
        Assert.Equal("172.20.255.255", $"{wide.Broadcast}");
        Assert.Equal(509, Subnet.Of(IPAddress.Parse("192.168.4.9"), 23).Hosts.Count());
        Assert.True(Subnet.Of(IPAddress.Parse("169.254.3.4"), 16).IsLinkLocal);
        Assert.False(Subnet.Of(IPAddress.Parse("172.32.0.1"), 24).IsPrivate);
        Assert.Null(Subnet.Around("8.8.8.8"));
        Assert.Null(Subnet.Around("mixer.local"));
    }

    [Fact]
    public async Task Finds_each_makers_gear()
    {
        var gear = new FakeGear();
        gear.Networks.Add(Home);
        gear.Udp["10.0.0.20:8427"] = _ => [Shure("AD4Q_RX", "AD4Q-A")];
        gear.Tcp["10.0.0.20:2202"] = data => Encoding.ASCII.GetString(data).Contains("GET DEVICE_ID") ? [Text("< REP ERR >< REP DEV"), Text("ICE_ID {MIC3.101   } >\r\n")] : [];
        gear.Udp["10.0.0.21:8427"] = _ => [Slp("(service=printer),(maker=Other)")];
        gear.Services.Add(new("_ssc._tcp", "EWDX", new(IPAddress.Parse("10.0.0.25"), 443), new Dictionary<string, string>()));
        gear.Services.Add(new("_ssc._udp", "EWDX", new(IPAddress.Parse("10.0.0.25"), 45), new Dictionary<string, string>()));
        gear.Services.Add(new("_ssc._udp", "TCC2", new(IPAddress.Parse("10.0.0.26"), 45), new Dictionary<string, string>()));
        gear.Udp["10.0.0.25:45"] = _ => [Text("""{"device":{"identity":{"product":"EW-DX EM 4 Dante"},"name":"Rack B"}}""")];
        gear.Udp["10.0.0.26:45"] = _ => [Text("""{"device":{"identity":{"product":"TCC2"},"name":"Ceiling"}}""")];
        gear.AddX32();
        gear.Udp["10.0.0.31:2223"] = _ => [Osc("/?", "WING,10.0.0.31,FOH Wing,WING,SN1,3.0.6")];
        byte[] Klang(int mix, string product) => Osc("/KLANGapp/control/UserInfo", $"Mix {mix}", "", mix, "", "KLA1", "10.0.0.40", 9110, product, "6.1.3", 0, 5000, "Stage KLANG", 64, 12);
        gear.Udp["169.254.9.9:9110"] = _ => [Klang(1, "KLANG:vokal+")];
        gear.Udp["10.0.0.40:9110"] = _ => [Klang(1, "KLANG:vokal+"), Klang(2, "KLANG:vokal+")];
        gear.Udp["10.0.0.41:9110"] = _ => [Osc("/KLANGapp/control/UserInfo", "VOX", "", 1, "", "A1", "10.0.0.41", 9110, "KLANG:app", "6.1.3", 0, 0, "iPad", 1, 1)];
        gear.Tcp["10.0.0.50:49280"] = _ => [Text("OK devinfo devicename \"Main CL\"\nOK devinfo prod"), Text("uctname \"CL5\"\n")];
        gear.Tcp["10.0.0.51:49280"] = _ => [Text("ERROR devinfo devicename UnknownCommand\nOK devinfo productname \"TF5\"\n")];

        var connections = new Connections();
        var found = await Scan(gear, connections);
        Assert.Equal(
        [
            "audioConsole FOH 10.0.0.30:10023 Behringer_X32", "audioConsole FOH Wing 10.0.0.31:2223 Behringer_Wing", "audioConsole Main CL 10.0.0.50:49280 Yamaha_CL_QL",
            "klangProcessor Stage KLANG 10.0.0.40:9110 KLANG:vokal+ · KOS 6.1.3", "sennheiserWireless Rack B 10.0.0.25:45 EW-DX EM 4 Dante", "shureWireless MIC3.101 10.0.0.20:2202 AD4Q",
        ], found.Select(f => $"{f.Kind} {f.Name} {f.Endpoint} {f.Model ?? f.Detail}").Order(StringComparer.Ordinal));

        // Everything it sent only asks. A mute is asked for with 7F at the end; 00 there would switch it.
        Assert.DoesNotContain(gear.Heard, h => h.Contains("SET "));
        foreach (string midi in gear.Heard.Where(h => h.Contains('\x60') && h[0] is >= '\xB0' and <= '\xBF'))
            Assert.All(midi.Chunk(9), part => Assert.Equal(('\x60', '\x7F'), (part[7], part[8])));

        var shure = found.Single(f => f.Kind == DeviceProfile.Shure).ToProfile();
        Assert.Equal((Cid, "MIC3.101", "AD4Q-A", "AD4Q_RX"), (shure.Json.Str("shureDiscoveryCID"), shure.Json.Str("shureDeviceIDName"), shure.Json.Str("shureDiscoveryUACN"), shure.Json.Str("shureDiscoveryFCTN")));
        Assert.Equal(("10.0.0.20", 5568, "10.0.0.20", "tftp://10.0.0.20/x.ddl"),
            (shure.Json.Str("shureSdtHost"), shure.Json.Int("shureSdtPort"), shure.Json.Str("psmSessionHost"), shure.Json.Str("shureDiscoveryDDLURL")));
        string? id = connections.Value("klangScanClientId");
        Assert.Matches("^[0-9a-f]{4}$", id);
        await Scan(new(), connections);
        Assert.Equal(id, connections.Value("klangScanClientId"));
    }

    [Fact]
    public async Task Tells_allen_and_heath_consoles_apart()
    {
        byte[] Name(byte channel, byte input, string name) => [0xF0, 0, 0, 0x1A, 0x50, 0x10, 1, 0, channel, 2, input, .. Text(name), 0xF7];
        byte[] Mute(int channel, byte input) => [(byte)(0xB0 | channel), 0x63, 0, 0x62, input, 0x06, 0, 0x26, 0];
        var gear = new FakeGear();
        gear.Networks.Add(Home);
        gear.Tcp["10.0.0.61:51325"] = d => d[0] == 0xF0 ? [Name(11, 0, "Kick"), Name(11, 0x60, "Main Rack")] : [];
        gear.Tcp["10.0.0.61:51328"] = d => [Name(2, 0, "Kick")];
        gear.Tcp["10.0.0.62:51325"] = d => d[0] == 0xF0 && d[5] == 0x10 ? [Name(3, 0, "Kick")] : [];
        gear.Tcp["10.0.0.63:51325"] = d => d[0] == 0xF0 ? [] : d.Length == 144 ? [[0xFE, .. Mute(5, 0)]] : d.SequenceEqual(AllenHeathScan.AskMute(5, 0x2F)) ? [Mute(5, 0x2F)] : [];
        gear.Tcp["10.0.0.64:51325"] = d => d[0] == 0xF0 ? [] : d.Length == 144 ? [Mute(0, 0)] : [];
        gear.Tcp["10.0.0.65:51325"] = d => d[0] == 0xF0 && d[5] == 0x11 ? [[0xF0, 0, 0, 0x1A, 0x50, 0x11, 1, 0, 0, 0x11, 3, 0xF7]] : [];
        gear.Tcp["10.0.0.66:51325"] = _ => [];

        Assert.Equal(
        [
            "10.0.0.61:51325 AH_dLive Main Rack 11 dlive_mixrack", "10.0.0.61:51328 AH_dLive dLive Surface 2 dlive_surface", "10.0.0.62:51325 AH_Avantis Allen & Heath Avantis 3 ",
            "10.0.0.63:51325 AH_SQ Allen & Heath SQ 5 ", "10.0.0.64:51325 AH_Qu Allen & Heath Qu 0 ", "10.0.0.65:51325 AH_Qu Qu-32  ",
        ], (await Scan(gear)).Select(f => $"{f.Endpoint} {f.Model} {f.Name} {f.Extra.Int("consoleBaseMidiChannel")} {f.Extra.Str("consoleSubmodelIdentifier")}").Order(StringComparer.Ordinal));
    }

    [Fact]
    public void Reads_only_what_allen_and_heath_consoles_mean()
    {
        Assert.Equal(24 * 12, AllenHeathScan.NameProbe.Length);
        Assert.Equal([0xB3, 0x63, 0x00, 0xB3, 0x62, 0x2F, 0xB3, 0x60, 0x7F], AllenHeathScan.AskMute(3, 0x2F));
        Assert.Equal(1, AllenHeathScan.MuteChannel([0xF0, 0x7E, 0x33, 0x63, 0xF7, 0xFE, 0xB1, 0x63, 0x00, 0xF8, 0x62, 0x00, 0x06, 0x01], 0));
        Assert.Null(AllenHeathScan.MuteChannel([0xB0, 0x63, 0x00, 0xB0, 0x62, 0x44, 0xB0, 0x06, 0x00], 0));
        Assert.Null(AllenHeathScan.MuteChannel([0xB0, 0x06, 0x00], 0));
        Assert.Equal(["FOH Rack", "dLive MixRack", "dLive MixRack"], new[] { "FOH Rack", "97", "123" }.Select(n => AllenHeathScan.DLiveName(n, "dLive MixRack")));
        Assert.Empty(AllenHeathScan.Names([0xF0, 0, 0, 0x1A, 0x50, 0x11, 1, 0, 0, 2, 0x60, 0x41, 0x42, 0xF7]));
    }

    [Theory]
    [InlineData("PSM1000_TX", null, "P10T")]
    [InlineData("AD4D-RX", "AD4", "AD4D")]
    [InlineData("MCR AD", "Rack", "ANX4")]
    [InlineData("ULXD4Q", "Choir", "ULXD4Q")]
    [InlineData("Printer", null, null)]
    public void Knows_shure_models(string kind, string? name, string? model) => Assert.Equal(model, ShureScan.Model(kind, name));

    [Theory]
    [InlineData("< REP DEVICE_ID {Lead Vox    } >", "Lead Vox")]
    [InlineData("< REPORT DEVICE_NAME IEM3.101 >", "IEM3.101")]
    [InlineData("< REP ERR >", null)]
    [InlineData("< REP 1 RF_ANTENNA AX >", null)]
    [InlineData("< REP DEVICE_ID {        } >", null)]
    public void Reads_shure_names(string heard, string? name) => Assert.Equal(name, ShureScan.Name(Text(heard)));

    [Fact]
    public void Broken_messages_find_nothing()
    {
        byte[] whole = Shure("AD4Q", "A");
        for (int length = 0; length < whole.Length; length++) ShureScan.Read(whole[..length], "10.0.0.9");
        Assert.Null(BehringerScan.ReadWing(Osc("/?", "WING,10.0.0.50,,WING,SN1"), "10.0.0.50"));
        Assert.Null(BehringerScan.ReadWing(Osc("/?", 1), "10.0.0.50"));
        Assert.Null(KlangScan.Read(Osc("/KLANGapp/control/UserInfo", "VOX"), "10.0.0.50"));
        Assert.Equal(KlangScan.NoName, KlangScan.Read(Osc("/KLANGapp/control/UserInfo", "Version Mismatch", ""), "10.0.0.50")!.Name);
        Assert.Null(SennheiserScan.Read([1, 2, 3]));
        Assert.False(YamahaScan.HasAnswered(Text("OK devinfo productname \"DM7\"")));
        Assert.Equal(["Yamaha_DM7", "Yamaha_Rivage", "Yamaha_Rivage", "Yamaha_CL_QL", null, null], new[] { "DM7 Compact", "RIVAGE PM5", "CS-R10", "QL1", "CLASS", "DM3" }.Select(YamahaScan.Family));
    }

    [Fact]
    public async Task Says_when_another_app_has_the_shure_port()
    {
        var gear = new FakeGear();
        gear.TakenPorts.Add(8427);
        using var scan = new DeviceScan(gear.Network, new());
        scan.Start();
        for (int i = 0; i < 500 && scan.Problem is null; i++) await Task.Delay(10, TestContext.Current.CancellationToken);
        Assert.Contains("Shure Wireless Workbench", scan.Problem);
        scan.Stop();
        Assert.False(scan.IsRunning);
    }

    [Fact]
    public void Knows_saved_devices_again()
    {
        FoundDevice At(string host, string? cid = null, string? name = null, string kind = DeviceProfile.Shure) => new(kind, name ?? "New", new(host, 2202)) { Identity = cid, ReportedName = name };
        var connections = new Connections();
        var saved = DeviceProfile.Create(DeviceProfile.Shure, "Lead", " 10.0.0.20 ");
        (saved.Json["shureDiscoveryCID"], saved.Json["shureDeviceIDName"], saved.Json["psmSessionHost"]) = (Cid, "MIC3.101", " 10.0.0.20 ");
        connections.Put("devices", saved);

        ScanMatch Match(FoundDevice f) => ScanMatch.Of(f, connections.Devices);
        Assert.True(Match(At("10.0.0.20", Cid)).IsAdded);
        Assert.True(Match(At("10.0.0.20")).IsAdded);
        Assert.True(Match(At("10.0.0.99", Cid)).HasMoved);
        Assert.True(Match(At("10.0.0.99", null, " mic3.101")).HasMoved);
        Assert.True(Match(At("10.0.0.99", Guid.NewGuid().ToString())).IsNew);
        Assert.True(Match(At("10.0.0.20", kind: DeviceProfile.Console)).IsNew);

        Assert.Null(ScanMatch.Save(At("10.0.0.20", Cid), connections));
        ScanMatch.Save(At("10.0.0.99", Cid), connections);
        var moved = Assert.Single(connections.Devices);
        Assert.Equal(("Lead", "10.0.0.99", "10.0.0.99"), (moved.Name, moved.Endpoint.Host, moved.Json.Str("psmSessionHost")));

        // Two devices with one name: neither is trusted to be the one that moved.
        var twin = DeviceProfile.Create(DeviceProfile.Shure, "Twin", "10.0.0.98");
        connections.Put("devices", twin);
        ScanMatch.Learn([At("10.0.0.98", Guid.Empty.ToString(), "MIC3.101")], connections);
        Assert.Equal("MIC3.101", connections.Device(twin.Id)!.Json.Str("shureDeviceIDName"));
        Assert.True(Match(At("10.0.0.97", null, "MIC3.101")).IsNew);

        connections.Put("devices", DeviceProfile.Create(DeviceProfile.Klang, "Stage KLANG", "10.0.0.40"));
        Assert.True(Match(At("10.0.0.41", null, "Stage KLANG", DeviceProfile.Klang)).HasMoved);
        Assert.NotNull(ScanMatch.Save(At("10.0.0.42", null, "Other", DeviceProfile.Klang), connections));
        Assert.Equal(4, connections.Devices.Count);
    }

    private static async Task<IReadOnlyList<FoundProPresenter>> ScanSlides(FakeGear gear, Connections connections)
    {
        using var scan = new ProPresenterScan(gear.Network, connections);
        scan.Start();
        for (int i = 0; i < 3000 && scan.IsRunning; i++) await Task.Delay(10, TestContext.Current.CancellationToken);
        Assert.False(scan.IsRunning);
        return scan.Found;
    }

    [Fact]
    public async Task Finds_propresenter_over_bonjour()
    {
        var gear = new FakeGear();
        gear.AddProPresenter();
        void Offer(string type, string name, string address) => gear.Services.Add(new(type, name, IPEndPoint.Parse(address), new Dictionary<string, string>()));
        Offer("_pro7proremote._tcp", "Lyrics PC", FakeGear.Slides);
        Offer("_pro7._tcp", "Lyrics PC", FakeGear.Slides);
        Offer("_pro7._tcp", "Off", "10.0.0.7:1025");
        Offer("_http._tcp", "Printer", "10.0.0.8:80");
        var found = await ScanSlides(gear, new());
        Assert.Equal([("Lyrics PC", ProPresenterCheck.Answered), ("Off", ProPresenterCheck.Failed)], found.Select(f => (f.Name, f.Check)).Order());
        Assert.NotNull(found.Single(f => f.Name == "Off").Error);
    }

    [Fact]
    public async Task Finds_propresenter_by_trying_addresses()
    {
        var gear = new FakeGear();
        gear.Networks.Add(Home);
        // A few ports from where it was saved, over its older connection.
        gear.Lines["10.0.0.6:50004/v1/status/slide"] = """{"current":{"text":"a"}}""";
        gear.Tcp["10.0.0.9:49864"] = _ => [];
        var connections = new Connections();
        connections.Put("proPresenter", ProPresenterProfile.Create("Old", "10.0.0.3", 50001));
        var found = Assert.Single(await ScanSlides(gear, connections));
        Assert.Equal(("ProPresenter", new Endpoint("10.0.0.6", 50004)), (found.Name, found.Endpoint));
    }
}
