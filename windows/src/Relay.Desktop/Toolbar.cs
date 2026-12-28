using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>One thing the person can do, shared by the toolbar's menu, its shortcut and the command palette.</summary>
public sealed record Command(
    string Title, string Icon, Action Run, KeyGesture? Keys = null, Func<bool>? Enabled = null, Func<bool>? Checked = null, bool InMenu = true)
{
    /// <summary>Draws a line above this one in the menu.</summary>
    public bool StartsGroup { get; init; }
    /// <summary>The submenu this is in, such as "Arrange" or "Arrange/Align".</summary>
    public string? Submenu { get; init; }
    /// <summary>A shorter name for inside its submenu.</summary>
    public string? MenuTitle { get; init; }
    /// <summary>A title that depends on the selection, such as "Delete 3 Tiles".</summary>
    public Func<string>? Label { get; init; }
    /// <summary>Other words the command palette finds it by.</summary>
    public string Keywords { get; init; } = "";
    public string ShownTitle => Label?.Invoke() ?? Title;
    public bool CanRun => Enabled?.Invoke() ?? true;

    public MenuItem MenuItem()
    {
        var item = new MenuItem
        {
            Header = MenuTitle ?? ShownTitle, InputGesture = Keys, IsEnabled = CanRun,
            Icon = Checked?.Invoke() == true ? Ui.Icon(Icons.Check, 13) : Ui.Icon(Icon, 13, Ui.Secondary),
        };
        item.Click += (_, _) => Run();
        return item;
    }

    /// <summary>Adds commands to a menu, making the submenus they name. A submenu with nothing to run in it is dimmed.</summary>
    public static void Fill(ItemCollection menu, IEnumerable<Command> commands)
    {
        var submenus = new Dictionary<string, MenuItem>();
        foreach (var command in commands)
        {
            var into = menu;
            string path = "";
            foreach (string name in command.Submenu?.Split('/') ?? [])
            {
                path += "/" + name;
                if (!submenus.TryGetValue(path, out var submenu))
                {
                    submenus[path] = submenu = new MenuItem { Header = name, IsEnabled = false };
                    into.Add(submenu);
                }
                submenu.IsEnabled |= command.CanRun;
                into = submenu.Items;
            }
            if (command.StartsGroup) into.Add(new Separator());
            into.Add(command.MenuItem());
        }
    }
}

/// <summary>The floating bar at the top.</summary>
public sealed class Toolbar : UserControl
{
    public sealed record State(bool SidebarOpen, bool InspectorOpen, bool AutomationShown);
    public sealed record Actions(
        Action ToggleSidebar, Action ToggleInspector, Action NewTab, Action ToggleLive, Action<int> RenameTab, Action<int> DeleteTab, Action CanvasSize, Action TabSettings, SharingUi Sharing, AutomationRunner Runner, Action<bool> ShowAutomation, HealthCenter Health);

    private readonly DashboardSession session;
    private readonly IReadOnlyList<Command> commands;
    private readonly Actions actions;
    private readonly Func<State> state;
    private readonly Automations automations;
    private readonly HealthPill health;
    private readonly Dictionary<LearnTarget, Control> targets = [];

    public Toolbar(DashboardSession session, IReadOnlyList<Command> commands, Actions actions, Func<State> state, Automations automations)
    {
        (this.session, this.commands, this.actions, this.state, this.automations) = (session, commands, actions, state, automations);
        health = new(actions.Health);
        session.Changed += _ => Refresh();
        Refresh();
    }

    /// <summary>A control that Learn Relay can point at. Each redraw of the toolbar makes new ones.</summary>
    public Control? Find(LearnTarget target) => targets.GetValueOrDefault(target);

