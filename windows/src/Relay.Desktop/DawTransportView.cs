using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Daw;

namespace Relay.Desktop;

/// <summary>A DAW's counter and its transport buttons. The buttons only work in Live Mode.</summary>
public sealed class DawTransportView : GearView
{
    private const double ArmedFor = 3;
    private static readonly DawCommand[] Commands = [DawCommand.Rewind, DawCommand.Stop, DawCommand.Play, DawCommand.Record, DawCommand.FastForward];

    private readonly ModuleModel module;
    private readonly DawTransportSettings settings;
    private readonly TileText text;
    private readonly FrameTimer frames;
    // The buttons stay the same ones while the rest changes, so a press isn't lost to a redraw.
    private readonly Dictionary<DawCommand, (Button Button, StackPanel Face)> buttons = [];
    private readonly Decorator head = new(), foot = new();
    private DawTransport daw = null!;
    private TextBlock? counter, caption;
    private object? headShown, footShown, buttonsShown;
    private long? armedAt;
    private bool labels;

    public DawTransportView(ModuleModel module, TileModel tile, ModuleContext context) : base(context)
    {
        (this.module, settings, text) = (module, DawTransportSettings.From(module), new(tile));
        frames = new(Update);
        foreach (var command in Commands)
        {
            var face = OnBlack.Column(4);
            face.HorizontalAlignment = HorizontalAlignment.Center;
            var button = OnBlack.Button(face, () => Press(command), Title(command), 8, OnBlack.Fill);
            (button.MinHeight, button.HorizontalAlignment, button.HorizontalContentAlignment, button.Padding) = (42, HorizontalAlignment.Stretch, HorizontalAlignment.Center, new(2));
            buttons[command] = (button, face);
        }
    }

    protected override IDisposable? Hold()
    {
        daw = Context.Daws.For(module);
        return null;
    }

