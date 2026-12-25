using System.Globalization;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>What a Shure Overview tile was set to, with Relay for Mac's usual values.</summary>
public sealed class OverviewSettings(JsonObject json)
{
    public const string Custom = "__custom__";

    public JsonObject Json { get; } = json;

    public bool AllDevices => Json.Str("deviceScope") != "selectedDevices";
    public IReadOnlyList<string> DeviceIds => [.. (Json.Arr("selectedDeviceIDs") ?? []).Select(n => (n as JsonValue)?.TryGetValue(out string? id) == true ? id : null).OfType<string>()];
    public bool IncludesSennheiser => Json.Bool("includeSennheiser") ?? false;
    public string Tab => Json.Str("defaultTab") ?? "auto";
    public int LowBattery => Json.Int("lowBatteryWarningPercent") ?? 30;
    public int CriticalBattery => Json.Int("criticalBatteryPercent") ?? 15;
    public int LowRf => Json.Int("lowRFWarningThreshold") ?? 2;
    public int CriticalRf => Json.Int("criticalRFThreshold") ?? 1;
    public double StaleAfter => Json.Num("staleTelemetryTimeoutSeconds") ?? 8;
    public bool HidesOffline => Json.Bool("hideOfflineChannels") ?? false;
    public bool ShowsFrequency => Json.Bool("showFrequency") ?? true;
    public bool ShowsDevice => Json.Bool("showDeviceName") ?? true;
    public bool ShowsChips => Json.Bool("showSummaryStatusChips") ?? true;
    public bool ShowsPill => Json.Bool("showChannelStatusPill") ?? true;
    public bool ShowsUpdated => Json.Bool("showLastUpdatedTimestamp") ?? false;

    /// <summary>0 is off, 1 a light and 2 a meter. Old dashboards only had a switch.</summary>
    public int Audio => Json.Int("audioActivityMode") is { } mode ? Math.Clamp(mode, 0, 2) : Json.Bool("showAudioMeter") == false ? 0 : 1;
    public string Sort => Json.Str("sortOrder") ?? "severity";
    public string CardSize => Json.Str("cardSize") ?? "medium";
    public bool Cards => Json.Str("displayStyle") == "cards";

    public bool Alerts => Json.Bool("alertsEnabled") ?? false;
    public bool AlertSound => Json.Bool("alertSoundEnabled") ?? true;
    public bool AlertsBattery => Json.Bool("alertOnBattery") ?? true;
    public bool AlertsRf => Json.Bool("alertOnRF") ?? true;
    public bool AlertsLost => Json.Bool("alertOnConnectionLost") ?? true;
    public bool AlertsShort => Json.Bool("alertOnServiceShortfall") ?? true;

    public string ServiceSource => Json.Str("serviceCheckSource") is "fixedTime" or "off" ? Json.Str("serviceCheckSource")! : "planningCenter";
    public int ServiceEnd => Math.Clamp(Json.Int("serviceEndMinutesAfterMidnight") ?? 720, 0, 1439);
    public int Reserve => Math.Max(0, Json.Int("batteryReserveMinutes") ?? 15);
    public bool ChecksFrequencies => Json.Bool("frequencyCheckEnabled") ?? true;
    public int Spacing => Json.Int("minimumChannelSpacingKHz") ?? 350;
    public int Margin => Json.Int("intermodMarginKHz") ?? 100;

    public IReadOnlyList<ChargerProfile> Chargers => [.. (Json.Arr("chargers") ?? []).OfType<JsonObject>().Select(c => new ChargerProfile(c))];

    /// <summary>The receivers this tile covers, in the order they're listed in Settings.</summary>
    public IReadOnlyList<DeviceProfile> Devices(IEnumerable<DeviceProfile> all)
    {
        var picked = DeviceIds;
        return [.. all.Where(d => (d.Kind == DeviceProfile.Shure || IncludesSennheiser && d.Kind == DeviceProfile.Sennheiser) && d.Model?.OnNetwork != false
            && (AllDevices || picked.Any(id => Relay.Core.Json.SameId(id, d.Id))))];
    }

