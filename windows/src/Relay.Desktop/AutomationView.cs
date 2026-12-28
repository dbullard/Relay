using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>An output that a new node should be linked from, when a link was dropped on empty canvas.</summary>
public sealed record PendingLink(GraphNode From, string Port, string Name);

/// <summary>Automation View: the board's nodes and the links between them.</summary>
public sealed class AutomationView : Panel
{
    // Below the first, cards show only their names; above the second, their settings are back.
    private const double BriefBelow = 0.55, FullAbove = 0.65, InputReach = 60;

    private readonly ModuleContext modules;
    private readonly AppSettings settings;
    private readonly Action<PendingLink?, Point> addNode;
    private readonly DotGrid grid = new() { IsHitTestVisible = false };
    private readonly Canvas world = new(), overlay = new();
    private readonly WireLayer wires;
    private readonly Border empty, refusal;
    private readonly Dictionary<string, (string Key, NodeCard Card)> cards = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> selected = new(StringComparer.OrdinalIgnoreCase);
    private readonly DispatcherTimer refusalTimer = new() { Interval = TimeSpan.FromSeconds(3) };

    private AutomationGraph graph = new(AutomationGraph.Create());
    private Dictionary<string, (double X, double Y)> positions = [];
    private readonly Dictionary<string, (double X, double Y)> lined = new(StringComparer.OrdinalIgnoreCase);
    private string? shownTab, selectedLink, hoveredLink;
    private DashboardFile? shownFile;
    private Point pan;
    private double zoom = 1;
    private bool isBrief, needsFit = true;
    private Point pointer;
    private Drag? drag;
    private (Action<string, Relay.Core.Automation.KeyModifiers> Heard, Action Ended)? recording;

    private static AutomationGraph? copied;
    private static List<string> copiedIds = [];

    private enum DragKind { Pan, Marquee, Nodes, Link }

    private sealed record Drag(DragKind Kind, Point Start, Point Pan)
    {
        public bool Moved { get; set; }
        public Dictionary<string, (double X, double Y)> From { get; init; } = [];
        public string Port { get; init; } = "";
        public string NodeId { get; init; } = "";
        public Point At { get; set; }
        public HashSet<string> Before { get; init; } = [];
    }

    public event Action? ViewportChanged;

    public Thickness Covered { get; set; }
    public Automations Automations { get; }
    public ModuleContext Modules => modules;
    public DashboardSession Session => Automations.Session;
    public AutomationRuntime Runtime => Automations.Runtime;
    public double Zoom => zoom;
    public IReadOnlyCollection<string> Selected => selected;

    /// <param name="addNode">Opens Add Node. The point is where the new node goes, on the board.</param>
    public AutomationView(Automations automations, ModuleContext modules, AppSettings settings, Action<PendingLink?, Point> addNode)
    {
        (Automations, this.modules, this.settings, this.addNode) = (automations, modules, settings, addNode);
        (Background, ClipToBounds, Focusable) = (Brushes.Black, true, true);
        AutomationProperties.SetName(this, "Automation View");
        wires = new WireLayer(this) { IsHitTestVisible = false };
        (world.HorizontalAlignment, world.VerticalAlignment, world.RenderTransformOrigin) = (HorizontalAlignment.Left, VerticalAlignment.Top, RelativePoint.TopLeft);
        empty = OnBlack.Glass(new Panel(), 14);
        (empty.HorizontalAlignment, empty.VerticalAlignment, empty.IsVisible, empty.Padding) = (HorizontalAlignment.Center, VerticalAlignment.Center, false, new(20, 16));
        refusal = new Border
        {
            IsVisible = false, IsHitTestVisible = false, Padding = new(14, 9), CornerRadius = new(17), Background = new SolidColorBrush(Colors.Black, 0.88), BorderBrush = OnBlack.Red,
            BorderThickness = new(1), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Margin = new(0, 0, 0, 76),
        };
        Children.AddRange([grid, wires, world, overlay, empty, refusal]);
        refusalTimer.Tick += (_, _) => { refusalTimer.Stop(); refusal.IsVisible = false; };
        Session.Changed += OnChanged;
        Runtime.NodeChanged += id => { if (IsVisible && cards.TryGetValue(id, out var entry)) entry.Card.RefreshLive(); };
        Automations.Heard += () => { if (IsVisible) RefreshLive(); };
        automations.Second += () => { if (IsVisible) RefreshLive(); };
        SizeChanged += (_, _) => { if (needsFit) Dispatcher.UIThread.Post(Fit, DispatcherPriority.Loaded); else ApplyViewport(); };
    }

    // What nodes are called

    private (TabModel Tab, TileModel Tile, ButtonGroup Group)? ButtonTile(string id)
    {
        foreach (var tab in Session.File?.Tabs ?? [])
            foreach (var tile in tab.Tiles)
                if (tile.Modules.FirstOrDefault(m => m.Type == "button" && Json.SameId(m.Id, id)) is { } module) return (tab, tile, new(module));
        return null;
    }

    public string NameOf(AutomationGraph? board, GraphNode node)
    {
        if (node.Kind.Key == "utility.variable") return (board ?? graph).Settings(node).Str("name")?.Trim() is { Length: > 0 } name ? name : node.Kind.Title;
        if (node.Kind.Key != NodeCatalog.Button) return node.Kind.Title;
        if (ButtonTile(node.Id) is not var (_, tile, group) || group.Buttons.Count == 0) return node.Kind.Title;
        string first = group.Buttons[0].Title.Trim();
        if (group.Buttons.Count == 1) return first.Length > 0 ? first : node.Kind.Title;
        return tile.Name.Trim() is { Length: > 0 } own ? own : first.Length > 0 ? $"{first} +{group.Buttons.Count - 1}" : $"Button Group ({group.Buttons.Count})";
    }

    /// <summary>The tab a node's tile is on. The board can be shared by all of them.</summary>
    public string? TabOf(AutomationGraph board, GraphNode node)
    {
        if (!node.FromTile || Session.File is not { } file || file.Tabs.Count < 2) return null;
        var tab = node.Kind.Key == NodeCatalog.Button ? ButtonTile(node.Id)?.Tab
            : file.Tabs.FirstOrDefault(t => Json.SameId(AutomationGraph.TileNodeId(t.Id, node.Kind.Key), node.Id));
        return tab?.Name;
    }

    /// <summary>The tab whose people and plan a node uses.</summary>
    public TabModel? TabFor(GraphNode node) => Runtime.Sources.TabOf(Session.Tab is { } tab && AutomationBoards.HasOwnBoard(tab) ? tab.Id : null, node);

