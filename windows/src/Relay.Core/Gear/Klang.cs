using System.Globalization;
using System.Text.Json.Nodes;
using Relay.Core.Automation;

namespace Relay.Core.Gear;

public enum KlangPhase { Connecting, Online, NotAnswering, VersionRefused, Failed }

/// <summary>What a KLANG processor says about itself.</summary>
public sealed record KlangUnit(string Name, string Product, string Kos, int Channels, int Mixes)
{
    /// <summary>"vokal rack · KLANG:vokal+ · KOS 6.1.3 · 16 mixes, 48 inputs"</summary>
    public string Text => string.Join(" · ", new[] { Name, Product, Kos.Length > 0 ? $"KOS {Kos}" : "" }.Where(p => p.Length > 0).Append($"{Mixes} mixes, {Channels} inputs"));
}

/// <summary>
/// A live connection to one KLANG in-ear processor (KOS 6.1 or later) over OSC. It follows the mixes one at a time
/// to read their levels and mutes. The only changes it makes are the <see cref="KlangWrite"/>s it's given.
/// </summary>
public sealed class KlangProcessor : IDisposable, IMeterSource
{
    // Relay says it's KLANG:app 6.1.3: an older version is refused, or gets its meters the old way.
    private const int Version = 60103, Technician = 40;
    private const float Silence = 80;
    private static readonly TimeSpan OfflineAfter = TimeSpan.FromSeconds(8), KeepAlive = TimeSpan.FromSeconds(20), Retry = TimeSpan.FromSeconds(3),
        // A drag on a mix master sends a burst of moves, and each read is a lot of data, so it waits for the fader to rest.
        RereadDelay = TimeSpan.FromSeconds(0.6), CheckDelay = TimeSpan.FromSeconds(0.5), CheckLimit = TimeSpan.FromSeconds(10);

    public string Address => endpoint.Host;

    private readonly CancellationTokenSource stopping = new();
    private readonly GearNetwork network;
    private readonly Endpoint endpoint;
    private readonly string uid;
    private readonly SortedDictionary<int, string> mixes = [];
    private IGearDatagrams? line;
    private DateTimeOffset? heardAt, askedAt;
    private readonly SortedDictionary<int, KlangMix> states = [];
    private readonly KlangRotation rotation = new();
    private readonly Dictionary<int, DateTimeOffset> checks = [];
    private readonly List<KlangChange> changes = [];
    private DateTimeOffset? rereadAt;

    public KlangPhase Phase { get; private set; }
    public string? Error { get; private set; }
    /// <summary>When it last sent anything.</summary>
    public DateTimeOffset? HeardAt => heardAt;
    public KlangUnit? Unit { get; private set; }
    public MeterFrame? Frame { get; private set; }

    /// <summary>Levels come 4 to 10 times a second, sometimes in bursts.</summary>
    public TimeSpan StaleAfter => TimeSpan.FromSeconds(2);

    public KlangProcessor(Endpoint endpoint, string uid, GearNetwork network)
    {
        (this.endpoint, this.uid, this.network) = (endpoint, uid, network);
        _ = Run();
    }

    /// <summary>By number. A mix the processor hasn't named yet isn't here.</summary>
    public IReadOnlyDictionary<int, string> Mixes => mixes;
    public int MixCount => Math.Max(Unit?.Mixes ?? 0, mixes.Count > 0 ? mixes.Keys.Last() : 0);

    /// <summary>What was read of a mix, or null until something was.</summary>
    public KlangMix? Mix(int number) => states.GetValueOrDefault(number);
    public IReadOnlyDictionary<int, KlangMix> States => states;
    public int? Followed => rotation.Followed;

    /// <summary>Input names, from the first mix that was read. Inputs are named the same in every mix.</summary>
    public IEnumerable<(int Input, string Name)> InputNames =>
        states.Values.FirstOrDefault(m => m.Channels.Count > 0)?.Channels.Values.Where(c => c.Name.Trim().Length > 0).Select(c => (c.Input, c.Name.Trim())) ?? [];

    public string MixName(int mix) => mixes.GetValueOrDefault(mix) is { Length: > 0 } name ? name : $"Mix {mix}";

    public string? Failure => Phase switch
    {
        KlangPhase.Failed => Error,
        KlangPhase.VersionRefused => VersionAdvice(Unit?.Kos),
        _ => null,
    };

