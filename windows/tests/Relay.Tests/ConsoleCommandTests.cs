using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;
using static Relay.Core.Gear.ConsoleCommand;

namespace Relay.Tests;

/// <summary>What Relay sends each console, byte for byte, to a stand-in.</summary>
public class ConsoleCommandTests
{
    private readonly FakeGear gear = new();

    private static DeviceProfile Console(string model, params (string Key, JsonNode? Value)[] settings)
    {
        var device = DeviceProfile.Create(DeviceProfile.Console, "FOH", "10.0.0.9", model);
        foreach (var (key, value) in settings) device.Json[key] = value;
        return device;
    }

    private Task<ConsoleResult> Send(DeviceProfile device, params ConsoleCommand[] commands) => ConsoleCommands.Send(device, commands, gear.Network, TestContext.Current.CancellationToken);

    private string[] Osc() => [.. gear.Heard.Select(h => OscMessage.Parse(Encoding.Latin1.GetBytes(h)).Single()).Select(m => string.Join(' ', m.Arguments.Prepend(m.Address)))];
    private string[] Hex() => [.. gear.Heard.Select(h => Convert.ToHexString(Encoding.Latin1.GetBytes(h)))];

    [Fact]
    public async Task X32()
    {
        var result = await Send(Console("X32"), new ChannelName(3, "Lead Vocal Long"), new Mute(3, true), new Level(3, -10), new Pan(3, 0), new Scene("12 | Walk-in"), new NewCue(2, "Song"),
            new NewSnippet(4, "Song"), new Mute(40, true), new NewSnapshot(1));
        Assert.Equal(["/xremote", "/ch/03/config/name Lead Vocal L", "/ch/03/mix/on 0", "/ch/03/mix/fader 0.5", "/ch/03/mix/pan 0.5", "/load scene 12", "/add cue 103 Song", "/add snippet 4 Song"], Osc());
        Assert.Equal("Channel 40 is out of range on X32/M32 (1-32) (and 1 more)", result.Failure);
    }

    [Theory]
    [InlineData(10, 1)]
    [InlineData(0, 0.75)]
    [InlineData(-30, 0.25)]
    [InlineData(-60, 0.0625)]
    [InlineData(-90, 0)]
    public void X32_faders_follow_its_curve(double db, float fader) => Assert.Equal(fader, ConsoleCommands.X32Fader(db));

    [Fact]
    public async Task Wing()
    {
        var result = await Send(Console("Behringer_Wing"), new ChannelName(1, "Pastor"), new Mute(1, false), new Level(1, -5.5), new Pan(1, -1), new Scene("7.0"), new Scene("7.5"));
        Assert.Equal(["/ch/1/name Pastor", "/ch/1/mute 0", "/ch/1/fdr -5.5", "/ch/1/pan -100", "/$ctl/lib/$actionidx 7", "/$ctl/lib/$action GO"], Osc());
        Assert.Equal("Scene number \"7.5\" isn't a whole number", result.Failure);
    }

    [Fact]
    public async Task Digico()
    {
        var result = await Send(Console("DiGiCo"), new ChannelName(5, "Say \"hi\""), new Scene("3:Walk-in"), new ConsoleCommand.Osc("/Macros/Recall_Macro/9", 9), new Pan(1, 0));
        Assert.Equal(["/Input_Channels/5/Channel_Input/name Say 'hi'", "/Snapshots/New_Snapshot/3 0", "/Snapshots/Rename_Snapshot/3 Walk-in", "/Macros/Recall_Macro/9 9"], Osc());
        Assert.Equal("Channel pan isn't supported on DiGiCo", result.Failure);
    }

