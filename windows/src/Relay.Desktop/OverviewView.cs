using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Every wireless channel at once, with what needs attention first.</summary>
public sealed class OverviewView : GearView
{
    private readonly OverviewSettings settings;
    private readonly TabModel tab;
    private readonly TileText text;
    private readonly WirelessOverview overview = new();
    private readonly List<(DeviceProfile Device, ShureReceiver? Shure, SennheiserReceiver? Sennheiser)> receivers = [];
    private List<ShureCharger> chargers = [];
    private IReadOnlyList<OverviewChannel> channels = [];
    private BatteryCheck? check;
    private IReadOnlyList<FrequencyConflict> conflicts = [];
    private string conflictKey = "";
    private bool? iems;

    // The page stays while its parts are drawn again, so the list keeps its place.
    private readonly ContentControl controls = new();
    private readonly ScrollViewer list = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly DockPanel page;
    private readonly List<AudioLight> lights = [];
    private readonly List<(Border Border, Color Color)> blinking = [];

    // What a click opened
    private readonly Border details = new() { Padding = new(14) };
    private readonly Flyout flyout;
    private Func<Control>? detail;
    private bool allowsChanges, sendFailed, pressed;
    private object last = "";

    public OverviewView(ModuleModel module, TileModel tile, TabModel tab, ModuleContext context) : base(context)
    {
        (settings, this.tab, text) = (new(module.Json.Obj("shureOverviewConfig") ?? []), tab, new(tile, 20));
        controls.Margin = new(0, 0, 0, 8);
        DockPanel.SetDock(controls, Dock.Top);
        page = new DockPanel { Margin = new(8), Children = { controls, list } };
        flyout = new Flyout { Content = details, Placement = PlacementMode.Pointer };
        flyout.Closed += (_, _) => (detail, details.Child, pressed) = (null, null, false);
        // Nothing is drawn again between pressing a button and letting go, or the click would be lost.
        foreach (Control part in new Control[] { this, details })
        {
            part.AddHandler(PointerPressedEvent, (_, _) => pressed = true, RoutingStrategies.Tunnel, true);
            part.AddHandler(PointerReleasedEvent, (_, _) => pressed = false, RoutingStrategies.Bubble, true);
            part.PointerCaptureLost += (_, _) => pressed = false;
        }
    }

    private bool Live => Context.IsLive;
    private double Detail => text.Size * 0.46;
    private DateTimeOffset Now => Gear.Network.Now();

    protected override IDisposable? Hold()
    {
        Release();
        var devices = settings.Devices(Gear.Connections.Devices);
        var held = new Held();
        // Bigger rigs are asked for levels less often, as on the Mac.
        int count = devices.Sum(d => d.Channels), size = count <= 8 ? 0 : count <= 16 ? 1 : count <= 24 ? 2 : 3;
        int rate = settings.Audio == 2 ? new[] { 100, 200, 350, 500 }[size] : new[] { 300, 600, 900, 1200 }[size];
        foreach (var device in devices)
        {
            var shure = Live && device.Kind == DeviceProfile.Shure ? Gear.HoldShure(device) : null;
            var sennheiser = Live && device.Kind == DeviceProfile.Sennheiser ? Gear.HoldSennheiser(device) : null;
            shure?.Value.Want(this, rate);
            if (shure is not null) held.Leases.Add(shure);
            if (sennheiser is not null) held.Leases.Add(sennheiser);
            receivers.Add((device, shure?.Value, sennheiser?.Value));
        }
        var watched = Live ? settings.Chargers.Where(c => c.Host.Length > 0).Select(c => Gear.Chargers.Hold(c.Endpoint)).ToList() : [];
        held.Leases.AddRange(watched);
        chargers = [.. watched.Select(w => w.Value)];
        return held;
    }

    private sealed class Held : IDisposable
    {
        public List<IDisposable> Leases { get; } = [];
        public void Dispose() => Leases.ForEach(l => l.Dispose());
    }

    private void Release()
    {
        foreach (var (_, shure, _) in receivers) shure?.Want(this, null);
        receivers.Clear();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Context.Tick += Animate;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Context.Tick -= Animate;
        flyout.Hide();
        Release();
        Gear.Alerts.Report(this, null, false, Now);
        base.OnDetachedFromVisualTree(e);
    }

    private void Animate()
    {
        foreach (var light in lights) light.InvalidateVisual();
        bool bright = Now.ToUnixTimeSeconds() % 2 == 0;
        foreach (var (border, color) in blinking)
        {
            border.BorderBrush = new SolidColorBrush(color, bright ? 0.9 : 0.35);
            border.BorderThickness = new(bright ? 1.8 : 1);
            border.Background = new SolidColorBrush(color, bright ? 0.08 : 0.03);
        }
    }

    // Readings

