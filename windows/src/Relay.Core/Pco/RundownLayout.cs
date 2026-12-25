namespace Relay.Core;

/// <summary>How far a rundown has folded up to fit a narrow tile. Each step keeps the ones before it.</summary>
public enum RundownFitStep
{
    Full, HideType, HideCcli, CompactLeader, ExtraTimesAsDots, StackDetails, StackKeyLength, DropIndent, DropExtraTimes, StackMyNotes, StackStartTime,
}

/// <summary>What a tile shows before it's fitted, with each column's narrowest width.</summary>
public sealed record RundownColumns(
    int Times, IReadOnlyList<RundownColumn> Trailing, IReadOnlyDictionary<RundownColumn, double> Min, double CompactLeader, double Dot, bool FirstIsDot)
{
    public const double Indent = 30, Gap = 10;

    public static bool Keeps(RundownFitStep step, RundownColumn c) => c.Name switch
    {
        "time" or "item" or "leader" => true,
        "type" => step < RundownFitStep.HideType,
        "ccli" => step < RundownFitStep.HideCcli,
        "key" or "length" => step < RundownFitStep.StackKeyLength,
        "myNotes" => step < RundownFitStep.StackMyNotes,
        _ => step < RundownFitStep.StackDetails,
    };

    public int TimesAt(RundownFitStep step) => step >= RundownFitStep.StackStartTime ? 0 : step >= RundownFitStep.DropExtraTimes ? Math.Min(1, Times) : Times;

    public double RequiredWidth(RundownFitStep step)
    {
        double total = step >= RundownFitStep.DropIndent ? 0 : Indent + Gap;
        bool dots = step >= RundownFitStep.ExtraTimesAsDots;
        int times = TimesAt(step);
        if (times > 0) total += (dots && FirstIsDot ? Dot : Min[RundownColumn.Time]) + Gap + (times - 1) * ((dots ? Dot : Min[RundownColumn.Time]) + Gap);
        total += Min[RundownColumn.Item];
        var kept = Trailing.Where(c => Keeps(step, c)).ToList();
        if (kept.Count > 0) total += Gap;
        return total + kept.Sum(c => (c == RundownColumn.Leader && step >= RundownFitStep.CompactLeader ? CompactLeader : Min[c]) + Gap);
    }

    /// <summary>The first step that fits. It goes by the tile's real width, so shrinking the text never brings columns back.</summary>
    public RundownFitStep Fit(double width) => width <= 0 ? RundownFitStep.Full
        : Enum.GetValues<RundownFitStep>().Cast<RundownFitStep?>().FirstOrDefault(s => RequiredWidth(s!.Value) <= width + 0.5) ?? RundownFitStep.StackStartTime;
}

public static class RundownLayout
{
    /// <summary>"10:30 AM" as "10:30", to fit over a dot.</summary>
    public static string ShortTime(string label)
    {
        label = label.Trim();
        if (!label.EndsWith("AM", StringComparison.OrdinalIgnoreCase) && !label.EndsWith("PM", StringComparison.OrdinalIgnoreCase)) return label;
        string head = label[..^2].Trim();
        return head.Length > 0 && char.IsDigit(head[0]) && char.IsDigit(head[^1]) ? head : label;
    }

    /// <summary>
    /// Widths for the drawn columns. With room to spare, Fill columns share it. Without enough, columns give
    /// way toward their minimums, then their hard minimums, and then everything narrows.
    /// </summary>
    public static IReadOnlyDictionary<RundownColumn, double> Widths(double available, IReadOnlyDictionary<RundownColumn, int> drawn,
        Func<RundownColumn, double> preferred, Func<RundownColumn, double> min, Func<RundownColumn, double> hardMin, IReadOnlySet<RundownColumn> fill)
    {
        double Total(Func<RundownColumn, double> width) => drawn.Sum(d => width(d.Key) * d.Value);
        Dictionary<RundownColumn, double> Each(Func<RundownColumn, double> width) => drawn.ToDictionary(d => d.Key, d => width(d.Key));
        Dictionary<RundownColumn, double> Squeeze(Func<RundownColumn, double> from, Func<RundownColumn, double> to)
        {
            double Room(RundownColumn c) => Math.Max(0, from(c) - to(c));
            double share = (Total(from) - available) / Math.Max(Total(Room), 0.001);
            return Each(c => Math.Max(Math.Min(from(c), to(c)), from(c) - Room(c) * share));
        }

        double wanted = Total(preferred);
        if (wanted <= available)
        {
            int shares = drawn.Where(d => fill.Contains(d.Key)).Sum(d => d.Value);
            return Each(c => preferred(c) + (shares > 0 && fill.Contains(c) ? (available - wanted) / shares : 0));
        }
        // A column set narrower than its minimum has no room to give, and none is taken back.
        double Low(RundownColumn c) => Math.Min(preferred(c), min(c));
        double Lowest(RundownColumn c) => Math.Min(Low(c), hardMin(c));
        if (available >= Total(Low)) return Squeeze(preferred, Low);
        if (available >= Total(Lowest)) return Squeeze(Low, Lowest);
        double scale = Math.Clamp(available / Math.Max(Total(Lowest), 1), 0.35, 1);
        return Each(c => Math.Max(18, Lowest(c) * scale));
    }

    // Leader badges

    public const int MaxBadges = 3;
    public static double BadgeGap(double size) => Math.Max(2, Math.Round(size * 0.15));

    public static double BadgesWidth(int count, double size, bool more) =>
        count * size + Math.Max(0, count - 1) * BadgeGap(size) + (more ? BadgeGap(size) + Math.Ceiling(size * 1.1) : 0);

    /// <summary>How many badges to draw, leaving room for "+N" when some are left out.</summary>
    public static int VisibleBadges(int total, double size, double width, bool counts = true)
    {
        for (int n = Math.Min(total, MaxBadges); n > 1; n--)
            if (BadgesWidth(n, size, counts && n < total) <= width + 0.5) return n;
        return Math.Min(total, 1);
    }

    // Shrinking

    public const double FooterHeight = 24;

    /// <summary>Items that end below the space above "+N more", and how much height the ones that fit take.</summary>
    public static (int Hidden, double Height) Overflow(IReadOnlyList<double> bottoms, double scale, double available)
    {
        if (!bottoms.Any(b => b * scale > available + 0.5)) return (0, available);
        double limit = available - FooterHeight;
        return (bottoms.Count(b => b * scale > limit), bottoms.Select(b => b * scale).Where(b => b <= limit).DefaultIfEmpty(0).Max());
    }
}
