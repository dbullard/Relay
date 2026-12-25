using System.Text.Json.Nodes;
using Relay.Core.Timecode;

namespace Relay.Core.Gear;

/// <summary>When a Timecode trigger fires.</summary>
public static class TimecodeTrigger
{
    /// <summary>A move further than this between two looks is a jump, not playback passing the cue.</summary>
    private const double LongestStep = 2;

    public static readonly (string Value, string Name)[] Events = [("atTimecode", "Reaches a timecode"), ("started", "Timecode starts"), ("stopped", "Timecode stops")];

    /// <summary>Hours, minutes, seconds and frames, or null.</summary>
    public static TimecodeValue? Parse(string? text)
    {
        var parts = (text ?? "").Trim().Split(':', ';', '.');
        if (parts.Length != 4) return null;
        var n = new int[4];
        for (int i = 0; i < 4; i++)
            if (parts[i].Length is 0 or > 2 || !int.TryParse(parts[i], System.Globalization.NumberStyles.None, null, out n[i])) return null;
        return n[0] < 24 && n[1] < 60 && n[2] < 60 && n[3] < 60 ? new(n[0], n[1], n[2], n[3]) : null;
    }

    public static bool Fires(JsonObject settings, TimecodeReading? before, TimecodeReading now)
    {
        bool ran = before?.Status == TimecodeStatus.Locked, runs = now.Status == TimecodeStatus.Locked;
        switch (settings.Str("event"))
        {
            // Without a look before this one, Relay or the trigger only just started. The timecode didn't.
            case "started": return before is not null && !ran && runs;
            case "stopped": return ran && !runs;
        }
        if (!runs || now is not { Rate: { } rate, Frame: { } at } || before?.Frame is not { } from || before.Rate is { } old && old != rate || Parse(settings.Str("timecode")) is not { } cue) return false;
        int target = cue.Number(rate);
        double step = (at - from) / rate.Speed;
        if (step is < 0 or > LongestStep) return false;
        // Running past it, or starting to run from it: parked on the cue, then Play.
        return target <= at && (ran ? from < target : from <= target);
    }
}

/// <summary>What changed in ProPresenter between two looks, as the State trigger counts it.</summary>
public static class ProPresenterChanges
{
    public static readonly (string Value, string Name)[] Events =
        [("slideChanged", "Slide Changed"), ("presentationChanged", "Presentation Changed"), ("messageChanged", "Message Changed"), ("timerChanged", "Timer Changed")];

    public static ProPresenterFeed Feed(string? kind) => kind switch { "messageChanged" => ProPresenterFeed.Audience, "timerChanged" => ProPresenterFeed.Timers, _ => ProPresenterFeed.Slides };

    /// <summary>The name of each thing that changed, which the filter is compared with, and a number to pass on.</summary>
    public static IEnumerable<(string? Name, double? Number)> Between(ProPresenterState before, ProPresenterState now, string? kind)
    {
        switch (kind)
        {
            case "presentationChanged":
                if (before.Presentation != now.Presentation) yield return (now.Presentation, null);
                break;
            case "messageChanged":
                if ((before.MessageName, before.Message) != (now.MessageName, now.Message)) yield return (now.MessageName, null);
                break;
            case "timerChanged":
                var (old, current) = (States(before), States(now));
                foreach (string name in old.Keys.Union(current.Keys).Order(StringComparer.Ordinal))
                    if (old.GetValueOrDefault(name) != current.GetValueOrDefault(name))
                        yield return (name, double.TryParse(now.Timers.FirstOrDefault(t => (t.Name ?? t.Id) == name)?.Time, System.Globalization.CultureInfo.InvariantCulture, out double left) ? left : null);
                break;
            default:
                if ((before.Slide, Id(before)) != (now.Slide, Id(now))) yield return (now.GroupOf(now.Slide)?.Name, now.Slide);
                break;
        }

        // Running, stopped and so on. The time itself changes every second.
        static Dictionary<string, string> States(ProPresenterState state)
        {
            var states = new Dictionary<string, string>();
            foreach (var timer in state.Timers) states[timer.Name ?? timer.Id] = timer.State ?? "";
            return states;
        }
        static string? Id(ProPresenterState state) => state.GroupOf(state.Slide) is { } group ? group.Ids[state.Slide!.Value - group.First] : null;
    }

    public static bool Passes(string? filter, string? name) => filter?.Trim() is not { Length: > 0 } wanted || string.Equals(name, wanted, StringComparison.OrdinalIgnoreCase);
}

/// <summary>One channel as a wireless trigger sees it.</summary>
/// <param name="Rf">0 to 5 bars on Shure, 0 to 1 on Sennheiser.</param>
/// <param name="IsOn">Known to be on, not just not known to be off.</param>
public sealed record TriggerReading(int Channel, string Name, double? Battery = null, double? Rf = null, double? Audio = null, bool IsClipping = false, bool IsOn = false, bool Interference = false, bool Encryption = false);