    protected override object Shown() => Context.IsLive;

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Context.Tick += Update;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Context.Tick -= Update;
        frames.Stop();
        base.OnDetachedFromVisualTree(e);
    }

    protected override Control Draw()
    {
        if (!Context.IsLive) armedAt = null;
        var page = OnBlack.Column(10);
        if (settings.ShowsTitle) page.Children.Add(text.Line("DAW Transport", text.Size * 0.82, text.Weight, text.Secondary));
        Take(page, head);
        if (settings.ShowsCounter)
        {
            string widest = settings.Timecode ? "88:88:88:88" : settings.Both ? "--------\n88:88:88:88" : "--------";
            counter = TimecodeView.Counter(text, 1.35, 600, "", text.Primary, widest, out var fitted);
            counter.TextAlignment = ModuleViews.Alignment(text.Justify);
            fitted.HorizontalAlignment = ModuleViews.Horizontal(text.Justify);
            AutomationProperties.SetName(counter, "DAW counter");
            caption = text.Line("", text.Size * 0.5, 400, text.Secondary);
            page.Children.Add(OnBlack.Column(2, fitted, caption));
        }
        if (settings.ShowsButtons)
        {
            labels = Bounds.Width >= 260;
            int columns = labels ? 5 : Math.Clamp((int)((Bounds.Width + 6) / 36), 1, 5);
            var row = new Avalonia.Controls.Primitives.UniformGrid { Columns = columns, ColumnSpacing = labels ? 8 : 6, RowSpacing = 6 };
            foreach (var command in Commands) Take(row, buttons[command].Button);
            page.Children.Add(row);
        }
        Take(page, foot);
        (headShown, footShown, buttonsShown) = (null, null, null);
        Update();
        return page;
    }

    private static void Take(Panel into, Control control)
    {
        (control.Parent as Panel)?.Children.Remove(control);
        into.Children.Add(control);
    }

    private bool IsArmed => armedAt is { } at && (Gear.Network.Clock() - at) / 1e9 < ArmedFor;

    /// <summary>Outside Pro Tools, Record starts recording at once, so it takes two presses. Stopping takes one.</summary>
    private void Press(DawCommand command)
    {
        if (!Context.IsLive) return;
        bool sends = command != DawCommand.Record || daw.RecordOnlyArms || IsArmed || daw.Report().Recording != DawRecording.Off;
        armedAt = sends ? null : Gear.Network.Clock();
        if (sends) daw.Press(command);
        Update();
    }

    private void Update()
    {
        if (daw is null || VisualRoot is null) return;
        var now = daw.Report();
        if (counter is not null && caption is not null)
        {
            counter.Text = now.Counter;
            counter.Foreground = now.Recording == DawRecording.On ? OnBlack.Red : now.IsStale && now.Link != DawLink.Paused ? Brushes.Orange : text.Primary;
            (caption.Text, caption.IsVisible) = (now.Caption, now.Caption is not null);
        }
        if (settings.ShowsCounter) frames.After(now.Counting);

        object top = (now.Title, now.Subtitle, now.Link, now.Recording == DawRecording.On, Bounds.Width);
        if (!top.Equals(headShown)) (headShown, head.Child) = (top, Head(now));
        // Armed blinks, as Pro Tools' own Record button does.
        bool dark = now.Recording == DawRecording.Armed && (long)(Gear.Network.Clock() / 0.35e9) % 2 == 1;
        object pressed = (now.IsPlaying, now.Recording, dark, IsArmed, now.HasOutput);
        if (settings.ShowsButtons && !pressed.Equals(buttonsShown))
        {
            buttonsShown = pressed;
            foreach (var command in Commands) Dress(command, now, dark);
        }
        object below = (now.Warning, now.HasInput && now.HasOutput, IsArmed, string.Join('\n', now.Details));
        if (!below.Equals(footShown)) (footShown, foot.Child) = (below, Foot(now));
    }

    private Control Head(DawReport now)
    {
        var name = OnBlack.Column(2, text.Line(now.Title, text.Size * 0.58, 500, text.Secondary));
        if (now.Subtitle is { } kind) name.Children.Add(text.Line(kind, text.Size * 0.42, 400, text.Secondary));
        double size = Math.Max(11, text.Size * 0.46);
        var (word, icon, color) = now.Link switch
        {
            DawLink.Connected => ("Connected", Icons.Broadcast, OnBlack.Green), DawLink.Paused => ("Paused", Icons.Pause, text.Secondary),
            DawLink.Stale => ("Stale", Icons.Clock, Brushes.Orange), _ => ("Disconnected", Icons.CloudOff, text.Secondary),
        };
        var badge = new Border { Child = OnBlack.Row(4, OnBlack.Icon(icon, size, color), OnBlack.Text(word, size, 600, color)), CornerRadius = new(99), Padding = new(8, 4), Background = OnBlack.White(0.1) };
        AutomationProperties.SetName(badge, "Connection");
        var badges = OnBlack.Row(6);
        if (now.Recording == DawRecording.On)
            badges.Children.Add(new Border { Child = OnBlack.Row(4, OnBlack.Icon(Icons.Record, size, Brushes.White, true), OnBlack.Text("REC", size, 700, Brushes.White)), CornerRadius = new(99), Padding = new(8, 3), Background = OnBlack.Red });
        badges.Children.Add(badge);
        name.Measure(Size.Infinity);
        badges.Measure(Size.Infinity);
        if (name.DesiredSize.Width + badges.DesiredSize.Width + 8 <= Bounds.Width) return OnBlack.Split(name, badges);
        badges.HorizontalAlignment = HorizontalAlignment.Left;
        return OnBlack.Column(6, name, badges);
    }

    private static string Title(DawCommand command) => command == DawCommand.FastForward ? "Fast Forward" : command.ToString();

    private void Dress(DawCommand command, DawReport now, bool dark)
    {
        var (button, face) = buttons[command];
        string words = Title(command), help = words;
        string icon = command switch { DawCommand.Rewind => Icons.Rewind, DawCommand.Stop => Icons.Stop, DawCommand.Play => Icons.Play, DawCommand.Record => Icons.Record, _ => Icons.FastForward };
        IBrush color = text.Primary, back = OnBlack.Fill;
        if (command == DawCommand.Play)
        {
            if (now.IsPlaying) (words, color, back) = ("Playing", OnBlack.Green, new SolidColorBrush(Colors.LimeGreen, 0.2).ToImmutable());
            if (daw.RecordOnlyArms && now.Recording == DawRecording.Armed) help = "Start recording.";
        }
        if (command == DawCommand.Record)
        {
            if (now.Recording != DawRecording.Off) (words, color, back) = (now.Recording == DawRecording.On ? "Recording" : "Armed", OnBlack.Red, new SolidColorBrush(Colors.Red, dark ? 0.12 : 0.28).ToImmutable());
            else if (IsArmed) (words, icon, color, back) = ("Again", Icons.Warning, Brushes.Orange, new SolidColorBrush(Colors.Orange, 0.22).ToImmutable());
            if (daw.RecordOnlyArms) help = now.Recording switch { DawRecording.Off => "Arm recording. Play then starts recording.", DawRecording.Armed => "Armed. Play starts recording; Record disarms.", _ => help };
            else if (now.Recording == DawRecording.Off) help = IsArmed ? "Click again to start recording." : "Click twice to start recording.";
        }
        face.Children.Clear();
        face.Children.Add(OnBlack.Icon(icon, Math.Clamp(text.Size * 0.7, 14, 18), color, command != DawCommand.Record || now.Recording != DawRecording.Off));
        if (labels) face.Children.Add(new Viewbox { Child = OnBlack.Text(words, Math.Clamp(text.Size * 0.45, 9, 11), 500, color), StretchDirection = StretchDirection.DownOnly });
        (button.Background, button.IsEnabled) = (back, Context.IsLive && now.HasOutput);
        ToolTip.SetTip(button, Context.IsLive ? help : "Switch to Live Mode to control transport.");
        AutomationProperties.SetName(button, Title(command));
        AutomationProperties.SetHelpText(button, words);
    }

    private StackPanel Foot(DawReport now)
    {
        var notes = OnBlack.Column(8);
        double small = text.Size * 0.48;
        void Say(string words, IBrush color) => notes.Children.Add(OnBlack.Wrapped(words, small, color));
        if (settings.ShowsButtons && IsArmed) Say("Click Record again to start recording", Brushes.Orange);
        if (settings.ShowsButtons && !Context.IsLive) Say("Transport control is available in Live Mode.", text.Secondary);
        if (now.Details.Length > 0) notes.Children.Add(OnBlack.Column(4, [.. now.Details.Select(d => text.Line(d, text.Size * 0.5, 400, text.Secondary))]));
        if (now.Warning is { } warning) Say(warning, now.HasInput && now.HasOutput ? Brushes.Orange : OnBlack.Red);
        return notes;
    }
}
