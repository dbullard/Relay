using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Daw;
using Relay.Core.Timecode;
using Xunit;

namespace Relay.Tests;

/// <summary>Makes timecode the way a playback computer sends it.</summary>
internal static class TimecodeSignal
{
    /// <summary>A quarter frame message for each quarter of every other frame, and when it comes.</summary>
    public static IEnumerable<(byte[] Message, double Seconds)> Midi(int first, int bits, double speed, double seconds)
    {
        var numbering = TimecodeRate.FromMidi(bits);
        for (int pair = 0; pair < seconds * speed / 2; pair++)
        {
            var t = TimecodeValue.At(first + pair * 2, numbering);
            int[] parts = [t.Frames & 15, t.Frames >> 4, t.Seconds & 15, t.Seconds >> 4, t.Minutes & 15, t.Minutes >> 4, t.Hours & 15, t.Hours >> 4 | bits << 1];
            for (int i = 0; i < 8; i++) yield return ([0xF1, (byte)(i << 4 | parts[i])], (pair * 2 + i * 0.25) / speed);
        }
    }

    /// <summary>SMPTE timecode as sound, with rounded edges as from a real output.</summary>
    public static float[] Sound(IEnumerable<int> frames, TimecodeRate numbering, double speed, double rate = 48000, float loudness = 0.5f, float noise = 0, double silence = 0)
    {
        var bits = frames.SelectMany(f => Bits(TimecodeValue.At(f, numbering), numbering.Drops)).ToArray();
        double fast = 80 * speed;
        int length = (int)Math.Ceiling(bits.Length / fast * rate);
        var sound = new float[length + (int)(silence * rate)];
        var random = new Random(7);
        float soft = (float)(1 - Math.Exp(-2 * Math.PI * 10000 / rate)), level = 1, smooth = 0;
        for (int i = 0, last = -1; i < length; i++)
        {
            double at = i / rate * fast;
            int bit = Math.Min(bits.Length - 1, (int)at);
            for (; last < bit; last++)
            {
                if (last >= 0 && bits[last]) level = -level;
                level = -level;
            }
            smooth += soft * ((bits[bit] && at - bit >= 0.5 ? -level : level) - smooth);
            sound[i] = smooth * loudness + (float)(random.NextDouble() * 2 - 1) * noise;
        }
        return sound;
    }

    private static bool[] Bits(TimecodeValue t, bool drops)
    {
        var bits = new bool[80];
        void Put(int value, int at, int count) { for (int i = 0; i < count; i++) bits[at + i] = (value >> i & 1) == 1; }
        foreach (var (value, at, tens) in new[] { (t.Frames, 0, 2), (t.Seconds, 16, 3), (t.Minutes, 32, 3), (t.Hours, 48, 2) })
        {
            Put(value % 10, at, 4);
            Put(value / 10, at + 8, tens);
        }
        bits[10] = drops;
        Put(0b1011_1111_1111_1100, 64, 16);
        return bits;
    }
}

public sealed class TimecodeTests
{
    private const long Start = 5_000_000_000;
    private static int Number(int h, int m, int s, int f, TimecodeRate rate) => new TimecodeValue(h, m, s, f).Number(rate);

    [Fact]
    public void Drop_frame_skips_two_numbers_most_minutes()
    {
        var df = TimecodeRate.Fps2997Df;
        Assert.Equal(107892, Number(1, 0, 0, 0, df));
        foreach (var (h, m, s, f) in new[] { (0, 0, 59, 29), (0, 1, 0, 2), (0, 10, 0, 0), (23, 59, 59, 29) })
            Assert.Equal(new(h, m, s, f), TimecodeValue.At(Number(h, m, s, f, df), df));
        Assert.Equal("00:01:00;02", TimecodeValue.At(Number(0, 0, 59, 29, df) + 1, df).Text(df));
        Assert.Equal("23:59:59:24", TimecodeValue.At(-1, TimecodeRate.Fps25).Text(TimecodeRate.Fps25));
        Assert.Equal("00:00:00:00", TimecodeValue.At(TimecodeValue.FramesPerDay(df), df).Text(TimecodeRate.Fps30));
    }

