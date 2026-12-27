using System.Net;
using System.Net.Sockets;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Automation;

namespace Relay.Desktop;

/// <summary>Hold Automations and Sandbox Mode: the button beside Live, and what shows at the bottom while either is on.</summary>
public sealed class AutomationControls : StackPanel
{
    public const string HoldKeys = "Ctrl+Alt+H";

    private readonly Automations automations;
    private readonly AutomationRunner runner;
    private readonly Func<string, string, string[], Task<int?>> ask;
    private readonly Border held, sandbox, log, problem;
    private readonly StackPanel lines = Ui.Column(5);
    private readonly ScrollViewer scroll;
    private bool showsLog;

    /// <param name="ask">Asks a question. The answer is the index of the button, or null.</param>
    public AutomationControls(Automations automations, AutomationRunner runner, Func<string, string, string[], Task<int?>> ask)
    {
        (this.automations, this.runner, this.ask) = (automations, runner, ask);
        (Spacing, HorizontalAlignment, VerticalAlignment, Margin) = (8, HorizontalAlignment.Center, VerticalAlignment.Bottom, new(0, 0, 0, 62));

        held = Capsule(NodeCard.Orange, Icons.Pause, "Automations Held", Brushes.Black, ("Resume", () => automations.Runtime.SetHeld(false)));
        ToolTip.SetTip(held, "Automations don’t send. Fire buttons and Button tiles still do.");
        sandbox = new Border { HorizontalAlignment = HorizontalAlignment.Center };

        scroll = new ScrollViewer { Content = new Border { Child = lines, Padding = new(12, 8) }, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var top = new Border
        {
            Padding = new(12, 8), BorderBrush = Ui.Hairline, BorderThickness = new(0, 0, 0, 1),
            Child = Ui.Split(Ui.Text("Sandbox Log", 13, 700), Ui.Row(6, Ui.Plain("Copy", Copy), Ui.Plain("Clear", AutomationSandbox.Shared.ClearLog))),
        };
        DockPanel.SetDock(top, Dock.Top);
        log = Ui.Glass(new DockPanel { Children = { top, scroll } }, 14);
        (log.Width, log.Height) = (480, 280);
        problem = Ui.Glass(new Panel(), 14);
        problem.Width = 380;
        Children.AddRange([log, problem, sandbox, held]);

        automations.Runtime.HeldChanged += Refresh;
        runner.Changed += Refresh;
        Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        AutomationSandbox.Shared.Switched += OnSwitched;
        AutomationSandbox.Shared.LogChanged += RefreshLog;
        Refresh();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        AutomationSandbox.Shared.Switched -= OnSwitched;
        AutomationSandbox.Shared.LogChanged -= RefreshLog;
        base.OnDetachedFromVisualTree(e);
    }

    private void OnSwitched(bool on)
    {
        showsLog = on;
        Refresh();
    }

    private static Border Capsule(IBrush color, string icon, string text, IBrush ink, params (string Title, Action Run)[] buttons)
    {
        var row = Ui.Row(9, Ui.Icon(icon, 13, ink, icon == Icons.Pause), Ui.Text(text, 12.5, 600, ink));
        foreach (var (title, run) in buttons)
        {
            var button = Ui.Button(Ui.Text(title, 12, 600, ink), run, null, 11, new SolidColorBrush(ink == Brushes.Black ? Colors.Black : Colors.White, 0.18));
            button.Padding = new(10, 3);
            row.Children.Add(button);
        }
        return new Border { Child = row, Padding = new(14, 6, 7, 6), CornerRadius = new(18), Background = color, HorizontalAlignment = HorizontalAlignment.Center };
    }

    public void Refresh()
    {
        bool isOpen = automations.Session.IsOpen, isOn = AutomationSandbox.Shared.IsOn;
        held.IsVisible = isOpen && automations.Runtime.IsHeld;
        sandbox.IsVisible = isOpen && isOn;
        sandbox.Child = !isOn ? null : Capsule(NodeCard.Purple, NodeIcons.TestTube, "Sandbox: Nothing Is Sent", Brushes.White, (showsLog ? "Hide Log" : "Show Log", () =>
        {
            showsLog = !showsLog;
            Refresh();
        }), ("Turn Off", () => AutomationSandbox.Shared.SetOn(false)));
        log.IsVisible = isOpen && isOn && showsLog;
        problem.IsVisible = runner.HoldProblem is not null;
        if (runner.HoldProblem is { } p)
        {
            var buttons = Ui.Row(8, Ui.Plain("Dismiss", runner.DismissHoldProblem),
                p.WantedHeld ? Ui.Prominent("Hold Here Instead", runner.HoldHere) : Ui.Prominent("Try Again", () => automations.Runtime.SetHeld(false)));
            buttons.HorizontalAlignment = HorizontalAlignment.Right;
            problem.Child = new Border { Padding = new(14), Child = Ui.Column(8, Ui.Text(p.Title, 14, 700, Ui.Red), Ui.Wrapped(p.Explanation), buttons) };
        }
        RefreshLog();
    }

    private void RefreshLog()
    {
        if (!log.IsVisible) return;
        bool atEnd = scroll.Offset.Y >= scroll.Extent.Height - scroll.Viewport.Height - 4;
        lines.Children.Clear();
        var entries = AutomationSandbox.Shared.Entries;
        if (entries.Count == 0) lines.Children.Add(Ui.Wrapped("Fire a trigger or press a Button tile. What it would send shows here.", 12));
        foreach (var entry in entries)
        {
            var row = Ui.Row(7, Ui.Text(entry.At.ToString("T"), 11, 400, Ui.Tertiary));
            if (entry.Label is { } label) row.Children.Add(Ui.Text(label, 11, 700, entry.Kind == SandboxEntryKind.Trigger ? NodeCard.Orange : NodeCard.Purple));
            row.Children.Add(Ui.Text(entry.Title, 11.5, 600));
            var line = Ui.Column(1, row);
            if (entry.Detail.Length > 0) line.Children.Add(Ui.Wrapped(entry.Detail, 11.5));
            lines.Children.Add(line);
        }
        // Follows the newest line unless the person has scrolled up to read.
        if (atEnd) Avalonia.Threading.Dispatcher.UIThread.Post(scroll.ScrollToEnd);
    }

    private async void Copy()
    {
        if (TopLevel.GetTopLevel(this)?.Clipboard is { } clipboard) await clipboard.SetTextAsync(AutomationSandbox.Shared.LogText);
    }

    /// <summary>Going Live with the sandbox on is usually a mistake, so it's asked about.</summary>
    public async void OnLive()
    {
        if (!AutomationSandbox.Shared.IsOn) return;
        if (await ask("You’re Live in Sandbox Mode", "Automations and Button tiles run, but nothing is sent.", ["Turn Off Sandbox", "Stay in Sandbox"]) == 0) AutomationSandbox.Shared.SetOn(false);
    }

    /// <summary>The pause button beside Live.</summary>
    public static Button PauseButton(Automations automations)
    {
        bool isHeld = automations.Runtime.IsHeld, isOn = AutomationSandbox.Shared.IsOn;
        var button = Ui.Disc(Icons.Pause, $"Hold Automations ({HoldKeys}) or Sandbox Mode", () => { });
        if (isHeld || isOn)
        {
            button.Background = isHeld ? NodeCard.Orange : NodeCard.Purple;
            button.Content = isHeld ? Ui.Icon(Icons.Pause, 16, Brushes.Black, true) : Ui.Icon(NodeIcons.TestTube, 16, Brushes.White);
        }
        MenuItem Item(string title, string icon, Action run, Avalonia.Input.KeyGesture? keys = null)
        {
            var item = new MenuItem { Header = title, Icon = Ui.Icon(icon, 13, Ui.Secondary), InputGesture = keys };
            item.Click += (_, _) => run();
            return item;
        }
        button.Flyout = new MenuFlyout
        {
            Placement = PlacementMode.Bottom,
            Items =
            {
                Item(isHeld ? "Resume Automations" : "Hold Automations", isHeld ? Icons.Play : Icons.Pause, () => automations.Runtime.SetHeld(!isHeld), Avalonia.Input.KeyGesture.Parse(HoldKeys)),
                Item(isOn ? "Turn Off Sandbox Mode" : "Turn On Sandbox Mode", NodeIcons.TestTube, () => AutomationSandbox.Shared.SetOn(!isOn)),
            },
        };
        button.IsEnabled = automations.Session.IsOpen;
        return button;
    }
}

/// <summary>Settings › General: how Relay looks, and what automations do while Live Mode is off.</summary>
public sealed class GeneralSettings : UserControl
{
    private readonly Automations automations;