    private IEnumerable<WirelessReading> Readings()
    {
        for (int order = 0; order < receivers.Count; order++)
        {
            var (device, shure, sennheiser) = receivers[order];
            if (device.Kind == DeviceProfile.Sennheiser)
            {
                foreach (var c in sennheiser?.State.Channels ?? [])
                    yield return new($"sennheiser-{device.Id}-{c.Number}", device.Id, device.Name, order, c.Number, device.IsIem)
                    {
                        Name = c.Name, Frequency = c.Megahertz?.ToString("0.000 MHz", System.Globalization.CultureInfo.InvariantCulture), Battery = c.Battery,
                        RfBars = c.Rf is { } rf ? (int)Math.Round(Math.Clamp(rf, 0, 1) * 5, MidpointRounding.AwayFromZero) : null,
                        IsConnected = sennheiser!.IsConnected, WasConnected = sennheiser.HeardAt is not null, IsOn = sennheiser.IsConnected ? c.IsOn : null,
                        // One that sends only changes can be quiet for a long time and still be fine.
                        HeardAt = sennheiser.IsConnected ? Now : c.HeardAt,
                    };
                continue;
            }
            if (shure is { IsConnected: true }) Gear.Hear(device, shure);
            for (int n = 1; n <= device.Channels; n++)
            {
                var c = shure?.State[n];
                yield return new($"{device.Id}-{n}", device.Id, device.Name, order, n, device.IsIem)
                {
                    Name = device.IemName(n) ?? device.HeardName(n), Frequency = c?.Frequency, Battery = c?.BatteryPercent, BatteryMinutes = c?.IsOn(Now) == false ? null : c?.BatteryMinutes, RfBars = c?.RfBars,
                    IsOn = c?.IsOn(Now), IsConnected = shure?.IsConnected == true, WasConnected = shure?.WasConnected == true, HeardAt = shure?.HeardAt,
                    IsStarting = shure is { IsConnected: true } && Now - shure.StartedAt < TimeSpan.FromSeconds(shure.HeardAt is null ? 4 : 2),
                    Interference = c?.Status.Interference == true, EncryptionMismatch = c?.Status.EncryptionMismatch == true,
                };
            }
        }
    }

    protected override object Shown()
    {
        var now = Now;
        var readings = Readings().ToList();
        // One that hasn't been reached since Live Mode started isn't lost.
        if (Live) Gear.History.Record([.. readings.Where(r => r.IsConnected || r.WasConnected)], now);
        channels = overview.Judge(settings, readings, now);
        check = Live && BatteryCheck.Target(settings, tab.Json.Arr("pcoServiceWindows"), now) is { } target ? BatteryCheck.From(settings, target, channels, now) : null;

        var frequencies = settings.ChecksFrequencies
            ? channels.Select(c => FrequencyConflict.KHzFrom(c.Reading.Frequency) is { } kHz ? new FrequencyChannel(c.Id, c.Name, kHz) : null).OfType<FrequencyChannel>().ToList() : [];
        string key = string.Join('\n', frequencies.OrderBy(f => f.Id, StringComparer.Ordinal));
        if (key != conflictKey) (conflictKey, conflicts) = (key, FrequencyConflict.Find(frequencies, settings.Spacing, settings.Margin));
        Gear.Alerts.Report(this, Live && settings.Alerts ? WirelessAlert.From(settings, channels, check) : null, settings.AlertSound, now);

        if (pressed) return last;
        // The time something was last heard changes all the time, and only shows where it's asked for.
        string rows = string.Join('\n', channels.Select(c => c with { Reading = c.Reading with { HeardAt = null } }));
        string open = detail is null ? "" : string.Join('\n', receivers.SelectMany(r => r.Shure?.State.Channels ?? []).Select(c => $"{c.Status} {string.Join(' ', c.Status.Antennas)}"))
            + string.Join('\n', chargers.SelectMany(c => c.Bays));
        return last = ((Live, rows, conflictKey, iems), (check is null ? "" : check.EndsAt + string.Join('\n', check.Rows)), ShureCharger.Summary(chargers), string.Join(' ', chargers.Select(c => $"{c.IsConnected}{c.Error}")),
            settings.ShowsUpdated && Live ? Updated : "", open, (allowsChanges, sendFailed));
    }

    private string Updated => channels.Max(c => c.Reading.HeardAt) is { } at ? Ago(Now - at) : "";

    // Drawing

