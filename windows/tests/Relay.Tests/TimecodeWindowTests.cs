using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Timecode;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

public sealed partial class WindowTests
{
    /// <summary>Sends MIDI timecode for a while. The pretend clock moves along.</summary>
    private void Roll(string port, int first, int bits, double seconds)
    {
        var (start, rate) = (gear.Now, TimecodeRate.FromMidi(bits));
        foreach (var (message, at) in TimecodeSignal.Midi(first, bits, rate.Speed, seconds))
        {
            gear.Now = start + TimeSpan.FromSeconds(at);
            midi.PlayFrom(port, message);
        }
    }

    private void Hui(string port, string counter) =>
        midi.PlayFrom(port, [0xF0, 0, 0, 0x66, 5, 0, 0x11, .. counter.PadLeft(8).Reverse().Select(c => char.IsAsciiDigit(c) ? (byte)(c - '0') : (byte)0x20), 0xF7]);

    [AvaloniaFact]
    public async Task Timecode_tiles_read_midi_and_sound()
    {
        window.New(1920, 1080);
        int keys = midi.Inputs[0].Id;
        AddTile("Playback", 60, 80, 420, 200, Module(ModuleModel.CreateTimecode(), "timecodeConfig", ("timecodeMIDISourceID", keys)));
        AddTile("LTC", 500, 80, 420, 200, Module(ModuleModel.CreateTimecode(), "timecodeConfig", ("ltcDeviceUID", "usb"), ("ltcDeviceName", "USB Interface"), ("ltcChannel", 1)));
        AddTile("Elsewhere", 940, 80, 420, 200, Module(ModuleModel.CreateTimecode(), "timecodeConfig", ("linkSourceDeviceID", "mac"), ("linkSourceName", "FOH Mac")));
        DrawTiles();
        await Until(() => audio.Open.Count == 1);
        Assert.Equal(("usb", 1), audio.Open.Single());
        Assert.True(ShowsPart("No timecode on Test Keys"));
        Assert.True(ShowsPart("Starting USB Interface"));
        Assert.True(ShowsPart("can't follow FOH Mac"));

        // Another port's timecode isn't this tile's.
        Roll("Pro Tools", 5000, 3, 0.3);
        await Until(() => ShowsPart("No timecode on Test Keys"));
        var sound = TimecodeSignal.Sound(Enumerable.Range(TimecodeValueAt(10, 0, 0, 0), 30), TimecodeRate.Fps25, 25);
        audio.Send(sound);
        Roll("Test Keys", TimecodeValueAt(1, 0, 0, 0), 1, 1);
        await Until(() => Shows("25 fps"));
        Assert.True(ShowsPart("01:00:01:0"));
        Snapshot("timecode-tiles");

        gear.Now += TimeSpan.FromSeconds(2);
        await Until(() => Shows("25 fps · Stopped"));
        Assert.True(ShowsPart("10:00:01:0"));
    }

    private static int TimecodeValueAt(int h, int m, int s, int f) => new TimecodeValue(h, m, s, f).Number(TimecodeRate.Fps25);

