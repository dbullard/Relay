namespace Relay.Core.Gear;

/// <summary>Why inputs aren't renamed now.</summary>
/// <param name="IsLiveOver">Live Mode is off, so the names go back to normal.</param>
/// <param name="IsElsewhere">Another computer runs the automations, and does the renaming.</param>
public sealed record BatteryNameHold(string Reason, bool IsLiveOver = false, bool IsElsewhere = false);

/// <summary>
/// Shows each Shure pack's battery level in the name of the console input it feeds: "Wes" becomes "Wes 80%". Only
/// in Live Mode, and only on the computer that runs the automations. Turning it off, removing a pair, leaving Live
/// Mode or quitting puts the names back. Used from the window's thread only.
/// </summary>
public sealed class BatteryNames : IDisposable
{
    public static readonly BatteryNameHold NotLive = new("Waiting for Live mode", IsLiveOver: true);
    private static readonly TimeSpan Pace = TimeSpan.FromSeconds(2), Soon = TimeSpan.FromMilliseconds(150), StartUp = TimeSpan.FromSeconds(15),
        LinkEvery = TimeSpan.FromSeconds(10), UnlinkAfter = TimeSpan.FromSeconds(60), AskAfterRename = TimeSpan.FromSeconds(60), AskEvery = TimeSpan.FromSeconds(300);

    private readonly Connections connections;
    private readonly CancellationTokenSource stopping = new();
    private CancellationTokenSource pause = new();
    private bool isTicking, runs, isStarted;
    private string? watched;

    // By console, then by pair or input.
    private readonly Dictionary<string, Dictionary<string, BatteryInputState>> states = Ids<Dictionary<string, BatteryInputState>>();
    private readonly Dictionary<string, DateTimeOffset> startedAt = Ids<DateTimeOffset>(), disagreeingSince = Ids<DateTimeOffset>();
    private readonly Dictionary<string, BatteryNameSettings?> last = Ids<BatteryNameSettings?>();
    private readonly Dictionary<string, SortedDictionary<int, string>> consoleNames = Ids<SortedDictionary<int, string>>();
    private readonly Dictionary<(string, int), string> micNamesSent = [];
    private readonly Dictionary<string, string> shared = Ids<string>();
    private readonly Dictionary<string, int> highest = Ids<int>();
    private readonly HashSet<string> announced = new(StringComparer.OrdinalIgnoreCase);
    private readonly SortedDictionary<string, (string Name, string Reason)> notSharing = [];
    private bool isLinkDue = true, isAskDue = true;
    private DateTimeOffset? linkedAt, askedAt;

    private static Dictionary<string, T> Ids<T>() => new(StringComparer.OrdinalIgnoreCase);

    public BatteryNames(Connections connections)
    {
        this.connections = connections;
        connections.Changed += OnConnections;
    }

    /// <summary>Renames an input. Answers why it couldn't, or null.</summary>
    public required Func<DeviceProfile, int, string, Task<string?>> Send { get; init; }

    /// <summary>A pack's battery, from a receiver that <see cref="KeepReceivers"/> asked for.</summary>
    public required Func<DeviceProfile, int, BatteryReading> Read { get; init; }

    /// <summary>Null when renaming may run.</summary>
    public required Func<BatteryNameHold?> Hold { get; init; }

    /// <summary>The mics whose names a receiver has reported since Relay started. Older names aren't linked by.</summary>
    public Func<IReadOnlyList<MicChannel>> Mics { get; init; } = () => [];

    /// <summary>Asks the receivers for their names again.</summary>
    public Action AskForMicNames { get; init; } = () => { };

    /// <summary>The receivers to stay connected to.</summary>
    public Action<IReadOnlyCollection<DeviceProfile>> KeepReceivers { get; init; } = _ => { };
    public Action<string, string> Announce { get; init; } = (_, _) => { };
    public Func<string> ComputerId { get; init; } = () => "";
    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = Task.Delay;

    /// <summary>What a settings page shows has changed, besides the settings themselves.</summary>
    public event Action? Changed;

    /// <summary>Why this console isn't renaming, or null while it is.</summary>
    public string? HoldReason(string consoleId) => connections.Device(consoleId) is not { } console || console.BatteryNames()?.IsEnabled != true ? null
        : console.IsEnabled ? Hold()?.Reason : "The console is turned off in Relay";

