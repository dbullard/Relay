using System.Globalization;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

public sealed class AudioTests : IDisposable
{
    private readonly FakeGear gear = new();
    private readonly FakeAudio audio;
    private readonly string folder = Directory.CreateTempSubdirectory("relay-audio").FullName;
    private static readonly double Rms = Math.Sqrt(0.5);

    public AudioTests() => audio = new(gear);
    public void Dispose() => Directory.Delete(folder, true);

    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 600 && !done(); i++) await Task.Delay(5);
        Assert.True(done());
    }

    private async Task<AudioMonitor> Listen(double calibration = 0)
    {
        var input = AudioInput.Create("Front of House");
        input.Calibration = calibration;
        var monitor = new AudioMonitor(input, audio, () => gear.Now);
        await Until(() => audio.Open.Count == 1);
        return monitor;
    }

    private static double[] Sine(double hz, double rate, int count) => [.. Enumerable.Range(0, count).Select(i => Math.Sin(2 * Math.PI * hz * i / rate))];

    [Theory]
    // The weightings of IEC 61672-1, table 3, and its class 1 tolerances with a little to spare.
    [InlineData(31.5, -39.4, -3.0, 1.5)]
    [InlineData(63, -26.2, -0.8, 1.0)]
    [InlineData(125, -16.1, -0.2, 1.0)]
    [InlineData(1000, 0, 0, 0.1)]
    [InlineData(4000, 1.0, -0.8, 0.8)]
    [InlineData(8000, -1.1, -3.0, 1.5)]
    public void Weighting_follows_the_standard(double hz, double a, double c, double tolerance)
    {
        foreach (double rate in new[] { 44100.0, 48000, 96000 })
        {
            var meter = new SplMeterDsp(rate);
            var block = meter.Process([.. Sine(hz, rate, (int)rate * 6).Select(s => (float)s)]);
            Assert.Equal(-3.01, block.ZSlow, 0.05);
            Assert.InRange(block.ASlow - block.ZSlow - a, -tolerance, tolerance);
            Assert.InRange(block.CSlow - block.ZSlow - c, -tolerance, tolerance);
        }
        Assert.InRange(Weighting.At("a", hz) - a, -0.2, 0.2);
        Assert.InRange(Weighting.At("c", hz) - c, -0.2, 0.2);
    }

    [Fact]
    public async Task A_tone_reads_the_same_on_the_meter_and_the_analyzer()
    {
        using var monitor = await Listen(100);
        var bands = new RtaBands("thirdOct", 20, 20000);
        using var listening = monitor.Listen("thirdOct", s => { if (s is not null) bands.Add(s, false, 20, s.Calibration, "z"); });
        audio.Tone(1000, 0.1, 3);
        Assert.Equal(100 - 23.01, monitor.Reading!.ZFast, 0.1);
        Assert.Equal(100 - 23.01, monitor.Reading.AFast, 0.15);
        Assert.Equal(-20, monitor.Reading.RawPeak, 0.05);
        int band = bands.Centers.ToList().FindIndex(c => Math.Abs(c - 1000) < 1);
        Assert.Equal(100 - 23.01, bands.Levels[band], 0.3);
        Assert.True(bands.Levels[band - 3] < 40 && bands.Levels[band + 3] < 40);

        // A held peak comes down at its own pace after the tone.
        audio.Tone(1000, 0, 1);
        Assert.InRange(bands.Peaks[band], 55, 60);
        Assert.True(bands.Levels[band] < 50);
    }

    [Fact]
    public async Task An_average_covers_the_whole_window_and_a_loudest_moment_is_kept()
    {
        using var monitor = await Listen();
        var module = new ModuleModel(ModuleModel.CreateSplMeter());
        (module.Settings["weighting"], module.Settings["averagingEnabled"], module.Settings["averagingWindowSeconds"]) = ("z", true, 10);
        var meter = new SplMeter();
        meter.Use(SplMeterSettings.From(module));
        monitor.Measured += meter.Hear;
        audio.Tone(1000, 1, 2);
        audio.Tone(1000, 0, 7.8);
        // Two of ten seconds at full scale.
        Assert.Equal(-3.01 + 10 * Math.Log10(2 / 9.8), meter.Level, 0.15);
        Assert.Equal(0.98, meter.Progress, 0.02);
        Assert.Equal(-3.01, meter.Max, 0.1);
        Assert.Equal("dBZ Fast • Avg 10s", SplMeterSettings.From(module).Label);
        audio.Tone(1000, 0, 1);
        Assert.InRange(meter.Progress, 0, 0.1);
        Assert.InRange(meter.Graph().Count, 100, 115);

        var rows = meter.Csv(gear.Now, true, true).Split('\n');
        Assert.Equal("timestamp_iso,spl,peak,raw_dbfs,raw_peak_dbfs", rows[2]);
        Assert.InRange(rows.Length, 100, 115);
        meter.Reset();
        Assert.True(double.IsNaN(meter.Max));
        Assert.Empty(meter.History());
    }

    [Fact]
    public async Task A_device_that_goes_quiet_is_lost_and_tried_again()
    {
        using var monitor = await Listen();
        var heard = new List<bool>();
        monitor.Measured += r => heard.Add(r.IsLost);
        audio.Tone(1000, 0.5, 0.1);
        audio.Refusal = "This device isn't connected.";
        gear.Now += TimeSpan.FromSeconds(3);
        monitor.Check();
        await Until(() => monitor.Failure is not null);
        Assert.Equal(1, heard.Count(lost => lost));
        Assert.True(monitor.Reading!.IsLost);
        audio.Refusal = null;
        gear.Now += TimeSpan.FromSeconds(3);
        await Until(() => { monitor.Check(); return audio.Open.Count == 1; });
        audio.Tone(1000, 0.5, 0.1);
        Assert.False(monitor.Reading!.IsLost);
        Assert.Null(monitor.Failure);

        // Another channel reopens the device; another calibration doesn't.
        int before = audio.Opened;
        var input = AudioInput.Create("x");
        input.Calibration = 90;
        monitor.Update(input);
        input.Channel = 3;
        monitor.Update(input);
        await Until(() => audio.Open.Any(o => o.Channel == 3) && audio.Open.Count == 1);
        Assert.Equal(before + 1, audio.Opened);
    }

    [Fact]
    public async Task Every_input_is_logged_to_its_own_file()
    {
        var saved = new Connections();
        foreach (var (name, calibration) in new[] { ("Front of House", 100.0), ("Balcony/L", 0) })
        {
            var input = AudioInput.Create(name);
            input.Calibration = calibration;
            saved.Put(AudioInput.Kind, input);
        }
        var monitors = new Shared<string, AudioMonitor>(id => new(saved.AudioInput(id)!, audio, () => gear.Now));
        var log = new SplLogging(saved, monitors, Path.Combine(folder, "logs"), () => gear.Now);
        // A folder that can't be: a file is in its way.
        string taken = Path.Combine(folder, "taken");
        File.WriteAllText(taken, "");
        log.Choose(taken);
        Assert.True(log.Start());
        Assert.Contains("instead", log.Notice);
        await Until(() => audio.Open.Count == 2);
        audio.Tone(1000, 1, 3.5);
        Assert.True(log.WasLogging);
        log.Stop();
        await Until(() => audio.Open.Count == 0);
        Assert.False(log.WasLogging);

        var files = Directory.GetFiles(Path.Combine(folder, "logs")).Order(StringComparer.Ordinal).ToList();
        Assert.Equal(2, files.Count);
        Assert.StartsWith("SPL-Balcony-L-", Path.GetFileName(files[0]));
        var lines = File.ReadAllLines(files[1]);
        Assert.Contains("# Calibration Offset dB: 100.00", lines);
        var names = lines.First(l => l.StartsWith("timestamp_iso", StringComparison.Ordinal)).Split(',');
        var rows = lines.Where(l => l.StartsWith("20", StringComparison.Ordinal)).Select(l => l.Split(',')).ToList();
        Assert.Equal(3, rows.Count);
        double Value(string name) => double.Parse(rows[^1][Array.IndexOf(names, name)], CultureInfo.InvariantCulture);
        Assert.All(rows, r => Assert.Equal(names.Length, r.Length));
        Assert.Equal(96.99, Value("leq_z"), 0.05);
        Assert.Equal(-3.01, Value("raw_dbfs"), 0.05);
        Assert.Equal(0, Value("raw_peak_dbfs_max_hold"), 0.05);
    }

    [Fact]
    public void Samples_are_read_in_every_format_a_device_sends()
    {
        float[] samples = [];
        // Two channels of 16 bits, then of 24.
        Assert.Equal(2, PcmSamples.Read([0, 0, 0, 0x40, 0, 0, 0, 0xC0], 16, false, 2, 1, ref samples));
        Assert.Equal([0.5f, -0.5f], samples[..2]);
        Assert.Equal(1, PcmSamples.Read([0, 0, 0x40, 0, 0, 0xC0], 24, false, 2, 1, ref samples));
        Assert.Equal(-0.5f, samples[0]);
        Assert.Equal(1, PcmSamples.Read(BitConverter.GetBytes(0.25f), 32, true, 1, 9, ref samples));
        Assert.Equal(0.25f, samples[0]);
        Assert.Equal(1, PcmSamples.Read(BitConverter.GetBytes(1 << 29), 32, false, 1, 0, ref samples));
        Assert.Equal(0.25f, samples[0]);
    }

    [Fact]
    public void A_range_in_dB_SPL_follows_the_calibration()
    {
        var o = new JsonObject { ["levelScale"] = "dbfs", ["dBRangeLow"] = -90.0, ["dBRangeHigh"] = 0.0, ["limitWarningDb"] = -12.0 };
        var range = LevelRange.From(o, -60, 100).Switched(100);
        Assert.Equal((10, 100, "dB SPL"), (range.Low, range.High, range.Unit));
        range.Save(o);
        Assert.Equal(88, o.Num("limitWarningDb"));
        var later = LevelRange.From(o, -60, 110);
        Assert.Equal((20, 110), (later.Low, later.High));
        // On a computer without the input it stays as it was saved.
        Assert.Equal((10, 100), (LevelRange.From(o, -60, null).Low, LevelRange.From(o, -60, null).High));
        var back = later.Switched(110);
        Assert.Equal((-90, 0, "dBFS"), (back.Low, back.High, back.Unit));
    }

    [Fact]
    public async Task A_spectrogram_scrolls_down_and_shows_a_tone_where_it_belongs()
    {
        using var monitor = await Listen();
        var picture = new Spectrogram(false);
        picture.Resize(100);
        using var listening = monitor.Listen("twelfthOct", s => { if (s is not null) picture.Add(s, 24, false); });
        audio.Tone(1000, 1, 2);
        audio.Tone(1000, 0, 1);
        var (low, high) = picture.Frequencies;
        double x = Math.Log(1000 / low) / Math.Log(high / low);
        // The last second is silent, and the tone is under it.
        Assert.True(picture.At(x, 0.05) < -100);
        Assert.InRange(picture.At(x, 0.5)!.Value, -4.5, -2.9);
        Assert.True(picture.At(x - 0.1, 0.5) < -60);
        Assert.Null(picture.At(x, 0.95));
        uint[] pixels = [];
        var colors = Spectrogram.Colors(new());
        Assert.Equal((512, 100), picture.Draw(ref pixels, new(false, -90, 0, null), colors));
        Assert.Contains(pixels, p => p >> 16 == 0xFFF9 || (p & 0xFF0000) > 0xE00000);
    }
}