    /// <summary>It always sends every mix, so there's nothing to ask for.</summary>
    public void Want(object tile, IReadOnlyList<int>? channels, bool dynamics) { }

    public static string VersionAdvice(string? kos)
    {
        const string refused = "The processor didn’t accept Relay’s KLANG version (6.1.3).";
        var parts = (kos ?? "").Split('.').Select(p => int.TryParse(p, out int n) ? n : -1).Where(n => n >= 0).ToList();
        if (parts.Count < 2) return refused + " If it runs a KOS older than 6.1, update it. If it’s newer, check for a Relay update.";
        return (parts[0], parts[1]).CompareTo((6, 1)) < 0 ? refused + " Update the processor to KOS 6.1 or later."
            : refused + $" It runs KOS {kos}, which may be newer than this Relay supports. Check for a Relay update.";
    }

    /// <summary>What carries out a command, or why it can't be done now.</summary>
    public (KlangWrite? Write, string? Problem) Plan(KlangAction action, string name)
    {
        if (Phase != KlangPhase.Online) return (null, Failure ?? $"{name} isn’t connected.");
        int number = action.Mix;
        string noMix = $"The processor has no mix {number}.", unread = $"Relay hasn’t read mix {number} yet. Try again in a few seconds.";
        if (action.Kind == "cue" && (number < 1 || number > MixCount)) return (null, noMix);
        var mix = Mix(number);
        if (action.ChangesMix && mix?.ReadAt is null) return (null, number >= 1 && number <= MixCount ? unread : noMix);
        // Only inputs the processor reported, so Relay never makes up an address.
        var channel = mix?.Channels.GetValueOrDefault(action.Input);
        if (action.NeedsInput && channel is null) return (null, $"Mix {number} has no input {action.Input}.");
        return action.Kind switch
        {
            "cue" => (KlangWrite.Cue(number), null),
            "cueOff" => (KlangWrite.Cue(0), null),
            "mute" => (KlangWrite.Mute(number, action.Input, action.MuteMode switch { "off" => false, "toggle" => !channel!.IsMuted, _ => true }), null),
            "setLevel" => (KlangWrite.Level(number, action.Input, action.LevelDb), null),
            "nudgeLevel" => (KlangWrite.Level(number, action.Input, Math.Max(channel!.GainDb, KlangWrite.Lowest) + action.NudgeDb), null),
            "setMixLevel" => (KlangWrite.Output(number, action.LevelDb), null),
            "nudgeMix" => mix!.OutputDb is not { } level ? (null, unread)
                : (KlangWrite.Output(number, Math.Max(level, KlangWrite.Lowest) + Math.Clamp(action.NudgeDb, -KlangWrite.MostNudge, KlangWrite.MostNudge)), null),
            "recallSnapshot" => action.Snapshot < 1 ? (null, $"Snapshot {action.Snapshot} isn’t a snapshot number. Snapshots start at 1.") : (KlangWrite.Recall(action.Snapshot), null),
            "nextSnapshot" => (KlangWrite.NextSnapshot, null),
            "previousSnapshot" => (KlangWrite.PreviousSnapshot, null),
            _ => (null, "This version of Relay doesn’t know this command."),
        };
    }

    /// <summary>"Muted 3 KICK in WT 10", from what's known now.</summary>
    public string Describe(KlangWrite write)
    {
        string mix = mixes.GetValueOrDefault(write.Mix) is { Length: > 0 } named ? named : $"mix {write.Mix}";
        string input = Mix(write.Mix)?.Channels.GetValueOrDefault(write.Input)?.Name is { Length: > 0 } name ? $"{write.Input} {name}" : $"input {write.Input}";
        return write.Kind switch
        {
            KlangWriteKind.Mute => $"{(write.On ? "Muted" : "Unmuted")} {input} in {mix}",
            KlangWriteKind.Level => $"Set {input} in {mix} to {KlangWrite.Db(write.Value)}",
            KlangWriteKind.Output => $"Set {mix} output to {KlangWrite.Db(write.Value)}",
            KlangWriteKind.Cue => write.Mix == 0 ? "Turned Engineer Cue off" : $"Cued {mix}",
            KlangWriteKind.Next => "Recalled the next snapshot",
            KlangWriteKind.Previous => "Recalled the previous snapshot",
            _ => $"Recalled snapshot {(int)write.Value}",
        };
    }

