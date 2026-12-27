using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>What the Shure and Sennheiser tiles share: one channel, with its readings in rows. They only read, and only in Live Mode.</summary>
public abstract class WirelessView(ModuleModel module, TileModel tile, ModuleContext context, string config) : GearView(context)
{
    protected static readonly RelayColor ShureGreen = new(195 / 255.0, 253 / 255.0, 94 / 255.0), SennheiserBlue = new(3 / 255.0, 124 / 255.0, 194 / 255.0);
    protected static readonly IBrush Unlit = OnBlack.White(0.15), ClipRed = new SolidColorBrush(Color.FromRgb(0xFF, 0x45, 0x3A), 0.8).ToImmutable();
    protected TileText Text { get; } = new(tile);
    protected System.Text.Json.Nodes.JsonObject Config { get; } = module.Json.Obj(config) ?? [];

    protected bool Shows(string key, bool usual = true) => Config.Bool(key) ?? usual;
    protected double Small => Text.Size * 0.6;
    protected DateTimeOffset Now => Gear.Network.Now();

    protected DockPanel Page(string title, params Control?[] parts)
    {
        var column = OnBlack.Column(8, OnBlack.Row(8, OnBlack.Icon(Icons.Broadcast, Text.Size * 0.85, Text.Primary), Text.Line(title, Text.Size * 0.85, Text.Weight)), OnBlack.Divider());
        foreach (var part in parts) if (part is not null) column.Children.Add(part);
        DockPanel.SetDock(column, Dock.Top);
        return new DockPanel { Margin = new(8, 6), LastChildFill = false, Children = { column } };
    }

    protected StackPanel Empty(string title, string hint)
    {
        var line = OnBlack.Wrapped(Text.Caps(title), Text.Size * 0.7, Text.Primary);
        return OnBlack.Column(4, line, OnBlack.Wrapped(Text.Caps(hint), Small, Text.Secondary));
    }

    protected static Border Capsule(TextBlock words, IBrush fill) => new()
    {
        Child = words, Background = fill, CornerRadius = new(99), Padding = new(8, 3), VerticalAlignment = VerticalAlignment.Center,
    };

    /// <summary>The channel's name on a tinted bar, with "Mic" or "IEM" at the end.</summary>
    protected Border Pill(string name, bool iem, RelayColor brand, IBrush words, IBrush fill)
    {
        var title = new Viewbox { Child = Text.Line(name, Text.Size * 1.15, Text.Weight), Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, HorizontalAlignment = HorizontalAlignment.Left, MaxHeight = Text.Size * 1.5 };
        return new Border { Child = OnBlack.Split(title, Capsule(Text.Line(iem ? "IEM" : "Mic", Small, 400, words), brand.Faded(0.92).ToBrush())), Background = fill, CornerRadius = new(6), Padding = new(8, 4) };
    }

    protected Border Box(params Control?[] rows)
    {
        var column = OnBlack.Column(6);
        foreach (var row in rows) if (row is not null) column.Children.Add(row);
        return new Border { Child = column, Background = Text.Color.Faded(0.056).ToBrush(), CornerRadius = new(6), Padding = new(6), IsVisible = column.Children.Count > 0 };
    }

    protected DockPanel Fact(string icon, string words) => new()
    {
        Children = { Docked(OnBlack.Icon(icon, Small, Text.Secondary)), Text.Line(words, Small, 400, Text.Secondary) },
    };

    private static Control Docked(Control icon)
    {
        icon.Margin = new(0, 0, 6, 0);
        DockPanel.SetDock(icon, Dock.Left);
        return icon;
    }

    protected Grid Row(string icon, string label, Control value, IBrush? color = null) =>
        OnBlack.Split(OnBlack.Row(4, OnBlack.Icon(icon, Small, color ?? Text.Secondary), Text.Line(label, Small, 400, Text.Secondary)), value);

    protected TextBlock Value(string? words) => Text.Digits(words ?? "—", Small);

    /// <summary>Lit from the left. The last one can stand for clipping instead.</summary>
    protected static StackPanel Bars(string name, int lit, int count, bool? clip = null)
    {
        var row = OnBlack.Row(2);
        for (int i = 0; i < count; i++)
        {
            bool last = clip is not null && i == count - 1;
            row.Children.Add(new Border { Width = 10, Height = 6, CornerRadius = new(2), Background = last ? clip == true ? ClipRed : Unlit : i < lit ? OnBlack.Accent : Unlit });
        }
        row.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetName(row, $"{name}: {lit} of {(clip is null ? count : count - 1)}{(clip == true ? ", clipping" : "")}");
        return row;
    }