    /// <summary>Linked computers that don't share their setup, and why.</summary>
    public IReadOnlyCollection<(string Name, string Reason)> NotSharing => notSharing.Values;
    public string? WhyNotSharing(string computerId) => notSharing.TryGetValue(computerId, out var n) ? n.Reason : null;

    private IEnumerable<DeviceProfile> Consoles => connections.Devices.Where(d => d.NameLimit() is not null);

    public void Edit(string consoleId, Func<BatteryNameSettings, BatteryNameSettings> change)
    {
        if (connections.Device(consoleId) is not { } console) return;
        console.SetBatteryNames(change(console.BatteryNames() ?? new()));
        connections.Put("devices", console);
    }

    // Running

    public async void Start()
    {
        if (isStarted) return;
        isStarted = true;
        while (!stopping.IsCancellationRequested)
        {
            pause.Dispose();
            pause = CancellationTokenSource.CreateLinkedTokenSource(stopping.Token);
            await Tick();
            try { await Wait(Pace, pause.Token); }
            catch (OperationCanceledException) { }
        }
    }

    /// <summary>A pair that was added, removed or renamed is acted on at once. Names Relay saves itself don't count.</summary>
    private void OnConnections()
    {
        string now = string.Join('\n', Consoles.Select(c => $"{c.Id} {c.IsEnabled} {c.BatteryNames()?.Fingerprint}"));
        if (now == watched) return;
        watched = now;
        if (isStarted && !stopping.IsCancellationRequested) pause.CancelAfter(Soon);
    }

    public async Task Tick()
    {
        if (isTicking) return;
        isTicking = true;
        try
        {
            NoteEdits();
            Link();
            await Rename();
        }
        finally { isTicking = false; }
    }

    private async Task Rename()
    {
        var consoles = Consoles.ToList();
        var hold = Hold();

        // Paused by Hold or Sandbox Mode, nothing is sent, and what changes is caught up with afterwards.
        bool isPaused = hold is { IsLiveOver: false, IsElsewhere: false };
        if (!isPaused)
            foreach (string id in consoles.Select(c => c.Id))
            {
                if (connections.Device(id) is not { } console) continue;
                var settings = console.BatteryNames();
                if ((hold is null || runs && !hold.IsElsewhere) && last.GetValueOrDefault(id) is { } before && console.NameLength() is { } length)
                    await Apply(id, BatteryNamePlan.RestoreAfter(before, settings, length));
                if (settings?.IsEnabled != true || !console.IsEnabled)
                {
                    states.Remove(id);
                    startedAt.Remove(id);
                }
                last[id] = connections.Device(id)?.BatteryNames();
            }

        // Another computer that takes over carries on from the same names, so those stay.
        if (runs && hold is { IsLiveOver: true }) await RestoreAll();
        if (hold is not null)
        {
            states.Clear();
            startedAt.Clear();
        }
        runs = hold is null || isPaused && runs;

        var active = hold is not null ? [] : consoles.Where(c => c.IsEnabled && c.BatteryNames()?.IsEnabled == true).Select(c => c.Id).ToList();
        KeepReceivers([.. active.SelectMany(id => connections.Device(id)?.BatteryNames()?.Effective ?? []).Select(m => m.ShureId.ToUpperInvariant()).Distinct()
            .Select(connections.Device).OfType<DeviceProfile>().Where(d => d.Kind == DeviceProfile.Shure)]);
        foreach (string id in active)
        {
            if (connections.Device(id) is not { } console || console.BatteryNames() is not { } settings || console.NameLength() is not { } length) continue;
            if (!startedAt.TryGetValue(id, out var began)) startedAt[id] = began = Now();
            if (!states.TryGetValue(id, out var inputs)) states[id] = inputs = [];
            var due = BatteryNamePlan.Due(settings, length, ReadingOf, inputs, Now(), Now() - began < StartUp);
            await Apply(id, due);
            last[id] = connections.Device(id)?.BatteryNames();
        }
    }

    /// <summary>A receiver that was deleted counts as out of reach.</summary>
    private BatteryReading ReadingOf(BatteryMapping mapping) => connections.Device(mapping.ShureId) is { Kind: DeviceProfile.Shure } receiver ? Read(receiver, mapping.ShureChannel) : default;