    /// <summary>A tile with several buttons has an output for each.</summary>
    public IReadOnlyList<(string Port, string Label)> OutputsOf(AutomationGraph board, GraphNode node) =>
        node.Kind.Key == NodeCatalog.Button && ButtonTile(node.Id) is var (_, _, group) && group.Buttons.Count > 1
            ? [.. group.Buttons.Select(b => (Ports.Button(node.Id, b.Id), b.Title.Trim() is { Length: > 0 } title ? title : "Button"))] : board.Outputs(node);

    // Drawing

    private void OnChanged(SessionChange change)
    {
        if (!IsVisible)
        {
            // Another dashboard or tab opens at its own place.
            if (shownFile is not null && !Session.IsOpen) (shownFile, needsFit) = (null, true);
            return;
        }
        Refresh(change);
    }

    protected override void OnPropertyChanged(AvaloniaPropertyChangedEventArgs change)
    {
        base.OnPropertyChanged(change);
        if (change.Property != IsVisibleProperty || wires is null) return;
        if (IsVisible) Refresh(SessionChange.Structure);
        else StopRecording();
    }

    /// <summary>Redraws every card, for something outside the dashboard such as a new MIDI device.</summary>
    public void RebuildCards()
    {
        cards.Clear();
        Refresh(SessionChange.Structure);
    }

    public void Refresh(SessionChange change)
    {
        string? tab = Session.Tab?.Id;
        // Boards are shared, so moving between tabs usually shows the same one and stays put.
        var board = Session.Board;
        graph = board ?? new AutomationGraph(AutomationGraph.Create());
        bool isOther = shownFile is null || !Json.SameId(tab, shownTab) && cards.Count > 0 && !graph.Nodes.Keys.Any(cards.ContainsKey);
        (shownTab, shownFile) = (tab, Session.File);
        if (drag?.Kind != DragKind.Nodes) positions = graph.Positions();
        selected.RemoveWhere(id => !graph.Nodes.ContainsKey(id));
        if (graph.Links.All(l => l.Json.Str("id") != selectedLink)) selectedLink = null;
        hoveredLink = null;

        // Names and links show on more than their own card, so a card is redrawn when any of them change.
        string shared = $"{Session.CanEdit}|{Automations.OscPort}|{Automations.ListensToMidi}|{string.Join(',', graph.Variables.Select(v => v.Id + graph.VariableName(v) + graph.Settings(v).Str("valueType")))}";
        var shown = new List<Control>();
        foreach (var node in graph.Nodes.Values)
        {
            string key = CardKey(node, shared);
            if (!cards.TryGetValue(node.Id, out var entry)) entry = (key, MakeCard(node));
            // A field being typed in keeps its card: the change came from there.
            else if (change == SessionChange.Structure && entry.Key != key) entry = (key, MakeCard(node));
            else if (change == SessionChange.Content && entry.Key != key) entry.Card.RefreshLive();
            cards[node.Id] = entry;
            shown.Add(entry.Card);
        }
        foreach (string gone in cards.Keys.Where(id => !graph.Nodes.ContainsKey(id)).ToList()) cards.Remove(gone);
        if (!world.Children.SequenceEqual(shown))
        {
            world.Children.Clear();
            world.Children.AddRange(shown);
        }
        PlaceUnplaced();
        PlaceCards();
        ShowEmpty(board is null);
        if (isOther || needsFit)
        {
            needsFit = true;
            Dispatcher.UIThread.Post(Fit, DispatcherPriority.Loaded);
        }
        ApplyViewport();
    }

    private string CardKey(GraphNode node, string shared)
    {
        // These count up while automations run, and show without a new card.
        var saved = (System.Text.Json.Nodes.JsonObject)graph.Settings(node).DeepClone();
        foreach (string field in new[] { "id", "currentState", "currentCount", "currentStep", "isEnabled", "currentTextValue", "currentNumberValue", "currentBooleanValue", "lastUpdatedAt", "sourceNodeId" })
            saved.Remove(field);
        var links = graph.Links.Where(l => l.IsEnabled && (Json.SameId(graph.FromNode(l), node.Id) || Json.SameId(graph.ToNode(l), node.Id))).Select(l => l.FromPort + ">" + l.ToPort);
        return $"{shared}|{node.Kind.Key}|{NameOf(graph, node)}|{TabOf(graph, node)}|{string.Join(',', OutputsOf(graph, node))}|{string.Join(',', links)}|{saved.ToJsonString()}|{AlsoShown(node)}";
    }

    // How each node's settings were left: the part of a Console node that's shown, and the actions that are open.
    public Dictionary<string, string> Sections { get; } = new(StringComparer.OrdinalIgnoreCase);
    public HashSet<string> OpenRows { get; } = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>Draws one card again, for something that isn't on the board, such as which channel someone has.</summary>
    public void RebuildCard(string id)
    {
        cards.Remove(id);
        Refresh(SessionChange.Structure);
    }

    /// <summary>What a card shows that its settings don't have: its actions, and what's linked to it.</summary>
    private string AlsoShown(GraphNode node)
    {
        var parts = (node.Kind.Also ?? []).Select(t => graph.Part(t, node.Id)?.ToJsonString());
        return string.Join('|', node.Kind.Key switch
        {
            ConsoleNode.Key => parts.Concat(ConsoleNode.Members(graph, node, TabFor).Select(m => m.Label)).Concat(ConsoleNode.PlanItems(graph, node, TabFor).Select(i => $"{i.Title} {i.Key}")),
            VistaCommand.Key => ConsoleNode.Titles(graph, node, TabFor),
            WirelessSend.Shure or WirelessSend.Sennheiser => Runtime.LinkedTexts(graph, node).Concat(ConsoleNode.Linked(graph, node, People.Node) ? ConsoleNode.Members(graph, node, TabFor).Select(m => m.Label) : []),
            People.Node => parts.Concat(People.TeamsOf(TabFor(node))), _ => parts,
        });
    }

    private NodeCard MakeCard(GraphNode node)
    {
        var card = new NodeCard(this, graph, node);
        card.SetBrief(isBrief && !selected.Contains(node.Id));
        card.SizeChanged += (_, _) => { PlaceCard(card); wires.InvalidateVisual(); };
        card.PointerPressed += (_, e) => CardPressed(card, e);
        card.OutputPressed += (from, port, e) =>
        {
            if (!Session.CanEdit) return;
            Focus();
            BeginDrag(e, new(DragKind.Link, e.GetPosition(this), pan) { NodeId = from.Node.Id, Port = port, At = e.GetPosition(this) });
            foreach (var other in cards.Values.Select(c => c.Card).Where(c => c != from && LinkPolicy.Refusal(from.Node, c.Node, "", "") is not null)) other.Show(NodeCard.Look.Faded);
        };
        return card;
    }

