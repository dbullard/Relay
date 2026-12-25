namespace Relay.Core.Audio;

/// <summary>How loud each frequency was in one stretch of sound. <see cref="Magnitudes"/> has one value per <see cref="BinHz"/>, from 0 Hz.</summary>
/// <param name="Low">The same from a stretch eight times as long, which can tell low notes apart. Null until there has been enough sound.</param>
public sealed record Spectrum(float[] Magnitudes, float[]? Low, double Rate, double Calibration, DateTimeOffset At)
{
    public double BinHz => Rate / 2 / Magnitudes.Length;
}

/// <summary>Finds the frequencies in a stretch of sound. A sine as loud as 1 reads 1 in its own bin.</summary>
public sealed class SpectrumAnalyzer
{
    private readonly int half;
    private readonly float[] window;
    private readonly double[] re, im, cos, sin;
    private readonly int[] reversed;

    /// <param name="size">How many samples at a time. A power of two.</param>
    public SpectrumAnalyzer(int size)
    {
        if (size < 4 || (size & (size - 1)) != 0) throw new ArgumentOutOfRangeException(nameof(size));
        (Size, half) = (size, size / 2);
        window = [.. Enumerable.Range(0, size).Select(i => (float)(0.5 - 0.5 * Math.Cos(2 * Math.PI * i / size)))];
        (re, im) = (new double[half], new double[half]);
        cos = [.. Enumerable.Range(0, half).Select(i => Math.Cos(2 * Math.PI * i / size))];
        sin = [.. Enumerable.Range(0, half).Select(i => Math.Sin(2 * Math.PI * i / size))];
        reversed = new int[half];
        for (int i = 1; i < half; i++) reversed[i] = reversed[i >> 1] >> 1 | ((i & 1) == 1 ? half >> 1 : 0);
    }

    public int Size { get; }

    /// <summary>The newest samples in a ring that ends just before <paramref name="end"/>.</summary>
    public float[] Analyze(float[] ring, long end)
    {
        // Even samples as the real part and odd ones as the imaginary part halves the work.
        long start = end - Size + ring.Length * (long)(Size / ring.Length + 1);
        for (int i = 0; i < half; i++)
        {
            int to = reversed[i];
            re[to] = ring[(start + 2 * i) % ring.Length] * window[2 * i];
            im[to] = ring[(start + 2 * i + 1) % ring.Length] * window[2 * i + 1];
        }
        for (int length = 2; length <= half; length *= 2)
        {
            int step = Size / length;
            for (int block = 0; block < half; block += length)
            {
                for (int k = 0; k < length / 2; k++)
                {
                    int a = block + k, b = a + length / 2;
                    double wr = cos[k * step], wi = -sin[k * step];
                    double tr = re[b] * wr - im[b] * wi, ti = re[b] * wi + im[b] * wr;
                    (re[b], im[b]) = (re[a] - tr, im[a] - ti);
                    (re[a], im[a]) = (re[a] + tr, im[a] + ti);
                }
            }
        }
        var magnitudes = new float[half];
        // 2 for the half of the spectrum left out, 2 for what the window takes away.
        double scale = 4.0 / Size;
        magnitudes[0] = (float)(Math.Abs(re[0] + im[0]) * scale);
        for (int k = 1; k < half; k++)
        {
            int m = half - k;
            double er = (re[k] + re[m]) / 2, ei = (im[k] - im[m]) / 2, or = (im[k] + im[m]) / 2, oi = (re[m] - re[k]) / 2;
            double xr = er + or * cos[k] + oi * sin[k], xi = ei + oi * cos[k] - or * sin[k];
            magnitudes[k] = (float)(Math.Sqrt(xr * xr + xi * xi) * scale);
        }
        return magnitudes;
    }
}

/// <summary>The bands of an RTA, from 1 to 48 per octave.</summary>
public sealed class RtaBands
{
    public static readonly (string Value, string Name)[] Resolutions =
        [("oct", "1-octave"), ("thirdOct", "1/3-octave"), ("sixthOct", "1/6-octave"), ("twelfthOct", "1/12-octave"), ("twentyFourthOct", "1/24-octave"), ("fortyEighthOct", "1/48-octave")];

