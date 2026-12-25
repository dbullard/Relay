using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Relay.Desktop;

/// <summary>The Add Module window: categories on the left, modules on the right.</summary>
public sealed class ModulePicker : Border
{
    private readonly Action<JsonObject> pick;
    private readonly Func<string, string?>? full;
    private readonly StackPanel categories = Ui.Column(2), list = Ui.Column(8);
    private readonly TextBox search;
    private string? category;

    /// <param name="full">Why a kind of module can't be added again, or null when it can.</param>
    public ModulePicker(Action<JsonObject> pick, Action close, Func<string, string?>? full = null)
    {
        (this.pick, this.full) = (pick, full);
        (Width, Height, CornerRadius, Background, BorderBrush, BorderThickness, ClipToBounds) =
            (620, 560, new(12), Ui.Solid, Ui.Hairline, new(1), true);
        search = Ui.Field("Search modules", "", _ => Refresh(), "Search modules");
        search.InnerLeftContent = new Border { Child = Ui.Icon(Icons.Search, 13, Ui.Secondary), Padding = new(8, 0, 0, 0) };
        var top = new Border
        {
            Padding = new(14, 12), BorderBrush = Ui.Hairline, BorderThickness = new(0, 0, 0, 1),
            Child = Ui.Split(search, Ui.Disc(Icons.Close, "Close", close, size: 26)),
        };
        DockPanel.SetDock(top, Dock.Top);
        var side = new Border { Width = 210, Padding = new(8), BorderBrush = Ui.Hairline, BorderThickness = new(0, 0, 1, 0), Child = categories };
        DockPanel.SetDock(side, Dock.Left);
        Child = new DockPanel { Children = { top, side, new ScrollViewer { Content = new Border { Padding = new(16, 12), Child = list } } } };
        Refresh();
        AttachedToVisualTree += (_, _) => Dispatcher.UIThread.Post(() => search.Focus());
    }

    private void Refresh()
    {
        categories.Children.Clear();
        categories.Children.Add(CategoryRow("All", null, null));
        categories.Children.Add(new Border { Child = Ui.Text("Categories", 11, 400, Ui.Secondary), Padding = new(8, 8, 0, 4) });
        foreach (var (name, icon) in ModuleCatalog.Categories) categories.Children.Add(CategoryRow(name, name, icon));

        list.Children.Clear();
        string query = search?.Text?.Trim() ?? "";
        // The Mac's order, but with what can be added here ahead of what can't yet.
        foreach (var (name, icon) in ModuleCatalog.Categories.OrderByDescending(c => ModuleCatalog.Items.Any(i => i.Category == c.Name && i.Create is not null)))
        {
            if (category is not null && category != name) continue;
            var items = ModuleCatalog.Items.Where(i => i.Category == name && (query.Length == 0
                || i.Title.Contains(query, StringComparison.CurrentCultureIgnoreCase)
                || i.Subtitle.Contains(query, StringComparison.CurrentCultureIgnoreCase)))
                .OrderByDescending(i => i.Create is not null).ToList();
            if (items.Count == 0) continue;
            var header = Ui.Row(6, Ui.Icon(icon, 12, Ui.Secondary), Ui.Text(name, 11, 600, Ui.Secondary));
            header.Margin = new(0, list.Children.Count == 0 ? 0 : 12, 0, 0);
            list.Children.Add(header);
            foreach (var item in items) list.Children.Add(ItemRow(item));
        }
        if (list.Children.Count == 0) list.Children.Add(Ui.Text("No results", 13, 400, Ui.Secondary));
    }

    private Button CategoryRow(string name, string? value, string? icon)
    {
        bool on = category == value;
        Control label = Ui.Text(name, 13, 500);
        if (icon is not null) label = Ui.Row(10, Ui.Icon(icon, 14, Ui.Secondary), label);
        var row = Ui.Button(Ui.Split(label, on ? Ui.Icon(Icons.Check, 13, Ui.Secondary) : new Panel()), () =>
        {
            category = value;
            Refresh();
        }, null, 7, on ? Ui.Selected : null);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(8, 7));
        return row;
    }

    private Button ItemRow(CatalogItem item)
    {
        string? limit = full?.Invoke(item.Type);
        bool ready = item.Create is not null && limit is null;
        var title = Ui.Row(8, Ui.Text(item.Title, 13, 600));
        if (item.IsPreview) title.Children.Add(new Border { Child = Ui.Text("PREVIEW", 8.5, 700, Ui.Secondary), Padding = new(5, 2), CornerRadius = new(5), Background = Ui.Fill, VerticalAlignment = VerticalAlignment.Center });
        var words = Ui.Column(1, title, Ui.Text(limit ?? (ready ? item.Subtitle : "Not on Windows yet"), 11, 400, Ui.Secondary));
        ((TextBlock)words.Children[1]).TextTrimming = TextTrimming.CharacterEllipsis;
        var row = Ui.Button(Ui.Split(Ui.Row(12, Ui.Icon(item.Icon, 16), words), Ui.Icon(Icons.Plus, 14, Ui.Secondary)),
            () => pick(item.Create!()), null, 9, Ui.Fill);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding, row.BorderBrush, row.BorderThickness, row.IsEnabled) =
            (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(12, 8), Ui.Hairline, new(1), ready);
        return row;
    }
}