    public void Refresh()
    {
        var now = state();
        Button Mode(string name, string tip, bool automation)
        {
            bool on = now.AutomationShown == automation;
            var button = Ui.Button(Ui.Text(name, 12.5, on ? 600 : 500, null), () => actions.ShowAutomation(automation), tip, 17, on ? Ui.Selected : null);
            (button.Height, button.Padding, button.IsEnabled) = (34, new(13, 0), session.IsOpen);
            AutomationProperties.SetName(button, name);
            AutomationProperties.SetItemStatus(button, on ? "Selected" : "");
            return button;
        }
        var modes = new Border { Child = Ui.Row(0, Mode("Canvas", "Canvas View (Ctrl+1)", false), Mode("Automation", "Automation View (Ctrl+2)", true)), Background = Ui.Fill, CornerRadius = new(18), Padding = new(1), VerticalAlignment = VerticalAlignment.Center };

        var undo = Ui.Disc(Icons.Undo, session.UndoName is { } u ? $"Undo {u} (Ctrl+Z)" : "Undo (Ctrl+Z)", session.Undo);
        var redo = Ui.Disc(Icons.Redo, session.RedoName is { } r ? $"Redo {r} (Ctrl+Y)" : "Redo (Ctrl+Y)", session.Redo);
        undo.IsEnabled = session.UndoName is not null && !session.IsLive;
        redo.IsEnabled = session.RedoName is not null && !session.IsLive;

        var tabs = Ui.Row(4);
        if (session.File is { } file)
            for (int i = 0; i < file.Tabs.Count; i++) tabs.Children.Add(Tab(file, i));
        var strip = new ScrollViewer
        {
            Content = tabs, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center,
        };
        strip.PointerWheelChanged += (_, e) =>
        {
            strip.Offset = strip.Offset.WithX(strip.Offset.X - (e.Delta.Y + e.Delta.X) * 50);
            e.Handled = true;
        };

        var live = Ui.Button(Ui.Row(7, Ui.Icon(Icons.Play, 11, Ui.Red, filled: true), Ui.Text("Live", 12.5, 600)), actions.ToggleLive,
            session.IsLive ? "Exit Live Mode (Ctrl+L)" : "Enter Live Mode (Ctrl+L)", 18, session.IsLive ? Ui.Selected : Ui.White(0.05));
        (live.Height, live.Padding, live.BorderBrush, live.BorderThickness, live.IsEnabled) = (36, new(14, 0), Ui.White(0.08), new(1), session.IsOpen);

        var newTab = Ui.Disc(Icons.NewTab, "New Tab (Ctrl+T)", actions.NewTab);
        newTab.IsEnabled = session.IsOpen && !session.IsLive;
        var more = Ui.Disc(Icons.More, "More", () => { });
        Ui.OpensMenu(more, FillMenu);

        var left = Ui.Row(8, Ui.Disc(Icons.Sidebar, now.SidebarOpen ? "Hide Sidebar" : "Show Sidebar", actions.ToggleSidebar, now.SidebarOpen),
            modes, Ui.Divider(true), undo, redo);
        var inspector = Ui.Disc(Icons.Inspector, now.InspectorOpen ? "Hide Inspector" : "Show Inspector", actions.ToggleInspector, now.InspectorOpen);
        var right = Ui.Row(8, newTab, actions.Sharing.OtherComputersButton(), AutomationControls.PauseButton(automations), live, more, inspector);
        (targets[LearnTarget.Views], targets[LearnTarget.Tabs], targets[LearnTarget.LiveMode], targets[LearnTarget.InspectorButton]) = (modes, tabs, live, inspector);
        if (RunnerBadge.For(actions.Runner, session.IsLive) is { } badge) right.Children.Insert(right.Children.IndexOf(live), badge);
        (health.Parent as Panel)?.Children.Remove(health);
        // For light or dark, which may have changed.
        health.Refresh();
        right.Children.Insert(right.Children.IndexOf(live), health);
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 12, Margin = new(14, 8), Children = { left, strip, right } };
        Grid.SetColumn(strip, 1);
        Grid.SetColumn(right, 2);
        Content = Ui.Glass(grid, 27);
    }

    private void FillMenu(MenuFlyout menu)
    {
        menu.Items.Clear();
        Command.Fill(menu.Items, commands.Where(c => c.InMenu));
    }

    private Button Tab(DashboardFile file, int index)
    {
        var tab = file.Tabs[index];
        bool on = index == session.TabIndex;
        var name = Ui.Text(tab.Name.Length > 0 ? tab.Name : $"Tab {index + 1}", 12.5, on ? 600 : 500, on ? Ui.Primary : Ui.Secondary);
        (name.MaxWidth, name.TextTrimming) = (180, TextTrimming.CharacterEllipsis);
        var content = Ui.Row(7, name);
        if (actions.Sharing.Badge(tab) is { } badge)
        {
            content.Children.Insert(0, Ui.Icon(badge.Icon, 11, badge.Color));
            if (badge.Text is { } words) content.Children.Add(Ui.Text(words, 10.5, 500, badge.Color));
        }
        if (on)
        {
            var (w, h) = file.CanvasSize(tab);
            var size = Ui.Text($"{w:N0}×{h:N0}", 10.5, 400, Ui.Tertiary);
            size.FontFeatures = FontFeatureCollection.Parse("tnum");
            content.Children.Add(size);
            if (file.Tabs.Count > 1 && session.CanEdit) content.Children.Add(Ui.Glyph(Icons.Close, "Delete Tab", () => actions.DeleteTab(index), size: 9));
        }
        var pill = Ui.Button(content, () => session.SelectTab(index), null, 15, on ? Ui.Selected : null);
        (pill.Height, pill.Padding) = (30, new(12, 0));
        AutomationProperties.SetName(pill, name.Text!);
        pill.DoubleTapped += (_, _) => actions.RenameTab(index);
        MenuItem Item(string title, Action action, bool enabled = true)
        {
            var item = new MenuItem { Header = title, IsEnabled = enabled };
            item.Click += (_, _) => action();
            return item;
        }
        bool editable = !tab.IsMirror && !session.IsViewOnly(tab) && !session.IsLive;
        if (actions.Sharing.Badge(tab) is { } shared) ToolTip.SetTip(pill, shared.Tip);
        pill.ContextMenu = new ContextMenu
        {
            Items =
            {
                Item("Rename Tab…", () => actions.RenameTab(index), editable),
                Item("Canvas Size…", () => { session.SelectTab(index); actions.CanvasSize(); }, editable),
                Item("Tab Settings…", () => { session.SelectTab(index); actions.TabSettings(); }, editable),
                new Separator(),
                Item("Delete Tab", () => actions.DeleteTab(index), editable && file.Tabs.Count > 1),
            },
        };
        int at = 3;
        foreach (var item in actions.Sharing.TabMenu(tab, index)) pill.ContextMenu.Items.Insert(at++, item);
        return pill;
    }
}