    /// <summary>A tone spreads over about 1.5 bins of the window's spectrum, and a peak of 1 is a power of 1/2.</summary>
    private const double PowerScale = 1.5 * 2;

    /// <summary>Bands narrower than this many bins read the long stretch of sound.</summary>
    private const double NarrowBins = 6;

    private readonly double[] edges;
    private readonly double[] powers;
    private DateTimeOffset? last;

    public RtaBands(string resolution, double low, double high)
    {
        int perOctave = PerOctave(resolution);
        var centers = new List<double>();
        for (int k = (int)Math.Ceiling(perOctave * Math.Log2(low / 1000)); k <= (int)Math.Floor(perOctave * Math.Log2(high / 1000)); k++) centers.Add(1000 * Math.Pow(2, (double)k / perOctave));
        Centers = centers;
        double halfBand = Math.Pow(2, 0.5 / perOctave);
        edges = centers.Count == 0 ? [] : [.. centers.Select(c => c / halfBand), centers[^1] * halfBand];
        powers = new double[centers.Count];
        (Levels, Peaks) = (Enumerable.Repeat(-120.0, centers.Count).ToArray(), Enumerable.Repeat(-120.0, centers.Count).ToArray());
    }

    public IReadOnlyList<double> Centers { get; }
    public double[] Levels { get; }
    public double[] Peaks { get; }

    private static int PerOctave(string resolution) => resolution switch { "oct" => 1, "sixthOct" => 6, "twelfthOct" => 12, "twentyFourthOct" => 24, "fortyEighthOct" => 48, _ => 3 };

    /// <summary>How much sound a resolution needs at a time. More at high sample rates, to tell the same notes apart.</summary>
    public static int FftSize(string resolution, double rate)
    {
        int size = PerOctave(resolution) switch { 1 => 2048, 3 => 4096, 6 or 12 => 8192, _ => 16384 };
        double octaves = rate > 0 ? Math.Round(Math.Log2(rate / 48000)) : 0;
        return size << (int)Math.Clamp(octaves, 0, 3);
    }

    /// <param name="offset">Added to every band: the calibration, on the dB SPL scale.</param>
    /// <param name="fall">How fast a held peak comes down, in dB a second.</param>
    public void Add(Spectrum spectrum, bool slow, double fall, double offset, string weighting)
    {
        double seconds = last is { } before ? Math.Clamp((spectrum.At - before).TotalSeconds, 0, 0.5) : 0.05, keep = Math.Exp(-seconds / (slow ? 1 : 0.125));
        last = spectrum.At;
        for (int i = 0; i < Levels.Length; i++)
        {
            powers[i] = keep * powers[i] + (1 - keep) * Power(spectrum, edges[i], edges[i + 1]);
            Levels[i] = (powers[i] > 1e-12 ? 10 * Math.Log10(powers[i]) : -120) + offset + Weighting.At(weighting, Centers[i]);
            Peaks[i] = Math.Max(Levels[i], Peaks[i] - fall * seconds);
        }
    }

    /// <summary>Each bin counts by how much of it is inside the band, so neighbors never count the same sound twice.</summary>
    private static double Power(Spectrum spectrum, double from, double to)
    {
        var bins = spectrum.Low is { } low && (to - from) / spectrum.BinHz < NarrowBins ? low : spectrum.Magnitudes;
        double width = spectrum.Rate / 2 / bins.Length, power = 0;
        int first = Math.Max(0, (int)Math.Floor(from / width - 0.5)), last = Math.Min(bins.Length - 1, (int)Math.Ceiling(to / width + 0.5));
        for (int k = first; k <= last; k++)
        {
            double inside = Math.Min(to, (k + 0.5) * width) - Math.Max(from, (k - 0.5) * width);
            if (inside > 0) power += (double)bins[k] * bins[k] * inside / width;
        }
        return power / PowerScale;
    }
}
