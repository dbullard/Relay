using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Avalonia.VisualTree;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The Planning Center rundown: title, summary line and the order of service.</summary>
public sealed class RundownView : Decorator
{
    private readonly RundownConfig config;
    private readonly string module;
    private readonly TileModel tile;
    private readonly TabModel tab;
    private readonly ModuleContext context;
    private readonly PlanningCenter planning;
    private readonly IReadOnlyList<RundownRow> rows;
    private readonly IReadOnlyList<string> labels;
    private readonly Freshness freshness;
    private readonly double size;
    private readonly RelayColor color;
    private RundownTable? table;
    private IDisposable? following, listening;
    private ITimecodeStream? timecode;
    private string? shown;

    public RundownView(ModuleModel module, TileModel tile, TabModel tab, ModuleContext context)
    {
        (this.tile, this.tab, this.context, planning) = (tile, tab, context, context.Planning);
        this.module = module.Id;
        config = module.Rundown;
        rows = RundownRow.From(tab);
        labels = RundownRow.SortLabels(PcoText.Labels(config.ServiceTimes ?? tab.Json.Str("serviceTimeName")));
        (size, color) = (tile.TextFontSize ?? 24, tile.TextColor);
        freshness = new Freshness(context, size * 0.6);
        Child = freshness;
        Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        planning.Changed += Refresh;
        planning.Live.Changed += Refresh;
        if (config is { FollowsTimecode: true, ShowsList: true })
        {
            (listening, timecode) = context.Timecodes.Hold(TimecodeSource.From(config.Timecode));
            context.Tick += Refresh;
        }
        Refresh();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        planning.Changed -= Refresh;
        planning.Live.Changed -= Refresh;
        context.Tick -= Refresh;
        Release();
        StopListening();
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>Let go a moment later, so a tile redrawn in place carries on with the same LIVE session.</summary>
    private void Release()
    {
        if (following is { } old) Dispatcher.UIThread.Post(old.Dispose);
        following = null;
    }

    private void StopListening()
    {
        if (listening is { } old) Dispatcher.UIThread.Post(old.Dispose);
        (listening, timecode) = (null, null);
    }

    private void Refresh()
    {
        bool signedIn = planning.IsSignedIn, configured = PlanningCenter.IsConfigured(tab);
        string? type = tab.Json.Str("serviceTypeID"), plan = tab.Json.Str("planID");
        bool follows = config is { FollowsLive: true, ShowsList: true } && signedIn && configured && this.IsAttachedToVisualTree();
        if (follows) following ??= planning.Live.Follow(type!, plan!);
        else Release();

        var status = planning.StatusOf(tab);
        string? current = follows && planning.Live.Get(type, plan)?.CurrentItem is { } id && rows.Any(r => !r.IsHeader && r.Id == id) ? id : null;
        if (current is null && RundownMarker.Seconds(timecode?.Read()) is { } seconds)
            current = RundownMarker.At(seconds, config.TimecodeFromStart, config.TimecodeOffset, rows, planning.Locale.Zone);
        bool marks = context.IsLive && signedIn && configured && !tab.IsMirror && rows.Count > 0;
        freshness.Set(!marks || status.Error is null, marks ? status.SucceededAt : null, PlanningCenter.StaleAfter, status.Error);

        string now = $"{signedIn}|{configured}|{current}|{(rows.Count > 0 ? "" : $"{status.Loading}|{status.Error}")}";
        if (now == shown) return;
        shown = now;
        freshness.Content = Build(signedIn, configured, status, current);
    }

    private TextBlock Line(string text, double factor, double opacity, int? weight = null)
    {
        var line = OnBlack.Text(TextStyle.Capitalize(text, tile.TextCapitalization), size * factor, weight ?? tile.TextWeight(600), color.Faded(opacity).ToBrush());
        (line.TextWrapping, line.TextAlignment) = (TextWrapping.Wrap, ModuleViews.Alignment(tile.TextJustification));
        return line;
    }

    private string Summary(bool signedIn)
    {
        var hidden = config.SummaryHidden;
        if (RundownConfig.SummaryFields.All(f => hidden.Contains(f.Field))) return "";
        bool saved = rows.Count > 0 && (!signedIn || tab.IsMirror);
        if (!signedIn && !saved) return "Sign in to Planning Center in Settings › Planning Center";
        if (string.IsNullOrEmpty(tab.Json.Str("serviceTypeName"))) return "Configure service in Tab Settings";
        var parts = config.SummaryOrder.Where(f => !hidden.Contains(f)).Select(f => f switch
        {
            "serviceType" => tab.Json.Str("serviceTypeName"),
            "planTitle" => tab.Json.Str("planTitle"),
            "planDate" => tab.Json.Str("planDateLabel"),
            _ => string.Join(" & ", labels),
        });
        return string.Join(" · ", parts.Append(saved ? "Saved copy" : null).Where(p => !string.IsNullOrEmpty(p)));
    }

    private Control Build(bool signedIn, bool configured, PlanningCenter.Status status, string? current)
    {
        string summary = config.ShowsSummary ? Summary(signedIn) : "";
        if (!config.ShowsList)
        {
            var only = OnBlack.Column(size * 0.25);
            if (config.ShowsTitle) only.Children.Add(Line("Planning Center", 1, 1));
            if (summary.Length > 0) only.Children.Add(Line(summary, 0.75, 0.7));
            (only.VerticalAlignment, only.Margin) = (VerticalAlignment.Center, new(16));
            return only;
        }

        var body = new DockPanel { Margin = new(16) };
        void Top(Control line)
        {
            line.Margin = new(0, 0, 0, 6);
            DockPanel.SetDock(line, Dock.Top);
            body.Children.Add(line);
        }
        // With nothing loaded, the message below already says to sign in or choose a service.
        bool ready = rows.Count > 0 || signedIn && configured;
        if (config.ShowsTitle) Top(Line("Planning Center", 0.9, 1));
        if (summary.Length > 0 && ready) Top(Line(summary, 0.75, 0.7));

        Control content;
        if (rows.Count > 0) content = table = new RundownTable(module, tile, tab, config, rows, labels, context, current, table?.ScrollOffset ?? 0);
        else if (!signedIn) content = Line("Sign in to Planning Center in Settings › Planning Center.", 0.6, 0.7);
        else if (!configured) content = Line("Configure service in Tab Settings.", 0.6, 0.7);
        else if (status.Error is { } reason) content = Failed(reason);
        else if (status.SucceededAt is null && !tab.IsMirror) content = Line("Loading rundown…", 0.6, 0.7);
        else content = Line("No items found for this plan.", 0.6, 0.7);
        if (rows.Count == 0) content.VerticalAlignment = VerticalAlignment.Top;
        body.Children.Add(content);
        return body;
    }

    private Control Failed(string reason)
    {
        var column = OnBlack.Column(6, Line($"Couldn't load Planning Center data: {reason}", 0.6, 0.7));
        if (reason == PcoException.SignInExpired)
        {
            var again = OnBlack.Plain("Sign In Again", () => context.OpenSettings("Planning Center"));
            again.HorizontalAlignment = ModuleViews.Horizontal(tile.TextJustification);
            ToolTip.SetTip(again, "Opens Settings to sign in to Planning Center");
            column.Children.Add(again);
        }
        return column;
    }
}

/// <summary>
/// The rundown's rows. Columns fold away to suit the tile's width, then the text shrinks to suit its
/// height, and items that still don't fit are counted.
/// </summary>
public sealed partial class RundownTable : Panel
{
    private readonly record struct Slot(RundownColumn Column, int Index = 0, string Label = "");