/// <param name="DropSeconds">How long it must be gone before that's a drop.</param>
public sealed record WirelessReceiver(string Name, bool IsConnected, IReadOnlyList<TriggerReading> Channels, double DropSeconds = 5);

/// <summary>A Shure or Sennheiser trigger's settings.</summary>
/// <param name="Channel">Null when none is chosen, or for any channel.</param>
public sealed record WirelessTrigger(bool IsShure, string? DeviceId, int? Channel, bool AnyChannel, string Kind, double Threshold, double Cooldown)
{
    public static readonly (string Value, string Name)[] ShureKinds =
    [
        ("batteryBelow", "Battery below"), ("rfBelow", "RF below"), ("audioClip", "Audio clip"), ("disconnected", "Disconnected"),
        ("interference", "Interference (Preview)"), ("encryptionWarning", "Encryption mismatch (Preview)"), ("reconnected", "Reconnected"),
    ];
    public static readonly (string Value, string Name)[] SennheiserKinds = [.. ShureKinds.Where(k => k.Value is not ("interference" or "encryptionWarning"))];

    public static JsonObject Create() => new() { ["id"] = Json.NewId(), ["triggerKind"] = "batteryBelow", ["threshold"] = 25.0, ["cooldownSeconds"] = 60.0 };

    public static WirelessTrigger From(JsonObject s, bool isShure)
    {
        // Kinds an older Relay doesn't know are saved as a battery trigger that never fires, with the real one beside it.
        string? newer = s.Str("warningKind");
        string kind = newer is "interference" or "encryptionWarning" or "reconnected" ? newer : s.Str("triggerKind") ?? "batteryBelow";
        double threshold = s.Num("threshold") ?? Usual(kind, isShure);
        // One left over from another kind can be off the scale, which would make it fire always or never.
        if (kind == "rfBelow" && (threshold < 0 || threshold > (isShure ? 5 : 1)) || kind == "audioClip" && threshold is < 0 or > 1) threshold = Usual(kind, isShure);
        return new(isShure, s.Str("deviceID"), s.Int("channelIndex"), s.Bool("anyChannel") ?? false, kind, threshold, s.Num("cooldownSeconds") ?? 60);
    }

    public static double Usual(string kind, bool isShure) => kind switch { "batteryBelow" => 25, "rfBelow" => isShure ? 2 : 0.3, "audioClip" => 0.95, _ => 0 };

    /// <summary>Each kind has its own scale, so another kind starts from its usual threshold.</summary>
    public static void SetKind(JsonObject s, string kind, bool isShure)
    {
        bool isNewer = kind is "interference" or "encryptionWarning" or "reconnected";
        (s["triggerKind"], s["threshold"]) = (isNewer ? "batteryBelow" : kind, isNewer ? -1.0 : Usual(kind, isShure));
        if (isNewer) s["warningKind"] = kind;
        else s.Remove("warningKind");
    }

    /// <summary>About the receiver itself, so the channel doesn't matter.</summary>
    public bool WatchesReceiver => Kind is "disconnected" or "reconnected";
    public bool FiresOnce => WatchesReceiver || Kind is "interference" or "encryptionWarning";
    public bool IsReady => DeviceId is not null && (AnyChannel || Channel is not null || WatchesReceiver);

    public bool Holds(TriggerReading c) => Kind switch
    {
        "batteryBelow" => c.Battery < Threshold, "rfBelow" => c.Rf < Threshold, "audioClip" => IsShure ? c.IsClipping : c.Audio >= Threshold,
        "interference" => IsShure && c.Interference, "encryptionWarning" => IsShure && c.Encryption, _ => false,
    };

    public string Describe(TriggerReading c) => $"{c.Name}, {Kind switch
    {
        "batteryBelow" => $"{(int)(c.Battery ?? 0)}%", "rfBelow" => IsShure ? $"RF {(int)(c.Rf ?? 0)} of 5" : $"RF {Math.Round((c.Rf ?? 0) * 100)}%",
        "audioClip" => "clipping", "interference" => "interference", _ => "encryption mismatch",
    }}";

    public double? Number(TriggerReading c) => Kind switch { "batteryBelow" => c.Battery, "rfBelow" => c.Rf, _ => null };
}

/// <summary>Decides when wireless triggers fire. It's asked once a second, and opens nothing itself.</summary>
public sealed class WirelessTriggers
{
    /// <summary>A channel's problem must stay clear this long before it's over, so a reading that flickers around the threshold fires once.</summary>
    private const double ClearSeconds = 30;

    /// <summary>RF drops at once when a mic is switched off, but the receiver can take this long to say it's off.</summary>
    private const double LowRfSeconds = 12;

    // Settings are part of the key, so changing a trigger starts it fresh.
    private readonly record struct Key(string Node, string Device, string Kind, int Channel);

    private sealed class Link
    {
        public bool WasConnected { get; set; }
        public double Gone { get; set; }
        public bool IsDropped { get; set; }
        public bool IsBack { get; set; }
    }

