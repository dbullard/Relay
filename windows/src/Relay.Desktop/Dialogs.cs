using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Shows one panel at a time over a dimmed canvas.</summary>
public sealed class ModalHost : Panel
{
    private Action? dismissed;
    public bool IsOpen => Children.Count > 0;

    public ModalHost()
    {
        IsVisible = false;
        Background = new SolidColorBrush(Colors.Black, 0.5);
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
    }

    /// <param name="onDismiss">Runs when the panel goes away without an answer. Null means Escape can't close it.</param>
    public void Show(Control content, Action? onDismiss)
    {
        // A question asked over another panel replaces it, and that panel gets no answer.
        var previous = dismissed;
        Children.Clear();
        dismissed = null;
        previous?.Invoke();
        content.HorizontalAlignment = HorizontalAlignment.Center;
        content.VerticalAlignment = VerticalAlignment.Center;
        Children.Add(content);
        dismissed = onDismiss;
        IsVisible = true;
        Dispatcher.UIThread.Post(() => { if (IsOpen && !IsKeyboardFocusWithin) content.Focus(); });
    }

    public void Close()
    {
        Children.Clear();
        dismissed = null;
        IsVisible = false;
    }

    public bool Dismiss()
    {
        if (!IsOpen || dismissed is not { } act) return false;
        Close();
        act();
        return true;
    }

    // Questions

