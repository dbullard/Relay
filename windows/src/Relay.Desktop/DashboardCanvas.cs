using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The canvas: pans and zooms, draws the tab's tiles, and moves and resizes them.</summary>
public sealed class DashboardCanvas : Panel
{
    public const double MinZoom = 0.25, MaxZoom = 3, ZoomStep = 0.12, GridSize = 20;

    private readonly DashboardSession session;
    private readonly ModuleContext modules;
    private readonly AppSettings settings;
    private readonly GridLayer grid;
    private readonly Canvas tiles = new(), overlay = new();
    private readonly Dictionary<string, (string Key, TileView View)> views = [];

    private Point pan;
    private double zoom = 1;
    private Drag? drag;
    /// <summary>Where the dragged tiles are shown until they're dropped.</summary>
    private Dictionary<string, TileRect> liveRects = [];
    private Point pointer;
    private Rect? box;
    /// <summary>The part of the canvas an Alt-drag would fill if it ended now.</summary>
    private CanvasRegion? region;

    private enum DragKind { Pan, SelectionBox, Guide, Move, Resize }

    /// <param name="Rect">The tile or guide under the pointer, as it was when the drag began.</param>
    private sealed record Drag(DragKind Kind, Point Start, Point Pan, TileRect Rect = default, int Dx = 0, int Dy = 0, GuideModel? Guide = null)
    {
        public bool Moved { get; set; }
        /// <summary>Every tile that moves or resizes, as it was when the drag began.</summary>
        public IReadOnlyList<PlacedTile> Tiles { get; init; } = [];
        /// <summary>The one of several selected tiles that was pressed. Letting go without dragging selects it alone.</summary>
        public string? Pressed { get; init; }
    }

    public event Action? ViewportChanged;
    public event Action? OpenInspector;
    public event Action? TileMenuRequested;
    /// <summary>A right-click on the empty canvas, with the canvas point it was at.</summary>
    public event Action<(double X, double Y)>? CanvasMenuRequested;

    /// <summary>The part of the canvas hidden behind panels, so Fit and new tiles use what's left.</summary>
    public Thickness Covered { get; set; }

    public DashboardCanvas(DashboardSession session, ModuleContext modules, AppSettings settings)
    {
        (this.session, this.modules, this.settings) = (session, modules, settings);
        Background = Brushes.Black;
        ClipToBounds = true;
        Focusable = true;
        grid = new GridLayer { IsHitTestVisible = false };
        tiles.HorizontalAlignment = HorizontalAlignment.Left;
        tiles.VerticalAlignment = VerticalAlignment.Top;
        tiles.RenderTransformOrigin = RelativePoint.TopLeft;
        Children.AddRange([grid, tiles, overlay]);
        session.Changed += _ => Refresh();
        SizeChanged += (_, _) => { if (session.IsLive) Fit(); else ApplyViewport(); };
    }

    public double Zoom => zoom;

    private (double Width, double Height) Size_ => session.Tab is { } tab ? session.File!.CanvasSize(tab) : (1920, 1080);

    /// <summary>The middle of what's in view, in canvas points.</summary>
    public (double X, double Y) Center => ToCanvas(VisibleArea.Center) is var p ? (p.X, p.Y) : default;

    /// <summary>The canvas point under the pointer, when it's over the canvas but not over a tile.</summary>
    public (double X, double Y)? EmptyPoint
    {
        get
        {
            if (!IsPointerOver || session.Tab is not { } tab) return null;
            var p = ToCanvas(pointer);
            return tab.Tiles.Any(t => !t.IsHidden && RectOf(t) is var r && p.X >= r.X && p.X <= r.Right && p.Y >= r.Y && p.Y <= r.Bottom) ? null : (p.X, p.Y);
        }
    }

    private Rect VisibleArea => new Rect(Bounds.Size).Deflate(session.IsLive ? default : Covered);
    private Point ToCanvas(Point p) => new((p.X - pan.X) / zoom, (p.Y - pan.Y) / zoom);
    private Point ToScreen(double x, double y) => new(x * zoom + pan.X, y * zoom + pan.Y);

    // Viewport

    public void Fit()
    {
        var (w, h) = Size_;
        var area = session.IsLive ? new Rect(Bounds.Size) : VisibleArea.Deflate(24);
        if (area.Width <= 0 || area.Height <= 0) return;
        double scale = Math.Min(area.Width / w, area.Height / h);
        zoom = session.IsLive ? scale : Math.Clamp(scale, MinZoom, 1);
        pan = new(area.X + (area.Width - w * zoom) / 2, area.Y + (area.Height - h * zoom) / 2);
        ApplyViewport();
    }

