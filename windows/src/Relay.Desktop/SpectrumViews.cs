using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Audio;

namespace Relay.Desktop;

/// <summary>What RTA and Spectrograph tiles share: they draw 30 times a second and show a crosshair under the pointer in Live Mode.</summary>
public abstract class SpectrumView : GearView
{
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1 / 30.0) };

    /// <summary>The control to draw again when there's something new.</summary>
    protected Control? Picture { get; set; }
    protected Point? Pointing { get; private set; }

    protected SpectrumView(ModuleContext context) : base(context) => timer.Tick += (_, _) => { if (HasNews()) Picture?.InvalidateVisual(); };

    protected abstract bool HasNews();

    protected static void Stop(IEnumerable<IDisposable> all)
    {
        foreach (var one in all) one.Dispose();
    }

    /// <summary>Several things that end together.</summary>
    protected sealed class Group(IReadOnlyList<IDisposable> all) : IDisposable
    {
        public void Dispose() => Stop(all);
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        timer.Start();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        timer.Stop();
        base.OnDetachedFromVisualTree(e);
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        if (Context.IsLive && Picture is { } picture) Point(e.GetPosition(picture));
    }

    protected override void OnPointerExited(PointerEventArgs e)
    {
        base.OnPointerExited(e);
        Point(null);
    }

    private void Point(Point? at)
    {
        Pointing = at;
        Picture?.InvalidateVisual();
    }

    protected static Border Paused()
    {
        var words = OnBlack.Text("Paused", 11, 400, OnBlack.White(0.7));
        return new() { Child = words, Background = new SolidColorBrush(Colors.Black, 0.35).ToImmutable(), CornerRadius = new(8), Padding = new(10, 6), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, IsHitTestVisible = false };
    }

    /// <summary>Why none of these inputs can be heard, or null while any can.</summary>
    protected string? WhyNot(IEnumerable<string?> inputs)
    {
        string? why = null;
        foreach (var monitor in Gear.Inputs.Running.Where(m => inputs.Contains(m.InputId, StringComparer.OrdinalIgnoreCase)))
        {
            if (monitor.Failure is not { } failure) return null;
            why ??= failure;
        }
        return why;
    }

    protected static StackPanel NoSignal(string why)
    {
        var words = OnBlack.Column(2, OnBlack.Text("No signal from input", 11, 600, Brushes.Orange), OnBlack.Wrapped(why, 11, OnBlack.Secondary));
        foreach (var line in words.Children.OfType<TextBlock>()) line.TextAlignment = TextAlignment.Center;
        (words.Margin, words.VerticalAlignment, words.IsHitTestVisible) = (new(10, 0), VerticalAlignment.Center, false);
        return words;
    }

    protected static readonly IPen Crosshair = new Pen(OnBlack.White(0.5), 0.75).ToImmutable();

    protected static string Level(double db, string unit) => db.ToString("0.0", CultureInfo.InvariantCulture) + " " + unit;

    /// <summary>A small label beside the crosshair, kept inside the picture.</summary>
    protected static void Readout(DrawingContext to, Size size, Point near, IReadOnlyList<(IBrush? Color, string Text)> lines)
    {
        const double row = 15;
        var words = lines.Select(l => Drawn.Words(l.Text, 11, Brushes.White, 500)).ToList();
        double width = lines.Zip(words, (l, w) => w.Width + (l.Color is null ? 0 : 10)).Max() + 10, height = lines.Count * row + 4;
        double x = near.X + 6 + width > size.Width ? near.X - width - 6 : near.X + 6, y = near.Y - height - 4 < 0 ? near.Y + 4 : near.Y - height - 4;
        (x, y) = (Math.Max(0, Math.Min(size.Width - width, x)), Math.Max(0, Math.Min(size.Height - height, y)));
        to.DrawRectangle(new SolidColorBrush(Colors.Black, 0.55), null, new Rect(x, y, width, height), 3, 3);
        for (int i = 0; i < lines.Count; i++)
        {
            double middle = y + 2 + row * (i + 0.5), left = x + 5;
            if (lines[i].Color is { } color)
            {
                to.DrawEllipse(color, null, new Point(left + 3, middle), 3, 3);
                left += 10;
            }
            Drawn.Write(to, words[i], left, middle, 0);
        }
    }
}

/// <summary>A real-time analyzer: how loud each part of the sound is, from low to high.</summary>
public sealed class RtaView : SpectrumView
{
    private static readonly (double Hz, string Name)[] Octaves = [(63, "63"), (125, "125"), (250, "250"), (500, "500"), (1000, "1k"), (2000, "2k"), (4000, "4k"), (8000, "8k"), (16000, "16k")];

