using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>
/// Beside the Live button, only while it matters: which linked computer sends this dashboard's automations. It
/// opens an explanation with what to do. The Mac calls it HeldActionsBadge.
/// </summary>
public static class RunnerBadge
{
    private const string Warning = "M 12 3 L 22 20 H 2 Z M 12 9 V 14 M 12 17 V 17.5";

    private sealed record Look(string Label, string Title, string[] Text, IBrush Color, string Icon, bool CanRunHere, bool CanSeparate = false);

    public static Button? For(AutomationRunner runner, bool isLive)
    {
        if (Describe(runner, isLive) is not { } look) return null;
        var label = Ui.Text(look.Label, 12, 500, Ui.Secondary);
        (label.MaxWidth, label.TextTrimming) = (170, TextTrimming.CharacterEllipsis);
        var badge = Ui.Button(Ui.Row(5, Ui.Icon(look.Icon, 13, look.Color), label), () => { }, look.Title, 14);
        (badge.Height, badge.Padding) = (30, new(8, 0));
        AutomationProperties.SetName(badge, look.Label);

        var flyout = new Flyout { Placement = PlacementMode.Bottom };
        var body = Ui.Column(10, Ui.Text(look.Title, 14, 700));
        foreach (string text in look.Text) body.Children.Add(Ui.Wrapped(text, 12.5));
        // One above the other: side by side they don’t fit. The file can’t change in Live Mode.
        if (look.CanSeparate)
        {
            var separate = Ui.Plain("Make This a Separate Dashboard", () =>
            {
                flyout.Hide();
                runner.MakeSeparate();
            });
            separate.HorizontalAlignment = HorizontalAlignment.Right;
            body.Children.Add(separate);
        }
        if (look.CanRunHere)
        {
            var run = Ui.Prominent("Run Automations Here", () =>
            {
                flyout.Hide();
                runner.RunHere();
            });
            run.HorizontalAlignment = HorizontalAlignment.Right;
            body.Children.Add(run);
        }
        flyout.Content = new Border { Width = 300, Padding = new(4), Child = body };
        badge.Flyout = flyout;
        return badge;
    }

    private static Look? Describe(AutomationRunner runner, bool isLive)
    {
        if (runner is { State: not RunnerState.Looking, DifferentOn: { Count: > 0 } differ })
        {
            bool one = differ.Count == 1, here = runner.State == RunnerState.RunsHere;
            string copies = SharingWording.Names(differ);
            return new($"Differs on {differ[0]}", $"Different Version on {copies}",
                [$"{copies} {(one ? "has" : "have")} this dashboard open, but {(one ? "its" : "their")} automations differ from this computer’s: nodes were added, removed or rewired since the copy. {(here ? $"This computer runs the automations and {copies} {(one ? "holds" : "hold")}" : $"{runner.Runner!.Name} runs the automations and this computer holds")}, so nothing goes out twice, but only one version’s automations run.",
                    "If they’re meant to be different dashboards, make this one separate and each computer runs its own. If not, open the same version on both."],
                Brushes.Orange, Warning, !here, !isLive);
        }
        switch (runner.State)
        {
            case RunnerState.HeldBy when runner.TriggerProblem is { } problem:
                string to = runner.Runner!.Name;
                return new($"Not Reaching {to}", $"Triggers Heard Here Aren’t Reaching {to}",
                    [problem, $"{to} runs this dashboard’s automations, so sends from this computer are held. OSC, MIDI and keystrokes only this computer gets are passed to {to} to send; until that works they aren’t sent anywhere. To send from this computer instead, run the automations here."],
                    Ui.Red, Warning, true);
            case RunnerState.HeldBy:
                string name = runner.Runner!.Name;
                return new($"{name} Sends", $"{name} Sends",
                    [$"This dashboard is also open on {name}, which runs its automations and sends to consoles and other devices. This computer doesn’t, so nothing goes out twice. Triggers only this computer gets (OSC, MIDI, keystrokes) are passed to {name}, which sends them. Fire buttons and Button tiles still send.",
                        .. CannotSend(runner, "If you run them here instead, nothing sends")],
                    Ui.Secondary, SharingUi.MonitorIcon, true);
            case RunnerState.Looking:
                return new("Finding Linked Computers…", "Finding Linked Computers",
                    ["Relay is checking whether a linked computer already sends this dashboard’s automations, so nothing goes out twice. This computer starts sending in a few seconds if none does. Fire buttons and Button tiles still send."],
                    Ui.Secondary, SharingUi.MonitorIcon, true);
            case RunnerState.RunsHere when runner.AlsoOpenOn is { Count: > 0 } others:
                string list = SharingWording.Names(others);
                var missing = CannotSend(runner, "Nothing sends");
                if (missing.Length == 0 && !isLive) return null;
                return new(missing.Length > 0 ? "Some Sends Are Missing" : "Sends from Here", "Sends from Here",
                    [.. missing, $"This computer runs the dashboard’s automations and sends them. {list} {(others.Count == 1 ? "has" : "have")} it open but {(others.Count == 1 ? "doesn’t" : "don’t")} send, so nothing goes out twice. To run them there instead, choose Run Automations Here on that computer."],
                    missing.Length > 0 ? Brushes.Orange : Ui.Secondary, missing.Length > 0 ? Warning : SharingUi.MonitorIcon, false);
            default: return null;
        }
    }

    /// <summary>A Mac can send to more than this app can, so it matters which of them runs the automations.</summary>
    private static string[] CannotSend(AutomationRunner runner, string start) => runner.CannotSend is { Count: > 0 } kinds
        ? [$"Relay for Windows can’t send these yet: {string.Join(", ", kinds)}. {start} them. Run the automations on a Mac to include them."] : [];
}