    public static string NameKey(string device, int channel) => $"device:{device.Trim().ToLowerInvariant()}:channel:{channel}";

    /// <summary>The person or name given to a channel in place of the receiver's own.</summary>
    public string? GivenName(string device, int channel, string id)
    {
        string key = NameKey(device, channel);
        string? Look(string list) => Json.Obj(list) is { } names ? names.Str(key) ?? names.Str(id) : null;
        string? given = Look("channelPersonAssignments") is var person && person == Custom ? Look("customChannelNames") : person;
        return string.IsNullOrWhiteSpace(given) ? null : given;
    }
}

/// <summary>What a receiver says about one channel now.</summary>
public sealed record WirelessReading(string Id, string DeviceId, string DeviceName, int DeviceOrder, int Channel, bool IsIem)
{
    public string? Name { get; init; }
    public string? Frequency { get; init; }
    public int? Battery { get; init; }
    public int? BatteryMinutes { get; init; }
    public int? RfBars { get; init; }

    /// <summary>Whether its transmitter is on, or null while that isn't known.</summary>
    public bool? IsOn { get; init; }
    public bool IsConnected { get; init; }
    public bool WasConnected { get; init; }
    public bool IsStarting { get; init; }
    public bool Interference { get; init; }
    public bool EncryptionMismatch { get; init; }
    public DateTimeOffset? HeardAt { get; init; }
}

[Flags]
public enum ChannelTrouble { None = 0, Offline = 1, Stale = 2, BatteryCritical = 4, BatteryLow = 8, RfCritical = 16, RfLow = 32, Encryption = 64, Interference = 128 }

/// <summary>One channel as the tile shows it.</summary>
public sealed record OverviewChannel(WirelessReading Reading, string Name, string? GivenName, bool IsSyncing, ChannelTrouble Trouble)
{
    private const ChannelTrouble Red = ChannelTrouble.BatteryCritical | ChannelTrouble.RfCritical | ChannelTrouble.Encryption, Yellow = ChannelTrouble.BatteryLow | ChannelTrouble.RfLow | ChannelTrouble.Interference;

    public string Id => Reading.Id;
    public bool IsOffline => !Reading.IsConnected;

    /// <summary>It was connected earlier in this Live session, unlike a receiver nobody turned on.</summary>
    public bool IsLost => IsOffline && Reading.WasConnected;
    public bool IsOff => Reading.IsOn == false;
    public bool Has(ChannelTrouble trouble) => (Trouble & trouble) != 0;
    public bool IsStale => Has(ChannelTrouble.Stale);
    public bool HasCritical => Has(Red);
    public bool HasWarning => Has(Yellow);
    public bool CountsCritical => IsLost || !IsOffline && !IsOff && HasCritical;
    public bool CountsWarning => !CountsCritical && !IsOffline && !IsOff && Trouble != ChannelTrouble.None;

    public string Troubles => string.Join(", ", new[]
    {
        (ChannelTrouble.Offline, "Offline"), (ChannelTrouble.Stale, "Stale"), (ChannelTrouble.BatteryCritical, "Battery critical"), (ChannelTrouble.BatteryLow, "Battery low"),
        (ChannelTrouble.RfCritical, "RF critical"), (ChannelTrouble.RfLow, "RF low"), (ChannelTrouble.Encryption, "Encryption mismatch"), (ChannelTrouble.Interference, "Interference"),
    }.Where(t => Has(t.Item1)).Select(t => t.Item2));

    /// <summary>The word on its pill in Live Mode.</summary>
    public string Status => IsLost ? "Reconnecting" : IsOffline ? "Offline" : IsOff ? "Off" : IsSyncing ? "Syncing" : IsStale ? "Stale"
        : HasCritical ? "Critical" : HasWarning ? "Warning" : Reading.IsOn == true ? "On" : "Live";

    /// <summary>Problems first, then what's working, and what's switched off last.</summary>
    public int Rank => IsOff || IsOffline && !IsLost ? 4 : CountsCritical ? 0 : CountsWarning && !IsStale ? 1 : IsStale ? 2 : 3;
}

