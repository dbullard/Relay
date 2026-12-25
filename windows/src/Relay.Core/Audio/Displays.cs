using System.Text.Json.Nodes;

namespace Relay.Core.Audio;

/// <summary>
/// The levels an RTA or Spectrograph shows from bottom to top. On the dB SPL scale they move with the input's
/// calibration, so a range set before it was calibrated still frames the same picture.
/// </summary>
/// <param name="SetAt">The calibration the range was set against.</param>
/// <param name="Moved">How far the range has moved from the saved one, for limits on the same scale.</param>
public readonly record struct LevelRange(bool Calibrated, double Low, double High, double? SetAt, double Moved = 0)
{
    public string Unit => Calibrated ? "dB SPL" : "dBFS";

    /// <summary>How far the ends of the sliders move from their places on the dBFS scale.</summary>
    public double Shift(double calibration) => Calibrated ? SetAt ?? calibration : 0;

    public static LevelRange From(JsonObject o, double usualLow, double? calibration) =>
        new LevelRange(o.Str("levelScale") == "calibrated", o.Num("dBRangeLow") ?? usualLow, o.Num("dBRangeHigh") ?? 0, o.Num("rangeCalibrationDb")).Following(calibration);

    /// <summary>Null, for an input this computer doesn't have, leaves the range as it was saved.</summary>
    private LevelRange Following(double? calibration)
    {
        if (!Calibrated || calibration is not { } now) return this;
        // Tiles saved before the calibration was kept beside the range. A ceiling lower than its slider goes was
        // left behind when the input was calibrated.
        double before = SetAt ?? (High < now - 40 && High is >= -40 and <= 30 ? 0 : now);
        return By(now - before) with { SetAt = now };
    }

    private LevelRange By(double change) => this with { Low = Low + change, High = High + change, Moved = Moved + change };

    /// <summary>The same picture on the other scale.</summary>
    public LevelRange Switched(double calibration) => Calibrated
        ? By(-(SetAt ?? calibration)) with { Calibrated = false, SetAt = null } : By(calibration) with { Calibrated = true, SetAt = calibration };

    public void Save(JsonObject o)
    {
        (o["levelScale"], o["dBRangeLow"], o["dBRangeHigh"]) = (Calibrated ? "calibrated" : "dbfs", Low, High);
        if (SetAt is { } at) o["rangeCalibrationDb"] = at;
        else o.Remove("rangeCalibrationDb");
        if (Moved == 0) return;
        foreach (string key in (string[])["limitWarningDb", "limitAlertDb"])
            if (o.Num(key) is { } limit) o[key] = limit + Moved;
    }

    /// <summary>How the scale and the calibration go together.</summary>
    public string? Note(double calibration) => !Calibrated ? "dBFS ignores the input's SPL calibration. Choose dB SPL to match the SPL Meter."
        : calibration == 0 ? "This input isn't calibrated yet, so dB SPL equals dBFS. Calibrate it in Settings › Audio Inputs." : null;
}

public sealed record RtaSettings
{
    public bool IsEnabled { get; init; } = true;
    public string? InputId { get; init; }

    /// <summary>Inputs drawn over the first one as lines.</summary>
    public IReadOnlyList<string> More { get; init; } = [];
    public IReadOnlySet<string> Hidden { get; init; } = new HashSet<string>();
    public string Resolution { get; init; } = "thirdOct";
    public bool IsCurve { get; init; }
    public bool ShowsPeaks { get; init; } = true;
    public double PeakFall { get; init; } = 20;
    public bool Slow { get; init; }
    public double Lowest { get; init; } = 20;
    public double Highest { get; init; } = 20000;
    public LevelRange Range { get; init; }
    public string Weighting { get; init; } = "z";
    public bool HasLimits { get; init; }
    public double Warning { get; init; } = -12;
    public double Alert { get; init; } = -6;
    public RelayColor Normal { get; init; } = RelayColor.White;
    public RelayColor WarningColor { get; init; } = new(1, 1, 0);
    public RelayColor AlertColor { get; init; } = new(1, 0, 0);
    public bool ShowsFrequencies { get; init; } = true;
    public bool ShowsLevels { get; init; } = true;
    public double Opacity { get; init; } = 1;