    private readonly TileModel tile;
    private readonly TabModel tab;
    private RundownConfig config;
    private readonly IReadOnlyList<RundownRow> rows, visible;
    private readonly IReadOnlyList<string> labels;
    private readonly ModuleContext context;
    private readonly string? current;
    internal string? Current => current;
    private readonly HashSet<string> past = [];
    private readonly double size, dot, badge, compactLeader;
    private readonly RelayColor color;
    private readonly IBrush primary, secondary;
    private readonly IReadOnlySet<string>? categories;
    private readonly Dictionary<RundownColumn, double> fitted = [];
    private Size builtFor = new(-1, -1);
    private Control? content;
    private Border? more;
    private ScrollViewer? scroll;
    private double visibleHeight;

    public RundownFitStep Step { get; private set; }
    public double Scale { get; private set; } = 1;
    public int HiddenItems { get; private set; }
    public double ScrollOffset { get; private set; }

    public RundownTable(string moduleId, TileModel tile, TabModel tab, RundownConfig config, IReadOnlyList<RundownRow> rows, IReadOnlyList<string> labels, ModuleContext context,
        string? current, double offset)
    {
        (this.moduleId, this.tile, this.tab, this.config, this.rows, this.labels, this.context, this.current, ScrollOffset) = (moduleId, tile, tab, config, rows, labels, context, current, offset);
        (size, color, ClipToBounds) = (tile.TextFontSize ?? 24, tile.TextColor, true);
        (primary, secondary) = (color.ToBrush(), color.Faded(0.7).ToBrush());
        categories = config.NoteCategories;
        visible = RundownRow.Visible(rows, config.Overflow == "startAtCurrent" ? current : null, config.SectionHeaders != "hidden");
        if (current is not null) past.UnionWith(rows.Where(r => !r.IsHeader).TakeWhile(r => r.Id != current).Select(r => r.Id));
        dot = Math.Ceiling(size * 0.6 * 3.2);
        badge = Math.Max(14, size * 0.8);
        int most = Math.Max(1, rows.Max(r => r.Leaders.Count));
        compactLeader = Math.Ceiling(Math.Max(size * 2.2,
            RundownLayout.BadgesWidth(Math.Min(most, RundownLayout.MaxBadges), badge, most > RundownLayout.MaxBadges)));
        FitColumns();
    }