    private static (MidiTimecode Timecode, long End) Play(int first, int bits, double speed, double seconds, double late = 0)
    {
        var timecode = new MidiTimecode();
        var random = new Random(3);
        long at = Start;
        foreach (var (message, time) in TimecodeSignal.Midi(first, bits, speed, seconds)) timecode.Hear(message, at = Start + (long)((time + random.NextDouble() * late) * 1e9));
        return (timecode, at);
    }

    [Fact]
    public void Midi_timecode_counts_and_then_stops()
    {
        int first = Number(1, 2, 3, 4, TimecodeRate.Fps25);
        var (timecode, end) = Play(first, 1, 25, 1);
        var now = timecode.Read(end);
        Assert.Equal((TimecodeStatus.Locked, TimecodeRate.Fps25), (now.Status, now.Rate));
        Assert.Equal(first + (end - Start) / 1e9 * 25, now.Position, 0.01);
        Assert.Equal(first + 1 + (end - Start) / 1e9 * 25, timecode.Read(end + 40_000_000).Position, 0.01);

        var after = timecode.Read(end + 1_000_000_000);
        Assert.Equal((TimecodeStatus.Stopped, "01:02:04:04"), (after.Status, after.Text));
        // A jump while stopped.
        timecode.Hear([0xF0, 0x7F, 0x7F, 1, 1, 0x20 | 10, 20, 30, 12, 0xF7], end + 2_000_000_000);
        Assert.Equal((TimecodeStatus.Stopped, "10:20:30:12"), (timecode.Read(end + 3_000_000_000).Status, timecode.Read(end + 3_000_000_000).Text));
        Assert.Equal(TimecodeStatus.NoSignal, new MidiTimecode().Read(end).Status);
    }

    [Theory]
    [InlineData(0, 24000 / 1001.0, "23.976 fps")]
    [InlineData(0, 24, "24 fps")]
    [InlineData(2, 30000 / 1001.0, "29.97 fps DF")]
    [InlineData(3, 30000 / 1001.0, "29.97 fps NDF")]
    [InlineData(3, 30, "30 fps")]
    public void The_speed_tells_the_pulled_down_rates_apart(int bits, double speed, string name)
    {
        var (timecode, end) = Play(108000, bits, speed, 4, late: 0.004);
        Assert.Equal(name, timecode.Read(end).Rate!.Name);
        Assert.Equal(108000 + (end - Start) / 1e9 * speed, timecode.Read(end).Position, 0.2);
    }

    [Fact]
    public void Only_a_whole_timecode_counts_as_one()
    {
        Assert.False(MidiTimecode.Completes([0xF1, 0x04]));
        Assert.True(MidiTimecode.Completes([0xF1, 0x00, 0xF1, 0x72]));
        Assert.True(MidiTimecode.Completes([0x90, 0x3C, 0x7F, 0xF1, 0x70]));
        Assert.True(MidiTimecode.Completes([0xF0, 0x7F, 0x7F, 1, 1, 0x21, 0, 0, 0, 0xF7]));
        Assert.False(MidiTimecode.Completes([0xF1]));
    }

    private static AudioTimecode Listen(float[] sound, double rate = 48000)
    {
        var timecode = new AudioTimecode(rate);
        for (int i = 0; i < sound.Length; i += 512) timecode.Hear(sound.AsSpan(i, Math.Min(512, sound.Length - i)), Start + (long)(i / rate * 1e9));
        return timecode;
    }

    [Theory]
    [InlineData(24, 24, 48000, 0.5f, 0)]
    [InlineData(25, 25, 44100, 0.01f, 0.0015f)]
    [InlineData(29, 30000 / 1001.0, 48000, 0.5f, 0)]
    [InlineData(30, 30, 96000, 0.5f, 0.08f)]
    public void Audio_timecode_is_read_at_every_rate(int kind, double speed, double rate, float loudness, float noise)
    {
        var numbering = kind switch { 24 => TimecodeRate.Fps24, 25 => TimecodeRate.Fps25, 29 => TimecodeRate.Fps2997Df, _ => TimecodeRate.Fps30 };
        int first = Number(0, 59, 59, 10, numbering);
        var timecode = Listen(TimecodeSignal.Sound(Enumerable.Range(first, 50), numbering, speed, rate, loudness, noise), rate);
        var now = timecode.Read(Start + 1_500_000_000);
        Assert.Equal((TimecodeStatus.Locked, numbering), (now.Status, now.Rate));
        Assert.Equal(first + 1.5 * speed, now.Position, 0.05);
    }

