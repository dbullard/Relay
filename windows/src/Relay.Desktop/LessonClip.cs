using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Animation;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Styling;
using SkiaSharp;

namespace Relay.Desktop;

/// <summary>
/// A lesson's recording, played as a silent loop. The clips are animated WebP pictures, so nothing has to be installed
/// to play them. With Windows' animation effects off, a clip waits for Play.
/// </summary>
public sealed class LessonClip : Border
{
    private readonly Image picture = new() { Stretch = Stretch.Uniform };
    private readonly Panel layers = new();
    private readonly Action finished;
    private readonly byte[]? file;
    private readonly Button? button;
    private bool isPlaying, isRunning, isShown;
    private int frame;

    /// <param name="finished">Runs each time the clip has played to its end.</param>
    public LessonClip(LearnLesson lesson, Action finished)
    {
        this.finished = finished;
        (Background, CornerRadius, ClipToBounds, Child) = (Brushes.Black, new(10), true, layers);
        AutomationProperties.SetName(this, lesson.ClipDescription);
        RenderOptions.SetBitmapInterpolationMode(picture, BitmapInterpolationMode.HighQuality);
        layers.Children.Add(picture);
        // A line inside the edge, so a dark clip doesn't run into a dark window.
        layers.Children.Add(new Border { BorderBrush = OnBlack.White(0.1), BorderThickness = new(1), CornerRadius = new(10), IsHitTestVisible = false });
        var address = new Uri($"avares://Relay/Assets/Learn/{lesson.Id}.webp");
        if (!AssetLoader.Exists(address))
        {
            var words = OnBlack.Column(8, OnBlack.Icon(Icons.PlaySquare, 26, OnBlack.Tertiary), OnBlack.Text("No recording for this lesson yet", 13, 400, OnBlack.Secondary));
            (words.HorizontalAlignment, words.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
            layers.Children.Add(words);
            return;
        }
        using (var stream = AssetLoader.Open(address))
        {
            using var copy = new MemoryStream();
            stream.CopyTo(copy);
            file = copy.ToArray();
        }
        button = OnBlack.Button(new Panel(), () => Play(!isPlaying), "Pause", 15, new SolidColorBrush(Colors.Black, 0.55));
        (button.Width, button.Height, button.Padding, button.Margin, button.HorizontalAlignment, button.VerticalAlignment, button.BorderBrush, button.BorderThickness) =
            (30, 30, default, new(16), HorizontalAlignment.Right, VerticalAlignment.Bottom, OnBlack.White(0.18), new(1));
        layers.Children.Add(button);
        Play(!Motion.IsReduced);
    }

    protected override Size MeasureOverride(Size available)
    {
        // Keeps its shape before the first picture is there.
        var size = new Size(available.Width, available.Width * 10 / 16);
        base.MeasureOverride(size);
        return size;
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        isShown = true;
        Run();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        isShown = false;
        base.OnDetachedFromVisualTree(e);
    }

    private void Play(bool play)
    {
        isPlaying = play;
        button!.Content = OnBlack.Icon(play ? Icons.Pause : Icons.Play, 12, Brushes.White, filled: true);
        ToolTip.SetTip(button, play ? "Pause" : "Play");
        AutomationProperties.SetName(button, play ? "Pause clip" : "Play clip");
        if (play) Run();
    }

    /// <summary>Plays until it's paused or the lesson goes away. A paused clip still shows the picture it's at.</summary>
    private async void Run()
    {
        if (isRunning || !isShown || file is null) return;
        isRunning = true;
        try
        {
            using var frames = await Task.Run(() => Frames.Open(file));
            if (frames is null) return;
            var screen = new WriteableBitmap(new(frames.Width, frames.Height), new(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
            frame %= frames.Count;
            var clock = Stopwatch.StartNew();
            do
            {
                // Each picture is drawn over the last, away from the window's own thread.
                int at = frame;
                await Task.Run(() => frames.Draw(at));
                if (!isShown) return;
                using (var to = screen.Lock()) frames.CopyTo(to);
                picture.Source = screen;
                picture.InvalidateVisual();
                if (!isPlaying) return;
                var left = frames.Duration(at) - clock.Elapsed;
                if (left > TimeSpan.Zero) await Task.Delay(left);
                clock.Restart();
                if (!isShown || !isPlaying) return;
                frame = (at + 1) % frames.Count;
                if (frame == 0) finished();
            }
            while (isShown);
        }
        finally
        {
            isRunning = false;
            // Play was pressed again, or the lesson came back, while this was ending.
            if (isPlaying && isShown && picture.Source is not null) Avalonia.Threading.Dispatcher.UIThread.Post(Run);
        }
    }

    /// <summary>Reads the pictures of an animated WebP, one at a time.</summary>
    private sealed class Frames(SKCodec codec) : IDisposable
    {
        private readonly SKBitmap picture = new(new SKImageInfo(codec.Info.Width, codec.Info.Height, SKColorType.Bgra8888, SKAlphaType.Premul));
        private readonly SKCodecFrameInfo[] frames = codec.FrameInfo;
        private int drawn = -1;

        public int Width => picture.Width;
        public int Height => picture.Height;
        public int Count => Math.Max(1, frames.Length);
        public TimeSpan Duration(int at) => TimeSpan.FromMilliseconds(at < frames.Length ? Math.Max(10, frames[at].Duration) : 1000);

        public static Frames? Open(byte[] file) => SKCodec.Create(new SKMemoryStream(file)) is { } codec ? new(codec) : null;

        public void Draw(int at)
        {
            // The one before is still in the picture. Without it, the codec starts from the last whole one.
            bool follows = at > 0 && drawn == at - 1;
            codec.GetPixels(picture.Info, picture.GetPixels(), follows ? new SKCodecOptions(at, at - 1) : new SKCodecOptions(at));
            drawn = at;
        }

        public unsafe void CopyTo(ILockedFramebuffer to)
        {
            for (int y = 0; y < Height; y++)
                Buffer.MemoryCopy((byte*)picture.GetPixels() + y * picture.RowBytes, (byte*)to.Address + y * to.RowBytes, to.RowBytes, Width * 4);
        }

        public void Dispose()
        {
            picture.Dispose();
            codec.Dispose();
        }
    }
}

/// <summary>Movement that only draws the eye, which Windows can turn off under Accessibility › Visual effects.</summary>
internal static partial class Motion
{
    [LibraryImport("user32.dll", EntryPoint = "SystemParametersInfoW")]
    private static partial int SystemParametersInfo(uint action, uint number, out int value, uint update);

    /// <summary>For tests, which run on computers with either setting.</summary>
    internal static bool? Reduced { get; set; }

    public static bool IsReduced => Reduced ?? (OperatingSystem.IsWindows() && SystemParametersInfo(0x1042, 0, out int isOn, 0) != 0 && isOn == 0);

    /// <summary>Plays a change from one keyframe to another, unless movement is off.</summary>
    public static void Play(Animatable target, TimeSpan length, int times, params (Setter From, Setter To)[] changes)
    {
        if (IsReduced) return;
        var (from, to) = (new KeyFrame { Cue = new(0) }, new KeyFrame { Cue = new(1) });
        foreach (var change in changes)
        {
            from.Setters.Add(change.From);
            to.Setters.Add(change.To);
        }
        _ = new Animation
        {
            Duration = length, IterationCount = new((ulong)times), Easing = new Avalonia.Animation.Easings.CubicEaseOut(), Children = { from, to },
        }.RunAsync(target);
    }
}
