using Relay.Core.Timecode;

namespace Relay.Core;

/// <summary>Which item a timecode falls in. A port of PCORundownNowMarker.swift.</summary>
public static class RundownMarker
{
    /// <summary>An item with no length lasts this long when it's the last one.</summary>
    private const int ShortestLast = 60;
    private const int Day = 24 * 3600;

    public readonly record struct Slot(string Item, int Start, int Length);

    /// <param name="fromServiceStart">Counts from the first service's first item, not from midnight.</param>
    /// <param name="offset">The timecode at that first item, in seconds.</param>
    public static string? At(int seconds, bool fromServiceStart, int offset, IReadOnlyList<RundownRow> rows, TimeZoneInfo zone)
    {
        var services = Services(rows, zone);
        if (!fromServiceStart) return services.Select(s => ItemAt(seconds, s)).FirstOrDefault(i => i is not null);
        return services.Count > 0 && seconds >= offset ? ItemAt(seconds - offset + services[0][0].Start, services[0]) : null;
    }

    /// <summary>Each service's items as they start, in seconds after midnight. The earliest service is first.</summary>
    private static List<List<Slot>> Services(IReadOnlyList<RundownRow> rows, TimeZoneInfo zone) => rows.Where(r => !r.IsHeader)
        .SelectMany(r => r.Starts.Select(s => (s.Key, Slot: new Slot(r.Id, (int)TimeZoneInfo.ConvertTime(s.Value, zone).TimeOfDay.TotalSeconds, r.Seconds))))
        .GroupBy(s => s.Key, s => s.Slot).Select(g => g.OrderBy(s => s.Start).ToList()).OrderBy(s => s[0].Start).ToList();

    /// <summary>The last one that has started, until the latest end. Null before the first and after the service.</summary>
    public static string? ItemAt(int second, IReadOnlyList<Slot> slots) =>
        slots.Count == 0 || second < slots[0].Start || second >= Math.Max(slots.Max(s => s.Start + s.Length), slots[^1].Start + ShortestLast) ? null : slots.Last(s => s.Start <= second).Item;

    /// <summary>Null while the timecode can't be trusted. Stopped timecode still says where it is.</summary>
    public static int? Seconds(TimecodeReading? reading)
    {
        if (reading is not { Frame: { } frame, Rate: { } rate } || !(reading.IsRunning || reading.Status == TimecodeStatus.Stopped)) return null;
        var t = TimecodeValue.At(frame, rate);
        return Seconds(t.Hours, t.Minutes, t.Seconds);
    }

    /// <summary>"01:00:00:00" as typed. The frames don't count. Null for anything else.</summary>
    public static int? Seconds(string text)
    {
        var parts = text.Trim().Split(':', ';', '.').Select(p => int.TryParse(p, System.Globalization.NumberStyles.None, null, out int n) ? n : -1).ToList();
        return parts is [>= 0 and < 24, >= 0 and < 60, >= 0 and < 60, >= 0] ? Seconds(parts[0], parts[1], parts[2]) : null;
    }

    private static int Seconds(int hours, int minutes, int seconds) => hours * 3600 + minutes * 60 + seconds;

    public static string Text(int seconds)
    {
        int s = Math.Clamp(seconds, 0, Day - 1);
        return $"{s / 3600:00}:{s / 60 % 60:00}:{s % 60:00}:00";
    }
}
