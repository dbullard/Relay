using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>A console's input meters, or a KLANG processor's mixes: side by side like the console, or one to a row.</summary>
public sealed class ConsoleMetersView : GearView
{
    private readonly ConsoleMetersSettings settings;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1 / 30.0) };
    private DeviceProfile? device;
    private IMeterSource? source;
    private MeterBallistics meters;
    private Control? drawing;

    public ConsoleMetersView(ModuleModel module, ModuleContext context) : base(context)
    {
        settings = ConsoleMetersSettings.From(module);
        meters = new(Gear.Network.Now());
        // Levels move faster than the rest of the tile is looked at.
        timer.Tick += (_, _) => { if (source is not null && meters.Advance(source, Gear.Network.Now())) drawing?.InvalidateVisual(); };
    }

    private bool Mixes => device?.Kind == DeviceProfile.Klang;
    private int Most => source is KlangProcessor { MixCount: > 0 } processor ? Math.Min(16, processor.MixCount) : device is null ? 0 : ConsoleMetersSettings.Most(device);

    protected override IDisposable? Hold()
    {
        source?.Want(this, null, false);
        device = settings.Device(Gear.Connections.Devices);
        var held = device is null ? null : Gear.HoldMeters(device);
        if (held?.Source != source) meters = new(Gear.Network.Now());
        source = held?.Source;
        source?.Want(this, settings.Channels(Most), settings.ShowsDynamics);
        return held?.Lease;
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        timer.Start();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        timer.Stop();
        source?.Want(this, null, false);
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>What the console calls its channels, or null when it hasn't said.</summary>
    public static IReadOnlyDictionary<int, string> Names(IMeterSource? source) =>
        source switch { KlangProcessor k => k.Mixes, ConsoleMeterSource c => c.Names, _ => new Dictionary<int, string>() };

    protected override object Shown() => (device, meters.Status, source?.Failure, Most, string.Join('\n', Names(source).Select(n => $"{n.Key} {n.Value}")));

    protected override Control Draw()
    {
        drawing = null;
        if (device is null)
            return settings.DeviceId is not null ? ModuleViews.Unavailable("Console removed", "Choose another in this tile's settings.") : ModuleViews.Unavailable("No console chosen", "Choose a console in this tile's settings.");
        if (!device.IsEnabled) return ModuleViews.Unavailable($"{device.Name} is turned off", "Turn it on in Settings › External Devices.");

        var channels = settings.Channels(Most);
        var names = settings.ShowsNames ? Names(source) : new Dictionary<int, string>();
        var (color, words) = meters.Status switch
        {
            _ when device.Endpoint.Host.Length == 0 => (Brushes.Orange, "This console has no IP address."),
            MeterStatus.Live => (Brushes.LimeGreen, null),
            MeterStatus.Stale => (Brushes.Orange, $"Meters stopped. Check {device.Name} is on and reachable at {device.Endpoint.Host}."),
            MeterStatus.NoData => (Brushes.Orange, $"No meter data from {device.Name} at {device.Endpoint.Host}."),
            MeterStatus.Failed => (OnBlack.Red, source?.Failure),
            _ => ((IBrush)Brushes.Gray, $"Connecting to {device.Name}…"),
        };
        var title = OnBlack.Text(device.Name, 11, 600);
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var summary = OnBlack.Text(ConsoleMetersSettings.Summary(channels, Mixes), 11, 400, OnBlack.Secondary);
        var header = OnBlack.Split(new DockPanel { Children = { Dot(color), title } }, summary);
        header.Margin = new(0, 0, 0, 6);
        DockPanel.SetDock(header, Dock.Top);

        double width = Math.Max(0, Bounds.Width - 16), height = Math.Max(0, Bounds.Height - 16 - 21);
        bool rows = settings.Style == "rows" || settings.Style == "automatic" && UsesRows(width, height, channels.Count);
        drawing = rows ? new RowMeters(this, channels, names) : new BridgeMeters(this, channels, names);
        AutomationProperties.SetName(drawing, $"{device.Name} {(Mixes ? "mix" : "input")} meters, {summary.Text}");
        if (words is not null) drawing.Opacity = 0.45;
        var body = new Panel { Children = { drawing } };
        if (words is not null)
        {
            var message = OnBlack.Wrapped(words, 11);
            message.TextAlignment = TextAlignment.Center;
            body.Children.Add(new Border { Child = message, Background = OnBlack.Panel, CornerRadius = new(8), Padding = new(8), Margin = new(12), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center });
        }
        return new DockPanel { Margin = new(8), Children = { header, body } };
    }

    internal static Ellipse Dot(IBrush color) => new() { Width = 7, Height = 7, Fill = color, Margin = new(0, 0, 6, 0), VerticalAlignment = VerticalAlignment.Center };

    /// <summary>Rows when the space is about as tall as it's wide and each gets room for its name, otherwise side by side.</summary>
    internal static bool UsesRows(double width, double height, int count)
    {
        double row = (height - 12) / Math.Max(1, count), slot = (width - 24) / Math.Max(1, count);
        return width <= height * 1.3 && row >= 16 || slot < 14 && row >= 12;
    }

    // Drawing

    private static readonly float[] Ticks = [0, -6, -12, -24, -40, -60];
    private static readonly IBrush Green = Paint(0x30, 0xD1, 0x58), Yellow = Paint(0xFF, 0xD6, 0x0A), Red = Paint(0xFF, 0x45, 0x3A), Squeeze = Paint(0xFF, 0x9F, 0x0A), Track = OnBlack.White(0.06);

    private static IBrush Paint(byte r, byte g, byte b) => new SolidColorBrush(Color.FromRgb(r, g, b), 0.9).ToImmutable();
    private static double Fraction(float db) => (Math.Clamp(db, -60, 0) + 60) / 60.0;
    private static IBrush ColorFor(float db) => db >= -3 ? Red : db >= -12 ? Yellow : Green;
    private static IBrush GateColor(float db) => float.IsPositiveInfinity(db) ? Red : db < 3 ? Green : Yellow;

    private static readonly FontFamily Inter = new("fonts:Inter#Inter");

    private static FormattedText Words(string text, double size, IBrush color, int weight = 400) =>
        new(text, CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface(Inter, FontStyle.Normal, (FontWeight)weight), size, color);

    private static void Write(DrawingContext to, FormattedText words, double x, double y, double across) => to.DrawText(words, new(x - words.Width * across, y - words.Height / 2));

    /// <summary>The marks with room for a number, always with the lowest one.</summary>
    private static HashSet<float> Labeled(double length, double gap)
    {
        var kept = new List<float>();
        foreach (float tick in Ticks)
        {
            if (kept.Count > 0 && Math.Abs(length * (Fraction(kept[^1]) - Fraction(tick))) < gap)
            {
                if (tick != Ticks[^1]) continue;
                kept.RemoveAt(kept.Count - 1);
            }
            kept.Add(tick);
        }
        return [.. kept];
    }

    private abstract class Meters : Control
    {
        protected ConsoleMetersView Owner { get; }
        protected IReadOnlyList<int> Channels { get; }
        protected IReadOnlyDictionary<int, string> Names { get; }
        protected bool HasNames { get; }

        protected Meters(ConsoleMetersView owner, IReadOnlyList<int> channels, IReadOnlyDictionary<int, string> names)
        {
            (Owner, Channels, Names) = (owner, channels, names);
            HasNames = channels.Any(c => names.GetValueOrDefault(c) is { Length: > 0 });
            ClipToBounds = true;
        }

        protected bool WithDynamics => Owner.settings.ShowsDynamics && !Owner.Mixes;

        protected (float Level, float Peak, ChannelDynamics Dynamics) At(int channel)
        {
            var m = Owner.meters;
            int i = channel - 1;
            return (i < m.Levels.Length ? m.Levels[i] : MeterFrame.Floor, i < m.Peaks.Length ? m.Peaks[i] : MeterFrame.Floor, i < m.Dynamics.Length ? m.Dynamics[i] : default);
        }

        protected static FormattedText Fitted(string text, double size, double width, IBrush color, int weight)
        {
            var words = Words(text, size, color, weight);
            (words.MaxTextWidth, words.MaxLineCount, words.Trimming) = (Math.Max(1, width), 1, TextTrimming.CharacterEllipsis);
            return words;
        }
    }

    private sealed class BridgeMeters(ConsoleMetersView owner, IReadOnlyList<int> channels, IReadOnlyDictionary<int, string> names) : Meters(owner, channels, names)
    {
        public override void Render(DrawingContext to)
        {
            const double scale = 24, light = 5, top = light + 3;
            double width = Bounds.Width, slot = Math.Max(1, (width - scale) / Math.Max(1, Channels.Count));
            bool named = HasNames && slot >= 14;
            double height = Bounds.Height - 14 - (named ? 16 : 0), track = height - top, words = Math.Clamp(slot * 0.5, 8, 11);
            if (width <= scale || track <= 4) return;
            var labeled = Labeled(track, 11);
            foreach (float tick in Ticks)
            {
                double y = top + track * (1 - Fraction(tick));
                to.FillRectangle(Track, new(scale, y - 0.5, width - scale, 1));
                if (labeled.Contains(tick)) Write(to, Words($"{tick:0}", 9, OnBlack.Secondary), scale - 4, Math.Clamp(y, 5, height - 5), 1);
            }

            double gap = Math.Min(4, slot * 0.2), room = Math.Max(1, slot - gap);
            bool dynamics = WithDynamics && room >= 9;
            double bar = dynamics ? Math.Round(room * 0.66) : room, side = room - bar - 1.5;
            int segments = (int)(track / 4);
            for (int i = 0; i < Channels.Count; i++)
            {
                double x = scale + i * slot + gap / 2, middle = scale + (i + 0.5) * slot;
                var (level, peak, squeeze) = At(Channels[i]);
                to.DrawRectangle(peak >= -0.5f ? Red : OnBlack.White(0.08), null, new Rect(x, 0, bar, light), 1.5, 1.5);
                to.DrawRectangle(Track, null, new Rect(x, top, bar, track), 2, 2);
                double lit = Fraction(level);
                if (segments >= 10)
                {
                    double step = track / segments;
                    for (int s = 0; s < segments && lit >= (s + 0.5) / segments; s++)
                        to.FillRectangle(ColorFor(-60 + 60f * (s + 1) / segments), new(x, top + track - (s + 1) * step + 1, bar, step - 1));
                }
                else if (lit > 0) to.FillRectangle(ColorFor(level), new(x, top + track * (1 - lit), bar, track * lit));
                if (Owner.settings.ShowsPeaks && peak > -60) to.FillRectangle(ColorFor(peak), new(x, Math.Max(top, top + track * (1 - Fraction(peak)) - 1), bar, 2));
                if (dynamics)
                {
                    if (squeeze.Gate is { } gate) to.DrawRectangle(GateColor(gate), null, new Rect(x + bar + 1.5, 0, side, light), 1.5, 1.5);
                    if (squeeze.Compressor is { } reduction)
                    {
                        to.DrawRectangle(Track, null, new Rect(x + bar + 1.5, top, side, track), 1.5, 1.5);
                        to.FillRectangle(Squeeze, new(x + bar + 1.5, top, side, track * Math.Clamp(reduction / 18, 0, 1)));
                    }
                }
                if (named && Names.GetValueOrDefault(Channels[i]) is { Length: > 0 } name) Write(to, Fitted(name, words, slot - 2, OnBlack.Primary, 500), middle, height + 9, 0.5);
                if (slot >= 8 || i % 4 == 0) Write(to, Words($"{Channels[i]}", Math.Min(10, words), OnBlack.Secondary), middle, Bounds.Height - 6, 0.5);
            }
        }
    }

    private sealed class RowMeters(ConsoleMetersView owner, IReadOnlyList<int> channels, IReadOnlyDictionary<int, string> names) : Meters(owner, channels, names)
    {
        public override void Render(DrawingContext to)
        {
            const double scale = 12, light = 6, squeezed = 32;
            double row = (Bounds.Height - scale) / Math.Max(1, Channels.Count), size = Math.Clamp(row * 0.55, 9, 15), value = Math.Min(12, size);
            double name = HasNames ? Math.Clamp(Bounds.Width * 0.3, 56, 150) : 0, left = 22 + (HasNames ? name + 6 : 0), width = Bounds.Width - left;
            if (row <= 1 || width <= 20) return;
            bool values = Owner.settings.ShowsValues, dynamics = WithDynamics && width >= 160;
            double bars = Math.Max(1, width - (values ? Math.Max(26, value * 2.6) + 6 : 0) - (dynamics ? 6 + light + 4 + squeezed : 0)), thick = Math.Clamp(row * 0.45, 3, 12);
            double yellow = bars * Fraction(-12), red = bars * Fraction(-3), extra = left + bars + 6, foot = Bounds.Height - scale / 2;
            var labeled = Labeled(bars, 24);
            foreach (float tick in Ticks)
            {
                double x = left + bars * Fraction(tick);
                to.FillRectangle(Track, new(x - 0.5, 0, 1, row * Channels.Count));
                if (labeled.Contains(tick)) Write(to, Words($"{tick:0}", 9, OnBlack.Secondary), x, foot, tick == -60 ? 0 : tick == 0 ? 1 : 0.5);
            }
            if (dynamics) Write(to, Words("GR", 9, OnBlack.Secondary), extra + light + 4, foot, 0);
            for (int i = 0; i < Channels.Count; i++)
            {
                double middle = row * (i + 0.5), y = middle - thick / 2;
                var (level, peak, squeeze) = At(Channels[i]);
                Write(to, Words($"{Channels[i]}", Math.Max(9, size - 2), OnBlack.Secondary), 18, middle, 1);
                if (Names.GetValueOrDefault(Channels[i]) is { Length: > 0 } called) Write(to, Fitted(called, size, name, OnBlack.Primary, 500), 22, middle, 0);
                double lit = bars * Fraction(level);
                using (to.PushClip(new RoundedRect(new Rect(left, y, bars, thick), 2)))
                {
                    to.FillRectangle(Track, new(left, y, bars, thick));
                    to.FillRectangle(Green, new(left, y, Math.Min(lit, yellow), thick));
                    if (lit > yellow) to.FillRectangle(Yellow, new(left + yellow, y, Math.Min(lit, red) - yellow, thick));
                    if (lit > red) to.FillRectangle(Red, new(left + red, y, lit - red, thick));
                    if (Owner.settings.ShowsPeaks && peak > -60) to.FillRectangle(ColorFor(peak), new(left + bars * Fraction(peak) - 1, y, 2, thick));
                }
                if (dynamics)
                {
                    if (squeeze.Gate is { } gate) to.DrawEllipse(GateColor(gate), null, new Point(extra + light / 2, middle), light / 2, light / 2);
                    if (squeeze.Compressor is { } reduction)
                    {
                        to.DrawRectangle(Track, null, new Rect(extra + light + 4, y, squeezed, thick), 2, 2);
                        to.FillRectangle(Squeeze, new(extra + light + 4, y, squeezed * Math.Clamp(reduction / 18, 0, 1), thick));
                    }
                }
                if (values) Write(to, Words(level >= -60 ? $"{MathF.Round(level):0}" : "–", value, OnBlack.Secondary), Bounds.Width, middle, 1);
            }
        }
    }
}