    private void RefreshLive()
    {
        foreach (var (_, card) in cards.Values) card.RefreshLive();
    }

    /// <summary>Nodes that never had a place, such as a tile's, line up down the left.</summary>
    private void PlaceUnplaced()
    {
        // One that was lined up before stays there when others are added.
        foreach (string id in lined.Keys.Where(id => !graph.Nodes.ContainsKey(id)).ToList()) lined.Remove(id);
        foreach (var (id, at) in lined) positions.TryAdd(id, at);
        double y = positions.Count > 0 ? positions.Values.Max(p => p.Y) + 260 : 200;
        double x = positions.Count > 0 ? positions.Values.Min(p => p.X) : 300;
        foreach (string id in graph.Nodes.Keys.Where(id => !positions.ContainsKey(id)))
        {
            positions[id] = lined[id] = (x, y);
            y += 260;
        }
    }

    private void PlaceCards()
    {
        foreach (var (_, card) in cards.Values) PlaceCard(card);
        wires.InvalidateVisual();
    }

    private void PlaceCard(NodeCard card)
    {
        if (!positions.TryGetValue(card.Node.Id, out var at)) return;
        Canvas.SetLeft(card, at.X - NodeCard.CardWidth / 2);
        Canvas.SetTop(card, at.Y - card.Bounds.Height / 2);
    }

    private void ShowLooks()
    {
        foreach (var (_, card) in cards.Values)
        {
            card.Show(selected.Contains(card.Node.Id) ? NodeCard.Look.Selected : NodeCard.Look.Plain);
            // One that's selected opens up, so it can be edited while zoomed out.
            card.SetBrief(isBrief && !selected.Contains(card.Node.Id));
        }
        wires.InvalidateVisual();
        RefreshOverlay();
    }

    private void ShowEmpty(bool isLinked)
    {
        empty.IsVisible = isLinked || graph.Nodes.Count == 0;
        if (!empty.IsVisible || Session.Tab is not { } tab) return;
        var first = OnBlack.Row(8, OnBlack.Icon(isLinked ? Icons.Lock : Icons.Copy, 14, OnBlack.Secondary), OnBlack.Text(isLinked ? $"“{tab.Name}” runs the automation of the computer it’s synced from."
            : "This automation runs on every tab.", 13.5, 600));
        first.HorizontalAlignment = HorizontalAlignment.Center;
        var column = OnBlack.Column(11, first);
        if (!isLinked)
        {
            column.Children.Add(OnBlack.Text("Add a trigger to get started: double-click the canvas or use Add Node.", 12.5, 400, OnBlack.Secondary));
            var add = OnBlack.Button(OnBlack.Row(6, OnBlack.Icon(Icons.Plus, 12, Brushes.White), OnBlack.Text("Add Node", 13, 600, Brushes.White)), () => addNode(null, Center), null, 7, OnBlack.Accent);
            (add.HorizontalAlignment, add.IsEnabled) = (HorizontalAlignment.Center, Session.CanEdit);
            column.Children.Add(add);
        }
        empty.Child = column;
    }

    // Viewport

    private Rect VisibleArea => new Rect(Bounds.Size).Deflate(Covered);
    public Point Center => ToBoard(VisibleArea.Center);
    public Point ToBoard(Point p) => new((p.X - pan.X) / zoom, (p.Y - pan.Y) / zoom);
    public Point ToScreen(Point p) => new(p.X * zoom + pan.X, p.Y * zoom + pan.Y);

    public Rect RectOf(string id)
    {
        var at = positions.GetValueOrDefault(id);
        double height = cards.TryGetValue(id, out var entry) && entry.Card.Bounds.Height > 0 ? entry.Card.Bounds.Height : 220;
        return new(at.X - NodeCard.CardWidth / 2, at.Y - height / 2, NodeCard.CardWidth, height);
    }

    public void Fit()
    {
        var area = VisibleArea.Deflate(32);
        if (!IsVisible || area.Width <= 0 || area.Height <= 0) return;
        needsFit = false;
        if (cards.Count == 0) (zoom, pan) = (1, default);
        else
        {
            var all = cards.Keys.Select(RectOf).Aggregate((a, b) => a.Union(b)).Inflate(new Thickness(12, 0, 24, 0));
            zoom = Math.Clamp(Math.Min(area.Width / all.Width, area.Height / all.Height), DashboardCanvas.MinZoom, 1);
            pan = new(area.Center.X - all.Center.X * zoom, area.Center.Y - all.Center.Y * zoom);
        }
        ApplyViewport();
    }

    public void ZoomTo(double value, Point? around = null)
    {
        var anchor = around ?? VisibleArea.Center;
        var kept = ToBoard(anchor);
        zoom = Math.Clamp(value, DashboardCanvas.MinZoom, DashboardCanvas.MaxZoom);
        pan = new(anchor.X - kept.X * zoom, anchor.Y - kept.Y * zoom);
        ApplyViewport();
    }

    private void ApplyViewport()
    {
        world.RenderTransform = new MatrixTransform(Matrix.CreateScale(zoom, zoom) * Matrix.CreateTranslation(pan.X, pan.Y));
        bool brief = isBrief ? zoom < FullAbove : zoom < BriefBelow;
        if (brief != isBrief)
        {
            isBrief = brief;
            foreach (var (_, card) in cards.Values) card.SetBrief(isBrief && !selected.Contains(card.Node.Id));
        }
        grid.Show(pan, zoom, settings.ShowGrid);
        wires.InvalidateVisual();
        RefreshOverlay();
        ViewportChanged?.Invoke();
    }

    protected override void OnPointerWheelChanged(PointerWheelEventArgs e)
    {
        base.OnPointerWheelChanged(e);
        if (e.KeyModifiers.HasFlag(Avalonia.Input.KeyModifiers.Control)) ZoomTo(zoom * Math.Pow(1.1, e.Delta.Y), e.GetPosition(this));
        else
        {
            var by = e.KeyModifiers.HasFlag(Avalonia.Input.KeyModifiers.Shift) ? new Vector(e.Delta.Y, e.Delta.X) : e.Delta;
            pan += by * 50;
            ApplyViewport();
        }
        e.Handled = true;
    }

    // Links

    public Point OutputPoint(string id, string port)
    {
        var rect = RectOf(id);
        return new(rect.Right, rect.Center.Y + (cards.TryGetValue(id, out var entry) ? entry.Card.OutputOffset(port) : 0));
    }

    public Point InputPoint(string id) => new(RectOf(id).X, RectOf(id).Center.Y);

