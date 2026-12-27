using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>An NDI Feed tile's settings.</summary>
public sealed record NdiSettings(string Source, string Name, NdiQuality Quality, bool Fills, bool ShowsOverlay, string LastResolution)
{
    public static NdiSettings From(ModuleModel module)
    {
        var o = module.Settings;
        string id = o.Str("sourceID")?.Trim() ?? "";
        return new(id, o.Str("sourceName")?.Trim() is { Length: > 0 } name ? name : id, NdiQualities.From(o.Str("qualityTier")), o.Str("displayMode") == "fill", o.Bool("showOverlay") ?? true,
            o.Str("lastKnownResolution") ?? "");
    }
}

/// <summary>Video from an NDI source, with its name, quality and how it's doing.</summary>
public sealed class NdiView : GearView
{
    private readonly NdiSettings settings;
    private readonly Image image = new() { HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch };
    private readonly DispatcherTimer frames;
    private Shared<(string, NdiQuality), NdiStream>.Lease? lease;
    private WriteableBitmap? bitmap;
    private long frame;

    public NdiView(ModuleModel module, ModuleContext context) : base(context)
    {
        settings = NdiSettings.From(module);
        image.Stretch = settings.Fills ? Stretch.UniformToFill : Stretch.Uniform;
        // Twice as often as pictures come, so none waits long.
        frames = new(TimeSpan.FromSeconds(0.5 / settings.Quality.Fps()), DispatcherPriority.Render, (_, _) => Paint());
        frames.Stop();
    }

    private bool HasSource => settings.Source.Length > 0;
    private bool IsOverBudget => HasSource && Gear.Ndi.Problem is null && lease is null;
    private NdiStatus? Status => lease?.Value.Status;

    protected override IDisposable? Hold()
    {
        _ = Gear.Ndi.Refresh();
        lease = HasSource && Gear.Ndi.Problem is null ? Gear.Ndi.Hold(settings.Source, settings.Quality) : null;
        if (lease is null) frames.Stop();
        else frames.Start();
        return lease;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        frames.Stop();
        base.OnDetachedFromVisualTree(e);
    }

    // About three pictures late, and never under two seconds.
    private TimeSpan? Late => Status is { LastFrame: { } at } && Gear.Network.Now() - at is var age && age.TotalSeconds > Math.Max(2, 3.0 / settings.Quality.Fps()) ? age : null;

    protected override object Shown()
    {
        // The tab that was open before lets go a moment after this one draws.
        if (IsOverBudget && Gear.Ndi.HasRoom) Dispatcher.UIThread.Post(Reconnect);
        return (Status is { } s ? s with { Frame = 0, LastFrame = null } : null, (int?)Late?.TotalSeconds, IsOverBudget, Gear.Ndi.Problem);
    }