    private static readonly Color Green = Color.FromRgb(0x30, 0xD1, 0x58), Yellow = Color.FromRgb(0xFF, 0xD6, 0x0A), Orange = Color.FromRgb(0xFF, 0x9F, 0x0A), RedColor = Color.FromRgb(0xFF, 0x45, 0x3A), Blue = Color.FromRgb(0x0A, 0x84, 0xFF);
    private static readonly Color Gray = Color.FromRgb(0x8E, 0x8E, 0x93);
    private IBrush Dim => text.Color.Faded(0.72).ToBrush();
    private IBrush Tinted(double opacity) => text.Color.Faded(opacity).ToBrush();
    private static IBrush Tint(Color color, double opacity = 1) => new SolidColorBrush(color, opacity).ToImmutable();

    protected override Control Draw()
    {
        lights.Clear();
        blinking.Clear();
        var shown = channels.Where(c => !(settings.HidesOffline && c.IsOffline)).ToList();
        var mics = shown.Where(c => !c.Reading.IsIem).ToList();
        var packs = shown.Where(c => c.Reading.IsIem).ToList();
        bool second = iems ?? settings.Tab switch { "mics" => false, "iems" => true, _ => mics.Count == 0 && packs.Count > 0 };

        var tabs = new UniformGrid { Rows = 1, ColumnSpacing = 8, Children = { TabButton("Mics", Icons.Mic, mics.Count, !second, false), TabButton("IEMs", Icons.Headphones, packs.Count, second, true) } };
        controls.Content = OnBlack.Column(8, Summary(shown), new Border { Child = tabs, Padding = new(4), CornerRadius = new(99), Background = Tinted(0.06), BorderBrush = Tinted(0.12), BorderThickness = new(1) });

        var rows = second ? packs : mics;
        if (rows.Count == 0)
            list.Content = OnBlack.Wrapped(shown.Count == 0 ? "No Shure devices configured" : second ? "No Shure IEM transmitters found in External Devices." : "Waiting for telemetry", text.Size * 0.48, Dim);
        else if (settings.Cards)
        {
            double width = Math.Max(140, Bounds.Width - 16);
            var grid = new UniformGrid { Columns = Math.Clamp((int)((width + 8) / 258), 2, 6), ColumnSpacing = 8, RowSpacing = 8 };
            foreach (var row in rows) grid.Children.Add(Frame(row, Card(row)));
            list.Content = grid;
        }
        else
        {
            var column = OnBlack.Column(8);
            foreach (var row in rows) column.Children.Add(Frame(row, Line(row)));
            list.Content = column;
        }
        if (detail is not null) details.Child = detail();
        Animate();
        return page;
    }

    private void Open(Func<Control> show)
    {
        (detail, allowsChanges, sendFailed) = (show, false, false);
        details.Child = show();
        flyout.ShowAt(this, true);
    }

    private Control Summary(IReadOnlyList<OverviewChannel> shown)
    {
        if (!Live) return OnBlack.Row(6, OnBlack.Icon(Icons.PauseCircle, Detail * 1.2, Dim), text.Line("Live data paused", Detail, 400, Dim), HistoryButton());
        var chips = new WrapPanel { ItemSpacing = 8, LineSpacing = 6 };
        if (settings.ShowsChips)
        {
            int stale = shown.Count(c => (c.IsLost || c.IsStale) && !c.IsOff);
            chips.Children.Add(Count("Online", shown.Count(c => !c.IsOffline), Green));
            chips.Children.Add(Count("Warn", shown.Count(c => c.CountsWarning), Yellow));
            chips.Children.Add(Count("Critical", shown.Count(c => c.CountsCritical), RedColor));
            if (stale > 0) chips.Children.Add(Count("Stale", stale, Orange));
        }
        if (check is { } batteries)
        {
            var problems = batteries.Rows.Where(r => r.IsProblem).ToList();
            var (icon, color) = problems.Count > 0 ? (Icons.Warning, problems.Any(p => p.Verdict is BatteryVerdict.Short or BatteryVerdict.ReceiverOffline) ? RedColor : Orange)
                : batteries.Rows.Count == 0 ? (Icons.Battery, Gray) : batteries.Rows.All(r => r.Verdict == BatteryVerdict.Waiting) ? (Icons.Hourglass, Gray) : (Icons.CheckCircle, Green);
            chips.Children.Add(Chip(icon, batteries.Summary, color, "Battery check: will every mic last until the service ends?", Batteries));
        }
        if (settings.Chargers.Count > 0)
        {
            var (words, tone) = ShureCharger.Summary(chargers);
            chips.Children.Add(Chip(tone switch { BayTone.Bad => Icons.Warning, BayTone.Warning => Icons.CloudOff, BayTone.Charging => Icons.BatteryCharging, BayTone.Good => Icons.BatteryFull, _ => Icons.Battery },
                words, For(tone), "Battery chargers", ChargerList));
        }
        if (conflicts.Count > 0) chips.Children.Add(Chip(Icons.Wave, conflicts.Count == 1 ? "1 frequency conflict" : $"{conflicts.Count} frequency conflicts", Orange, "Frequency compatibility", ConflictList));
        if (settings.Alerts)
        {
            var bell = OnBlack.Icon(settings.AlertSound ? Icons.Bell : Icons.BellOff, Detail * 1.2, Dim);
            chips.Children.Add(OnBlack.Label(new Border { Child = bell, Background = Brushes.Transparent, Padding = new(2, 5) }, settings.AlertSound ? "Alerts are on" : "Alerts are on, without sound"));
        }
        if (settings.ShowsUpdated && Updated.Length > 0) chips.Children.Add(new Border { Child = OnBlack.Row(4, OnBlack.Icon(Icons.Clock, Detail * 1.2, Dim), text.Digits(Updated, Detail, 400, Dim)), Padding = new(0, 5) });
        chips.Children.Add(HistoryButton());
        return chips;
    }

