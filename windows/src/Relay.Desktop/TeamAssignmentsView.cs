using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Who is scheduled on the plan, by team, with their gear and whether they've confirmed.</summary>
public sealed class TeamAssignmentsView : Decorator
{
    private readonly TeamAssignmentSettings settings;
    private readonly TabModel tab;
    private readonly ModuleContext context;
    private readonly PlanningCenter planning;
    private readonly TileText text;
    private readonly string moduleId;
    private readonly double size;
    private readonly IReadOnlyList<TeamMember> members;
    private readonly Freshness freshness;
    private readonly HashSet<string> waiting = [];
    private string? shown;

    public TeamAssignmentsView(ModuleModel module, TileModel tile, TabModel tab, ModuleContext context)
    {
        (this.tab, this.context, planning, moduleId) = (tab, context, context.Planning, module.Id);
        settings = new(module.Json.Obj("pcoConfig"));
        text = new(tile);
        size = text.Size;
        members = settings.Members(tab);
        Child = freshness = new Freshness(context, size * 0.6);
        Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        planning.Changed += Refresh;
        context.Tick += Refresh;
        Refresh();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        planning.Changed -= Refresh;
        context.Tick -= Refresh;
        base.OnDetachedFromVisualTree(e);
    }

    private void Refresh()
    {
        bool signedIn = planning.IsSignedIn, configured = PlanningCenter.IsConfigured(tab);
        var status = planning.StatusOf(tab);
        bool marks = context.IsLive && signedIn && configured && !tab.IsMirror && members.Count > 0;
        freshness.Set(!marks || status.Error is null, marks ? status.SucceededAt : null, PlanningCenter.StaleAfter, status.Error);
        string channels = string.Join('|', members.SelectMany(m => TeamGear.For(settings.Extras, m)).Where(g => g.Wireless is not null).Select(g => g.Shown(context.ChannelName).Text));
        string now = $"{signedIn}|{configured}|{(members.Count > 0 ? "" : $"{status.Loading}|{status.Error}")}|{context.TeamTabs.GetValueOrDefault(moduleId)}|{channels}";
        if (now == shown) return;
        shown = now;
        freshness.Content = Build(signedIn, configured, status);
    }

    private Control Build(bool signedIn, bool configured, PlanningCenter.Status status)
    {
        var align = ModuleViews.Horizontal(text.Justify);
        var body = new DockPanel { Margin = new(16) };
        void Top(Control line, double below)
        {
            line.Margin = new(0, 0, 0, below);
            DockPanel.SetDock(line, Dock.Top);
            body.Children.Add(line);
        }
        if (settings.ShowsTitle)
        {
            var title = text.Line("Planning Center", size * 0.9, text.Weight);
            title.HorizontalAlignment = align;
            Top(title, 6);
        }
        var chosen = settings.Teams(tab);
        var teams = members.Select(m => m.Team).Where(t => t.Length > 0).Distinct(StringComparer.CurrentCultureIgnoreCase).ToList();
        var heading = text.Line(teams.Count > 1 || chosen.Count == 0 ? "Team assignments" : chosen.Count == 1 ? $"Team: {chosen[0]}" : $"Teams: {string.Join(", ", chosen)}",
            size * 0.7, text.Weight);
        heading.HorizontalAlignment = align;
        Top(heading, 8);

        if (members.Count == 0)
        {
            string say = !signedIn ? "Sign in to Planning Center in Settings › Planning Center." : !configured ? "Configure service in Tab Settings."
                : status.Error is { } reason ? $"Team error: {reason}" : status.SucceededAt is null && !tab.IsMirror ? "Loading team…" : "No team data loaded.";
            var message = OnBlack.Wrapped(text.Caps(say), size * 0.6, signedIn && configured && status.Error is not null ? OnBlack.Red : text.Secondary);
            (message.VerticalAlignment, message.TextAlignment) = (VerticalAlignment.Top, ModuleViews.Alignment(text.Justify));
            body.Children.Add(message);
            return body;
        }

        IReadOnlyList<TeamMember> rows = members;
        if (teams.Count > 1)
        {
            string active = teams.FirstOrDefault(t => PcoText.Same(t, context.TeamTabs.GetValueOrDefault(moduleId))) ?? teams[0];
            var tabs = OnBlack.Row(6);
            foreach (string team in teams)
            {
                bool on = team == active;
                var button = OnBlack.Button(OnBlack.Text(text.Caps(team), Math.Max(10, size * 0.44), 600, on ? Brushes.White : text.Primary), () =>
                {
                    context.TeamTabs[moduleId] = team;
                    Refresh();
                }, null, 99, on ? OnBlack.Accent : text.Color.Faded(0.1).ToBrush());
                button.Padding = new(10, 5);
                AutomationProperties.SetName(button, team);
                AutomationProperties.SetItemStatus(button, on ? "Selected" : "");
                tabs.Children.Add(button);
            }
            Top(new ScrollViewer { Content = tabs, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled }, 8);
            rows = members.Where(m => PcoText.Same(m.Team, active)).ToList();
        }
        body.Children.Add(new FittedList(Rows(rows), 0.75, size * 0.6));
        return body;
    }