    /// <summary>The four points of a link's curve, on the board.</summary>
    public static (Point A, Point B, Point C, Point D) Curve(Point from, Point to)
    {
        double reach = Math.Max(60, Math.Abs(to.X - from.X) * 0.5);
        return (from, from + new Vector(reach, 0), to - new Vector(reach, 0), to);
    }

    private IEnumerable<(string Id, bool IsData, Point From, Point To)> DrawnLinks()
    {
        foreach (var link in graph.Links)
            if (link.IsEnabled && link.Kind != "identity" && link.Json.Str("id") is { } id && graph.FromNode(link) is { } from && graph.ToNode(link) is { } to
                && graph.Nodes.TryGetValue(from, out var source) && graph.Nodes.ContainsKey(to))
                yield return (id, source.Kind.Role is NodeRole.Source or NodeRole.Variable, OutputPoint(from, link.FromPort), InputPoint(to));
    }

    private string? LinkAt(Point screen)
    {
        var at = ToBoard(screen);
        double reach = 8 / zoom;
        string? best = null;
        foreach (var (id, _, from, to) in DrawnLinks())
        {
            var curve = Curve(from, to);
            for (int i = 0; i <= 40; i++)
            {
                double distance = Point.Distance(OnCurve(curve, i / 40.0), at);
                // Between two samples of a long link there can be more than the reach.
                if (distance < reach + Point.Distance(from, to) / 70) (best, reach) = (id, Math.Min(reach, distance));
            }
        }
        return best;
    }

    private static Point OnCurve((Point A, Point B, Point C, Point D) c, double t)
    {
        double u = 1 - t;
        return c.A * (u * u * u) + c.B * (3 * u * u * t) + c.C * (3 * u * t * t) + c.D * (t * t * t);
    }

    private void SelectLink(string? id)
    {
        if (id is not null) selected.Clear();
        selectedLink = id;
        ShowLooks();
    }

    public void DeleteLink(string id)
    {
        if (!Session.CanEdit) return;
        selectedLink = null;
        Session.EditBoard("Delete Link", g => g.Unlink(l => Json.SameId(l.Json.Str("id"), id)));
    }

    /// <summary>Links two nodes, or says why not.</summary>
    public bool Connect(string fromId, string port, string toId)
    {
        if (!Session.CanEdit || !graph.Nodes.TryGetValue(fromId, out var from) || !graph.Nodes.TryGetValue(toId, out var to)) return false;
        string source = NameOf(graph, from);
        if (LinkPolicy.Refusal(from, to, source, NameOf(graph, to)) is { } why)
        {
            Refuse(why);
            return false;
        }
        if (!graph.HasFreeOutput(from, to))
        {
            Refuse($"every output of {source} is already linked. Remove a link or add an output first.");
            return false;
        }
        Session.EditBoard("Link Nodes", g => g.Link(g.Nodes[fromId], port, g.Nodes[toId]));
        return true;
    }

    private void Refuse(string why)
    {
        refusal.Child = OnBlack.Row(8, OnBlack.Icon(Icons.Warning, 13, OnBlack.Red), OnBlack.Text($"Can’t link: {why}", 12.5, 600, Brushes.White));
        refusal.IsVisible = true;
        refusalTimer.Stop();
        refusalTimer.Start();
    }

    private string? NodeNear(Point board, string except)
    {
        string? inside = cards.Keys.Reverse().FirstOrDefault(id => !Json.SameId(id, except) && RectOf(id).Contains(board));
        if (inside is not null) return inside;
        // Close to an input dot counts too.
        return cards.Keys.Where(id => !Json.SameId(id, except) && cards[id].Card.HasInput).Select(id => (id, Distance: Point.Distance(InputPoint(id), board) * zoom))
            .Where(n => n.Distance < InputReach / 2).OrderBy(n => n.Distance).FirstOrDefault().id;
    }

    // Adding and changing nodes

    /// <summary>Adds a node, linked when it came from a dropped link. Its top left corner, or its input, goes at the point.</summary>
    public void Add(string kind, Point at, PendingLink? link)
    {
        string id = Json.NewId();
        double half = NodeCard.CardWidth / 2;
        var center = link is not null ? new Point(at.X + half, at.Y) : Free(at);
        Session.EditBoard("Add Node", g =>
        {
            var node = g.Add(kind, center.X, center.Y, id);
            if (link is not null && g.Nodes.TryGetValue(link.From.Id, out var from) && LinkPolicy.Refusal(from, node, "", "") is null && g.HasFreeOutput(from, node))
                g.Link(from, link.Port, node);
        });
        Select([id]);
        Focus();
    }

    /// <summary>A new node goes beside any that's already in its place.</summary>
    private Point Free(Point at)
    {
        for (int i = 0; i < 40; i++)
        {
            var rect = new Rect(at.X - NodeCard.CardWidth / 2, at.Y - 110, NodeCard.CardWidth, 220);
            if (cards.Keys.Select(id => RectOf(id).Inflate(16)).FirstOrDefault(r => r.Intersects(rect)) is not { Width: > 0 } taken) return at;
            at = new(at.X, taken.Bottom + 112);
        }
        return at;
    }

    public void Select(IEnumerable<string> ids)
    {
        selected.Clear();
        selected.UnionWith(ids);
        selectedLink = null;
        ShowLooks();
    }

    private void SelectAll() => Select(graph.Nodes.Keys);

    private void DeleteSelection()
    {
        if (!Session.CanEdit) return;
        if (selectedLink is { } link)
        {
            DeleteLink(link);
            return;
        }
        var ids = selected.Where(id => graph.Nodes[id] is { FromTile: false }).ToList();
        if (ids.Count > 0) Session.EditBoard(ids.Count == 1 ? "Remove Node" : "Remove Nodes", g => g.Remove(ids));
    }

    private List<string> Copyable => selected.Where(id => graph.Nodes[id] is { FromTile: false, Kind.OnWindows: true }).ToList();

    private bool Copy()
    {
        if (Copyable is not { Count: > 0 } ids) return false;
        // A copy of the whole board, so later changes here don't change what's pasted.
        copied = new AutomationGraph((System.Text.Json.Nodes.JsonObject)graph.Json.DeepClone());
        copiedIds = ids;
        return true;
    }

    private void Cut()
    {
        if (!Session.CanEdit || !Copy()) return;
        var ids = copiedIds;
        Session.EditBoard("Cut Nodes", g => g.Remove(ids));
    }