    public void ZoomTo(double value, Point? around = null)
    {
        if (session.IsLive) return;
        var anchor = around ?? VisibleArea.Center;
        var fixedPoint = ToCanvas(anchor);
        zoom = Math.Clamp(value, MinZoom, MaxZoom);
        pan = new(anchor.X - fixedPoint.X * zoom, anchor.Y - fixedPoint.Y * zoom);
        ApplyViewport();
    }

    private void ApplyViewport()
    {
        var matrix = new MatrixTransform(Matrix.CreateScale(zoom, zoom) * Matrix.CreateTranslation(pan.X, pan.Y));
        tiles.RenderTransform = matrix;
        var (w, h) = Size_;
        grid.Show(pan, zoom, w, h, settings.ShowGrid && !session.IsLive, !session.IsLive && session.IsOpen);
        RefreshOverlay();
        ViewportChanged?.Invoke();
    }

    // Tiles

    public void Refresh()
    {
        modules.IsLive = session.IsLive;
        var tab = session.Tab;
        var shown = new List<Control>();
        var kept = new HashSet<string>();
        if (tab is not null)
        {
            // Planning Center tiles read the tab, so a change there redraws every tile. The lists are long and
            // this runs on every step of a drag; they're replaced, never edited, so it's enough to see they're the same ones.
            string shared = $"{session.IsLive}|{modules.PicturesVersion}|{tab.Id}|{RuntimeHelpers.GetHashCode(session.File!.Root["rosters"])}|" + string.Join('|', TabFields.Select(f =>
                tab.Json[f] is JsonValue text ? text.ToJsonString() : RuntimeHelpers.GetHashCode(tab.Json[f]).ToString()));
            int index = 0;
            foreach (var tile in tab.Tiles)
            {
                int position = index++;
                if (tile.IsHidden) continue;
                string key = $"{shared}|{position}|{modules.OpenTiles.Contains(tile.Id)}|{tile.Json.ToJsonString()}";
                bool isFirst = kept.Add(tile.Id);
                if (!isFirst || !views.TryGetValue(tile.Id, out var entry)) views[tile.Id] = entry = (key, MakeView(tile, tab, position));
                else if (entry.Key != key)
                {
                    entry.View.Show(tile, tab, position);
                    views[tile.Id] = entry = (key, entry.View);
                }
                Position(entry.View, tile.X, tile.Y);
                shown.Add(entry.View);
            }
        }
        foreach (string gone in views.Keys.Where(k => !kept.Contains(k)).ToList()) views.Remove(gone);
        TileView.Arrange(tiles.Children, shown);
        ApplyViewport();
    }

    /// <summary>For a change outside the dashboard, such as a new folder of photos.</summary>
    public void RedrawAll()
    {
        foreach (var (id, entry) in views.ToList()) views[id] = ("", entry.View);
        Refresh();
    }

    private static readonly string[] TabFields =
    [
        "serviceTypeID", "serviceTypeName", "planID", "planTitle", "planDateLabel", "serviceTimeName", "pcoCachedRundownRows", "pcoItemNotes",
        "teamName", "pcoSnapshotKey", "pcoCachedTeamAssignments", "rosterColumns", "rosterRows", "attachedRosterIDs", "defaultPeopleRosterID",
        "pcoPositionAssignmentCandidates", "pcoAllPositionAssignments", "pcoPositionToTeamName",
    ];

    private TileView MakeView(TileModel tile, TabModel tab, int index)
    {
        var view = new TileView(tile, tab, modules, index);
        view.FoldChanged += Refresh;
        view.PointerPressed += (_, e) => TilePressed(view, e);
        return view;
    }

    private static void Position(Control view, double x, double y)
    {
        Canvas.SetLeft(view, x);
        Canvas.SetTop(view, y);
    }

