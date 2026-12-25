namespace Relay.Core.Gear;

/// <param name="Problem">What's wrong with what. One problem alerts once, and again only at a higher level.</param>
public sealed record WirelessAlert(string Problem, int Level, string Title, string Body)
{
    /// <summary>Everything that's wrong right now.</summary>
    public static IReadOnlyList<WirelessAlert> From(OverviewSettings settings, IReadOnlyList<OverviewChannel> channels, BatteryCheck? check)
    {
        var alerts = new List<WirelessAlert>();
        if (!settings.Alerts) return alerts;
        if (settings.AlertsLost)
            foreach (var lost in channels.Where(c => c.IsLost).GroupBy(c => c.Reading.DeviceId).OrderBy(g => g.Key, StringComparer.Ordinal))
                alerts.Add(new($"connection|{lost.Key}", 1, $"{lost.First().Reading.DeviceName} lost connection",
                    $"Relay can't reach this receiver. Its channels: {string.Join(", ", lost.OrderBy(c => c.Reading.Channel).Select(c => c.Name))}."));

        foreach (var c in channels.Where(c => !c.IsLost))
        {
            string place = $"{c.Reading.DeviceName}, channel {c.Reading.Channel}.";
            if (settings.AlertsBattery && c.Has(ChannelTrouble.BatteryCritical | ChannelTrouble.BatteryLow))
            {
                bool critical = c.Has(ChannelTrouble.BatteryCritical);
                string left = c.Reading.BatteryMinutes is { } minutes ? $" (about {WirelessOverview.Duration(minutes)} left)" : "";
                alerts.Add(new($"battery|{c.Id}", critical ? 2 : 1, $"{c.Name}: battery {(critical ? "critical" : "low")}", $"{c.Reading.Battery}%{left}. {place}"));
            }
            if (!settings.AlertsRf) continue;
            if (c.Has(ChannelTrouble.Encryption))
                alerts.Add(new($"encryption|{c.Id}", 1, $"{c.Name}: encryption mismatch", $"The receiver can't decode this transmitter, so there's no audio. Re-sync the transmitter. {place}"));
            if (c.Has(ChannelTrouble.Interference))
                alerts.Add(new($"interference|{c.Id}", 1, $"{c.Name}: interference", $"The receiver detects interference on {c.Reading.Frequency ?? "this frequency"}. {place}"));
            if (c.Has(ChannelTrouble.RfCritical))
                alerts.Add(new($"rf|{c.Id}", 1, $"{c.Name}: RF signal critical", $"Signal is down to {(c.Reading.RfBars == 1 ? "1 bar" : $"{c.Reading.RfBars} bars")}. {place}"));
        }

        if (settings.AlertsShort && check is not null)
            foreach (var row in check.Rows.Where(r => r.Verdict == BatteryVerdict.Short))
                // A later service is a new question.
                alerts.Add(new($"wontLast|{row.Id}|{check.EndsAt.ToUnixTimeSeconds()}", 1, $"{row.Name}: battery won't last",
                    $"Runs out about {WirelessOverview.Clock(row.RunsOut!.Value)}, before {(check.Service is { } name ? $"the {name} service" : "the service")} ends at {WirelessOverview.Clock(check.EndsAt)}. {row.Device}, channel {row.Channel}."));
        return alerts;
    }
}

/// <summary>
/// Hears what every Overview tile sees and passes on what's new, so a channel on two tiles alerts once. A problem has
/// to stay away for a while before it counts as over, and one that soon comes back stays quiet unless it's worse.
/// </summary>
public sealed class WirelessAlerts(Action<IReadOnlyList<WirelessAlert>, bool> deliver)
{
    private static readonly TimeSpan ClearAfter = TimeSpan.FromSeconds(30), Quiet = TimeSpan.FromMinutes(10);
    private readonly Dictionary<object, (IReadOnlyList<WirelessAlert> Alerts, bool Sound)> tiles = [];
    private readonly Dictionary<string, (DateTimeOffset Seen, int Level)> open = [];
    private readonly Dictionary<string, (DateTimeOffset At, int Level)> told = [];

    /// <summary>Null when a tile closes or turns its alerts off.</summary>
    public void Report(object tile, IReadOnlyList<WirelessAlert>? alerts, bool sound, DateTimeOffset now)
    {
        if (alerts is null)
        {
            if (!tiles.Remove(tile)) return;
        }
        else tiles[tile] = (alerts, sound);

        var fresh = new List<WirelessAlert>();
        var active = tiles.Values.SelectMany(t => t.Alerts).GroupBy(a => a.Problem).Select(g => g.MaxBy(a => a.Level)!).ToList();
        foreach (var alert in active)
        {
            int before = open.TryGetValue(alert.Problem, out var known) ? known.Level
                : told.TryGetValue(alert.Problem, out var last) && now - last.At < Quiet ? last.Level : 0;
            open[alert.Problem] = (now, Math.Max(before, alert.Level));
            if (alert.Level <= before) continue;
            told[alert.Problem] = (now, alert.Level);
            fresh.Add(alert);
        }
        foreach (string over in open.Where(o => now - o.Value.Seen >= ClearAfter).Select(o => o.Key).ToList()) open.Remove(over);
        foreach (string old in told.Where(t => now - t.Value.At >= Quiet && !open.ContainsKey(t.Key)).Select(t => t.Key).ToList()) told.Remove(old);
        if (fresh.Count > 0) deliver(fresh, tiles.Values.Any(t => t.Sound));
    }
}