    /// <summary>Every input on the tile, the main one first.</summary>
    public IReadOnlyList<string> Inputs => [.. (InputId is null ? More : [InputId, .. More]).Distinct(StringComparer.OrdinalIgnoreCase)];

    /// <param name="calibrationOf">An input's calibration, or null when this computer doesn't have it.</param>
    public static RtaSettings From(ModuleModel module, Func<string, double?> calibrationOf)
    {
        var o = module.Settings;
        string? input = o.Str("inputID");
        IEnumerable<string> Ids(string key) => (o.Arr(key) ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? id) ? id : null).OfType<string>();
        var range = LevelRange.From(o, -60, input is null ? null : calibrationOf(input));
        double low = o.Num("frequencyRangeLow") ?? 20, high = o.Num("frequencyRangeHigh") ?? 20000;
        return new()
        {
            IsEnabled = o.Bool("isEnabled") ?? true, InputId = input, More = [.. Ids("additionalInputIDs")], Hidden = Ids("hiddenSourceIDs").ToHashSet(StringComparer.OrdinalIgnoreCase),
            Resolution = o.Str("bandResolution") ?? "thirdOct", IsCurve = o.Str("displayMode") == "filledCurve", ShowsPeaks = o.Bool("showPeakHold") ?? true, PeakFall = o.Num("peakHoldDecayDbPerSec") ?? 20,
            Slow = o.Str("timeSmoothing") == "slow", Lowest = low > 0 ? low : 20, Highest = high > low && high > 0 ? high : 20000, Range = range,
            Weighting = o.Str("weighting") is "a" or "c" ? o.Str("weighting")! : "z", HasLimits = o.Bool("limitColorEnabled") ?? false,
            Warning = (o.Num("limitWarningDb") ?? -12) + range.Moved, Alert = (o.Num("limitAlertDb") ?? -6) + range.Moved, Normal = RelayColor.From(o.Obj("limitColorNormal")) ?? RelayColor.White,
            WarningColor = RelayColor.From(o.Obj("limitColorWarning")) ?? new(1, 1, 0), AlertColor = RelayColor.From(o.Obj("limitColorAlert")) ?? new(1, 0, 0),
            ShowsFrequencies = o.Bool("showFrequencyAxis") ?? true, ShowsLevels = o.Bool("showDBAxis") ?? true, Opacity = Math.Clamp(o.Num("opacity") ?? 1, 0.1, 1),
        };
    }
}

public sealed record SpectrographSettings
{
    public bool IsEnabled { get; init; } = true;
    public string? InputId { get; init; }
    public bool IsLinear { get; init; }
    public LevelRange Range { get; init; }
    public double RowsPerSecond { get; init; } = 24;
    public string Colors { get; init; } = "firePlasma";
    public IReadOnlyList<(double At, RelayColor Color)> Stops { get; init; } = [];
    public bool ShowsFrequencies { get; init; } = true;
    public double Opacity { get; init; } = 1;
    public bool FollowsRta { get; init; }

    public static readonly (string Value, string Name)[] ColorMaps = [("firePlasma", "Fire Plasma"), ("greenPhosphor", "Green Phosphor"), ("purpleGlow", "Purple Glow"), ("amber", "Amber")];

    /// <summary>The RTA a Spectrograph can follow: the first one on its tab.</summary>
    public static ModuleModel? Rta(TabModel tab) => tab.Tiles.SelectMany(t => t.Modules).FirstOrDefault(m => m.Type == "rta");