    /// <summary>
    /// Sends a change that was already checked. The processor answers nothing, so its mix is read again to see it land.
    /// A cue or a snapshot can't be checked: nothing the processor says shows it.
    /// </summary>
    public async Task<KlangChange> Send(KlangWrite write)
    {
        var change = new KlangChange(write, network.Now());
        if (Phase != KlangPhase.Online || line is not { } open)
        {
            change.Settle(KlangChangeStatus.NotSent, "The processor isn’t answering.");
            return change;
        }
        try { await open.Send(write.ToMessage(uid).ToBytes(), stopping.Token); }
        catch (Exception e) when (e is GearException or OperationCanceledException)
        {
            change.Settle(KlangChangeStatus.NotSent, e is GearException ? e.Message : "Relay isn’t connected to the processor.");
            return change;
        }
        // Shown now. Reading the mix again puts what the processor says in its place.
        if (Mix(write.Mix) is { } mix)
        {
            if (write.Kind == KlangWriteKind.Output) mix.OutputDb = write.Value;
            else if (write.Kind is KlangWriteKind.Mute or KlangWriteKind.Level && mix.Channels.TryGetValue(write.Input, out var channel))
                mix.Channels[write.Input] = write.Kind == KlangWriteKind.Mute ? channel with { IsMuted = write.On } : channel with { GainDb = write.Value };
        }
        if (write.IsCheckable)
        {
            changes.Add(change);
            checks[write.Mix] = network.Now() + CheckDelay;
        }
        else change.Settle(KlangChangeStatus.Delivered);
        // A snapshot may change every mix.
        if (write.Kind is KlangWriteKind.Recall or KlangWriteKind.Next or KlangWriteKind.Previous)
            foreach (var one in states.Values) one.ReadAt = null;
        return change;
    }

    /// <summary>Ends the wait of changes whose mix was read again, or couldn't be in time.</summary>
    private void Settle(DateTimeOffset now)
    {
        foreach (var change in changes.ToList())
        {
            bool isRead = change.CheckedFrom is { } from && Mix(change.Write.Mix)?.ReadAt >= from;
            if (!isRead && now - change.SentAt < CheckLimit) continue;
            changes.Remove(change);
            switch (isRead ? change.Write.IsApplied(Mix(change.Write.Mix)!) : null)
            {
                case true: change.Settle(KlangChangeStatus.Confirmed); break;
                case false: change.Settle(KlangChangeStatus.NotApplied, "The processor still shows the old setting."); break;
                default: change.Settle(KlangChangeStatus.Unconfirmed, "Relay couldn’t read the mix again to check."); break;
            }
        }
    }

    private async Task Run()
    {
        var stop = stopping.Token;
        while (!stop.IsCancellationRequested)
        {
            using var closing = CancellationTokenSource.CreateLinkedTokenSource(stop);
            try
            {
                using var open = await network.OpenUdp(endpoint, 0, stop);
                (line, askedAt, Error) = (open, null, null);
                if (Phase == KlangPhase.Failed) Phase = KlangPhase.Connecting;
                var ended = await Task.WhenAny(Listen(open, closing.Token), Ask(open, closing.Token));
                closing.Cancel();
                await ended;
            }
            catch (OperationCanceledException) { }
            catch (GearException e) { (Phase, Error) = (KlangPhase.Failed, e.Message); }
            line = null;
            await network.Wait(Retry, stop);
        }
    }

    private async Task Listen(IGearDatagrams open, CancellationToken stop)
    {
        while (true)
        {
            byte[] packet = await open.Receive(stop);
            heardAt = network.Now();
            // The followed mix's settings come compressed.
            foreach (var message in OscMessage.Parse(packet is [0x78, ..] ? KlangState.Inflate(packet) : packet)) Take(message, heardAt.Value);
            Settle(heardAt.Value);
        }
    }

