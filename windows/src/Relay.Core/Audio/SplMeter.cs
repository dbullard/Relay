using System.Globalization;
using System.Text;

namespace Relay.Core.Audio;

/// <summary>How an SPL Meter tile is set up. The names are the ones Relay for Mac saves.</summary>
public sealed record SplMeterSettings
{
    public bool IsEnabled { get; init; } = true;
    public string? InputId { get; init; }
    public bool ShowsTitle { get; init; }
    public string Weighting { get; init; } = "a";
    public bool Slow { get; init; }
    public bool Averages { get; init; }
    public double AverageSeconds { get; init; } = 60;
    public bool ShowsValue { get; init; } = true;
    public bool ShowsGraph { get; init; } = true;
    public double GraphHeight { get; init; } = 120;
    public bool ShowsUnits { get; init; } = true;
    public double Rate { get; init; } = 10;
    public double GraphSeconds { get; init; } = 30;
    public double HistorySeconds { get; init; } = 600;
    public bool ExportsRaw { get; init; } = true;
    public bool ExportsPeak { get; init; } = true;
    public bool HasLimits { get; init; }
    public double Warning { get; init; } = 90;
    public double Alert { get; init; } = 100;
    public RelayColor Normal { get; init; } = RelayColor.White;
    public RelayColor WarningColor { get; init; } = Yellow;
    public RelayColor AlertColor { get; init; } = Red;
    public bool ShowsLimitText { get; init; } = true;
    public bool ShowsBar { get; init; }
    public double Upper { get; init; } = 12;
    public double Lower { get; init; } = 8;

    public static readonly RelayColor Yellow = new(1, 0.84, 0.04), Red = new(1, 0.27, 0.23);

    public bool IsDifference => Weighting == "ca";

    public static SplMeterSettings From(ModuleModel module)
    {
        var o = module.Settings;
        double Number(string key, double usual, double min) => Math.Max(min, o.Num(key) ?? usual);
        return new()
        {
            IsEnabled = o.Bool("isEnabled") ?? true, InputId = o.Str("inputID"), ShowsTitle = o.Bool("showsTitle") ?? false, Weighting = o.Str("weighting") ?? "a",
            Slow = o.Str("timeWeighting") == "slow", Averages = o.Bool("averagingEnabled") ?? false, AverageSeconds = Number("averagingWindowSeconds", 60, 1),
            ShowsValue = o.Bool("showMainValue") ?? true, ShowsGraph = o.Bool("showGraph") ?? true, GraphHeight = Number("graphHeight", 120, 120), ShowsUnits = o.Bool("showGraphUnits") ?? true,
            Rate = Math.Min(20, Number("publishHz", 10, 1)), GraphSeconds = Number("historyWindowSeconds", 30, 5), HistorySeconds = Number("historyMaxSeconds", 600, 30),
            ExportsRaw = o.Bool("exportIncludeRawDbFS") ?? true, ExportsPeak = o.Bool("exportIncludePeak") ?? true, HasLimits = o.Bool("limitColorEnabled") ?? false,
            Warning = o.Num("limitWarningDb") ?? 90, Alert = o.Num("limitAlertDb") ?? 100, Normal = RelayColor.From(o.Obj("limitColorNormal")) ?? RelayColor.White,
            WarningColor = RelayColor.From(o.Obj("limitColorWarning")) ?? Yellow, AlertColor = RelayColor.From(o.Obj("limitColorAlert")) ?? Red, ShowsLimitText = o.Bool("showsLimitText") ?? true,
            ShowsBar = o.Bool("showBarMeter") ?? false, Upper = o.Num("caUpperLimit") ?? 12, Lower = o.Num("caLowerLimit") ?? 8,
        };
    }

    /// <summary>"dBA Fast • Avg 1m".</summary>
    public string Label
    {
        get
        {
            string time = Slow ? "Slow" : "Fast";
            if (IsDifference) return $"C-A {time}";
            return $"dB{Weighting.ToUpperInvariant()} {time}" + (Averages ? $" • Avg {Window}" : "");
        }
    }