    public static SpectrographSettings From(ModuleModel module, TabModel tab, Func<string, double?> calibrationOf)
    {
        var o = module.Settings;
        string? input = o.Str("inputID");
        bool follows = o.Bool("linkToRTA") ?? false;
        var range = LevelRange.From(o, -90, input is null ? null : calibrationOf(input));
        if (follows && Rta(tab) is { } found)
        {
            var rta = RtaSettings.From(found, calibrationOf);
            (input, range) = (rta.InputId ?? input, rta.Range);
        }
        var colors = o.Obj("colorMap");
        return new()
        {
            IsEnabled = o.Bool("isEnabled") ?? true, InputId = input, IsLinear = o.Str("frequencyScale") == "linear", Range = range, RowsPerSecond = Math.Clamp(o.Num("scrollRate") ?? 24, 1, 60),
            Colors = colors?.Str("preset") ?? "firePlasma", ShowsFrequencies = o.Bool("showFrequencyAxis") ?? true, Opacity = Math.Clamp(o.Num("opacity") ?? 1, 0.1, 1), FollowsRta = follows,
            Stops = [.. (colors?.Arr("customStops") ?? []).OfType<JsonObject>().Select(s => (s.Num("position") ?? 0, RelayColor.From(s.Obj("color")) ?? RelayColor.Black))],
        };
    }
}

/// <summary>The picture a Spectrograph scrolls: one row a moment, the newest at the top. Sound may come on any thread.</summary>
public sealed class Spectrogram(bool linear)
{
    private const float Silence = -160;
    private const int Most = 512;

    private readonly Lock gate = new();
    private readonly List<float[]> rows = [];
    private int[] from = [], to = [];
    private (int Bins, double Rate) mapped;
    private DateTimeOffset? last;
    private double due;
    private float[]? waiting;
    private int height = 256;

    public int Version { get; private set; }

    /// <summary>The frequencies at the left and right edges, which depend on the input's sample rate.</summary>
    public (double From, double To) Frequencies { get; private set; } = (20, 24000);

    /// <summary>One row for each point of the tile's height.</summary>
    public void Resize(int rowsShown)
    {
        lock (gate)
        {
            height = Math.Clamp(rowsShown, 64, 4096);
            if (rows.Count > height) rows.RemoveRange(height, rows.Count - height);
            Version++;
        }
    }

    public void Clear()
    {
        lock (gate)
        {
            rows.Clear();
            (last, due, waiting) = (null, 0, null);
            Version++;
        }
    }

    public void Add(Spectrum spectrum, double rowsPerSecond, bool calibrated)
    {
        lock (gate)
        {
            int bins = spectrum.Magnitudes.Length;
            if (mapped != (bins, spectrum.Rate)) Map(bins, spectrum.Rate);
            // On the SPL meter's scale, where a full-scale sine reads -3 dB.
            double offset = -3.0103 + (calibrated ? spectrum.Calibration : 0);
            waiting ??= Enumerable.Repeat(Silence, from.Length).ToArray();
            for (int x = 0; x < from.Length; x++)
            {
                // The loudest of the notes that share a column, so a single one that rings isn't lost.
                float peak = 0;
                for (int bin = from[x]; bin <= to[x]; bin++) peak = Math.Max(peak, spectrum.Magnitudes[bin]);
                if (peak > 1e-10f) waiting[x] = Math.Max(waiting[x], (float)(20 * Math.Log10(peak) + offset));
            }
            due = last is { } before ? due + Math.Clamp((spectrum.At - before).TotalSeconds, 0, 0.5) * rowsPerSecond : 1;
            last = spectrum.At;
            int count = Math.Min((int)due, 30);
            if (count == 0) return;
            due -= Math.Floor(due);
            rows.InsertRange(0, Enumerable.Repeat(waiting, count));
            if (rows.Count > height) rows.RemoveRange(height, rows.Count - height);
            waiting = null;
            Version++;
        }
    }

