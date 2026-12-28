using System.Globalization;

namespace Relay.Core.Gear;

public enum HealthState
{
    Online, Connecting,
    /// <summary>Connected, but nothing heard for a while.</summary>
    Stale,
    Offline,
}

/// <summary>How one device or connection is doing.</summary>
/// <param name="Id">The same each time it's looked at.</param>
/// <param name="Kind">What it is, in words, such as "Shure Wireless".</param>
/// <param name="Detail">Why, when it isn't online.</param>
public sealed record ConnectionHealth(string Id, string Name, string Kind, HealthState State, string? Detail = null)
{
    public const string Shure = "Shure Wireless", Sennheiser = "Sennheiser Wireless", Klang = "KLANG", Resolume = "Resolume", Companion = "Companion", CompanionDevice = "Companion device";

    /// <summary>When it got into this state.</summary>
    public DateTimeOffset Since { get; init; }
    /// <summary>When it started connecting, while it still is, or was until it counted as offline.</summary>
    public DateTimeOffset? ConnectingSince { get; init; }

    public bool IsProblem => State is HealthState.Stale or HealthState.Offline;

    public static string Word(HealthState state) => state switch { HealthState.Online => "Online", HealthState.Connecting => "Connecting", HealthState.Stale => "Not heard from", _ => "Offline" };

    public string Line => string.Join(" · ", new[] { Kind, Word(State), Detail, $"since {Since.ToLocalTime().ToString("t", CultureInfo.CurrentCulture)}" }.Where(p => !string.IsNullOrEmpty(p)));

    /// <summary>Longer than the slowest receiver goes between Relay's requests.</summary>
    private static readonly TimeSpan wirelessQuiet = TimeSpan.FromSeconds(30), klangQuiet = TimeSpan.FromSeconds(10);

    public static ConnectionHealth Of(DeviceProfile device, ShureReceiver receiver, DateTimeOffset now) => new($"shure.{device.Id}", device.Name, Shure,
        receiver.IsConnected ? receiver.HeardAt is not { } at ? HealthState.Connecting : now - at > wirelessQuiet ? HealthState.Stale : HealthState.Online : receiver.Error is null ? HealthState.Connecting : HealthState.Offline,
        receiver.IsConnected ? null : receiver.Error);

    public static ConnectionHealth Of(DeviceProfile device, SennheiserReceiver receiver)
    {
        var state = receiver.IsConnected ? HealthState.Online : receiver.Error is not null ? HealthState.Offline : receiver.HeardAt is null ? HealthState.Connecting : HealthState.Stale;
        return new($"sennheiser.{device.Id}", device.Name, Sennheiser, state, state == HealthState.Online ? null : receiver.Error);
    }

    public static ConnectionHealth Of(DeviceProfile device, KlangPhase phase, string? error, DateTimeOffset? heardAt, DateTimeOffset now)
    {
        var (state, detail) = phase switch
        {
            KlangPhase.Connecting => (HealthState.Connecting, null),
            KlangPhase.Online => heardAt is { } at && now - at > klangQuiet ? (HealthState.Stale, Ago(now - at)) : (HealthState.Online, null),
            KlangPhase.NotAnswering => (HealthState.Offline, "Not answering"),
            KlangPhase.VersionRefused => (HealthState.Offline, "Runs a KLANG version Relay doesn’t support"),
            _ => (HealthState.Offline, error),
        };
        return new($"klang.{device.Id}", device.Name, Klang, state, detail);
    }

    private static string Ago(TimeSpan time) => $"Last heard {(int)time.TotalSeconds} s ago";

    /// <summary>One for each Resolume that something follows. When two tiles follow one at different speeds, the one that heard from it last counts.</summary>
    public static IEnumerable<ConnectionHealth> Of(IEnumerable<ResolumeMonitor> monitors, IReadOnlyList<ResolumeProfile> profiles, DateTimeOffset now) =>
        from same in monitors.GroupBy(m => m.Endpoint)
        let monitor = same.MaxBy(m => m.SucceededAt ?? DateTimeOffset.MinValue)!
        let profile = profiles.FirstOrDefault(p => p.Endpoint == same.Key && p.IsEnabled) ?? profiles.FirstOrDefault(p => p.Endpoint == same.Key)
        let state = monitor.Health switch { GearHealth.Live => HealthState.Online, GearHealth.Connecting => HealthState.Connecting, GearHealth.Stale => HealthState.Stale, _ => HealthState.Offline }
        select new ConnectionHealth($"resolume.{profile?.Id ?? same.Key.ToString()}", profile?.Name is { Length: > 0 } name ? name : "Resolume", Resolume, state,
            state == HealthState.Offline ? monitor.Error : state == HealthState.Stale && monitor.SucceededAt is { } at ? Ago(now - at) : null);

