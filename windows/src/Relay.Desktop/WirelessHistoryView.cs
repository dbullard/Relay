using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Templates;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Battery and RF over time for each channel of an Overview tile, and what happened to them.</summary>
public sealed class WirelessHistoryView : UserControl
{
    private const string Title = "Wireless history";
    private readonly WirelessHistory history;
    private readonly IReadOnlySet<string> channels;
    private readonly ModuleContext context;
    private readonly Action close;
    private readonly ContentControl header = new(), tabs = new(), body = new();
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(2) };
    private bool showsEvents;
    private int drawn = -1;

    public WirelessHistoryView(ModuleContext context, IReadOnlySet<string> channels, Action close)
    {
        (history, this.channels, this.context, this.close) = (context.Gear.History, channels, context, close);
        clock.Tick += (_, _) => { if (drawn != history.Version) Draw(); };
        var page = new DockPanel { Margin = new(16), Children = { header, tabs, body } };
        DockPanel.SetDock(header, Dock.Top);
        DockPanel.SetDock(tabs, Dock.Top);
        tabs.Margin = new(0, 12);
        body.VerticalContentAlignment = VerticalAlignment.Stretch;
        Content = new Border { Width = 680, Height = 560, Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), CornerRadius = new(14), Child = page };
        AutomationProperties.SetName(this, Title);
        Draw();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        clock.Start();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        clock.Stop();
        base.OnDetachedFromVisualTree(e);
    }

    private void Draw()
    {
        drawn = history.Version;
        string span = history.Span is { } s ? $"Since {WirelessOverview.Clock(s.From)}. Readings every 30 seconds while a transmitter is on; kept for 12 hours."
            : "History is recorded while Live mode is on, for the last 12 hours.";
        header.Content = Ui.Split(Ui.Column(2, Ui.Text(Title, 14, 700), Ui.Text(span, 11, 400, Ui.Secondary)),
            Ui.Row(8, Ui.Plain("Export CSV…", Export, enabled: !history.IsEmpty), Ui.Prominent("Done", close)));
        tabs.Content = Ui.Segments([(false, "Timeline", ""), (true, "Events", "")], showsEvents, events =>
        {
            showsEvents = events;
            body.Content = null;
            Draw();
        });

        // The list stays, so new readings don't scroll it back to the top.
        double at = body.Content is ScrollViewer before ? before.Offset.Y : 0;
        body.Content = showsEvents ? Events() : Timeline();
        if (at > 0 && body.Content is ScrollViewer after) Dispatcher.UIThread.Post(() => after.Offset = new(0, at), DispatcherPriority.Loaded);
    }

    private void Export() => _ = context.SaveText("Export CSV", $"Wireless history {context.Gear.Network.Now().ToLocalTime().ToString("yyyy-MM-dd HHmm", CultureInfo.InvariantCulture)}.csv", history.Csv(channels));

    private static StackPanel Empty(string title, string detail)
    {
        var words = Ui.Wrapped(detail, 11);
        (words.TextAlignment, words.MaxWidth) = (TextAlignment.Center, 420);
        var all = Ui.Column(6, Ui.Text(title, 13, 600), words);
        ((Layoutable)all.Children[0]).HorizontalAlignment = HorizontalAlignment.Center;
        (all.HorizontalAlignment, all.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        return all;
    }

    // Timeline

    private Control Timeline()
    {
        var rows = history.Channels.Values.Where(c => channels.Contains(c.Id) && history.Samples(c.Id).Count > 0)
            .OrderBy(c => c.ReceiverName, WirelessOverview.Natural).ThenBy(c => c.Number).ToList();
        if (rows.Count == 0 || history.Span is not { } span) return Empty("No readings yet", "Readings appear once a transmitter is on and Live mode is running.");
        var list = Ui.Column(0, Columns(new Panel(), Ui.Text("Battery", 11, 600, Ui.Secondary), Ui.Text("RF", 11, 600, Ui.Secondary)));
        foreach (var channel in rows)
        {
            var samples = history.Samples(channel.Id);
            var words = Ui.Column(2, Ui.Text(channel.Name, 13, 600), Ui.Text($"{channel.ReceiverName} · CH {channel.Number}", 11, 400, Ui.Secondary), Ui.Text(Last(samples[^1]), 11, 400, Ui.Secondary));
            var row = Columns(words,
                Ui.Label(new Line(samples, span, history.Interval, 100, Ui.Green, s => s.Battery), $"{channel.Name} battery history"),
                Ui.Label(new Line(samples, span, history.Interval, 5, Ui.Accent, s => s.RfBars), $"{channel.Name} RF history"));
            row.Margin = new(0, 8);
            list.Children.Add(row);
            list.Children.Add(Ui.Divider());
        }
        return new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    }

    private static Grid Columns(Control first, Control second, Control third)
    {
        var grid = new Grid { ColumnDefinitions = new("158,*,*"), ColumnSpacing = 12, Margin = new(0, 0, 0, 6) };
        foreach (var (column, part) in new[] { first, second, third }.Index())
        {
            Grid.SetColumn(part, column);
            grid.Children.Add(part);
        }
        return grid;
    }

    private static string Last(WirelessSample s) => string.Join(" · ", new[]
    {
        s.Battery is { } percent ? $"{percent}%" : null, s.BatteryMinutes is { } minutes ? WirelessOverview.Duration(minutes) : null, s.RfBars is { } bars ? $"RF {bars}/5" : null,
    }.OfType<string>());

    /// <summary>Readings as steps, broken where the transmitter was off.</summary>
    private sealed class Line : Control
    {
        private readonly List<(DateTimeOffset At, double Part, bool Starts)> points = [];
        private readonly (DateTimeOffset From, DateTimeOffset To) span;
        private readonly IBrush color;

        public Line(IReadOnlyList<WirelessSample> samples, (DateTimeOffset, DateTimeOffset) span, TimeSpan interval, double top, IBrush color, Func<WirelessSample, int?> value)
        {
            (this.span, this.color, Height, ClipToBounds) = (span, color, 44, true);
            DateTimeOffset? last = null;
            bool broken = true;
            foreach (var sample in samples)
            {
                broken |= sample.At - last > interval * 2.5;
                last = sample.At;
                if (value(sample) is not { } n) continue;
                points.Add((sample.At, Math.Clamp(n / top, 0, 1), broken));
                broken = false;
            }
        }

        public override void Render(DrawingContext to)
        {
            double width = Bounds.Width - 2, height = Bounds.Height - 3, seconds = Math.Max(1, (span.To - span.From).TotalSeconds);
            var edge = new Pen(Ui.Hairline);
            to.DrawLine(edge, new(0, 0.5), new(Bounds.Width, 0.5));
            to.DrawLine(edge, new(0, Bounds.Height - 0.5), new(Bounds.Width, Bounds.Height - 0.5));
            Point Place((DateTimeOffset At, double Part, bool) p) => new(1 + width * (p.At - span.From).TotalSeconds / seconds, 1.5 + height * (1 - p.Part));
            var pen = new Pen(color, 2, lineJoin: PenLineJoin.Round, lineCap: PenLineCap.Round);
            for (int i = 0; i < points.Count; i++)
            {
                var here = Place(points[i]);
                if (points[i].Starts)
                {
                    // One reading by itself has no line to be seen by.
                    if (i + 1 == points.Count || points[i + 1].Starts) to.DrawEllipse(color, null, here, 1.5, 1.5);
                    continue;
                }
                var before = Place(points[i - 1]);
                to.DrawLine(pen, before, new(here.X, before.Y));
                to.DrawLine(pen, new(here.X, before.Y), here);
            }
        }
    }

    // Events

    private Control Events()
    {
        var events = history.EventsOf(channels).Reverse().ToList();
        if (events.Count == 0) return Empty("Nothing has happened yet", "Transmitters turning on and off, receivers dropping off the network, and alerts show here.");
        return new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = new ItemsControl
            {
                ItemsSource = events, ItemsPanel = new FuncTemplate<Panel?>(() => new VirtualizingStackPanel()),
                ItemTemplate = new FuncDataTemplate<WirelessEvent>((e, _) => e is null ? null : Row(e)),
            },
        };
    }

    private static Grid Row(WirelessEvent e)
    {
        var orange = new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A));
        var (icon, color) = e.Kind switch
        {
            WirelessEventKind.TransmitterOn => (Icons.Power, Ui.Green),
            WirelessEventKind.TransmitterOff => (Icons.Power, Ui.Tertiary),
            WirelessEventKind.ReceiverLost => (Icons.CloudOff, Ui.Red),
            WirelessEventKind.ReceiverBack => (Icons.Wireless, Ui.Green),
            WirelessEventKind.Alert => (Icons.Warning, orange),
            _ => (Icons.Warning, Ui.Red),
        };
        var row = new Grid { ColumnDefinitions = new("64,16,*"), ColumnSpacing = 10, Margin = new(0, 0, 0, 10) };
        foreach (var (column, part) in new Control[] { Ui.Text(WirelessOverview.Clock(e.At), 11, 400, Ui.Secondary), Ui.Icon(icon, 14, color), Ui.Column(2, Ui.Wrapped(e.Title, 13, Ui.Primary), Ui.Wrapped(e.Detail, 11)) }.Index())
        {
            part.VerticalAlignment = VerticalAlignment.Top;
            Grid.SetColumn(part, column);
            row.Children.Add(part);
        }
        AutomationProperties.SetName(row, $"{e.Label}: {e.Title}");
        return row;
    }
}
