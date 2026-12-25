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
    private TileRect? liveRect;

    private sealed record Drag(Point Start, Point Pan, TileRect Rect, int Dx, int Dy, GuideModel? Guide)
    {
        public bool Moved { get; set; }
    }

    public event Action? ViewportChanged;
    public event Action? OpenInspector;
    public event Action<Control, Point>? TileMenuRequested;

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
                if (!views.TryGetValue(tile.Id, out var entry) || entry.Key != key || !kept.Add(tile.Id))
                {
                    entry = (key, MakeView(tile, tab, position));
                    views[tile.Id] = entry;
                    kept.Add(tile.Id);
                }
                Position(entry.View, tile.X, tile.Y);
                shown.Add(entry.View);
            }
        }
        foreach (string gone in views.Keys.Where(k => !kept.Contains(k)).ToList()) views.Remove(gone);
        if (!tiles.Children.SequenceEqual(shown))
        {
            tiles.Children.Clear();
            tiles.Children.AddRange(shown);
        }
        ApplyViewport();
    }

    /// <summary>For a change outside the dashboard, such as a new folder of photos.</summary>
    public void RedrawAll()
    {
        views.Clear();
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
        session.SelectTile(id);
        e.Handled = true;
        if (point.Properties.IsRightButtonPressed)
        {
            TileMenuRequested?.Invoke(view, point.Position);
            return;
        }
        if (e.ClickCount == 2)
        {
            OpenInspector?.Invoke();
            return;
        }
        if (session.CanEdit && session.SelectedTile is { } tile) BeginDrag(e, new(point.Position, pan, RectOf(tile), 0, 0, null));
    }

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
        if (!e.GetCurrentPoint(this).Properties.IsMiddleButtonPressed) session.SelectTile(null);
        BeginDrag(e, new(e.GetPosition(this), pan, default, 0, 0, null) { Moved = false });
        e.Handled = true;
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        if (drag is null) return;
        var delta = e.GetPosition(this) - drag.Start;
        if (!drag.Moved && Math.Abs(delta.X) + Math.Abs(delta.Y) < 4) return;
        drag.Moved = true;
        bool free = e.KeyModifiers.HasFlag(KeyModifiers.Alt);
        double dx = delta.X / zoom, dy = delta.Y / zoom;
        if (drag.Guide is { } guide)
        {
            double at = Math.Round((guide.IsVertical ? drag.Rect.X + dx : drag.Rect.Y + dy));
            guidePosition = settings.SnapToGrid && !free ? Snapping.Grid(at, GridSize) : at;
            RefreshOverlay();
        }
        else if (drag.Rect.Width == 0)
        {
            pan = new(drag.Pan.X + delta.X, drag.Pan.Y + delta.Y);
            ApplyViewport();
        }
        else
        {
            liveRect = drag.Dx == 0 && drag.Dy == 0 ? Moved(drag.Rect, dx, dy, free) : Resized(drag, dx, dy, free);
            ShowLive(liveRect.Value);
        }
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
        session.Tab!.Tiles.Where(t => !t.IsHidden && !Json.SameId(t.Id, session.SelectedTileId)).Select(RectOf).ToList();

    private List<double> GuideLines(bool vertical) =>
        settings.ShowGuides ? session.Guides.Where(g => g.IsVertical == vertical).Select(g => g.Position).ToList() : [];

    private void ShowLive(TileRect rect)
    {
        if (session.SelectedTile is not { } tile || !views.TryGetValue(tile.Id, out var entry)) return;
        if (rect.Width != entry.View.Tile.Width || rect.Height != entry.View.Tile.Height)
        {
            var preview = new TileModel((System.Text.Json.Nodes.JsonObject)tile.Json.DeepClone());
            preview.Place(rect.X, rect.Y, rect.Width, rect.Height);
            int index = tiles.Children.IndexOf(entry.View);
            var view = MakeView(preview, session.Tab!, index);
            tiles.Children[index] = view;
            views[tile.Id] = ("", view);
            entry = views[tile.Id];
        }
        Position(entry.View, rect.X, rect.Y);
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
        if (liveRect is { } rect)
        {
            liveRect = null;
            if (rect != done.Rect)
                session.PlaceSelectedTile(rect, done.Dx == 0 && done.Dy == 0 ? "Move Tile" : "Resize Tile");
            else Refresh();
        }
    }

    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e)
    {
        base.OnPointerCaptureLost(e);
        if (drag is null) return;
        CancelDrag();
    }

    private void EndDrag() => drag = null;

    /// <summary>Puts a tile back where it was, when a drag is interrupted or Escape is pressed.</summary>
    public bool CancelDrag()
    {
        if (drag is null) return false;
        EndDrag();
        (liveRect, guidePosition) = (null, null);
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

    /// <summary>Arrow keys nudge the selected tile one point, or a grid square with Shift.</summary>
    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled || !session.CanEdit || session.SelectedTile is not { } tile || (e.KeyModifiers & ~KeyModifiers.Shift) != 0) return;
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
        session.PlaceSelectedTile(RectOf(tile) with { X = tile.X + dx, Y = tile.Y + dy }, "Move Tile", $"nudge-{tile.Id}");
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
        if (session.SelectedTile is { IsHidden: false } tile) AddSelection(liveRect ?? RectOf(tile));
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
            BeginDrag(e, new(e.GetPosition(this), pan, new(guide.Position, guide.Position, 0, 0), 0, 0, guide));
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

    private void AddSelection(TileRect rect)
    {
        var a = ToScreen(rect.X, rect.Y);
        double w = rect.Width * zoom, h = rect.Height * zoom;
        double radius = session.SelectedTile!.CornerRadius * zoom;
        var outline = new Border
        {
            Width = w + 2, Height = h + 2, BorderBrush = Ui.Accent, BorderThickness = new(2), IsHitTestVisible = false,
            CornerRadius = new(Math.Min(radius, Math.Min(w, h) / 2)),
        };
        Position(outline, a.X - 1, a.Y - 1);
        overlay.Children.Add(outline);

        var size = Hud($"{rect.Width:0} × {rect.Height:0}");
        size.Measure(Avalonia.Size.Infinity);
        double top = a.Y - size.DesiredSize.Height - 12;
        Position(size, Math.Clamp(a.X + (w - size.DesiredSize.Width) / 2, 8, Math.Max(8, Bounds.Width - size.DesiredSize.Width - 8)),
            top < Covered.Top ? a.Y + h + 12 : top);
        overlay.Children.Add(size);

        if (!session.CanEdit) return;
        for (int dy = -1; dy <= 1; dy++)
            for (int dx = -1; dx <= 1; dx++)
                if (dx != 0 || dy != 0) AddHandle(rect, dx, dy, a.X + w * (dx + 1) / 2, a.Y + h * (dy + 1) / 2);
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
            BeginDrag(e, new(e.GetPosition(this), pan, rect, dx, dy, null));
        };
        overlay.Children.Add(target);
    }

    /// <summary>The grid and the canvas edge.</summary>
    private sealed class GridLayer : Control
    {
        private static readonly IPen Minor = new Pen(Ui.White(0.13), 1).ToImmutable(), Major = new Pen(Ui.White(0.32), 1).ToImmutable();
        private static readonly IPen Edge = new Pen(Ui.White(0.45), 1, new DashStyle([5, 4], 0)).ToImmutable();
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
                FlowDirection.LeftToRight, new Typeface("fonts:Inter#Inter"), 11, Ui.White(0.55));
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