    private StackPanel Rows(IReadOnlyList<TeamMember> rows)
    {
        var list = OnBlack.Column(5);
        var clashes = TeamGear.Clashes(rows, settings.Extras);
        foreach (var team in rows.GroupBy(m => m.Team.Length > 0 ? m.Team : "Team"))
        {
            var count = RosterViews.Capsule(team.Count().ToString(), size * 0.6, 400, text.Secondary, text.Color.Faded(0.12).ToBrush(), new(5, 1));
            var line = new Border { Height = 1, Background = text.Color.Faded(0.12).ToBrush(), VerticalAlignment = VerticalAlignment.Center };
            var head = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,Auto,*"), ColumnSpacing = 8, Margin = new(0, list.Children.Count == 0 ? 2 : 7, 0, 0) };
            Grid.SetColumn(count, 1);
            Grid.SetColumn(line, 2);
            head.Children.AddRange([text.Line(team.Key, size * 0.7, 600), count, line]);
            list.Children.Add(head);
            bool two = team.Count() >= settings.TwoColumnsAt;
            Panel cards = two ? new UniformGrid { Columns = 2, ColumnSpacing = 8, RowSpacing = 8 } : OnBlack.Column(5);
            foreach (var member in team) cards.Children.Add(Card(member, two, clashes));
            list.Children.Add(cards);
        }
        return list;
    }

    private static (RelayColor Color, string Label, string Icon) Look(string status) => status switch
    {
        "pending" => (new(1, 0.84, 0.04), "Pending", Icons.Question),
        "confirmed" => (new(0.19, 0.82, 0.35), "Confirmed", Icons.Check),
        "declined" => (new(1, 0.27, 0.23), "Declined", Icons.Close),
        _ => (new(0.56, 0.56, 0.58, 0.5), "", ""),
    };

    private Border Card(TeamMember m, bool two, IReadOnlyDictionary<string, IReadOnlyDictionary<string, string>> clashes)
    {
        var (color, label, symbol) = Look(m.Status);
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 10 };
        if (settings.ShowsAvatars) row.Children.Add(PeoplePhotos.Circle(m.Person, Math.Max(42, size * 1.95), Photo(m), color.Faded(color.Alpha * 0.35).ToBrush()));
        else row.ColumnDefinitions[0].Width = new(0);

        var words = OnBlack.Column(4);
        words.VerticalAlignment = VerticalAlignment.Center;
        words.Children.Add(RosterViews.Capsule(text.Caps(m.Position).ToUpperInvariant(), Math.Max(9.5, size * 0.4), 700, text.Color.Faded(0.9).ToBrush(), text.Color.Faded(0.09).ToBrush(), new(7, 3)));
        words.Children.Add(text.Line(m.Person, size * 0.7, text.Weight));
        var times = OnBlack.Row(4);
        foreach (string time in m.Times)
            times.Children.Add(RosterViews.Capsule(time, Math.Max(8, size * 0.34), 500, text.Secondary, text.Color.Faded(0.1).ToBrush(), new(6, 2)));
        var gear = new WrapPanel { ItemSpacing = two ? 6 : 8, LineSpacing = 4, VerticalAlignment = VerticalAlignment.Center };
        foreach (var item in TeamGear.For(settings.Extras, m))
            gear.Children.Add(Chip(item, item.Key is { } key && clashes.TryGetValue(key, out var people) && people.ContainsKey(m.Key), two));
        if (two && gear.Children.Count > 0) words.Children.Add(new WrapPanel { ItemSpacing = 6, LineSpacing = 5, Children = { times, gear } });
        else if (times.Children.Count > 0) words.Children.Add(times);
        Grid.SetColumn(words, 1);
        row.Children.Add(words);