    private Button HistoryButton()
    {
        var ids = channels.Select(c => c.Id).ToHashSet();
        var button = OnBlack.Button(OnBlack.Icon(Icons.History, Detail * 1.2, Dim), () => Context.ShowSheet(close => new WirelessHistoryView(Context, ids, close)), "Wireless history", 6, Brushes.Transparent);
        button.Padding = new(4);
        AutomationProperties.SetName(button, "Wireless history");
        return button;
    }

    private Border Count(string label, int count, Color color)
    {
        var number = new Border { Child = text.Digits($"{count}", Detail, 700, count > 0 ? Tint(color) : Dim), Background = Tint(color, 0.18), CornerRadius = new(99), Padding = new(5, 1) };
        return new Border
        {
            Child = OnBlack.Row(5, text.Line(label, Detail, 600, count > 0 ? Tint(color) : Dim), number), Background = Tinted(0.05), BorderBrush = Tinted(0.1), BorderThickness = new(1),
            CornerRadius = new(99), Padding = new(8, 4),
        };
    }

    private Button Chip(string icon, string words, Color color, string tip, Func<Control> show)
    {
        var chip = OnBlack.Button(OnBlack.Row(5, OnBlack.Icon(icon, Detail * 1.2, Tint(color)), text.Digits(words, Detail, 600, Tint(color))), () => Open(show), tip, 99, Tint(color, 0.12));
        (chip.Padding, chip.BorderBrush, chip.BorderThickness) = (new(8, 4), Tint(color, 0.3), new(1));
        AutomationProperties.SetName(chip, words);
        return chip;
    }

    private Button TabButton(string label, string icon, int count, bool on, bool second)
    {
        var color = on ? text.Primary : Dim;
        var number = new Border { Child = OnBlack.Text($"{count}", 10, 700, color), Background = Tinted(on ? 0.16 : 0.08), CornerRadius = new(99), Padding = new(6, 1), VerticalAlignment = VerticalAlignment.Center };
        var words = OnBlack.Row(6, OnBlack.Icon(icon, 12, color), text.Line(label, Detail, 600, color), number);
        words.HorizontalAlignment = HorizontalAlignment.Center;
        var button = OnBlack.Button(words, () => { iems = second; Redraw(); }, null, 99, Tinted(on ? 0.12 : 0));
        (button.HorizontalAlignment, button.MinHeight, button.BorderBrush, button.BorderThickness) = (HorizontalAlignment.Stretch, 34, Tinted(on ? 0.22 : 0.08), new(1));
        AutomationProperties.SetName(button, label);
        AutomationProperties.SetItemStatus(button, on ? "Selected" : "");
        return button;
    }