    [Fact]
    public void Audio_timecode_jumps_stops_and_starts_again()
    {
        var fps = TimecodeRate.Fps25;
        float[] sound = [.. TimecodeSignal.Sound([.. Enumerable.Range(100, 50), .. Enumerable.Range(5000, 50)], fps, 25, silence: 0.5)];
        long end = Start + (long)(sound.Length / 48000.0 * 1e9);
        var timecode = Listen(sound);
        var stopped = timecode.Read(end);
        Assert.Equal(TimecodeStatus.Stopped, stopped.Status);
        Assert.Equal(5050, stopped.Position, 1.0);
        var again = Listen([.. sound, .. TimecodeSignal.Sound(Enumerable.Range(9000, 30), fps, 25)]);
        Assert.Equal(9030, again.Read(end + 1_200_000_000).Position, 0.1);

        // Slow and fast playback, and sound that isn't timecode.
        foreach (double speed in new[] { 0.5, 2 })
        {
            var found = new List<int>();
            new AudioTimecodeDecoder(48000).Hear(TimecodeSignal.Sound(Enumerable.Range(2000, 40), fps, 25 * speed), f => found.Add(f.Value.Number(fps)));
            Assert.True(found.Count >= 38, $"{found.Count} at {speed}");
            Assert.Equal(Enumerable.Range(found[0], found.Count), found);
        }
        var random = new Random(1);
        new AudioTimecodeDecoder(48000).Hear([.. Enumerable.Range(0, 48000).Select(_ => (float)random.NextDouble() * 0.6f - 0.3f)], _ => Assert.Fail("Noise isn't timecode."));
    }

    // DAWs

    private static byte[] Hui(string text) => [0xF0, 0, 0, 0x66, 5, 0, 0x11, .. text.PadRight(8)[..8].Reverse().Select(c => char.IsAsciiDigit(c) ? (byte)(c - '0') : (byte)0x20), 0xF7];

    [Fact]
    public void Reads_a_hui_counter()
    {
        var hui = new HuiListener();
        Assert.Null(hui.Counter([0xF0, 0, 0, 0x66, 5, 0, 0x10, 8, 0x20, 0x20, 0xF7]));
        Assert.Equal("56 10 10", hui.Counter(Hui("56:10:10")));
        // Digits on the left go dark for a moment while it counts.
        Assert.Equal("56 10 10", hui.Counter(Hui(" 6:10:10")));
        // A short message is the first digits, with a dot after the second.
        Assert.Equal("6 10 1.2", hui.Counter([0xF0, 0, 0, 0x66, 5, 0, 0x11, 2, 0x11, 0xF7]));
        Assert.True(hui.Lights([0xB0, 0x0C, 0x0E, 0xB0, 0x2C, 0x44]));
        Assert.False(hui.Lights([0xB0, 0x2C, 0x44]));
        Assert.True(hui.Lit[DawCommand.Play]);
        Assert.True(hui.Lights([0xB0, 0x0C, 0x16, 0xB0, 0x2C, 0x42]));
        Assert.Equal(DawCounterKind.BarsBeats, hui.Mode);
    }

    [Fact]
    public void Reads_a_mackie_counter_once_every_digit_is_known()
    {
        var mcu = new McuListener();
        const string digits = " 4204  120";
        for (int i = 9; i > 0; i--) Assert.Null(mcu.Counter([0xB0, (byte)(0x40 + i), digits[9 - i] == ' ' ? (byte)0 : (byte)digits[9 - i]]));
        Assert.Equal("42.04.120", mcu.Counter([0xB0, 0x40, (byte)'0']));
        Assert.True(mcu.Lights([0x90, 0x5E, 0x7F]));
        Assert.True(mcu.Lit[DawCommand.Play]);
        Assert.True(mcu.Lights([0x80, 0x5E, 0]));
        Assert.False(mcu.Lit[DawCommand.Play]);
    }