    private void Take(OscMessage message, DateTimeOffset now)
    {
        var a = message.Arguments;
        string Text(int i) => a.ElementAtOrDefault(i) as string ?? "";
        switch (message.Address)
        {
            case "/KLANGapp/control/UserInfo" or "/Ka/control/UserInfo":
                if (Text(0) == "Version Mismatch") Phase = KlangPhase.VersionRefused;
                else if (a.ElementAtOrDefault(2) is int mix and > 0)
                {
                    mixes[mix] = Text(0).Trim();
                    if (!states.ContainsKey(mix)) states[mix] = new();
                    Unit = new(Text(11), Text(7), Text(8), a.ElementAtOrDefault(12) as int? ?? 0, a.ElementAtOrDefault(13) as int? ?? 0);
                    if (Phase != KlangPhase.VersionRefused) Phase = KlangPhase.Online;
                }
                break;
            case "/KLANGfabrik/user/OutputMeters" or "/Kf/user/OutputMeters" when Bytes(a) is { } levels:
                // Two for each mix, left and right. The louder one shows.
                Frame = new([.. levels.Chunk(2).Where(p => p.Length == 2).Select(p => Math.Max(Level(p[0]), Level(p[1])))], now);
                break;
            // These don't say which mix they're for: it's the one being followed.
            case "/KLANGapp/user/UserInfo" or "/Ka/user/UserInfo" when rotation.Followed is { } followed && KlangState.Parse(Text(0)) is { } part:
                if (!states.TryGetValue(followed, out var read)) states[followed] = read = new();
                if (part.MixName is { Length: > 0 } name) mixes[followed] = name.Trim();
                if (part.OutputDb is { } level) read.OutputDb = level;
                foreach (var channel in part.Channels) read.Channels[channel.Input] = channel;
                if (part.IsLast) read.ReadAt = now;
                break;
            default: Relayed(message, now); break;
        }
    }

    /// <summary>A change someone made on another device: "/Kf/ui/3/ch/12/mute/Relayed".</summary>
    private void Relayed(OscMessage message, DateTimeOffset now)
    {
        if (message.Address.Split('/', StringSplitOptions.RemoveEmptyEntries) is not ["Kf" or "KLANGfabrik", "ui", var number, .. var rest, "Relayed"] || !int.TryParse(number, out int mix)) return;
        object? value = message.Arguments.FirstOrDefault();
        if (rest is ["name"] && value is string mixName) mixes[mix] = mixName.Trim();
        // The master may have moved every input, so the mix has to be read again.
        else if (rest is ["gaindB"] && mix == rotation.Followed) rereadAt = now + RereadDelay;
        else if (rest is ["ch", var input, var what] && int.TryParse(input, out int n) && Mix(mix)?.Channels is { } channels && channels.TryGetValue(n, out var channel))
            channels[n] = (what, value) switch
            {
                ("gaindB", float db) => channel with { GainDb = db }, ("mute", bool on) => channel with { IsMuted = on },
                ("solo", bool on) => channel with { IsSoloed = on }, ("name", string name) => channel with { Name = name }, _ => channel,
            };
    }

    private static float Level(byte value) => value >= Silence ? MeterFrame.Floor : -value;

    /// <summary>A count, then one byte for each meter, four to a number, the lowest first.</summary>
    internal static byte[]? Bytes(IReadOnlyList<object?> arguments)
    {
        if (arguments.FirstOrDefault() is not int count || count is < 0 or > 1024) return null;
        var bytes = arguments.Skip(1).OfType<int>().SelectMany(n => new[] { (byte)n, (byte)(n >> 8), (byte)(n >> 16), (byte)(n >> 24) }).Take(count).ToArray();
        return bytes.Length == count ? bytes : null;
    }