    private void TilePressed(TileView view, PointerPressedEventArgs e)
    {
        if (session.IsLive) return;
        var point = e.GetCurrentPoint(this);
        if (point.Properties.IsMiddleButtonPressed) return;
        Focus();
        string id = view.Tile.Id;
        e.Handled = true;
        if (point.Properties.IsRightButtonPressed)
        {
            // Right-clicking one of several selected tiles acts on all of them.
            if (!session.IsSelected(id)) session.SelectTile(id);
            TileMenuRequested?.Invoke();
            return;
        }
        if ((e.KeyModifiers & (KeyModifiers.Shift | KeyModifiers.Control)) != 0)
        {
            session.ToggleTile(id);
            return;
        }
        if (e.ClickCount == 2)
        {
            session.SelectTile(id);
            OpenInspector?.Invoke();
            return;
        }
        bool several = session.IsSelected(id) && session.SelectedTileIds.Count > 1;
        if (!several || !session.CanEdit) session.SelectTile(id);
        if (session.CanEdit && session.Tab!.Tile(id) is { } tile)
            BeginDrag(e, new(DragKind.Move, point.Position, pan, RectOf(tile)) { Tiles = Selection(), Pressed = several ? id : null });
    }

    private List<PlacedTile> Selection() => session.SelectedTiles.Select(t => new PlacedTile(t.Id, RectOf(t))).ToList();

    private static TileRect RectOf(TileModel t) => new(t.X, t.Y, t.Width, t.Height);

    // Dragging

    private void BeginDrag(PointerPressedEventArgs e, Drag start)
    {
        drag = start;
        e.Pointer.Capture(this);
    }

    protected override void OnPointerPressed(PointerPressedEventArgs e)
    {
        base.OnPointerPressed(e);
        if (e.Handled || session.IsLive || !session.IsOpen) return;
        Focus();
        e.Handled = true;
        var point = e.GetCurrentPoint(this);
        if (point.Properties.IsMiddleButtonPressed)
        {
            BeginDrag(e, new(DragKind.Pan, point.Position, pan));
            return;
        }
        session.SelectTile(null);
        if (point.Properties.IsRightButtonPressed)
        {
            var at = ToCanvas(point.Position);
            CanvasMenuRequested?.Invoke((at.X, at.Y));
        }
        else BeginDrag(e, new(DragKind.SelectionBox, point.Position, pan));
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        pointer = e.GetPosition(this);
        if (drag is null) return;
        region = null;
        var delta = pointer - drag.Start;
        if (!drag.Moved && Math.Abs(delta.X) + Math.Abs(delta.Y) < 4) return;
        drag.Moved = true;
        bool free = e.KeyModifiers.HasFlag(KeyModifiers.Alt);
        double dx = delta.X / zoom, dy = delta.Y / zoom;
        switch (drag.Kind)
        {
            case DragKind.Guide:
                double at = Math.Round(drag.Guide!.IsVertical ? drag.Rect.X + dx : drag.Rect.Y + dy);
                guidePosition = settings.SnapToGrid && !free ? Snapping.Grid(at, GridSize) : at;
                RefreshOverlay();
                break;
            case DragKind.Pan:
                pan = new(drag.Pan.X + delta.X, drag.Pan.Y + delta.Y);
                ApplyViewport();
                break;
            case DragKind.SelectionBox:
                box = new Rect(drag.Start, pointer).Normalize();
                RefreshOverlay();
                break;
            case DragKind.Move:
                // Alt near an edge or a corner fills that part of the canvas. Anywhere else it only stops snapping.
                var (at_, (w, h)) = (ToCanvas(pointer), Size_);
                if (free && Selection() is [{ Id: var first }, ..] && CanvasRegion.Near(at_.X, at_.Y, w, h, 32 / zoom) is { } near && session.TilesIn(near, first).Count > 0) region = near;
                // The tile under the pointer snaps, and the others keep their distance from it.
                var moved = Moved(drag.Rect, dx, dy, free);
                ShowLive(drag.Tiles.Select(t => t with { Rect = t.Rect with { X = t.Rect.X + moved.X - drag.Rect.X, Y = t.Rect.Y + moved.Y - drag.Rect.Y } }));
                break;
            case DragKind.Resize:
                var resized = Resized(drag, dx, dy, free);
                ShowLive(drag.Tiles.Select(t => t with { Rect = t.Rect == drag.Rect ? resized : Follow(t.Rect, resized.Height - drag.Rect.Height, drag.Dy) }));
                break;
        }
    }

    /// <summary>Several tiles only resize up or down, all by the same amount.</summary>
    private static TileRect Follow(TileRect rect, double by, int side)
    {
        double height = Math.Max(TileModel.MinimumSize, rect.Height + by);
        return rect with { Y = side < 0 ? rect.Bottom - height : rect.Y, Height = height };
    }