    private readonly AppSettings settings;
    private readonly Control photos;

    public GeneralSettings(Automations automations, AppSettings settings, Control photos)
    {
        (this.automations, this.settings, this.photos) = (automations, settings, photos);
        Refresh();
    }

    private void Refresh()
    {
        bool holds = automations.Runtime.HoldsWhenNotLive;
        (photos.Parent as Panel)?.Children.Clear();
        Content = SettingsPanel.Frame("General", null, Ui.Column(12, Ui.Card("Appearance", Ui.Wrapped("Choose how Relay looks.", 11), Appearance()), Ui.Card("Live Mode",
            Ui.Setting("When Not Live", Ui.Choice("When Not Live", [(true, "Don’t Send"), (false, "Send Anyway")], holds, v =>
            {
                automations.SetHoldsWhenNotLive(v);
                Refresh();
            })),
            Ui.Wrapped(holds ? "While Live Mode is off, automations still run, but sends to consoles, wireless, OSC, MIDI, lights and other apps wait. Fire buttons and Button tiles still send."
                : "Automations send to consoles, wireless, OSC, MIDI, lights and other apps whether or not Live Mode is on.", 11)), photos));
    }

    private Control Appearance() => Ui.Segments([("light", "Light", ""), ("dark", "Dark", ""), ("system", "System", "Follows Windows")], settings.Appearance, look =>
    {
        settings.Appearance = look;
        settings.Save();
        (Application.Current as App)?.Show(look);
        Refresh();
    });
}

/// <summary>Settings › MIDI, OSC &amp; Timecode: what's coming in, and where Relay listens.</summary>
public sealed class ControlInputSettings : UserControl
{
    private readonly Automations automations;
    private readonly TextBlock midi = Ui.Text("", 13, 400, Ui.Secondary), osc = Ui.Text("", 13, 400, Ui.Secondary), midiCount = Ui.Text("", 13, 400, Ui.Secondary),
        oscCount = Ui.Text("", 13, 400, Ui.Secondary), devices = Ui.Wrapped("", 12);

