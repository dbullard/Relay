using System.Globalization;

namespace Relay.Core.Daw;

public enum DawCounterKind { Unknown, Timecode, BarsBeats, FeetFrames, Samples, Clock }

/// <summary>A DAW's own counter, tidied when it's clear what it counts and left as it came when it isn't.</summary>
public sealed record DawCounter(string Text, DawCounterKind Kind)
{
    /// <param name="mode">What the DAW's lights say the counter counts, if anything.</param>
    public static DawCounter Read(string raw, DawCounterKind? mode)
    {
        string text = raw.Trim();
        if (mode == DawCounterKind.BarsBeats || IsBars(text)) return new(text.Replace('|', '.'), DawCounterKind.BarsBeats);
        if (mode == DawCounterKind.FeetFrames || text.IndexOfAny(['+', '\'', '′']) >= 0 || text.Contains("ft", StringComparison.OrdinalIgnoreCase)) return new(text, DawCounterKind.FeetFrames);
        if (text.Contains("sample", StringComparison.OrdinalIgnoreCase) || text.EndsWith("smp", StringComparison.OrdinalIgnoreCase)) return new(text, DawCounterKind.Samples);
        if (Separated(text) is { } parts) return new(text, parts == 3 ? DawCounterKind.Clock : DawCounterKind.Timecode);
        if (mode == DawCounterKind.Timecode && text.Length == 8 && text.All(char.IsAsciiDigit))
        {
            string[] pairs = [text[..2], text[2..4], text[4..6], text[6..]];
            if (Number(pairs[1]) <= 59 && Number(pairs[2]) <= 59) return new(string.Join(':', pairs), DawCounterKind.Timecode);
        }
        return new(text, DawCounterKind.Unknown);
    }

    private static int Number(string digits) => int.TryParse(digits, NumberStyles.None, CultureInfo.InvariantCulture, out int n) ? n : int.MaxValue;

    private static bool IsBars(string text)
    {
        string[] parts = text.Split(text.Contains('|') ? '|' : '.');
        return parts.Length == 3 && parts.All(p => p.Length > 0 && p.All(char.IsAsciiDigit));
    }

    /// <summary>How many parts, when they can be a time.</summary>
    private static int? Separated(string text)
    {
        string[] parts = text.TrimStart('-').Split(text.Contains(':') ? ':' : ';');
        return parts.Length is 3 or 4 && parts.All(p => Number(p) < int.MaxValue) && Number(parts[1]) <= 59 && Number(parts[2]) <= 59 && (parts.Length == 3 || Number(parts[3]) <= 99) ? parts.Length : null;
    }

    public string Receiving => Kind switch
    {
        DawCounterKind.Timecode or DawCounterKind.Clock => "Timecode", DawCounterKind.BarsBeats => "Bars/Beats", DawCounterKind.FeetFrames => "Feet+Frames", DawCounterKind.Samples => "Samples", _ => "DAW Main Counter",
    };
}

/// <summary>Reads what a DAW sends to a control surface: its counter, digit by digit, and its button lights.</summary>
public interface IDawListener
{
    /// <summary>The counter after these bytes, or null when they didn't change it.</summary>
    string? Counter(ReadOnlySpan<byte> bytes);

    /// <summary>Whether a light changed.</summary>
    bool Lights(ReadOnlySpan<byte> bytes);
    IReadOnlyDictionary<DawCommand, bool> Lit { get; }

    /// <summary>What the counter counts, when the DAW lights that up too.</summary>
    DawCounterKind? Mode { get; }
}

public sealed class HuiListener : IDawListener
{
    private static ReadOnlySpan<byte> Display => [0xF0, 0, 0, 0x66, 5, 0, 0x11];

    private readonly byte?[] digits = new byte?[8];
    private readonly Dictionary<DawCommand, bool> lit = [];
    private string? steady;
    private byte? zone;

    public IReadOnlyDictionary<DawCommand, bool> Lit => lit;
    public DawCounterKind? Mode { get; private set; }

    public string? Counter(ReadOnlySpan<byte> bytes)
    {
        string? text = null;
        while (bytes.IndexOf(Display) is >= 0 and var at)
        {
            bytes = bytes[(at + Display.Length)..];
            int end = bytes.IndexOf((byte)0xF7);
            if (end < 0) break;
            // A short message still starts at the first digit. Real Pro Tools has shown that twice.
            for (int i = 0; i < Math.Min(end, digits.Length); i++) digits[i] = bytes[i];
            if (end > 0) text = Text() ?? text;
            bytes = bytes[(end + 1)..];
        }
        return text;
    }