        var side = OnBlack.Row(two ? 8 : 10);
        if (!two && gear.Children.Count > 0) side.Children.Add(gear);
        if (settings.ShowsStatus) side.Children.Add(Badge(m.Status, color, label, symbol));
        Grid.SetColumn(side, 2);
        row.Children.Add(side);
        return new Border
        {
            Child = row, Padding = new(8, 5), CornerRadius = new(8), Tag = FittedList.Row,
            Background = (settings.IsSimple ? text.Color.Faded(0.08) : color.Faded(m.Status is "pending" or "confirmed" or "declined" ? 0.14 : 0.04)).ToBrush(),
        };
    }

    private Avalonia.Media.Imaging.Bitmap? Photo(TeamMember m)
    {
        if (settings.PhotoSource != "planningCenter" && context.People.Find(m.Person, m.PersonId) is { } local) return local;
        if (settings.PhotoSource == "localFolder") return null;
        var task = planning.Photo(m.Photo);
        if (task.IsCompletedSuccessfully) return task.Result;
        if (m.Photo is { } url && waiting.Add(url)) Arrive(task);
        return null;

        async void Arrive(Task<Avalonia.Media.Imaging.Bitmap?> photo)
        {
            if (await photo is null) return;
            shown = null;
            Refresh();
        }
    }

    private Border Badge(string status, RelayColor color, string label, string symbol)
    {
        double words = Math.Clamp(size * 0.46, 9.5, 12.5), icon = Math.Clamp(size * 0.56, 11.5, 14.5), across = Math.Max(26, icon + 12);
        Border badge;
        if (settings.IsSimple)
        {
            var row = OnBlack.Row(4, new Border { Width = 6, Height = 6, CornerRadius = new(3), Background = color.ToBrush(), VerticalAlignment = VerticalAlignment.Center });
            if (label.Length > 0) row.Children.Add(OnBlack.Text(label, words, 600, color.Faded(0.95).ToBrush()));
            badge = new Border { Child = row, Padding = new(7, 2), CornerRadius = new(99), Background = color.Faded(label.Length > 0 ? 0.16 : 0.04).ToBrush(), VerticalAlignment = VerticalAlignment.Center };
        }
        else
        {
            Control mark = symbol.Length > 0 ? OnBlack.Icon(symbol, icon, color.ToBrush())
                : new Border { Width = icon, Height = icon, CornerRadius = new(icon / 2), Background = color.ToBrush(), VerticalAlignment = VerticalAlignment.Center };
            mark.HorizontalAlignment = HorizontalAlignment.Center;
            badge = new Border { Child = mark, Width = across, Height = across, CornerRadius = new(across / 2), Background = color.Faded(symbol.Length > 0 ? 0.24 : 0.06).ToBrush(), VerticalAlignment = VerticalAlignment.Center };
        }
        AutomationProperties.SetName(badge, label.Length > 0 ? label : "No answer yet");
        ToolTip.SetTip(badge, label.Length > 0 ? label : "No answer yet");
        return badge;
    }

    private static readonly RelayColor Orange = new(1, 0.62, 0.04);

    private Border Chip(GearItem item, bool clash, bool two)
    {
        var (value, offline) = item.Shown(context.ChannelName);
        bool warns = clash || offline;
        var tint = warns ? Orange : item.Wireless is not null ? RelayColor.White.Faded(0.9) : item.IsRoster ? new(0.87, 0.78, 0.55)
            : item.Type == GearItem.Notes ? RelayColor.White.Faded(0.55) : new RelayColor(0.82, 0.72, 0.58);
        var fill = warns ? Orange.Faded(0.12) : item.Wireless is not null ? RelayColor.Black.Faded(0.16) : item.IsRoster ? RelayColor.Black.Faded(0.14)
            : item.Type == GearItem.Notes ? text.Color.Faded(0.06) : RelayColor.Black.Faded(0.12);
        var words = OnBlack.Text(value, two ? Math.Max(8.5, size * 0.36) : Math.Max(10.5, size * 0.44), 600, (warns ? Orange : text.Color).Faded(0.95).ToBrush());
        (words.TextTrimming, words.MaxWidth) = (TextTrimming.CharacterEllipsis, 220);
        var chip = new Border
        {
            Child = OnBlack.Row(4, OnBlack.Text(item.Title.ToUpperInvariant(), two ? Math.Max(7.5, size * 0.28) : Math.Max(8.5, size * 0.32), 700, tint.Faded(tint.Alpha * 0.92).ToBrush()), words),
            MinWidth = two ? 0 : Math.Max(98, size * 4.1), MinHeight = two ? Math.Max(22, size * 1.02) : Math.Max(30, size * 1.24),
            Padding = two ? new(6, 2) : new(9, 4), CornerRadius = new(8), Background = fill.ToBrush(),
            BorderBrush = tint.Faded(clash ? 0.75 : offline ? 0.32 : 0.18).ToBrush(), BorderThickness = new(clash ? 1.5 : 1),
        };
        AutomationProperties.SetName(chip, $"{item.Title} {value}");
        if (clash) ToolTip.SetTip(chip, "Shared with someone else at this service");
        return chip;
    }
}