    private TileRect Moved(TileRect rect, double dx, double dy, bool free)
    {
        var moved = rect with { X = Math.Round(rect.X + dx), Y = Math.Round(rect.Y + dy) };
        if (free) return moved;
        if (settings.SnapToGrid) return moved with { X = Snapping.Grid(moved.X, GridSize), Y = Snapping.Grid(moved.Y, GridSize) };
        if (!settings.ShowGuides) return moved;
        var (w, h) = Size_;
        return Snapping.Move(moved, Neighbours(), w, h, 6 / zoom, GuideLines(true), GuideLines(false));
    }

    private TileRect Resized(Drag d, double dx, double dy, bool free)
    {
        var (w, h) = Size_;
        return Snapping.Resize(d.Rect, d.Dx, d.Dy, dx, dy, Neighbours(), w, h,
            free || (!settings.SnapToGrid && !settings.ShowGuides) ? 0 : 6 / zoom, settings.SnapToGrid && !free ? GridSize : null,
            GuideLines(true), GuideLines(false));
    }

    private List<TileRect> Neighbours() =>
        session.Tab!.Tiles.Where(t => !t.IsHidden && !session.IsSelected(t.Id)).Select(RectOf).ToList();

    private List<double> GuideLines(bool vertical) =>
        settings.ShowGuides ? session.Guides.Where(g => g.IsVertical == vertical).Select(g => g.Position).ToList() : [];