    private void FitColumns()
    {
        fitted.Clear();
        foreach (var c in RundownColumn.All.Where(c => config.Shows(c) && config.WidthMode(c) == "auto"))
            fitted[c] = Math.Clamp(Math.Ceiling(ContentWidth(c) + 6), c.HardMin, c.Max);
    }

    // Text

    private double Caption => size * 0.6;
    private string Cased(string text) => TextStyle.Capitalize(text, tile.TextCapitalization);

    private TextBlock Text(string text, double fontSize, IBrush brush, bool wraps = false, TextAlignment align = TextAlignment.Left)
    {
        var block = OnBlack.Text(text, fontSize, tile.TextWeight(600), brush);
        (block.TextAlignment, block.TextWrapping, block.TextTrimming, block.FontFeatures) =
            (align, wraps ? TextWrapping.Wrap : TextWrapping.NoWrap, TextTrimming.CharacterEllipsis, FontFeatureCollection.Parse("tnum"));
        return block;
    }

    private double Measured(string text, double? fontSize = null)
    {
        if (string.IsNullOrWhiteSpace(text)) return 0;
        var block = Text(text.Trim(), fontSize ?? Caption, primary);
        block.Measure(Size.Infinity);
        return Math.Ceiling(block.DesiredSize.Width);
    }

    /// <summary>A time without AM or PM where the whole of it doesn't fit. This font is wider than the Mac's.</summary>
    private string Clock(string time, double width) => Measured(time) <= width ? time : RundownLayout.ShortTime(time);

    private string Notes(RundownRow row) => Cased(row.NotesText(categories, config.Shows(RundownColumn.Description)));

    private string CellText(RundownColumn c, RundownRow row) => c.Name switch
    {
        "notes" => Notes(row),
        "type" or "arrangement" or "sequence" or "itemDescription" or "author" => Cased(row.Cell(c)),
        _ => row.Cell(c),
    };

    private string LeaderNames(RundownRow row) => string.Join(", ", row.Leaders.Select(l => PcoName.Show(l, config.LeaderStyle)));

    private double ContentWidth(RundownColumn c)
    {
        var items = rows.Where(r => !r.IsHeader).ToList();
        double header = c == RundownColumn.Time ? labels.Select(l => Measured(l)).DefaultIfEmpty(0).Max() : Measured(c.Header);
        IEnumerable<double> cells = c.Name switch
        {
            "time" => config.Dots ? [] : items.SelectMany(r => labels.Select(l => Measured(r.Time(l) ?? ""))),
            "item" => items.Select(r => Measured(Cased(r.Title), size * config.TitleFactor) + (config.ShowsIcons ? size * config.TitleFactor + 4 : 0)),
            "leader" => items.Select(r => Measured(LeaderNames(r)) + (config.LeaderPhotos && r.Leaders.Count > 0
                ? RundownLayout.BadgesWidth(Math.Min(r.Leaders.Count, RundownLayout.MaxBadges), NameBadge, false) + 4 : 0)),
            "myNotes" => items.Select(r => RundownRow.MyNote(tab, r.Id) is { } note ? Measured(RundownRow.SingleLine(note)) + Caption + 4 : 0),
            _ => items.Select(r => Measured(CellText(c, r))),
        };
        return cells.Append(header).Max();
    }

    // Layout

    protected override Size MeasureOverride(Size available)
    {
        var room = new Size(double.IsFinite(available.Width) ? available.Width : 600, double.IsFinite(available.Height) ? available.Height : 400);
        bool drawn = room == builtFor;
        if (!drawn) Build(builtFor = room);
        content?.Measure(new(room.Width / Scale, scroll is null ? double.PositiveInfinity : room.Height));
        more?.Measure(room);
        if (!drawn) DrawEdges();
        edges.Measure(room);
        return room;
    }