    [Fact]
    public async Task Yamaha()
    {
        Assert.Null((await Send(Console("Yamaha_DM7"), new ChannelName(1, " Lead Vocal "), new Mute(1, true), new Level(1, -10), new Level(1, -90), new Pan(1, 1), new Scene("5"))).Failure);
        Assert.Equal(["/yosc:req/set/MIXER:Current/InCh/Label/Name/1 Lead Voc", "/yosc:req/set/MIXER:Current/InCh/Fader/On/1 0", "/yosc:req/set/MIXER:Current/InCh/Fader/Level/1 -1000",
            "/yosc:req/set/MIXER:Current/InCh/Fader/Level/1 -32768", "/yosc:req/set/MIXER:Current/InCh/ToSt/Pan/1 63", "/yosc:req/ssrecallt_ex scene_a 5.00"], Osc());
        gear.Heard.Clear();
        Assert.Equal("Scene 1000.00 is out of range (1.00-999.99)", (await Send(Console("Yamaha_Rivage"), new Mute(2, false), new Scene("5.5"), new Scene("1000"))).Failure);
        Assert.Equal(["/yosc:req/set/MIXER:Current/InCh/Fader/On/2/1 1", "/yosc:req/ssrecallt_ex MIXER:Lib/Scene 5.50"], Osc());

        var midi = new List<string>();
        var desk = Console("Yamaha_CL_QL", ("yamahaProgramChangeMappings", new JsonArray(new JsonObject { ["program"] = 4, ["sceneNumber"] = "2" })), ("yamahaMidiOutputDestinationID", 77));
        var result = await ConsoleCommands.Send(desk, [new Scene("2.00"), new Scene("3")], gear.Network, TestContext.Current.CancellationToken, midi: (bytes, port) => { midi.Add($"{Convert.ToHexString(bytes)}@{port}"); return true; });
        Assert.Equal(["C004@77"], midi);
        Assert.Equal("Scene 3.00 has no Program Change mapping", result.Failure);
    }

    [Fact]
    public async Task Allen_and_Heath()
    {
        Assert.StartsWith("Couldn't connect to the Avantis: ", (await Send(Console("AH_Avantis"), new Scene("1"))).Failure);
        gear.Tcp["10.0.0.9:51325"] = _ => [];
        Assert.Null((await Send(Console("AH_Avantis"), new ChannelName(2, "Pastor Dave"), new Scene("130"))).Failure);
        Assert.Equal(["F000001A501001000B0301506173746F722044F7", "BB0001CB01"], Hex());
        Assert.Equal("Channel names isn't supported on SQ (and 1 more)", (await Send(Console("AH_SQ"), new ChannelName(2, "X"), new Scene("301"))).Failure);

        // A dLive that asks for a password, and whose certificate is remembered.
        gear.Heard.Clear();
        gear.Tcp["10.0.0.9:51329"] = data => data[0] == '0' ? ["AuthOK"u8.ToArray()] : [];
        var surface = Console("AH_dLive", ("consoleSubmodelIdentifier", "dlive_surface"), ("consoleUseTLS", true), ("consoleBaseMidiChannel", 0));
        var result = await ConsoleCommands.Send(surface, [new Scene("1")], gear.Network, TestContext.Current.CancellationToken, "secret");
        Assert.Equal((null, "AABB"), (result.Failure, result.NewCertificate));
        Assert.Equal(["01,secret", "\u00B0\0\0\u00C0\0"], gear.Heard);
        surface.Json["consoleTLSCertificateSHA256"] = "CCDD";
        Assert.Contains("isn't the one Relay trusted", (await Send(surface, new Scene("1"))).Failure);
        surface.Json["consoleTLSCertificateSHA256"] = "AABB";
        gear.Tcp["10.0.0.9:51329"] = data => data[0] == '0' ? ["AuthFail"u8.ToArray()] : [];
        Assert.Equal("Couldn't connect to the dLive Surface: dLive TLS authentication failed", (await Send(surface, new Scene("1"))).Failure);
    }

    [Fact]
    public async Task Qu_and_Venue()
    {
        gear.Tcp["10.0.0.9:51325"] = _ => [];
        Assert.Null((await Send(Console("AH_Qu", ("consoleBaseMidiChannel", 1)), new Scene("129"), new RawMidi([0x91, 0x30, 0x7F]))).Failure);
        Assert.Equal(["B10001C100", "91307F"], Hex());

        gear.Heard.Clear();
        gear.Tcp["10.0.0.9:8000"] = _ => [];
        Assert.Null((await Send(Console("Avid_VenueS6L"), new ConsoleCommand.Osc("/a", 192))).Failure);
        Assert.Equal(["C02F6100002C690000000000DBDCC0"], Hex());
        Assert.Equal("0000000101", Convert.ToHexString(ConsoleCommands.Framed([1], true)));
    }

    [Fact]
    public async Task A_console_thats_off_gets_nothing()
    {
        var desk = Console("X32");
        desk.IsEnabled = false;
        Assert.Equal("FOH is disabled", (await Send(desk, new Mute(1, true))).Failure);
        Assert.Empty(gear.Heard);
        Assert.Equal((12, null, null, 3), (ConsoleCommands.SceneNumber("12.00 Walk-in"), ConsoleCommands.SceneNumber("-1"), ConsoleCommands.SceneNumber("Walk-in"), ConsoleCommands.SceneNumber("3:x")));
    }
}
