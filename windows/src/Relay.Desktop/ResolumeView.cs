using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>What Resolume is playing on each layer, or on one, with the time left. It only watches.</summary>
public sealed class ResolumeView : GearView
{
    private static readonly IBrush Warning = new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A)).ToImmutable();
    private readonly ResolumeSettings settings;
    private readonly TileText text;
    private Shared<(Endpoint, double), ResolumeMonitor>.Lease? lease;
    private Endpoint endpoint;
    private double scrolled;

    public ResolumeView(ModuleModel module, TileModel tile, ModuleContext context) : base(context) =>
        (settings, text) = (ResolumeSettings.From(module), new(tile));

    private ResolumeMonitor Monitor => lease!.Value;

    protected override IDisposable Hold()
    {
        endpoint = Gear.Connections.ResolumeFor(settings.ProfileId)?.Endpoint ?? settings.Endpoint;
        return lease = Gear.Resolume.Hold((endpoint, settings.Interval));
    }

    private int Seconds => Monitor.SucceededAt is { } at ? (int)(Gear.Network.Now() - at).TotalSeconds : 0;

    protected override object Shown()
    {
        var composition = Monitor.Composition;
        // Times show whole seconds and a bar, so four looks a second are plenty.
        string clips = composition is null ? "" : string.Join('|', composition.Layers.Select(l => l.Current).OfType<ResolumeClip>()
            .Select(c => $"{(int)((Monitor.Position(c) ?? 0) / 250)}{Picture(c) is null}"));
        return (composition, Monitor.Health, Monitor.Health == GearHealth.Stale ? Seconds : 0, clips);
    }

    private Avalonia.Media.Imaging.Bitmap? Picture(ResolumeClip? clip) =>
        settings.ShowsThumbnails && clip is not null ? Gear.Picture(endpoint, clip.ThumbnailPath, clip.ThumbnailVersion) : null;

    private double Readable(double scale) => settings.AllLayers ? Math.Max(11, text.Size * scale) : text.Size * scale;

    protected override Control Draw()
    {
        var header = Header();
        DockPanel.SetDock(header, Dock.Top);
        return new DockPanel { Margin = new(10), Children = { header, Body() } };
    }

    private Grid Header()
    {
        var composition = Monitor.Composition;
        var title = text.Line(settings.ShowsTitle ? composition?.Name is { Length: > 0 } n ? n : Gear.Connections.ResolumeFor(settings.ProfileId)?.Name is { Length: > 0 } p ? p : "Resolume" : "",
            Readable(0.75), text.Weight);
        var right = OnBlack.Row(8);
        string? bpm = composition?.Bpm is > 0 and { } b ? $"{b:0} BPM" : null;
        string? deck = settings.AllLayers && composition?.Deck is { } d ? $"Deck: {d}" : null;
        double small = settings.AllLayers ? Math.Max(11, text.Size * 0.5) : text.Size * 0.55;
        // The tempo goes first when there isn't room, then the deck, before the title is squeezed.
        double room = Bounds.Width - 60 - Measure(title);
        foreach (string? detail in new[] { deck is not null && bpm is not null ? $"{deck} · {bpm}" : null, deck, deck is null ? bpm : null })
        {
            if (detail is null) continue;
            var line = text.Digits(detail, small, 500, text.Secondary);
            if (Measure(line) > room && settings.AllLayers) continue;
            right.Children.Add(line);
            break;
        }
        if (settings.AllLayers && Monitor.Health == GearHealth.Stale) right.Children.Add(StatusBadge("Reconnecting", TimeSpan.FromSeconds(Seconds), false, small));
        else if (!settings.AllLayers || Monitor.Health != GearHealth.Failed)
        {
            var (color, word) = Monitor.Health switch
            {
                GearHealth.Failed => (OnBlack.Red, "Can't reach Resolume"),
                GearHealth.Stale => (Warning, "Resolume isn't answering"),
                GearHealth.Connecting => (Brushes.Gray, "Connecting to Resolume"),
                _ => (Brushes.LimeGreen, "Connected to Resolume"),
            };
            right.Children.Add(OnBlack.Label(new Ellipse { Width = 8, Height = 8, Fill = color, VerticalAlignment = VerticalAlignment.Center }, word));
        }
        var row = OnBlack.Split(title, right);
        row.Margin = new(0, 0, 0, 8);
        return row;
    }

    private static double Measure(Control control)
    {
        control.Measure(Size.Infinity);
        return control.DesiredSize.Width;
    }

    private Control Body()
    {
        if (Monitor.Health == GearHealth.Failed)
        {
            var retry = OnBlack.Plain("Retry", Monitor.Retry);
            retry.HorizontalAlignment = HorizontalAlignment.Left;
            var reason = OnBlack.Wrapped(Monitor.Error, Readable(0.5), text.Secondary);
            reason.MaxLines = 3;
            return OnBlack.Column(6, OnBlack.Row(6, OnBlack.Icon(Icons.CloudOff, Readable(0.7), text.Primary), text.Line("Can't reach Resolume", Readable(0.7), 600)),
                reason, text.Digits(endpoint.ToString(), Readable(0.45), 400, text.Secondary), retry);
        }
        if (Monitor.Composition is not { } composition)
        {
            var waiting = text.Line($"Connecting to {endpoint}…", Readable(0.6), 400, text.Secondary);
            waiting.VerticalAlignment = VerticalAlignment.Top;
            return waiting;
        }
        var body = settings.AllLayers ? AllLayers(composition) : NowPlaying(composition);
        if (Monitor.Health != GearHealth.Stale) return body;
        body.Opacity = 0.5;
        if (settings.AllLayers) return body;
        var badge = StatusBadge("Reconnecting", TimeSpan.FromSeconds(Seconds), false, text.Size * 0.5);
        (badge.HorizontalAlignment, badge.VerticalAlignment) = (HorizontalAlignment.Right, VerticalAlignment.Top);
        return new Panel { Children = { body, badge } };
    }

    private TextBlock Centered(string words)
    {
        var line = text.Line(words, Readable(0.7), 400, text.Secondary);
        line.HorizontalAlignment = HorizontalAlignment.Center;
        return line;
    }

    // All layers

    private Control AllLayers(ResolumeComposition composition)
    {
        double name = Math.Max(11, text.Size * 0.6), detail = Math.Max(11, text.Size * 0.5);
        var rows = ResolumeRow.All(composition, settings.ShowsEmpty);
        double height = Bounds.Height - 20 - Readable(0.75) * 1.3 - 8;
        var column = new DockPanel();
        if (composition.OutputWarning is { } warning)
        {
            var line = Highlight(OnBlack.Row(5, OnBlack.Icon(Icons.Warning, name, Brushes.Black), text.Line(warning, name, 600, Brushes.Black)));
            line.Margin = new(0, 0, 0, 6);
            DockPanel.SetDock(line, Dock.Top);
            column.Children.Add(line);
            height -= name * 1.3 + 8;
        }
        if (rows.Count == 0)
        {
            column.Children.Add(Centered(composition.Layers.Count > 0 ? "Nothing playing" : "No layers in this composition"));
            return column;
        }

        double picture = settings.ThumbnailSize * 0.75;
        bool pictures = settings.ShowsThumbnails && Bounds.Width - 20 >= 220;
        double full = Math.Ceiling(Math.Max(name * 1.25 + 2 + detail * 1.25 + 7, settings.ShowsThumbnails ? picture : 0)), compact = Math.Ceiling(name * 1.25 + 4);
        bool roomy = rows.Count * (full + 8) - 8 <= height, fits = rows.Count * (compact + 4) - 4 <= height;
        var list = OnBlack.Column(roomy ? 8 : 4);
        foreach (var row in rows)
        {
            var status = row.Status(row.Clip is { } clip ? Monitor.Position(clip) : null, settings.Warning);
            Control line = roomy ? FullRow(row, status, name, detail, pictures ? picture : 0) : CompactRow(row, status, name, detail);
            line.Height = roomy ? full : compact;
            AutomationProperties.SetName(line, row.Spoken(status));
            list.Children.Add(line);
        }
        if (roomy || fits)
        {
            column.Children.Add(list);
            return column;
        }

        // Whole rows only, so no sliver of the next one shows at the bottom.
        double footer = Math.Ceiling(detail * 1.4), step = compact + 4;
        double visible = Math.Max(1, Math.Floor((height - footer + 4) / step)) * step - 4;
        var more = text.Digits("", detail, 500, text.Secondary);
        more.Height = footer;
        var scroll = new ScrollViewer { Content = list, Height = visible, VerticalScrollBarVisibility = ScrollBarVisibility.Hidden, Offset = new(0, scrolled) };
        void Count()
        {
            scrolled = scroll.Offset.Y;
            int below = Math.Max(0, rows.Count - (int)Math.Floor((scrolled + visible + 4 + compact * 0.25) / step));
            more.Text = below > 0 ? text.Caps($"{below} more below") : "";
        }
        scroll.ScrollChanged += (_, _) => Count();
        Count();
        var stack = OnBlack.Column(0, scroll, more);
        stack.VerticalAlignment = VerticalAlignment.Top;
        column.Children.Add(stack);
        return column;
    }

    private static Border Highlight(Control content) => new()
    {
        Child = content, Background = Warning, CornerRadius = new(6), Padding = new(7, 1), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center,
    };

    private Control Status(ResolumeStatus status, double size, double iconSize)
    {
        string? icon = status.State switch
        {
            ResolumeState.Bypassed or ResolumeState.GroupBypassed or ResolumeState.NotSoloed => Icons.EyeOff,
            ResolumeState.Paused => Icons.Pause,
            ResolumeState.Ended => Icons.Stop,
            ResolumeState.Ending => status.IsSoon ? Icons.Warning : Icons.Clock,
            ResolumeState.Looping => Icons.Repeat,
            _ => null,
        };
        // Loops, stills and empty layers are the background; the rest is worth a look.
        var color = status.IsSoon ? Brushes.Black : status.State is ResolumeState.Looping or ResolumeState.On or ResolumeState.Empty ? text.Secondary : text.Primary;
        var row = OnBlack.Row(4);
        if (icon is not null) row.Children.Add(OnBlack.Icon(icon, iconSize, color));
        row.Children.Add(text.Digits(status.Text, size, 500, color));
        return status.IsSoon ? Highlight(row) : row;
    }

    private TextBlock ClipName(ResolumeRow row, ResolumeStatus status, string otherwise, double size) =>
        text.Line(row.ClipName ?? otherwise, size, row.Clip is null ? 400 : text.Weight, row.Clip is null || status.IsOff ? text.Secondary : text.Primary);

    private Grid FullRow(ResolumeRow row, ResolumeStatus status, double name, double detail, double picture)
    {
        var second = text.Digits(row.Clip is not null && row.OpacityText is { } o ? $"{row.Layer} · {o} opacity" : row.Layer, detail, 400, text.Secondary);
        var words = OnBlack.Column(2, ClipName(row, status, "Nothing playing", name), second);
        if (status.State == ResolumeState.Ending) words.Children.Add(Bar(status.Progress, status.IsSoon ? Warning : text.Color.Faded(0.7).ToBrush()));
        words.VerticalAlignment = VerticalAlignment.Center;
        var line = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 10 };
        if (picture > 0)
        {
            var frame = Frame(row.Clip, picture * 16 / 9, picture, 5, Stretch.Uniform);
            if (row.Off is not null) frame.Opacity = 0.4;
            line.Children.Add(frame);
        }
        Grid.SetColumn(words, 1);
        line.Children.Add(words);
        // The second line already says nothing is playing.
        if (status.State != ResolumeState.Empty)
        {
            var label = Status(status, name, detail);
            Grid.SetColumn(label, 2);
            line.Children.Add(label);
        }
        return line;
    }

    private Grid CompactRow(ResolumeRow row, ResolumeStatus status, double name, double detail)
    {
        // What doesn't fit is left out whole: "60%" cut to "6" would be wrong.
        var label = Status(status, name, detail);
        var first = ClipName(row, status, row.Layer, name);
        var words = new Grid { ColumnDefinitions = new ColumnDefinitions("*"), ColumnSpacing = 8 };
        words.Children.Add(first);
        if (row.Clip is not null)
        {
            var extras = new List<TextBlock> { text.Line(row.Layer, detail, 400, text.Secondary) };
            if (row.OpacityText is { } opacity) extras.Add(text.Digits(opacity, detail, 400, text.Secondary));
            double room = Bounds.Width - 20 - Measure(label) - 8 - Measure(first);
            if (extras.Sum(e => Measure(e) + 8) > room) extras.RemoveAt(0);
            words.ColumnDefinitions = new ColumnDefinitions("Auto" + string.Concat(Enumerable.Repeat(",Auto", extras.Count)));
            if (extras.Sum(e => Measure(e) + 8) > room) words.ColumnDefinitions[0] = new ColumnDefinition(1, GridUnitType.Star);
            for (int i = 0; i < extras.Count; i++)
            {
                Grid.SetColumn(extras[i], i + 1);
                words.Children.Add(extras[i]);
            }
        }
        return OnBlack.Split(words, label);
    }

    private Grid Bar(double progress, IBrush color)
    {
        progress = Math.Clamp(progress, 0, 1);
        var bar = new Grid { Height = 3, Margin = new(0, 2, 0, 0), ColumnDefinitions = [new(progress, GridUnitType.Star), new(1 - progress, GridUnitType.Star)] };
        var track = new Border { Background = text.Color.Faded(0.18).ToBrush(), CornerRadius = new(1.5) };
        Grid.SetColumnSpan(track, 2);
        bar.Children.Add(track);
        bar.Children.Add(new Border { Background = color, CornerRadius = new(1.5) });
        return bar;
    }

    private Border Frame(ResolumeClip? clip, double width, double height, double radius, Stretch stretch) => new()
    {
        Width = width, Height = height, CornerRadius = new(radius), ClipToBounds = true, Background = OnBlack.White(0.1), VerticalAlignment = VerticalAlignment.Center,
        BorderBrush = OnBlack.White(0.1), BorderThickness = new(1), Child = Picture(clip) is { } image ? new Image { Source = image, Stretch = stretch } : null,
    };

    // Now playing

    private Control NowPlaying(ResolumeComposition composition)
    {
        if (settings.Layer is { } index)
        {
            var layer = composition.Layers.FirstOrDefault(l => l.Index == index);
            return PlayingRow(layer?.Name ?? $"Layer {index} (not found)", layer?.Playing, true);
        }
        var playing = composition.Layers.Where(l => l.Playing is not null).OrderByDescending(l => l.Index).ToList();
        return playing.Count == 0 ? Centered("Nothing playing") : OnBlack.Column(10, [.. playing.Select(l => PlayingRow(l.Name, l.Playing, false))]);
    }

    private Grid PlayingRow(string layer, ResolumeClip? clip, bool large)
    {
        string label = clip is null ? layer : $"{layer} · {(clip.Name.Length > 0 ? clip.Name : $"Clip {clip.Index}")}";
        var words = OnBlack.Column(3, text.Line(label, text.Size * (large ? 0.6 : 0.5), 500, text.Secondary),
            clip is null ? text.Line("Nothing playing", text.Size * (large ? 1 : 0.7), 400, text.Secondary) : Counter(clip, large));
        words.VerticalAlignment = VerticalAlignment.Center;
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), ColumnSpacing = 10, VerticalAlignment = VerticalAlignment.Top };
        double size = Math.Max(20, settings.ThumbnailSize * (large ? 1.5 : 1));
        if (settings.ShowsThumbnails) row.Children.Add(Frame(clip, size, size, 6, Stretch.UniformToFill));
        Grid.SetColumn(words, 1);
        row.Children.Add(words);
        return row;
    }

    private Control Counter(ResolumeClip clip, bool large)
    {
        double big = text.Size * (large ? 2 : 1.15);
        // Stills and generators have no length, so they say they're on, without a counter.
        if (clip.Duration is not (> 0 and { } length) || Monitor.Position(clip) is not { } at)
            return text.Line(clip.IsPaused ? "Paused" : "Playing", big * 0.6, text.Weight);
        at = Math.Clamp(at, 0, length);
        string played = ResolumeComposition.Time(at);
        var top = OnBlack.Row(6);
        if (clip.PlaysOnce) top.Children.Add(text.Digits($"-{ResolumeComposition.Time(Math.Ceiling((length - at) / 1000) * 1000)}", big, text.Weight));
        else
        {
            top.Children.Add(text.Line("Looping", big * 0.45, 500, text.Secondary));
            top.Children.Add(text.Digits(played, big, text.Weight));
        }
        if (clip.IsPaused) top.Children.Add(text.Line("Paused", big * 0.4, 600, Warning));
        return OnBlack.Column(3, new Viewbox { Child = top, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, HorizontalAlignment = HorizontalAlignment.Left },
            text.Digits($"{played} / {ResolumeComposition.Time(length)}", text.Size * (large ? 0.55 : 0.45), 400, text.Secondary), Bar(at / length, text.Primary));
    }
}
