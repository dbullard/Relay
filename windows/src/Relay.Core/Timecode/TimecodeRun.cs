namespace Relay.Core.Timecode;

/// <summary>
/// Turns positions with their times into an anchor, whatever they came from. Spots starts, jumps and stops, and
/// tells 23.976 from 24 and 29.97 from 30 by measuring the speed.
/// </summary>
/// <param name="smoothing">How many positions are averaged to place the anchor.</param>
public sealed class TimecodeRun(int smoothing)
{
    private const double StopFrames = 4, JumpFrames = 1;
    private const long ShortestStop = 120_000_000, MeasureFor = 3_000_000_000;

    public readonly record struct Point(double Position, long At);

    private readonly List<Point> points = [];
    private TimecodeRate? named;
    private Point? start;
    private long? heardAt;

    public TimecodeAnchor? Anchor { get; private set; }
    public TimecodeRate? Rate { get; private set; }

    public void Observe(IReadOnlyList<Point> more, TimecodeRate rate)
    {
        if (more.Count == 0) return;
        Name(rate);
        if (Anchor is { Running: true } now && now.Rate == Rate && Math.Abs(now.FramesAt(more[0].At) - more[0].Position) > JumpFrames) StartOver();
        points.AddRange(more);
        if (points.Count > smoothing) points.RemoveRange(0, points.Count - smoothing);
        start ??= points[0];
        Heard(more[^1].At);
        Measure();
        Anchor = Fit();
    }

    /// <summary>The signal is still there, without a new position yet.</summary>
    public void Heard(long at)
    {
        if (heardAt is null || at >= heardAt) heardAt = at;
    }

    /// <summary>Timecode says nothing when it stops; it just ends.</summary>
    public void Check(long now)
    {
        if (Anchor is not { Running: true } anchor || heardAt is not { } last) return;
        if (now - last <= Math.Max(ShortestStop, StopFrames * 1e9 / anchor.Rate.Speed)) return;
        Anchor = new(false, anchor.Rate, Math.Floor(anchor.FramesAt(last)), last);
        StartOver();
    }

    /// <summary>A jump while stopped.</summary>
    public void Locate(double frame, TimecodeRate rate, long at)
    {
        Name(rate);
        StartOver();
        Anchor = new(false, Rate!, frame, at);
    }

    private void Name(TimecodeRate rate)
    {
        if (rate == named) return;
        named = Rate = rate;
        StartOver();
    }

    private void StartOver()
    {
        points.Clear();
        start = null;
    }

    private void Measure()
    {
        if (named?.Slower is not { } slower || start is not { } from || points[^1].At - from.At < MeasureFor) return;
        double speed = (points[^1].Position - from.Position) / ((points[^1].At - from.At) / 1e9);
        Rate = Math.Abs(speed - slower.Speed) < Math.Abs(speed - named.Speed) ? slower : named;
    }

    /// <summary>At the newest position, placed by every recent one, which evens out messages that came late.</summary>
    private TimecodeAnchor Fit()
    {
        var last = points[^1];
        double frame = 1e9 / Rate!.Speed;
        return new(true, Rate, last.Position, last.At + (long)Math.Round(points.Average(p => p.At - last.At + (last.Position - p.Position) * frame)));
    }
}

/// <summary>MIDI timecode: quarter frames while it runs, a full frame for a jump.</summary>
public sealed class MidiTimecode
{
    private readonly TimecodeRun run = new(32);
    private readonly int[] pieces = new int[8];
    private readonly List<long> times = [];

    /// <summary>Whether a message, or a few in a row, finishes a whole timecode.</summary>
    public static bool Completes(ReadOnlySpan<byte> bytes)
    {
        for (int i = 0; i < bytes.Length; i++)
        {
            if (bytes[i] == 0xF1 && i + 1 < bytes.Length && (bytes[++i] & 0x70) == 0x70) return true;
            if (bytes[i] == 0xF0 && i + 4 < bytes.Length && bytes[i + 1] == 0x7F && bytes[i + 3] == 1 && bytes[i + 4] == 1) return true;
        }
        return false;
    }

    public void Hear(ReadOnlySpan<byte> bytes, long at)
    {
        for (int i = 0; i < bytes.Length; i++)
        {
            if (bytes[i] == 0xF1 && i + 1 < bytes.Length) Quarter(bytes[++i], at);
            else if (bytes[i] == 0xF0 && bytes[i..].IndexOf((byte)0xF7) is > 0 and var end)
            {
                Jump(bytes.Slice(i, end + 1), at);
                i += end;
            }
        }
    }

    private void Quarter(byte data, long at)
    {
        int piece = data >> 4 & 7;
        if (piece == 0) times.Clear();
        else if (piece != times.Count || times.Count == 0)
        {
            // A message went missing, or it plays backwards. Wait for the next first piece.
            times.Clear();
            return;
        }
        times.Add(at);
        pieces[piece] = data & 0xF;
        run.Heard(at);
        if (piece != 7) return;
        var value = new TimecodeValue(pieces[6] | (pieces[7] & 1) << 4, pieces[4] | (pieces[5] & 3) << 4, pieces[2] | (pieces[3] & 3) << 4, pieces[0] | (pieces[1] & 1) << 4);
        var rate = TimecodeRate.FromMidi(pieces[7] >> 1);
        // The value names the frame that began with the first piece. Each later piece is a quarter frame on.
        int first = value.Number(rate);
        run.Observe([.. times.Select((t, i) => new TimecodeRun.Point(first + i * 0.25, t))], rate);
        times.Clear();
    }

    /// <summary>F0 7F, the device, 01 01, hours with the rate, minutes, seconds, frames, F7.</summary>
    private void Jump(ReadOnlySpan<byte> message, long at)
    {
        if (message.Length != 10 || message[1] != 0x7F || message[3] != 1 || message[4] != 1) return;
        var rate = TimecodeRate.FromMidi(message[5] >> 5);
        times.Clear();
        run.Locate(new TimecodeValue(message[5] & 0x1F, message[6] & 0x3F, message[7] & 0x3F, message[8] & 0x1F).Number(rate), rate, at);
    }

    public TimecodeReading Read(long now) => Anchor(now)?.Read(now) ?? new(TimecodeStatus.NoSignal);

    /// <summary>What it counts from, or null without a signal. Other computers get this.</summary>
    public TimecodeAnchor? Anchor(long now)
    {
        run.Check(now);
        return run.Anchor;
    }
}
