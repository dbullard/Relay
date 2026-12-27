using System.Collections.Concurrent;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>NDI sources that send a plain picture.</summary>
public sealed class FakeNdi : INdi
{
    public string? Problem { get; set; }

    /// <summary>Each source, and whether it's sending pictures.</summary>
    public ConcurrentDictionary<string, bool> OnAir { get; } = [];
    public ConcurrentQueue<string> Opened { get; } = [];
    public (int Width, int Height) Size { get; set; } = (320, 180);
    public IReadOnlyList<NdiSource> Find() => [.. OnAir.Keys.Select(k => new NdiSource(k, "10.0.0.9:5961"))];

    public INdiReceiver? Open(string name, string? url)
    {
        Opened.Enqueue($"{name} {url}".Trim());
        return new Receiver(this, name);
    }

    private sealed class Receiver(FakeNdi ndi, string name) : INdiReceiver
    {
        private int sent;
        public int Connections => ndi.OnAir.ContainsKey(name) ? 1 : 0;
        public void Dispose() { }

        public NdiRead Read(NdiFrameHandler handler)
        {
            Thread.Sleep(1);
            if (!ndi.OnAir.TryGetValue(name, out bool sends)) return sent > 0 ? NdiRead.Lost : NdiRead.Nothing;
            if (!sends) return NdiRead.Nothing;
            // Rows padded, as real ones can be. Orange, a little lighter each time.
            var (width, height) = ndi.Size;
            int stride = width * 4 + 16;
            var pixels = new byte[stride * height];
            for (int y = 0; y < height; y++)
                for (int x = 0; x < width; x++) (pixels[y * stride + x * 4], pixels[y * stride + x * 4 + 1], pixels[y * stride + x * 4 + 2], pixels[y * stride + x * 4 + 3]) = (20, 120, 230, 255);
            sent++;
            handler(new(width, height, 29.97, stride, pixels));
            return NdiRead.Frame;
        }
    }
}

public sealed class NdiTests
{
    private readonly FakeNdi ndi = new();
    private DateTimeOffset now = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero);

    private NdiStream Stream(NdiQuality quality = NdiQuality.Preview) => new(ndi, "STAGE (Output 1)", () => "10.0.0.9:5961", quality, () => now, (_, stop) => Task.Delay(2, stop));

    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 600 && !done(); i++) await Task.Delay(5);
        Assert.True(done());
    }

    [Fact]
    public async Task Keeps_pictures_no_faster_than_the_quality_asks()
    {
        ndi.OnAir["STAGE (Output 1)"] = true;
        using var stream = Stream(NdiQuality.Poster);
        await Until(() => stream.Status.HasPicture);
        await Task.Delay(40, TestContext.Current.CancellationToken);
        Assert.Equal((NdiState.Connected, 1L, 320, 180), (stream.Status.State, stream.Status.Frame, stream.Status.Width, stream.Status.Height));
        now = now.AddSeconds(1);
        await Until(() => stream.Status.Frame == 2);
        int length = 0;
        stream.Copy(1, (_, pixels) => length = pixels.Length);
        // The padding at the end of each row is gone.
        Assert.Equal(320 * 180 * 4, length);
        stream.Copy(2, (_, _) => Assert.Fail("Nothing new to copy"));
    }

    [Fact]
    public async Task Says_when_a_source_is_lost_and_finds_it_again()
    {
        ndi.OnAir["STAGE (Output 1)"] = true;
        using var stream = Stream();
        await Until(() => stream.Status.HasPicture);
        ndi.OnAir.Clear();
        await Until(() => !stream.Status.HasPicture && stream.Status.Failures > 3);
        ndi.OnAir["STAGE (Output 1)"] = true;
        await Until(() => stream.Status is { State: NdiState.Connected, Failures: 0, HasPicture: true });
        Assert.Equal("STAGE (Output 1) 10.0.0.9:5961", ndi.Opened.First());
    }

    [Fact]
    public async Task Runs_two_streams_at_most()
    {
        var video = new NdiVideo(ndi, () => now, (_, stop) => Task.Delay(2, stop));
        ndi.OnAir["B"] = ndi.OnAir["a"] = false;
        await video.Refresh();
        Assert.Equal(["a", "B"], video.Sources.Select(s => s.Name));
        var first = video.Hold("a", NdiQuality.Live)!;
        using var second = video.Hold("B", NdiQuality.Live);
        using var shared = video.Hold("a", NdiQuality.Live);
        Assert.Same(first.Value, shared!.Value);
        Assert.Null(video.Hold("a", NdiQuality.Poster));
        first.Dispose();
        Assert.False(video.HasRoom);
        shared.Dispose();
        using var third = video.Hold("a", NdiQuality.Poster);
        Assert.NotNull(third);
    }
}

