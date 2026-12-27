namespace Relay.Core;

/// <summary>
/// A part of the canvas a tile can fill: a half, a third, a fourth, a quarter or all of it.
/// A port of the Mac's CanvasFractionRegion; change both together.
/// </summary>
public sealed record CanvasRegion(string Label, string Section, double X, double Y, double Width, double Height)
{
    public static readonly CanvasRegion
        LeftHalf = new("Left Half", "Half", 0, 0, 1 / 2.0, 1), RightHalf = new("Right Half", "Half", 1 / 2.0, 0, 1 / 2.0, 1),
        BottomHalf = new("Bottom Half", "Half", 0, 1 / 2.0, 1, 1 / 2.0),
        TopLeft = new("Top Left", "Quarters", 0, 0, 1 / 2.0, 1 / 2.0), TopRight = new("Top Right", "Quarters", 1 / 2.0, 0, 1 / 2.0, 1 / 2.0),
        BottomLeft = new("Bottom Left", "Quarters", 0, 1 / 2.0, 1 / 2.0, 1 / 2.0), BottomRight = new("Bottom Right", "Quarters", 1 / 2.0, 1 / 2.0, 1 / 2.0, 1 / 2.0),
        Full = new("Full Canvas", "Full", 0, 0, 1, 1);

    /// <summary>Every region, in the order the Size picker shows them.</summary>
    public static readonly IReadOnlyList<CanvasRegion> All =
    [
        LeftHalf, RightHalf, new("Top Half", "Half", 0, 0, 1, 1 / 2.0), BottomHalf,
        new("Left Third", "Thirds", 0, 0, 1 / 3.0, 1), new("Center Third", "Thirds", 1 / 3.0, 0, 1 / 3.0, 1), new("Right Third", "Thirds", 2 / 3.0, 0, 1 / 3.0, 1),
        new("Column 1", "Fourths", 0, 0, 1 / 4.0, 1), new("Column 2", "Fourths", 1 / 4.0, 0, 1 / 4.0, 1),
        new("Column 3", "Fourths", 2 / 4.0, 0, 1 / 4.0, 1), new("Column 4", "Fourths", 3 / 4.0, 0, 1 / 4.0, 1),
        TopLeft, TopRight, BottomLeft, BottomRight, Full,
    ];

    public TileRect In(double canvasWidth, double canvasHeight) => new(X * canvasWidth, Y * canvasHeight, Width * canvasWidth, Height * canvasHeight);

    /// <summary>The region for a drag to this canvas point: corners are quarters, the top is the full canvas, and the other edges are halves. Null in the middle.</summary>
    public static CanvasRegion? Near(double x, double y, double canvasWidth, double canvasHeight, double reach)
    {
        bool top = y <= reach, bottom = y >= canvasHeight - reach, left = x <= reach, right = x >= canvasWidth - reach;
        return (top, bottom, left, right) switch
        {
            (true, _, true, _) => TopLeft,
            (true, _, _, true) => TopRight,
            (_, true, true, _) => BottomLeft,
            (_, true, _, true) => BottomRight,
            (true, _, _, _) => Full,
            (_, _, true, _) => LeftHalf,
            (_, _, _, true) => RightHalf,
            (_, true, _, _) => BottomHalf,
            _ => null,
        };
    }
}
