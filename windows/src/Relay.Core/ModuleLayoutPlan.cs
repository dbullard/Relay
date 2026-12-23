namespace Relay.Core;

public readonly record struct ModuleFrame(ModuleModel Module, double X, double Y, double Width, double Height);

/// <summary>
/// Where each module in a tile goes. A port of <c>DashboardModuleLayoutPlan</c> in Relay for Mac: keep the
/// two in step, or a dashboard looks different on each computer.
/// </summary>
public static class ModuleLayoutPlan
{
    public static IReadOnlyList<ModuleFrame> Frames(TileModel tile)
    {
        double height = Math.Max(0, tile.Height - tile.TitleHeaderHeight);
        return Frames(tile.Modules, tile.IsHorizontal, tile.Width, height, tile.ContentPadding, tile.ModuleSpacing);
    }

    public static IReadOnlyList<ModuleFrame> Frames(
        IReadOnlyList<ModuleModel> modules, bool horizontal, double tileWidth, double tileHeight, double padding, double spacing)
    {
        int n = modules.Count;
        if (n == 0) return [];
        double edges = Math.Min(padding, Math.Min(tileWidth, tileHeight) / 2);
        double baseWidth = Math.Max(0, tileWidth - 2 * edges), baseHeight = Math.Max(0, tileHeight - 2 * edges);
        double gap = n > 1 ? Math.Min(spacing, (horizontal ? baseWidth : baseHeight) / (n - 1)) : spacing;
        double gaps = gap * (n - 1);
        double Demand(ModuleModel m) => m.FixedHeight ?? m.Kind.MinHeight;

        // Space above and below modules shrinks before the modules do, but never below half the room.
        static double Shrink(double total, double space, double wanted)
        {
            double room = Math.Max(Math.Max(space - wanted, space / 2), 0);
            return total > room && total > 0 ? room / total : 1;
        }

        var frames = new List<ModuleFrame>(n);
        if (horizontal)
        {
            double[] widths = Widths(modules, Math.Max(0, baseWidth - gaps));
            double x = edges;
            for (int i = 0; i < n; i++)
            {
                var m = modules[i];
                double factor = Shrink(m.PaddingTop + m.PaddingBottom, baseHeight, Demand(m));
                double top = m.PaddingTop * factor;
                double room = Math.Max(0, baseHeight - top - m.PaddingBottom * factor);
                double h = m.FixedHeight is { } f ? Math.Min(room, f) : room;
                frames.Add(new(m, x, edges + top, widths[i], h));
                x += widths[i] + gap;
            }
            return frames;
        }

        double paddingTotal = modules.Sum(m => m.PaddingTop + m.PaddingBottom);
        double paddingFactor = Shrink(paddingTotal, Math.Max(0, baseHeight - gaps), modules.Sum(Demand));
        double available = Math.Max(0, baseHeight - gaps - paddingTotal * paddingFactor);
        double[] heights = Heights(modules, available, Demand);
        double y = edges;
        for (int i = 0; i < n; i++)
        {
            y += modules[i].PaddingTop * paddingFactor;
            frames.Add(new(modules[i], edges, y, baseWidth, heights[i]));
            y += heights[i] + modules[i].PaddingBottom * paddingFactor + gap;
        }
        return frames;
    }

    private static double[] Heights(IReadOnlyList<ModuleModel> modules, double available, Func<ModuleModel, double> demand)
    {
        double total = modules.Sum(demand);
        if (total > available + 0.5)
        {
            double factor = total > 0 ? available / total : 0;
            return modules.Select(m => demand(m) * factor).ToArray();
        }
        var fixedSizes = modules.Select(m => m.FixedHeight).ToArray();
        return Share(fixedSizes, modules.Select(m => m.Kind.MinHeight).ToArray(), available - fixedSizes.Sum(f => f ?? 0));
    }

    private static double[] Widths(IReadOnlyList<ModuleModel> modules, double available)
    {
        var fixedSizes = modules
            .Select(m => m.Type == "separator" ? Math.Max(6, (m.Settings.Num("thickness") ?? 2) + 8) : (double?)null).ToArray();
        double separators = fixedSizes.Sum(f => f ?? 0);
        if (separators > available && separators > 0)
        {
            for (int i = 0; i < fixedSizes.Length; i++) fixedSizes[i] *= available / separators;
            separators = available;
        }
        var minimums = modules.Select(m => m.Kind.MinWidth).ToArray();
        double room = Math.Max(0, available - separators);
        double wanted = minimums.Where((_, i) => fixedSizes[i] is null).Sum();
        if (wanted <= room + 0.5) return Share(fixedSizes, minimums, room);

        // Not enough room: narrow modules still get their minimum and the wider ones share the rest.
        var widths = fixedSizes.Select(f => f ?? 0).ToArray();
        var open = Enumerable.Range(0, modules.Count).Where(i => fixedSizes[i] is null).OrderBy(i => minimums[i]).ToList();
        while (open.Count > 0)
        {
            double share = room / open.Count;
            if (minimums[open[0]] > share)
            {
                foreach (int i in open) widths[i] = share;
                break;
            }
            widths[open[0]] = minimums[open[0]];
            room = Math.Max(0, room - minimums[open[0]]);
            open.RemoveAt(0);
        }
        return widths;
    }

    /// <summary>Splits what's left equally, giving any module whose share is under its minimum that minimum.</summary>
    private static double[] Share(double?[] fixedSizes, double[] minimums, double remaining)
    {
        var sizes = fixedSizes.Select(f => f ?? 0).ToArray();
        remaining = Math.Max(0, remaining);
        var open = Enumerable.Range(0, sizes.Length).Where(i => fixedSizes[i] is null).ToList();
        while (open.Count > 0)
        {
            double share = remaining / open.Count;
            int small = open.FindIndex(i => minimums[i] > share);
            if (small < 0)
            {
                foreach (int i in open) sizes[i] = share;
                break;
            }
            sizes[open[small]] = minimums[open[small]];
            remaining = Math.Max(0, remaining - minimums[open[small]]);
            open.RemoveAt(small);
        }
        return sizes;
    }
}