    private async Task Apply(string consoleId, IReadOnlyList<BatteryRename> renames)
    {
        var sent = new Dictionary<string, string?>();
        foreach (var rename in renames)
        {
            // Live Mode can end, or Sandbox Mode start, while the ones before were on their way. Putting a name back is still right after Live Mode.
            if (Hold() is { } hold && !(hold.IsLiveOver && rename.Level == default) || connections.Device(consoleId) is not { } console) break;
            // One that fails is tried again at the next look.
            if (await Send(console, rename.Input, rename.Name) is null) sent[rename.MappingId] = rename.Level == default ? null : rename.Name;
        }
        if (sent.Count > 0) Edit(consoleId, s => s with { Mappings = [.. s.Mappings.Select(m => sent.TryGetValue(m.Id, out string? name) ? m with { LastSent = name } : m)] });
    }

    private async Task RestoreAll()
    {
        foreach (string id in Consoles.Select(c => c.Id).ToList())
        {
            if (connections.Device(id) is { } console && console.BatteryNames() is { } settings && console.NameLength() is { } length) await Apply(id, BatteryNamePlan.Restore(settings.Mappings, length));
            last[id] = connections.Device(id)?.BatteryNames();
        }
        states.Clear();
        startedAt.Clear();
    }

    /// <summary>Quitting has to wait for <see cref="Finish"/> first.</summary>
    public bool HasNamesToRestore => runs && Hold() is null && Consoles.Any(c => c.IsEnabled && c.BatteryNames()?.Mappings.Any(m => m.LastSent is not null) == true);

    /// <summary>Stops, and puts the names back.</summary>
    public async Task Finish()
    {
        stopping.Cancel();
        if (HasNamesToRestore) await RestoreAll();
    }

    public void Dispose()
    {
        connections.Changed -= OnConnections;
        stopping.Cancel();
        KeepReceivers([]);
    }

    // Names from elsewhere

    /// <summary>The console's own names as far as they're known, without Relay's levels.</summary>
    public IReadOnlyDictionary<int, string> ConsoleNames(DeviceProfile console)
    {
        var names = new SortedDictionary<int, string>();
        // A DiGiCo session file that a Mac read.
        foreach (var channel in (console.Json.Arr("digicoInputChannels") ?? []).OfType<System.Text.Json.Nodes.JsonObject>())
            if (channel.Int("channel") is { } number && channel.Str("name") is { Length: > 0 } name) names.TryAdd(number, name);
        foreach (var (number, name) in consoleNames.GetValueOrDefault(console.Id) ?? []) names[number] = name;
        return names;
    }

    private void Know(string consoleId, int input, string name)
    {
        if (!consoleNames.TryGetValue(consoleId, out var names)) consoleNames[consoleId] = names = [];
        if (names.GetValueOrDefault(input) == name) return;
        names[input] = name;
        isLinkDue = true;
        Changed?.Invoke();
    }

    /// <summary>A name was read from the console. One that was changed there becomes the name the level is added to.</summary>
    public void NameRead(string consoleId, int input, string raw)
    {
        if (BatteryNameFormat.Strip(raw) is not { Length: > 0 } name) return;
        Know(consoleId, input, name);
        if (connections.Device(consoleId)?.BatteryNames()?.Effective.FirstOrDefault(m => m.Input == input) is not { } mapping || BatteryNameFormat.Read(raw, mapping) is not { IsNew: true } read) return;
        // The console shows that name now, not Relay's.
        Edit(consoleId, s => s.Changing(mapping.Id, m => m with { BaseName = read.Name, LastSent = raw.Trim() == read.Name ? null : raw.Trim() }));
        last[consoleId] = connections.Device(consoleId)?.BatteryNames();
    }

    /// <summary>
    /// What to send when something else in Relay renames an input, such as an automation. That name becomes the one
    /// the level is added to, and goes out with it: "John" is sent as "John 80%".
    /// </summary>
    public string NameToSend(string consoleId, int input, string name)
    {
        string own = BatteryNameFormat.Strip(name);
        // An empty name clears the input, which leaves the pair alone.
        if (own.Length == 0) return name;
        if (consoleNames.GetValueOrDefault(consoleId)?.GetValueOrDefault(input) != own) isAskDue = true;
        Know(consoleId, input, own);
        if (connections.Device(consoleId) is not { } console || console.BatteryNames() is not { } settings || settings.Effective.FirstOrDefault(m => m.Input == input) is not { } mapping) return name;
        var (outgoing, level) = (name, default(BatteryLevel));
        if (settings.IsEnabled && console.IsEnabled && Hold() is null && console.NameLength() is { } length)
        {
            if (!states.TryGetValue(consoleId, out var inputs)) states[consoleId] = inputs = [];
            var state = inputs.TryGetValue(mapping.Id, out var known) ? known : BatteryInputState.Start(mapping);
            var reading = ReadingOf(mapping);
            // Before the receiver has answered the plain name goes out, and the level follows.
            if (state.HasSynced || reading.IsSettled) level = reading.Level;
            outgoing = BatteryNameFormat.Compose(own, level, length);
            inputs[mapping.Id] = state with { Shown = level, HasSynced = state.HasSynced || reading.IsSettled };
        }
        Edit(consoleId, s => s.Changing(mapping.Id, m => m with { BaseName = own, LastSent = level == default ? null : outgoing }));
        last[consoleId] = connections.Device(consoleId)?.BatteryNames();
        return outgoing;
    }