/// <summary>A button for each in-ear mix that plays it on the processor's cue output.</summary>
public sealed class KlangCueView : GearView
{
    private readonly KlangCueSettings settings;
    private DeviceProfile? device;
    private KlangProcessor? processor;
    private (string Text, DateTimeOffset At)? refusal;

    public KlangCueView(ModuleModel module, ModuleContext context) : base(context) => settings = KlangCueSettings.From(module);

    protected override IDisposable? Hold()
    {
        device = settings.Device(Gear.Connections.Devices);
        var lease = device is null ? null : Gear.HoldKlang(device);
        processor = lease?.Value;
        return lease;
    }

    private int Cued => device is null ? 0 : Gear.CuedMixes.GetValueOrDefault(device.Id);

    private string? Blocked => !Context.IsLive && !settings.WorksWhileEditing ? "Cue buttons work in Live Mode."
        : Gear.KlangControl(device!).Problem(device!) is { } problem ? problem
        : processor?.Phase != KlangPhase.Online ? $"Waiting for {device!.Name} to answer." : null;

    private string? Refusal => refusal is { } r && Gear.Network.Now() - r.At < TimeSpan.FromSeconds(5) ? r.Text : null;

    protected override object Shown() => (device, processor?.Phase, processor?.Failure, processor?.MixCount, string.Join('\n', processor?.Mixes.Select(m => $"{m.Key} {m.Value}") ?? []), Cued, (device is null ? null : Blocked, Refusal));