    private readonly Dictionary<string, Link> links = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<Key, (DateTimeOffset LastBad, bool Fired)> problems = [];
    private readonly Dictionary<Key, DateTimeOffset> fired = [], lowSince = [];
    private DateTimeOffset? checkedAt;

    /// <param name="receiver">Null for one that Relay isn't meant to be connected to now, such as outside Live Mode.</param>
    public IReadOnlyList<(string Node, string Text, double? Number)> Check(IReadOnlyList<(string Node, WirelessTrigger Trigger)> watched, DateTimeOffset now, Func<string, WirelessReceiver?> receiver)
    {
        // A longer gap means the computer slept, which isn't time the receiver was gone.
        double passed = checkedAt is { } last ? Math.Clamp((now - last).TotalSeconds, 0, 2) : 0;
        checkedAt = now;
        var ready = watched.Where(w => w.Trigger.IsReady).ToList();
        var receivers = new Dictionary<string, WirelessReceiver>(StringComparer.OrdinalIgnoreCase);
        foreach (string id in ready.Select(w => w.Trigger.DeviceId!).Distinct(StringComparer.OrdinalIgnoreCase))
            if (receiver(id) is { } found) receivers[id] = found;
        foreach (string gone in links.Keys.Where(id => !receivers.ContainsKey(id)).ToList()) links.Remove(gone);
        foreach (var (id, found) in receivers)
        {
            if (!links.TryGetValue(id, out var link)) links[id] = link = new();
            if (found.IsConnected) (link.IsBack, link.IsDropped, link.WasConnected, link.Gone) = (link.IsBack || link.IsDropped, false, true, 0);
            else if (link.WasConnected && (link.Gone += passed) >= found.DropSeconds) (link.IsDropped, link.IsBack) = (true, false);
        }
        var active = ready.Where(w => receivers.ContainsKey(w.Trigger.DeviceId!)).ToList();
        var nodes = active.Select(w => w.Node).ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var key in problems.Keys.Where(k => !nodes.Contains(k.Node)).ToList()) problems.Remove(key);
        foreach (var key in lowSince.Keys.Where(k => !nodes.Contains(k.Node)).ToList()) lowSince.Remove(key);

        var fires = new List<(string, string, double?)>();
        foreach (var (node, trigger) in active)
        {
            var found = receivers[trigger.DeviceId!];
            Key For(int channel) => new(node, trigger.DeviceId!, trigger.Kind, channel);
            if (trigger.WatchesReceiver)
            {
                var link = links[trigger.DeviceId!];
                bool drop = trigger.Kind == "disconnected";
                if (Starts(For(0), drop ? link.IsDropped : link.IsBack, 0)) fires.Add((node, $"{found.Name} {(drop ? "disconnected" : "reconnected")}", null));
                continue;
            }
            // Readings from before a drop are old news.
            if (!found.IsConnected) continue;
            if (trigger.AnyChannel)
            {
                // Channels that go bad together make one fire, naming them all.
                var bad = found.Channels.Where(c => Starts(For(c.Channel), IsBad(c), ClearSeconds)).ToList();
                if (bad.Count > 0) fires.Add((node, string.Join("; ", bad.Select(trigger.Describe)), trigger.Number(bad[0])));
                continue;
            }
            if (found.Channels.FirstOrDefault(c => c.Channel == trigger.Channel) is not { } channel) continue;
            var one = For(channel.Channel);
            // Battery, RF and clip on one channel fire again after each cooldown while they last.
            if (trigger.FiresOnce ? !Starts(one, trigger.Holds(channel), 0) : !trigger.Holds(channel) || !IsCool(one)) continue;
            fired[one] = now;
            fires.Add((node, trigger.Describe(channel), trigger.Number(channel)));

            bool IsCool(Key key) => trigger.Cooldown <= 0 || !fired.TryGetValue(key, out var at) || (now - at).TotalSeconds >= trigger.Cooldown;

            // Once, when it starts. One that starts during the cooldown fires when that ends, if it's still there.
            bool Starts(Key key, bool isBad, double clearAfter)
            {
                bool known = problems.TryGetValue(key, out var problem);
                if (!isBad)
                {
                    if (known && (now - problem.LastBad).TotalSeconds >= clearAfter) problems.Remove(key);
                    return false;
                }
                bool starts = !problem.Fired && IsCool(key);
                problems[key] = (now, problem.Fired || starts);
                if (starts) fired[key] = now;
                return starts;
            }

            bool IsBad(TriggerReading c)
            {
                var key = For(c.Channel);
                bool holds = c.IsOn && trigger.Holds(c);
                if (trigger.Kind != "rfBelow") return holds;
                if (!holds) lowSince.Remove(key);
                else if (!lowSince.ContainsKey(key)) lowSince[key] = now;
                return holds && (now - lowSince[key]).TotalSeconds >= LowRfSeconds;
            }
        }
        return fires;
    }
}
