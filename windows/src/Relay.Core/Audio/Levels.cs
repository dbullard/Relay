namespace Relay.Core.Audio;

/// <summary>What one input measured, for each weighting. Levels include its calibration except where they say otherwise.</summary>
public sealed record SplReading
{
    public double AFast { get; init; } = double.NaN;
    public double ASlow { get; init; } = double.NaN;
    public double CFast { get; init; } = double.NaN;
    public double CSlow { get; init; } = double.NaN;
    public double ZFast { get; init; } = double.NaN;
    public double ZSlow { get; init; } = double.NaN;

    /// <summary>The digital level, without the calibration.</summary>
    public double Raw { get; init; } = double.NaN;
    public double RawPeak { get; init; } = double.NaN;

    /// <summary>
    /// The sound's energy since this input was opened, and over how many samples. They only grow, so the average
    /// over any stretch is exact from the two readings at its ends, whatever was missed between them.
    /// </summary>
    public double AEnergy { get; init; }
    public double CEnergy { get; init; }
    public double ZEnergy { get; init; }
    public double Samples { get; init; }

    public double Calibration { get; init; }
    public double Rate { get; init; }
    public DateTimeOffset At { get; init; }

    /// <summary>The input stopped sending sound, so there are no levels.</summary>
    public bool IsLost { get; init; }

    public double Level(string weighting, bool slow) => (weighting, slow) switch
    {
        ("a", false) => AFast, ("a", true) => ASlow, ("c", false) => CFast, ("c", true) => CSlow, ("ca", false) => CFast - AFast, ("ca", true) => CSlow - ASlow, (_, false) => ZFast, _ => ZSlow,
    };

    /// <summary>The average level (Leq) since an earlier reading.</summary>
    public double Average(string weighting, SplReading since)
    {
        double samples = Samples - since.Samples;
        double Of(double now, double then) => samples > 0 && (now - then) / samples is > 1e-12 and var mean ? 10 * Math.Log10(mean) : -120;
        double a = Of(AEnergy, since.AEnergy), c = Of(CEnergy, since.CEnergy);
        return weighting switch { "a" => a, "c" => c, "ca" => c - a, _ => Of(ZEnergy, since.ZEnergy) };
    }
}

public static class Decibels
{
    /// <summary>The level of an average power; -120 for silence.</summary>
    public static double FromPower(double power) => power > 1e-20 ? 10 * Math.Log10(power) : -120;

    public static double FromPeak(double peak) => peak > 1e-10 ? 20 * Math.Log10(peak) : -120;

    /// <summary>Averages the energy, not the numbers: 60 and 70 dB average to 67.4. Null when there are none.</summary>
    public static double? Average(IEnumerable<double> levels)
    {
        var finite = levels.Where(double.IsFinite).ToList();
        if (finite.Count == 0) return null;
        // Measured from the loudest, so no power can overflow.
        double top = finite.Max();
        return top + 10 * Math.Log10(finite.Average(l => Math.Pow(10, (l - top) / 10)));
    }
}

/// <summary>
/// A to C weighting and the Fast (125 ms) and Slow (1 s) time weightings of IEC 61672, as Relay for Mac measures
/// them. Uncalibrated: a full-scale sine reads -3.01 dB.
/// </summary>
public sealed class SplMeterDsp
{
    public struct Block
    {
        public double AFast, ASlow, CFast, CSlow, ZFast, ZSlow, AEnergy, CEnergy, ZEnergy, Peak;
    }

    private readonly WeightingFilter? a, c;
    private readonly double fast, slow;
    private double aFast, aSlow, cFast, cSlow, zFast, zSlow;

    public SplMeterDsp(double rate)
    {
        (a, c) = (WeightingFilter.Create("a", rate), WeightingFilter.Create("c", rate));
        (fast, slow) = (Math.Exp(-1 / rate / 0.125), Math.Exp(-1 / rate));
    }

    public Block Process(ReadOnlySpan<float> samples)
    {
        var block = new Block();
        foreach (double z in samples)
        {
            double aw = a?.Next(z) ?? z, cw = c?.Next(z) ?? z, z2 = z * z, a2 = aw * aw, c2 = cw * cw;
            zFast = fast * zFast + (1 - fast) * z2;
            zSlow = slow * zSlow + (1 - slow) * z2;
            aFast = fast * aFast + (1 - fast) * a2;
            aSlow = slow * aSlow + (1 - slow) * a2;
            cFast = fast * cFast + (1 - fast) * c2;
            cSlow = slow * cSlow + (1 - slow) * c2;
            block.Peak = Math.Max(block.Peak, Math.Abs(z));
            block.ZEnergy += z2;
            block.AEnergy += a2;
            block.CEnergy += c2;
        }
        (block.AFast, block.ASlow, block.CFast) = (Decibels.FromPower(aFast), Decibels.FromPower(aSlow), Decibels.FromPower(cFast));
        (block.CSlow, block.ZFast, block.ZSlow) = (Decibels.FromPower(cSlow), Decibels.FromPower(zFast), Decibels.FromPower(zSlow));
        return block;
    }
}