    /// <summary>"1m" or "30s".</summary>
    public string Window => AverageSeconds >= 60 ? $"{Math.Round(AverageSeconds / 60):0}m" : $"{Math.Round(AverageSeconds):0}s";

    /// <summary>Where a level sits against the limits. Null when they're off, or there's no level.</summary>
    public SplLimit? Limit(double level)
    {
        if (!HasLimits || !double.IsFinite(level)) return null;
        if (!IsDifference) return level >= Alert ? SplLimit.Alert : level >= Warning ? SplLimit.Warning : SplLimit.Normal;
        double upper = Math.Max(Upper, Lower), lower = Math.Min(Upper, Lower);
        if (level < lower - 0.05 || level > upper + 0.05) return SplLimit.Alert;
        return Math.Abs(level - lower) <= 0.05 || Math.Abs(level - upper) <= 0.05 ? SplLimit.Warning : SplLimit.Normal;
    }

    public string LimitText(SplLimit limit) => limit == SplLimit.Alert ? IsDifference ? "Out of Range" : "Over Limit" : IsDifference ? "At Limit" : "Near Limit";

    public RelayColor LimitColor(SplLimit limit) => limit switch { SplLimit.Alert => AlertColor, SplLimit.Warning => WarningColor, _ => Normal };
}

public enum SplLimit { Normal, Warning, Alert }

public readonly record struct SplSample(DateTimeOffset At, double Level, double Peak, double Raw, double RawPeak);

/// <summary>The numbers an SPL Meter tile shows, kept from the readings of its input. Readings may come on any thread.</summary>
public sealed class SplMeter
{
    private readonly Lock gate = new();
    private readonly List<SplSample> history = [];
    private SplMeterSettings settings = new();
    private SplReading? window;
    private DateTimeOffset last;
    private double max = double.NaN, windowMax = double.NaN;

    /// <summary>What the big number says: the level, or the average so far in this window.</summary>
    public double Level { get; private set; } = double.NaN;

    /// <summary>The last level itself, which stays on a paused tile.</summary>
    public double LastLevel { get; private set; } = double.NaN;
    public double Progress { get; private set; }
    public bool IsLost { get; private set; }

    /// <summary>The highest number shown since the meter was set up this way or reset.</summary>
    public double Max { get { lock (gate) return max; } }

    /// <summary>The loudest moment in this averaging window.</summary>
    public double WindowMax { get { lock (gate) return windowMax; } }

    /// <summary>Goes up with everything new to show.</summary>
    public int Version { get; private set; }

    public void Use(SplMeterSettings changed)
    {
        lock (gate)
        {
            if (changed == settings) return;
            bool averaging = changed.Averages != settings.Averages || changed.AverageSeconds != settings.AverageSeconds;
            if (averaging) (window, Progress) = (null, 0);
            // A highest number from another weighting would be wrong for this one.
            if (averaging || changed.Weighting != settings.Weighting || changed.Slow != settings.Slow) max = double.NaN;
            if (changed.InputId != settings.InputId) Clear();
            settings = changed;
            Version++;
        }
    }

    /// <summary>Begins a new averaging window, as each time Live Mode starts.</summary>
    public void Restart()
    {
        lock (gate) (window, Progress, windowMax, last) = (null, 0, double.NaN, default);
    }

    public void Reset()
    {
        lock (gate)
        {
            Clear();
            Version++;
        }
    }

    private void Clear()
    {
        history.Clear();
        (window, Progress, max, windowMax, Level, LastLevel, last) = (null, 0, double.NaN, double.NaN, double.NaN, double.NaN, default);
    }

    private static double Highest(double a, double b) => double.IsNaN(a) ? b : double.IsNaN(b) ? a : Math.Max(a, b);

