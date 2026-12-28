using System.Globalization;
using System.Text;

namespace Relay.Core.Gear;

/// <summary>
/// What a name shows for one pack: a percentage, or bars from 0 to 5 since AA packs report no more than that.
/// Neither when the pack is off, out of range or not heard yet, so an input never shows an old level.
/// </summary>
public readonly record struct BatteryLevel(int? Percent = null, int? Bars = null)
{
    public static readonly BatteryLevel None = default;
    public string Suffix => Percent is { } p ? $" {p}%" : Bars is { } b ? $" {b}/5" : "";

    /// <summary>From 0 to 100, for drawing a battery.</summary>
    public int? Amount => Percent ?? Bars * 20;
}

/// <param name="IsOn">Whether the pack is on, or null while that's unknown.</param>
/// <param name="IsApproximate">The percentage was worked out from bars.</param>
public readonly record struct BatteryReading(bool IsConnected, bool? IsOn = null, int? Percent = null, bool IsApproximate = false)
{
    /// <summary>The receiver has said enough to go by.</summary>
    public bool IsSettled => IsConnected && (IsOn is not null || Percent is not null);

    public BatteryLevel Level => !IsConnected || IsOn == false || Percent is not { } p ? default
        : IsApproximate ? new(Bars: Math.Clamp((int)Math.Round(p / 20.0, MidpointRounding.AwayFromZero), 0, 5)) : new(Percent: Math.Clamp(p, 0, 100));
}

public static class BatteryNameFormat
{
    /// <summary>The name and the level in at most this many bytes. Only the name is ever cut. A level already on it comes off first.</summary>
    public static string Compose(string name, BatteryLevel level, int length)
    {
        string clean = Strip(name), suffix = level.Suffix;
        if (suffix.Length == 0) return Fit(clean, length);
        string cut = Fit(clean, length - suffix.Length).Trim();
        return cut.Length == 0 ? Fit(suffix[1..], length) : cut + suffix;
    }

    /// <summary>As much of the start as fits, never splitting a character.</summary>
    public static string Fit(string text, int bytes)
    {
        if (Encoding.UTF8.GetByteCount(text) <= bytes) return text;
        var result = new StringBuilder();
        var parts = StringInfo.GetTextElementEnumerator(text);
        while (parts.MoveNext())
        {
            bytes -= Encoding.UTF8.GetByteCount(parts.GetTextElement());
            if (bytes < 0) break;
            result.Append(parts.GetTextElement());
        }
        return result.ToString();
    }

    /// <summary>The name without Relay's level. A name that's only a level becomes empty.</summary>
    public static string Strip(string name) => Split(name).Name;

    /// <summary>The level at the end of a name, or null when there's none.</summary>
    public static BatteryLevel? LevelIn(string name) => Split(name).Level;

    private static (string Name, BatteryLevel? Level) Split(string name)
    {
        string text = name.Trim();
        int space = text.LastIndexOf(' ');
        string end = text[(space + 1)..];
        BatteryLevel? level =
            end is [.. { Length: >= 1 and <= 3 } digits, '%'] && digits.All(char.IsAsciiDigit) && int.Parse(digits, CultureInfo.InvariantCulture) is <= 100 and var p ? new(Percent: p)
            : end is [>= '0' and <= '5' and var bars, '/', '5'] ? new(Bars: bars - '0') : null;
        return level is null ? (text, null) : (text[..Math.Max(0, space)].Trim(), level);
    }

    /// <summary>What a name read from the console means for a paired input: Relay's own gives the base name, anything else is a new one typed there.</summary>
    public static (string Name, bool IsNew) Read(string raw, BatteryMapping mapping)
    {
        string read = raw.Trim();
        if (read.Length == 0) return (read, false);
        // What Relay sent, or its start if the console keeps fewer characters.
        if (mapping.LastSent is { Length: > 0 } sent && (read == sent || sent.StartsWith(read, StringComparison.Ordinal) && read.Length > Strip(sent).Length)) return (mapping.BaseName, false);
        string name = Strip(read);
        return name == mapping.BaseName || name.Length == 0 ? (mapping.BaseName, false) : (name, true);
    }
}

