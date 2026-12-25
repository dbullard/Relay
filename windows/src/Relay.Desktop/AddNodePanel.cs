using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core.Automation;

namespace Relay.Desktop;

/// <summary>The Add Node window: categories on the left, nodes on the right, all of it workable from the keyboard.</summary>
public sealed class AddNodePanel : Border
{
    private const int RecentLimit = 4;
    private static readonly (NodeCategory Category, string Name)[] Categories =
    [
        (NodeCategory.Actions, "Actions"), (NodeCategory.Destinations, "Destinations"), (NodeCategory.Sources, "Sources"), (NodeCategory.Triggers, "Triggers"),
        (NodeCategory.Utility, "Utility"),
    ];

    private readonly AppSettings settings;
    private readonly PendingLink? link;
    private readonly Action<string> pick;
    private readonly StackPanel side = Ui.Column(2), list = Ui.Column(4);
    private readonly List<(NodeKind Kind, Button Row)> rows = [];
    private NodeCategory? category;
    private string query = "";
    private int highlighted;

    public AddNodePanel(AppSettings settings, PendingLink? link, Action<string> pick, Action close)
    {
        (this.settings, this.link, this.pick) = (settings, link, pick);
        (Width, CornerRadius, Background, BorderBrush, BorderThickness, ClipToBounds) = (660, new(14), Ui.Solid, Ui.Hairline, new(1), true);
        var titles = Ui.Column(2, Ui.Text("Add Node", 14, 700));
        if (link is not null) titles.Children.Add(Ui.Text($"Links from {link.Name}", 11, 400, Ui.Secondary));
        var top = new Border { Padding = new(16, 12), Child = Ui.Split(Ui.Row(10, Ui.Icon(Icons.Grid, 16, Ui.Secondary), titles), Ui.Glyph(Icons.Close, "Close", close, size: 12)) };
        var search = Ui.Field("Search nodes", "", text =>
        {
            (query, highlighted) = (text.Trim(), 0);
            Refresh();
        }, "Search nodes");
        search.InnerLeftContent = new Border { Child = Ui.Icon(Icons.Search, 13, Ui.Secondary), Padding = new(8, 0, 0, 0) };
        search.Margin = new(16, 0, 16, 12);
        DockPanel.SetDock(top, Dock.Top);
        DockPanel.SetDock(search, Dock.Top);
        var left = new Border { Width = 160, Padding = new(8), BorderBrush = Ui.Hairline, BorderThickness = new(0, 1, 1, 0), Child = side };
        DockPanel.SetDock(left, Dock.Left);
        var scroll = new ScrollViewer { Content = new Border { Padding = new(12, 10), Child = list }, Height = 420, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        Child = new DockPanel { Children = { top, search, left, new Border { BorderBrush = Ui.Hairline, BorderThickness = new(0, 1, 0, 0), Child = scroll } } };
        AddHandler(KeyDownEvent, OnKey, Avalonia.Interactivity.RoutingStrategies.Tunnel);
        Refresh();
        AttachedToVisualTree += (_, _) => Dispatcher.UIThread.Post(() => search.Focus());
    }

    private void OnKey(object? sender, KeyEventArgs e)
    {
        switch (e.Key)
        {
            case Key.Down: Highlight(highlighted + 1); break;
            case Key.Up: Highlight(highlighted - 1); break;
            case Key.Enter when rows.Count > 0 && TopLevel.GetTopLevel(this)?.FocusManager?.GetFocusedElement() is TextBox: Pick(rows[highlighted].Kind); break;
            default: return;
        }
        e.Handled = true;
    }

    private void Highlight(int index)
    {
        if (rows.Count == 0) return;
        highlighted = Math.Clamp(index, 0, rows.Count - 1);
        for (int i = 0; i < rows.Count; i++) rows[i].Row.Background = i == highlighted ? Ui.Selected : Ui.Clear;
        rows[highlighted].Row.BringIntoView();
    }

    private void Pick(NodeKind kind)
    {
        settings.RecentNodes = [.. settings.RecentNodes.Where(k => k != kind.Key).Prepend(kind.Key).Take(RecentLimit)];
        settings.Save();
        pick(kind.Key);
    }

    private void Refresh()
    {
        var all = NodeCatalog.Addable.Where(k => link is null || LinkPolicy.Allows(link.From.Kind.Role, k.Role)).ToList();
        side.Children.Clear();
        side.Children.Add(CategoryRow("All", null));
        foreach (var (value, name) in Categories)
            if (all.Any(k => k.Category == value)) side.Children.Add(CategoryRow(name, value));

        list.Children.Clear();
        rows.Clear();
        var found = all.Where(k => (category is null || k.Category == category) && (query.Length == 0 || k.ListTitle.Contains(query, StringComparison.CurrentCultureIgnoreCase)
            || k.ListSubtitle.Contains(query, StringComparison.CurrentCultureIgnoreCase))).ToList();
        var recent = query.Length > 0 || category is not null ? [] : settings.RecentNodes.Select(key => all.FirstOrDefault(k => k.Key == key)).OfType<NodeKind>().ToList();
        if (recent.Count > 0)
        {
            list.Children.Add(Heading("Recent"));
            foreach (var kind in recent) list.Children.Add(Row(kind));
            list.Children.Add(Heading("All"));
        }
        foreach (var kind in found) list.Children.Add(Row(kind));
        if (rows.Count == 0) list.Children.Add(Ui.Text("No results", 13, 400, Ui.Secondary));
        Highlight(Math.Min(highlighted, Math.Max(0, rows.Count - 1)));
    }

    private static TextBlock Heading(string text)
    {
        var heading = Ui.Text(text, 11, 600, Ui.Secondary);
        heading.Margin = new(8, 6, 0, 2);
        return heading;
    }

    private Button CategoryRow(string name, NodeCategory? value)
    {
        bool on = category == value;
        var row = Ui.Button(Ui.Text(name, 13, on ? 600 : 500), () =>
        {
            (category, highlighted) = (value, 0);
            Refresh();
        }, null, 7, on ? Ui.Selected : null);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(10, 7));
        AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
        return row;
    }

    private Button Row(NodeKind kind)
    {
        var accent = new SolidColorBrush(NodeCard.Accent(kind.Category));
        var tile = new Border { Width = 32, Height = 32, CornerRadius = new(8), Background = new SolidColorBrush(accent.Color, 0.18), Child = Ui.Icon(NodeIcons.Node(kind.Icon), 16, accent) };
        var words = Ui.Column(1, Ui.Text(kind.ListTitle, 13, 600), Ui.Text(kind.ListSubtitle, 11, 400, Ui.Secondary));
        foreach (var line in words.Children.OfType<TextBlock>()) (line.TextTrimming, line.MaxWidth, line.HorizontalAlignment) = (TextTrimming.CharacterEllipsis, 390, HorizontalAlignment.Left);
        var row = Ui.Button(Ui.Row(11, tile, words), () => Pick(kind), null, 9);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(8, 6));
        AutomationProperties.SetName(row, kind.ListTitle);
        rows.Add((kind, row));
        return row;
    }
}
