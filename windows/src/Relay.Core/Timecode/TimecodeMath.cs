using System.Globalization;

namespace Relay.Core.Timecode;

/// <summary>
/// A SMPTE frame rate. 23.976 and 29.97 NDF count frame numbers like 24 and 30 but run 0.1 % slower. 29.97 DF
/// skips frame numbers to stay in step with the clock on the wall.
/// </summary>
/// <param name="Speed">Real frames in a second.</param>
/// <param name="Numbers">Frame numbers in a second, as written in the timecode.</param>
public sealed record TimecodeRate(string Name, double Speed, int Numbers, bool Drops = false)
{
    public static readonly TimecodeRate Fps23976 = new("23.976 fps", 24000 / 1001.0, 24), Fps24 = new("24 fps", 24, 24), Fps25 = new("25 fps", 25, 25),
        Fps2997Ndf = new("29.97 fps NDF", 30000 / 1001.0, 30), Fps2997Df = new("29.97 fps DF", 30000 / 1001.0, 30, true), Fps30 = new("30 fps", 30, 30);

    /// <summary>MIDI timecode's two rate bits. It can't tell 23.976 from 24, or 29.97 NDF from 30; the measured speed does.</summary>
    public static TimecodeRate FromMidi(int bits) => (bits & 3) switch { 0 => Fps24, 1 => Fps25, 2 => Fps2997Df, _ => Fps30 };

    /// <summary>The same two bits, for sending.</summary>
    public int MidiBits => this == Fps24 || this == Fps23976 ? 0 : this == Fps25 ? 1 : Drops ? 2 : 3;

    /// <summary>The slower rate a measured speed can turn out to be.</summary>
    public TimecodeRate? Slower => this == Fps24 ? Fps23976 : this == Fps30 ? Fps2997Ndf : null;
}

public readonly record struct TimecodeValue(int Hours, int Minutes, int Seconds, int Frames)
{
    // 29.97 DF drops frame numbers 00 and 01 at the start of every minute except each tenth.
    private const int Dropped = 2, MinuteDf = 60 * 30 - Dropped, TenMinutesDf = 10 * 60 * 30 - 9 * Dropped;

    public static int FramesPerDay(TimecodeRate rate) => rate.Drops ? 24 * 6 * TenMinutesDf : 24 * 3600 * rate.Numbers;

    /// <summary>Frames since 00:00:00:00.</summary>
    public int Number(TimecodeRate rate)
    {
        int minutes = Hours * 60 + Minutes, raw = (minutes * 60 + Seconds) * rate.Numbers + Frames;
        return rate.Drops ? raw - Dropped * (minutes - minutes / 10) : raw;
    }

    /// <summary>The timecode of a frame. Wraps at 24 hours, both ways.</summary>
    public static TimecodeValue At(int frame, TimecodeRate rate)
    {
        int day = FramesPerDay(rate), f = (frame % day + day) % day;
        if (rate.Drops)
        {
            int tens = f / TenMinutesDf, rest = f % TenMinutesDf;
            f += 9 * Dropped * tens;
            if (rest > Dropped) f += Dropped * ((rest - Dropped) / MinuteDf);
        }
        int seconds = f / rate.Numbers;
        return new(seconds / 3600 % 24, seconds / 60 % 60, seconds % 60, f % rate.Numbers);
    }

    /// <summary>"01:02:03:04", or "01:02:03;04" for drop-frame.</summary>
    public string Text(TimecodeRate rate) => string.Create(CultureInfo.InvariantCulture, $"{Hours:00}:{Minutes:00}:{Seconds:00}{(rate.Drops ? ';' : ':')}{Frames:00}");
}

/// <summary>"This position was true at this time." While running, it counts on from there.</summary>
/// <param name="Frames">Since 00:00:00:00, with the part of a frame.</param>
/// <param name="At">In nanoseconds, on the clock everything timecode uses.</param>
public sealed record TimecodeAnchor(bool Running, TimecodeRate Rate, double Frames, long At)
{
    public double FramesAt(long now) => Running ? Frames + (now - At) / 1e9 * Rate.Speed : Frames;

    public TimecodeReading Read(long now)
    {
        double frames = FramesAt(now);
        return new(Running ? TimecodeStatus.Locked : TimecodeStatus.Stopped, Rate, frames);
    }
}

/// <summary>The last four are for another computer's timecode: still counting without news, gone quiet, no longer shared, and not there to ask yet.</summary>
public enum TimecodeStatus { Starting, NoSignal, Locked, Stopped, Freewheel, Lost, Ended, Waiting }

/// <summary>Where a timecode is right now.</summary>
public sealed record TimecodeReading(TimecodeStatus Status, TimecodeRate? Rate = null, double Position = 0)
{
    /// <summary>Whether the numbers are counting.</summary>
    public bool IsRunning => Status is TimecodeStatus.Locked or TimecodeStatus.Freewheel;

    public int? Frame => Rate is null ? null : (int)Math.Floor(Position);
    public string? Text => Rate is null ? null : TimecodeValue.At(Frame!.Value, Rate).Text(Rate);

    /// <summary>Until a quarter into the next frame, so a late redraw doesn't show one frame twice and skip the next.</summary>
    public TimeSpan ToNextFrame => TimeSpan.FromSeconds((1 - (Position - Math.Floor(Position)) + 0.25) / (Rate?.Speed ?? 30));

    /// <summary>The line under the digits.</summary>
    public static string? Caption(TimecodeRate? rate, string? note) => string.Join(" · ", new[] { rate?.Name, note }.OfType<string>()) is { Length: > 0 } text ? text : null;
}