public sealed partial class WindowTests
{
    [AvaloniaFact]
    public async Task Ndi_tiles_show_video_and_say_when_it_stops()
    {
        ndi.OnAir["STAGE (Output 1)"] = true;
        window.New(1920, 1080);
        AddTile("Video", 40, 60, 640, 400, Kind(ModuleModel.CreateNdi(), ("sourceID", "STAGE (Output 1)"), ("sourceName", "STAGE (Output 1)")));
        AddTile("Second", 720, 60, 400, 300, Kind(ModuleModel.CreateNdi(), ("sourceID", "LOBBY (Output 1)")));
        AddTile("Third", 1160, 60, 400, 300, Kind(ModuleModel.CreateNdi(), ("sourceID", "STAGE (Output 2)")));
        AddTile("Empty", 720, 400, 400, 300, ModuleModel.CreateNdi());
        DrawTiles();
        await Until(() => Shows("320x180") && Shows("29.97"));
        Assert.True(Shows("No Source Selected"));
        Assert.True(Shows("Two NDI modules are already active on this tab."));
        await Until(() => Shows("Source Unavailable"));
        Snapshot("ndi-tiles");
        var picture = window.GetVisualDescendants().OfType<Image>().First(i => i.IsEffectivelyVisible && i.Source is Avalonia.Media.Imaging.WriteableBitmap);
        Assert.Equal(new Avalonia.Size(320, 180), picture.Source!.Size);
        // Nothing for a while: the last picture dims.
        ndi.OnAir["STAGE (Output 1)"] = false;
        await Task.Delay(30, TestContext.Current.CancellationToken);
        gear.Now = gear.Now.AddSeconds(5);
        await Until(() => Shows("Stale"));
        ndi.OnAir.TryRemove("STAGE (Output 1)", out _);
        await Until(() => !Shows("Stale") && !Shows("320x180"));
    }

    [AvaloniaFact]
    public async Task Ndi_settings_choose_a_source_and_keep_one_that_is_off()
    {
        ndi.OnAir["STAGE (Output 1)"] = true;
        window.New(1920, 1080);
        Session.AddTile(module: Kind(ModuleModel.CreateNdi(), ("sourceID", "LOBBY (Output 1)"), ("sourceName", "LOBBY (Output 1)")));
        OpenSidebar();
        await Until(() => Find<ComboBox>("Source").SelectedItem as string == "LOBBY (Output 1) (not found now)");
        Choose("Source", "STAGE (Output 1)");
        Click(WithText("Poster"));
        var settings = Session.SelectedTile!.Modules[0].Settings;
        Assert.Equal(("STAGE (Output 1)", "STAGE (Output 1)", "poster", 1), (settings.Str("sourceID"), settings.Str("sourceName"), settings.Str("qualityTier"), settings.Int("fpsCap")));
        await Until(() => Shows("320x180"));
        Snapshot("ndi-settings");
    }

    [AvaloniaFact]
    public void Ndi_settings_say_when_the_runtime_is_missing()
    {
        ndi.Problem = "The NDI runtime isn’t installed on this PC.";
        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateNdi());
        OpenSidebar();
        Assert.True(Shows("NDI Unavailable"));
        Assert.False(Shows("FPS CAP"));
        Snapshot("ndi-unavailable");
        Click(WithText("Get the NDI runtime…"));
        Assert.Equal("ndi.link", opened!.Host);
    }
}
