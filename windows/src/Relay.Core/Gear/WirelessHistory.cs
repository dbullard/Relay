using System.Globalization;

namespace Relay.Core.Gear;

/// <summary>One reading of a channel whose transmitter is on.</summary>
public sealed record WirelessSample(DateTimeOffset At, int? Battery, int? BatteryMinutes, int? RfBars);

public enum WirelessEventKind { TransmitterOn, TransmitterOff, ReceiverLost, ReceiverBack, Alert, CriticalAlert }

/// <param name="ChannelId">The channel it's about, when it's about one.</param>
public sealed record WirelessEvent(DateTimeOffset At, WirelessEventKind Kind, string Title, string Detail, string? ChannelId, string? ReceiverId)
{
    public string Label => Kind switch
    {
        WirelessEventKind.TransmitterOn => "Transmitter on",
        WirelessEventKind.TransmitterOff => "Transmitter off",
        WirelessEventKind.ReceiverLost => "Receiver lost",
        WirelessEventKind.ReceiverBack => "Receiver back",
        WirelessEventKind.Alert => "Alert",
        _ => "Critical alert",
    };
}

/// <summary>What a channel was last called, so the history still reads well once its receiver is gone.</summary>
public sealed record WirelessHistoryChannel(string Id, string ReceiverId, string ReceiverName, int Number, string Name);

/// <summary>
/// What happened on the wireless during the last hours: a battery and RF reading for each channel every half minute,
/// and a log of transmitters, receivers and alerts. It lasts as long as the app is open.
/// </summary>
public sealed class WirelessHistory
{
    public TimeSpan Interval { get; init; } = TimeSpan.FromSeconds(30);
    public TimeSpan Kept { get; init; } = TimeSpan.FromHours(12);
    public int MostEvents { get; init; } = 2000;

    private readonly Dictionary<string, WirelessHistoryChannel> channels = [];
    private readonly Dictionary<string, List<WirelessSample>> samples = [];
    private readonly List<WirelessEvent> events = [];
    private readonly Dictionary<string, bool> on = [], connected = [];
    private DateTimeOffset? cleaned;

    public IReadOnlyDictionary<string, WirelessHistoryChannel> Channels => channels;
    public IReadOnlyList<WirelessEvent> Events => events;
    public IReadOnlyList<WirelessSample> Samples(string channel) => samples.TryGetValue(channel, out var kept) ? kept : [];
    public bool IsEmpty => events.Count == 0 && samples.Count == 0;

    /// <summary>Goes up with every change, for a view that's open.</summary>
    public int Version { get; private set; }

    /// <summary>From the oldest entry to the newest.</summary>
    public (DateTimeOffset From, DateTimeOffset To)? Span
    {
        get
        {
            var times = samples.Values.SelectMany(s => new[] { s[0].At, s[^1].At }).ToList();
            if (events.Count > 0) times.AddRange([events[0].At, events[^1].At]);
            return times.Count == 0 ? null : (times.Min(), times.Max());
        }
    }

    /// <summary>Takes in how the channels are right now.</summary>
    public void Record(IReadOnlyList<WirelessReading> readings, DateTimeOffset now)
    {
        foreach (var receiver in readings.GroupBy(r => r.DeviceId))
        {
            string name = receiver.First().DeviceName;
            bool isConnected = receiver.Any(r => r.IsConnected), isKnown = connected.TryGetValue(receiver.Key, out bool was);
            // Only a receiver that has connected can be lost.
            if (!isKnown && !isConnected) continue;
            connected[receiver.Key] = isConnected;
            if (isKnown && was != isConnected)
                Add(isConnected ? new(now, WirelessEventKind.ReceiverBack, $"{name} back online", "Relay can reach this receiver again.", null, receiver.Key)
                    : new(now, WirelessEventKind.ReceiverLost, $"{name} lost connection", "Relay can't reach this receiver.", null, receiver.Key));
        }

        foreach (var r in readings)
        {
            var channel = new WirelessHistoryChannel(r.Id, r.DeviceId, r.DeviceName, r.Channel, r.Name ?? $"CH {r.Channel}");
            if (channels.GetValueOrDefault(r.Id) != channel)
            {
                channels[r.Id] = channel;
                Version++;
            }
            // A receiver that's offline says nothing about its transmitters.
            if (!r.IsConnected || r.IsOn is not { } isOn) continue;
            string place = $"{r.DeviceName}, channel {r.Channel}.";
            if (on.TryGetValue(r.Id, out bool wasOn) && wasOn != isOn)
                Add(new(now, isOn ? WirelessEventKind.TransmitterOn : WirelessEventKind.TransmitterOff, $"{channel.Name}: transmitter {(isOn ? "on" : "off")}", isOn ? Battery(r) + place : place, r.Id, r.DeviceId));
            on[r.Id] = isOn;

            if (!isOn || (r.Battery ?? r.BatteryMinutes ?? r.RfBars) is null) continue;
            if (!samples.TryGetValue(r.Id, out var kept)) samples[r.Id] = kept = [];
            if (kept.Count > 0 && now - kept[^1].At < Interval) continue;
            kept.Add(new(now, r.Battery, r.BatteryMinutes, r.RfBars));
            Version++;
        }

        if (now - cleaned < TimeSpan.FromMinutes(1)) return;
        cleaned = now;
        var oldest = now - Kept;
        int gone = events.RemoveAll(e => e.At < oldest);
        foreach (var (id, kept) in samples.ToList())
        {
            gone += kept.RemoveAll(s => s.At < oldest);
            if (kept.Count == 0) samples.Remove(id);
        }
        if (gone > 0) Version++;
    }

