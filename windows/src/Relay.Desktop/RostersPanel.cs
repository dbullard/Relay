using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Templates;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Where the dashboard's rosters are made and filled in. Nothing changes in the dashboard until Done.</summary>
public sealed class RostersPanel : UserControl
{
    private const double ColumnWidth = 180, NumberWidth = 44;

    private readonly DashboardFile original, draft;
    private readonly int tabIndex;
    private readonly Func<Task<string?>> chooseFile;
    private readonly Action<Control?> cover;
    private readonly StackPanel list = Ui.Column(2);
    private readonly ContentControl detail = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
    private readonly Button done;
    private string? selected, importError;
    private bool importing;

    /// <param name="chooseFile">Asks for a file to import.</param>
    /// <param name="close">Runs with the edited copy, or null when nothing should change.</param>
    public RostersPanel(DashboardFile file, int tabIndex, Func<Task<string?>> chooseFile, Action<DashboardFile?> close)
    {
        (original, draft, this.tabIndex, this.chooseFile, Width, Height, Focusable) = (file, file.Copy(), tabIndex, chooseFile, 1040, 700, true);
        selected = Rosters.In(draft).FirstOrDefault()?.Id;

        var add = Ui.Prominent("Add", () => { });
        var menu = new MenuFlyout();
        foreach (var (kind, title, _) in RosterModel.Kinds)
        {
            var item = new MenuItem { Header = $"New {title} Roster" };
            item.Click += (_, _) =>
            {
                selected = Rosters.Add(draft, kind).Id;
                Refresh();
            };
            menu.Items.Add(item);
        }
        add.Flyout = menu;
        var top = Ui.Column(12, Ui.Split(Ui.Text("Rosters", 17, 700), add),
            Ui.Wrapped("Shared rosters live at the document level and can be attached to multiple tabs."));
        top.Margin = new(0, 0, 0, 12);
        DockPanel.SetDock(top, Dock.Top);
        done = Ui.Prominent("Done", () => close(draft));
        var bottom = Ui.Split(new Border { Child = Ui.Plain("Cancel", () => close(null)), HorizontalAlignment = HorizontalAlignment.Left }, done);
        bottom.Margin = new(0, 12, 0, 0);
        DockPanel.SetDock(bottom, Dock.Bottom);
        var side = new Border
        {
            Width = 280, Padding = new(18), BorderBrush = Ui.Hairline, BorderThickness = new(0, 0, 1, 0), Background = Ui.White(0.03),
            Child = new DockPanel { Children = { top, bottom, new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled } } },
        };
        DockPanel.SetDock(side, Dock.Left);
        var over = new Panel();
        cover = panel =>
        {
            over.Children.Clear();
            if (panel is not null) over.Children.Add(new Border { Background = Ui.Solid, Child = panel });
        };
        Content = new Border
        {
            CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), ClipToBounds = true,
            Child = new Panel { Children = { new DockPanel { Children = { side, detail } }, over } },
        };
        Refresh();
    }

    private RosterModel? Roster => Rosters.Find(draft, selected);
    private TabModel Tab => draft.Tabs[Math.Clamp(tabIndex, 0, draft.Tabs.Count - 1)];

    private void Refresh()
    {
        ShowList();
        detail.Content = Roster is { } roster ? Detail(roster)
            : new Border { Padding = new(24), Child = Ui.Column(8, Centered(Ui.Text("No Roster Selected", 17, 700)),
                Centered(Ui.Text("Create a shared roster to start building General, Equipment, or People data.", 13, 400, Ui.Secondary))), VerticalAlignment = VerticalAlignment.Center };

        static Control Centered(Control c)
        {
            c.HorizontalAlignment = HorizontalAlignment.Center;
            return c;
        }
    }

    private void ShowList()
    {
        done.IsEnabled = !importing && !Rosters.Same(original, draft);
        list.Children.Clear();
        foreach (var (kind, title, _) in RosterModel.Kinds)
        {
            var some = Rosters.In(draft).Where(r => r.Kind == kind).ToList();
            if (some.Count == 0) continue;
            var heading = Ui.Text(title, 11, 600, Ui.Secondary);
            heading.Margin = new(8, 8, 0, 2);
            list.Children.Add(heading);
            foreach (var roster in some)
            {
                bool on = roster.Id == selected;
                var name = Ui.Text(roster.Name.Length > 0 ? roster.Name : "Untitled", 13, 400, on ? Brushes.White : Ui.Primary);
                name.TextTrimming = TextTrimming.CharacterEllipsis;
                var row = Ui.Button(Ui.Column(2, name, Ui.Text($"{roster.Columns.Count} cols • {roster.Rows.Count} rows", 11, 400, on ? Ui.White(0.8) : Ui.Secondary)),
                    () => { (selected, importError) = (roster.Id, null); Refresh(); }, null, 6, on ? Ui.Accent : null);
                (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(8, 6));
                AutomationProperties.SetName(row, roster.Name);
                AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
                var delete = new MenuItem { Header = "Delete Roster" };
                delete.Click += (_, _) => Delete(roster);
                row.ContextMenu = new ContextMenu { Items = { delete } };
                list.Children.Add(row);
            }
        }
    }

    private void Delete(RosterModel roster)
    {
        Rosters.Delete(draft, roster);
        if (selected == roster.Id) selected = Rosters.In(draft).FirstOrDefault()?.Id;
        Refresh();
    }

    // The chosen roster

    private static Border Group(params Control?[] rows)
    {
        var column = Ui.Column(12);
        foreach (var row in rows) if (row is not null) column.Children.Add(row);
        return new Border { Child = column, Padding = new(16), CornerRadius = new(14), Background = Ui.White(0.05) };
    }

    private Control Detail(RosterModel roster)
    {
        var name = Ui.Field("Roster Name", roster.Name, v => { roster.Name = v; ShowList(); }, "Roster Name");
        name.LostFocus += (_, _) =>
        {
            if (roster.Name.Trim().Length > 0) return;
            roster.Name = $"{RosterModel.Kinds.First(k => k.Kind == roster.Kind).Title} Roster";
            Refresh();
        };
        var remove = Ui.Glyph(Icons.Trash, "Delete Roster", () => Delete(roster));
        var kinds = Ui.Segments([.. RosterModel.Kinds.Select(k => (k.Kind, k.Title, ""))], roster.Kind, k => { Rosters.SetKind(draft, roster, k); Refresh(); });
        kinds.HorizontalAlignment = HorizontalAlignment.Left;
        var header = Ui.Column(12, Ui.Split(name, remove), kinds, Ui.Wrapped(RosterModel.Kinds.First(k => k.Kind == roster.Kind).Use));

        // The spreadsheet scrolls by itself, so the rest stays put above it.
        var page = new Grid { RowDefinitions = new RowDefinitions("Auto,Auto,*"), RowSpacing = 18, Margin = new(24) };
        var usage = Usage(roster);
        var sheet = Spreadsheet(roster);
        Grid.SetRow(usage, 1);
        Grid.SetRow(sheet, 2);
        page.Children.AddRange([header, usage, sheet]);
        return page;
    }

    private Border Usage(RosterModel roster)
    {
        var tabs = draft.Tabs;
        int attached = tabs.Count(t => Rosters.IsAttached(t, roster.Id));
        bool all = attached == tabs.Count;
        var color = all ? new SolidColorBrush(Color.FromRgb(0x30, 0xD1, 0x58)) : Ui.Secondary;
        var toggles = new WrapPanel { ItemSpacing = 18, LineSpacing = 8 };
        foreach (var tab in tabs)
        {
            var toggle = Ui.Switch(tab.Name, Rosters.IsAttached(tab, roster.Id), on => { Rosters.Attach(tab, roster.Id, on); Refresh(); });
            toggle.IsEnabled = !tab.IsLinked;
            toggles.Children.Add(Ui.Row(8, toggle, Ui.Text(tab.Name)));
        }
        string kind = RosterModel.Kinds.First(k => k.Kind == roster.Kind).Title;
        bool here = Rosters.IsAttached(Tab, roster.Id);
        string label = $"Use as Default {kind} Roster for This Tab";
        var usual = Ui.Switch(label, Rosters.IsDefault(Tab, roster), on => { Rosters.SetDefault(Tab, roster, on); Refresh(); });
        usual.IsEnabled = !Tab.IsLinked;
        return Group(Ui.Text("Tab Usage", 13, 600),
            Ui.Wrapped("Shared rosters apply to every tab by default. Deselect any tabs that should not see this roster."),
            Ui.Row(6, Ui.Icon(all ? Icons.CheckCircle : Icons.Tabs, 13, color), Ui.Text(all ? $"Attached to all {tabs.Count} tabs" : $"Attached to {attached} of {tabs.Count} tabs", 12, 600, color)),
            new ScrollViewer { Content = toggles, MaxHeight = 90 }, Ui.Divider(), Ui.Text($"Default on {Tab.Name}", 13, 600),
            here ? null : Ui.Wrapped($"Attach this roster to {Tab.Name} to use it as that tab’s default roster.", 11),
            Ui.Setting(label, usual));
    }

    private Border Spreadsheet(RosterModel roster)
    {
        var columns = roster.Columns;
        var rows = roster.Rows;
        var buttons = Ui.Row(8, Ui.Plain("Import", () => Import(roster), enabled: !importing),
            Ui.Plain("Add Column", () => { roster.AddColumn(); Refresh(); }, enabled: columns.Count < RosterModel.MostColumns),
            Ui.Plain("Add Row", () => { roster.AddRow(); Refresh(); }, enabled: rows.Count < RosterModel.MostRows));
        var title = Ui.Split(Ui.Text("Spreadsheet", 13, 600), buttons);
        var error = importError is null ? null : Ui.Wrapped(importError, 12, Ui.Red);
        if (columns.Count == 0 || rows.Count == 0) return Group(title, error, Ui.Wrapped("Use Add Column and Add Row to start building this roster."));

        var head = Ui.Row(8, new Border { Width = NumberWidth });
        foreach (var column in columns)
        {
            var box = Ui.Field("Column Name", column.Title, v => { column.Title = v; done.IsEnabled = true; }, "Column Name");
            var cell = new Grid { Width = ColumnWidth, ColumnDefinitions = new ColumnDefinitions("*,Auto"), Children = { box } };
            if (!roster.Keeps(column) && columns.Count > 1)
            {
                var delete = Ui.Glyph(Icons.MinusCircle, "Delete column", () => { roster.DeleteColumn(column.Id); Refresh(); }, size: 13);
                Grid.SetColumn(delete, 1);
                cell.Children.Add(delete);
            }
            head.Children.Add(cell);
        }
        // Only the rows in view are built: a full roster is 3,000 fields.
        var body = new ItemsControl
        {
            ItemsSource = rows.Select((r, i) => (Row: r, Index: i)).ToList(), ItemsPanel = new FuncTemplate<Panel?>(() => new VirtualizingStackPanel()),
            ItemTemplate = new FuncDataTemplate<(RosterRow Row, int Index)>((item, _) => Line(item.Row, item.Index), false),
        };
        head.Margin = new(0, 0, 0, 8);
        DockPanel.SetDock(head, Dock.Top);
        var scroll = new ScrollViewer { Content = body, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        double width = NumberWidth + columns.Count * (ColumnWidth + 8) + 16;
        var table = new ScrollViewer
        {
            Content = new DockPanel { Width = width, HorizontalAlignment = HorizontalAlignment.Left, Children = { head, scroll } },
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
        };
        var top = Ui.Column(10, title);
        if (error is not null) top.Children.Add(error);
        top.Margin = new(0, 0, 0, 10);
        DockPanel.SetDock(top, Dock.Top);
        return new Border { Padding = new(16), CornerRadius = new(14), Background = Ui.White(0.05), Child = new DockPanel { Children = { top, table } } };

        Control Line(RosterRow row, int index)
        {
            var number = Ui.Row(2);
            (number.HorizontalAlignment, number.VerticalAlignment) = (HorizontalAlignment.Right, VerticalAlignment.Center);
            if (rows.Count > 1) number.Children.Add(Ui.Glyph(Icons.MinusCircle, "Delete row", () => { roster.RowArray.Remove(row.Json); Refresh(); }, size: 11));
            number.Children.Add(Ui.Text($"{index + 1}", 11, 400, Ui.Secondary));
            var line = Ui.Row(8, new Border { Width = NumberWidth, Child = number });
            line.Margin = new(0, 0, 0, 8);
            foreach (var column in columns)
            {
                var box = Ui.Field($"{column.Title}, row {index + 1}", row.Raw(column.Id), v => { row.Set(column.Id, v); done.IsEnabled = true; });
                box.Width = ColumnWidth;
                line.Children.Add(box);
            }
            return line;
        }
    }

    // Import

    private async void Import(RosterModel roster)
    {
        if (await chooseFile() is not { } path) return;
        (importing, importError) = (true, null);
        Refresh();
        IReadOnlyList<ImportSheet>? sheets = null;
        try { sheets = await Task.Run(() => RosterImport.Read(path)); }
        catch (DashboardFileException e) { importError = e.Message; }
        importing = false;
        Refresh();
        if (sheets is not null) Review(roster, Path.GetFileName(path), sheets);
    }

    private void Review(RosterModel roster, string file, IReadOnlyList<ImportSheet> sheets)
    {
        var sheet = sheets[0];
        bool replace = false, headers = true;
        HashSet<int> chosen = [.. Enumerable.Range(0, Math.Min(sheet.Width, RosterModel.MostColumns))];
        Show();

        string Title(int i) => headers && sheet.Rows.Count > 0 && i < sheet.Rows[0].Count && sheet.Rows[0][i].Trim() is { Length: > 0 } t ? t : $"Column {i + 1}";

        void Show()
        {
            var side = Ui.Column(12);
            if (sheets.Count > 1)
                side.Children.Add(Ui.Setting("Sheet", Ui.Choice("Sheet", [.. sheets.Select((s, i) => (i, s.Name))], sheets.ToList().IndexOf(sheet), i =>
                {
                    sheet = sheets[i];
                    chosen = [.. Enumerable.Range(0, Math.Min(sheet.Width, RosterModel.MostColumns))];
                    Show();
                })));
            side.Children.Add(Ui.Setting("Use first row as column headers", Ui.Switch("Use first row as column headers", headers, on => { headers = on; Show(); })));
            side.Children.Add(Ui.Text("Columns to Import", 13, 600));
            for (int i = 0; i < sheet.Width; i++)
            {
                int at = i;
                var check = new CheckBox { Content = Ui.Text(Title(i)), IsChecked = chosen.Contains(i), IsEnabled = chosen.Contains(i) || chosen.Count < RosterModel.MostColumns, MinHeight = 0 };
                AutomationProperties.SetName(check, Title(i));
                check.IsCheckedChanged += (_, _) =>
                {
                    if (!chosen.Remove(at)) chosen.Add(at);
                    Show();
                };
                side.Children.Add(check);
            }

            var preview = Ui.Column(8);
            foreach (var (row, i) in sheet.Rows.Take(8).Select((r, i) => (r, i)))
            {
                var number = Ui.Text($"{i + 1}", 11, 400, Ui.Secondary);
                (number.Width, number.TextAlignment) = (28, TextAlignment.Center);
                var line = Ui.Row(8, number);
                for (int c = 0; c < Math.Min(sheet.Width, 40); c++)
                {
                    var words = Ui.Text(c < row.Count ? row[c] : "", 11.5);
                    words.TextTrimming = TextTrimming.CharacterEllipsis;
                    line.Children.Add(new Border { Child = words, Width = 140, Padding = new(8, 6), CornerRadius = new(8), Background = Ui.White(0.05) });
                }
                preview.Children.Add(line);
            }
            if (preview.Children.Count == 0) preview.Children.Add(Ui.Wrapped("No preview rows available."));

            var save = Ui.Prominent("Save", () =>
            {
                var order = chosen.Order().ToList();
                var rows = sheet.Rows.Skip(headers ? 1 : 0).Select(r => order.Select(i => i < r.Count ? r[i] : "").ToList()).Where(r => r.Any(v => v.Trim().Length > 0));
                roster.Import([.. order.Select(Title)], rows, replace);
                cover(null);
                Refresh();
            });
            save.IsEnabled = chosen.Count > 0;
            var mode = Ui.Segments([(false, "Append to existing data", ""), (true, "Replace existing data", "")], replace, v => { replace = v; Show(); });
            mode.HorizontalAlignment = HorizontalAlignment.Left;
            var head = Ui.Column(12, Ui.Text("Review Import", 17, 700), Ui.Text(file, 12, 400, Ui.Secondary), mode,
                Ui.Wrapped($"Roster limits: up to {RosterModel.MostColumns} imported columns and {RosterModel.MostRows} rows. Extra data will be ignored."));
            head.Margin = new(0, 0, 0, 16);
            DockPanel.SetDock(head, Dock.Top);
            var buttons = Ui.Row(8, Ui.Plain("Cancel", () => cover(null)), save);
            (buttons.HorizontalAlignment, buttons.Margin) = (HorizontalAlignment.Right, new(0, 16, 0, 0));
            DockPanel.SetDock(buttons, Dock.Bottom);
            var left = new ScrollViewer { Content = new Border { Child = side, Padding = new(0, 0, 14, 0) }, Width = 290, Margin = new(0, 0, 16, 0) };
            DockPanel.SetDock(left, Dock.Left);
            var label = Ui.Text("Preview", 13, 600);
            label.Margin = new(0, 0, 0, 8);
            DockPanel.SetDock(label, Dock.Top);
            cover(new DockPanel
            {
                Margin = new(24),
                Children = { head, buttons, left, label, new ScrollViewer { Content = preview, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto } },
            });
        }
    }
}
