using System.Globalization;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Online;

namespace Relay.Desktop;

/// <summary>A YouTube Stream Monitor tile's settings.</summary>
public sealed record YouTubeSettings(string? Broadcast, string? Title, double Seconds, bool ShowsDetails)
{
    public static YouTubeSettings From(ModuleModel module)
    {
        var o = module.Settings;
        return new(o.Str("selectedBroadcastID")?.Trim() is { Length: > 0 } id ? id : null, o.Str("selectedBroadcastTitle"),
            o.Num("pollIntervalSeconds") is { } s && double.IsFinite(s) ? Math.Clamp(s, 10, 60) : 15, o.Bool("showHealthDetails") ?? true);
    }
}

/// <summary>Whether a broadcast is live, how many are watching, and how the stream is doing.</summary>
public sealed class YouTubeView(ModuleModel module, ModuleContext context) : GearView(context)
{
    private static readonly IBrush Backdrop = new LinearGradientBrush
    {
        StartPoint = RelativePoint.TopLeft, EndPoint = RelativePoint.BottomRight,
        GradientStops = { new(Color.FromRgb(0x1F, 0x21, 0x29), 0), new(Color.FromRgb(0x12, 0x14, 0x1A), 1) },
    }.ToImmutable();
    private static readonly IBrush LiveRed = new SolidColorBrush(Color.FromRgb(0xE6, 0x30, 0x29)).ToImmutable();

    private readonly YouTubeSettings settings = YouTubeSettings.From(module);
    private Shared<(string, double), YouTubeMonitor>.Lease? lease;

    protected override IDisposable? Hold() =>
        lease = settings.Broadcast is { } id && Context.Online.YouTube.IsSignedIn ? Context.Online.Broadcasts.Hold((id, settings.Seconds)) : null;

    private TimeSpan? Age => lease?.Value.Status is { } s ? Context.Online.Now() - s.At : null;
    private bool IsOld => Age is { } age && age.TotalSeconds > settings.Seconds * 3;

    protected override object Shown() => (lease?.Value.Status, lease?.Value.Error, IsOld, IsOld || lease?.Value.Error is not null ? (int?)Age?.TotalSeconds : null, Context.IsLive);

    protected override Control Draw() => new Border { Background = Backdrop, CornerRadius = new(14), Padding = new(16), ClipToBounds = true, Child = Content() };

    private Control Content()
    {
        if (Context.Online.GoogleClientId.Length == 0) return Empty(Icons.Key, "YouTube OAuth Not Configured", "YouTube sign-in needs your own Google OAuth client. Add its client ID under App Registration in Settings › Live Stream.");
        if (!Context.Online.YouTube.IsSignedIn) return Empty(Icons.Person, "Not Connected to YouTube", "Connect a YouTube account in Settings › Live Stream to load live stream data.");
        if (settings.Broadcast is null) return Empty(Icons.Wireless, "No Broadcast Selected", "Open module settings, connect YouTube, and choose a live broadcast to monitor.");
        if (lease?.Value is { Status: { } status } monitor)
        {
            var page = Page(status);
            if (monitor.Error is null && !IsOld) return page;
            page.Opacity = 0.5;
            var badge = StatusBadge(monitor.Error is null ? "Stale" : "Offline", Age, monitor.Error is not null, 11);
            var pill = new Border { Child = badge, Background = OnBlack.Solid, CornerRadius = new(99), Padding = new(8, 4), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom };
            ToolTip.SetTip(pill, monitor.Error);
            return new Panel { Children = { page, pill } };
        }
        return lease?.Value.Error is { } error ? Empty(Icons.Warning, "Unable To Load Stream", error) : Empty(Icons.Clock, "Loading YouTube stream…", "");
    }

    private StackPanel Page(YouTubeStatus status)
    {
        var title = OnBlack.Text(status.Title, 15, 600, Brushes.White);
        (title.TextWrapping, title.MaxLines, title.TextTrimming) = (TextWrapping.Wrap, 2, TextTrimming.CharacterEllipsis);
        var pill = new Border
        {
            Child = OnBlack.Text(status.Live.ToString().ToUpperInvariant(), 10.5, 700, Brushes.White), CornerRadius = new(99), Padding = new(10, 5), VerticalAlignment = VerticalAlignment.Top,
            Background = status.Live switch { YouTubeLive.Live => LiveRed, YouTubeLive.Starting => Brushes.Orange, _ => OnBlack.White(0.18) },
        };
        var cards = new Grid { ColumnDefinitions = new("*,*"), ColumnSpacing = 12 };
        cards.Children.Add(Card("VIEWERS", status.Viewers?.ToString("N0", CultureInfo.CurrentCulture) ?? "Unavailable", LiveRed));
        var health = Card("HEALTH", status.Health.ToString(), status.Health switch
        {
            YouTubeHealth.Good => OnBlack.Green, YouTubeHealth.Warning => Brushes.Orange, YouTubeHealth.Issue => OnBlack.Red, _ => OnBlack.White(0.22),
        });
        Grid.SetColumn(health, 1);
        cards.Children.Add(health);
        var page = OnBlack.Column(14, OnBlack.Split(OnBlack.Column(6, OnBlack.Row(5, OnBlack.Icon(Icons.PlaySquare, 12, OnBlack.White(0.74)), OnBlack.Text("YouTube", 11.5, 600, OnBlack.White(0.74))), title), pill), cards);
        if (settings.ShowsDetails && status.Summary is { } summary) page.Children.Add(OnBlack.Wrapped(summary, 11.5, OnBlack.White(0.76)));
        var foot = OnBlack.Split(OnBlack.Text($"Updated {status.At.LocalDateTime.ToString("t", CultureInfo.CurrentCulture)}", 10.5, 400, OnBlack.White(0.58)), new Panel());
        if (!Context.IsLive)
        {
            var open = OnBlack.Button(OnBlack.Row(5, OnBlack.Icon(Icons.ExternalLink, 11, Brushes.White), OnBlack.Text("Open", 11.5, 600, Brushes.White)), () => Context.Online.OpenBrowser(new(status.Url)), null, 6);
            Grid.SetColumn(open, 1);
            foot.Children.Add(open);
        }
        page.Children.Add(foot);
        return page;
    }

    private static Border Card(string label, string value, IBrush accent)
    {
        var words = OnBlack.Text(value, 19, 600, Brushes.White);
        words.FontFeatures = FontFeatureCollection.Parse("tnum");
        return new()
        {
            Padding = new(12), CornerRadius = new(12), Background = OnBlack.White(0.06), BorderBrush = accent is ISolidColorBrush b ? new SolidColorBrush(b.Color, 0.45 * b.Opacity) : accent, BorderThickness = new(1),
            Child = OnBlack.Column(6, OnBlack.Text(label, 10.5, 700, OnBlack.White(0.6)), new Viewbox { Child = words, StretchDirection = StretchDirection.DownOnly, HorizontalAlignment = HorizontalAlignment.Left }),
        };
    }

    private static Viewbox Empty(string icon, string title, string message)
    {
        var words = OnBlack.Wrapped(message, 11.5, OnBlack.White(0.72));
        words.TextAlignment = TextAlignment.Center;
        var column = OnBlack.Column(10, OnBlack.Icon(icon, 28, OnBlack.White(0.72)), OnBlack.Text(title, 14.5, 600, Brushes.White), words);
        foreach (var child in column.Children) child.HorizontalAlignment = HorizontalAlignment.Center;
        column.MaxWidth = 320;
        return new() { Child = column, StretchDirection = StretchDirection.DownOnly };
    }
}