    /// <summary>Relay gave a mic's channel a name, which its receiver hasn't repeated yet.</summary>
    public void MicNamed(string receiverId, int channel, string name)
    {
        if (name.Trim() is not { Length: > 0 } sent) return;
        micNamesSent[(receiverId.ToUpperInvariant(), channel)] = sent;
        isLinkDue = true;
    }

    // Linking by name

    private void Link()
    {
        if (!isLinkDue && linkedAt is { } at && Now() - at < LinkEvery) return;
        (isLinkDue, linkedAt) = (false, Now());
        // Only the computer that runs automations links, so two that know different names don't undo each other.
        if (Hold() is { IsElsewhere: true }) return;
        var consoles = Consoles.Where(c => (c.BatteryNames() ?? new()).LinksByName).ToList();
        if (consoles.Count == 0) return;
        var receivers = connections.Devices.Where(d => d.IsMicReceiver()).Select(d => d.Id.ToUpperInvariant()).ToHashSet();
        var mics = Mics().Where(m => receivers.Contains(m.Key.Item1)).Select(m => micNamesSent.TryGetValue(m.Key, out string? sent) ? m with { Name = sent } : m).ToList();
        var micNames = mics.DistinctBy(m => m.Key).ToDictionary(m => m.Key, m => m.Name);
        bool waits = false;
        foreach (var console in consoles)
        {
            var settings = console.BatteryNames() ?? new();
            var names = consoleNames.GetValueOrDefault(console.Id) ?? [];
            var gone = settings.Mappings.Where(m => m.ByName && (!receivers.Contains(m.ShureId.ToUpperInvariant()) || Disagrees(m))).ToHashSet();
            var kept = settings.Mappings.Where(m => !gone.Contains(m)).ToList();
            var added = BatteryNameMatcher.Match(names, mics, kept).Mappings.Where(m => !settings.Removed.Contains(m.PairKey)).ToList();
            var paired = kept.Concat(added).Select(m => m.Input).ToHashSet();
            waits |= names.Any(n => !paired.Contains(n.Key) && !BatteryNameMatcher.IsGeneric(n.Value));
            if (gone.Count == 0 && added.Count == 0) continue;
            Edit(console.Id, s => s with { Mappings = s.Mappings.RemoveAll(gone.Contains).AddRange(added) });
            if (added.Count > 0 && !settings.IsEnabled && !settings.OfferDismissed && console.IsEnabled && announced.Add(console.Id))
                Announce($"Mics linked to {console.Name}", $"{List([.. added.Select(m => m.BaseName)])} now pair with Shure channels. Turn on battery levels in Settings › External Devices › {console.Name}.");

            // Names are read one by one, so a pair gets a minute before it's undone.
            bool Disagrees(BatteryMapping mapping)
            {
                if (!names.TryGetValue(mapping.Input, out string? input) || !micNames.TryGetValue((mapping.ShureId.ToUpperInvariant(), mapping.ShureChannel), out string? mic)
                    || BatteryNameMatcher.IsGeneric(input) || BatteryNameMatcher.IsGeneric(mic) || BatteryNameMatcher.NamesMatch(input, mic))
                {
                    disagreeingSince.Remove(mapping.Id);
                    return false;
                }
                disagreeingSince.TryAdd(mapping.Id, Now());
                if (Now() - disagreeingSince[mapping.Id] < UnlinkAfter) return false;
                disagreeingSince.Remove(mapping.Id);
                return true;
            }
        }
        if (!waits || receivers.Count == 0 || askedAt is { } asked && Now() - asked < (isAskDue ? AskAfterRename : AskEvery)) return;
        (askedAt, isAskDue) = (Now(), false);
        AskForMicNames();
    }