    private void Paste(Point? at)
    {
        if (!Session.CanEdit || copied is not { } from || copiedIds.Count == 0) return;
        var places = from.Positions();
        var center = new Point(copiedIds.Average(id => places.GetValueOrDefault(id).X), copiedIds.Average(id => places.GetValueOrDefault(id).Y));
        // Over the middle of the original it would be hidden, so it moves over a little.
        var to = at ?? (cards.Keys.Any(id => copiedIds.Contains(id)) ? center + new Vector(48, 48) : Center);
        IReadOnlyList<string> added = [];
        Session.EditBoard("Paste Nodes", g => added = g.Copy(from, copiedIds, to.X - center.X, to.Y - center.Y));
        Select(added);
    }

    public void Duplicate()
    {
        if (!Session.CanEdit || Copyable is not { Count: > 0 } ids) return;
        IReadOnlyList<string> added = [];
        Session.EditBoard("Duplicate Node", g => added = g.Copy(new AutomationGraph((System.Text.Json.Nodes.JsonObject)g.Json.DeepClone()), ids, 48, 48));
        Select(added);
    }

    private void MoveTo(string name, IReadOnlyDictionary<string, Point> places, string? key = null) => Session.EditBoard(name, g =>
    {
        foreach (var (id, at) in places) g.Move(id, Math.Round(at.X), Math.Round(at.Y));
    }, SessionChange.Structure, key);

    private void Nudge(double dx, double dy)
    {
        if (!Session.CanEdit || selected.Count == 0) return;
        MoveTo("Move Node", selected.ToDictionary(id => id, id => new Point(positions[id].X + dx, positions[id].Y + dy)), "nudge-nodes");
    }

    public void TidyUp()
    {
        var ids = selected.Count >= 2 ? selected.ToList() : graph.Nodes.Keys.ToList();
        if (!Session.CanEdit || ids.Count < 2) return;
        var rects = ids.ToDictionary(id => id, RectOf);
        var links = graph.Links.Where(l => l.IsEnabled).Select(l => (graph.FromNode(l) ?? "", graph.ToNode(l) ?? "")).ToList();
        MoveTo("Tidy Up", TidyLayout.Place(rects, links));
    }

    private void Align(Func<Rect, Rect, Point> place, string name)
    {
        if (!Session.CanEdit || selected.Count < 2) return;
        var rects = selected.ToDictionary(id => id, RectOf);
        var all = rects.Values.Aggregate((a, b) => a.Union(b));
        MoveTo(name, rects.ToDictionary(r => r.Key, r => place(r.Value, all)));
    }

    private void Distribute(bool vertical)
    {
        if (!Session.CanEdit || selected.Count < 2) return;
        var rects = selected.Select(id => (id, Rect: RectOf(id))).OrderBy(r => vertical ? r.Rect.Y : r.Rect.X).ToList();
        double Size(Rect r) => vertical ? r.Height : r.Width;
        double Start(Rect r) => vertical ? r.Y : r.X;
        double span = Start(rects[^1].Rect) + Size(rects[^1].Rect) - Start(rects[0].Rect), gap = (span - rects.Sum(r => Size(r.Rect))) / (rects.Count - 1);
        double at = Start(rects[0].Rect);
        var places = new Dictionary<string, Point>();
        foreach (var (id, rect) in rects)
        {
            places[id] = vertical ? new(rect.Center.X, at + rect.Height / 2) : new(at + rect.Width / 2, rect.Center.Y);
            at += Size(rect) + gap;
        }
        MoveTo(vertical ? "Distribute Vertically" : "Distribute Horizontally", places);
    }

    // Running

    /// <summary>Asks first in Live Mode, where this reaches the show.</summary>
    private async void Confirmed(string title, string message, string confirm, Func<Task> run)
    {
        if (Session.IsLive && !AutomationSandbox.Shared.IsOn && !await modules.Confirm(title, message, confirm)) return;
        _ = run();
    }

    public void Fire(GraphNode node) => Confirmed($"Fire “{NameOf(graph, node)}” in Live Mode?", "Live Mode is on. Every action connected to this trigger runs now.", "Fire", () => Runtime.Fire(node.Id));

    public void Test(GraphNode node, string title) =>
        Confirmed($"Run “{title}” in Live Mode?", "Live Mode is on. Actions connected to this node run now.", "Run", () => Runtime.Test(node.Id));

    public void Run(GraphNode node, string title)
    {
        if (node.Kind.Key is ConsoleNode.Key or WirelessSend.Shure or WirelessSend.Sennheiser or VistaCommand.Key or "action.sendAllConsoles")
        {
            var saved = graph.Settings(node);
            string? id = node.Kind.Key == ConsoleNode.Key ? ConsoleNode.Device(graph, node, modules.Gear.Connections) : saved.Str("deviceId") ?? saved.Str("selectedDeviceID");
            string where = node.Kind.Key == "action.sendAllConsoles" ? "every linked console" : modules.Gear.Connections.Device(id) is { } device ? $"{device.Name} at {device.Endpoint}" : "the device";
            Confirmed($"Run “{title}” in Live Mode?", $"Live Mode is on. This sends to {where} now.", "Run", () => Runtime.RunAction(node.Id));
            return;
        }
        if (node.Kind.Key is not ("action.oscSend" or "action.midiSend" or "action.httpRequest"))
        {
            _ = Runtime.RunAction(node.Id);
            return;
        }
        var s = graph.Settings(node);
        string target = node.Kind.Key switch
        {
            "action.oscSend" => $"OSC {s.Str("address")} to {s.Str("targetIP")}:{s.Int("targetPort")}", "action.httpRequest" => $"{s.Str("method")} {s.Str("urlString")}",
            _ => SendText.Midi(Midi.Bytes(s)),
        };
        Confirmed($"Run “{title}” in Live Mode?", $"Live Mode is on. This sends {target} now.", "Run", () => Runtime.RunAction(node.Id));
    }

    /// <summary>A Console node's Test buttons.</summary>
    public void RunPart(GraphNode node, string part, string what, DeviceProfile device) =>
        Confirmed($"Send {what} to “{device.Name}”?", $"Live Mode is on. This writes to the console at {device.Endpoint} now.", "Send", () => Runtime.RunAction(node.Id, part));

    // Recording a shortcut

    public bool IsRecording => recording is not null;

    public void Record(Action<string, Relay.Core.Automation.KeyModifiers> heard, Action ended)
    {
        StopRecording();
        recording = (heard, ended);
        Focus();
    }

    public void StopRecording()
    {
        var was = recording;
        recording = null;
        was?.Ended();
    }

    /// <summary>A key while a shortcut is being recorded.</summary>
    public void RecordKey(string? key, Relay.Core.Automation.KeyModifiers held)
    {
        if (key is not null) recording?.Heard(key, held);
    }

    // Keyboard