    /// <summary>The last digit comes first.</summary>
    private string? Text()
    {
        string drawn = string.Concat(digits.Reverse().OfType<byte>().Select(Digit)).TrimEnd(), text = drawn.Trim();
        if (text.Length == 0) return null;
        // While it counts, Pro Tools blanks the left digits for a moment. The whole number is still right.
        if (drawn[0] == ' ' && steady is not null && steady.Length > text.Length && steady.EndsWith(text, StringComparison.Ordinal)) return steady;
        return steady = text;
    }

    private static string Digit(byte value) => value == 0x20 ? " " : "0123456789AbC-EF"[value & 0xF] + ((value & 0x10) != 0 ? "." : "");

    public bool Lights(ReadOnlySpan<byte> bytes)
    {
        bool changed = false;
        for (int i = 0; i + 2 < bytes.Length;)
        {
            if ((bytes[i] & 0xF0) != 0xB0)
            {
                i++;
                continue;
            }
            if (bytes[i + 1] == 0x0C) zone = bytes[i + 2];
            else if (bytes[i + 1] == 0x2C) changed |= Light(bytes[i + 2] & 7, (bytes[i + 2] & 0x40) != 0);
            i += 3;
        }
        return changed;
    }

    private bool Light(int port, bool on)
    {
        if (zone == 0x0E && DawMessages.CommandOf(port) is { } command)
        {
            bool was = lit.TryGetValue(command, out bool before);
            lit[command] = on;
            return !was || before != on;
        }
        if (zone != 0x16 || port > 2) return false;
        var mode = port switch { 0 => DawCounterKind.Timecode, 1 => DawCounterKind.FeetFrames, _ => DawCounterKind.BarsBeats };
        var now = on ? mode : Mode == mode ? null : Mode;
        bool changed = now != Mode;
        Mode = now;
        return changed;
    }
}

public sealed class McuListener : IDawListener
{
    // Ten digits, 0x40 on the right to 0x49 on the left.
    private readonly char?[] digits = new char?[10];
    private readonly Dictionary<DawCommand, bool> lit = [];

    public IReadOnlyDictionary<DawCommand, bool> Lit => lit;
    public DawCounterKind? Mode => null;

    public string? Counter(ReadOnlySpan<byte> bytes)
    {
        string? text = null;
        for (int i = 0; i + 2 < bytes.Length;)
        {
            int digit = bytes[i + 1] - 0x40;
            if (bytes[i] != 0xB0 || digit is < 0 or > 9 && bytes[i + 1] is not (0x78 or 0x7B))
            {
                i++;
                continue;
            }
            if (digit is >= 0 and <= 9 && Digit(bytes[i + 2]) is { } shown)
            {
                digits[digit] = shown;
                // Not before every digit has been heard once.
                if (digits.All(d => d is not null)) text = Text() ?? text;
            }
            i += 3;
        }
        return text;
    }

    private static char? Digit(byte value) => value switch
    {
        0 => ' ', >= 0x20 and <= 0x7E => (char)value, _ => (value & 0xF) switch { <= 9 and var n => (char)('0' + n), var n => "AbCdEF"[n - 10] },
    };

    /// <summary>Bars, beats and ticks have a place each. The two between beats and ticks are left out.</summary>
    private string? Text()
    {
        string Part(int from, int to) => string.Concat(Enumerable.Range(0, from - to + 1).Select(i => digits[from - i]!.Value)).Replace(" ", "");
        string text = string.Join('.', new[] { Part(9, 7), Part(6, 5), Part(2, 0) }.Where(p => p.Length > 0));
        return text.Length > 0 ? text : Part(9, 0) is { Length: > 0 } rest ? rest : null;
    }

    public bool Lights(ReadOnlySpan<byte> bytes)
    {
        bool changed = false;
        for (int i = 0; i + 2 < bytes.Length;)
        {
            if ((bytes[i] & 0xE0) != 0x80 || DawMessages.CommandOf(bytes[i + 1] - 0x5A) is not { } command)
            {
                i++;
                continue;
            }
            bool on = (bytes[i] & 0xF0) == 0x90 && bytes[i + 2] > 0, was = lit.TryGetValue(command, out bool before);
            lit[command] = on;
            changed |= !was || before != on;
            i += 3;
        }
        return changed;
    }
}