    /// <summary>One input's bands. Sound arrives on the device's thread while the window draws.</summary>
    private sealed class Trace(RtaBands bands)
    {
        private bool heard, news;

        /// <summary>The levels as they were at one moment, or null before any sound.</summary>
        public (double[] Levels, double[] Peaks)? Now()
        {
            lock (bands) return heard ? ([.. bands.Levels], [.. bands.Peaks]) : null;
        }

        public bool HasNews()
        {
            lock (bands)
            {
                bool was = news;
                news = false;
                return was;
            }
        }

        public void Hear(Spectrum? spectrum, RtaSettings s)
        {
            lock (bands)
            {
                news = true;
                heard = spectrum is not null;
                if (spectrum is not null) bands.Add(spectrum, s.Slow, s.PeakFall, s.Range.Calibrated ? spectrum.Calibration : 0, s.Weighting);
            }
        }
    }

    private readonly ModuleModel module;
    private readonly Dictionary<string, Trace> traces = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> hidden;
    private readonly IReadOnlyList<double> centers;
    private RtaSettings settings;

    public RtaView(ModuleModel module, ModuleContext context) : base(context)
    {
        this.module = module;
        settings = RtaSettings.From(module, Gear.Calibration);
        centers = new RtaBands(settings.Resolution, settings.Lowest, settings.Highest).Centers;
        if (context.IsLive && context.HiddenInputs.TryGetValue(module.Id, out var picked)) hidden = picked;
        else hidden = settings.Hidden.ToHashSet(StringComparer.OrdinalIgnoreCase);
    }

    private IReadOnlyList<AudioInput> Inputs => [.. settings.Inputs.Select(Gear.Connections.AudioInput).OfType<AudioInput>()];

    protected override IDisposable? Hold()
    {
        // The calibration may be what changed.
        settings = RtaSettings.From(module, Gear.Calibration);
        if (!Context.IsLive || !settings.IsEnabled) return null;
        var held = new List<IDisposable>();
        foreach (var input in Inputs)
        {
            if (!traces.TryGetValue(input.Id, out var trace)) traces[input.Id] = trace = new(new(settings.Resolution, settings.Lowest, settings.Highest));
            var lease = Gear.HoldInput(input.Id)!;
            var now = settings;
            held.Add(lease.Value.Listen(settings.Resolution, spectrum => trace.Hear(spectrum, now)));
            held.Add(lease);
        }
        return new Group(held);
    }

    protected override bool HasNews() => traces.Values.Count(t => t.HasNews()) > 0;

    protected override object Shown() =>
        (Context.IsLive, string.Join('\n', Inputs.Select(i => $"{i.Id} {i.Name} {i.Color}")), string.Join(',', hidden.Order(StringComparer.Ordinal)), traces.Values.Any(t => t.Now() is not null), settings.Range, Failure);

    protected override Control Draw()
    {
        Picture = null;
        if (settings.Inputs.Count == 0) return ModuleViews.Unavailable("No input chosen", "Choose an input in this tile's settings.");
        var inputs = Inputs;
        if (inputs.Count == 0) return ModuleViews.Unavailable("Input not available", "Choose an input in this tile's settings.");
        Picture = new Chart(this, inputs) { Margin = new(6) };
        AutomationProperties.SetName(Picture, "RTA, " + string.Join(", ", inputs.Select(i => i.Name)));
        // Transparent, so the pointer is noticed between the bars too.
        var panel = new Panel { Background = Brushes.Transparent, Opacity = settings.IsEnabled ? 1 : 0.45, Children = { Picture } };
        if (!Context.IsLive || !settings.IsEnabled) panel.Children.Add(Paused());
        else if (traces.Values.All(t => t.Now() is null))
        {
            var waiting = OnBlack.Text("Waiting…", 11, 400, OnBlack.Secondary);
            waiting.HorizontalAlignment = HorizontalAlignment.Center;
            panel.Children.Add(Failure is null ? waiting : NoSignal(Failure));
        }
        if (inputs.Count > 1) panel.Children.Add(Legend(inputs));
        return panel;
    }

    private string? Failure => Context.IsLive && settings.IsEnabled ? WhyNot(settings.Inputs) : null;

