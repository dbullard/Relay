namespace Relay.Core;

public enum TileAlignment { Left, HorizontalCenters, Right, Top, VerticalCenters, Bottom }

public enum MatchDimension { Width, Height, Both }

public readonly record struct PlacedTile(string Id, TileRect Rect);

/// <summary>
/// Align, Match Size, Distribute, Fill and Resolve Overlaps. A port of the Mac's RectArrangement,
/// TileDistribution, DashboardTileArrangeOperations and DashboardTilePlacement; change both together.
/// Each returns only the tiles that change.
/// </summary>
public static class Arrangement
{
    /// <summary>The space left between tiles.</summary>
    public const double Gap = 20;

    /// <summary>The smallest pane Fill makes, as on the Mac.</summary>
    public const double MinimumPane = 44;

    public static TileRect Bounds(IEnumerable<TileRect> rects)
    {
        double left = double.MaxValue, top = double.MaxValue, right = double.MinValue, bottom = double.MinValue;
        foreach (var r in rects)
            (left, top, right, bottom) = (Math.Min(left, r.X), Math.Min(top, r.Y), Math.Max(right, r.Right), Math.Max(bottom, r.Bottom));
        return left > right ? default : new(left, top, right - left, bottom - top);
    }

    /// <summary>Whether two tiles overlap. Touching edges don't count.</summary>
    public static bool Overlaps(TileRect a, TileRect b) => a.X < b.Right && b.X < a.Right && a.Y < b.Bottom && b.Y < a.Bottom;

    public static List<PlacedTile> Align(IReadOnlyList<PlacedTile> tiles, TileAlignment alignment)
    {
        if (tiles.Count < 2) return [];
        var box = Bounds(tiles.Select(t => t.Rect));
        return Changed(tiles, r => alignment switch
        {
            TileAlignment.Left => r with { X = box.X },
            TileAlignment.HorizontalCenters => r with { X = box.X + box.Width / 2 - r.Width / 2 },
            TileAlignment.Right => r with { X = box.Right - r.Width },
            TileAlignment.Top => r with { Y = box.Y },
            TileAlignment.VerticalCenters => r with { Y = box.Y + box.Height / 2 - r.Height / 2 },
            _ => r with { Y = box.Bottom - r.Height },
        });
    }

    /// <summary>Gives every tile the largest width or height among them. One that would then run off the canvas moves back inside.</summary>
    public static List<PlacedTile> MatchSize(IReadOnlyList<PlacedTile> tiles, MatchDimension dimension, double canvasWidth, double canvasHeight)
    {
        if (tiles.Count < 2) return [];
        double width = tiles.Max(t => t.Rect.Width), height = tiles.Max(t => t.Rect.Height);
        return Changed(tiles, r =>
        {
            var sized = r with
            {
                Width = dimension == MatchDimension.Height ? r.Width : width, Height = dimension == MatchDimension.Width ? r.Height : height,
            };
            return sized == r ? r : sized with
            {
                X = Math.Max(0, Math.Min(sized.X, canvasWidth - sized.Width)), Y = Math.Max(0, Math.Min(sized.Y, canvasHeight - sized.Height)),
            };
        });
    }

    private static List<PlacedTile> Changed(IReadOnlyList<PlacedTile> tiles, Func<TileRect, TileRect> move) =>
        tiles.Select(t => t with { Rect = move(t.Rect) }).Where((t, i) => t.Rect != tiles[i].Rect).ToList();

    /// <summary>
    /// Evens out the gaps along one axis, keeping sizes and order. The first and last stay put unless that
    /// would leave less than <see cref="Gap"/> between tiles; then the row grows from the first.
    /// </summary>
    public static List<PlacedTile> Distribute(IReadOnlyList<PlacedTile> tiles, bool horizontal)
    {
        if (tiles.Count < 2) return [];
        double Start(TileRect r) => horizontal ? r.X : r.Y;
        double Length(TileRect r) => horizontal ? r.Width : r.Height;
        var ordered = tiles.OrderBy(t => Start(t.Rect)).ToList();
        double start = Start(ordered[0].Rect), end = Start(ordered[^1].Rect) + Length(ordered[^1].Rect);
        double gap = Math.Max(Gap, (end - start - ordered.Sum(t => Length(t.Rect))) / (ordered.Count - 1));
        var moved = new List<PlacedTile>();
        double at = start;
        foreach (var tile in ordered)
        {
            if (Math.Abs(at - Start(tile.Rect)) > 0.5) moved.Add(tile with { Rect = horizontal ? tile.Rect with { X = at } : tile.Rect with { Y = at } });
            at += Length(tile.Rect) + gap;
        }
        return moved;
    }