    protected StackPanel Word(string words, string icon, IBrush color) =>
        OnBlack.Row(3, OnBlack.Icon(icon, Small, color), Text.Line(words, Small, 600));

    /// <summary>Dims what's old and says why, over its corner.</summary>
    protected Control Live(Control readings, (string Word, bool Offline, TimeSpan? Age)? old, string? reason)
    {
        if (old is not { } state) return readings;
        readings.Opacity = 0.45;
        var column = OnBlack.Column(4, StatusBadge(state.Word, state.Age, state.Offline, Small), readings);
        if (state.Offline && reason is not null) column.Children.Insert(1, OnBlack.Wrapped(reason, Small * 0.9, Text.Secondary));
        return column;
    }

    protected DockPanel? Paused => Context.IsLive ? null : Fact(Icons.PauseCircle, "Live data paused — enter Live Mode to update.");
}

/// <summary>One channel of a Shure receiver or in-ear transmitter.</summary>
public sealed class ShureView(ModuleModel module, TileModel tile, ModuleContext context) : WirelessView(module, tile, context, "shureConfig")
{
    private DeviceProfile? device;
    private int channel = 1;
    private ShureReceiver? receiver;

    protected override IDisposable? Hold()
    {
        receiver?.Want(this, null);
        receiver = null;
        var chosen = ChannelRef.From(Config.Obj("selectedChannel"));
        device = Gear.Connections.Device(chosen?.DeviceId);
        channel = chosen?.Channel ?? 1;
        if (!Context.IsLive || device is null || Gear.HoldShure(device) is not { } lease) return null;
        receiver = lease.Value;
        receiver.Want(this, 100);
        return lease;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        receiver?.Want(this, null);
        base.OnDetachedFromVisualTree(e);
    }

    private ShureChannel? Channel => receiver?.State[channel];

    private (string Word, bool Offline, TimeSpan? Age)? Old
    {
        get
        {
            if (receiver is null || receiver.IsConnected && !(Channel?.HeardAt is { } at && Now - at > TimeSpan.FromSeconds(15))) return null;
            TimeSpan? age = Channel?.HeardAt is { } heard ? Now - heard : null;
            return receiver.IsConnected ? ("No new data", false, age) : receiver.WasConnected ? ("Reconnecting", false, age) : receiver.Error is null ? ("Connecting", false, null) : ("Offline", true, null);
        }
    }

    protected override object Shown()
    {
        if (Channel is not { } c) return (receiver?.IsConnected, receiver?.Error, device);
        if (device is not null && receiver!.IsConnected) Gear.Hear(device, receiver);
        var (left, right, clip) = c.Meter(Now);
        return ((c.Name, c.Frequency, c.Battery, c.RfBars, c.RfOverload, c.IsOn(Now), c.RfMilliwatts), (c.RfMuted, Shure.MicBars(left), Shure.IemBars(left), Shure.IemBars(right), clip, c.HeardAt is null, Silent),
            (c.Status.Interference, c.Status.EncryptionMismatch, c.Status.AudioMuted, receiver!.IsConnected, receiver.Error, Old is { } old ? (old.Word, old.Age is { } age ? Ago(age) : "") : default));
    }

    /// <summary>The receiver stopped sending levels, which an empty bar would hide.</summary>
    private bool Silent => Channel?.LevelAt is { } at && Now - at > TimeSpan.FromSeconds(8);

    protected override Control Draw()
    {
        if (device is null) return Page("Shure Wireless", Empty("No channel chosen.", "Choose a channel in this tile's settings."));
        bool offNetwork = device.Model?.OnNetwork == false;
        return Page("Shure Wireless", Identity(device), offNetwork ? null : OnBlack.Divider(), offNetwork ? null : Live(Readings(), Old, receiver?.Error), offNetwork ? null : Paused);
    }

    private StackPanel Identity(DeviceProfile device)
    {
        var column = OnBlack.Column(6);
        if (Shows("showChannelName"))
        {
            bool? on = Channel?.IsOn(Now);
            IBrush fill = device.Model?.Id == "P10T" && receiver?.IsConnected == true || on == true
                ? new SolidColorBrush(Channel?.BatteryPercent is <= 20 ? Color.FromRgb(0xFF, 0x45, 0x3A) : Color.FromRgb(0x30, 0xD1, 0x58), 0.35).ToImmutable() : OnBlack.White(0.09);
            column.Children.Add(Pill(device.ChannelName(channel) ?? $"{device.Name} – CH {channel}", device.IsIem, ShureGreen, Brushes.Black, fill));
        }
        column.Children.Add(Box(Shows("showDeviceName") ? Fact(Icons.Broadcast, device.Name) : null, Shows("showIPPort", false) ? Fact(Icons.Globe, $"{device.Endpoint.Host}:2202") : null,
            device.Notes.Length > 0 ? Fact(Icons.Document, device.Notes) : null));
        return column;
    }