    /// <summary>Adds alerts as they're given.</summary>
    public void Record(IReadOnlyList<WirelessAlert> alerts, DateTimeOffset now)
    {
        foreach (var alert in alerts)
        {
            // Such as "battery|" and the channel, or "connection|" and the receiver.
            string[] about = alert.Problem.Split('|');
            string? subject = about.ElementAtOrDefault(1);
            bool isReceiver = about[0] == "connection";
            Add(new(now, alert.Level >= 2 ? WirelessEventKind.CriticalAlert : WirelessEventKind.Alert, alert.Title, alert.Body, isReceiver ? null : subject, isReceiver ? subject : null));
        }
    }

    private void Add(WirelessEvent e)
    {
        events.Add(e);
        if (events.Count > MostEvents) events.RemoveRange(0, events.Count - MostEvents);
        Version++;
    }

    private static string Battery(WirelessReading r)
    {
        var parts = new List<string>();
        if (r.Battery is { } percent) parts.Add($"Battery {percent}%");
        if (r.BatteryMinutes is { } minutes) parts.Add($"about {WirelessOverview.Duration(minutes)} left");
        return parts.Count == 0 ? "" : string.Join(", ", parts) + ". ";
    }

    /// <summary>The events that are about some channels or their receivers, oldest first.</summary>
    public IEnumerable<WirelessEvent> EventsOf(IReadOnlySet<string> ids)
    {
        var receivers = channels.Values.Where(c => ids.Contains(c.Id)).Select(c => c.ReceiverId).ToHashSet();
        return events.Where(e => e.ChannelId is { } channel ? ids.Contains(channel) : e.ReceiverId is null || receivers.Contains(e.ReceiverId));
    }

    /// <summary>Everything about some channels in one table, oldest first.</summary>
    public string Csv(IReadOnlySet<string> ids, Func<DateTimeOffset, string>? time = null)
    {
        time ??= at => at.ToLocalTime().ToString("yyyy-MM-dd'T'HH:mm:sszzz", CultureInfo.InvariantCulture);
        var rows = new List<(DateTimeOffset At, int Order, string Receiver, int Channel, string[] Fields)>();
        foreach (var e in EventsOf(ids))
        {
            var channel = e.ChannelId is { } id ? channels.GetValueOrDefault(id) : null;
            string receiver = channel?.ReceiverName ?? channels.Values.FirstOrDefault(c => c.ReceiverId == e.ReceiverId)?.ReceiverName ?? "";
            rows.Add((e.At, 0, receiver, channel?.Number ?? 0, [time(e.At), e.Label, receiver, $"{channel?.Number}", channel?.Name ?? "", "", "", "", $"{e.Title}. {e.Detail}"]));
        }
        foreach (var (id, kept) in samples)
            if (ids.Contains(id) && channels[id] is var c)
                rows.AddRange(kept.Select(s => (s.At, 1, c.ReceiverName, c.Number, new[] { time(s.At), "Reading", c.ReceiverName, $"{c.Number}", c.Name, $"{s.Battery}", $"{s.BatteryMinutes}", $"{s.RfBars}", "" })));

        var sorted = rows.OrderBy(r => r.At).ThenBy(r => r.Order).ThenBy(r => r.Receiver, StringComparer.Ordinal).ThenBy(r => r.Channel).Select(r => r.Fields);
        return string.Concat(sorted.Prepend(["Time", "Type", "Receiver", "Channel", "Name", "Battery %", "Battery minutes", "RF bars", "Details"]).Select(fields => string.Join(',', fields.Select(Field)) + "\n"));
    }

    internal static string Field(string value) => value.AsSpan().ContainsAny(",\"\r\n") ? $"\"{value.Replace("\"", "\"\"")}\"" : value;
}