    protected override Size ArrangeOverride(Size final)
    {
        content?.Arrange(new(0, 0, final.Width / Scale, scroll is null ? Math.Min(content.DesiredSize.Height, visibleHeight / Scale) : final.Height));
        more?.Arrange(new(final.Width - more.DesiredSize.Width, final.Height - more.DesiredSize.Height, more.DesiredSize.Width, more.DesiredSize.Height));
        edges.Arrange(new(final));
        return final;
    }

    private void Build(Size room)
    {
        Children.Clear();
        (scroll, more, Scale, HiddenItems, visibleHeight) = (null, null, 1, 0, room.Height);
        var trailing = config.Order.Where(c => c != RundownColumn.Time && c != RundownColumn.Item && config.Shows(c)).ToList();
        bool narrowDots = config.Dots && config.WidthMode(RundownColumn.Time) == "auto";
        var columns = new RundownColumns(config.Shows(RundownColumn.Time) ? labels.Count : 0, trailing,
            RundownColumn.All.ToDictionary(c => c, c => c == RundownColumn.Leader && config.LeaderBadges ? compactLeader
                : c == RundownColumn.Time && narrowDots ? dot : Math.Min(c.Min, fitted.GetValueOrDefault(c, c.Min))), compactLeader, dot, config.Dots);
        Step = columns.Fit(Math.Round(room.Width));

        var slots = new List<Slot>();
        foreach (var c in config.Order.Where(c => c == RundownColumn.Item || config.Shows(c)))
        {
            if (c == RundownColumn.Time) slots.AddRange(labels.Take(columns.TimesAt(Step)).Select((l, i) => new Slot(c, i, l)));
            else if (RundownColumns.Keeps(Step, c)) slots.Add(new(c));
        }

        drawnSlots = slots;
        if (config.Overflow == "scroll")
        {
            BuildScrolling(room, slots);
            drawnWidths = Widths(slots, room.Width);
            Children.Add(edges);
            return;
        }
        bool wraps = slots.Any(s => config.Wraps(s.Column));
        // Shrinking the text widens the columns, so wrapped text takes fewer lines and the height has to be
        // worked out again. The scale only ever goes down, so it settles.
        for (int pass = 0; pass < 8; pass++)
        {
            var stack = List(slots, room.Width / Scale, visible, true);
            stack.Measure(new(room.Width / Scale, double.PositiveInfinity));
            content = stack;
            double target = Math.Clamp(room.Height / Math.Max(1, stack.DesiredSize.Height), config.MinimumScale, 1);
            if (target >= Scale - 0.001 || !wraps && pass > 0) break;
            Scale = target;
        }
        drawnWidths = Widths(slots, room.Width / Scale);
        content!.RenderTransform = new ScaleTransform(Scale, Scale);
        content.RenderTransformOrigin = RelativePoint.TopLeft;
        if (content.DesiredSize.Height * Scale > room.Height + 0.5)
        {
            double y = 0;
            var bottoms = new List<double>();
            foreach (var child in ((StackPanel)content).Children)
            {
                y += child.DesiredSize.Height;
                if (child.Tag is RundownRow) bottoms.Add(y);
                y += config.RowSpacing;
            }
            (HiddenItems, visibleHeight) = RundownLayout.Overflow(bottoms, Scale, room.Height);
            content.ClipToBounds = HiddenItems > 0;
        }
        Children.Add(content);
        Children.Add(edges);
        if (HiddenItems == 0) return;
        var count = OnBlack.Text($"+{HiddenItems} more", Caption, 600, Brushes.White);
        AutomationProperties.SetName(count, $"{HiddenItems} more items not shown");
        more = new Border
        {
            Child = new Border { Child = count, Padding = new(8, 3), CornerRadius = new(99), Background = new SolidColorBrush(Colors.Black, 0.7), VerticalAlignment = VerticalAlignment.Center },
            Height = Math.Max(RundownLayout.FooterHeight, Caption * 1.6),
        };
        Children.Add(more);
    }