    private Control Readings()
    {
        var c = Channel;
        if (Context.IsLive && c?.HeardAt is null) return OnBlack.Wrapped(Text.Caps($"No recent data for {device!.Name} – CH {channel}."), Small, Text.Secondary);
        bool p10t = device!.Model?.Id == "P10T", on = p10t || c?.IsOn(Now) == true;
        var (left, right, clip) = c?.Meter(Now) ?? default;
        var column = OnBlack.Column(6);
        if (c?.Status is { } status && !p10t && (status.Interference || status.EncryptionMismatch))
        {
            var badges = new WrapPanel();
            foreach (string? warning in new[] { status.Interference ? "Interference" : null, status.EncryptionMismatch ? "Encryption mismatch" : null })
                if (warning is not null)
                    badges.Children.Add(new Border { Child = OnBlack.Row(4, OnBlack.Icon(Icons.Warning, Small, Brushes.White), Text.Line(warning, Small, 600, Brushes.White)), Background = ClipRed, CornerRadius = new(99), Padding = new(6, 2), Margin = new(0, 0, 6, 0) });
            column.Children.Add(badges);
        }
        if (Shows("showFrequency")) column.Children.Add(Row(Icons.Wave, "Frequency", Value(c?.Frequency)));
        if (Shows("showBattery") && !p10t) column.Children.Add(Row(Icons.Battery, "Battery", Value(on ? c?.Battery ?? "Calc" : null)));

        Control? rf = null, audio = null;
        if (Shows("showRFStrength"))
        {
            if (p10t)
            {
                var state = OnBlack.Row(8);
                if (c?.RfMuted is { } muted)
                    state.Children.Add(Capsule(Text.Line(muted ? "RF muted" : "On air", Small, 600, muted ? Brushes.Orange : Brushes.LimeGreen), new SolidColorBrush(muted ? Colors.Orange : Colors.LimeGreen, 0.15)));
                state.Children.Add(Value(c?.RfMilliwatts is { } mw ? $"{mw} mW" : null));
                rf = Row(Icons.Broadcast, "RF", state);
            }
            else rf = Row(Icons.Broadcast, "RF", c is null || on && c.RfBars is null ? Value(null) : Bars("RF", on ? c.RfBars!.Value : 0, 6, c.RfOverload));
        }
        if (Shows("showAudioMeter"))
        {
            if (p10t)
                audio = Row(Icons.Volume, "Audio", OnBlack.Column(4, OnBlack.Row(4, Text.Line("L", Small, 400, Text.Secondary), Bars("Left", Shure.IemBars(left), 8)), OnBlack.Row(4, Text.Line("R", Small, 400, Text.Secondary), Bars("Right", Shure.IemBars(right), 8))));
            else audio = Row(Icons.Volume, "Audio", on && c?.Status.AudioMuted == true ? Word("MUTED", Icons.MicOff, Brushes.Orange)
                : on && Silent ? Word("No audio data", Icons.Wave, OnBlack.Secondary) : Bars("Audio level", on ? Shure.MicBars(left) : 0, 8, on && clip));
        }
        if (rf is not null || audio is not null) column.Children.Add(Box(rf, audio));
        return column;
    }
}

/// <summary>How Shure levels become lit segments.</summary>
public static class Shure
{
    /// <summary>A microphone's level runs from 0 to 20. The quiet half shows nothing, as on the receiver.</summary>
    public static int MicBars(double level, int count = 7) => (int)Math.Round(Math.Clamp((level / 20 - 0.5) / 0.5, 0, 1) * count, MidpointRounding.AwayFromZero);

    /// <summary>An in-ear transmitter's input, already on a scale from 0 to 20.</summary>
    public static int IemBars(double level, int count = 8) => (int)Math.Round(Math.Clamp(level / 20, 0, 1) * count, MidpointRounding.AwayFromZero);
}

/// <summary>One channel of a Sennheiser receiver.</summary>
public sealed class SennheiserView(ModuleModel module, TileModel tile, ModuleContext context) : WirelessView(module, tile, context, "sennheiserConfig")
{
    private DeviceProfile? device;
    private SennheiserReceiver? receiver;
    private int Number => Config.Int("channelIndex") ?? 1;