    private void Paint() => lease?.Value.Copy(frame, (status, pixels) =>
    {
        var size = new PixelSize(status.Width, status.Height);
        if (bitmap?.PixelSize != size)
        {
            var old = bitmap;
            image.Source = bitmap = new(size, new(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
            old?.Dispose();
        }
        using (var target = bitmap.Lock())
            for (int y = 0; y < size.Height; y++) Marshal.Copy(pixels, y * size.Width * 4, target.Address + y * target.RowBytes, size.Width * 4);
        frame = status.Frame;
        image.InvalidateVisual();
    });

    protected override Control Draw()
    {
        (image.Parent as Panel)?.Children.Remove(image);
        var status = Status;
        bool hasPicture = status?.HasPicture == true;
        var layers = new Panel { Background = Brushes.Black };
        if (hasPicture)
        {
            Paint();
            layers.Children.Add(image);
        }
        else image.Source = bitmap = null;

        bool away = status is { State: not NdiState.Connected };
        image.Opacity = hasPicture && (away || Late is not null) ? 0.5 : 1;
        if (hasPicture && (away || Late is not null))
            layers.Children.Add(new Border
            {
                Child = StatusBadge(away ? "Reconnecting" : "Stale", Late, false, 11), Background = OnBlack.Solid, CornerRadius = new(99), Padding = new(8, 4),
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            });

        layers.Children.Add(Header());
        // A small tile has no room for both the details and what's wrong.
        if (settings.ShowsOverlay && (hasPicture || Bounds.Height >= 380)) layers.Children.Add(Details(status));
        if (!hasPicture) layers.Children.Add(Message(status));
        return new Border { Child = layers, CornerRadius = new(14), ClipToBounds = true };
    }

    private Border Header()
    {
        var name = OnBlack.Text(settings.Name.Length > 0 ? settings.Name : "NDI Feed", 13, 600, Brushes.White);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var quality = new Border
        {
            Child = OnBlack.Text(settings.Quality.ToString().ToUpperInvariant(), 9.5, 700, OnBlack.White(0.96)), Padding = new(9, 5), CornerRadius = new(99), Background = new SolidColorBrush(Colors.Black, 0.38),
        };
        var title = new DockPanel { HorizontalSpacing = 8, VerticalAlignment = VerticalAlignment.Center, Children = { OnBlack.Icon(Icons.Wireless, 14, Brushes.White), name } };
        return new()
        {
            Child = OnBlack.Split(title, quality), Margin = new(14, 14, 14, 0), Padding = new(12, 8), CornerRadius = new(99), Background = new SolidColorBrush(Color.FromRgb(40, 40, 44), 0.8),
            VerticalAlignment = VerticalAlignment.Top,
        };
    }

    private Border Details(NdiStatus? status)
    {
        var rows = OnBlack.Column(4, Row("Mode", settings.Quality.ToString()), Row("Scale", settings.Fills ? "Fill" : "Fit"), Row("FPS cap", $"{settings.Quality.Fps()}"));
        if (status is { HasPicture: true })
        {
            if (status.Fps > 0) rows.Children.Add(Row("FPS", $"{status.Fps:0.##}"));
            rows.Children.Add(Row("Resolution", $"{status.Width}x{status.Height}"));
        }
        else if (settings.LastResolution.Length > 0) rows.Children.Add(Row("Resolution", settings.LastResolution));
        return new()
        {
            Child = rows, Margin = new(14), Padding = new(14, 12), MaxWidth = 260, CornerRadius = new(14), Background = new SolidColorBrush(Colors.Black, 0.6), IsHitTestVisible = false,
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Bottom,
        };

        static StackPanel Row(string title, string value) => OnBlack.Row(8, OnBlack.Text(title.ToUpperInvariant(), 10, 400, OnBlack.White(0.55)), OnBlack.Text(value, 10, 400, OnBlack.White(0.88)));
    }

    /// <summary>The tile's one message while there's no picture.</summary>
    private Border Message(NdiStatus? status)
    {
        bool gaveUp = status is { State: NdiState.Failed or NdiState.Connecting, Failures: > 3 };
        var (icon, title, hint) = 0 switch
        {
            _ when Gear.Ndi.Problem is { } problem => (Icons.Warning, "NDI Unavailable", problem + " See the tile’s settings."),
            _ when !HasSource => (Icons.Wireless, "No Source Selected", "Choose an NDI source in settings."),
            _ when status is null => (Icons.Pause, "Inactive", "Two NDI modules are already active on this tab."),
            _ when gaveUp => (Icons.Warning, "Source Unavailable", "The source stopped responding. Relay will keep trying."),
            _ when status.State == NdiState.Disconnected => (Icons.CloudOff, "Disconnected", status.Reason),
            _ when status.Failures > 0 => (Icons.Warning, "Reconnecting…", null),
            _ => (Icons.Wireless, "Connecting…", settings.Name),
        };
        var column = OnBlack.Column(10, OnBlack.Icon(icon, 26, OnBlack.White(0.9)), OnBlack.Text(title, 14, 600, Brushes.White));
        if (hint is not null)
        {
            var words = OnBlack.Wrapped(hint, 12, OnBlack.White(0.78));
            (words.TextAlignment, words.MaxWidth) = (TextAlignment.Center, 260);
            column.Children.Add(words);
        }
        foreach (var child in column.Children) child.HorizontalAlignment = HorizontalAlignment.Center;
        return new()
        {
            Child = new Viewbox { Child = column, StretchDirection = StretchDirection.DownOnly }, Margin = new(24), Padding = new(18, 16), CornerRadius = new(18),
            Background = new SolidColorBrush(Color.FromRgb(40, 40, 44), 0.8), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
    }
}