    /// <summary>The button around a channel, with a border that says how it's doing.</summary>
    private Button Frame(OverviewChannel row, Control content)
    {
        var edge = new Border { CornerRadius = new(8), IsHitTestVisible = false, BorderThickness = new(1.2) };
        Color? alert = row.IsLost ? RedColor : row.IsSyncing || row.IsOff || row.IsOffline ? null : row.HasCritical ? RedColor : row.IsStale ? Orange : null;
        if (Live && alert is { } color) blinking.Add((edge, color));
        else if (Live && (row.HasWarning || row.Reading.IsOn == true))
        {
            var steady = row.HasWarning ? Yellow : Green;
            (edge.BorderBrush, edge.Background) = (Tint(steady, 0.55), Tint(steady, 0.05));
        }
        string id = row.Id;
        var button = OnBlack.Button(new Panel { Children = { new Border { Child = content, Padding = new(8) }, edge } }, () => Open(() => About(id)), null, 8, OnBlack.White(0.07));
        (button.Padding, button.HorizontalAlignment, button.HorizontalContentAlignment) = (default, HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
        button.IsEnabled = Live;
        button.Opacity = 1;
        AutomationProperties.SetName(button, $"{row.Name}, {(Live ? row.Status : "Paused")}");
        return button;
    }

    private string? Where(OverviewChannel row)
    {
        string where = string.Join(" · ", new[] { row.GivenName is not null ? row.Reading.Name : null, settings.ShowsDevice ? row.Reading.DeviceName : null }.OfType<string>());
        return where.Length > 0 ? where : null;
    }

    private (string Words, IBrush Color) Battery(OverviewChannel row) => !Live ? ("--%", Dim) : row.IsOff || row.Reading.Battery is not { } p ? ("—", Dim)
        : ($"{p}%", p <= settings.CriticalBattery ? Tint(RedColor) : p <= settings.LowBattery ? Tint(Yellow) : Dim);
    private (string Words, IBrush Color) Signal(OverviewChannel row) => !Live ? ("--", Dim) : row.IsOff || row.Reading.RfBars is not { } bars ? ("—", Dim)
        : ($"{bars}", bars <= settings.CriticalRf ? Tint(RedColor) : bars <= settings.LowRf ? Tint(Yellow) : Dim);

    private StackPanel Title(OverviewChannel row)
    {
        var column = OnBlack.Column(2, text.Line(row.Name, text.Size * 0.62, 600));
        if (Where(row) is { } where) column.Children.Add(text.Line(where, Detail, 400, Dim));
        return column;
    }

    private Grid Line(OverviewChannel row)
    {
        var facts = OnBlack.Row(8);
        if (settings.ShowsFrequency && row.Reading.Frequency is { } frequency && Live) facts.Children.Add(text.Digits(frequency, Detail));
        var (battery, batteryColor) = Battery(row);
        var (signal, signalColor) = Signal(row);
        facts.Children.Add(text.Digits(battery, Detail, 400, batteryColor));
        facts.Children.Add(OnBlack.Row(4, OnBlack.Icon(Icons.Broadcast, Detail * 1.2, signalColor), text.Digits(signal, Detail, 400, signalColor)));
        if (Light(row, false) is { } light) facts.Children.Add(light);
        if (settings.ShowsPill) facts.Children.Add(Pill(row));
        // The name gives way, not the readings.
        var grid = new Grid { ColumnDefinitions = new("*,Auto"), ColumnSpacing = 8, Children = { Title(row), facts } };
        Grid.SetColumn(facts, 1);
        facts.VerticalAlignment = VerticalAlignment.Center;
        return grid;
    }

    private StackPanel Card(OverviewChannel row)
    {
        var column = Title(row);
        column.Spacing = 8;
        if (settings.ShowsFrequency) column.Children.Add(text.Digits(Live ? row.Reading.Frequency ?? "—" : "Waiting", Detail));
        var (battery, batteryColor) = Battery(row);
        var (signal, signalColor) = Signal(row);
        column.Children.Add(OnBlack.Row(8, OnBlack.Row(4, text.Line("Battery", Detail, 600, Dim), text.Digits(battery, Detail, 600, batteryColor)),
            OnBlack.Row(4, OnBlack.Icon(Icons.Broadcast, Detail * 1.2, Dim), text.Digits(signal, Detail, 600, signalColor))));
        if (Light(row, true) is { } light) column.Children.Add(light);
        if (settings.ShowsPill)
        {
            var pill = Pill(row);
            pill.HorizontalAlignment = HorizontalAlignment.Left;
            column.Children.Add(pill);
        }
        column.MinHeight = settings.CardSize switch { "small" => 144, "large" => 200, _ => 160 };
        return column;
    }

    private Border Pill(OverviewChannel row)
    {
        string word = Live ? row.Status : "Paused";
        var color = word switch
        {
            "Reconnecting" or "Stale" => Orange, "Syncing" => Blue, "Critical" => RedColor, "Warning" => Yellow, "On" or "Live" => Green, _ => Gray,
        };
        bool solid = Live && (row.HasCritical || row.Reading.IsOn == true);
        return new Border
        {
            Child = text.Line(word, Detail, 600, solid ? word == "Warning" ? Brushes.Black : Brushes.White : text.Primary), Background = Tint(color, solid ? 1 : 0.2), CornerRadius = new(99), Padding = new(6, 2),
            VerticalAlignment = VerticalAlignment.Center,
        };
    }

    private AudioLight? Light(OverviewChannel row, bool wide)
    {
        if (settings.Audio == 0 || receivers.FirstOrDefault(r => r.Device.Id == row.Reading.DeviceId) is not { Device: not null } from) return null;
        int number = row.Reading.Channel;
        bool iem = row.Reading.IsIem, off = row.IsOff;
        var light = new AudioLight(() =>
        {
            if (from.Shure?.State[number] is { } c)
            {
                bool muted = c.Status.AudioMuted == true;
                var (left, right, clip) = c.Meter(Now);
                return off || muted ? (0, false, muted && !off) : (WirelessOverview.Segments(Math.Max(left, right), iem), clip, false);
            }
            return from.Sennheiser?.State[number] is { } s && !off ? (s.IsMuted ? 0 : WirelessOverview.Segments((s.Audio ?? 0) * 20, false), false, s.IsMuted) : default;
        }, settings.Audio == 2, text) { Height = wide ? 8 : settings.Audio == 2 ? Math.Max(8, Detail) : 7, Width = settings.Audio == 2 ? wide ? double.NaN : 84 : 8, VerticalAlignment = VerticalAlignment.Center };
        if (settings.Audio != 2) light.HorizontalAlignment = HorizontalAlignment.Left;
        if (Live) lights.Add(light);
        return light;
    }

    /// <summary>A channel's sound: a light, or a meter with ten segments of which the last is for clipping. It draws itself, so the list doesn't have to.</summary>
    private sealed class AudioLight(Func<(int Lit, bool Clip, bool Muted)> read, bool meter, TileText text) : Control
    {
        private static readonly IBrush On = Tint(Green, 0.85), Lit = Tint(Green, 0.55), Over = Tint(RedColor, 0.85);
        private readonly IBrush off = text.Color.Faded(0.15).ToBrush(), unlit = text.Color.Faded(0.08).ToBrush();
        private readonly TextBlock muted = OnBlack.Text("MUTED", 9, 600, Brushes.Orange);

        public override void Render(DrawingContext to)
        {
            var (lit, clip, isMuted) = read();
            if (!meter)
            {
                to.DrawEllipse(lit > 0 ? On : off, null, new Point(3.5, Bounds.Height / 2), 3.5, 3.5);
                return;
            }
            if (isMuted)
            {
                muted.Measure(Size.Infinity);
                to.DrawText(new FormattedText("MUTED", System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface(muted.FontFamily, FontStyle.Normal, FontWeight.SemiBold), 9, Brushes.Orange), new(0, Bounds.Height / 2 - 6));
                return;
            }
            double width = (Bounds.Width - 18) / 10, height = Math.Min(7, Bounds.Height), top = (Bounds.Height - height) / 2;
            for (int i = 0; i < 10; i++)
                to.DrawRectangle(i == 9 ? clip ? Over : unlit : i < lit ? Lit : unlit, null, new Rect(i * (width + 2), top, Math.Max(1, width), height), 3, 3);
        }
    }

    // What clicks open

    private static StackPanel Popover(double width, params Control?[] parts)
    {
        var column = OnBlack.Column(10);
        column.Width = width;
        foreach (var part in parts) if (part is not null) column.Children.Add(part);
        return column;
    }

    private static ScrollViewer Scrolled(Control content) => new() { Content = content, MaxHeight = 360, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };

    private StackPanel Batteries()
    {
        if (check is not { } c) return Popover(332, OnBlack.Text("No service to check against.", 13, 400, OnBlack.Secondary));
        string end = WirelessOverview.Clock(c.EndsAt);
        var rows = OnBlack.Column(8);
        foreach (var row in c.Rows)
        {
            var color = row.Verdict switch { BatteryVerdict.Lasts => Tint(Green), BatteryVerdict.Short or BatteryVerdict.ReceiverOffline => OnBlack.Red, BatteryVerdict.AssignedButOff or BatteryVerdict.NoEstimateLow => Tint(Orange), _ => OnBlack.Secondary };
            var words = OnBlack.Wrapped(row.Words, 11, color);
            (words.TextAlignment, words.MaxWidth) = (TextAlignment.Right, 170);
            rows.Children.Add(OnBlack.Split(OnBlack.Column(2, OnBlack.Text(row.Name, 13, 600), OnBlack.Text($"{row.Device} · CH {row.Channel}", 11, 400, OnBlack.Secondary)), words));
        }
        return Popover(332, OnBlack.Column(4, OnBlack.Text("Battery check", 14, 600), OnBlack.Wrapped(c.Reserve > 0 ? $"Mics need to last until {end}, plus {c.Reserve} min to spare." : $"Mics need to last until {end}.", 13, OnBlack.Primary),
                OnBlack.Wrapped(c.Service is { } name ? $"End of the {name} service in Planning Center." : "Fixed end time, set in this tile's settings.", 11)),
            OnBlack.Divider(), c.Rows.Count == 0 ? OnBlack.Text("No mic transmitters are on yet.", 13, 400, OnBlack.Secondary) : Scrolled(rows),
            c.Rows.Any(r => r.Verdict is BatteryVerdict.NoEstimate or BatteryVerdict.NoEstimateLow) ? OnBlack.Wrapped("Some receivers only report a battery percentage, so their time left can't be checked.", 11) : null);
    }

    private StackPanel ConflictList()
    {
        var rows = OnBlack.Column(10);
        foreach (var conflict in conflicts)
        {
            var icon = OnBlack.Icon(conflict.IsIntermod ? Icons.Wave : Icons.MoveAcross, 14, Tint(Orange));
            (icon.Margin, icon.VerticalAlignment) = (new(0, 2, 8, 0), VerticalAlignment.Top);
            DockPanel.SetDock(icon, Dock.Left);
            rows.Children.Add(new DockPanel { Children = { icon, OnBlack.Column(2, OnBlack.Wrapped(conflict.Title, 13, OnBlack.Primary), OnBlack.Wrapped(conflict.Detail, 11)) } });
        }
        return Popover(352, OnBlack.Column(4, OnBlack.Text("Frequency conflicts", 14, 600), OnBlack.Wrapped($"Channels closer than {settings.Spacing} kHz, and intermod products within {settings.Margin} kHz of a channel.", 11)),
            OnBlack.Divider(), Scrolled(rows), OnBlack.Wrapped("Coordinate new frequencies in Shure Wireless Workbench or Sennheiser WSM, then set them on the receivers and transmitters.", 10));
    }

    private static Color For(BayTone tone) => tone switch { BayTone.Good => Green, BayTone.Charging => Blue, BayTone.Warning => Orange, BayTone.Bad => RedColor, _ => Gray };

    private StackPanel ChargerList()
    {
        var all = OnBlack.Column(14);
        foreach (var (profile, charger) in settings.Chargers.Where(c => c.Host.Length > 0).Zip(chargers))
        {
            var title = OnBlack.Row(6, OnBlack.Text(profile.Name.Length > 0 ? profile.Name : charger.Name ?? profile.Host, 13, 600));
            if (charger.Model is { } model) title.Children.Add(OnBlack.Text(model, 11, 400, OnBlack.Secondary));
            Control state = charger.IsConnected ? new Panel() : charger.Error is { } error ? OnBlack.Label(OnBlack.Text("Offline", 11, 600, Tint(Orange)), error) : OnBlack.Text("Connecting…", 11, 400, OnBlack.Secondary);
            var column = OnBlack.Column(6, OnBlack.Split(title, state));
            foreach (var bay in charger.Bays)
            {
                var (words, tone) = bay.Summary;
                var line = OnBlack.Row(10, new Border { Child = OnBlack.Text($"Bay {bay.Number}", 11, 400, OnBlack.Secondary), Width = 44 },
                    OnBlack.Icon(!bay.HasBattery ? Icons.Battery : tone == BayTone.Charging ? Icons.BatteryCharging : tone == BayTone.Good ? Icons.BatteryFull : Icons.BatteryLow, 16, Tint(For(tone))),
                    OnBlack.Text(words, 13, 400, tone == BayTone.Bad ? Tint(RedColor) : null));
                column.Children.Add(OnBlack.Split(line, bay.HasBattery && bay.Health is { } health
                    ? OnBlack.Label(OnBlack.Text($"Health {health}%", 11, 400, health < 70 ? Tint(Orange) : OnBlack.Secondary), bay.Cycles is { } cycles ? $"{cycles} charge cycles" : "Battery health") : new Panel()));
            }
            if (charger.IsConnected && charger.Bays.Count == 0) column.Children.Add(OnBlack.Wrapped("Waiting for the charger to report its bays.", 11));
            all.Children.Add(column);
        }
        return Popover(332, OnBlack.Text("Chargers", 14, 600), Scrolled(all));
    }

    private static StackPanel Fact(string label, string value, IBrush? color = null) =>
        OnBlack.Row(0, new Border { Child = OnBlack.Text(label, 11, 400, OnBlack.Secondary), Width = 92 }, OnBlack.Text(value, 13, 400, color));

    /// <summary>One channel's transmitter and signal, and its receiver's gain and mute.</summary>
    private StackPanel About(string id)
    {
        if (channels.FirstOrDefault(c => c.Id == id) is not { } row) return Popover(292, OnBlack.Text("This channel is no longer shown.", 13, 400, OnBlack.Secondary));
        var r = row.Reading;
        var head = OnBlack.Column(2, OnBlack.Text(row.Name, 14, 600), OnBlack.Text(string.Join(" · ", new[] { r.DeviceName, $"CH {r.Channel}", r.Frequency }.OfType<string>()), 11, 400, OnBlack.Secondary));
        if (row.Troubles.Length > 0) head.Children.Add(OnBlack.Wrapped(row.Troubles, 11, row.HasCritical || row.IsLost ? OnBlack.Red : Tint(Orange)));
        if (id.StartsWith("sennheiser-", StringComparison.Ordinal))
            return Popover(292, head, OnBlack.Divider(), OnBlack.Wrapped("Sennheiser support hasn't been tested with real receivers yet. Antenna, encryption and receiver controls are available for Shure receivers.", 11));

        var receiver = receivers.FirstOrDefault(x => x.Device.Id == r.DeviceId).Shure;
        var status = receiver?.State[r.Channel]?.Status ?? new();
        var sent = OnBlack.Column(6, Heading("Transmitter"), Fact("Model", status.Transmitter ?? (row.IsOff ? "Off" : "Not reported")));
        if (r.Battery is { } percent) sent.Children.Add(Fact("Battery", $"{percent}%" + (r.BatteryMinutes is { } left ? $" · {WirelessOverview.Duration(left)} left" : "")));
        else if (r.BatteryMinutes is { } minutes) sent.Children.Add(Fact("Battery", $"{WirelessOverview.Duration(minutes)} left"));
        if (status.Lock is { } locks) sent.Children.Add(Fact("Locks", locks));

        var signal = OnBlack.Column(6, Heading("RF"));
        if (status.Antennas.Count == 0) signal.Children.Add(Fact("Signal", r.RfBars is { } bars ? $"{bars} of 5 bars" : "Not reported"));
        foreach (var (antenna, dbm) in status.Antennas)
        {
            // -100 dBm is about the noise floor, and -40 a strong signal close by.
            double strength = Math.Clamp((dbm + 100) / 60.0, 0, 1);
            var bar = new Border { Width = 120, Height = 6, CornerRadius = new(3), Background = OnBlack.White(0.12), VerticalAlignment = VerticalAlignment.Center, Margin = new(0, 0, 8, 0),
                Child = new Border { Width = Math.Max(3, 120 * strength), CornerRadius = new(3), HorizontalAlignment = HorizontalAlignment.Left, Background = Tint(strength < 0.25 ? RedColor : strength < 0.45 ? Orange : Green) } };
            signal.Children.Add(OnBlack.Row(0, new Border { Child = OnBlack.Text(status.Antennas.Count == 1 ? "Signal" : $"Antenna {antenna}", 11, 400, OnBlack.Secondary), Width = 92 }, bar, OnBlack.Text($"{dbm} dBm", 11)));
        }
        if (status.Interference) signal.Children.Add(Fact("Interference", "Detected", Tint(Orange)));
        if (status.EncryptionMismatch) signal.Children.Add(Fact("Encryption", "Mismatch: no audio", OnBlack.Red));
        return Popover(292, head, OnBlack.Divider(), sent, signal, Controls(row, status, receiver));
    }

    private static TextBlock Heading(string words) => OnBlack.Text(words.ToUpperInvariant(), 11, 600, OnBlack.Secondary);

    private StackPanel? Controls(OverviewChannel row, ShureStatus status, ShureReceiver? receiver)
    {
        if (status.GainDb is null && status.AudioMuted is null) return null;
        int channel = row.Reading.Channel;
        void Send(string key, string value)
        {
            sendFailed = receiver?.Change(channel, key, value) != true;
            Redraw();
        }

        var column = OnBlack.Column(8, Heading("Receiver"), OnBlack.Setting("Allow changes", OnBlack.Switch("Allow changes", allowsChanges, on => { allowsChanges = on; Redraw(); })));
        if (status.GainDb is { } gain)
        {
            // Receivers take -18 to +42 dB, sent 18 higher.
            Button Step(string icon, string name, int to)
            {
                var step = OnBlack.Glyph(icon, name, () => Send("AUDIO_GAIN", $"{to + 18:00}"), OnBlack.Primary);
                step.IsEnabled = allowsChanges && to is >= -18 and <= 42;
                return step;
            }
            column.Children.Add(OnBlack.Split(Fact("Gain", $"{(gain > 0 ? "+" : "")}{gain} dB"), OnBlack.Row(4, Step(Icons.Minus, "Lower gain 1 dB", gain - 1), Step(Icons.Plus, "Raise gain 1 dB", gain + 1))));
        }
        if (status.AudioMuted is { } muted)
        {
            async void Toggle()
            {
                if (!muted && !await Context.Confirm($"Mute {row.Name}?", "The receiver stops sending this mic's audio until it's unmuted.", "Mute")) return;
                Send("AUDIO_MUTE", muted ? "OFF" : "ON");
            }
            column.Children.Add(OnBlack.Split(Fact("Audio", muted ? "Muted" : "On", muted ? OnBlack.Red : null), OnBlack.Plain(muted ? "Unmute" : "Mute", Toggle, enabled: allowsChanges)));
        }
        if (sendFailed) column.Children.Add(OnBlack.Wrapped("Relay isn't connected to this receiver right now.", 11, OnBlack.Red));
        column.Children.Add(OnBlack.Wrapped("Changes go straight to the receiver. Frequency changes aren't offered here: a new frequency also has to be set on the transmitter and checked against the rest of the system.", 10));
        return column;
    }
}
