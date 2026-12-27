using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Settings › Linked Computers: which Relay computers this one works with.</summary>
public sealed class LinkedComputersSettings : UserControl
{
    private readonly SharingUi ui;
    private readonly ModalHost dialogs;
    private readonly ModuleContext context;
    private readonly TextBox port;
    private readonly ContentControl body = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch };
    private string? drawn, portError;

    private LinkService Link => ui.Link;

    public LinkedComputersSettings(SharingUi ui, ModalHost dialogs, ModuleContext context)
    {
        (this.ui, this.dialogs, this.context) = (ui, dialogs, context);
        port = Ui.Field("Network port", context.LinkStore.Port.ToString(CultureInfo.InvariantCulture), _ => { });
        (port.Width, port.MinWidth) = (90, 0);
        void Commit()
        {
            string text = (port.Text ?? "").Trim();
            int number = 0;
            portError = text == "" ? "Enter a port number from 1024 to 65535." : !text.All(char.IsAsciiDigit) ? "Use digits only, from 1024 to 65535."
                : !int.TryParse(text, out number) || number is < 1024 or > 65535 ? "Use a port from 1024 to 65535." : null;
            if (portError is null) Link.SetPort(number);
            Draw();
        }
        port.LostFocus += (_, _) => Commit();
        port.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Commit(); } };
        Reset = () => { port.Text = LinkStore.UsualPort.ToString(CultureInfo.InvariantCulture); Commit(); };
        Content = SettingsPanel.Frame("Linked Computers", null, body);
        Draw();
    }

    private Action Reset { get; }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        ui.Changed += Draw;
        Draw();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        ui.Changed -= Draw;
        base.OnDetachedFromVisualTree(e);
    }

    private (string Text, IBrush Color) Status(string id)
    {
        var good = Brushes.LimeGreen;
        string? batteries = Link.Batteries?.WhyNotSharing(id);
        return Link.Health(id) switch
        {
            LinkHealth.NotOnNetwork => ("Not on the network or sharing is off", Ui.Tertiary),
            LinkHealth.NotTrusted => ("Doesn't trust this computer any more. Reconnect to link again.", Brushes.Orange),
            LinkHealth.Older => ("Runs an older Relay. Tabs work; update it to share variables and battery names.", Brushes.Orange),
            LinkHealth.NotAnswering => ("Not answering", Brushes.Orange),
            LinkHealth.Checking => ("Checking…", Ui.Tertiary),
            _ => (string.Join(" · ", new[] { "Connected", !Link.SharesVariables(id) || !Link.SharesVariablesHere(id) ? "variables off" : batteries is null ? "sharing everything" : null,
                batteries is null ? null : $"battery names: {batteries}", SharingWording.TabCounts(Link.SharedBy(id).Count, Link.OfferedBy(id).Count) }.OfType<string>()), good),
        };
    }

    private void Draw()
    {
        var linked = Link.Computers;
        var nearby = Link.Nearby.Where(p => linked.All(c => c.DeviceId != p.DeviceId) && Link.Blocked.All(b => b.DeviceId != p.DeviceId)).ToList();
        string key = string.Join('|', linked.Select(c => $"{c.DeviceId}{c.DeviceName}{Status(c.DeviceId).Text}")) + "#" + string.Join('|', nearby.Select(p => $"{p.DeviceId}{p.DeviceName}{Link.UnlinkedByName(p.DeviceId)}"))
            + "#" + string.Join('|', Link.Blocked.Select(b => b.DeviceId)) + $"#{Link.IsOn}{Link.StartProblem}{Link.ListeningPort}{portError}{Automations()}";
        // Drawn only when something shown changed, so a menu or the port field isn't closed under the person's hands.
        if (key == drawn) return;
        drawn = key;
        (port.Parent as Panel)?.Children.Remove(port);

        var page = Ui.Column(18, Ui.Wrapped("Link Relay computers on this network, Mac or Windows, to share tabs, variables, timecode and battery names, and to agree on which one runs automations."),
            Box(Ui.Setting("Work with other Relay computers", Ui.Switch("Work with other Relay computers", Link.IsOn, Toggle)),
                Ui.Wrapped(Link.IsOn ? $"This computer is visible as “{Link.DeviceName}” and can link with others." : "Other Relay computers can't see or link with this one.", 11)));
        if (Link.IsOn)
        {
            if (Link.StartProblem is { } problem) page.Children.Add(Ui.Wrapped(problem, 12, Brushes.Orange));
            page.Children.Add(Section("Linked", linked.Count, "No linked computers yet. Link one from the list below.", linked.Select(c =>
            {
                var (text, color) = Status(c.DeviceId);
                var buttons = Ui.Row(6);
                if (Link.Health(c.DeviceId) == LinkHealth.NotTrusted) buttons.Children.Add(Ui.Plain("Reconnect", () => _ = ui.EnsureLinked(c.DeviceId, "reconnect", again: true)));
                var more = Ui.Glyph(Icons.More, $"More for {c.DeviceName}", () => { });
                var unlink = new MenuItem { Header = "Unlink…" };
                unlink.Click += async (_, _) =>
                {
                    if (await dialogs.Ask($"Unlink {c.DeviceName}?", $"{c.DeviceName} stops sharing with this computer. Linking again needs approval on both computers.", ["Unlink"], danger: true) == 0)
                        Link.Unlink(c.DeviceId);
                };
                var variables = new MenuItem { Header = "Share Variables", ToggleType = MenuItemToggleType.CheckBox, IsChecked = Link.SharesVariables(c.DeviceId) };
                variables.Click += (_, _) => Link.SetSharesVariables(c.DeviceId, variables.IsChecked);
                var reconnect = new MenuItem { Header = "Reconnect", IsEnabled = Link.Health(c.DeviceId) != LinkHealth.NotOnNetwork };
                reconnect.Click += (_, _) => _ = ui.EnsureLinked(c.DeviceId, "reconnect", again: true);
                more.Flyout = new MenuFlyout { Items = { variables, reconnect, new Separator(), unlink } };
                buttons.Children.Add(more);
                return Row(c.DeviceName, text, color, buttons);
            })));
            page.Children.Add(Section("On this network", nearby.Count,
                "No other Relay computers found. Make sure they're on the same network and have Work with other Relay computers on. On this PC, Windows Firewall has to allow Relay.",
                nearby.Select(p => Row(p.DeviceName, Link.UnlinkedByName(p.DeviceId) is null ? "Not linked" : "Unlinked this computer", Ui.Tertiary,
                    Ui.Plain("Link…", () => _ = ui.EnsureLinked(p.DeviceId, "connect"))))));
        }
        if (Link.Blocked.Count > 0)
            page.Children.Add(Section("Blocked", Link.Blocked.Count, "", Link.Blocked.Select(b => Row(b.DeviceName, "Can't ask to link.", Ui.Red, Ui.Plain("Unblock", () => Link.Unblock(b.DeviceId))))));
        if (Link.IsOn)
            page.Children.Add(Section("Shared with linked computers", null, "",
            [
                Feature("Tabs", "Open their tabs with Other Computers in the tab bar: edit some together, view or copy others. To share one of yours, right-click it."),
                Feature("Automations", Automations()),
                Timecode(),
                Feature("Variables and battery names", "Shared automatically. Turn variables off for one computer from its ⋯ menu."),
            ]));
        page.Children.Add(Section("Advanced", null, "", [Ui.Column(6, Ui.Setting("Network port", Ui.Row(6, port, Ui.Plain("Reset", Reset))),
            Ui.Wrapped(portError ?? (Link.ListeningPort is { } used && port.Text != used.ToString(CultureInfo.InvariantCulture)
                ? $"Another program uses this port, so Relay is on {used} for now. Other computers find it by themselves." : $"Used for every Relay connection. The usual port is {LinkStore.UsualPort}."), 11,
                portError is null ? null : Ui.Red))]));
        body.Content = page;
    }

    private static StackPanel Feature(string title, string detail) => Ui.Column(2, Ui.Text(title, 13, 600), Ui.Wrapped(detail));

    private string Automations()
    {
        var runner = context.Runner;
        switch (runner.State)
        {
            case RunnerState.HeldBy:
                string name = runner.Runner!.Name;
                return $"{name} sends the open dashboard's automations. This computer doesn't send; it passes {name} the triggers only it gets.{(runner.TriggerProblem is { } problem ? $" {problem}" : "")}";
            case RunnerState.Looking: return "Checking whether a linked computer already sends the open dashboard's automations.";
            case RunnerState.RunsHere when runner.AlsoOpenOn is { Count: > 0 } others:
                return $"This computer sends the open dashboard's automations. {SharingWording.Names(others)} {(others.Count == 1 ? "has" : "have")} it open but {(others.Count == 1 ? "doesn't" : "don't")} send.";
            default: return "When the same dashboard is open on several linked computers, only one sends its automations.";
        }
    }

    private StackPanel Timecode()
    {
        var share = context.TimecodeShare!;
        var caption = Ui.Wrapped("");
        void Say() => caption.Text = share.Source is null ? "Linked computers can follow this computer's MIDI or LTC timecode in a Timecode tile, without a Network MIDI session."
            : share.IsSharing ? "Sharing with linked computers. In their Timecode tile, choose this computer under Relay link."
            : "Relay couldn't open a network port to share timecode.";
        Say();
        return Ui.Column(6, new TimecodePicker("Timecode", context, () => share.Source, source => { share.Choose(source); Say(); }, midi: true, links: false), caption);
    }

    private async void Toggle(bool on)
    {
        if (!on)
        {
            var open = Link.Groups.Where(g => g.IsHost).Select(g => (g.Snapshot?.TabName ?? "", (IReadOnlyList<string>)Link.OpenOn(g.Id).Select(Link.NameOf).Select(SharingWording.Computer).ToList())).ToList();
            if (SharingWording.TurnOff(open) is { } question && await dialogs.Ask(question.Title, question.Message, ["Turn Off"], danger: true) != 0)
            {
                drawn = null;
                Draw();
                return;
            }
        }
        Link.SetOn(on);
    }

    private static Border Box(params Control[] rows)
    {
        var column = Ui.Column(10, rows);
        return new() { Child = column, Padding = new(12), CornerRadius = new(10), Background = Ui.White(0.05), BorderBrush = Ui.White(0.08), BorderThickness = new(1) };
    }

    private static StackPanel Section(string title, int? count, string empty, IEnumerable<Control> rows)
    {
        var heading = Ui.Row(6, Ui.Text(title, 13, 600));
        if (count > 0) heading.Children.Add(Ui.Text(count.Value.ToString(CultureInfo.CurrentCulture), 12, 400, Ui.Secondary));
        var list = rows.ToArray();
        return Ui.Column(8, heading, list.Length > 0 ? Box(list) : Ui.Wrapped(empty));
    }

    private static Grid Row(string name, string status, IBrush color, Control buttons)
    {
        var dot = new Ellipse { Width = 7, Height = 7, Fill = color, VerticalAlignment = VerticalAlignment.Center };
        var words = Ui.Wrapped(status, 11.5);
        words.MaxWidth = 380;
        var row = Ui.Split(Ui.Row(10, Ui.Icon(SharingUi.MonitorIcon, 18, Ui.Secondary), Ui.Column(2, Ui.Text(name, 13, 500), Ui.Row(6, dot, words))), buttons);
        AutomationProperties.SetName(row, $"{name}, {status}");
        return row;
    }
}