    private void BuildScrolling(Size room, List<Slot> slots)
    {
        var header = List(slots, room.Width, [], true);
        var list = List(slots, room.Width, visible, false);
        header.Margin = new(0, 0, 0, config.RowSpacing);
        DockPanel.SetDock(header, Dock.Top);
        // In Edit Mode a drag moves the tile, so the list stays put.
        var view = scroll = new ScrollViewer
        {
            Content = list, IsHitTestVisible = context.IsLive, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = context.IsLive ? ScrollBarVisibility.Auto : ScrollBarVisibility.Hidden,
        };
        content = new DockPanel { Children = { header, view } };
        Children.Add(content);

        int at = visible.ToList().FindIndex(r => r.Id == current);
        // One row before the current item stays in view, to show what just finished.
        var anchor = current is null || at < 0 ? null : list.Children[Math.Max(0, at - 1)];
        Dispatcher.UIThread.Post(() =>
        {
            view.Offset = new(0, anchor?.Bounds.Y ?? ScrollOffset);
            view.ScrollChanged += (_, _) => ScrollOffset = view.Offset.Y;
        }, DispatcherPriority.Loaded);
    }

    private bool IsDots(int index) => config.Dots || index > 0 && Step >= RundownFitStep.ExtraTimesAsDots;

    private bool IsNarrow(int index) => config.Dots && config.WidthMode(RundownColumn.Time) == "auto"
        || Step >= RundownFitStep.ExtraTimesAsDots && (index > 0 || config.Dots);

    private bool LeaderBadges => config.LeaderBadges || Step >= RundownFitStep.CompactLeader;

    private List<double> Widths(List<Slot> slots, double width)
    {
        double room = width - (Step >= RundownFitStep.DropIndent ? 0 : RundownColumns.Indent + RundownColumns.Gap)
            - slots.Count(s => HasGap(s, slots)) * RundownColumns.Gap;
        var drawn = slots.Where(s => s.Column != RundownColumn.Time || !IsNarrow(s.Index)).GroupBy(s => s.Column).ToDictionary(g => g.Key, g => g.Count());
        room -= (slots.Count - drawn.Values.Sum()) * dot;
        bool badges = LeaderBadges;
        double Limit(RundownColumn c, double limit) => c == RundownColumn.Leader && badges ? compactLeader : Math.Min(limit, fitted.GetValueOrDefault(c, limit));
        var widths = RundownLayout.Widths(Math.Max(0, room), drawn,
            c => c == RundownColumn.Leader && badges ? compactLeader : fitted.TryGetValue(c, out double fit) ? fit : config.Width(c),
            c => Limit(c, c.Min), c => Limit(c, c.HardMin),
            drawn.Keys.Where(c => config.WidthMode(c) == "fill" && !(c == RundownColumn.Leader && badges)).ToHashSet());
        return slots.Select(s => s.Column == RundownColumn.Time && IsNarrow(s.Index) ? dot : widths[s.Column]).ToList();
    }

    private static bool HasGap(Slot slot, List<Slot> slots) => slot.Column != RundownColumn.Item || slots[^1] != slot;

    // Rows

    private StackPanel List(List<Slot> slots, double width, IReadOnlyList<RundownRow> shown, bool header)
    {
        var widths = Widths(slots, width);
        var stack = OnBlack.Column(config.RowSpacing);
        if (header)
        {
            var line = Row(slots, widths, HeaderCell);
            line.Margin = new(0, 0, 0, 2);
            stack.Children.Add(line);
        }
        for (int i = 0; i < shown.Count; i++)
        {
            var row = shown[i];
            stack.Children.Add(row.IsHeader ? SectionHeader(row) : ItemRow(row, slots, widths, i + 1 < shown.Count && !shown[i + 1].IsHeader));
        }
        return stack;
    }

    private Grid Row(List<Slot> slots, List<double> widths, Func<Slot, double, Control?> cell)
    {
        var grid = new Grid { HorizontalAlignment = HorizontalAlignment.Left };
        if (Step < RundownFitStep.DropIndent) grid.ColumnDefinitions.Add(new(RundownColumns.Indent + RundownColumns.Gap, GridUnitType.Pixel));
        for (int i = 0; i < slots.Count; i++)
        {
            if (cell(slots[i], widths[i]) is { } control)
            {
                Grid.SetColumn(control, grid.ColumnDefinitions.Count);
                control.Width = widths[i];
                grid.Children.Add(control);
            }
            grid.ColumnDefinitions.Add(new(widths[i] + (HasGap(slots[i], slots) ? RundownColumns.Gap : 0), GridUnitType.Pixel));
        }
        foreach (var child in grid.Children) child.HorizontalAlignment = HorizontalAlignment.Left;
        return grid;
    }

    private static TextAlignment Align(RundownColumn c) => c.Name switch
    {
        "key" => TextAlignment.Center,
        "type" or "length" or "bpm" or "ccli" => TextAlignment.Right,
        _ => TextAlignment.Left,
    };