    private async void Cue(int mix)
    {
        if (Blocked is { } reason) refusal = (reason, Gear.Network.Now());
        else if (processor is { } p && await p.Cue(mix)) (Gear.CuedMixes[device!.Id], refusal) = (mix, null);
        else refusal = ($"{device!.Name} isn’t connected.", Gear.Network.Now());
    }

    protected override Control Draw()
    {
        if (device is null)
            return settings.DeviceId is not null ? ModuleViews.Unavailable("Processor removed", "Choose another in this tile's settings.") : ModuleViews.Unavailable("No processor chosen", "Choose a KLANG processor in this tile's settings.");
        if (!device.IsEnabled) return ModuleViews.Unavailable($"{device.Name} is turned off", "Turn it on in Settings › External Devices.");
        string? blocked = Blocked;
        var page = new DockPanel { Margin = new(10) };
        void Place(Control control, Dock side, Thickness margin)
        {
            control.Margin = margin;
            DockPanel.SetDock(control, side);
            page.Children.Add(control);
        }

        bool online = processor?.Phase == KlangPhase.Online;
        var (color, word) = processor?.Phase switch
        {
            KlangPhase.Online => (Brushes.LimeGreen, Cued == 0 ? "Cue off" : $"Cueing {processor.MixName(Cued)}"),
            KlangPhase.VersionRefused => (OnBlack.Red, "Version refused"),
            KlangPhase.Failed or KlangPhase.NotAnswering => (OnBlack.Red, "Not answering"),
            _ => ((IBrush)Brushes.Orange, "Connecting"),
        };
        var name = OnBlack.Text(device.Name, 11, 600);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        Place(OnBlack.Split(new DockPanel { Children = { ConsoleMetersView.Dot(color), name } }, OnBlack.Text(word, 11, online ? 400 : 500, online ? OnBlack.Secondary : color)), Dock.Top, new(0, 0, 0, 8));
        double height = Bounds.Height - 20 - 23;
        if ((Refusal ?? blocked) is { } line)
        {
            var words = OnBlack.Wrapped(line, 11, Refusal is not null ? Brushes.Gold : OnBlack.Secondary);
            words.MaxLines = 2;
            words.Measure(new(Math.Max(1, Bounds.Width - 20), double.PositiveInfinity));
            height -= words.DesiredSize.Height + 8;
            Place(words, Dock.Bottom, new(0, 8, 0, 0));
        }
        if (settings.ShowsOff)
        {
            var off = OnBlack.Button(OnBlack.Row(6, OnBlack.Icon(Icons.VolumeOff, 14), OnBlack.Text("Cue Off", 13, 500)), () => Cue(0), null, 7, OnBlack.Fill);
            (off.Height, off.HorizontalAlignment, off.IsEnabled) = (30, HorizontalAlignment.Stretch, blocked is null);
            AutomationProperties.SetName(off, "Cue Off");
            height -= 38;
            Place(off, Dock.Bottom, new(0, 8, 0, 0));
        }

        var mixes = settings.Shown(processor?.MixCount ?? 0);
        var (columns, row, scrolls) = settings.Layout(Bounds.Width - 20, height, mixes.Count);
        var grid = new UniformGrid { Columns = columns, ColumnSpacing = 6, RowSpacing = 6, VerticalAlignment = VerticalAlignment.Top };
        foreach (int mix in mixes) grid.Children.Add(Button(mix, row, blocked is null));
        page.Children.Add(new ScrollViewer { Content = grid, VerticalScrollBarVisibility = scrolls ? ScrollBarVisibility.Auto : ScrollBarVisibility.Disabled });
        return page;
    }

