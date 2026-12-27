using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Audio;

namespace Relay.Desktop;

/// <summary>The open dashboard's SPL Meters. They measure for as long as Live Mode is on, whichever tab is in view, so an average or a highest level is never missed.</summary>
public sealed class SplMeters
{
    private readonly ModuleContext context;
    private readonly Dictionary<string, (SplMeter Meter, string Input, Relay.Core.Gear.Shared<string, AudioMonitor>.Lease Lease)> running = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, SplMeter> meters = new(StringComparer.OrdinalIgnoreCase);

    public SplMeters(ModuleContext context)
    {
        this.context = context;
        context.Tick += Match;
    }

    public SplMeter this[string moduleId] => meters.TryGetValue(moduleId, out var meter) ? meter : meters[moduleId] = new();

    /// <summary>Why a meter's input isn't open, or null.</summary>
    public string? Failure(string moduleId) => running.TryGetValue(moduleId, out var on) ? on.Lease.Value.Failure : null;

    /// <summary>Starts and stops meters to match the dashboard.</summary>
    public void Match()
    {
        var wanted = new Dictionary<string, SplMeterSettings>(StringComparer.OrdinalIgnoreCase);
        if (context.IsLive && context.File() is { } file)
            foreach (var module in file.Tabs.SelectMany(t => t.Tiles).SelectMany(t => t.Modules).Where(m => m.Type == "dbReader"))
                if (SplMeterSettings.From(module) is { IsEnabled: true, InputId: not null } settings && context.Gear.Connections.AudioInput(settings.InputId) is not null) wanted[module.Id] = settings;
        foreach (string id in running.Keys.Where(id => !wanted.TryGetValue(id, out var s) || !Json.SameId(s.InputId, running[id].Input)).ToList()) Stop(id);
        foreach (var (id, settings) in wanted)
        {
            var meter = this[id];
            meter.Use(settings);
            if (running.ContainsKey(id)) continue;
            meter.Restart();
            var lease = context.Gear.HoldInput(settings.InputId)!;
            running[id] = (meter, settings.InputId!, lease);
            lease.Value.Measured += meter.Hear;
            // Told only once, which may have been before this meter listened.
            if (lease.Value.Reading is { IsLost: true } lost) meter.Hear(lost);
        }
    }

    private void Stop(string id)
    {
        var (meter, _, lease) = running[id];
        running.Remove(id);
        lease.Value.Measured -= meter.Hear;
        lease.Dispose();
    }

    /// <summary>Forgets every level measured so far. The meters go on.</summary>
    public void Reset()
    {
        foreach (var meter in meters.Values) meter.Reset();
    }

    /// <summary>For when the dashboard closes.</summary>
    public void Clear()
    {
        foreach (string id in running.Keys.ToList()) Stop(id);
        meters.Clear();
    }
}

/// <summary>An SPL meter: the level, its limits, the highest so far and a graph.</summary>
public sealed class SplMeterView : GearView
{
    private readonly ModuleModel module;
    private readonly SplMeterSettings settings;
    private readonly TileText text;
    private readonly Decorator readings = new();
    private object? read;

    public SplMeterView(ModuleModel module, TileModel tile, ModuleContext context) : base(context)
    {
        (this.module, settings, text) = (module, SplMeterSettings.From(module), new(tile));
        meter = context.Meters[module.Id];
        meter.Use(settings);
    }

    private readonly SplMeter meter;
    private AudioInput? Input => Gear.Connections.AudioInput(settings.InputId);