    /// <summary>Keys for the board, when no text field has the keyboard.</summary>
    public bool OnShortcut(KeyEventArgs e)
    {
        const Avalonia.Input.KeyModifiers ctrl = Avalonia.Input.KeyModifiers.Control;
        double step = e.KeyModifiers == Avalonia.Input.KeyModifiers.Shift ? 40 : 10;
        bool plain = e.KeyModifiers is Avalonia.Input.KeyModifiers.None or Avalonia.Input.KeyModifiers.Shift;
        // Arrow keys belong to a menu or slider that has the keyboard.
        bool onBoard = IsFocused || TopLevel.GetTopLevel(this)?.FocusManager?.GetFocusedElement() is not (ComboBox or Slider);
        switch (e.Key)
        {
            case Key.C when e.KeyModifiers == ctrl: Copy(); return true;
            case Key.X when e.KeyModifiers == ctrl: Cut(); return true;
            case Key.V when e.KeyModifiers == ctrl: Paste(null); return true;
            case Key.A when e.KeyModifiers == ctrl: SelectAll(); return true;
            case Key.D when e.KeyModifiers == ctrl: Duplicate(); return true;
            case Key.Delete or Key.Back when plain: DeleteSelection(); return true;
            case Key.Left when plain && onBoard && selected.Count > 0: Nudge(-step, 0); return true;
            case Key.Right when plain && onBoard && selected.Count > 0: Nudge(step, 0); return true;
            case Key.Up when plain && onBoard && selected.Count > 0: Nudge(0, -step); return true;
            case Key.Down when plain && onBoard && selected.Count > 0: Nudge(0, step); return true;
            default: return false;
        }
    }

    /// <summary>Escape puts a drag back, then lets go of what's selected.</summary>
    public bool Escape()
    {
        if (IsRecording)
        {
            StopRecording();
            return true;
        }
        if (drag is not null)
        {
            CancelDrag();
            return true;
        }
        if (selected.Count == 0 && selectedLink is null) return false;
        Select([]);
        return true;
    }

    // Pointer

    /// <summary>Whether a press landed on something in a card with a use of its own.</summary>
    private static bool IsControl(object? source, Visual card)
    {
        for (var v = source as Visual; v is not null && v != card; v = v.GetVisualParent())
            if (v is Button or TextBox or ComboBox or Slider or ScrollBar) return true;
        return false;
    }

    private void CardPressed(NodeCard card, PointerPressedEventArgs e)
    {
        var point = e.GetCurrentPoint(this);
        if (e.Handled || point.Properties.IsMiddleButtonPressed) return;
        string id = card.Node.Id;
        if (IsControl(e.Source, card))
        {
            if (!selected.Contains(id)) Select([id]);
            return;
        }
        Focus();
        e.Handled = true;
        if (point.Properties.IsRightButtonPressed)
        {
            if (!selected.Contains(id)) Select([id]);
            NodeMenu(card);
            return;
        }
        if ((e.KeyModifiers & (Avalonia.Input.KeyModifiers.Control | Avalonia.Input.KeyModifiers.Shift)) != 0)
        {
            if (!selected.Remove(id)) selected.Add(id);
            selectedLink = null;
            ShowLooks();
            return;
        }
        if (!selected.Contains(id)) Select([id]);
        else if (selectedLink is not null) SelectLink(null);
        if (Session.CanEdit) BeginDrag(e, new(DragKind.Nodes, point.Position, pan) { NodeId = id, From = selected.ToDictionary(s => s, s => positions[s]) });
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (e.Handled) return;
        Focus();
        e.Handled = true;
        var point = e.GetCurrentPoint(this);
        if (point.Properties.IsMiddleButtonPressed)
        {
            BeginDrag(e, new(DragKind.Pan, point.Position, pan));
            return;
        }
        string? link = LinkAt(point.Position);
        if (point.Properties.IsRightButtonPressed)
        {
            if (link is not null) SelectLink(link);
            BoardMenu(link, ToBoard(point.Position));
            return;
        }
        if (link is not null)
        {
            SelectLink(link);
            return;
        }
        if (e.ClickCount == 2 && Session.CanEdit)
        {
            addNode(null, ToBoard(point.Position));
            return;
        }
        bool adds = (e.KeyModifiers & (Avalonia.Input.KeyModifiers.Control | Avalonia.Input.KeyModifiers.Shift)) != 0;
        if (!adds) Select([]);
        BeginDrag(e, new(DragKind.Marquee, point.Position, pan) { At = point.Position, Before = [.. selected] });
    }