    private static Border Box(double width, params Control[] rows) => new()
    {
        Width = width, Padding = new(20), CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1),
        Focusable = true, Child = Ui.Column(12, rows),
    };

    private static StackPanel Buttons(params Control[] buttons)
    {
        var row = Ui.Row(8, buttons);
        row.HorizontalAlignment = HorizontalAlignment.Right;
        return row;
    }

    /// <summary>Asks a question. The answer is the index of the button, or null for Cancel.</summary>
    public Task<int?> Ask(string title, string message, string[] choices, bool danger = false, bool cancel = true)
    {
        var answer = new TaskCompletionSource<int?>();
        void Done(int? value)
        {
            Close();
            answer.TrySetResult(value);
        }
        var buttons = new List<Control>();
        if (cancel) buttons.Add(Ui.Plain("Cancel", () => Done(null)));
        for (int i = choices.Length - 1; i >= 0; i--)
        {
            int index = i;
            buttons.Add(i == 0 ? Ui.Prominent(choices[0], () => Done(0), danger ? Ui.Red : null) : Ui.Plain(choices[i], () => Done(index)));
        }
        Show(Box(400, Ui.Text(title, 15, 700), Ui.Wrapped(message, 13), Buttons([.. buttons])), () => answer.TrySetResult(null));
        Dispatcher.UIThread.Post(() => buttons[^1].Focus());
        return answer.Task;
    }

    public Task Tell(string title, string message) => Ask(title, message, ["OK"], cancel: false);

    public Task<string?> Prompt(string title, string value, string confirm)
    {
        var answer = new TaskCompletionSource<string?>();
        void Done(string? text)
        {
            Close();
            answer.TrySetResult(string.IsNullOrWhiteSpace(text) ? null : text.Trim());
        }
        var box = Ui.Field(title, value, _ => { });
        box.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Done(box.Text); } };
        Show(Box(360, Ui.Text(title, 15, 700), box, Buttons(Ui.Plain("Cancel", () => Done(null)), Ui.Prominent(confirm, () => Done(box.Text)))),
            () => answer.TrySetResult(null));
        Dispatcher.UIThread.Post(() => { box.Focus(); box.SelectAll(); });
        return answer.Task;
    }

    public sealed record GroupChoice(string Name, RelayColor Color, IReadOnlyList<string> TileIds);

    /// <summary>Names and colors a tile group. <paramref name="tiles"/> lists the tab's tiles to pick from, when editing one.</summary>
    public Task<GroupChoice?> ChooseGroup(GroupChoice group, IReadOnlyList<(string Id, string Name)>? tiles)
    {
        var answer = new TaskCompletionSource<GroupChoice?>();
        void Done(GroupChoice? value)
        {
            Close();
            answer.TrySetResult(value);
        }
        var chosen = group.TileIds.ToList();
        var color = group.Color;
        string Count() => (tiles is null ? "Grouping " : "Group includes ") + (chosen.Count == 1 ? "1 tile" : $"{chosen.Count} tiles");
        var count = Ui.Text(Count(), 12.5, 400, Ui.Secondary);
        TextBox name = null!;
        void Commit()
        {
            if (!string.IsNullOrWhiteSpace(name.Text)) Done(new(name.Text.Trim(), color, chosen));
        }
        var ok = Ui.Prominent(tiles is null ? "Create" : "Save", Commit);
        name = Ui.Field("Group name", group.Name, text => ok.IsEnabled = !string.IsNullOrWhiteSpace(text), "Group name");
        name.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Commit(); } };
        var rows = new List<Control>
        {
            Ui.Text(tiles is null ? "Create Tile Group" : "Edit Tile Group", 15, 700), count, Ui.Text("Name", 11, 400, Ui.Secondary), name,
            Ui.Setting("Color", Ui.ColorWell("Group color", color, false, c => color = c)),
        };
        if (tiles is not null)
        {
            var list = Ui.Column(2);
            void Fill()
            {
                list.Children.Clear();
                foreach (var (id, title) in tiles)
                {
                    bool on = chosen.Any(c => Json.SameId(c, id));
                    var mark = new Border
                    {
                        Width = 16, Height = 16, CornerRadius = new(8), Background = on ? Ui.Accent : null, BorderBrush = on ? Ui.Accent : Ui.Tertiary,
                        BorderThickness = new(1), Child = on ? Ui.Icon(Icons.Check, 10, Brushes.White) : null,
                    };
                    var row = Ui.Button(Ui.Row(10, mark, Ui.Text(title)), () =>
                    {
                        // A group always keeps at least one tile.
                        if (!on) chosen.Add(id);
                        else if (chosen.Count > 1) chosen.RemoveAll(c => Json.SameId(c, id));
                        count.Text = Count();
                        Fill();
                    }, null, 6);
                    (row.HorizontalAlignment, row.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left);
                    Avalonia.Automation.AutomationProperties.SetName(row, title);
                    Avalonia.Automation.AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
                    list.Children.Add(row);
                }
            }
            Fill();
            rows.Add(Ui.Text("Tiles", 11, 400, Ui.Secondary));
            rows.Add(new ScrollViewer { Content = list, MaxHeight = 220 });
        }
        rows.Add(Buttons(Ui.Plain("Cancel", () => Done(null)), ok));
        Show(Box(360, [.. rows]), () => answer.TrySetResult(null));
        Dispatcher.UIThread.Post(() => { name.Focus(); name.SelectAll(); });
        return answer.Task;
    }

    private static readonly (string Name, double Width, double Height)[] Sizes =
    [
        ("1280×720", 1280, 720), ("1920×1080", 1920, 1080), ("2560×1440", 2560, 1440), ("3840×2160", 3840, 2160), ("1080×1920 (Portrait)", 1080, 1920),
        ("MacBook Air 13\"", 1280, 832), ("MacBook Pro 14\"", 1512, 982), ("MacBook Pro 16\"", 1728, 1117), ("iMac 24\"", 2240, 1260),
        ("Studio Display", 2560, 1440), ("Pro Display XDR", 3008, 1692), ("iPad mini", 1133, 744), ("iPad 11\"", 1194, 834),
        ("iPad 12.9\"", 1366, 1024), ("iPad 10.9\"", 1180, 820),
    ];

    public Task<(double Width, double Height)?> ChooseSize(string title, string confirm, (double Width, double Height) size, (double Width, double Height) display)
    {
        var answer = new TaskCompletionSource<(double, double)?>();
        void Done((double, double)? value)
        {
            Close();
            answer.TrySetResult(value);
        }
        var width = Ui.Number("Canvas width", size.Width, 640, 20000, v => size.Width = v, 80);
        var height = Ui.Number("Canvas height", size.Height, 360, 20000, v => size.Height = v, 80);
        var fields = Ui.Row(8, Ui.Text("Width"), width, Ui.Text("Height"), height, Ui.Text("pt", 11, 400, Ui.Secondary));
        var presets = new WrapPanel();
        foreach (var (name, w, h) in Sizes.Prepend(("This Display", display.Width, display.Height)))
        {
            var preset = Ui.Plain(name, () =>
            {
                size = (w, h);
                Done(size);
            });
            ToolTip.SetTip(preset, $"{w:0} × {h:0}");
            preset.Margin = new(0, 0, 6, 6);
            presets.Children.Add(preset);
        }
        var ok = Ui.Prominent(confirm, () =>
        {
            // Enter or a click takes what is typed, even before the field gives it up.
            if (double.TryParse(width.Text, out double w)) size.Width = Math.Clamp(w, 640, 20000);
            if (double.TryParse(height.Text, out double h)) size.Height = Math.Clamp(h, 360, 20000);
            Done(size);
        });
        Show(Box(480, Ui.Text(title, 15, 700), Ui.Text("Presets", 11, 600, Ui.Secondary), presets, Ui.Text("Custom", 11, 600, Ui.Secondary), fields,
            Buttons(Ui.Plain("Cancel", () => Done(null)), ok)), () => answer.TrySetResult(null));
        return answer.Task;
    }

    public void ShowPalette(IReadOnlyList<Command> commands)
    {
        var list = Ui.Column(2);
        var ready = commands.Where(c => c.CanRun).ToList();
        var shown = new List<Command>();
        int at = 0;
        void Run(Command command)
        {
            Close();
            command.Run();
        }
        void Refresh(string query)
        {
            shown = ready.Where(c => c.ShownTitle.Contains(query.Trim(), StringComparison.CurrentCultureIgnoreCase)
                || c.Keywords.Contains(query.Trim(), StringComparison.CurrentCultureIgnoreCase)).ToList();
            at = Math.Clamp(at, 0, Math.Max(0, shown.Count - 1));
            list.Children.Clear();
            for (int i = 0; i < shown.Count; i++)
            {
                var command = shown[i];
                var row = Ui.Button(Ui.Split(Ui.Row(10, Ui.Icon(command.Icon, 14, Ui.Secondary), Ui.Text(command.ShownTitle)),
                    Ui.Text(command.Keys?.ToString("p", null) ?? "", 11, 400, Ui.Tertiary)), () => Run(command), null, 7, i == at ? Ui.Selected : null);
                (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(10, 7));
                list.Children.Add(row);
            }
            if (shown.Count == 0) list.Children.Add(new Border { Padding = new(10), Child = Ui.Text("No results", 13, 400, Ui.Secondary) });
        }
        var search = Ui.Field("Command Palette", "", q => { at = 0; Refresh(q); }, "Search commands");
        search.AddHandler(KeyDownEvent, (_, e) =>
        {
            if (e.Key is Key.Down or Key.Up)
            {
                at += e.Key == Key.Down ? 1 : -1;
                Refresh(search.Text ?? "");
                if (at < list.Children.Count) list.Children[at].BringIntoView();
                e.Handled = true;
            }
            else if (e.Key == Key.Enter && at < shown.Count)
            {
                e.Handled = true;
                Run(shown[at]);
            }
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
        Refresh("");
        var box = Box(520, search, new ScrollViewer { Content = list, Height = 340 });
        box.Padding = new(12);
        Show(box, () => { });
        Dispatcher.UIThread.Post(() => search.Focus());
    }
}