    // Fill

    /// <summary>
    /// Resizes tiles into a grid of equal panes that fills the box they cover, in reading order. Empty when
    /// the box is too small to give each one the smallest pane.
    /// </summary>
    public static List<PlacedTile> Fill(IReadOnlyList<PlacedTile> tiles, bool horizontal)
    {
        var box = Bounds(tiles.Select(t => t.Rect));
        return FillArea(tiles, horizontal, box);
    }

    /// <summary>Fill, in a part of the canvas instead of the box the tiles cover. The area's shape decides between rows and columns.</summary>
    public static List<PlacedTile> FillArea(IReadOnlyList<PlacedTile> tiles, TileRect area) => FillArea(tiles, area.Width >= area.Height, area);

    private static List<PlacedTile> FillArea(IReadOnlyList<PlacedTile> tiles, bool horizontal, TileRect box)
    {
        if (tiles.Count < 2 || FittingShape(tiles.Count, horizontal, box.Width, box.Height) is not { } shape) return [];
        var panes = Panes(tiles.Count, shape, horizontal, box, true);
        return ReadingOrder(tiles, horizontal).Select((t, i) => t with { Rect = panes[i] }).ToList();
    }

    public static bool CanFill(int count, bool horizontal, double width, double height) =>
        count >= 2 && FittingShape(count, horizontal, width, height) is not null;

    /// <summary>The panes Fill would make, scaled into a 1 × 1 square, for its icon.</summary>
    public static List<TileRect> PreviewPanes(int count, bool horizontal, double width, double height)
    {
        if (count < 1 || width <= 0 || height <= 0) return [];
        var shape = FittingShape(count, horizontal, width, height) ?? IdealShape(count, horizontal);
        return Panes(count, shape, horizontal, new(0, 0, width, height), false)
            .Select(p => new TileRect(p.X / width, p.Y / height, p.Width / width, p.Height / height)).ToList();
    }

    /// <summary>Up to four tiles make one row or column. More make a near-square grid, wide or tall to suit the axis.</summary>
    public static (int Columns, int Rows) IdealShape(int count, bool horizontal)
    {
        if (count <= 4) return horizontal ? (count, 1) : (1, count);
        int main = (int)Math.Ceiling(Math.Sqrt(count)), cross = Lines(count, main);
        while (cross > main) cross = Lines(count, ++main);
        return horizontal ? (main, cross) : (cross, main);
    }

    private static int Lines(int count, int perLine) => (count + perLine - 1) / perLine;

    private static (int Columns, int Rows)? FittingShape(int count, bool horizontal, double width, double height)
    {
        bool Fits((int Columns, int Rows) s) =>
            (width - Gap * (s.Columns - 1)) / s.Columns >= MinimumPane && (height - Gap * (s.Rows - 1)) / s.Rows >= MinimumPane;
        var ideal = IdealShape(count, horizontal);
        if (Fits(ideal)) return ideal;
        return Enumerable.Range(1, count).Select(c => (Columns: c, Rows: Lines(count, c))).Where(Fits)
            .OrderBy(s => Math.Abs(s.Columns - s.Rows))
            .ThenByDescending(s => horizontal ? s.Columns >= s.Rows : s.Rows >= s.Columns)
            .ThenBy(s => s.Columns)
            .Select(s => ((int, int)?)s).FirstOrDefault();
    }

    /// <summary>A short last row or column is stretched to fill the area. The area's own edges stay exact.</summary>
    private static List<TileRect> Panes(int count, (int Columns, int Rows) shape, bool horizontal, TileRect area, bool wholePoints)
    {
        var (perLine, lines) = horizontal ? (shape.Columns, shape.Rows) : (shape.Rows, shape.Columns);
        (double, double) Span(int index, int parts, double start, double end)
        {
            double cell = (end - start + Gap) / parts;
            double Snap(double v) => wholePoints ? Math.Round(v, MidpointRounding.AwayFromZero) : v;
            return (index == 0 ? start : Snap(start + cell * index), index == parts - 1 ? end : Snap(start + cell * (index + 1) - Gap));
        }
        var panes = new List<TileRect>();
        for (int i = 0; i < count; i++)
        {
            int line = i / perLine, inLine = Math.Min(perLine, count - line * perLine);
            var (left, right) = horizontal ? Span(i % perLine, inLine, area.X, area.Right) : Span(line, lines, area.X, area.Right);
            var (top, bottom) = horizontal ? Span(line, lines, area.Y, area.Bottom) : Span(i % perLine, inLine, area.Y, area.Bottom);
            panes.Add(new(left, top, right - left, bottom - top));
        }
        return panes;
    }