    private Control HeaderCell(Slot slot, double width)
    {
        if (slot.Column == RundownColumn.Time)
            return Text(IsNarrow(slot.Index) ? RundownLayout.ShortTime(slot.Label) : Clock(slot.Label, width), Caption, secondary, align: IsDots(slot.Index) ? TextAlignment.Center : TextAlignment.Left);
        return slot.Column == RundownColumn.Item ? Text(Cased("Item"), Caption, secondary, align: ModuleViews.Alignment(tile.TextJustification))
            : Text(slot.Column.Header, Caption, secondary, align: Align(slot.Column));
    }

    private Grid SectionHeader(RundownRow row)
    {
        bool compact = config.SectionHeaders == "compact";
        var title = OnBlack.Text(row.Title.ToUpper(), compact ? Math.Max(8, size * 0.32) : Math.Max(9.5, size * 0.4), 700, color.Faded(0.9).ToBrush());
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var rule = new Border { Height = 1, Background = color.Faded(0.12).ToBrush(), VerticalAlignment = VerticalAlignment.Center };
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), ColumnSpacing = 6, Margin = new(0, compact ? 1 : 4, 0, 0), Children = { title, rule } };
        Grid.SetColumn(rule, 1);
        return grid;
    }

    private Panel ItemRow(RundownRow row, List<Slot> slots, List<double> widths, bool divider)
    {
        var line = Row(slots, widths, (slot, width) => Cell(slot, width, row));
        if (past.Contains(row.Id)) line.Opacity = 0.5;
        var panel = new Panel { Tag = row };
        if (row.Id == current)
        {
            var bar = new Border { Width = 3, CornerRadius = new(1.5), Background = OnBlack.Accent, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(0, 2) };
            var mark = new Border
            {
                Background = new SolidColorBrush(OnBlack.AccentColor, 0.3), CornerRadius = new(4), Margin = new(0, -1, -3, -1),
                Child = Step < RundownFitStep.DropIndent ? bar : null,
            };
            AutomationProperties.SetName(mark, "Current item");
            AutomationProperties.SetItemStatus(mark, "From PCO Live");
            panel.Children.Add(mark);
        }
        panel.Children.Add(line);
        if (NotesPlan is { } plan && context.IsLive && config.Shows(RundownColumn.MyNotes) && Session.Allows(tab))
        {
            panel.Background = Brushes.Transparent;
            var hint = line.Children.FirstOrDefault(c => c.Name == AddNote);
            panel.PointerEntered += (_, _) => hint?.Opacity = 0.5;
            panel.PointerExited += (_, _) => hint?.Opacity = 0;
            // Not Tapped, which leaves out the second of two quick clicks. A press that turns into scrolling never ends here.
            Point? pressed = null;
            panel.PointerPressed += (_, e) => pressed = e.GetCurrentPoint(panel).Properties.IsLeftButtonPressed ? e.GetPosition(panel) : null;
            panel.PointerReleased += (_, e) =>
            {
                if (pressed is not { } from || ((Vector)(e.GetPosition(panel) - from)).Length > 6) return;
                pressed = null;
                RundownNoteEditor.Open(panel, context, tab.Id, plan, row.Id, RundownRow.MyNote(tab, row.Id) ?? "");
            };
        }
        if (divider)
            panel.Children.Add(new Border
            {
                Height = 1, Background = color.Faded(0.12).ToBrush(), VerticalAlignment = VerticalAlignment.Bottom, IsHitTestVisible = false,
                Margin = new(0, 0, 0, -Math.Max(0.5, config.RowSpacing * 0.75)),
            });
        return panel;
    }

    private Control? Cell(Slot slot, double width, RundownRow row)
    {
        var c = slot.Column;
        switch (c.Name)
        {
            case "time":
                if (row.Time(slot.Label) is not { } time) return null;
                if (!IsDots(slot.Index)) return Text(Clock(time, width), Caption, secondary);
                double across = Caption * 0.6;
                var mark = new Panel { Children = { new Ellipse { Width = across, Height = across, Fill = secondary } } };
                AutomationProperties.SetName(mark, $"In {slot.Label} service");
                return mark;
            case "item": return ItemCell(row);
            case "leader": return LeaderCell(row, width);
            case "myNotes": return RundownRow.MyNote(tab, row.Id) is { } note ? MyNote(note, config.Wraps(c)) : NoteHint();
            default:
                string text = CellText(c, row);
                return text.Length == 0 ? null : Text(text, Caption, secondary, config.Wraps(c), Align(c));
        }
    }

    private static Grid WithIcon(Control icon, Control text, double gap)
    {
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,Auto"), ColumnSpacing = gap, Children = { icon, text } };
        Grid.SetColumn(text, 1);
        grid.ColumnDefinitions[1] = new(1, GridUnitType.Star);
        return grid;
    }

    private const string AddNote = "AddNote";
    private string? NotesPlan => tab.Json.Str("planID")?.Trim() is { Length: > 0 } plan ? plan : null;

    /// <summary>Shows while the pointer is over a row in Live Mode.</summary>
    private TextBlock NoteHint()
    {
        var hint = Text("Add note", Caption, secondary);
        (hint.Name, hint.Opacity) = (AddNote, 0);
        return hint;
    }

    private Grid MyNote(string note, bool wraps) => WithIcon(OnBlack.Icon(Icons.Pencil, Caption * 0.8, primary),
        Text(wraps ? note : RundownRow.SingleLine(note), Caption, primary, wraps), 4);

    private StackPanel ItemCell(RundownRow row)
    {
        double fontSize = size * config.TitleFactor;
        var align = ModuleViews.Alignment(tile.TextJustification);
        Control title = Text(Cased(row.Title), fontSize, primary, config.Wraps(RundownColumn.Item), align);
        if (config.ShowsIcons)
        {
            string icon = row.Type.Trim().ToLowerInvariant() switch { "song" => Icons.Music, "media" => Icons.PlaySquare, _ => Icons.Text };
            title = WithIcon(OnBlack.Icon(icon, fontSize * 0.8, secondary), title, 4);
        }
        var cell = OnBlack.Column(1, title);

        var parts = new List<string?>();
        void Stacked(bool folded, RundownColumn c, Func<string, string>? show = null)
        {
            if (folded && config.Shows(c) && CellText(c, row).Trim() is { Length: > 0 } text) parts.Add(show?.Invoke(text) ?? text);
        }
        if (Step >= RundownFitStep.StackStartTime && config.Shows(RundownColumn.Time) && !config.Dots)
            parts.Add(labels.Select(row.Time).FirstOrDefault(t => t is not null));
        bool keys = Step >= RundownFitStep.StackKeyLength, details = Step >= RundownFitStep.StackDetails;
        Stacked(keys, RundownColumn.Key);
        Stacked(keys, RundownColumn.Length);
        Stacked(details, RundownColumn.Arrangement);
        Stacked(details, RundownColumn.Bpm, bpm => $"{bpm} BPM");
        foreach (var c in new[] { RundownColumn.Sequence, RundownColumn.Notes, RundownColumn.Description, RundownColumn.People, RundownColumn.Author, RundownColumn.Meter })
            Stacked(details, c);
        string line = string.Join(" · ", parts.Where(p => !string.IsNullOrEmpty(p)));
        if (line.Length > 0) cell.Children.Add(Text(line, Caption, secondary, align: align));
        if (Step >= RundownFitStep.StackMyNotes && config.Shows(RundownColumn.MyNotes) && RundownRow.MyNote(tab, row.Id) is { } note) cell.Children.Add(MyNote(note, false));
        return cell;
    }

    // Leaders

    /// <summary>A photo beside a name is smaller than one that stands for it.</summary>
    private double NameBadge => Math.Max(12, size * 0.7);

    private Control? LeaderCell(RundownRow row, double width)
    {
        if (row.Leaders.Count == 0) return null;
        // A narrow tile swaps names for photos, or for initials when the tile doesn't show photos.
        string style = LeaderBadges && !config.LeaderBadges ? config.LeaderPhotos ? "photo" : "initials" : config.LeaderStyle;
        Control cell;
        if (style is "photo" or "initials") cell = Badges(row.Leaders, badge, style == "photo", width, true);
        else
        {
            var names = Text(LeaderNames(row), Caption, secondary, config.Wraps(RundownColumn.Leader));
            cell = config.LeaderPhotos ? WithIcon(Badges(row.Leaders, NameBadge, true, width * 0.5, false), names, 4) : names;
        }
        AutomationProperties.SetName(cell, row.LeaderText);
        ToolTip.SetTip(cell, row.LeaderText);
        return cell;
    }

    private StackPanel Badges(IReadOnlyList<PcoLeader> leaders, double across, bool photos, double width, bool counts)
    {
        int fits = RundownLayout.VisibleBadges(leaders.Count, across, width, counts);
        var line = OnBlack.Row(RundownLayout.BadgeGap(across));
        foreach (var leader in leaders.Take(fits))
            line.Children.Add(new Avatar(leader, across, color, photos && config.PhotoSource != "localFolder" ? context.Planning : null,
                photos && config.PhotoSource != "planningCenter" ? context.People.Find(leader.Name) : null));
        if (counts && leaders.Count > fits) line.Children.Add(Text($"+{leaders.Count - fits}", Caption, secondary));
        return line;
    }
}

