namespace Relay.Core.Audio;

public static class Weighting
{
    public static readonly (string Value, string Name)[] Banded = [("a", "A"), ("c", "C"), ("z", "Z")];

    /// <summary>The A or C weighting of IEC 61672-1 at a frequency, in dB. An RTA's bands are weighted at their centres.</summary>
    public static double At(string weighting, double frequency)
    {
        double f2 = frequency * frequency, low = f2 + Square(20.598997), high = f2 + Square(12194);
        return weighting switch
        {
            "a" => 20 * Math.Log10(Square(12194) * f2 * f2 / (low * Math.Sqrt((f2 + Square(107.65265)) * (f2 + Square(737.86223))) * high)) + 2,
            "c" => 20 * Math.Log10(Square(12194) * f2 / (low * high)) + 0.06,
            _ => 0,
        };
    }

    internal static double Square(double x) => x * x;
}

/// <summary>Weights sound sample by sample. The designs are Relay for Mac's, so a meter reads the same on both.</summary>
public sealed class WeightingFilter
{
    private readonly List<Section> sections = [];

    /// <summary>Part of the filter, with the highest order first: y = (b0 + b1 z⁻¹ …) / (1 + a1 z⁻¹ …) x.</summary>
    private sealed class Section(double[] b, double[] a)
    {
        private readonly double[] state = new double[b.Length - 1];

        public double Next(double x)
        {
            double y = b[0] * x + state[0];
            for (int i = 1; i < state.Length; i++) state[i - 1] = b[i] * x - a[i] * y + state[i];
            state[^1] = b[^1] * x - a[^1] * y;
            return y;
        }
    }

    public double Next(double x)
    {
        foreach (var section in sections) x = section.Next(x);
        return x;
    }

    /// <summary>Null below 32 kHz, where the highest pole has no room. Levels are then unweighted.</summary>
    public static WeightingFilter? Create(string weighting, double rate)
    {
        var filter = new WeightingFilter();
        bool isA = weighting == "a";
        switch ((int)Math.Round(rate))
        {
            case 44100 when isA:
                filter.sections.Add(new(
                    [2.5574112520425752e-01, -5.1148225040851503e-01, -2.5574112520425752e-01, 1.0229645008170301e+00, -2.5574112520425752e-01, -5.1148225040851503e-01, 2.5574112520425752e-01],
                    [1, -4.0195761811158324e+00, 6.1894064429206939e+00, -4.4531989035441164e+00, 1.4208429496218766e+00, -1.4182547383030442e-01, 4.3511772334951177e-03]));
                break;
            case 48000 when isA:
                filter.sections.Add(new(
                    [2.3430179229951323e-01, -4.6860358459902651e-01, -2.3430179229951320e-01, 9.3720716919805303e-01, -2.3430179229951320e-01, -4.6860358459902651e-01, 2.3430179229951323e-01],
                    [1, -4.1130434087758720e+00, 6.5531217526550503e+00, -4.9908492941633851e+00, 1.7857373029375756e+00, -2.4619059531948767e-01, 1.1224250033231239e-02]));
                break;
            case 44100:
                filter.sections.Add(new([2.1700856194921903e-01, 0, -4.3401712389843805e-01, 0, 2.1700856194921903e-01],
                    [1, -2.1346749636870408e+00, 1.2793335332360627e+00, -1.4955984608939571e-01, 4.9087001746246839e-03]));
                break;
            case 48000:
                filter.sections.Add(new([1.9788712002639328e-01, 0, -3.9577424005278655e-01, 0, 1.9788712002639328e-01],
                    [1, -2.2191729140528018e+00, 1.4551358789471716e+00, -2.4849607388778305e-01, 1.2538823147272466e-02]));
                break;
            default:
                if (rate < 32000) return null;
                filter.sections.AddRange(Design(isA, rate));
                break;
        }
        if (Correction(isA, (int)Math.Round(rate)) is { } correction) filter.sections.Add(correction);
        return filter;
    }

    /// <summary>Undoes the droop these designs have near the top of the range, to within 0.2 dB of the standard through 16 kHz.</summary>
    private static Section? Correction(bool isA, int rate) => (isA, rate) switch
    {
        (true, 44100) => new([2.2207461864234155, 0.9596164195207884, 0.24172782815510938], [1, 1.705728952910498, 0.7273778151992859]),
        (false, 44100) => new([2.221657617790706, 0.9609084861293162, 0.24069810190804175], [1, 1.7068974785637532, 0.7283747505818245]),
        (true, 48000) => new([2.067098231062182, 0.6415778867129099, 0.22691250911252236], [1, 1.4302579008588177, 0.5114094157422678]),
        (false, 48000) => new([2.0686273930873558, 0.6445545758485456, 0.22602773681571478], [1, 1.432805847225656, 0.5132331489610075]),
        (true, 88200) => new([1.30674581919895, -0.6665674795302454, 0.2010940371496537], [1, -0.16618858932369174, 0.006904661805349677]),
        (false, 88200) => new([1.309691262378839, -0.66165098629563, 0.20048207473650134], [1, -0.1582919035263441, 0.006264081680498357]),
        (true, 96000) => new([1.286735322849601, -0.7410179408069745, 0.20542704461571928], [1, -0.2671253259557449, 0.017838984941740747]),
        (false, 96000) => new([1.2897112439399765, -0.7362611283214108, 0.2046690797487955], [1, -0.2590887020499242, 0.016781738882478598]),
        _ => null,
    };

    /// <summary>The analog poles and zeros moved to this rate, at 0 dB at 1 kHz.</summary>
    private static IEnumerable<Section> Design(bool isA, double rate)
    {
        double[] frequencies = isA ? [20.598997, 20.598997, 107.65265, 737.86223, 12194.217, 12194.217] : [20.598997, 20.598997, 12194.217, 12194.217];
        double[] poles = [.. frequencies.Select(f =>
        {
            double s = -2 * rate * Math.Tan(Math.PI * f / rate);
            return (2 * rate + s) / (2 * rate - s);
        })];
        // All but two of the zeros are at 0 Hz. The rest are at the top of the range.
        double[] zeros = [.. Enumerable.Repeat(1.0, poles.Length - 2), -1, -1];
        double w = 2 * Math.PI * 1000 / rate, gain = 1;
        double Distance(double root) => Math.Sqrt(1 - 2 * root * Math.Cos(w) + root * root);
        for (int i = 0; i < poles.Length; i++) gain *= Distance(poles[i]) / Distance(zeros[i]);
        for (int i = 0; i < poles.Length; i += 2)
        {
            double k = i == 0 ? gain : 1;
            yield return new([k, -k * (zeros[i] + zeros[i + 1]), k * zeros[i] * zeros[i + 1]], [1, -(poles[i] + poles[i + 1]), poles[i] * poles[i + 1]]);
        }
    }
}