    /// <summary>
    /// Row by row for horizontal, column by column for vertical. A tile belongs to a row when its middle is
    /// above the bottom of the row's first tile, so a row a few points off level keeps its order.
    /// </summary>
    public static List<PlacedTile> ReadingOrder(IReadOnlyList<PlacedTile> tiles, bool horizontal)
    {
        double Along(PlacedTile t) => horizontal ? t.Rect.X : t.Rect.Y;
        double Cross(PlacedTile t) => horizontal ? t.Rect.Y : t.Rect.X;
        double Depth(PlacedTile t) => horizontal ? t.Rect.Height : t.Rect.Width;
        var lines = new List<List<PlacedTile>>();
        double end = 0;
        foreach (var tile in tiles.OrderBy(Cross).ThenBy(Along))
        {
            if (lines.Count > 0 && Cross(tile) + Depth(tile) / 2 < end) lines[^1].Add(tile);
            else
            {
                lines.Add([tile]);
                end = Cross(tile) + Depth(tile);
            }
        }
        return lines.SelectMany(l => l.OrderBy(Along)).ToList();
    }

    // Free space

    /// <summary>Moves each tile to the nearest free grid position on the canvas, clear of <paramref name="others"/> and of each other.</summary>
    public static List<PlacedTile> ResolveOverlaps(
        IReadOnlyList<PlacedTile> tiles, IEnumerable<TileRect> others, double grid, double canvasWidth, double canvasHeight)
    {
        var taken = others.ToList();
        var moved = new List<PlacedTile>();
        int reach = (int)Math.Ceiling(Math.Max(canvasWidth, canvasHeight) / grid) + 2;
        foreach (var tile in tiles)
        {
            var spot = Nearest(tile.Rect);
            if (spot != tile.Rect) moved.Add(tile with { Rect = spot });
            taken.Add(spot);
        }
        return moved;

        TileRect Nearest(TileRect rect)
        {
            var start = Inside(rect with { X = Snapping.Grid(rect.X, grid), Y = Snapping.Grid(rect.Y, grid) }, canvasWidth, canvasHeight);
            for (int ring = 0; ring <= reach; ring++)
                for (int dx = -ring; dx <= ring; dx++)
                    // Only the ring's outline: everything inside it has been tried.
                    for (int dy = -ring; dy <= ring; dy += Math.Abs(dx) == ring || ring == 0 ? 1 : 2 * ring)
                    {
                        var spot = Inside(start with { X = start.X + dx * grid, Y = start.Y + dy * grid }, canvasWidth, canvasHeight);
                        if (!taken.Any(t => Overlaps(t, spot))) return spot;
                    }
            return start;
        }
    }

    /// <summary>
    /// How far to move a copied group so it lands on free canvas: nowhere when its own place is free,
    /// otherwise beside it. Null when there's no room.
    /// </summary>
    public static (double X, double Y)? FreeGroupMove(IReadOnlyList<TileRect> group, IReadOnlyList<TileRect> taken, double canvasWidth, double canvasHeight)
    {
        var box = Bounds(group);
        var start = Inside(box, canvasWidth, canvasHeight);
        double stepX = box.Width + Gap, stepY = box.Height + Gap;
        int rings = (int)Math.Max(Math.Ceiling(canvasHeight / Math.Max(stepY, 1)), Math.Ceiling(canvasWidth / Math.Max(stepX, 1)));
        for (int ring = 0; ring <= rings; ring++)
        {
            var spots = new List<TileRect>();
            for (int dy = -ring; dy <= ring; dy++)
                for (int dx = -ring; dx <= ring; dx++)
                    if (Math.Abs(dx) == ring || Math.Abs(dy) == ring)
                        spots.Add(Inside(start with { X = start.X + dx * stepX, Y = start.Y + dy * stepY }, canvasWidth, canvasHeight));
            // Beside before diagonal; on a tie, below before above and right before left.
            foreach (var spot in spots.OrderBy(s => (s.X - start.X) * (s.X - start.X) + (s.Y - start.Y) * (s.Y - start.Y)).ThenByDescending(s => s.Y).ThenByDescending(s => s.X))
                if (!taken.Any(t => Overlaps(t, spot))) return (spot.X - box.X, spot.Y - box.Y);
        }
        return null;
    }

    public static TileRect Inside(TileRect rect, double canvasWidth, double canvasHeight) => rect with
    {
        X = Math.Min(Math.Max(rect.X, 0), Math.Max(0, canvasWidth - rect.Width)),
        Y = Math.Min(Math.Max(rect.Y, 0), Math.Max(0, canvasHeight - rect.Height)),
    };
}