    /// <summary>A Spectera's channels come and go, so the one that was picked is found by its own id first.</summary>
    private SennheiserChannel? Channel =>
        Config.Str("channelRemoteID") is { Length: > 0 } id && receiver?.State.Channels.FirstOrDefault(c => c.RemoteId == id) is { } same ? same : receiver?.State[Number];

    protected override IDisposable? Hold()
    {
        device = Gear.Connections.Device(Config.Str("externalDeviceID"));
        var lease = Context.IsLive && device is not null ? Gear.HoldSennheiser(device) : null;
        receiver = lease?.Value;
        return lease;
    }

    private (string Word, bool Offline, TimeSpan? Age)? Old =>
        receiver is null || receiver.IsConnected ? null
        : receiver.HeardAt is { } at ? receiver.Error is null ? ("No new data", false, Now - at) : ("Offline", true, Now - at)
        : receiver.Error is null ? ("Connecting", false, null) : ("Offline", true, null);

    private static int Lit(double? level, int count) => (int)Math.Round(Math.Clamp(level ?? 0, 0, 1) * count, MidpointRounding.AwayFromZero);

    protected override object Shown() =>
        ((Channel is { } c ? c with { HeardAt = null, Rf = Lit(c.Rf, 5), Audio = Lit(c.Audio, 8) } : null), receiver?.Error, Old is { } old ? (old.Word, old.Age is { } age ? Ago(age) : "") : default, device);

    protected override Control Draw()
    {
        if (device is null)
            return Page("Sennheiser Wireless", Gear.Connections.Devices.Any(d => d.Kind == DeviceProfile.Sennheiser) ? Empty("No channel chosen.", "Choose a channel in this tile's settings.")
                : Empty("No Sennheiser device configured.", "Add a Sennheiser Wireless device in Settings › External Devices."));
        string name = Shows("showChannelName") && Channel?.Name is { Length: > 0 } heard ? heard : $"CH {Number}";
        var identity = OnBlack.Column(6, Pill(name, device.IsIem, SennheiserBlue, Brushes.White, OnBlack.White(receiver?.IsConnected == true ? 0.1 : 0.06)),
            Box(Shows("showDeviceName") ? Fact(Icons.Broadcast, device.Name) : null, Shows("showHost", false) ? Fact(Icons.Globe, $"{device.Endpoint.Host}:{device.Model?.Port ?? device.Endpoint.Port}") : null));
        Control? readings = Channel is { } c ? Readings(c)
            : receiver is null ? null : OnBlack.Wrapped(Text.Caps($"No recent data for {device.Name} — CH {Number}."), Small, Text.Secondary);
        return Page("Sennheiser Wireless", identity, OnBlack.Divider(), readings is null ? null : Live(readings, Old, receiver?.Error), Paused);
    }

    private StackPanel Readings(SennheiserChannel c)
    {
        var column = OnBlack.Column(6);
        if (Shows("showFrequency")) column.Children.Add(Row(Icons.Wave, "Frequency", Value(c.Megahertz?.ToString("0.000 MHz", CultureInfo.InvariantCulture))));
        bool low = c.Battery is <= 20;
        if (Shows("showBattery"))
        {
            var value = OnBlack.Row(8);
            if (low) value.Children.Add(Text.Line("LOW", Small, 700, OnBlack.Red));
            value.Children.Add(Value(c.Battery is { } p ? $"{p}%" : null));
            column.Children.Add(Row(low ? Icons.BatteryLow : Icons.Battery, "Battery", value, low ? OnBlack.Red : null));
        }
        Control? rf = Shows("showRF") ? Row(Icons.Broadcast, "RF", Bars("RF", Lit(c.Rf, 5), 5)) : null, audio = Shows("showAudio") ? Row(Icons.Volume, "Audio", Bars("Audio level", Lit(c.Audio, 8), 8)) : null;
        if (rf is not null || audio is not null) column.Children.Add(Box(rf, audio));
        if (!low && !c.IsMuted) return column;
        var chips = new WrapPanel();
        foreach (var (show, words, icon, color) in new[] { (low, "Low battery", Icons.BatteryLow, Colors.Red), (c.IsMuted, "MUTED", Icons.MicOff, Colors.Orange) })
            if (show)
                chips.Children.Add(new Border { Child = OnBlack.Row(4, OnBlack.Icon(icon, Small, new SolidColorBrush(color)), Text.Line(words, Small, 600)), Background = new SolidColorBrush(color, 0.18), CornerRadius = new(99), Padding = new(8, 3), Margin = new(0, 0, 6, 0) });
        column.Children.Add(chips);
        return column;
    }
}