    /// <summary>"Wes, Amy and 2 more"</summary>
    public static string List(IReadOnlyList<string> names) => names switch
    {
        [] => "", [var one] => one, [var one, var two] => $"{one} and {two}", [var one, var two, var three] => $"{one}, {two} and {three}",
        _ => $"{names[0]}, {names[1]} and {names.Count - 2} more",
    };

    // Linked computers

    /// <summary>Dates a setup that was changed here.</summary>
    private void NoteEdits()
    {
        foreach (var console in Consoles.ToList())
        {
            if (console.BatteryNames() is not { } settings)
            {
                shared.Remove(console.Id);
                continue;
            }
            string now = settings.Fingerprint;
            bool changed = shared.TryGetValue(console.Id, out string? before) ? before != now : settings.UpdatedAt is null;
            shared[console.Id] = now;
            if (changed) Edit(console.Id, s => Dated(console.Id, s, s.Revision));
        }
    }

    private BatteryNameSettings Dated(string consoleId, BatteryNameSettings settings, int atLeast)
    {
        int revision = Math.Max(Math.Max(atLeast, highest.GetValueOrDefault(consoleId)), settings.Seen.Values.DefaultIfEmpty(0).Max()) + 1;
        string origin = ComputerId();
        highest[consoleId] = revision;
        return settings with { UpdatedAt = Now(), Revision = revision, Origin = origin, Seen = settings.Seen.SetItem(origin, revision) };
    }

    /// <summary>What linked computers get.</summary>
    public IReadOnlyList<BatteryNameShare> Shared()
    {
        NoteEdits();
        var devices = connections.Devices;
        return [.. Consoles.Select(c => BatteryNameShare.Of(c, devices)).OfType<BatteryNameShare>().Take(BatteryNameShare.Most)];
    }

    /// <summary>Takes over what's newer on a linked computer.</summary>
    public void Receive(IEnumerable<BatteryNameShare> shares)
    {
        // A change made here counts first, so it isn't replaced.
        NoteEdits();
        var devices = connections.Devices;
        foreach (var share in shares.Take(BatteryNameShare.Most))
        {
            if (Consoles.FirstOrDefault(c => c.ShareKey() == share.ConsoleKey) is not { } console) continue;
            string id = console.Id, theirs = share.Settings.Origin ?? "";
            int revision = share.Settings.Revision;
            highest[id] = Math.Max(highest.GetValueOrDefault(id), revision);
            var local = console.BatteryNames();
            BatteryNameSettings result;
            if (local is { UpdatedAt: not null, HasContent: true })
            {
                string mine = local.Origin ?? "";
                if (local.Seen.TryGetValue(theirs, out int known) && known >= revision) continue;
                result = share.Replacing(local, devices);
                // Theirs replaces this one when it was made from it. Otherwise both were changed apart.
                if (!share.Settings.Seen.TryGetValue(mine, out int included) || included < local.Revision)
                {
                    bool isFirst = !local.Seen.ContainsKey(theirs) && !share.Settings.Seen.ContainsKey(mine);
                    bool incomingWins = isFirst ? share.Settings.UpdatedAt >= local.UpdatedAt : BatteryNameShare.IsNewer(revision, theirs, local.Revision, mine);
                    var both = share.CombinedWith(local, devices, incomingWins, isFirst);
                    // Something of both is a new version, which the other computer then takes.
                    if (both.Fingerprint != result.Fingerprint) result = Dated(id, both, Math.Max(local.Revision, revision));
                }
            }
            else
            {
                if (local?.UpdatedAt is not null && !BatteryNameShare.IsNewer(revision, theirs, local.Revision, local.Origin ?? "")) continue;
                result = share.Replacing(local, devices);
            }
            shared[id] = result.Fingerprint;
            Edit(id, _ => result);
        }
    }

    /// <param name="reason">Why it doesn't share, or null when it does.</param>
    public void NoteComputer(string computerId, string name, string? reason)
    {
        if (reason is null ? !notSharing.Remove(computerId) : notSharing.TryGetValue(computerId, out var known) && known == (name, reason)) return;
        if (reason is not null) notSharing[computerId] = (name, reason);
        Changed?.Invoke();
    }

    /// <summary>Forgets computers that are no longer linked or around.</summary>
    public void KeepComputers(Func<string, bool> keeps)
    {
        var gone = notSharing.Keys.Where(id => !keeps(id)).ToList();
        foreach (string id in gone) notSharing.Remove(id);
        if (gone.Count > 0) Changed?.Invoke();
    }
}