    private StackPanel Legend(IReadOnlyList<AudioInput> inputs)
    {
        var row = OnBlack.Row(6);
        (row.Margin, row.HorizontalAlignment, row.VerticalAlignment, row.IsHitTestVisible) = (new(6), HorizontalAlignment.Left, VerticalAlignment.Top, Context.IsLive);
        foreach (var input in inputs)
        {
            bool off = hidden.Contains(input.Id);
            var color = input.Color.ToBrush();
            var name = OnBlack.Text(input.Name, 11, 500, Brushes.White);
            (name.TextTrimming, name.MaxWidth) = (TextTrimming.CharacterEllipsis, 84);
            if (off) name.TextDecorations = TextDecorations.Strikethrough;
            var chip = OnBlack.Button(OnBlack.Row(4, off ? OnBlack.Icon(Icons.EyeOff, 10, color) : new Ellipse { Width = 7, Height = 7, Fill = color, VerticalAlignment = VerticalAlignment.Center }, name), () =>
            {
                if (!hidden.Remove(input.Id)) hidden.Add(input.Id);
                // Remembered while this dashboard is open, for when the tile is drawn again.
                Context.HiddenInputs[module.Id] = hidden;
                Redraw();
            }, off ? $"Show {input.Name}" : $"Hide {input.Name}", 99, new SolidColorBrush(Colors.Black, 0.4).ToImmutable());
            (chip.Padding, chip.Opacity) = (new(6, 3), off ? 0.6 : 1);
            AutomationProperties.SetItemStatus(chip, off ? "Hidden" : "Shown");
            row.Children.Add(chip);
        }
        return row;
    }

    private sealed class Chart : Control
    {
        private const double Top = 8;
        private readonly RtaView owner;
        private readonly IReadOnlyList<AudioInput> inputs;

        public Chart(RtaView owner, IReadOnlyList<AudioInput> inputs) => (this.owner, this.inputs, ClipToBounds) = (owner, inputs, true);

        private double Y(double db, double height)
        {
            var range = owner.settings.Range;
            return Top + (height - Top) * (1 - Math.Clamp((db - range.Low) / (range.High - range.Low), 0, 1));
        }

        /// <summary>Which band an octave's label goes with, or null when the tile doesn't show it.</summary>
        private int? Band(double hz)
        {
            int best = 0;
            for (int i = 1; i < owner.centers.Count; i++)
                if (Math.Abs(owner.centers[i] - hz) < Math.Abs(owner.centers[best] - hz)) best = i;
            return Math.Abs(owner.centers[best] - hz) / hz < 0.3 ? best : null;
        }

        public override void Render(DrawingContext to)
        {
            var s = owner.settings;
            int count = owner.centers.Count;
            double width = Bounds.Width, height = Bounds.Height - (s.ShowsFrequencies ? 20 : 0), span = s.Range.High - s.Range.Low;
            if (width < 10 || height < 20 || span <= 0 || count == 0) return;
            double slot = width / count;

            double step = span > 40 ? 10 : span > 20 ? 6 : 3, words = (height - Top) * step / span >= 16 ? 11 : 9;
            for (double db = Math.Ceiling(s.Range.Low / step) * step; db <= s.Range.High; db += step)
            {
                double y = Y(db, height);
                to.DrawLine(new Pen(OnBlack.White(db == 0 ? 0.3 : 0.12), 0.5), new(0, y), new(width, y));
            }
            foreach (var (hz, name) in Octaves)
            {
                if (Band(hz) is not { } band) continue;
                double x = (band + 0.5) * slot;
                to.DrawLine(new Pen(OnBlack.White(0.1), 0.5), new(x, Top), new(x, height));
                if (s.ShowsFrequencies) Drawn.Write(to, Drawn.Words(name, width / Octaves.Length >= 26 ? 11 : 9, OnBlack.White(0.75)), x, height + 11, 0.5);
            }
            if (s.ShowsFrequencies) to.DrawLine(new Pen(OnBlack.White(0.15), 0.5), new(0, height), new(width, height));

            var shown = inputs.Where(i => !owner.hidden.Contains(i.Id)).Select(i => (Input: i, Now: owner.traces.GetValueOrDefault(i.Id)?.Now())).Where(t => t.Now is not null)
                .Select(t => (t.Input, t.Now!.Value.Levels, t.Now.Value.Peaks)).ToList();
            foreach (var (input, levels, peaks) in shown)
            {
                bool main = Json.SameId(input.Id, s.InputId);
                if (main && !s.IsCurve) Bars(to, levels, peaks, input, slot, height);
                else Curve(to, levels, input.Color.ToColor(), main, width, height);
            }
            // Over the bars, so they can always be read.
            if (s.ShowsLevels)
                for (double db = Math.Ceiling(s.Range.Low / step) * step; db <= s.Range.High; db += step)
                {
                    double y = Y(db, height) - 1;
                    if (y > words) to.DrawText(Drawn.Words($"{db:0}", words, OnBlack.White(0.75)), new(2, y - words * 1.25));
                }

            if (owner.Pointing is not { } at || shown.Count == 0 || at.X < 0 || at.X > width || at.Y < 0 || at.Y > height) return;
            int over = Math.Clamp((int)(at.X / slot), 0, count - 1);
            double line = s.IsCurve && count > 1 ? over * width / (count - 1) : (over + 0.5) * slot, level = Y(shown[0].Levels[over], height);
            to.DrawLine(Crosshair, new(line, 0), new(line, height));
            to.DrawLine(Crosshair, new(0, level), new(width, level));
            to.DrawEllipse(Brushes.White, null, new Point(line, level), 2.5, 2.5);
            string hertz = Drawn.Frequency(owner.centers[over]);
            Readout(to, new(width, height), new(line, level), shown.Count == 1 ? [(null, $"{hertz}  {Level(shown[0].Levels[over], s.Range.Unit)}")]
                : [(null, hertz), .. shown.Select(t => ((IBrush?)t.Input.Color.ToBrush(), Level(t.Levels[over], s.Range.Unit)))]);
        }