/// <summary>Someone's initials in a circle, and their photo once it has loaded.</summary>
public sealed class Avatar : Panel
{
    public Avatar(PcoLeader leader, double size, RelayColor tint, PlanningCenter? photos, Bitmap? own = null)
    {
        (Width, Height, VerticalAlignment, Clip) = (size, size, VerticalAlignment.Center, new EllipseGeometry(new(0, 0, size, size)));
        var initials = OnBlack.Text(leader.IsUnfilled ? "?" : PcoName.Initials(leader.Name), size * 0.42, 600, tint.ToBrush());
        initials.HorizontalAlignment = HorizontalAlignment.Center;
        Children.Add(new Border { Background = tint.Faded(0.2).ToBrush(), Child = initials });
        if (leader.IsUnfilled) return;
        if (own is not null) Children.Add(new Image { Source = own, Stretch = Stretch.UniformToFill });
        else if (photos is not null) Load(photos.Photo(leader.Photo));
    }

    private async void Load(Task<Bitmap?> photo)
    {
        if (await photo is { } image) Children.Add(new Image { Source = image, Stretch = Stretch.UniformToFill });
    }
}

/// <summary>Dims a module and says so when what it shows is out of date, like LiveDataStatus on the Mac.</summary>
public sealed class Freshness : Panel
{
    private readonly ModuleContext context;
    private readonly ContentControl holder = new() { HorizontalContentAlignment = HorizontalAlignment.Stretch, VerticalContentAlignment = VerticalAlignment.Stretch };
    private readonly Border badge;
    private readonly TextBlock title, age;
    private readonly Control offline, stale;
    private bool connected = true;
    private DateTimeOffset? last;
    private TimeSpan? limit;
    private string? reason, shownAge;

