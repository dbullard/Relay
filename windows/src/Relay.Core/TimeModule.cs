using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>A Time module's settings, with Relay for Mac's defaults for anything missing.</summary>
public sealed record TimeSettings(
    string Mode, int CountdownSeconds, bool AutoStartCountdown, bool AutoStartTimer, int? AlertSeconds,
    RelayColor AlertColor, bool ShowsDate, string DateFormat, string TimeFormat, bool ShowsHeader, bool FillsTile)
{
    public static TimeSettings From(ModuleModel module)
    {
        var o = module.Json.Obj("timeConfig") ?? new JsonObject();
        string time = o.Str("clockTimeFormat")?.Trim() ?? "";
        return new(
            o.Str("modeRaw") is "countdown" or "timer" ? o.Str("modeRaw")! : "clock",
            Math.Max(0, o.Int("countdownSeconds") ?? 300),
            o.Bool("autoStartCountdownInLiveMode") ?? false,
            o.Bool("autoStartTimerInLiveMode") ?? false,
            o.Int("timerElapsedAlertThresholdSeconds"),
            RelayColor.From(o.Obj("timerElapsedAlertColor")) ?? new(1, 0, 0),
            o.Bool("clockShowsDate") ?? true,
            o.Str("clockDateFormat") ?? "EEE, MMM d",
            time.Length == 0 ? "h:mm a" : time,
            o.Bool("showHeader") ?? true,
            o.Bool("clockFillsTile") ?? false);
    }

    /// <summary>Reads "5", "5:00" or "1:05:00"; a bare number is minutes.</summary>
    public static int? Parse(string? text)
    {
        var parts = (text ?? "").Trim().Split(':');
        if (parts.Length > 3) return null;
        long total = 0;
        foreach (string part in parts)
        {
            if (!int.TryParse(part, NumberStyles.None, CultureInfo.InvariantCulture, out int value)) return null;
            total = total * 60 + value;
        }
        if (parts.Length == 1) total *= 60;
        return total <= 99 * 3600 ? (int)total : null;
    }

    public static string Format(int seconds) => seconds >= 3600
        ? $"{seconds / 3600}:{seconds % 3600 / 60:00}:{seconds % 60:00}"
        : $"{seconds / 60}:{seconds % 60:00}";
}

/// <summary>
/// A running countdown or timer. It keeps a time to count from, never a number that ticks, so a busy
/// computer can't make it drift.
/// </summary>
public sealed class StopwatchState(Func<DateTime>? now = null)
{
    private readonly Func<DateTime> now = now ?? (() => DateTime.UtcNow);
    private DateTime? startedAt;
    private TimeSpan banked;

    public bool IsRunning => startedAt is not null;
    public TimeSpan Elapsed => banked + (startedAt is { } s ? now() - s : TimeSpan.Zero);
    public int ElapsedSeconds => Math.Max(0, (int)Math.Floor(Elapsed.TotalSeconds));

    public int Remaining(int duration) => Math.Max(0, (int)Math.Ceiling(duration - Elapsed.TotalSeconds));
    public int Overrun(int duration) => Math.Max(0, (int)Math.Floor(Elapsed.TotalSeconds - duration));

    public void Start() => startedAt ??= now();
    public void Pause()
    {
        banked = Elapsed;
        startedAt = null;
    }
    public void Reset()
    {
        banked = TimeSpan.Zero;
        startedAt = null;
    }
}

/// <summary>Formats dates with the patterns Relay saves ("EEE, MMM d"), which .NET spells differently.</summary>
public static class SwiftDateFormat
{
    public static string Format(DateTime date, string pattern, CultureInfo? culture = null)
    {
        culture ??= CultureInfo.CurrentCulture;
        var result = new StringBuilder();
        for (int i = 0; i < pattern.Length;)
        {
            char c = pattern[i];
            if (c == '\'')
            {
                i = Quoted(pattern, i, result);
                continue;
            }
            int run = 1;
            while (i + run < pattern.Length && pattern[i + run] == c) run++;
            result.Append(char.IsAsciiLetter(c) ? Field(date, c, run, culture) : new string(c, run));
            i += run;
        }
        return result.ToString();
    }

    private static int Quoted(string pattern, int start, StringBuilder result)
    {
        if (start + 1 < pattern.Length && pattern[start + 1] == '\'')
        {
            result.Append('\'');
            return start + 2;
        }
        int i = start + 1;
        for (; i < pattern.Length; i++)
        {
            if (pattern[i] != '\'') result.Append(pattern[i]);
            else if (i + 1 < pattern.Length && pattern[i + 1] == '\'') { result.Append('\''); i++; }
            else return i + 1;
        }
        return i;
    }

    private static string Field(DateTime d, char c, int run, CultureInfo culture)
    {
        string Number(int value) => value.ToString(culture).PadLeft(run, '0');
        var names = culture.DateTimeFormat;
        return c switch
        {
            'E' or 'c' => run >= 4 ? names.GetDayName(d.DayOfWeek) : names.GetAbbreviatedDayName(d.DayOfWeek),
            'M' or 'L' => run >= 4 ? names.GetMonthName(d.Month) : run == 3 ? names.GetAbbreviatedMonthName(d.Month) : Number(d.Month),
            'd' => Number(d.Day),
            'y' or 'Y' => run == 2 ? (d.Year % 100).ToString("00", culture) : Number(d.Year),
            'H' => Number(d.Hour),
            'h' => Number(d.Hour % 12 == 0 ? 12 : d.Hour % 12),
            'm' => Number(d.Minute),
            's' => Number(d.Second),
            'a' => d.ToString("tt", culture) is { Length: > 0 } mark ? mark : d.Hour < 12 ? "AM" : "PM",
            _ => new string(c, run),
        };
    }
}