    private void BeginDrag(PointerPressedEventArgs e, Drag start)
    {
        drag = start;
        e.Pointer.Capture(this);
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        pointer = e.GetPosition(this);
        if (drag is null)
        {
            string? over = e.Source == this ? LinkAt(pointer) : null;
            if (over == hoveredLink) return;
            hoveredLink = over;
            Cursor = over is null ? Cursor.Default : new Cursor(StandardCursorType.Hand);
            wires.InvalidateVisual();
            return;
        }
        var delta = pointer - drag.Start;
        if (!drag.Moved && Math.Abs(delta.X) + Math.Abs(delta.Y) < 4) return;
        (drag.Moved, drag.At) = (true, pointer);
        switch (drag.Kind)
        {
            case DragKind.Pan:
                pan = new(drag.Pan.X + delta.X, drag.Pan.Y + delta.Y);
                ApplyViewport();
                break;
            case DragKind.Nodes:
                foreach (var (id, from) in drag.From)
                    if (positions.ContainsKey(id)) positions[id] = (from.X + delta.X / zoom, from.Y + delta.Y / zoom);
                PlaceCards();
                RefreshOverlay();
                break;
            case DragKind.Marquee:
                var box = new Rect(ToBoard(drag.Start), ToBoard(pointer)).Normalize();
                selected.Clear();
                selected.UnionWith(drag.Before);
                selected.UnionWith(cards.Keys.Where(id => RectOf(id).Intersects(box)));
                ShowLooks();
                break;
            case DragKind.Link:
                string? near = NodeNear(ToBoard(pointer), drag.NodeId);
                foreach (var (_, card) in cards.Values)
                {
                    bool refused = !Json.SameId(card.Node.Id, drag.NodeId) && LinkPolicy.Refusal(graph.Nodes[drag.NodeId], card.Node, "", "") is not null;
                    card.Show(Json.SameId(card.Node.Id, near) ? refused ? NodeCard.Look.Refused : NodeCard.Look.Receiver : refused ? NodeCard.Look.Faded : NodeCard.Look.Plain);
                }
                wires.InvalidateVisual();
                break;
        }
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e)
    {
        base.OnPointerReleased(e);
        if (drag is not { } done) return;
        drag = null;
        e.Pointer.Capture(null);
        var end = e.GetPosition(this);
        switch (done.Kind)
        {
            case DragKind.Nodes when done.Moved:
                MoveTo(done.From.Count == 1 ? "Move Node" : "Move Nodes", done.From.Keys.Where(positions.ContainsKey).ToDictionary(id => id, id => new Point(positions[id].X, positions[id].Y)));
                break;
            case DragKind.Nodes when selected.Count > 1: Select([done.NodeId]); break;
            case DragKind.Link:
                ShowLooks();
                var at = ToBoard(end);
                if (NodeNear(at, done.NodeId) is { } to) Connect(done.NodeId, done.Port, to);
                // Let go right beside its own output, it was a slip.
                else if (Point.Distance(OutputPoint(done.NodeId, done.Port), at) * zoom >= 40 && !RectOf(done.NodeId).Contains(at) && graph.Nodes.TryGetValue(done.NodeId, out var from))
                    addNode(new(from, done.Port, NameOf(graph, from)), at);
                break;
        }
        wires.InvalidateVisual();
        RefreshOverlay();
    }

    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e)
    {
        base.OnPointerCaptureLost(e);
        if (drag is not null) CancelDrag();
    }

    private void CancelDrag()
    {
        var was = drag;
        drag = null;
        if (was?.Kind == DragKind.Nodes) foreach (var (id, from) in was.From) positions[id] = from;
        PlaceCards();
        ShowLooks();
    }

    // Menus

    private static MenuItem Item(string title, Action action, bool enabled = true, KeyGesture? keys = null)
    {
        var item = new MenuItem { Header = title, IsEnabled = enabled, InputGesture = keys };
        item.Click += (_, _) => action();
        return item;
    }

    private static MenuItem Submenu(string title, IEnumerable<Control> items, string whenEmpty = "", bool enabled = true)
    {
        var menu = new MenuItem { Header = title, IsEnabled = enabled };
        foreach (var item in items) menu.Items.Add(item);
        if (menu.Items.Count == 0) menu.Items.Add(new MenuItem { Header = whenEmpty, IsEnabled = false });
        return menu;
    }

    private void NodeMenu(NodeCard card)
    {
        var node = card.Node;
        string id = node.Id;
        bool edit = Session.CanEdit, several = edit && selected.Count >= 2, copy = Copyable.Count > 0;
        var control = Avalonia.Input.KeyModifiers.Control;
        var links = graph.Links.Where(l => l.IsEnabled).Select(l => (Id: l.Json.Str("id")!, From: graph.FromNode(l), To: graph.ToNode(l))).ToList();
        string Name(string? other) => other is not null && graph.Nodes.TryGetValue(other, out var n) ? NameOf(graph, n) : "Node";
        new ContextMenu
        {
            Items =
            {
                Item("Cut", Cut, edit && copy, new(Key.X, control)), Item("Copy", () => Copy(), copy, new(Key.C, control)), Item("Duplicate Node", Duplicate, edit && copy, new(Key.D, control)),
                new Separator(),
                Submenu("Arrange",
                [
                    Submenu("Align",
                    [
                        Item("Left", () => Align((r, all) => new(all.X + r.Width / 2, r.Center.Y), "Align Left")),
                        Item("Center", () => Align((r, all) => new(all.Center.X, r.Center.Y), "Align Center")),
                        Item("Right", () => Align((r, all) => new(all.Right - r.Width / 2, r.Center.Y), "Align Right")),
                        new Separator(),
                        Item("Top", () => Align((r, all) => new(r.Center.X, all.Y + r.Height / 2), "Align Top")),
                        Item("Middle", () => Align((r, all) => new(r.Center.X, all.Center.Y), "Align Middle")),
                        Item("Bottom", () => Align((r, all) => new(r.Center.X, all.Bottom - r.Height / 2), "Align Bottom")),
                    ], enabled: several),
                    new Separator(),
                    Item("Distribute Horizontally", () => Distribute(false), several), Item("Distribute Vertically", () => Distribute(true), several),
                    new Separator(),
                    Item("Tidy Up", TidyUp),
                ], enabled: edit),
                Submenu("Connect to…", card.Outputs.Count == 0 ? [] : graph.Nodes.Values.Where(n => LinkPolicy.Refusal(node, n, "", "") is null)
                    .Select(n => (Node: n, Name: NameOf(graph, n))).OrderBy(n => n.Name, StringComparer.CurrentCultureIgnoreCase)
                    .Select(n => (Control)Item(n.Name, () => Connect(id, card.Outputs[0].Port, n.Node.Id))), "No compatible nodes", edit),
                Submenu("Delete Link", links.Where(l => Json.SameId(l.From, id)).Select(l => (Control)Item($"To {Name(l.To)}", () => DeleteLink(l.Id)))
                    .Concat(links.Where(l => Json.SameId(l.To, id)).Select(l => (Control)Item($"From {Name(l.From)}", () => DeleteLink(l.Id)))), "No links", edit),
                Item("Clear Links", () => Session.EditBoard("Clear Links", g => g.Unlink(l => Json.SameId(g.FromNode(l), id) || Json.SameId(g.ToNode(l), id))),
                    edit && links.Any(l => Json.SameId(l.From, id) || Json.SameId(l.To, id))),
                new Separator(),
                Item("Remove Node", DeleteSelection, edit && selected.Any(s => !graph.Nodes[s].FromTile), new(Key.Delete)),
            },
        }.Open(card);
    }

    private void BoardMenu(string? link, Point at)
    {
        bool edit = Session.CanEdit;
        var menu = new ContextMenu();
        if (link is not null) menu.Items.Add(Item("Delete Link", () => DeleteLink(link), edit));
        else
            foreach (Control item in new Control[]
            {
                Item("Add Node…", () => addNode(null, at), edit), Item("Paste", () => Paste(at), edit && copied is not null), Item("Select All", SelectAll, graph.Nodes.Count > 0),
                new Separator(), Item("Tidy Up", TidyUp, edit && graph.Nodes.Count >= 2),
            }) menu.Items.Add(item);
        menu.Open(this);
    }

    // Things drawn over the board at their own size

    private void RefreshOverlay()
    {
        overlay.Children.Clear();
        if (drag is { Kind: DragKind.Marquee, Moved: true } box)
        {
            var rect = new Rect(box.Start, box.At).Normalize();
            var frame = new Border
            {
                Width = rect.Width, Height = rect.Height, BorderBrush = OnBlack.Accent, BorderThickness = new(1), Background = new SolidColorBrush(OnBlack.AccentColor, 0.12), IsHitTestVisible = false,
            };
            Canvas.SetLeft(frame, rect.X);
            Canvas.SetTop(frame, rect.Y);
            overlay.Children.Add(frame);
        }
        if (selectedLink is not { } link || !Session.CanEdit) return;
        foreach (var (id, _, from, to) in DrawnLinks())
        {
            if (id != link) continue;
            var middle = ToScreen(OnCurve(Curve(from, to), 0.5));
            var delete = OnBlack.Button(OnBlack.Row(5, OnBlack.Icon(Icons.Trash, 12, Brushes.White), OnBlack.Text("Delete Link", 12, 600, Brushes.White)), () => DeleteLink(link), null, 13, OnBlack.Solid);
            (delete.BorderBrush, delete.BorderThickness) = (OnBlack.White(0.25), new(1));
            delete.Measure(Avalonia.Size.Infinity);
            Canvas.SetLeft(delete, middle.X - delete.DesiredSize.Width / 2);
            Canvas.SetTop(delete, middle.Y - delete.DesiredSize.Height - 8);
            overlay.Children.Add(delete);
        }
    }

    /// <summary>The links, drawn behind the cards.</summary>
    private sealed class WireLayer(AutomationView view) : Control
    {
        private static readonly Color Data = Color.FromRgb(0x73, 0xD1, 0xFF);

        public override void Render(DrawingContext context)
        {
            foreach (var (id, isData, from, to) in view.DrawnLinks())
            {
                bool chosen = id == view.selectedLink, over = id == view.hoveredLink;
                var brush = chosen ? new SolidColorBrush(OnBlack.AccentColor, 0.95) : isData ? new SolidColorBrush(Data, over ? 0.9 : 0.65) : new SolidColorBrush(Colors.White, over ? 0.8 : 0.45);
                Draw(context, new Pen(brush, chosen ? 3.5 : over ? 3 : 2, isData ? new DashStyle([3.5, 2.5], 0) : null), from, to);
            }
            if (view.drag is not { Kind: DragKind.Link, Moved: true } pull) return;
            Draw(context, new Pen(OnBlack.Accent, 2.5), view.OutputPoint(pull.NodeId, pull.Port), view.ToBoard(pull.At));
        }

        private void Draw(DrawingContext context, Pen pen, Point from, Point to)
        {
            var (a, b, c, d) = Curve(from, to);
            var line = new StreamGeometry();
            using (var g = line.Open())
            {
                g.BeginFigure(view.ToScreen(a), false);
                g.CubicBezierTo(view.ToScreen(b), view.ToScreen(c), view.ToScreen(d));
                g.EndFigure(false);
            }
            context.DrawGeometry(null, pen, line);
        }
    }

    private sealed class DotGrid : Control
    {
        private static readonly IBrush Dot = OnBlack.White(0.16);
        private Point pan;
        private double zoom = 1;
        private bool isShown;

        public void Show(Point pan, double zoom, bool isShown)
        {
            (this.pan, this.zoom, this.isShown) = (pan, zoom, isShown);
            InvalidateVisual();
        }

        public override void Render(DrawingContext context)
        {
            if (!isShown) return;
            // Dots close together turn to fog, so they spread out as the board is zoomed out.
            double step = 40 * zoom;
            while (step < 28) step *= 2;
            for (double y = Mod(pan.Y, step); y < Bounds.Height; y += step)
                for (double x = Mod(pan.X, step); x < Bounds.Width; x += step) context.FillRectangle(Dot, new(x - 0.75, y - 0.75, 1.5, 1.5));
        }

        private static double Mod(double value, double by) => (value % by + by) % by;
    }
}