    protected override IDisposable? Hold() => null;
    protected override object Shown() => (Input is not null, Context.IsLive);

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Context.Tick += Read;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Context.Tick -= Read;
        base.OnDetachedFromVisualTree(e);
    }

    protected override Control Draw()
    {
        var page = new DockPanel { Margin = new(10) };
        var menu = Menu();
        if (settings.ShowsTitle || Input is not null)
        {
            var header = OnBlack.Split(settings.ShowsTitle ? text.Line("SPL Meter", text.Size * 0.7, 600) : new Panel(), menu);
            header.Margin = new(0, 0, 0, 4);
            DockPanel.SetDock(header, Dock.Top);
            page.Children.Add(header);
        }
        if (Input is null)
        {
            var hint = OnBlack.Wrapped(settings.InputId is null ? "Choose an input in this tile's settings." : "This input isn't set up on this computer. Choose another in this tile's settings.", text.Size * 0.5, text.Secondary);
            page.Children.Add(new StackPanel { Spacing = 4, Children = { text.Line("No input chosen", text.Size * 0.6), hint } });
            return page;
        }
        readings.Opacity = settings.IsEnabled ? 1 : 0.45;
        string? words = !settings.IsEnabled ? "SPL Disabled" : !Context.IsLive ? "Paused: Enable Live Mode to start" : null;
        // The readings are kept out of the tree they were in before they join this one.
        if (readings.Parent is Panel before) before.Children.Remove(readings);
        page.Children.Add(new Panel { Children = { readings } });
        if (words is not null) ((Panel)page.Children[^1]).Children.Add(Pill(words));
        read = null;
        Read();
        return page;
    }

    /// <summary>A few words over the middle of a tile whose levels aren't moving.</summary>
    internal static Border Pill(string words)
    {
        var line = OnBlack.Text(words, 11, 600, Brushes.White);
        line.TextTrimming = TextTrimming.CharacterEllipsis;
        return new() { Child = line, Background = new SolidColorBrush(Colors.Black, 0.65).ToImmutable(), CornerRadius = new(99), Padding = new(10, 5), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    }

    private Button Menu()
    {
        MenuItem Item(string title, Action act)
        {
            var item = new MenuItem { Header = title };
            item.Click += (_, _) => act();
            return item;
        }
        bool raw = settings.ExportsRaw, peak = settings.ExportsPeak;
        MenuItem Toggle(string title, bool on, Action<bool> set)
        {
            var item = new MenuItem { Header = title, ToggleType = MenuItemToggleType.CheckBox, IsChecked = on };
            item.Click += (_, _) => set(item.IsChecked);
            return item;
        }
        var more = OnBlack.Glyph(Icons.More, "SPL Meter Options", () => { }, text.Secondary, Math.Clamp(text.Size * 0.6, 12, 24));
        more.Flyout = new MenuFlyout
        {
            Items =
            {
                Item("Export Readings (.csv)…", () =>
                {
                    var now = Gear.Network.Now();
                    _ = Context.SaveText("Export Readings", $"SPLMeter-{now.ToLocalTime().ToString("yyyy-MM-dd_HH-mm-ss-fff", CultureInfo.InvariantCulture)}.csv", meter.Csv(now, raw, peak));
                }),
                Toggle("Include Raw dBFS", raw, on => raw = on), Toggle("Include Peak", peak, on => peak = on), new Separator(), Item("Reset", meter.Reset),
            },
        };
        return more;
    }

    private static string Number(double level) => double.IsFinite(level) ? level.ToString("0.0", CultureInfo.InvariantCulture) : "--.-";

    private void Read()
    {
        if (Input is null) return;
        string? failure = Context.Meters.Failure(module.Id);
        var now = (meter.Version, failure, Bounds.Size);
        if (now.Equals(read)) return;
        read = now;
        readings.Child = Readings(failure);
    }

    private StackPanel Readings(string? failure)
    {
        bool live = Context.IsLive && settings.IsEnabled, lost = live && meter.IsLost, narrow = Bounds.Width < text.Size * 9;
        double level = lost ? double.NaN : live ? meter.Level : meter.LastLevel;
        var limit = settings.Limit(level);
        var color = limit is { } l && settings.HasLimits ? settings.LimitColor(l).ToBrush() : text.Primary;
        var column = OnBlack.Column(6);
        if (settings.ShowsValue)
        {
            var value = text.Digits(Number(level), text.Size * 1.8, 700, color);
            AutomationProperties.SetName(value, "SPL level");
            column.Children.Add(value);
        }
        var label = OnBlack.Row(8, text.Line(settings.Label, text.Size * 0.65, 400, text.Secondary));
        if (limit is SplLimit.Warning or SplLimit.Alert)
        {
            var badge = OnBlack.Row(4, OnBlack.Icon(limit == SplLimit.Alert ? Icons.CrossCircle : Icons.Warning, text.Size * 0.6, color));
            string words = settings.LimitText(limit.Value);
            if (settings.ShowsLimitText && !narrow) badge.Children.Add(text.Line(words, text.Size * 0.6, 600, color));
            AutomationProperties.SetName(badge, words);
            label.Children.Add(badge);
        }
        column.Children.Add(label);
        if (lost)
        {
            column.Children.Add(text.Line("No signal from input", text.Size * 0.6, 600, Brushes.Orange));
            if (failure is not null) column.Children.Add(OnBlack.Wrapped(failure, Math.Max(10, text.Size * 0.5), text.Secondary));
        }
        if (settings.Averages)
            column.Children.Add(new Border
            {
                Width = 90, Height = 6, CornerRadius = new(3), Background = OnBlack.White(0.15), HorizontalAlignment = HorizontalAlignment.Left, ClipToBounds = true,
                Child = new Border { Width = 90 * meter.Progress, HorizontalAlignment = HorizontalAlignment.Left, Background = OnBlack.Accent, CornerRadius = new(3) },
            });
        string most = !settings.Averages ? $"Max: {Number(meter.Max)}" : narrow ? $"Max: {Number(meter.Max)}" : $"Max All {Number(meter.Max)} · This {settings.Window} {Number(meter.WindowMax)}";
        column.Children.Add(text.Digits(most, text.Size * 0.62, 400, text.Secondary));
        if (settings.ShowsBar) column.Children.Add(new LevelBar(level, settings) { Height = 10 });
        if (settings.ShowsGraph) column.Children.Add(new LevelGraph(meter.Graph(), settings) { Height = Math.Max(20, settings.GraphHeight) });
        return column;
    }

    private static (double Low, double High) Scale(SplMeterSettings s) => s.IsDifference ? (0, 25) : (40, 120);

    /// <summary>Fifteen segments, lit up to the level.</summary>
    private sealed class LevelBar(double level, SplMeterSettings settings) : Control
    {
        public override void Render(DrawingContext to)
        {
            const int segments = 15;
            var (low, high) = Scale(settings);
            double step = Bounds.Width / segments, lit = double.IsFinite(level) ? (level - low) / (high - low) * segments : 0;
            for (int i = 0; i < segments; i++)
            {
                double at = low + (high - low) * (i + 0.5) / segments;
                var color = settings.Limit(at) is { } limit ? settings.LimitColor(limit).ToBrush() : i >= 13 ? OnBlack.Red : i >= 10 ? Brushes.Gold : Brushes.LimeGreen;
                to.DrawRectangle(lit > i + 0.5 ? color : OnBlack.White(0.1), null, new Rect(i * step, 0, Math.Max(1, step - 2), Bounds.Height), 2, 2);
            }
        }
    }

    private sealed class LevelGraph : Control
    {
        private static readonly IPen Grid = new Pen(OnBlack.White(0.14)).ToImmutable();
        private readonly IReadOnlyList<(double Age, double Level)> points;
        private readonly SplMeterSettings settings;

        public LevelGraph(IReadOnlyList<(double Age, double Level)> points, SplMeterSettings settings)
        {
            (this.points, this.settings, ClipToBounds) = (points, settings, true);
            AutomationProperties.SetName(this, "SPL history");
        }

        public override void Render(DrawingContext to)
        {
            var (low, high) = Scale(settings);
            bool units = settings.ShowsUnits;
            double width = Bounds.Width - (units ? 22 : 0), height = Bounds.Height - (units ? 14 : 0), seconds = settings.GraphSeconds;
            if (width < 10 || height < 10) return;
            double X(double age) => width * (1 - age / seconds);
            double Y(double level) => height * (1 - Math.Clamp((level - low) / (high - low), 0, 1));
            for (int s = 0; s <= seconds; s++) to.DrawLine(Grid, new(X(s), 0), new(X(s), height));
            for (int i = 0; i <= 6; i++) to.DrawLine(Grid, new(0, height * i / 6), new(width, height * i / 6));

            if (settings.IsDifference)
            {
                double top = Y(Math.Max(settings.Upper, settings.Lower)), bottom = Y(Math.Min(settings.Upper, settings.Lower));
                to.FillRectangle(new SolidColorBrush(settings.Normal.ToColor(), 0.08), new(0, top, width, bottom - top));
                var edge = new Pen(new SolidColorBrush(settings.WarningColor.ToColor(), 0.6), 1, new DashStyle([4, 3], 0));
                to.DrawLine(edge, new(0, top), new(width, top));
                to.DrawLine(edge, new(0, bottom), new(width, bottom));
            }
            else if (settings.HasLimits)
            {
                double y = Y(settings.Alert);
                to.DrawLine(new Pen(new SolidColorBrush(settings.AlertColor.ToColor(), 0.6), 1, new DashStyle([4, 3], 0)), new(0, y), new(width, y));
                if (units) Drawn.Write(to, Drawn.Words($"{settings.Alert:0}", 9, settings.AlertColor.ToBrush()), Bounds.Width, y, 1);
            }

            for (int i = 1; i < points.Count; i++)
            {
                Point a = new(X(points[i - 1].Age), Y(points[i - 1].Level)), b = new(X(points[i].Age), Y(points[i].Level));
                if (settings.Limit(points[i].Level) is { } limit)
                {
                    var color = settings.LimitColor(limit).ToColor();
                    var under = new StreamGeometry();
                    using (var shape = under.Open())
                    {
                        shape.BeginFigure(new(a.X, height), true);
                        shape.LineTo(a);
                        shape.LineTo(b);
                        shape.LineTo(new(b.X, height));
                        shape.EndFigure(true);
                    }
                    to.DrawGeometry(new SolidColorBrush(color, 0.15), null, under);
                    to.DrawLine(new Pen(new SolidColorBrush(color), 1.5, lineCap: PenLineCap.Round), a, b);
                }
                else to.DrawLine(new Pen(OnBlack.White(0.85), 1.5, lineCap: PenLineCap.Round), a, b);
            }
            if (!units) return;
            Drawn.Write(to, Drawn.Words($"{high:0}", 9, OnBlack.Secondary), Bounds.Width, 6, 1);
            Drawn.Write(to, Drawn.Words($"{low:0}", 9, OnBlack.Secondary), Bounds.Width, height - 6, 1);
            Drawn.Write(to, Drawn.Words("0s", 9, OnBlack.Secondary), 0, height + 8, 0);
            Drawn.Write(to, Drawn.Words($"{seconds:0}s", 9, OnBlack.Secondary), width, height + 8, 1);
        }
    }
}

/// <summary>Words on a control that draws itself.</summary>
internal static class Drawn
{
    private static readonly FontFamily Inter = new("fonts:Inter#Inter");

    public static FormattedText Words(string text, double size, IBrush color, int weight = 400) =>
        new(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface(Inter, FontStyle.Normal, (FontWeight)weight), size, color);

    /// <param name="across">0 puts the words to the right of x, 1 to the left, 0.5 around it.</param>
    public static void Write(DrawingContext to, FormattedText words, double x, double y, double across) => to.DrawText(words, new(x - words.Width * across, y - words.Height / 2));

    public static string Frequency(double hz) => hz >= 1000 ? $"{hz / 1000:0.0} kHz" : $"{hz:0} Hz";
}
