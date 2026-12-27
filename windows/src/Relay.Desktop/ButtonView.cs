using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Automation;

namespace Relay.Desktop;

/// <summary>What one button is doing. Kept apart from its view, which is made again on every edit and when Live Mode starts.</summary>
public sealed class ButtonState
{
    public bool IsOn { get; set; }
    public int Running { get; set; }
    public DateTime CoolsUntil { get; set; }

    /// <summary>How the last press went, while that shows. Null when it doesn't.</summary>
    public bool? Result { get; set; }

    /// <summary>Why the last press failed. Stays until it's dismissed or the button is pressed again.</summary>
    public string? Error { get; set; }
    public int Presses { get; set; }
}

/// <summary>Runs presses of Button tiles.</summary>
public sealed class ButtonPresses(DashboardSession session, AutomationRuntime runtime)
{
    private readonly Dictionary<string, ButtonState> states = new(StringComparer.OrdinalIgnoreCase);

    public event Action<string>? Changed;

    /// <summary>Waits between a button's commands. Tests skip it.</summary>
    public Func<TimeSpan, Task> Wait { get; init; } = Task.Delay;

    /// <summary>Passes a press on another computer's tab to that computer. Null when it's this one's own. The answer is what went wrong, or null.</summary>
    public Func<string, ButtonModel, int, Task<string?>?>? PressElsewhere { get; set; }

    public ButtonState State(string buttonId) => states.TryGetValue(buttonId, out var state) ? state : states[buttonId] = new();
    public void Clear() => states.Clear();

    public void Dismiss(string buttonId)
    {
        State(buttonId).Error = null;
        Changed?.Invoke(buttonId);
    }

    public async Task Press(string moduleId, ButtonModel button, int buttonCount)
    {
        var state = State(button.Id);
        var file = session.File;
        int press = ++state.Presses;
        if (button.Behavior.Str("interactionMode") == "toggle") state.IsOn = !state.IsOn;
        // Its own commands and the automations linked to it both start now.
        var runs = new List<Task<string?>>();
        if (PressElsewhere?.Invoke(moduleId, button, buttonCount) is { } elsewhere) runs.Add(elsewhere);
        else _ = runtime.Press(moduleId, button.Id, buttonCount);
        // Read once, so turning Sandbox Mode off can't send the rest of this press.
        bool isSandboxed = AutomationSandbox.Shared.IsOn;
        if (button.Cooldown > 0)
        {
            state.CoolsUntil = DateTime.Now.AddSeconds(button.Cooldown);
            DispatcherTimer.RunOnce(() => Changed?.Invoke(button.Id), TimeSpan.FromSeconds(button.Cooldown + 0.05));
        }
        (state.Result, state.Error) = (null, null);
        state.Running++;
        Changed?.Invoke(button.Id);

        // One that has to wait for an answer doesn't hold up the next.
        for (int i = 0; i < button.Actions.Count; i++)
        {
            if (i > 0 && button.CommandDelay > 0) await Wait(TimeSpan.FromMilliseconds(button.CommandDelay));
            // Another dashboard was opened while this waited, so the rest isn't wanted.
            if (session.File != file) break;
            runs.Add(runtime.RunButton(button.Actions[i].Obj("action") ?? [], isSandboxed));
        }
        string failure = string.Join('\n', (await Task.WhenAll(runs)).OfType<string>());
        state.Running--;
        (state.Result, state.Error) = (failure.Length == 0, failure.Length == 0 ? null : failure);
        Changed?.Invoke(button.Id);

        // With the badge off, a button that follows its last result keeps it until the next press.
        if (!button.ShowsResultBadge && button.StateSource is "success" or "failure") return;
        DispatcherTimer.RunOnce(() =>
        {
            if (state.Presses != press) return;
            state.Result = null;
            Changed?.Invoke(button.Id);
        }, TimeSpan.FromSeconds(Math.Clamp(button.Feedback.Num("resultBadgeDurationSeconds") ?? 1.5, 0.25, 60)));
    }
}

/// <summary>A Button tile: rows of equal buttons that fill it.</summary>
public sealed class ButtonView : Grid
{
    private readonly ModuleContext context;
    private readonly Dictionary<string, Action> refresh = new(StringComparer.OrdinalIgnoreCase);

    public ButtonView(ModuleModel module, TileModel tile, ModuleContext context)
    {
        this.context = context;
        var group = new ButtonGroup(module);
        var buttons = group.Buttons;
        if (buttons.Count == 0)
        {
            Children.Add(ModuleViews.Unavailable("No buttons", "Add a button in the inspector."));
            return;
        }
        int columns = Math.Min(group.Columns ?? buttons.Count, buttons.Count), rows = (buttons.Count + columns - 1) / columns;
        for (int i = 0; i < columns; i++) ColumnDefinitions.Add(new(1, GridUnitType.Star));
        for (int i = 0; i < rows; i++) RowDefinitions.Add(new(1, GridUnitType.Star));
        ColumnSpacing = RowSpacing = group.Style("buttonSpacing", 8);
        for (int i = 0; i < buttons.Count; i++)
        {
            var face = Face(module.Id, buttons[i], buttons.Count, group, tile);
            SetRow(face, i / columns);
            SetColumn(face, i % columns);
            Children.Add(face);
        }
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        context.Automations.Buttons.Changed += OnChanged;
        // Starting and stopping SPL logging is saved there.
        context.Gear.Connections.Changed += Refresh;
        Refresh();
    }