        private void Bars(DrawingContext to, double[] levels, double[] peaks, AudioInput input, double slot, double height)
        {
            var s = owner.settings;
            double bar = slot - (slot > 4 ? Math.Min(1, slot * 0.15) : 0);
            var usual = new SolidColorBrush(input.Color.ToColor(), s.Opacity);
            IBrush[] limits = s.HasLimits ? [.. new[] { s.Normal, s.WarningColor, s.AlertColor }.Select(c => new SolidColorBrush(c.ToColor(), s.Opacity))] : [];
            var peak = OnBlack.White(Math.Min(1, 0.7 * s.Opacity));
            for (int i = 0; i < levels.Length; i++)
            {
                double y = Y(levels[i], height), x = i * slot;
                if (y < height) to.DrawRectangle(limits.Length == 0 ? usual : limits[levels[i] >= s.Alert ? 2 : levels[i] >= s.Warning ? 1 : 0], null, new Rect(x, y, bar, height - y), 2, 2);
                if (s.ShowsPeaks) to.FillRectangle(peak, new(x, Math.Clamp(Y(peaks[i], height), Top, height - 0.5) - 0.75, bar, 1.5));
            }
        }

        private void Curve(DrawingContext to, double[] levels, Color color, bool filled, double width, double height)
        {
            if (levels.Length < 2) return;
            double step = width / (levels.Length - 1), opacity = owner.settings.Opacity;
            StreamGeometry Shape(bool closed)
            {
                var shape = new StreamGeometry();
                using var path = shape.Open();
                path.BeginFigure(new(0, closed ? height : Y(levels[0], height)), closed);
                for (int i = closed ? 0 : 1; i < levels.Length; i++) path.LineTo(new(i * step, Y(levels[i], height)));
                if (closed) path.LineTo(new(width, height));
                path.EndFigure(closed);
                return shape;
            }
            if (filled) to.DrawGeometry(new SolidColorBrush(color, 0.35 * opacity), null, Shape(true));
            to.DrawGeometry(null, new Pen(new SolidColorBrush(color, 0.9 * opacity), 1.5, lineJoin: PenLineJoin.Round), Shape(false));
        }
    }
}