    /// <summary>Which notes each column shows.</summary>
    private void Map(int bins, double rate)
    {
        double bin = rate / 2 / bins, top = rate / 2, bottom = linear ? 0 : Math.Max(20, bin);
        int width = Math.Min(bins, Most);
        double Edge(int x) => linear ? top * x / width : bottom * Math.Pow(top / bottom, (double)x / width);
        (from, to) = (new int[width], new int[width]);
        for (int x = 0; x < width; x++)
        {
            from[x] = Math.Clamp((int)Math.Round(Edge(x) / bin), 0, bins - 1);
            to[x] = Math.Clamp((int)Math.Floor(Edge(x + 1) / bin), from[x], bins - 1);
        }
        (mapped, Frequencies, waiting) = ((bins, rate), (bottom, top), null);
        rows.Clear();
    }

    /// <summary>The level at a place in the picture, both from 0 to 1. Null where there has been no sound yet.</summary>
    public double? At(double x, double y)
    {
        lock (gate)
        {
            int row = (int)(y * height);
            if (row < 0 || row >= rows.Count || x is < 0 or > 1) return null;
            return rows[row][(int)Math.Round(x * (rows[row].Length - 1))];
        }
    }

    /// <summary>Draws the picture as 0xAARRGGBB pixels. The answer is its size, or null when there's nothing to draw.</summary>
    public (int Width, int Height)? Draw(ref uint[] pixels, LevelRange range, uint[] colors)
    {
        lock (gate)
        {
            if (rows.Count == 0 || range.High <= range.Low) return null;
            int width = from.Length;
            if (pixels.Length != width * height) pixels = new uint[width * height];
            float low = (float)range.Low, scale = 255 / (float)(range.High - range.Low);
            for (int y = 0; y < height; y++)
            {
                var line = pixels.AsSpan(y * width, width);
                if (y >= rows.Count) line.Fill(colors[0]);
                else if (y > 0 && ReferenceEquals(rows[y], rows[y - 1])) pixels.AsSpan((y - 1) * width, width).CopyTo(line);
                else
                {
                    var row = rows[y];
                    for (int x = 0; x < width; x++) line[x] = colors[(int)Math.Clamp((row[x] - low) * scale, 0, 255)];
                }
            }
            return (width, height);
        }
    }

    /// <summary>256 colors from the quietest to the loudest, as 0xAARRGGBB.</summary>
    public static uint[] Colors(SpectrographSettings settings)
    {
        (double At, RelayColor Color)[] stops = settings.Colors switch
        {
            "greenPhosphor" => [(0, new(0, 0, 0)), (0.4, new(0, 0.2, 0)), (1, new(0, 1, 0))],
            "purpleGlow" => [(0, new(0, 0, 0)), (0.5, new(0.5, 0, 0.8)), (1, new(1, 1, 1))],
            "amber" => [(0, new(0, 0, 0)), (0.5, new(0.8, 0.4, 0)), (1, new(1, 0.9, 0.7))],
            "custom" => settings.Stops.Count >= 2 ? [.. settings.Stops] : [(0, new(0, 0, 0)), (1, new(1, 1, 1))],
            _ => [(0, new(0, 0, 0)), (0.25, new(0, 0, 0.5)), (0.5, new(0, 0.8, 0.8)), (0.75, new(1, 1, 0)), (1, new(1, 0, 0))],
        };
        var colors = new uint[256];
        for (int i = 0; i < 256; i++)
        {
            double at = i / 255.0;
            int next = Math.Clamp(Array.FindIndex(stops, s => s.At >= at) is var n and >= 0 ? n : stops.Length - 1, 1, stops.Length - 1);
            var ((from, a), (to, b)) = (stops[next - 1], stops[next]);
            double f = to > from ? Math.Clamp((at - from) / (to - from), 0, 1) : 0;
            uint Mix(double x, double y) => (uint)Math.Clamp((x + f * (y - x)) * 255, 0, 255);
            colors[i] = 0xFF000000 | Mix(a.Red, b.Red) << 16 | Mix(a.Green, b.Green) << 8 | Mix(a.Blue, b.Blue);
        }
        return colors;
    }
}
