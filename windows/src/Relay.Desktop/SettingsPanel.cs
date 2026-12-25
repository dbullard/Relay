using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;

namespace Relay.Desktop;

/// <summary>A page of Settings. The sections, names and search words are the Mac app's.</summary>
public sealed record SettingsPage(string Name, string Section, string Icon, string[] Keywords, Func<Control> Create)
{
    public const string General = "General", Connections = "Connections", Network = "Network", Advanced = "Advanced";
    public static readonly string[] Sections = [General, Connections, Network, Advanced];

    public bool Matches(string query) => query.Trim() is var q && (q.Length == 0 || Name.Contains(q, StringComparison.OrdinalIgnoreCase)
        || Keywords.Any(k => k.Contains(q, StringComparison.OrdinalIgnoreCase)));
}

/// <summary>Settings: the pages on the left, the chosen one on the right.</summary>
public sealed class SettingsPanel : UserControl
{
    private readonly IReadOnlyList<SettingsPage> pages;
    private readonly StackPanel list = Ui.Column(2);
    private readonly ContentControl detail = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
    private SettingsPage page;
    private string search = "";

    public SettingsPanel(IReadOnlyList<SettingsPage> pages, string start, Action close)
    {
        (this.pages, Width, Height, Focusable) = (pages, 900, 660, true);
        page = pages.FirstOrDefault(p => p.Name == start) ?? pages[0];

        var find = Ui.Field("Search settings", "", text => { search = text; Refresh(); }, "Search");
        find.Margin = new(0, 0, 0, 6);
        find.KeyDown += (_, e) =>
        {
            // Return opens the first match.
            if (e.Key != Avalonia.Input.Key.Enter || Found.FirstOrDefault() is not { } first) return;
            e.Handled = true;
            Show(first);
        };
        DockPanel.SetDock(find, Dock.Top);
        var side = new Border
        {
            Width = 214, Padding = new(10), BorderBrush = Ui.Hairline, BorderThickness = new(0, 0, 1, 0), Background = Ui.White(0.03),
            Child = new DockPanel { Children = { find, new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled } } },
        };
        DockPanel.SetDock(side, Dock.Left);
        var done = Ui.Plain("Done", close);
        done.HorizontalAlignment = HorizontalAlignment.Right;
        var bottom = new Border { Child = done, Padding = new(12), BorderBrush = Ui.Hairline, BorderThickness = new(0, 1, 0, 0) };
        DockPanel.SetDock(bottom, Dock.Bottom);
        Content = new Border
        {
            CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), ClipToBounds = true,
            Child = new DockPanel { Children = { side, bottom, detail } },
        };
        Show(page);
    }

    private IEnumerable<SettingsPage> Found => SettingsPage.Sections.SelectMany(s => pages.Where(p => p.Section == s && p.Matches(search)));

    private void Show(SettingsPage chosen)
    {
        page = chosen;
        detail.Content = page.Create();
        Refresh();
    }

    private void Refresh()
    {
        list.Children.Clear();
        foreach (var section in Found.GroupBy(p => p.Section))
        {
            var heading = Ui.Text(section.Key, 11, 600, Ui.Secondary);
            heading.Margin = new(8, 8, 0, 2);
            list.Children.Add(heading);
            foreach (var item in section)
            {
                bool on = item == page;
                var row = Ui.Button(Ui.Row(8, Ui.Icon(item.Icon, 14, on ? Brushes.White : Ui.Primary), Ui.Text(item.Name, 13, 400, on ? Brushes.White : Ui.Primary)),
                    () => Show(item), null, 6, on ? Ui.Accent : null);
                (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(8, 6));
                AutomationProperties.SetName(row, item.Name);
                AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
                list.Children.Add(row);
            }
        }
        if (list.Children.Count == 0) list.Children.Add(Ui.Wrapped($"No settings match “{search.Trim()}”."));
    }

    /// <summary>A page's title and scrolling body.</summary>
    public static DockPanel Frame(string title, Control? help, Control body)
    {
        var heading = Ui.Row(8, Ui.Text(title, 17, 700));
        if (help is not null) heading.Children.Add(help);
        heading.Margin = new(24, 24, 24, 16);
        DockPanel.SetDock(heading, Dock.Top);
        // Room on the right for the scroll bar.
        return new DockPanel { Children = { heading, new ScrollViewer { Content = new Border { Child = body, Padding = new(24, 0, 24, 24) } } } };
    }

    /// <summary>The question mark beside a title, with steps to follow.</summary>
    public static Button Help(string tip, string title, string intro, string steps)
    {
        var words = Ui.Column(10, Ui.Text(title, 13, 600), Ui.Wrapped(intro, 12, Ui.Primary), Ui.Wrapped(steps, 11));
        words.MaxWidth = 340;
        var help = Ui.Glyph(Icons.Help, tip, () => { }, size: 15);
        help.Flyout = new Flyout { Content = words, Placement = PlacementMode.Bottom };
        return help;
    }
}