/// <summary>Judges every channel by the tile's warning levels, and keeps count of how long a weak signal has lasted.</summary>
public sealed class WirelessOverview
{
    // Switching a mic off drops its signal at once, while the receiver takes this long to say that it's off.
    private static readonly TimeSpan RfFor = TimeSpan.FromSeconds(12);
    private static readonly StringComparer Natural = StringComparer.Create(CultureInfo.CurrentCulture, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering);
    private readonly Dictionary<(string, bool), DateTimeOffset> since = [];

    /// <summary>Every channel, sorted. The tile leaves out offline ones itself, since alerts still need them.</summary>
    public IReadOnlyList<OverviewChannel> Judge(OverviewSettings settings, IReadOnlyList<WirelessReading> readings, DateTimeOffset now)
    {
        var known = readings.Select(r => r.Id).ToHashSet();
        foreach (var old in since.Keys.Where(k => !known.Contains(k.Item1)).ToList()) since.Remove(old);
        return Sort(readings.Select(r => Judge(settings, r, now)), settings.Sort);
    }

    private bool Lasts(string id, bool critical, bool weak, DateTimeOffset now)
    {
        if (!weak)
        {
            since.Remove((id, critical));
            return false;
        }
        if (!since.TryGetValue((id, critical), out var start)) since[(id, critical)] = start = now;
        return now - start >= RfFor;
    }

    private OverviewChannel Judge(OverviewSettings s, WirelessReading r, DateTimeOffset now)
    {
        bool off = r.IsOn == false, offline = !r.IsConnected, lost = offline && r.WasConnected;
        bool heard = r.Battery is not null || r.RfBars is not null || r.IsOn is not null || r.HeardAt is not null;
        bool starting = r.IsStarting || !offline && !off && !heard;
        var trouble = ChannelTrouble.None;
        if (offline) trouble |= ChannelTrouble.Offline;
        if (!off && !r.IsStarting && (!offline || lost) && !(r.HeardAt is { } at && (now - at).TotalSeconds <= s.StaleAfter)) trouble |= ChannelTrouble.Stale;

        bool on = r.IsOn == true && !offline, judged = on && !starting;
        if (judged && r.Battery <= s.CriticalBattery) trouble |= ChannelTrouble.BatteryCritical;
        else if (judged && r.Battery <= s.LowBattery) trouble |= ChannelTrouble.BatteryLow;
        bool critical = Lasts(r.Id, true, judged && r.RfBars <= s.CriticalRf, now), low = Lasts(r.Id, false, judged && r.RfBars <= s.LowRf, now);
        if (critical) trouble |= ChannelTrouble.RfCritical;
        else if (low) trouble |= ChannelTrouble.RfLow;
        if (on && r.EncryptionMismatch) trouble |= ChannelTrouble.Encryption;
        if (on && r.Interference) trouble |= ChannelTrouble.Interference;

        string? given = s.GivenName(r.DeviceName, r.Channel, r.Id);
        return new(r, given ?? r.Name ?? $"CH {r.Channel}", given, starting && !offline && !off, trouble);
    }

    private static List<OverviewChannel> Sort(IEnumerable<OverviewChannel> channels, string order)
    {
        var sorted = order switch
        {
            "deviceChannel" => channels.OrderBy(c => 0),
            "name" => channels.OrderBy(c => c.Name.Trim(), Natural),
            "battery" => channels.OrderBy(c => c.Rank).ThenBy(c => c.Reading.Battery ?? int.MaxValue),
            "rf" => channels.OrderBy(c => c.Rank).ThenBy(c => c.Reading.RfBars ?? int.MaxValue),
            _ => channels.OrderBy(c => c.Rank).ThenBy(c => c.Name.Trim(), Natural),
        };
        return [.. sorted.ThenBy(c => c.Reading.DeviceOrder).ThenBy(c => c.Reading.Channel)];
    }