    private void ShowLive(IEnumerable<PlacedTile> moving)
    {
        liveRects = moving.ToDictionary(t => t.Id, t => t.Rect);
        foreach (var tile in session.SelectedTiles)
        {
            if (!views.TryGetValue(tile.Id, out var entry)) continue;
            var rect = liveRects[tile.Id];
            if (rect.Width != entry.View.Tile.Width || rect.Height != entry.View.Tile.Height)
            {
                var preview = new TileModel((System.Text.Json.Nodes.JsonObject)tile.Json.DeepClone());
                preview.Place(rect.X, rect.Y, rect.Width, rect.Height);
                entry.View.Show(preview, session.Tab!, session.Tab!.Tiles.ToList().FindIndex(t => t.Id == tile.Id));
                views[tile.Id] = entry = ("", entry.View);
            }
            Position(entry.View, rect.X, rect.Y);
        }
        RefreshOverlay();
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e)
    {
        base.OnPointerReleased(e);
        if (drag is not { } done) return;
        EndDrag();
        e.Pointer.Capture(null);
        if (done.Guide is { } guide && guidePosition is { } at)
        {
            guidePosition = null;
            var (w, h) = Size_;
            // Dragging a guide off the canvas throws it away.
            if (at < 0 || at > (guide.IsVertical ? w : h)) session.DeleteGuide(guide);
            else if (at != guide.Position) session.MoveGuide(guide, at);
            return;
        }
        if (box is { } area)
        {
            box = null;
            var (from, to) = (ToCanvas(area.TopLeft), ToCanvas(area.BottomRight));
            var touched = new TileRect(from.X, from.Y, to.X - from.X, to.Y - from.Y);
            session.SelectTiles(session.Tab!.Tiles.Where(t => !t.IsHidden && Arrangement.Overlaps(RectOf(t), touched)).Select(t => t.Id));
            return;
        }
        if (region is { } part)
        {
            (region, liveRects) = (null, []);
            session.FillRegion(part, done.Tiles[0].Id);
            // Already there: what the drag moved goes back.
            Refresh();
            return;
        }
        if (liveRects.Count > 0)
        {
            var placed = done.Tiles.Select(t => t with { Rect = liveRects[t.Id] }).ToList();
            liveRects = [];
            if (!placed.SequenceEqual(done.Tiles))
                session.PlaceTiles(placed, $"{(done.Kind == DragKind.Move ? "Move" : "Resize")} {(placed.Count == 1 ? "Tile" : "Tiles")}");
            else Refresh();
        }
        else if (done.Pressed is { } id) session.SelectTile(id);
    }

    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e)
    {
        base.OnPointerCaptureLost(e);
        if (drag is null) return;
        CancelDrag();
    }

    private void EndDrag() => drag = null;

    /// <summary>Puts tiles back where they were, when a drag is interrupted or Escape is pressed.</summary>
    public bool CancelDrag()
    {
        if (drag is null) return false;
        EndDrag();
        (liveRects, guidePosition, box, region) = ([], null, null, null);
        Refresh();
        return true;
    }

    protected override void OnPointerWheelChanged(PointerWheelEventArgs e)
    {
        base.OnPointerWheelChanged(e);
        if (e.Handled || session.IsLive || !session.IsOpen || drag is not null) return;
        if (e.KeyModifiers.HasFlag(KeyModifiers.Control)) ZoomTo(zoom * Math.Pow(1.15, e.Delta.Y), e.GetPosition(this));
        else
        {
            var step = e.KeyModifiers.HasFlag(KeyModifiers.Shift) ? new Vector(e.Delta.Y, e.Delta.X) : e.Delta;
            pan += step * 60;
            ApplyViewport();
        }
        e.Handled = true;
    }

    /// <summary>Arrow keys nudge the selected tiles one point, or a grid square with Shift.</summary>
    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled || !session.CanEdit || session.SelectedTile is null || (e.KeyModifiers & ~KeyModifiers.Shift) != 0) return;
        double step = e.KeyModifiers == KeyModifiers.Shift ? GridSize : 1;
        var (dx, dy) = e.Key switch
        {
            Key.Left => (-step, 0.0),
            Key.Right => (step, 0.0),
            Key.Up => (0.0, -step),
            Key.Down => (0.0, step),
            _ => (0.0, 0.0),
        };
        if (dx == 0 && dy == 0) return;
        session.NudgeSelectedTiles(dx, dy);
        e.Handled = true;
    }

    // Guides and selection, drawn at screen size whatever the zoom

    private double? guidePosition;

    /// <summary>Tiles that people on other computers are working on.</summary>
    public Func<IReadOnlyList<(string TileId, string Name, IBrush Color)>> Working { get; set; } = () => [];

    public void RefreshOverlay()
    {
        overlay.Children.Clear();
        if (!session.IsOpen || session.IsLive) return;
        var (cw, ch) = Size_;
        var origin = ToScreen(0, 0);
        var corner = ToScreen(cw, ch);
        if (settings.ShowGuides)
            foreach (var guide in session.Guides) AddGuide(guide, origin, corner);
        foreach (var others in Working().GroupBy(w => w.TileId, StringComparer.OrdinalIgnoreCase))
            if (session.Tab?.Tile(others.Key) is { IsHidden: false } worked) AddWorking(RectOf(worked), worked.CornerRadius, others.ToList());
        AddSelection();
        if (region is { } part && drag is { Tiles: [var dragged, ..] }) AddRegion(part, session.TilesIn(part, dragged.Id));
        if (box is not { } area) return;
        var marquee = new Border
        {
            Width = area.Width, Height = area.Height, BorderBrush = new SolidColorBrush(Ui.AccentColor, 0.8), BorderThickness = new(1),
            Background = new SolidColorBrush(Ui.AccentColor, 0.15), IsHitTestVisible = false,
        };
        Position(marquee, area.X, area.Y);
        overlay.Children.Add(marquee);
    }

    private void AddGuide(GuideModel guide, Point origin, Point corner)
    {
        bool dragging = drag?.Guide is not null && Json.SameId(drag.Guide.Id, guide.Id) && guidePosition is not null;
        double at = dragging ? guidePosition!.Value : guide.Position;
        var screen = ToScreen(at, at);
        double limit = guide.IsVertical ? Size_.Width : Size_.Height;
        bool leaving = at < 0 || at > limit;
        var brush = leaving ? Ui.Red : guide.Tint.ToBrush();
        var line = new Line { Stroke = brush, StrokeThickness = 1, StrokeDashArray = [4, 2] };
        var band = new Border { Background = Brushes.Transparent, Cursor = new Cursor(guide.IsVertical ? StandardCursorType.SizeWestEast : StandardCursorType.SizeNorthSouth) };
        if (guide.IsVertical)
        {
            (line.StartPoint, line.EndPoint) = (new(screen.X, origin.Y), new(screen.X, corner.Y));
            (band.Width, band.Height) = (9, Math.Max(0, corner.Y - origin.Y));
            Position(band, screen.X - 4.5, origin.Y);
        }
        else
        {
            (line.StartPoint, line.EndPoint) = (new(origin.X, screen.Y), new(corner.X, screen.Y));
            (band.Width, band.Height) = (Math.Max(0, corner.X - origin.X), 9);
            Position(band, origin.X, screen.Y - 4.5);
        }
        line.IsHitTestVisible = false;
        band.PointerPressed += (_, e) =>
        {
            e.Handled = true;
            if (e.GetCurrentPoint(this).Properties.IsRightButtonPressed)
            {
                var delete = new MenuItem { Header = "Delete Guide" };
                delete.Click += (_, _) => session.DeleteGuide(guide);
                new ContextMenu { Items = { delete } }.Open(band);
                return;
            }
            BeginDrag(e, new(DragKind.Guide, e.GetPosition(this), pan, new(guide.Position, guide.Position, 0, 0), Guide: guide));
        };
        overlay.Children.Add(band);
        overlay.Children.Add(line);
        if (!dragging) return;
        var label = Hud(leaving ? "Release to delete" : $"{(guide.IsVertical ? "X" : "Y")}: {at:0}");
        overlay.Children.Add(label);
        if (guide.IsVertical) Position(label, screen.X + 12, Bounds.Height / 2);
        else Position(label, Bounds.Width / 2, screen.Y + 12);
    }

    private static Border Hud(string text)
    {
        var label = Ui.Text(text, 11, 600, Ui.White(0.85));
        label.FontFeatures = FontFeatureCollection.Parse("tnum");
        return new Border
        {
            Child = label, Padding = new(10, 7), CornerRadius = new(10), Background = Ui.Panel, BorderBrush = Ui.Hairline, BorderThickness = new(1),
            IsHitTestVisible = false,
        };
    }

    private void AddWorking(TileRect rect, double radius, IReadOnlyList<(string TileId, string Name, IBrush Color)> people)
    {
        var a = ToScreen(rect.X, rect.Y);
        double w = rect.Width * zoom, h = rect.Height * zoom;
        var ring = new Border
        {
            Width = w + 6, Height = h + 6, BorderBrush = people[0].Color, BorderThickness = new(2), IsHitTestVisible = false,
            CornerRadius = new(Math.Min(radius * zoom, Math.Min(w, h) / 2) + 3),
        };
        Position(ring, a.X - 3, a.Y - 3);
        overlay.Children.Add(ring);
        var names = new Border
        {
            Child = Ui.Text(string.Join(", ", people.Select(p => p.Name).Distinct()), 10.5, 600, Brushes.White), Background = people[0].Color,
            CornerRadius = new(6), Padding = new(6, 2), IsHitTestVisible = false,
        };
        Position(names, a.X + 8, a.Y - 11);
        overlay.Children.Add(names);
    }

    private void AddSelection()
    {
        var chosen = session.SelectedTiles.Where(t => !t.IsHidden).Select(t => (Tile: t, Rect: liveRects.TryGetValue(t.Id, out var live) ? live : RectOf(t))).ToList();
        if (chosen.Count == 0) return;
        bool several = session.SelectedTileIds.Count > 1;
        var color = session.Groups.FirstOrDefault(g => Json.SameId(g.Id, session.SelectedGroupId))?.Color.ToBrush() ?? Ui.Accent;
        foreach (var (tile, rect) in chosen)
        {
            var a = ToScreen(rect.X, rect.Y);
            double w = rect.Width * zoom, h = rect.Height * zoom;
            var outline = new Border
            {
                Width = w + 2, Height = h + 2, BorderBrush = color, BorderThickness = new(2), IsHitTestVisible = false,
                CornerRadius = new(Math.Min(tile.CornerRadius * zoom, Math.Min(w, h) / 2)),
            };
            Position(outline, a.X - 1, a.Y - 1);
            overlay.Children.Add(outline);
            if (!session.CanEdit) continue;
            // Several tiles have only top and bottom handles, as on the Mac.
            for (int dy = -1; dy <= 1; dy++)
                for (int dx = several ? 0 : -1; dx <= (several ? 0 : 1); dx++)
                    if (dx != 0 || dy != 0) AddHandle(rect, dx, dy, a.X + w * (dx + 1) / 2, a.Y + h * (dy + 1) / 2);
        }

        var bounds = Arrangement.Bounds(chosen.Select(c => c.Rect));
        var bar = Hud($"{bounds.Width:0} × {bounds.Height:0}");
        if (chosen.Count > 1 && session.CanEdit) AddFillButtons(bar, chosen.Count, bounds);
        else if (!several && session.CanEdit) AddSizeButton(bar, chosen[0].Tile.Id);
        bar.Measure(Avalonia.Size.Infinity);
        var (from, to) = (ToScreen(bounds.X, bounds.Y), ToScreen(bounds.Right, bounds.Bottom));
        var size = bar.DesiredSize;
        double top = from.Y - size.Height - 12;
        if (top < Covered.Top) top = to.Y + 12;
        // No room below either: stay inside, clear of the zoom buttons.
        if (top + size.Height > Bounds.Height - 56) top = Math.Max(Covered.Top, from.Y + 12);
        Position(bar, Math.Clamp((from.X + to.X - size.Width) / 2, 8, Math.Max(8, Bounds.Width - size.Width - 8)), top);
        overlay.Children.Add(bar);
    }

    /// <summary>Fill Horizontally and Fill Vertically, each drawn as the layout it would make.</summary>
    private void AddFillButtons(Border bar, int count, TileRect bounds)
    {
        var size = bar.Child!;
        bar.Child = null;
        var row = Ui.Row(6, size, Ui.Divider(true));
        foreach (bool horizontal in new[] { true, false })
        {
            const double width = 26, height = 16;
            var picture = new Canvas { Width = width, Height = height };
            foreach (var pane in Arrangement.PreviewPanes(count, horizontal, bounds.Width, bounds.Height))
            {
                var (x, y, w, h) = (3 + pane.X * (width - 6), 3 + pane.Y * (height - 6), pane.Width * (width - 6), pane.Height * (height - 6));
                double inset = Math.Min(0.75, Math.Min(w, h) / 4);
                var fill = new Border { Width = w - 2 * inset, Height = h - 2 * inset, Background = Ui.Accent, CornerRadius = new(1) };
                Position(fill, x + inset, y + inset);
                picture.Children.Add(fill);
            }
            var frame = new Border { Child = picture, BorderBrush = Ui.Secondary, BorderThickness = new(1), CornerRadius = new(3) };
            string name = horizontal ? "Fill Horizontally" : "Fill Vertically";
            var button = Ui.Button(frame, () => session.FillTiles(horizontal), name, 6);
            (button.Padding, button.IsEnabled) = (new(4), Arrangement.CanFill(count, horizontal, bounds.Width, bounds.Height));
            // A disabled button shows no tip of its own.
            var holder = new Border { Child = button, Background = Brushes.Transparent };
            if (!button.IsEnabled) ToolTip.SetTip(holder, "The selection is too small to fit these tiles at minimum size");
            row.Children.Add(holder);
        }
        (bar.Child, bar.Padding, bar.IsHitTestVisible) = (row, new(10, 2), true);
        // A press between the buttons isn't a press on the canvas.
        bar.PointerPressed += (_, e) => e.Handled = true;
    }

    private static readonly Color RegionColor = Color.FromRgb(0xA1, 0x5C, 0xDB);

    /// <summary>Outlines the part of the canvas that a drop would fill, and each of several tiles in it.</summary>
    private void AddRegion(CanvasRegion part, IReadOnlyList<PlacedTile> placed)
    {
        var (w, h) = Size_;
        Outline(part.In(w, h), 1);
        if (placed.Count > 1) foreach (var tile in placed) Outline(tile.Rect, 0.6);

        void Outline(TileRect rect, double opacity)
        {
            var corner = ToScreen(rect.X, rect.Y);
            var line = new Rectangle
            {
                Width = rect.Width * zoom, Height = rect.Height * zoom, Stroke = new SolidColorBrush(RegionColor, opacity), StrokeThickness = 2,
                StrokeDashArray = [3, 2], IsHitTestVisible = false,
            };
            Position(line, corner.X, corner.Y);
            overlay.Children.Add(line);
        }
    }

    /// <summary>Size: every part of the canvas the selected tile can fill, each drawn as where the tile would go.</summary>
    private void AddSizeButton(Border bar, string id)
    {
        var size = bar.Child!;
        bar.Child = null;
        var flyout = new Flyout { Placement = PlacementMode.Bottom };
        var button = Ui.Button(Ui.Icon(Icons.Grid, 14), () => { }, "Size", 6);
        (button.Padding, button.Flyout) = (new(6, 4), flyout);
        var sections = Ui.Column(8);
        sections.Margin = new(6);
        foreach (var section in CanvasRegion.All.GroupBy(r => r.Section))
        {
            sections.Children.Add(Ui.Text(section.Key, 11, 600, Ui.Secondary));
            var row = Ui.Row(6);
            foreach (var part in section)
            {
                const double width = 26, height = 16;
                var where = part.In(width - 2, height - 2);
                var fill = new Border { Width = where.Width, Height = where.Height, Background = Ui.Accent };
                Position(fill, where.X, where.Y);
                var picture = new Border
                {
                    Width = width, Height = height, BorderBrush = Ui.Secondary, BorderThickness = new(1), CornerRadius = new(3), ClipToBounds = true,
                    Child = new Canvas { Children = { fill } },
                };
                var choice = Ui.Button(picture, () => { flyout.Hide(); session.FillRegion(part, id); }, part.Label, 6, Ui.Fill);
                choice.Padding = new(8, 7);
                row.Children.Add(choice);
            }
            sections.Children.Add(row);
        }
        flyout.Content = sections;
        // The canvas is always dark, and what the button opens would take that from it.
        var look = new ThemeVariantScope { RequestedThemeVariant = Application.Current!.ActualThemeVariant, Child = button };
        (bar.Child, bar.Padding, bar.IsHitTestVisible) = (Ui.Row(6, size, Ui.Divider(true), look), new(10, 2), true);
        bar.PointerPressed += (_, e) => e.Handled = true;
    }

    private void AddHandle(TileRect rect, int dx, int dy, double x, double y)
    {
        var (width, height) = dx == 0 ? (16.0, 6.0) : dy == 0 ? (6.0, 16.0) : (11.0, 11.0);
        var knob = new Border
        {
            Width = width, Height = height, CornerRadius = new(Math.Min(width, height) / 2), Background = new SolidColorBrush(Color.FromRgb(0xB8, 0xBC, 0xC4)),
            BorderBrush = Brushes.White, BorderThickness = new(1), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        const double reach = 22;
        var target = new Border
        {
            Width = reach, Height = reach, Background = Brushes.Transparent, Child = knob, Tag = (dx, dy),
            Cursor = new Cursor((dx, dy) switch
            {
                (0, _) => StandardCursorType.SizeNorthSouth,
                (_, 0) => StandardCursorType.SizeWestEast,
                (-1, -1) or (1, 1) => StandardCursorType.TopLeftCorner,
                _ => StandardCursorType.TopRightCorner,
            }),
        };
        Position(target, x - reach / 2, y - reach / 2);
        target.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
            e.Handled = true;
            BeginDrag(e, new(DragKind.Resize, e.GetPosition(this), pan, rect, dx, dy) { Tiles = Selection() });
        };
        overlay.Children.Add(target);
    }

    /// <summary>The grid and the canvas edge.</summary>
    private sealed class GridLayer : Control
    {
        private static readonly IPen Minor = new Pen(OnBlack.White(0.13), 1).ToImmutable(), Major = new Pen(OnBlack.White(0.32), 1).ToImmutable();
        private static readonly IPen Edge = new Pen(OnBlack.White(0.45), 1, new DashStyle([5, 4], 0)).ToImmutable();
        private Point pan;
        private double zoom = 1, width, height;
        private bool showGrid, showEdge;

        public void Show(Point pan, double zoom, double width, double height, bool showGrid, bool showEdge)
        {
            (this.pan, this.zoom, this.width, this.height, this.showGrid, this.showEdge) = (pan, zoom, width, height, showGrid, showEdge);
            InvalidateVisual();
        }

        public override void Render(DrawingContext context)
        {
            if (showGrid)
            {
                double step = GridSize * zoom;
                // Close-set lines turn to fog when zoomed out, so only the major ones stay.
                bool minor = step >= 8;
                Lines(Bounds.Width, pan.X, step, minor, (at, pen) => context.DrawLine(pen, new(at, 0), new(at, Bounds.Height)));
                Lines(Bounds.Height, pan.Y, step, minor, (at, pen) => context.DrawLine(pen, new(0, at), new(Bounds.Width, at)));
            }
            if (!showEdge) return;
            context.DrawRectangle(null, Edge, new Rect(pan.X, pan.Y, width * zoom, height * zoom));
            var label = new FormattedText($"Canvas Size : {width:0} x {height:0}", System.Globalization.CultureInfo.CurrentCulture,
                FlowDirection.LeftToRight, new Typeface("fonts:Inter#Inter"), 11, OnBlack.White(0.55));
            context.DrawText(label, new(pan.X + 8, pan.Y + height * zoom + 6));
        }

        private static void Lines(double length, double origin, double step, bool minor, Action<double, IPen> draw)
        {
            for (int i = (int)Math.Ceiling(-origin / step); origin + i * step <= length; i++)
            {
                bool major = i % 5 == 0;
                if (major || minor) draw(Math.Round(origin + i * step) + 0.5, major ? Major : Minor);
            }
        }
    }
}
