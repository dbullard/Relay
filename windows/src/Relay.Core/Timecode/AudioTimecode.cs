namespace Relay.Core.Timecode;

/// <param name="End">The sample where the frame's last bit ended, counted from the first one heard. The next frame starts there.</param>
public readonly record struct AudioTimecodeFrame(TimecodeValue Value, bool Drops, double End, double SamplesPerBit);

/// <summary>
/// SMPTE linear timecode (LTC) from sound. Each frame is 80 bits. Every bit starts with a change of level, and a 1
/// has a second change halfway. The frame ends with 0011 1111 1111 1101.
/// </summary>
public sealed class AudioTimecodeDecoder
{
    private const int Bits = 80;
    private const ushort Sync = 0b0011_1111_1111_1101;
    private const float Silence = 0.003f;

    private readonly byte[] bits = new byte[Bits];
    // Any 40 in a row include a whole bit: the most 1s in a row is the sync word's twelve, 24 halves.
    private readonly double[] intervals = new double[40];
    private readonly double shortest, longest;
    private readonly float decay;
    private float previous, envelope;
    private bool high;
    private double? crossing, changedAt, half;
    private double bit;
    private int next, interval, sinceSync, sinceFrame = int.MaxValue / 2;
    private ushort recent;

    public AudioTimecodeDecoder(double rate)
    {
        Rate = rate;
        // Between 24 and 30 frames a second to begin with. It follows the real speed, from 0.3 to 2.5 times normal.
        (bit, shortest, longest) = (rate / (Bits * 27), rate / (Bits * 30 * 2.5), rate / (Bits * 24 * 0.3));
        decay = (float)Math.Exp(-1 / (0.05 * rate));
    }

    public double Rate { get; }

    /// <summary>Samples heard so far.</summary>
    public long Heard { get; private set; }

    public void Hear(ReadOnlySpan<float> samples, Action<AudioTimecodeFrame> found)
    {
        foreach (float sample in samples)
        {
            long index = Heard++;
            envelope = Math.Max(Math.Abs(sample), envelope * decay);
            if (envelope < Silence)
            {
                // Whatever comes back may run at another speed.
                if (changedAt is not null) Forget();
            }
            else
            {
                if (sample >= 0 != previous >= 0 && index > 0)
                {
                    double part = previous / (previous - sample);
                    crossing = index - 1 + (double.IsFinite(part) ? part : 1);
                }
                float least = Math.Max(Silence, 0.15f * envelope);
                if (high ? sample < -least : sample > least)
                {
                    high = !high;
                    Change(crossing ?? index, found);
                }
            }
            previous = sample;
        }
    }

    private void Forget()
    {
        (changedAt, half, crossing, sinceFrame) = (null, null, null, int.MaxValue / 2);
        Array.Clear(intervals);
    }

    private void Change(double at, Action<AudioTimecodeFrame> found)
    {
        double? before = changedAt;
        changedAt = at;
        if (before is null || at <= before) return;
        double length = at - before.Value;
        intervals[interval] = length;
        interval = (interval + 1) % intervals.Length;
        // Until a frame has been read, the longest of the last few is a whole bit, whatever the speed.
        if (sinceFrame > 2 * Bits) bit = Math.Clamp(intervals.Max(), shortest, longest);

        if (length >= 0.75 * bit)
        {
            // Much longer than any bit means the estimate was too short.
            bit = length > 1.5 * bit ? Math.Min(longest, length) : bit + 0.1 * (length - bit);
            half = null;
            Add(0, at, found);
        }
        else if (half is { } first)
        {
            half = null;
            bit += 0.1 * (first + length - bit);
            Add(1, at, found);
        }
        else half = length;
        bit = Math.Clamp(bit, shortest, longest);
    }

    private void Add(byte value, double at, Action<AudioTimecodeFrame> found)
    {
        bits[next] = value;
        next = (next + 1) % Bits;
        recent = (ushort)(recent << 1 | value);
        sinceSync++;
        sinceFrame++;
        if (recent != Sync || sinceSync < Bits) return;
        sinceSync = 0;
        if (Decode(at) is not { } frame) return;
        sinceFrame = 0;
        found(frame);
    }

    private int Field(int start, int count)
    {
        int value = 0;
        for (int i = 0; i < count; i++) value |= bits[(next + start + i) % Bits] << i;
        return value;
    }

    private AudioTimecodeFrame? Decode(double at)
    {
        int f = Field(0, 4), s = Field(16, 4), m = Field(32, 4), h = Field(48, 4);
        if (f > 9 || s > 9 || m > 9 || h > 9) return null;
        var value = new TimecodeValue(Field(56, 2) * 10 + h, Field(40, 3) * 10 + m, Field(24, 3) * 10 + s, Field(8, 2) * 10 + f);
        return value is { Frames: < 30, Seconds: < 60, Minutes: < 60, Hours: < 24 } ? new(value, Field(10, 1) == 1, at, bit) : null;
    }
}

/// <summary>Sound with timecode in, readings out.</summary>
public sealed class AudioTimecode(double rate)
{
    private readonly AudioTimecodeDecoder decoder = new(rate);
    private readonly TimecodeRun run = new(8);
    private int? numbers;

    public double Rate => decoder.Rate;

    /// <param name="at">When the first of these samples reached the input.</param>
    public void Hear(ReadOnlySpan<float> samples, long at)
    {
        long before = decoder.Heard;
        decoder.Hear(samples, frame =>
        {
            var named = Name(frame);
            // The bits name the frame they were sent in. When they end, the next one begins.
            run.Observe([new(frame.Value.Number(named) + 1, at + (long)Math.Round((frame.End - before) / Rate * 1e9))], named);
        });
    }

    /// <summary>The sound doesn't say its rate. How fast the bits come tells 24, 25 and 30 apart, and the run measures the rest.</summary>
    private TimecodeRate Name(AudioTimecodeFrame frame)
    {
        double speed = Rate / (80 * frame.SamplesPerBit);
        int nearest = new[] { 24, 25, 30 }.MinBy(n => Math.Abs(n - speed));
        // It stays, unless another is clearly closer or a frame number rules it out.
        if (numbers is not { } now) numbers = frame.Value.Frames >= nearest ? 30 : nearest;
        else if (frame.Value.Frames >= now) numbers = Math.Max(nearest, 30);
        else if (Math.Abs(nearest - speed) + 0.5 < Math.Abs(now - speed)) numbers = nearest;
        return numbers switch { 24 => TimecodeRate.Fps24, 25 => TimecodeRate.Fps25, _ => frame.Drops ? TimecodeRate.Fps2997Df : TimecodeRate.Fps30 };
    }

    public TimecodeReading Read(long now) => Anchor(now)?.Read(now) ?? new(TimecodeStatus.NoSignal);

    /// <summary>What it counts from, or null without a signal. Other computers get this.</summary>
    public TimecodeAnchor? Anchor(long now)
    {
        run.Check(now);
        return run.Anchor;
    }
}