/// <summary>Tidy Up: linked nodes in columns from left to right, the rest in a grid underneath, as on the Mac.</summary>
public static class TidyLayout
{
    private const double ColumnGap = 100, RowGap = 40;

    public static Dictionary<string, Point> Place(IReadOnlyDictionary<string, Rect> rects, IReadOnlyList<(string From, string To)> links)
    {
        var result = new Dictionary<string, Point>(StringComparer.OrdinalIgnoreCase);
        if (rects.Count == 0) return result;
        var origin = rects.Values.Aggregate((a, b) => a.Union(b)).TopLeft;
        var sizes = new Dictionary<string, Rect>(rects, StringComparer.OrdinalIgnoreCase);
        var edges = links.Where(l => !Json.SameId(l.From, l.To) && sizes.ContainsKey(l.From) && sizes.ContainsKey(l.To)).ToList();
        var depth = edges.SelectMany(e => new[] { e.From, e.To }).Distinct(StringComparer.OrdinalIgnoreCase).ToDictionary(id => id, _ => 0, StringComparer.OrdinalIgnoreCase);
        // The longest way to each node, limited so that a loop can't push it out forever.
        bool changed = true;
        for (int round = 0; changed && round < depth.Count; round++)
        {
            changed = false;
            foreach (var (from, to) in edges)
            {
                int next = depth[from] + 1;
                if (next >= depth.Count || next <= depth[to]) continue;
                (depth[to], changed) = (next, true);
            }
        }
        double left = origin.X, bottom = origin.Y;
        foreach (var column in depth.GroupBy(d => d.Value).OrderBy(g => g.Key))
        {
            double Order(string id)
            {
                var parents = edges.Where(e => Json.SameId(e.To, id) && result.ContainsKey(e.From)).Select(e => result[e.From].Y).ToList();
                return parents.Count > 0 ? parents.Average() : sizes[id].Center.Y;
            }
            var ids = column.Select(c => c.Key).Select(id => (id, Order: Order(id))).OrderBy(c => c.Order).ThenBy(c => sizes[c.id].Center.Y).ThenBy(c => sizes[c.id].Center.X).Select(c => c.id).ToList();
            double width = ids.Max(id => sizes[id].Width), top = origin.Y;
            foreach (string id in ids)
            {
                result[id] = new(left + width / 2, top + sizes[id].Height / 2);
                top += sizes[id].Height + RowGap;
            }
            bottom = Math.Max(bottom, top - RowGap);
            left += width + ColumnGap;
        }
        var loose = sizes.Keys.Where(id => !depth.ContainsKey(id)).OrderBy(id => sizes[id].Center.Y).ThenBy(id => sizes[id].Center.X).ToList();
        int perRow = Math.Max(1, (int)Math.Ceiling(Math.Sqrt(loose.Count)));
        double rowTop = depth.Count == 0 ? origin.Y : bottom + RowGap * 2;
        foreach (var row in loose.Chunk(perRow))
        {
            double x = origin.X;
            foreach (string id in row)
            {
                result[id] = new(x + sizes[id].Width / 2, rowTop + sizes[id].Height / 2);
                x += sizes[id].Width + ColumnGap;
            }
            rowTop += row.Max(id => sizes[id].Height) + RowGap;
        }
        return result;
    }
}