    private Button Button(int mix, double height, bool enabled)
    {
        bool cued = Cued == mix;
        string given = processor?.Mixes.GetValueOrDefault(mix) ?? "", label = given.Length > 0 ? given : $"Mix {mix}";
        IBrush color = cued ? Brushes.Black : OnBlack.Primary;
        var words = OnBlack.Column(0, new Viewbox { Child = OnBlack.Text(label, 13, cued ? 600 : 400, color), Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, MaxHeight = 18 });
        if (given.Length > 0 && height >= 34)
        {
            var number = OnBlack.Text($"{mix}", 10, 400, color);
            (number.Opacity, number.HorizontalAlignment) = (0.7, HorizontalAlignment.Center);
            words.Children.Add(number);
        }
        var button = OnBlack.Button(words, () => Cue(cued && settings.TapTurnsOff ? 0 : mix), null, 8, cued ? Brushes.Gold : OnBlack.Fill);
        (button.Height, button.Padding, button.HorizontalAlignment, button.IsEnabled) = (height, new(4, 2), HorizontalAlignment.Stretch, enabled);
        (button.BorderBrush, button.BorderThickness) = (OnBlack.White(cued ? 0 : 0.12), new(1));
        AutomationProperties.SetName(button, label);
        AutomationProperties.SetItemStatus(button, cued ? "Cued" : "");
        return button;
    }
}
