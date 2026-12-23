namespace Relay.Core;

public readonly record struct TileRect(double X, double Y, double Width, double Height)
{
    public double Right => X + Width;
    public double Bottom => Y + Height;
}

/// <summary>Lines a dragged tile up with the canvas, its neighbours and any guides.</summary>
public static class Snapping
{
    public static double Grid(double value, double step) => Math.Round(value / step) * step;

    public static TileRect Move(
        TileRect rect, IReadOnlyList<TileRect> others, double canvasWidth, double canvasHeight, double reach,
        IEnumerable<double>? verticalGuides = null, IEnumerable<double>? horizontalGuides = null)
    {
        double dx = Nearest([rect.X, rect.X + rect.Width / 2, rect.Right], Columns(others, canvasWidth, verticalGuides), reach);
        double dy = Nearest([rect.Y, rect.Y + rect.Height / 2, rect.Bottom], Rows(others, canvasHeight, horizontalGuides), reach);
        return rect with { X = rect.X + dx, Y = rect.Y + dy };
    }

    /// <summary>
    /// Drags one edge or corner: <paramref name="sideX"/> is -1 for the left edge, 1 for the right and 0
    /// for neither, and <paramref name="sideY"/> the same from top to bottom. The opposite edge stays put.
    /// </summary>
    public static TileRect Resize(
        TileRect rect, int sideX, int sideY, double dx, double dy, IReadOnlyList<TileRect> others,
        double canvasWidth, double canvasHeight, double reach, double? grid = null,
        IEnumerable<double>? verticalGuides = null, IEnumerable<double>? horizontalGuides = null)
    {
        var (left, right) = Drag(rect.X, rect.Right, sideX, dx, Columns(others, canvasWidth, verticalGuides), reach, grid);
        var (top, bottom) = Drag(rect.Y, rect.Bottom, sideY, dy, Rows(others, canvasHeight, horizontalGuides), reach, grid);
        return new(left, top, right - left, bottom - top);
    }

    private static (double Low, double High) Drag(double low, double high, int side, double by, List<double> lines, double reach, double? grid)
    {
        if (side == 0) return (low, high);
        double edge = Math.Round((side < 0 ? low : high) + by);
        edge = grid is { } step ? Grid(edge, step) : edge + Nearest([edge], lines, reach);
        return side < 0
            ? (Math.Min(edge, high - TileModel.MinimumSize), high)
            : (low, Math.Max(edge, low + TileModel.MinimumSize));
    }

    private static List<double> Columns(IReadOnlyList<TileRect> others, double canvas, IEnumerable<double>? guides) =>
        [0, canvas / 2, canvas, .. guides ?? [], .. others.SelectMany(o => new[] { o.X, o.Right })];

    private static List<double> Rows(IReadOnlyList<TileRect> others, double canvas, IEnumerable<double>? guides) =>
        [0, canvas / 2, canvas, .. guides ?? [], .. others.SelectMany(o => new[] { o.Y, o.Bottom })];

    private static double Nearest(double[] points, List<double> lines, double reach)
    {
        double best = 0, distance = reach;
        foreach (double p in points)
            foreach (double line in lines)
                if (Math.Abs(line - p) < distance) (best, distance) = (line - p, Math.Abs(line - p));
        return best;
    }
}