    /// <summary>"2:05", or "45 min" under an hour.</summary>
    public static string Duration(int minutes) => minutes >= 60 ? $"{minutes / 60}:{minutes % 60:00}" : $"{minutes} min";

    public static string Clock(DateTimeOffset date) => date.ToLocalTime().ToString("t", CultureInfo.CurrentCulture);

    /// <summary>Lit segments out of nine. A tenth is for clipping.</summary>
    public static int Segments(double level, bool iem) => level <= 0 ? 0 : (int)Math.Round(9 * (iem
        ? Math.Clamp(level / 20, 0, 1) : Math.Clamp((level / 20 - 0.5) / 0.5, 0, 1)), MidpointRounding.AwayFromZero);
}

// Will every battery last the service?

public enum BatteryVerdict { Short, ReceiverOffline, AssignedButOff, NoEstimateLow, Waiting, NoEstimate, Lasts }

public sealed record BatteryRow(string Id, string Name, string Device, int Channel, BatteryVerdict Verdict, DateTimeOffset? RunsOut = null, int ShortBy = 0, int? Percent = null)
{
    public bool IsProblem => Verdict is BatteryVerdict.Short or BatteryVerdict.ReceiverOffline or BatteryVerdict.AssignedButOff or BatteryVerdict.NoEstimateLow;

    public string Words => Verdict switch
    {
        BatteryVerdict.Lasts => $"Lasts · runs out about {WirelessOverview.Clock(RunsOut!.Value)}",
        BatteryVerdict.Short => $"Runs out about {WirelessOverview.Clock(RunsOut!.Value)} · needs {ShortBy} min more",
        BatteryVerdict.AssignedButOff => "Assigned, transmitter off",
        BatteryVerdict.ReceiverOffline => "Receiver offline",
        BatteryVerdict.Waiting => "Waiting for data",
        _ => $"{(Percent is { } p ? $"Battery {p}%" : "Battery on")} · no time estimate",
    };
}

/// <param name="Service">The service's name in Planning Center, or null for a set time.</param>
public sealed record BatteryCheck(DateTimeOffset EndsAt, string? Service, int Reserve, IReadOnlyList<BatteryRow> Rows)
{
    /// <summary>The service under way, or the next one that starts within 12 hours.</summary>
    public static (DateTimeOffset EndsAt, string? Service)? Target(OverviewSettings settings, JsonArray? windows, DateTimeOffset now)
    {
        if (settings.ServiceSource == "off") return null;
        if (settings.ServiceSource == "fixedTime")
        {
            var end = new DateTimeOffset(now.ToLocalTime().Date.AddMinutes(settings.ServiceEnd));
            return end > now ? (end, null) : null;
        }
        return (windows ?? []).OfType<JsonObject>().Select(w => (Start: PcoText.FromSaved(w.Num("startsAt")), End: PcoText.FromSaved(w.Num("endsAt")), Label: w.Str("label")))
            .Where(w => w.End > now && w.Start <= now.AddHours(12)).OrderBy(w => w.End).Select(w => ((DateTimeOffset, string?)?)(w.End!.Value, w.Label ?? "")).FirstOrDefault();
    }