    private async Task Ask(IGearDatagrams open, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            var now = network.Now();
            bool answering = heardAt is { } at && now - at < OfflineAfter;
            if (!answering)
            {
                // Its mixes may have changed when it's back.
                rotation.Reset();
                rereadAt = null;
                checks.Clear();
                if (heardAt is not null && Phase is (KlangPhase.Online or KlangPhase.Connecting)) Phase = KlangPhase.NotAnswering;
            }
            else if (Phase == KlangPhase.NotAnswering && Unit is not null) Phase = KlangPhase.Online;
            if (askedAt is null || now - askedAt >= (answering ? KeepAlive : Retry))
            {
                askedAt = now;
                await open.Send(new OscMessage("/KLANGfabrik/control/ConnectRequest", [open.LocalPort, Version, Technician, "Relay", uid]).ToBytes(), stop);
            }
            Settle(now);
            if (answering && Phase == KlangPhase.Online) await Follow(open, now, stop);
            await network.Wait(TimeSpan.FromSeconds(0.5), stop);
        }
    }

    /// <summary>
    /// Goes from mix to mix. A mix's settings, changes made to it elsewhere and the meters only come to those who follow
    /// one. A mix Relay changed comes first, then one whose master moved.
    /// </summary>
    private async Task Follow(IGearDatagrams open, DateTimeOffset now, CancellationToken stop)
    {
        int? next;
        if (checks.Where(c => now >= c.Value).OrderBy(c => c.Value).Select(c => (int?)c.Key).FirstOrDefault() is { } changed && rotation.CanSwitch(states, now))
        {
            checks.Remove(changed);
            if (changed == rotation.Followed) rereadAt = null;
            rotation.Follow(changed, now);
            foreach (var change in changes.Where(c => c.Write.Mix == changed)) change.CheckedFrom ??= now;
            next = changed;
        }
        else if (rereadAt is { } due)
        {
            if (now < due || rotation.Followed is not { } again) return;
            rereadAt = null;
            rotation.Follow(again, now);
            next = again;
        }
        else next = rotation.Next(states, MixCount, now);
        if (next is not { } mix) return;
        await open.Send(new OscMessage("/KLANGfabrik/control/SwitchUser", [mix, "", Technician, uid]).ToBytes(), stop);
        // Whether this outlasts a switch isn't known, so it's asked each time.
        await open.Send(new OscMessage("/KLANGfabrik/user/DeviceWantsRelayedMessages", [true, uid]).ToBytes(), stop);
    }

    public void Dispose()
    {
        foreach (var change in changes.ToList()) change.Settle(KlangChangeStatus.Unconfirmed, "Relay couldn’t read the mix again to check.");
        stopping.Cancel();
        stopping.Dispose();
    }
}

/// <summary>What Relay may change on a processor. Off until turned on for that processor, on this computer only.</summary>
/// <param name="Mixes">The mixes whose mutes and levels may change. None until they're picked.</param>
public sealed record KlangControl(bool IsEnabled, bool AllowsCue = true, bool AllowsMutes = true, bool AllowsLevels = false, bool AllowsSnapshots = false)
{
    /// <summary>The kinds of change that can be allowed one by one. A cue only changes what the cue output plays, so it needs no allowed mix.</summary>
    public static readonly (string Key, string Title, string Detail)[] Permissions =
    [
        ("allowsMutes", "Mutes", "Mute and unmute inputs in the mixes allowed below."),
        ("allowsLevels", "Levels", "Set and nudge input levels, and nudge whole mixes, in the mixes allowed below."),
        ("allowsCue", "Engineer Cue", "Play any mix on the processor’s cue output. Musicians’ mixes don’t change."),
        ("allowsSnapshots", "Snapshot Recall", "Recall snapshots. This changes every mix at once, and hasn’t been tested on a processor yet."),
    ];

    public IReadOnlyList<int> Mixes { get; init; } = [];

    public static KlangControl From(JsonObject? json) =>
        new(json?.Bool("isEnabled") ?? false, json?.Bool("allowsCue") ?? true, json?.Bool("allowsMutes") ?? true, json?.Bool("allowsLevels") ?? false, json?.Bool("allowsSnapshots") ?? false)
        {
            Mixes = json?.Arr("allowedMixes")?.Select(n => Json.Num(n)).OfType<double>().Select(n => (int)n).Distinct().Order().ToList() ?? [],
        };

    public bool Allows(string permission) => IsEnabled && permission switch
    {
        "allowsCue" => AllowsCue, "allowsMutes" => AllowsMutes, "allowsLevels" => AllowsLevels, "allowsSnapshots" => AllowsSnapshots, _ => false,
    };

    /// <summary>What in the settings stops a command, or null. Without one, what stops a cue.</summary>
    public string? Problem(DeviceProfile device, KlangAction? action = null)
    {
        const string allow = "Allow it in Settings › External Devices.";
        string permission = action?.Permission ?? "allowsCue";
        return !device.IsEnabled ? $"{device.Name} is turned off in Settings › External Devices."
            : !IsEnabled ? $"Control is off for {device.Name}. Turn it on in Settings › External Devices."
            : !Allows(permission) ? $"{Permissions.First(p => p.Key == permission).Title} isn’t allowed on {device.Name}. {allow}"
            : action is { ChangesMix: true } && !Mixes.Contains(action.Mix) ? $"Relay isn’t allowed to change mix {action.Mix} on {device.Name}. {allow}"
            : null;
    }
}

/// <summary>One change Relay sent, as Settings lists it.</summary>
/// <param name="Source">What asked for it: "Automation", "Button" or "Cue tile".</param>
public sealed record KlangLogEntry(string Id, DateTimeOffset At, string DeviceId, string Summary, string Source, KlangChangeStatus Status, string? Detail)
{
    /// <summary>Kept for all processors together.</summary>
    public const int Most = 200;

