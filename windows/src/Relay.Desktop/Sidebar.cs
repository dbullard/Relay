using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The list of tiles on the left, with the modules in each.</summary>
public sealed class Sidebar : UserControl
{
    private readonly DashboardSession session;
    private readonly Action<Control> tileMenu;
    private readonly StackPanel list = Ui.Column(3);
    private readonly TextBox search;

    public Sidebar(DashboardSession session, Action close, Action<Control> tileMenu)
    {
        (this.session, this.tileMenu) = (session, tileMenu);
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
            Children = { top, new ScrollViewer { Content = new Border { Padding = new(8, 0, 8, 12), Child = list } } },
        });
        session.Changed += _ => { if (IsVisible) Refresh(); };
    }

    public void Refresh()
    {
        list.Children.Clear();
        if (session.Tab is not { } tab) return;
        string query = search?.Text?.Trim() ?? "";
        int index = 0;
        foreach (var tile in tab.Tiles)
        {
            string name = tile.Name.Trim().Length > 0 ? tile.Name.Trim() : $"Tile {index + 1}";
            index++;
            var modules = tile.Modules;
            if (query.Length > 0 && !name.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                && !modules.Any(m => Inspector.ModuleTitle(m).Contains(query, StringComparison.CurrentCultureIgnoreCase))) continue;
            list.Children.Add(Row(tile, name, modules));
        }
        if (list.Children.Count > 0) return;
        list.Children.Add(new Border
        {
            Padding = new(8), Child = query.Length > 0
                ? Ui.Column(3, Ui.Text("No results", 13, 500), Ui.Wrapped($"No tiles match “{query}”.", 11))
                : Ui.Text("No tiles", 13, 400, Ui.Secondary),
        });
    }

    private Control Row(TileModel tile, string name, IReadOnlyList<ModuleModel> modules)
    {
        bool on = Json.SameId(session.SelectedTileId, tile.Id);
        var title = Ui.Text(name, 13, 500, tile.IsHidden ? Ui.Secondary : null);
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var words = Ui.Column(2, title);
        foreach (var module in modules)
        {
            var line = Ui.Text(Inspector.ModuleTitle(module), 11, 400, Ui.Secondary);
            line.TextTrimming = TextTrimming.CharacterEllipsis;
            words.Children.Add(Ui.Row(6, Ui.Icon(ModuleCatalog.Icon(module.Type), 10, Ui.Tertiary), line));
        }
        var row = Ui.Button(words, () =>
        {
            if (!tile.IsHidden) session.SelectTile(tile.Id);
        }, null, 8, on ? new SolidColorBrush(Ui.AccentColor, 0.28) : null);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(10, 7));
        AutomationProperties.SetName(row, name);
        row.ContextRequested += (_, e) =>
        {
            e.Handled = true;
            session.SelectTile(tile.Id);
            tileMenu(this);
        };
        return Ui.Split(row, Ui.Glyph(tile.IsHidden ? Icons.EyeOff : Icons.Eye, tile.IsHidden ? $"Show {name}" : $"Hide {name}",
            () => session.SetTileHidden(tile.Id, !tile.IsHidden), Ui.Tertiary));
    }
}