/// <summary>What's known about one input between looks.</summary>
/// <param name="HasSynced">False until it was dealt with once since Relay started. The console may still show a name from before.</param>
public readonly record struct BatteryInputState(BatteryLevel Shown, DateTimeOffset? SentAt = null, bool HasSynced = false)
{
    public static BatteryInputState Start(BatteryMapping mapping) => new(mapping.LastSent is { } sent ? BatteryNameFormat.LevelIn(sent) ?? default : default);
}

public sealed record BatteryRename(string MappingId, int Input, string Name, BatteryLevel Level);

/// <summary>Decides which inputs to rename. It sends nothing.</summary>
public static class BatteryNamePlan
{
    public static bool ShouldSend(BatteryLevel wanted, BatteryLevel shown, DateTimeOffset? sentAt, DateTimeOffset now, int step, double interval)
    {
        if (wanted == shown || sentAt is { } at && (now - at).TotalSeconds < interval) return false;
        // Otherwise the bars changed, the pack went on or off, or bars became a percentage.
        return wanted.Percent is not { } to || shown.Percent is not { } from || Math.Abs(to - from) >= Math.Max(1, step);
    }

    /// <summary>The renames due now. <paramref name="states"/> already counts them as sent.</summary>
    /// <param name="waits">Relay just started, so an input whose receiver hasn't answered is left as it is.</param>
    public static List<BatteryRename> Due(BatteryNameSettings settings, int length, Func<BatteryMapping, BatteryReading> read, Dictionary<string, BatteryInputState> states, DateTimeOffset now, bool waits = false)
    {
        var renames = new List<BatteryRename>();
        // Renaming an input whose own name isn't known would lose it.
        foreach (var mapping in settings.Effective.Where(m => m.BaseName.Length > 0))
        {
            var reading = read(mapping);
            var state = states.TryGetValue(mapping.Id, out var known) ? known : BatteryInputState.Start(mapping);
            if (!state.HasSynced && waits && !reading.IsSettled)
            {
                states[mapping.Id] = state;
                continue;
            }
            bool sends = !state.HasSynced ? reading.Level != default || mapping.LastSent is not null
                // The base name or the length changed.
                : (mapping.LastSent ?? mapping.BaseName) != BatteryNameFormat.Compose(mapping.BaseName, state.Shown, length)
                  || ShouldSend(reading.Level, state.Shown, state.SentAt, now, settings.Step, settings.Interval);
            state = state with { HasSynced = true };
            if (sends)
            {
                renames.Add(new(mapping.Id, mapping.Input, BatteryNameFormat.Compose(mapping.BaseName, reading.Level, length), reading.Level));
                state = state with { Shown = reading.Level, SentAt = now };
            }
            states[mapping.Id] = state;
        }
        return renames;
    }

    /// <summary>Puts back the names of inputs that show something else.</summary>
    public static List<BatteryRename> Restore(IEnumerable<BatteryMapping> mappings, int length) =>
        [.. mappings.Where(m => m.LastSent is { } sent && sent != m.BaseName && m.BaseName.Length > 0).Select(m => new BatteryRename(m.Id, m.Input, BatteryNameFormat.Fit(m.BaseName, length), default))];

    /// <summary>What to put back after a change: it was turned off, or a pair was removed or moved to another input.</summary>
    public static List<BatteryRename> RestoreAfter(BatteryNameSettings? old, BatteryNameSettings? now, int length)
    {
        if (old is not { IsEnabled: true }) return [];
        var kept = now is { IsEnabled: true } ? now.Effective.Select(m => (m.Id, m.Input)).ToHashSet() : [];
        return Restore(old.Effective.Where(m => !kept.Contains((m.Id, m.Input))), length);
    }
}