    [Theory]
    [InlineData("56|10|120", "56.10.120", DawCounterKind.BarsBeats)]
    [InlineData("01:02:03:04", "01:02:03:04", DawCounterKind.Timecode)]
    [InlineData("-1:02:03", "-1:02:03", DawCounterKind.Clock)]
    [InlineData("100+12", "100+12", DawCounterKind.FeetFrames)]
    [InlineData("Loop Start", "Loop Start", DawCounterKind.Unknown)]
    [InlineData("01020304", "01020304", DawCounterKind.Unknown)]
    [InlineData("1:99:00", "1:99:00", DawCounterKind.Unknown)]
    public void Tells_what_a_counter_counts(string raw, string text, DawCounterKind kind) => Assert.Equal(new DawCounter(text, kind), DawCounter.Read(raw, null));

    [Fact]
    public void Eight_digits_are_timecode_when_the_daw_says_so() => Assert.Equal(new DawCounter("01:02:03:04", DawCounterKind.Timecode), DawCounter.Read("01020304", DawCounterKind.Timecode));

    [Fact]
    public void Buttons_send_what_each_kind_of_daw_expects()
    {
        Assert.Equal([[0xB0, 0x0F, 0x0E], [0xB0, 0x2F, 0x44]], DawMessages.Press(DawCommand.Play, DawProtocol.Hui));
        Assert.Equal([[0xB0, 0x0F, 0x0E], [0xB0, 0x2F, 0x04]], DawMessages.Release(DawCommand.Play, DawProtocol.Hui));
        Assert.Equal([[0x90, 0x5F, 0x7F]], DawMessages.Press(DawCommand.Record, DawProtocol.Mcu));
        Assert.Equal([[0xF0, 0x7F, 0x7F, 6, 1, 0xF7]], DawMessages.Press(DawCommand.Stop, DawProtocol.Mmc));
        Assert.Empty(DawMessages.Release(DawCommand.Stop, DawProtocol.Mmc));
        Assert.Equal(DawProtocol.Mmc, DawMessages.Protocol(DawProfile.ProTools, false, true));
        Assert.Equal(DawProtocol.Hui, DawMessages.Protocol(DawProfile.Generic, false, true));
        Assert.Equal("logicProHUI", DawProfile.From("logicPro").Id);
    }

    [Fact]
    public void Says_how_the_link_is()
    {
        Assert.Equal(DawLink.Connected, DawStatus.Link(true, true, true, null));
        Assert.Equal(DawLink.Paused, DawStatus.Link(false, true, true, null));
        Assert.Equal(DawLink.Stale, DawStatus.Link(false, true, false, null));
        Assert.Equal(DawLink.Disconnected, DawStatus.Link(false, false, false, null));
        Assert.Equal(DawLink.Paused, DawStatus.Link(false, true, true, true));
        Assert.Equal(DawLink.Connected, DawStatus.Link(false, false, false, true));
        Assert.Equal(DawLink.Stale, DawStatus.Link(false, true, true, false));
        Assert.Equal(DawLink.Connected, DawStatus.Link(true, true, false, false));

        Assert.Equal(DawRecording.Armed, DawStatus.Record(false, TimeSpan.FromSeconds(0.5), false, true));
        Assert.Equal(DawRecording.Off, DawStatus.Record(false, TimeSpan.FromSeconds(1.5), false, true));
        Assert.Equal(DawRecording.On, DawStatus.Record(true, null, true, true));
        Assert.Equal(DawRecording.On, DawStatus.Record(true, null, false, false));
        Assert.Equal(["recordStopped", "stopped"], DawStatus.Events(DawPhase.Recording, DawPhase.Stopped));
        Assert.Equal(["playStarted", "recordStarted"], DawStatus.Events(DawPhase.Stopped, DawPhase.Recording));
    }

    [Fact]
    public void Settings_from_an_old_version_move_to_their_new_name()
    {
        var module = new ModuleModel(new JsonObject { ["kind"] = new JsonObject { ["type"] = "proToolsTransport" }, ["proToolsTransportConfig"] = new JsonObject { ["dawType"] = "proTools", ["showTimer"] = false } });
        Assert.Equal((DawProfile.ProTools, false), (DawTransportSettings.From(module).Daw, DawTransportSettings.From(module).ShowsCounter));
        DawTransportSettings.Edit(module)["showHeader"] = false;
        Assert.Null(module.Json["proToolsTransportConfig"]);
        Assert.Equal((false, false), (DawTransportSettings.From(module).ShowsTitle, DawTransportSettings.From(module).ShowsCounter));
    }
}