/// <summary>A waterfall of the sound: low to high across, the newest at the top, and color for how loud.</summary>
public sealed class SpectrographView : SpectrumView
{
    private static readonly (double Hz, string Name)[] Marks = [(50, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"), (5000, "5k"), (10000, "10k")];

    private readonly ModuleModel module;
    private readonly TabModel tab;
    private readonly Spectrogram history;
    private readonly uint[] colors;
    private SpectrographSettings settings;
    private int drawn = -1;

    public SpectrographView(ModuleModel module, TabModel tab, ModuleContext context) : base(context)
    {
        (this.module, this.tab) = (module, tab);
        settings = SpectrographSettings.From(module, tab, Gear.Calibration);
        (history, colors) = (new(settings.IsLinear), Spectrogram.Colors(settings));
    }

    protected override IDisposable? Hold()
    {
        settings = SpectrographSettings.From(module, tab, Gear.Calibration);
        if (!Context.IsLive || !settings.IsEnabled || Gear.HoldInput(settings.InputId) is not { } lease) return null;
        var now = settings;
        // As fine as an RTA in twelfths of an octave.
        var listening = lease.Value.Listen("twelfthOct", spectrum =>
        {
            if (spectrum is null) history.Clear();
            else history.Add(spectrum, now.RowsPerSecond, now.Range.Calibrated);
        });
        return new Group([listening, lease]);
    }

    protected override bool HasNews()
    {
        if (history.Version == drawn) return false;
        drawn = history.Version;
        return true;
    }

    protected override object Shown() => (Context.IsLive, Gear.Connections.AudioInput(settings.InputId) is not null, settings.Range, Failure);

    protected override Control Draw()
    {
        Picture = null;
        if (settings.InputId is null) return ModuleViews.Unavailable("No input chosen", "Choose an input in this tile's settings.");
        if (Gear.Connections.AudioInput(settings.InputId) is not { } input) return ModuleViews.Unavailable("Input not available", "Choose an input in this tile's settings.");
        history.Resize((int)(Bounds.Height - (settings.ShowsFrequencies ? 20 : 0)));
        Picture = new Waterfall(this);
        AutomationProperties.SetName(Picture, $"Spectrograph, {input.Name}");
        var panel = new Panel { Background = Brushes.Black, Opacity = settings.IsEnabled ? 1 : 0.45, Children = { Picture } };
        if (!Context.IsLive || !settings.IsEnabled) panel.Children.Add(Paused());
        else if (Failure is { } failure) panel.Children.Add(NoSignal(failure));
        return panel;
    }

    private string? Failure => Context.IsLive && settings.IsEnabled ? WhyNot([settings.InputId]) : null;

    private sealed class Waterfall : Control
    {
        private readonly SpectrographView owner;
        private uint[] pixels = [];
        private WriteableBitmap? picture;

        public Waterfall(SpectrographView owner)
        {
            (this.owner, ClipToBounds) = (owner, true);
            RenderOptions.SetBitmapInterpolationMode(this, BitmapInterpolationMode.None);
        }

        protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
        {
            picture?.Dispose();
            picture = null;
            base.OnDetachedFromVisualTree(e);
        }

        private unsafe bool Paint()
        {
            if (owner.history.Draw(ref pixels, owner.settings.Range, owner.colors) is not { } size) return false;
            var wanted = new PixelSize(size.Width, size.Height);
            if (picture?.PixelSize != wanted)
            {
                picture?.Dispose();
                picture = new(wanted, new(96, 96), PixelFormat.Bgra8888, AlphaFormat.Opaque);
            }
            using var target = picture.Lock();
            for (int y = 0; y < size.Height; y++)
                pixels.AsSpan(y * size.Width, size.Width).CopyTo(new Span<uint>((void*)(target.Address + y * target.RowBytes), size.Width));
            return true;
        }

        public override void Render(DrawingContext to)
        {
            var s = owner.settings;
            double width = Bounds.Width, height = Math.Max(1, Bounds.Height - (s.ShowsFrequencies ? 20 : 0));
            if (Paint())
                using (to.PushOpacity(s.Opacity)) to.DrawImage(picture!, new Rect(picture!.Size), new Rect(0, 0, width, height));

            var (low, high) = owner.history.Frequencies;
            double Across(double hz) => s.IsLinear ? (hz - low) / (high - low) : Math.Log(hz / low) / Math.Log(high / low);
            double size = width / Marks.Length >= 26 ? 11 : 9, last = double.NegativeInfinity;
            foreach (var (hz, name) in Marks)
            {
                if (hz < low || hz > high) continue;
                double x = width * Across(hz);
                to.DrawLine(new Pen(OnBlack.White(0.12), 0.5), new(x, 0), new(x, height));
                if (!s.ShowsFrequencies) continue;
                // Moved in from the tile's corners, and left out where it would touch the one before.
                var words = Drawn.Words(name, size, OnBlack.White(0.75), 500);
                double left = Math.Clamp(x - words.Width / 2, 6, Math.Max(6, width - 6 - words.Width));
                if (left < last + 4) continue;
                Drawn.Write(to, words, left, height + 10, 0);
                last = left + words.Width;
            }

            if (owner.Pointing is not { } at || width <= 0 || owner.history.At(at.X / width, at.Y / height) is not { } level) return;
            double f = at.X / width, under = s.IsLinear ? low + f * (high - low) : low * Math.Pow(high / low, f);
            to.DrawLine(Crosshair, new(at.X, 0), new(at.X, height));
            to.DrawLine(Crosshair, new(0, at.Y), new(width, at.Y));
            Readout(to, new(width, height), at, [(null, $"{Drawn.Frequency(under)}  {Level(level, s.Range.Unit)}")]);
        }
    }
}