    public void Hear(SplReading reading)
    {
        lock (gate)
        {
            if (reading.IsLost)
            {
                (IsLost, window, Progress, last) = (true, null, 0, default);
                Version++;
                return;
            }
            IsLost = false;
            double level = reading.Level(settings.Weighting, settings.Slow);
            if (!settings.Averages) (window, windowMax) = (null, double.NaN);
            else if (window is null) (window, windowMax) = (reading, level);
            else windowMax = Highest(windowMax, level);

            if ((reading.At - last).TotalSeconds < 1 / settings.Rate - 0.002) return;
            last = reading.At;
            Level = level;
            Progress = 0;
            if (window is { } start)
            {
                // A window that has only just begun has no sound in it yet.
                if (reading.Samples > start.Samples) Level = reading.Average(settings.Weighting, start);
                double elapsed = (reading.At - start.At).TotalSeconds;
                Progress = Math.Min(1, elapsed / settings.AverageSeconds);
                if (elapsed >= settings.AverageSeconds) (window, windowMax) = (reading, level);
            }
            LastLevel = level;
            max = Highest(max, Level);
            history.Add(new(reading.At, level, Highest(Highest(reading.RawPeak + reading.Calibration, max), level), reading.Raw, reading.RawPeak));
            int old = IndexAt(reading.At.AddSeconds(-settings.HistorySeconds));
            // In batches, because each removal moves everything after it.
            if (old >= 64) history.RemoveRange(0, old);
            Version++;
        }
    }

    /// <summary>The newest numbers, or null before there are any.</summary>
    public SplSample? Latest { get { lock (gate) return history.Count > 0 ? history[^1] : null; } }

    private int IndexAt(DateTimeOffset time)
    {
        int from = 0, to = history.Count;
        while (from < to)
        {
            int middle = (from + to) / 2;
            if (history[middle].At < time) from = middle + 1;
            else to = middle;
        }
        return from;
    }

    public IReadOnlyList<SplSample> History()
    {
        lock (gate)
        {
            if (history.Count == 0) return [];
            int first = IndexAt(history[^1].At.AddSeconds(-settings.HistorySeconds));
            return history.GetRange(first, history.Count - first);
        }
    }

    /// <summary>
    /// The graph's points: how long before the newest, and the level, averaged when the meter averages. The first
    /// is at the graph's left edge once there's enough to fill it.
    /// </summary>
    public IReadOnlyList<(double Age, double Level)> Graph()
    {
        lock (gate)
        {
            if (history.Count == 0) return [];
            var newest = history[^1].At;
            double average = settings.Averages ? settings.AverageSeconds : 0;
            int start = Math.Max(0, IndexAt(newest.AddSeconds(-settings.GraphSeconds - average)) - 1), oldest = start;
            var points = new List<(double Age, double Level)>();
            double sum = 0;
            (double Age, double Level)? before = null;
            for (int i = start; i < history.Count; i++)
            {
                double level = history[i].Level;
                if (average > 0)
                {
                    sum += level;
                    while (history[oldest].At < history[i].At.AddSeconds(-average)) sum -= history[oldest++].Level;
                    level = sum / (i - oldest + 1);
                }
                var point = (Age: (newest - history[i].At).TotalSeconds, Level: level);
                if (point.Age > settings.GraphSeconds) before = point;
                else
                {
                    if (before is { } b && b.Age > point.Age)
                        points.Add((settings.GraphSeconds, b.Level + (point.Level - b.Level) * (b.Age - settings.GraphSeconds) / (b.Age - point.Age)));
                    before = null;
                    points.Add(point);
                }
            }
            return points;
        }
    }

    public string Csv(DateTimeOffset now, bool raw, bool peak)
    {
        var text = new StringBuilder("# SPL Meter Export\n").Append("# Generated: ").Append(Stamp(now)).Append('\n').Append("timestamp_iso,spl");
        if (peak) text.Append(",peak");
        if (raw) text.Append(",raw_dbfs");
        if (peak) text.Append(",raw_peak_dbfs");
        foreach (var sample in History())
        {
            text.Append('\n').Append(Stamp(sample.At));
            void Add(double value) => text.Append(',').Append(value.ToString("0.000", CultureInfo.InvariantCulture));
            Add(sample.Level);
            if (peak) Add(sample.Peak);
            if (raw) Add(sample.Raw);
            if (peak) Add(sample.RawPeak);
        }
        return text.ToString();
    }

    internal static string Stamp(DateTimeOffset at) => at.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture);
}