    [AvaloniaFact]
    public void A_new_timecode_tile_shows_all_of_what_is_wrong()
    {
        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateTimecode());
        Settle();
        var words = window.GetVisualDescendants().OfType<TextBlock>().Single(t => t.IsEffectivelyVisible && t.Text?.StartsWith("No timecode on", StringComparison.Ordinal) == true);
        var tile = window.GetVisualDescendants().OfType<TileView>().Single();
        Snapshot("timecode-new-tile");
        Assert.InRange(words.TranslatePoint(new(words.Bounds.Width, 0), tile)!.Value.X, 0, tile.Bounds.Width);
    }

    [AvaloniaFact]
    public async Task Timecode_settings_switch_between_midi_and_sound()
    {
        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateTimecode());
        OpenSidebar();
        Choose("Source", "USB Interface (LTC)");
        var config = Session.SelectedTile!.Modules[0].Config("timecodeConfig");
        Assert.Equal(("usb", 0, "USB Interface"), (config.Str("ltcDeviceUID"), config.Int("ltcChannel"), config.Str("ltcDeviceName")));
        Choose("Channel", "3");
        Assert.Equal(2, config.Int("ltcChannel"));
        await Until(() => audio.Open.Any(o => o == ("usb", 2)));
        audio.Send(TimecodeSignal.Sound(Enumerable.Range(1000, 20), TimecodeRate.Fps30, 30));
        await Until(() => Shows("30 fps · detected"));
        Snapshot("timecode-settings");
        Choose("Source", "Pro Tools");
        config = Session.SelectedTile!.Modules[0].Config("timecodeConfig");
        Assert.Equal((midi.Inputs[1].Id, null, null), (config.Int("timecodeMIDISourceID"), config.Str("ltcDeviceUID"), config.Int("ltcChannel")));
        Assert.True(config.Bool("showHeader"));
        await Until(() => audio.Open.Count == 0);
    }

    [AvaloniaFact]
    public async Task Controls_pro_tools_over_hui()
    {
        window.New(1920, 1080);
        AddTile("Pro Tools", 60, 80, 460, 320, Module(ModuleModel.CreateDawTransport(), "dawTransportConfig", ("midiInputSourceID", midi.Inputs[1].Id), ("midiOutputDestinationID", 2)));
        DrawTiles();
        Assert.True(Shows("Disconnected"));
        Assert.True(Shows("Transport control is available in Live Mode."));
        Assert.False(Find<Button>("Play").IsEnabled);

        midi.PlayFrom("Pro Tools", 0x90, 0, 0);
        Assert.Equal("midi 90007F", output.Sent.Single());
        await Until(() => Shows("Connected"));

        window.ToggleLive();
        Settle();
        Hui("Pro Tools", "1 02 03");
        midi.PlayFrom("Pro Tools", 0xB0, 0x0C, 0x0E);
        midi.PlayFrom("Pro Tools", 0xB0, 0x2C, 0x45);
        await Until(() => Shows("Armed") && Shows("1 02 03"));
        output.Sent.Clear();
        Click(Find<Button>("Play"));
        await Until(() => output.Sent.Count == 4);
        Assert.Equal(["midi B00F0E", "midi B02F44", "midi B00F0E", "midi B02F04"], output.Sent);
        midi.PlayFrom("Pro Tools", 0xB0, 0x2C, 0x44);
        await Until(() => Shows("Playing") && Shows("Recording") && Shows("REC"));
        Snapshot("daw-recording");

        midi.PlayFrom("Pro Tools", 0xB0, 0x2C, 0x04);
        midi.PlayFrom("Pro Tools", 0xB0, 0x2C, 0x05);
        gear.Now += TimeSpan.FromSeconds(2);
        await Until(() => Shows("Connected") && Shows("Record") && !Shows("REC"));
        gear.Now += TimeSpan.FromSeconds(8);
        await Until(() => Shows("Stale"));
        Assert.True(ShowsPart("stopped checking in over HUI"));
    }

    [AvaloniaFact]
    public async Task Recording_elsewhere_takes_two_clicks()
    {
        window.New(1920, 1080);
        AddTile("DAW", 60, 80, 190, 420, Module(ModuleModel.CreateDawTransport(), "dawTransportConfig", ("dawType", "genericHUI"), ("connectionName", "Playback Mac"), ("displayMode", "timecode"), ("showDebugUI", true)));
        window.ToggleLive();
        Settle();
        Click(Find<Button>("Record"));
        Assert.Empty(output.Sent);
        Assert.True(Shows("Click Record again to start recording"));
        Snapshot("daw-narrow");
        Click(Find<Button>("Record"));
        Assert.Equal(["midi B00F0E", "midi B02F45"], output.Sent.Take(2));
        Assert.False(Shows("Click Record again to start recording"));
        Roll("Pro Tools", 108000, 3, 0.5);
        await Until(() => ShowsPart("01:00:00:"));
        Assert.True(Shows("Playback Mac"));
        Assert.True(Shows("Transport: HUI"));
    }

    [AvaloniaFact]
    public void Daw_settings_choose_ports_and_the_counter()
    {
        window.New(1920, 1080);
        Session.AddTile(module: Module(ModuleModel.CreateDawTransport(), "dawTransportConfig", ("midiInputSourceID", 0x52484931)));
        OpenSidebar();
        Assert.True(ShowsPart("Relay HUI In exists only in Relay on a Mac."));
        Snapshot("daw-settings");
        Choose("MIDI input", "Pro Tools");
        Choose("DAW", "Generic HUI");
        Choose("Counter source", "DAW main counter + MTC");
        var config = Session.SelectedTile!.Modules[0].Config("dawTransportConfig");
        Assert.Equal((midi.Inputs[1].Id, "genericHUI", "hui", "automatic", true),
            (config.Int("midiInputSourceID"), config.Str("dawType"), config.Str("commandMode"), config.Str("displayMode"), config.Bool("appendMTCToDAWDisplay")));
        Choose("MIDI input", "Automatic");
        Assert.Null(Session.SelectedTile!.Modules[0].Config("dawTransportConfig")["midiInputSourceID"]);
    }
}