    private void Refresh()
    {
        foreach (var update in refresh.Values) update();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        context.Automations.Buttons.Changed -= OnChanged;
        context.Gear.Connections.Changed -= Refresh;
        base.OnDetachedFromVisualTree(e);
    }

    private void OnChanged(string id)
    {
        if (refresh.TryGetValue(id, out var update)) update();
    }

    private static readonly Color Orange = Color.FromRgb(0xFF, 0x9F, 0x0A), Green = Color.FromRgb(0x30, 0xD1, 0x58), Red = Color.FromRgb(0xFF, 0x45, 0x3A);

    private Panel Face(string moduleId, ButtonModel button, int count, ButtonGroup group, TileModel tile)
    {
        var presses = context.Automations.Buttons;
        var titleColor = button.Color("titleColor", RelayColor.White);
        var label = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Center };
        double sides = group.Style("horizontalPadding", 12), ends = group.Style("verticalPadding", 10);
        var fitted = new Viewbox { Child = label, StretchDirection = StretchDirection.DownOnly, Margin = new(sides, ends), HorizontalAlignment = ModuleViews.Horizontal(tile.TextJustification) };
        var note = OnBlack.Text("", 10, 500, titleColor.Faded(0.75).ToBrush());
        (note.HorizontalAlignment, note.VerticalAlignment, note.Margin, note.TextTrimming) = (HorizontalAlignment.Center, VerticalAlignment.Bottom, new(6, 0, 6, 5), TextTrimming.CharacterEllipsis);
        var corner = new ContentControl { HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new(0, 7, 8, 0), IsHitTestVisible = false };
        var press = OnBlack.Button(new Panel { Children = { fitted, note, corner } }, () => Pressed(moduleId, button, count), null, group.Style("cornerRadius", 12));
        (press.Padding, press.HorizontalAlignment, press.VerticalAlignment, press.HorizontalContentAlignment, press.VerticalContentAlignment) =
            (default, HorizontalAlignment.Stretch, VerticalAlignment.Stretch, HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
        press.RenderTransformOrigin = RelativePoint.Center;
        if (button.Feedback.Bool("animatePress") ?? true)
            press.PropertyChanged += (_, e) => { if (e.Property == Button.IsPressedProperty) press.RenderTransform = press.IsPressed ? new ScaleTransform(0.96, 0.96) : null; };
        var warning = OnBlack.Glyph(Icons.Warning, "Action failed", () => { }, OnBlack.Red, 15);
        (warning.HorizontalAlignment, warning.VerticalAlignment, warning.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new(3));
        var face = new Panel { Children = { press, warning } };
        face.SizeChanged += (_, _) => { label.MaxWidth = Math.Max(20, face.Bounds.Width - sides * 2); Show(); };
        refresh[button.Id] = Show;
        Show();
        return face;

        void Show()
        {
            var state = presses.State(button.Id);
            bool running = state.Running > 0, active = IsActive(button, state);
            string? why = button.Unavailable(context.IsLive, active, running, state.CoolsUntil > DateTime.Now);
            var background = button.Color("backgroundColor", ButtonModel.UsualBackground);
            var (fill, edge, width) = state.Result switch
            {
                false => ((IBrush)new SolidColorBrush(Red, 0.22), (IBrush)new SolidColorBrush(Red, 0.85), 1.5),
                _ when running && button.ShowsRunning => (new SolidColorBrush(Orange, 0.18), new SolidColorBrush(Orange, 0.72), 1.5),
                true => (new SolidColorBrush(Green, 0.20), new SolidColorBrush(Green, 0.78), 1.5),
                _ when active => (background.Faded(Math.Min(1, background.Alpha + 0.18)).ToBrush(), titleColor.Faded(0.75).ToBrush(), 1.5),
                _ => (background.ToBrush(), button.Color("borderColor", ButtonModel.UsualBorder).ToBrush(), 1),
            };
            (press.Background, press.BorderBrush, press.BorderThickness) = (fill, edge, new(width));
            press.IsEnabled = why is null;
            // Local, so it wins over the usual look of a disabled button.
            press.Opacity = why is null || why is "Running" ? 1 : 0.55;
            string title = button.TitleFor(active);
            AutomationProperties.SetName(press, title.Length > 0 ? title : "Button");
            AutomationProperties.SetHelpText(press, why ?? "");
            label.Content = Label(button, active, title, titleColor, tile);
            (note.Text, note.IsVisible) = (why ?? "", why is not null and not "Running" && face.Bounds.Height >= 58);
            warning.IsVisible = state.Error is not null;
            if (state.Error is { } error) warning.Flyout = Explain(error, () => presses.Dismiss(button.Id));
            corner.Content = state.Error is not null ? null : Badge(button, state, active, running, face.Bounds.Height >= 64 && face.Bounds.Width >= 90);
        }
    }