    public Freshness(ModuleContext context, double fontSize)
    {
        this.context = context;
        title = OnBlack.Text("", fontSize, 600, Brushes.White);
        age = OnBlack.Text("", fontSize, 400, OnBlack.White(0.6));
        age.FontFeatures = FontFeatureCollection.Parse("tnum");
        offline = OnBlack.Icon(Icons.CloudOff, fontSize, OnBlack.Red);
        stale = OnBlack.Icon(Icons.Clock, fontSize, Brushes.Orange);
        badge = new Border
        {
            Child = OnBlack.Row(4, offline, stale, title, age), Padding = new(8, 4), Margin = new(6), CornerRadius = new(99), Background = OnBlack.Solid, BorderThickness = new(1),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, IsVisible = false,
        };
        Children.Add(holder);
        Children.Add(badge);
    }

    public Control? Content
    {
        get => holder.Content as Control;
        set => holder.Content = value;
    }

    public bool IsCurrent => !badge.IsVisible;

    public void Set(bool connected, DateTimeOffset? last, TimeSpan? limit, string? reason)
    {
        (this.connected, this.last, this.limit, this.reason) = (connected, last, limit, reason);
        Update();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        context.Tick += Update;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        context.Tick -= Update;
        base.OnDetachedFromVisualTree(e);
    }

    private void Update()
    {
        var since = last is { } at ? context.Planning.Now() - at : (TimeSpan?)null;
        bool old = connected && since > limit;
        bool wrong = !connected || old;
        badge.IsVisible = wrong;
        holder.Opacity = wrong ? 0.5 : 1;
        if (!wrong) return;
        (offline.IsVisible, stale.IsVisible) = (!connected, connected);
        title.Text = connected ? "No new data" : "Offline";
        badge.BorderBrush = connected ? Brushes.Orange : OnBlack.Red;
        string text = since is not { } s ? "" : s.TotalSeconds < 60 ? $"{Math.Max(0, (int)s.TotalSeconds)}s ago" : s.TotalMinutes < 60 ? $"{(int)s.TotalMinutes}m ago" : $"{(int)s.TotalHours}h ago";
        if (text == shownAge) return;
        (age.Text, age.IsVisible, shownAge) = (text, text.Length > 0, text);
        OnBlack.Label(badge, string.Join(". ", new[] { title.Text, reason, text.Length > 0 ? $"Last updated {text}" : null }.Where(p => p is not null)));
    }
}