/// <summary>A list that shrinks to fit its height, down to a limit, then counts the rows that still don't fit.</summary>
public sealed class FittedList : Panel
{
    /// <summary>Marks the controls that count as rows.</summary>
    public const string Row = "row";
    private const double Footer = 24;

    private readonly Control list;
    private readonly double smallest;
    private readonly TextBlock label;
    private readonly Border more;
    private double scale = 1;

    public int Hidden { get; private set; }

    public FittedList(Control list, double smallest, double fontSize)
    {
        (this.list, this.smallest, ClipToBounds) = (list, smallest, true);
        label = OnBlack.Text("", fontSize, 600, Brushes.White);
        more = new Border
        {
            Child = label, Padding = new(8, 3), CornerRadius = new(99), Background = new SolidColorBrush(Colors.Black, 0.7), IsVisible = false,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
        };
        list.RenderTransformOrigin = RelativePoint.TopLeft;
        Children.AddRange([list, more]);
    }

    protected override Size MeasureOverride(Size available)
    {
        double width = double.IsFinite(available.Width) ? available.Width : 400;
        list.Measure(new(width, double.PositiveInfinity));
        scale = double.IsFinite(available.Height) && list.DesiredSize.Height > available.Height && list.DesiredSize.Height > 0
            ? Math.Max(smallest, available.Height / list.DesiredSize.Height) : 1;
        if (scale < 1) list.Measure(new(width / scale, double.PositiveInfinity));
        more.Measure(available);
        return new(width, Math.Min(available.Height, list.DesiredSize.Height * scale));
    }

    protected override Size ArrangeOverride(Size size)
    {
        list.Arrange(new(0, 0, size.Width / scale, list.DesiredSize.Height));
        list.RenderTransform = new ScaleTransform(scale, scale);
        more.Arrange(new(size));
        Dispatcher.UIThread.Post(Count);
        return size;
    }

    private void Count()
    {
        int hidden = 0;
        if (list.Bounds.Height * scale > Bounds.Height + 0.5)
        {
            double room = (Bounds.Height - Footer) / scale;
            hidden = Avalonia.VisualTree.VisualExtensions.GetVisualDescendants(list).OfType<Border>()
                .Count(b => b.Tag as string == Row && b.TranslatePoint(new(0, b.Bounds.Height), list) is { } bottom && bottom.Y > room);
        }
        if (hidden == Hidden) return;
        Hidden = hidden;
        label.Text = $"+{hidden} more";
        AutomationProperties.SetName(more, $"{hidden} more assignments not shown");
        more.IsVisible = hidden > 0;
    }
}