    private static Flyout Explain(string error, Action dismiss)
    {
        var flyout = new Flyout();
        var column = OnBlack.Column(10, OnBlack.Text("Action failed", 13, 700), OnBlack.Wrapped(error, 12), OnBlack.Row(8, OnBlack.Plain("Close", flyout.Hide), OnBlack.Plain("Dismiss Warning", () =>
        {
            flyout.Hide();
            dismiss();
        })));
        column.MaxWidth = 300;
        flyout.Content = column;
        return flyout;
    }

    private static StackPanel Label(ButtonModel button, bool active, string title, RelayColor titleColor, TileModel tile)
    {
        double size = tile.TextFontSize ?? 16;
        var align = ModuleViews.Horizontal(tile.TextJustification);
        bool above = button.Icon.Str("placement") == "top";
        var words = OnBlack.Column(4);
        words.VerticalAlignment = VerticalAlignment.Center;
        TextBlock Line(string text, double fontSize, int weight, RelayColor color) => new()
        {
            Text = TextStyle.Capitalize(text, tile.TextCapitalization), FontSize = fontSize, FontWeight = (FontWeight)weight, Foreground = color.ToBrush(), HorizontalAlignment = align,
            TextAlignment = ModuleViews.Alignment(tile.TextJustification), TextWrapping = TextWrapping.WrapWithOverflow,
        };
        if (title.Length > 0) words.Children.Add(Line(title, size, tile.TextWeight(600), titleColor));
        if (button.SubtitleFor(active) is { Length: > 0 } subtitle) words.Children.Add(Line(subtitle, Math.Max(10, size * 0.75), 400, button.Color("subtitleColor", ButtonModel.UsualSubtitle)));
        var label = above ? OnBlack.Column(8) : OnBlack.Row(10);
        if (button.Symbol(active) is { } symbol)
        {
            var icon = OnBlack.Icon(NodeIcons.Symbol(symbol), Math.Clamp(button.Icon.Num("size") ?? 18, 6, 200), button.Color("iconColor", titleColor).ToBrush(), active);
            if (above) icon.HorizontalAlignment = align;
            label.Children.Add(icon);
        }
        if (words.Children.Count > 0) label.Children.Add(words);
        return label;
    }

    private bool IsActive(ButtonModel button, ButtonState state) => button.StateSource switch
    {
        "liveMode" => context.IsLive, "splLogging" => context.Gear.SplLogging.IsLogging, "toggle" => state.IsOn, "running" => state.Running > 0, "error" => state.Error is not null, "success" => state.Result == true,
        "failure" => state.Result == false, "selectedTab" => context.Automations.Session.TabIndex + 1 == (button.State.Int("selectedTabIndex") ?? 1), _ => false,
    };

    private static Control? Badge(ButtonModel button, ButtonState state, bool active, bool running, bool hasRoom)
    {
        if (state.Result is { } worked && button.ShowsResultBadge) return Capsule(worked ? "Done" : "Failed", worked ? Green : Red, hasRoom);
        if (running && button.ShowsRunning && button.StateSource != "running") return OnBlack.Icon(Icons.Refresh, 13, new SolidColorBrush(Orange));
        if (button.StateSource == "none" || button.State.Bool("showsBadge") == false) return null;
        var (text, color) = button.StateSource switch
        {
            "liveMode" => (active ? "LIVE" : "OFF", Red), "splLogging" => (active ? "REC" : "IDLE", Red), "toggle" => (active ? "ON" : "OFF", Green),
            "running" => (active ? "BUSY" : "IDLE", Orange), "error" => (active ? "Error" : "", Red), "success" => (active ? "Done" : "", Green),
            "failure" => (active ? "Failed" : "", Red), "selectedTab" => (active ? $"TAB {button.State.Int("selectedTabIndex") ?? 1}" : "OFF", OnBlack.AccentColor), _ => ("", Red),
        };
        return text.Length == 0 ? null : Capsule(text, active ? color : Colors.Gray, hasRoom);
    }

    /// <summary>In a small button the words would cover the label, so there it's just a dot.</summary>
    private static Control Capsule(string text, Color color, bool hasRoom) => hasRoom
        ? new Border { Child = OnBlack.Text(text, 9, 700, Brushes.White), Padding = new(6, 2), CornerRadius = new(8), Background = new SolidColorBrush(color, 0.75) }
        : new Ellipse { Width = 8, Height = 8, Fill = new SolidColorBrush(color) };

    private async void Pressed(string moduleId, ButtonModel button, int count)
    {
        if (button.Behavior.Bool("requiresConfirmation") == true
            && !await context.Confirm(button.Question, button.Behavior.Str("confirmationMessage")?.Trim() ?? "", "Run")) return;
        await context.Automations.Buttons.Press(moduleId, button, count);
    }
}
