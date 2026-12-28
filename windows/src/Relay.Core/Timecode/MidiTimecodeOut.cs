namespace Relay.Core.Timecode;

/// <summary>
/// Makes MIDI timecode from any reading: quarter frames while it runs, eight over two frames, and one whole position
/// when it stops or is moved while stopped. A port of MTCGenerator.swift.
/// </summary>
public sealed class MidiTimecodeOut
{
    private const double JumpFrames = 1;

    private TimecodeRate? running;
    private int first, piece;
    private long sentAt;
    private (int Frame, TimecodeRate Rate)? stopped;

    /// <summary>The messages due until <paramref name="until"/>, and when the next one is. Null when none is coming.</summary>
    public (IReadOnlyList<(long At, byte[] Bytes)> Messages, long? Next) Step(TimecodeReading? reading, long now, long until)
    {
        if (reading?.Rate is not { } rate || !(reading.IsRunning || reading.Status == TimecodeStatus.Stopped))
        {
            // The quarter frames just end: that's how MIDI timecode says its source is gone.
            Reset();
            return ([], null);
        }
        if (reading.IsRunning) return Run(reading.Position, rate, now, until);
        running = null;
        var here = (reading.Frame!.Value, rate);
        if (stopped == here) return ([], null);
        stopped = here;
        return ([(now, Whole(here.Item1, rate))], null);
    }

    public void Reset() => (running, stopped) = (null, null);

    private (IReadOnlyList<(long, byte[])>, long?) Run(double position, TimecodeRate rate, long now, long until)
    {
        stopped = null;
        if (running != rate || Math.Abs(first + piece / 4.0 - position) > JumpFrames)
            (running, first, piece, sentAt) = (rate, (int)Math.Ceiling(position), 0, now);
        var due = new List<(long, byte[])>();
        while (true)
        {
            double ahead = first + piece / 4.0 - position;
            long at = Math.Max(sentAt, ahead > 0 ? now + (long)Math.Round(ahead * 1e9 / rate.Speed) : now);
            if (at > until) return (due, at);
            due.Add((at, Quarter(piece, first, rate)));
            sentAt = at;
            if (++piece < 8) continue;
            piece = 0;
            first += 2;
        }
    }

    public static byte[] Quarter(int piece, int frame, TimecodeRate rate)
    {
        var t = TimecodeValue.At(frame, rate);
        int value = piece switch
        {
            0 => t.Frames & 0xF, 1 => t.Frames >> 4 & 1, 2 => t.Seconds & 0xF, 3 => t.Seconds >> 4 & 3,
            4 => t.Minutes & 0xF, 5 => t.Minutes >> 4 & 3, 6 => t.Hours & 0xF, _ => t.Hours >> 4 & 1 | rate.MidiBits << 1,
        };
        return [0xF1, (byte)(piece << 4 | value)];
    }

    public static byte[] Whole(int frame, TimecodeRate rate)
    {
        var t = TimecodeValue.At(frame, rate);
        return [0xF0, 0x7F, 0x7F, 1, 1, (byte)(rate.MidiBits << 5 | t.Hours), (byte)t.Minutes, (byte)t.Seconds, (byte)t.Frames, 0xF7];
    }
}
