using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>The list of tiles on the left, with the modules in each.</summary>
public sealed class Sidebar : UserControl
{
    private readonly DashboardSession session;
    private readonly HealthCenter health;
    private readonly Action<Control> tileMenu;
    private readonly Action<TileGroupModel> editGroup;
    private readonly StackPanel list = Ui.Column(3);
    /// <summary>What's offline and what failed. Not shown while searching.</summary>
    private readonly Border live = new();
    private readonly TextBox search;
    private List<string> shown = [];
    /// <summary>The row clicked last, where a Shift-click's run starts.</summary>
    private string? lastClicked;

    public Sidebar(DashboardSession session, Action close, Action<Control> tileMenu, Action<TileGroupModel> editGroup, HealthCenter health)
    {
        (this.session, this.tileMenu, this.editGroup, this.health) = (session, tileMenu, editGroup, health);
        Width = 270;
        search = Ui.Field("Search tiles", "", _ => Refresh(), "Search");
        search.InnerLeftContent = new Border { Child = Ui.Icon(Icons.Search, 12, Ui.Secondary), Padding = new(8, 0, 0, 0) };
        var top = new Border
        {
            Padding = new(14, 12, 10, 10),
            Child = Ui.Column(10, Ui.Split(Ui.Text("Tiles", 15, 700), Ui.Disc(Icons.Sidebar, "Hide Sidebar", close, size: 28)), search),
        };
        DockPanel.SetDock(top, Dock.Top);
        Content = Ui.Glass(new DockPanel
        {
            Children = { top, new ScrollViewer { Content = new Border { Padding = new(8, 0, 8, 12), Child = Ui.Column(0, live, list) } } },
        });
        session.Changed += _ => { if (IsVisible) Refresh(); };
        live.Child = HealthPill.Section(health);
        health.Changed += () => live.Child = HealthPill.Section(health);
    }

    public void Refresh()
    {
        list.Children.Clear();
        shown = [];
        if (session.Tab is not { } tab) return;
        string query = search?.Text?.Trim() ?? "";
        live.Child = HealthPill.Section(health);
        live.IsVisible = query.Length == 0;
        int index = 0;
        foreach (var tile in tab.Tiles)
        {
            string name = TileTitle(tile, index++);
            var modules = tile.Modules;
            if (query.Length > 0 && !name.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                && !modules.Any(m => Inspector.ModuleTitle(m).Contains(query, StringComparison.CurrentCultureIgnoreCase))) continue;
            shown.Add(tile.Id);
            list.Children.Add(Row(tile, name, modules));
        }
        if (session.Groups is { Count: > 0 } groups)
        {
            list.Children.Add(new Border { Padding = new(10, 14, 10, 4), Child = Ui.Text("Groups", 11.5, 600, Ui.Secondary) });
            foreach (var group in groups.OrderBy(g => g.Name, StringComparer.CurrentCultureIgnoreCase)) list.Children.Add(GroupRow(group));
        }
        if (shown.Count > 0) return;
        list.Children.Insert(0, new Border
        {
            Padding = new(8), Child = query.Length > 0
                ? Ui.Column(3, Ui.Text("No results", 13, 500), Ui.Wrapped($"No tiles match “{query}”.", 11))
                : Ui.Text("No tiles", 13, 400, Ui.Secondary),
        });
    }

    /// <summary>The tile's name, or its place in the tab when it has none.</summary>
    public static string TileTitle(TileModel tile, int index) => tile.Name.Trim().Length > 0 ? tile.Name.Trim() : $"Tile {index + 1}";

    /// <summary>Ctrl adds or removes a tile, Shift takes the run from the last one clicked, and both add that run.</summary>
    private void Clicked(string id, KeyModifiers keys)
    {
        bool add = keys.HasFlag(KeyModifiers.Control);
        int from = lastClicked is null ? -1 : shown.IndexOf(lastClicked), to = shown.IndexOf(id);
        if (keys.HasFlag(KeyModifiers.Shift) && from >= 0 && to >= 0)
        {
            var run = shown.GetRange(Math.Min(from, to), Math.Abs(from - to) + 1);
            session.SelectTiles(add ? session.SelectedTileIds.Concat(run.Where(r => !session.IsSelected(r))) : run);
        }
        else if (add) session.ToggleTile(id);
        else session.SelectTile(id);
        lastClicked = id;
    }

    private Control GroupRow(TileGroupModel group)
    {
        var tiles = session.TilesIn(group);
        bool on = tiles.Count > 0 && tiles.All(session.IsSelected);
        var dot = new Border { Width = 8, Height = 8, CornerRadius = new(4), Background = group.Color.ToBrush(), VerticalAlignment = VerticalAlignment.Center };
        var name = Ui.Text(group.Name, 13, 500);
        int presses = 0;
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var row = Ui.Button(Ui.Row(10, dot, Ui.Column(2, name, Ui.Text(tiles.Count == 1 ? "1 tile" : $"{tiles.Count} tiles", 11, 400, Ui.Secondary))),
            () =>
            {
                session.SelectGroup(group);
                if (presses == 2) editGroup(group);
            }, null, 8, on ? new SolidColorBrush(Ui.AccentColor, 0.28) : null);
        // Selecting rebuilds the rows, so a double-click is told by the press's own count.
        row.AddHandler(PointerPressedEvent, (_, e) => presses = e.ClickCount, RoutingStrategies.Tunnel);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(10, 7));
        AutomationProperties.SetName(row, group.Name);
        MenuItem Item(string title, Action action)
        {
            var item = new MenuItem { Header = title, IsEnabled = session.CanEdit };
            item.Click += (_, _) => action();
            return item;
        }
        row.ContextMenu = new ContextMenu { Items = { Item("Edit Group", () => editGroup(group)), new Separator(), Item("Delete Group", () => session.DeleteGroup(group.Id)) } };
        return row;
    }

    private Control Row(TileModel tile, string name, IReadOnlyList<ModuleModel> modules)
    {
        bool on = session.IsSelected(tile.Id);
        var title = Ui.Text(name, 13, 500, tile.IsHidden ? Ui.Secondary : null);
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var words = Ui.Column(2, title);
        foreach (var module in modules)
        {
            var line = Ui.Text(Inspector.ModuleTitle(module), 11, 400, Ui.Secondary);
            line.TextTrimming = TextTrimming.CharacterEllipsis;
            words.Children.Add(Ui.Row(6, Ui.Icon(ModuleCatalog.Icon(module.Type), 10, Ui.Tertiary), line));
        }
        var keys = KeyModifiers.None;
        var row = Ui.Button(words, () => Clicked(tile.Id, keys), null, 8, on ? new SolidColorBrush(Ui.AccentColor, 0.28) : null);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(10, 7));
        AutomationProperties.SetName(row, name);
        // A click doesn't say which keys were held, so they're read as the button is let go, just before it.
        row.AddHandler(PointerReleasedEvent, (_, e) => keys = e.KeyModifiers, RoutingStrategies.Tunnel);
        row.ContextRequested += (_, e) =>
        {
            e.Handled = true;
            if (!session.IsSelected(tile.Id)) session.SelectTile(tile.Id);
            tileMenu(this);
        };
        return Ui.Split(row, Ui.Glyph(tile.IsHidden ? Icons.EyeOff : Icons.Eye, tile.IsHidden ? $"Show {name}" : $"Hide {name}",
            () => session.SetTilesHidden(on ? session.SelectedTileIds : [tile.Id], !tile.IsHidden), Ui.Tertiary));
    }
}