    public string Outcome
    {
        get
        {
            string said = Status switch
            {
                KlangChangeStatus.Sent => "Checking…", KlangChangeStatus.Confirmed => "Confirmed", KlangChangeStatus.NotApplied => "Didn’t take",
                KlangChangeStatus.Unconfirmed => "Not confirmed", KlangChangeStatus.Delivered => "Sent", _ => "Not sent",
            };
            return Detail is { Length: > 0 } && Status != KlangChangeStatus.Confirmed ? $"{said}: {Detail}" : said;
        }
    }

    public static KlangLogEntry? From(JsonObject json) =>
        json.Str("id") is { } id && json.Str("deviceID") is { } device && DateTimeOffset.TryParse(json.Str("date"), CultureInfo.InvariantCulture, out var at)
            ? new(id, at, device, json.Str("summary") ?? "", json.Str("source") ?? "", Enum.TryParse<KlangChangeStatus>(json.Str("status"), true, out var status) ? status : KlangChangeStatus.Unconfirmed, json.Str("detail")) : null;

    public JsonObject ToJson() => new()
    {
        ["id"] = Id, ["date"] = At.ToString("O", CultureInfo.InvariantCulture), ["deviceID"] = DeviceId, ["summary"] = Summary, ["source"] = Source,
        ["status"] = System.Text.Json.JsonNamingPolicy.CamelCase.ConvertName($"{Status}"), ["detail"] = Detail,
    };
}

/// <summary>Lets a burst of changes through and then a few each second, so a looping automation can't flood a processor.</summary>
public sealed class KlangLimiter
{
    private const double Most = 16, EachSecond = 4;
    private double left = Most;
    private DateTimeOffset? at;

    public bool Allows(DateTimeOffset now)
    {
        if (at is { } before) left = Math.Min(Most, left + Math.Max(0, (now - before).TotalSeconds) * EachSecond);
        at = now;
        if (left < 1) return false;
        left--;
        return true;
    }
}

public sealed record KlangCueSettings(string? DeviceId, IReadOnlyList<int>? Mixes, int Columns, bool ShowsOff, bool TapTurnsOff, bool WorksWhileEditing)
{
    public const int MostMixes = 16, MostColumns = 8;

    public static KlangCueSettings From(ModuleModel module)
    {
        var s = module.Settings;
        return new(s.Str("deviceID"), s.Arr("mixes")?.Select(n => Json.Num(n)).OfType<double>().Select(n => (int)n).Where(n => n is >= 1 and <= MostMixes).Distinct().Order().ToList(),
            Math.Clamp(s.Int("columns") ?? 0, 0, MostColumns), s.Bool("showsOffButton") ?? true, s.Bool("tapCuedMixToTurnOff") ?? true, s.Bool("worksWhileEditing") ?? false);
    }

    /// <summary>The processor that was picked, or the only one there is.</summary>
    public DeviceProfile? Device(IEnumerable<DeviceProfile> devices)
    {
        var processors = devices.Where(d => d.Kind == DeviceProfile.Klang).ToList();
        return DeviceId is null ? processors.Count == 1 ? processors[0] : null : processors.FirstOrDefault(d => Json.SameId(d.Id, DeviceId));
    }

    public IReadOnlyList<int> Shown(int count)
    {
        if (count == 0) count = MostMixes;
        return Mixes is { } picked ? [.. picked.Where(m => m <= count)] : [.. Enumerable.Range(1, count)];
    }

    /// <summary>Columns and button height. Narrower buttons are used before the list has to scroll.</summary>
    public (int Columns, double Height, bool Scrolls) Layout(double width, double height, int count)
    {
        const double gap = 6, least = 28;
        if (count == 0) return (1, least, false);
        int Rows(int columns) => (count + columns - 1) / columns;
        double Needed(int columns) => Rows(columns) * least + gap * (Rows(columns) - 1);
        int columns = Columns > 0 ? Math.Min(Columns, count) : Math.Clamp((int)(width / 96), 1, count);
        if (Columns == 0)
            for (int most = Math.Max(columns, Math.Min(count, (int)(width / 60))); columns < most && Needed(columns) > height;) columns++;
        return (columns, Math.Clamp((height - gap * (Rows(columns) - 1)) / Rows(columns), least, 64), Needed(columns) > height + 0.5);
    }
}