    /// <summary>
    /// Companion itself, then each device it controls. While Companion isn't answering nothing is known about its
    /// devices, so that's one problem rather than one for each.
    /// </summary>
    public static IEnumerable<ConnectionHealth> Of(CompanionProfile profile, CompanionReader reader)
    {
        if (!profile.IsEnabled || reader.IsConnected is not { } connected) return [];
        string id = $"companion.{profile.Id}";
        if (!connected) return [new(id, profile.ShownName, Companion, HealthState.Offline, reader.Error)];
        var ignored = profile.IgnoredDevices;
        return (reader.Devices ?? []).Where(d => !ignored.Contains(d.Id)).Select(d => Of(d) is var (state, detail) ? new ConnectionHealth($"{id}.{d.Id}", d.Label, CompanionDevice, state, detail) : null)
            .OfType<ConnectionHealth>().Prepend(new(id, profile.ShownName, Companion, HealthState.Online));
    }

    /// <summary>
    /// Null when the device is switched off in Companion or has no status. It goes by the status itself, because
    /// Companion's categories don't say whether a device works: "Connecting" is an error there, and
    /// "Authentication Failure" only a warning.
    /// </summary>
    public static (HealthState State, string? Detail)? Of(CompanionDevice device)
    {
        if (!device.IsEnabled || device.Category is null) return null;
        string? message = device.Message?.Trim() is { Length: > 0 } said ? said : null, level = device.Level is { Length: > 0 } l ? l : null;
        if (device.Category == "good") return (HealthState.Online, null);
        // Some modules say "Disconnected" here, with "Connecting" as the message.
        if (string.Equals(message, "connecting", StringComparison.OrdinalIgnoreCase)) return (HealthState.Connecting, null);
        return level?.ToLowerInvariant() switch
        {
            "connecting" or "initializing" => (HealthState.Connecting, message), "warning" => (HealthState.Online, message ?? "Warning"), _ => (HealthState.Offline, message ?? level),
        };
    }
}

/// <summary>An automation that couldn't send.</summary>
/// <param name="Source">What failed, such as "Console action".</param>
public sealed record FailedSend(DateTimeOffset At, string Source, string Message, string NodeId);

/// <summary>
/// How each live connection is doing, and the last automation sends that failed, so a drop shows even when the
/// tile or the board that would show it isn't on screen. It's told what's connected, and never connects itself.
/// </summary>
public sealed class HealthCenter
{
    public const int MostFailures = 50;
    /// <summary>One that's still connecting after this long counts as offline.</summary>
    private static readonly TimeSpan grace = TimeSpan.FromSeconds(30);

    public IReadOnlyList<ConnectionHealth> All { get; private set; } = [];

    /// <summary>The newest first. Kept until cleared, so one overnight is still there in the morning.</summary>
    public IReadOnlyList<FailedSend> Failures { get; private set; } = [];

    /// <summary>What isn't online, the worst first.</summary>
    public IReadOnlyList<ConnectionHealth> Problems => [.. All.Where(e => e.IsProblem).OrderByDescending(e => e.State).ThenBy(e => e.Name, StringComparer.CurrentCultureIgnoreCase)];

    public event Action? Changed;

    public void Update(IEnumerable<ConnectionHealth> found, DateTimeOffset now)
    {
        var before = All.DistinctBy(e => e.Id).ToDictionary(e => e.Id);
        List<ConnectionHealth> next = [.. found.Select(e => Settled(e, before.GetValueOrDefault(e.Id), now)).OrderBy(e => e.Name, StringComparer.CurrentCultureIgnoreCase)];
        if (next.SequenceEqual(All)) return;
        All = next;
        Changed?.Invoke();
    }

    private static ConnectionHealth Settled(ConnectionHealth e, ConnectionHealth? old, DateTimeOffset now)
    {
        if (e.State == HealthState.Connecting)
        {
            e = e with { ConnectingSince = old?.ConnectingSince ?? now };
            if (now - e.ConnectingSince >= grace) e = e with { State = HealthState.Offline, Detail = e.Detail ?? "Still connecting" };
        }
        return e with { Since = old?.State == e.State ? old.Since : now };
    }

    public void Record(FailedSend failure)
    {
        Failures = [failure, .. Failures.Take(MostFailures - 1)];
        Changed?.Invoke();
    }

    public void ClearFailures()
    {
        if (Failures.Count == 0) return;
        Failures = [];
        Changed?.Invoke();
    }

    /// <summary>Null when there's nothing to say.</summary>
    public string? Summary => string.Join(" · ", new[] { Problems.Count is > 0 and var p ? $"{p} offline" : null, Failures.Count is > 0 and var f ? $"{f} failed" : null }.OfType<string>()) is { Length: > 0 } text ? text : null;
}