    public ControlInputSettings(ModuleContext context)
    {
        automations = context.Automations;
        var body = Ui.Column(12,
            Ui.Wrapped("Monitor incoming MIDI and OSC signals, and send timecode over MIDI. Use receive nodes in Automation View to map messages to automations.", 12),
            Ui.Card("MIDI",
                Ui.Setting("MIDI Input", Ui.Switch("MIDI Input", automations.ListensToMidi, on => { automations.SetMidiInput(on); Refresh(); })),
                Ui.Setting("Status", midi), Ui.Setting("Messages", midiCount), devices,
                Ui.Row(0, Ui.Plain("Refresh Devices", () => { automations.Midi.Refresh(); Refresh(); })),
                Ui.Wrapped("Incoming MIDI is available to MIDI Receive trigger nodes. Relay opens MIDI inputs only while an automation uses one.", 11)),
            Ui.Card("OSC",
                Ui.Setting("Listen Port", Ui.Number("Listen Port", automations.OscPort, 1, 65535, v => { automations.SetOscPort((int)v); Refresh(); }, 72)),
                Ui.Setting("Status", osc), Ui.Setting("This PC", Ui.Text(Address() ?? "No local IPv4 address found", 13, 400, Ui.Secondary)), Ui.Setting("Messages", oscCount),
                Ui.Wrapped("Incoming OSC is available to OSC Receive trigger nodes. Relay listens only while an automation uses one. The first time, Windows may ask whether to let Relay use the network.", 11)),
            new TimecodeOutSettings(context));
        Content = SettingsPanel.Frame("MIDI, OSC & Timecode", null, body);
        Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        automations.Heard += Refresh;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        automations.Heard -= Refresh;
        base.OnDetachedFromVisualTree(e);
    }

    private void Refresh()
    {
        static string Seen((int Count, DateTime Last)? seen) => seen is { } s ? $"{s.Count} • Last: {s.Last:T}" : "0";
        var inputs = automations.Midi.Inputs;
        midi.Text = !automations.ListensToMidi ? "Disabled" : inputs.Count == 0 ? "No MIDI sources found" : automations.IsMidiOpen ? "Listening" : "Ready";
        devices.Text = inputs.Count == 0 ? "" : "Sources: " + string.Join(", ", inputs.Select(i => i.Name));
        devices.IsVisible = inputs.Count > 0;
        midiCount.Text = Seen(automations.MidiSeen);
        osc.Text = automations.IsOscRefused(automations.OscPort) ? $"Port {automations.OscPort} is in use by another program" : automations.IsOscOpen ? $"Listening on port {automations.OscPort}" : "Ready";
        oscCount.Text = Seen(automations.OscSeen(automations.OscPort));
    }

    /// <summary>The address other devices send OSC to. Nothing is sent: choosing a route only asks this computer.</summary>
    private static string? Address()
    {
        try
        {
            using var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
            socket.Connect(IPAddress.Parse("192.0.2.1"), 9);
            return (socket.LocalEndPoint as IPEndPoint)?.Address.ToString();
        }
        catch (SocketException) { return null; }
    }
}