    public static BatteryCheck From(OverviewSettings settings, (DateTimeOffset EndsAt, string? Service) target, IEnumerable<OverviewChannel> channels, DateTimeOffset now)
    {
        var needed = target.EndsAt.AddMinutes(settings.Reserve);
        var rows = new List<BatteryRow>();
        // In-ear packs don't report their batteries, and a channel that's off with nobody on it is a spare.
        foreach (var c in channels.Where(c => !c.Reading.IsIem && (c.IsLost || !c.IsOffline) && !(c.IsOff && c.GivenName is null)))
        {
            var row = new BatteryRow(c.Id, c.Name, c.Reading.DeviceName, c.Reading.Channel, BatteryVerdict.Waiting);
            rows.Add(c.IsLost ? row with { Verdict = BatteryVerdict.ReceiverOffline }
                : c.IsOff ? row with { Verdict = BatteryVerdict.AssignedButOff }
                : c.IsSyncing ? row
                : c.Reading.BatteryMinutes is { } left ? Compare(row, left)
                : c.Reading.Battery is { } percent ? row with { Verdict = percent <= settings.LowBattery ? BatteryVerdict.NoEstimateLow : BatteryVerdict.NoEstimate, Percent = percent }
                : c.Reading.IsOn == true ? row with { Verdict = BatteryVerdict.NoEstimate } : row);
        }
        return new(target.EndsAt, target.Service, settings.Reserve, [.. rows.OrderBy(r => r.Verdict).ThenByDescending(r => r.ShortBy).ThenBy(r => r.Name, StringComparer.CurrentCultureIgnoreCase)]);

        BatteryRow Compare(BatteryRow row, int left)
        {
            // Whole minutes, so the check changes no more often than the clock does.
            var end = now.AddMinutes(left);
            end = end.AddTicks(-(end.Ticks % TimeSpan.TicksPerMinute));
            return end >= needed ? row with { Verdict = BatteryVerdict.Lasts, RunsOut = end }
                : row with { Verdict = BatteryVerdict.Short, RunsOut = end, ShortBy = Math.Max(1, (int)Math.Ceiling((needed - end).TotalMinutes)) };
        }
    }

    public string Summary
    {
        get
        {
            int problems = Rows.Count(r => r.IsProblem);
            return Rows.Count == 0 ? "No mics on" : problems > 0 ? $"{problems} to check" : Rows.All(r => r.Verdict == BatteryVerdict.Waiting) ? "Checking batteries" : $"Lasts to {WirelessOverview.Clock(EndsAt)}";
        }
    }
}

// Which frequencies get in each other's way?

public sealed record FrequencyChannel(string Id, string Name, int KHz);

/// <summary>Two channels set too close, or two transmitters that together make a signal where a third one is.</summary>
public sealed record FrequencyConflict(FrequencyChannel Victim, FrequencyChannel First, FrequencyChannel? Second, int KHz)
{
    public bool IsIntermod => Second is not null;
    public string Title => IsIntermod ? $"{Victim.Name} is hit by intermod" : $"{First.Name} and {Victim.Name} are {KHz} kHz apart";
    public string Detail => Second is { } second
        ? $"2 × {First.Name} ({Megahertz(First.KHz)}) − {second.Name} ({Megahertz(second.KHz)}) = {Megahertz(KHz)}, next to {Victim.Name} at {Megahertz(Victim.KHz)}."
        : $"{First.Name} {Megahertz(First.KHz)}, {Victim.Name} {Megahertz(Victim.KHz)}.";

    private static string Megahertz(int kHz) => string.Create(CultureInfo.InvariantCulture, $"{kHz / 1000.0:0.000} MHz");

    /// <summary>Reads "554.125 MHz".</summary>
    public static int? KHzFrom(string? label) =>
        double.TryParse(label?.Split(' ')[0], CultureInfo.InvariantCulture, out double value) && value > 0 ? (int)Math.Round(value >= 10_000 ? value : value * 1000) : null;

    public static IReadOnlyList<FrequencyConflict> Find(IEnumerable<FrequencyChannel> channels, int spacing, int margin)
    {
        var sorted = channels.OrderBy(c => c.KHz).ThenBy(c => c.Id, StringComparer.Ordinal).ToList();
        var found = new List<FrequencyConflict>();
        for (int i = 0; i < sorted.Count; i++)
            for (int j = i + 1; j < sorted.Count && sorted[j].KHz - sorted[i].KHz < spacing; j++)
                found.Add(new(sorted[j], sorted[i], null, sorted[j].KHz - sorted[i].KHz));
        foreach (var a in sorted)
            foreach (var b in sorted.Where(b => b != a))
            {
                int product = 2 * a.KHz - b.KHz;
                found.AddRange(sorted.Where(c => c != a && c != b && Math.Abs(c.KHz - product) <= margin).Select(c => new FrequencyConflict(c, a, b, product)));
            }
        return found;
    }
}
