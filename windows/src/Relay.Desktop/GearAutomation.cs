using System.Text.Json.Nodes;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Daw;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>
/// Joins automations to gear and other apps: it sends what their nodes ask for, and tells them what changed.
/// Connections are only kept in Live Mode, and only while an automation needs them.
/// </summary>
public sealed class GearAutomation : IAutomationGear, IDisposable
{
    private static readonly TimeSpan ShureQuiet = TimeSpan.FromSeconds(20), SennheiserQuiet = TimeSpan.FromSeconds(30), ClipLasts = TimeSpan.FromSeconds(1.5);
    private const double SpecteraDrop = 70;

    private readonly ModuleContext context;
    private readonly DispatcherTimer timecodeTimer = new() { Interval = TimeSpan.FromMilliseconds(40) };
    private readonly WirelessTriggers wireless = new();
    private readonly Dictionary<Endpoint, (DateTimeOffset At, ResolumeComposition Composition)> compositions = [];

    // What's held, by what it's for. Each is let go when nothing needs it any more.
    private readonly Dictionary<string, Shared<Endpoint, KlangProcessor>.Lease> processors = new(StringComparer.OrdinalIgnoreCase);
    private readonly HashSet<string> used = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, (DeviceProfile Device, Shared<(Endpoint, string?, int), ShureReceiver>.Lease Lease)> shure = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, (DeviceProfile Device, Shared<SennheiserReceiver.Key, SennheiserReceiver>.Lease Lease)> sennheiser = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<(string Device, int Channel), DateTimeOffset> clipped = [];
    private readonly Dictionary<ProPresenterMonitor.Key, Shared<ProPresenterMonitor.Key, ProPresenterMonitor>.Lease> presenters = [];
    private readonly Dictionary<string, (ProPresenterMonitor.Key Key, DateTimeOffset At, ProPresenterState State)> presented = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<MusicApp, IDisposable> players = [];
    private readonly Dictionary<int, Shared<int, ITimecodeStream>.Lease> timecodes = [];
    private readonly Dictionary<string, TimecodeReading> timecodeBefore = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, DawPhase> phases = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, int> measured = new(StringComparer.OrdinalIgnoreCase);
    private IReadOnlyList<(string Node, JsonObject Settings)> timecodeTriggers = [], dawTriggers = [];
    private bool hasMeters;
    private int ticks;

    public GearAutomation(ModuleContext context)
    {
        this.context = context;
        Runtime.Equipment = this;
        context.Tick += OnTick;
        timecodeTimer.Tick += (_, _) => ReadTimecode();
        foreach (var player in context.Online.Players) player.Happened += (what, song) => OnMusic(player.App, what, song);
    }

    private Gear Gear => context.Gear;
    private Connections Connections => Gear.Connections;
    private AutomationRuntime Runtime => context.Automations.Runtime;

    // Sending

    public string Describe(string key, JsonObject settings)
    {
        var (problem, text) = Plan(key, settings);
        return problem is null ? text : $"Would fail. {problem}";
    }

    /// <summary>What can be said before trying: why it can't work, and what it is.</summary>
    private (string? Problem, string Text) Plan(string key, JsonObject settings)
    {
        switch (key)
        {
            case "action.proPresenterTrigger":
                var command = ProPresenterCommand.From(settings);
                return (command.Problem(settings) ?? (Connections.ProPresenterFor(settings.Str("profileId")) is null ? "No ProPresenter connection configured in Settings." : null), command.Describe(settings));
            case "action.resolumeTrigger":
                var target = ResolumeTarget.From(settings);
                return (!target.IsChosen ? "Choose a clip or column first."
                    : Connections.ResolumeFor(settings.Str("profileId")) is not null ? null
                    : settings.Str("profileId") is null ? "Add a Resolume profile in Settings › Resolume." : "The chosen Resolume profile no longer exists. Pick one in the node’s settings.", $"Fire {target.Label}");
            case "action.klang":
                var ask = KlangAction.From(settings);
                var device = Processor(ask);
                return (device is null ? ask.DeviceId is null ? "Select a KLANG processor." : "The chosen KLANG processor isn’t set up on this computer."
                    : Gear.KlangControl(device).Problem(device, ask), ask.Text);
            case ConsoleNode.Key:
                var console = Connections.Device(settings.Str("deviceId"));
                var plan = ConsoleNode.Prepare(settings, console, SendsSnippets(console));
                return (plan.Problem, $"{plan.Text}\nto {console?.Name}");
            case WirelessSend.Shure or WirelessSend.Sennheiser: return WirelessSend.Plan(key, settings, Connections.Device(settings.Str("deviceId")));
            case VistaCommand.Key: return VistaCommand.Plan(settings, Connections.Device(settings.Str("selectedDeviceID")));
            case LightAction.Key:
                var light = LightAction.From(settings);
                return (light.Problem ?? (Gear.Lights.Profile(light.ProfileId) is null ? "The selected smart light profile could not be found." : null), light.Text);
            case CompanionAction.Key:
                var press = CompanionAction.From(settings);
                return (CompanionProfile.Choose(Connections.Companions, press.ProfileId).Problem ?? press.Problem, press.Text);
            default:
                var music = MusicAction.From(settings);
                try { music.Command(); }
                catch (MusicException e) { return (e.Message, music.Summary); }
                return (null, music.Summary);
        }
    }

    public async Task<(string? Failure, string Detail)> Send(string key, JsonObject settings, string source = "Automation")
    {
        var (problem, text) = Plan(key, settings);
        if (problem is not null) return (problem, "");
        switch (key)
        {
            case "action.proPresenterTrigger":
                var profile = Connections.ProPresenterFor(settings.Str("profileId"))!;
                try { await ProPresenterCommand.From(settings).Send(settings, Client(profile), default); }
                catch (GearException e) { return ($"{text} failed: {e.Message}", ""); }
                return (null, text);
            case "action.resolumeTrigger": return await Fire(Connections.ResolumeFor(settings.Str("profileId"))!.Endpoint, ResolumeTarget.From(settings));
            case "action.klang": return await ChangeKlang(KlangAction.From(settings), source);
            case ConsoleNode.Key: return await SendToConsole(settings, Connections.Device(settings.Str("deviceId"))!);
            case WirelessSend.Shure or WirelessSend.Sennheiser:
                var receiver = Connections.Device(settings.Str("deviceId"))!;
                try
                {
                    string sent = await WirelessSend.Send(key, settings, receiver, Gear.Network, Runtime.SendHttp, default);
                    if (key == WirelessSend.Shure && WirelessSend.Kind(key, settings) == "setChannelName")
                    {
                        // The receiver may not be on a tile to say its new name itself.
                        var named = WirelessSend.Names(settings, receiver.Channels);
                        foreach (var (channel, name) in named) context.Batteries?.Names.MicNamed(receiver.Id, channel, name);
                        if (named.Count(n => receiver.Hear(n.Channel, n.Name)) > 0) Connections.Put("devices", receiver);
                    }
                    return (null, sent);
                }
                catch (GearException e) { return ($"{receiver.Name}: {e.Message}", ""); }
            case VistaCommand.Key:
                var desk = Connections.Device(settings.Str("selectedDeviceID"))!;
                try { await VistaCommand.Send(settings, desk, Gear.Network, default); }
                catch (GearException e) { return ($"{desk.Name}: {e.Message}", ""); }
                return (null, $"Sent to {desk.Name}");
            case LightAction.Key:
                var lit = LightAction.From(settings);
                return await Gear.Lights.Run(lit, default) is { } wrong ? (wrong, "") : (null, lit.Done(Gear.Lights.Profile(lit.ProfileId)!.ShownName));
            case CompanionAction.Key:
                var pressed = CompanionAction.From(settings);
                var companion = CompanionProfile.Choose(Connections.Companions, pressed.ProfileId).Profile!;
                return await Gear.CompanionQueue.Send(pressed, companion.Endpoint) is { } refused ? (refused, "") : (null, $"{pressed.Done} on {companion.ShownName}");
            default:
                var music = MusicAction.From(settings);
                return (await context.Online.Music(music.App).Perform(music.Command()), text);
        }
    }

    /// <summary>Whether an X32 or M32 gets a plan as snippets rather than cues.</summary>
    public const string SnippetMode = "x32ShowSendMode";
    private bool SendsSnippets(DeviceProfile? device) => device is not null && Connections.Settings(SnippetMode)?.Str(device.Id) == "snippets";

    private async Task<(string? Failure, string Detail)> SendToConsole(JsonObject ask, DeviceProfile device)
    {
        var plan = ConsoleNode.Prepare(ask, device, SendsSnippets(device));
        // A snapshot fires before the messages that change what it recalled.
        var problems = plan.Midi.Select(m => m.Bytes is null ? $"Snapshot {m.Number} is outside 1–509" : Runtime.SendMidi(m.Bytes, m.Port) ? null : $"Couldn’t send {m.Text.ToLowerInvariant()} over MIDI: check the MIDI output").OfType<string>().ToList();
        if (plan.Commands.Count > 0)
        {
            // A channel with a mic's battery level in its name keeps it: "John" goes out as "John 80%".
            var names = context.Batteries?.Names;
            var commands = plan.Commands.Select(c => c is ConsoleCommand.ChannelName n && names is not null ? n with { Name = names.NameToSend(device.Id, n.Channel, n.Name) } : c).ToList();
            var result = await ConsoleCommands.Send(device, commands, Gear.Network, default, Connections.Secret(device.Id), Runtime.SendMidi);
            // Sending may have saved new battery names on it.
            device = Connections.Device(device.Id) ?? device;
            if (result.NewCertificate is { } certificate)
            {
                device.Json["consoleTLSCertificateSHA256"] = certificate;
                Connections.Put("devices", device);
            }
            if (result.Failure is { } failure) problems.Add(failure);
            else Runtime.Sources.KeepConsoleNames(device, plan.Named);
        }
        if (plan.Skipped > 0) problems.Add(plan.Skipped == 1 ? "1 action couldn't be built and was skipped" : $"{plan.Skipped} actions couldn't be built and were skipped");
        return problems.Count > 0 ? (string.Join("; ", problems), "") : (null, $"Sent to {device.Name}");
    }

    public ProPresenterClient Client(ProPresenterProfile profile) => new(profile.Endpoint, Connections.Secret(profile.Id), profile.Transport, Gear.Network);

    private async Task<(string? Failure, string Detail)> Fire(Endpoint endpoint, ResolumeTarget target)
    {
        ResolumeComposition composition;
        try { composition = await Composition(endpoint); }
        catch (GearException) { return ($"Can’t reach Resolume at {endpoint}.", ""); }
        var (path, problem) = target.Find(composition);
        if (path is null) return (problem, "");
        try { await Gear.Network.Send(HttpMethod.Post, endpoint, path, TimeSpan.FromSeconds(2), default); }
        catch (GearException e)
        {
            compositions.Remove(endpoint);
            return ($"Resolume didn’t fire {target.Label}: {e.Message}", "");
        }
        return (null, $"Fired {target.Label}");
    }

    /// <summary>What's in Resolume now. One read does for a second, so a cue that fires several clips doesn't wait for each.</summary>
    public async Task<ResolumeComposition> Composition(Endpoint endpoint)
    {
        if (compositions.TryGetValue(endpoint, out var known) && Gear.Network.Now() - known.At < TimeSpan.FromSeconds(1)) return known.Composition;
        var read = await ResolumeMonitor.Read(endpoint, Gear.Network, default);
        compositions[endpoint] = (Gear.Network.Now(), read);
        return read;
    }

    private DeviceProfile? Processor(KlangAction action) => Connections.Device(action.DeviceId) is { Kind: DeviceProfile.Klang } device ? device : null;

    private async Task<(string? Failure, string Detail)> ChangeKlang(KlangAction action, string source)
    {
        var device = Processor(action)!;
        if (!processors.TryGetValue(device.Id, out var lease))
        {
            if (Gear.HoldKlang(device) is not { } held) return ($"{device.Name} has no address yet. Add it in Settings › External Devices.", "");
            processors[device.Id] = lease = held;
        }
        // The processor drops Relay's cue when Relay leaves, and a change is checked after it's sent, so one that was used stays connected until the dashboard closes.
        used.Add(device.Id);
        var processor = lease.Value;
        for (int i = 0; i < 30 && processor.Phase == KlangPhase.Connecting; i++) await Gear.Network.Wait(TimeSpan.FromMilliseconds(100), default);
        return await Gear.ChangeKlang(device, processor, action, source);
    }

    // What changed

    private void OnTick()
    {
        if (ticks++ % 10 == 0) Match();
        if (!context.IsLive) return;
        ReadPresenters();
        ReadMeters();
        ReadDaws();
        NoteClips();
        if (ticks % 10 == 1) CheckWireless();
    }

    /// <summary>Connects to what the linked triggers and the KLANG actions need, and lets go of the rest.</summary>
    private void Match()
    {
        bool live = context.IsLive && context.File() is not null;
        IReadOnlyList<(string Node, JsonObject Settings)> Watched(string kind) => live ? Runtime.Watching(kind) : [];

        // KLANG. A mix has to be read before it can be changed, so what may be asked for is followed ahead of time.
        var wanted = live ? Runtime.Actions("action.klang").Concat(ButtonActions("klang")).Select(KlangAction.From).Select(a => (Action: a, Device: Processor(a)))
            .Where(a => a.Device is { } d && Gear.KlangControl(d).Problem(d, a.Action) is null).Select(a => a.Device!)
            .Concat(Connections.Devices.Where(d => d.Kind == DeviceProfile.Klang && context.Values.Uses($"klang_{d.Name}"))).DistinctBy(d => d.Id).ToList() : [];
        Release(processors, id => used.Contains(id) || wanted.Any(d => Json.SameId(d.Id, id)));
        foreach (var device in wanted)
            if (!processors.ContainsKey(device.Id) && Gear.HoldKlang(device) is { } lease) processors[device.Id] = lease;

        // Wireless
        IReadOnlyList<DeviceProfile> Receivers(string kind, bool isShure, string device) => [.. Watched(kind).Select(t => WirelessTrigger.From(t.Settings, isShure)).Where(t => t.IsReady)
            .Select(t => t.DeviceId).Concat(live ? context.Values.Receivers : []).Select(Connections.Device).OfType<DeviceProfile>().Where(d => d.Kind == device).DistinctBy(d => d.Id)];
        var wantedShure = Receivers("moduleGroup.shure", true, DeviceProfile.Shure);
        foreach (string id in shure.Keys.Where(id => !wantedShure.Any(d => Json.SameId(d.Id, id))).ToList())
        {
            shure.Remove(id, out var gone);
            gone.Lease.Value.Want(this, null);
            gone.Lease.Dispose();
        }
        foreach (var device in wantedShure)
        {
            if (shure.ContainsKey(device.Id) || Gear.HoldShure(device) is not { } lease) continue;
            lease.Value.Want(this, 100);
            shure[device.Id] = (device, lease);
        }
        var wantedSennheiser = Receivers("moduleGroup.sennheiser", false, DeviceProfile.Sennheiser);
        foreach (string id in sennheiser.Keys.Where(id => !wantedSennheiser.Any(d => Json.SameId(d.Id, id))).ToList())
        {
            sennheiser.Remove(id, out var gone);
            gone.Lease.Dispose();
        }
        foreach (var device in wantedSennheiser)
            if (!sennheiser.ContainsKey(device.Id) && Gear.HoldSennheiser(device) is { } lease) sennheiser[device.Id] = (device, lease);

        // ProPresenter
        var keys = new Dictionary<string, ProPresenterMonitor.Key>(StringComparer.OrdinalIgnoreCase);
        foreach (var (node, settings) in Watched("moduleGroup.proPresenterTrigger"))
            if (Connections.ProPresenterFor(settings.Str("profileId")) is { } profile)
                keys[node] = new(profile.Endpoint, Connections.Secret(profile.Id), profile.Transport, ProPresenterChanges.Feed(settings.Str("event")), Gear.ProPresenterInterval);
        Release(presenters, keys.ContainsValue);
        foreach (var key in keys.Values)
            if (!presenters.ContainsKey(key)) presenters[key] = Gear.ProPresenter.Hold(key);
        foreach (string node in presented.Keys.Where(n => !keys.TryGetValue(n, out var key) || key != presented[n].Key).ToList()) presented.Remove(node);
        foreach (var (node, key) in keys)
            if (!presented.ContainsKey(node)) presented[node] = (key, default, new());

        // Music
        var apps = Watched("moduleGroup.musicPlayer").Select(t => MusicApps.From(t.Settings.Str("app"))).ToHashSet();
        Release(players, apps.Contains);
        foreach (var app in apps)
            if (!players.ContainsKey(app)) players[app] = context.Online.Music(app).Watch();

        // Timecode
        timecodeTriggers = Watched("moduleGroup.timecodeTrigger");
        var sources = timecodeTriggers.Select(t => Source(t.Settings)).ToHashSet();
        Release(timecodes, sources.Contains);
        foreach (int source in sources)
            if (!timecodes.ContainsKey(source)) timecodes[source] = context.Timecodes.HoldMidi(source == -1 ? null : source);
        foreach (string gone in timecodeBefore.Keys.Where(n => !timecodeTriggers.Any(t => TimecodeKey(t.Node, t.Settings) == n)).ToList()) timecodeBefore.Remove(gone);
        timecodeTimer.IsEnabled = timecodeTriggers.Count > 0;

        dawTriggers = Watched("moduleGroup.dawTransportTrigger");
        if (dawTriggers.Count == 0) phases.Clear();
        hasMeters = Watched("moduleGroup.dbThreshold").Count > 0;
        if (!hasMeters) measured.Clear();
    }

    /// <summary>The settings of one kind of command in every Button tile.</summary>
    private IEnumerable<JsonObject> ButtonActions(string kind) =>
        from module in (context.File()?.Tabs ?? []).SelectMany(t => t.Tiles).SelectMany(t => t.Modules)
        where module.Type == "button"
        from button in module.Settings.Arr("buttons")?.OfType<JsonObject>() ?? []
        from action in button.Arr("actions")?.OfType<JsonObject>() ?? []
        where action.Obj("action")?.Str("type") == kind
        select action.Obj("action")!.Obj(kind) ?? [];

    private static void Release<TKey, T>(Dictionary<TKey, T> held, Func<TKey, bool> isWanted) where TKey : notnull where T : IDisposable
    {
        foreach (var key in held.Keys.Where(k => !isWanted(k)).ToList())
        {
            held.Remove(key, out var gone);
            gone!.Dispose();
        }
    }

    private void ReadPresenters()
    {
        foreach (var (node, settings) in presented.Count == 0 ? [] : Runtime.Watching("moduleGroup.proPresenterTrigger"))
        {
            // Through an error the last good look stays, so a reconnect only reports what's really different.
            if (!presented.TryGetValue(node, out var before) || !presenters.TryGetValue(before.Key, out var lease) || lease.Value.SucceededAt is not { } at || at == before.At) continue;
            var now = lease.Value.State;
            presented[node] = (before.Key, at, now);
            // The first look only learns what's there.
            if (before.At == default) continue;
            foreach (var (name, number) in ProPresenterChanges.Between(before.State, now, settings.Str("event")))
                if (ProPresenterChanges.Passes(settings.Str("filter"), name)) _ = Runtime.Happened(node, "proPresenter", name, number);
        }
    }

    private void ReadMeters()
    {
        if (!hasMeters || context.File() is not { } file) return;
        foreach (var module in file.Tabs.Where(t => !t.IsMirror).SelectMany(t => t.Tiles).SelectMany(t => t.Modules).Where(m => m.Type == "dbReader"))
        {
            var meter = context.Meters[module.Id];
            if (measured.TryGetValue(module.Id, out int seen) && seen == meter.Version || meter.IsLost || meter.Latest is not { } sample) continue;
            measured[module.Id] = meter.Version;
            _ = Runtime.Measured(module.Id, sample);
        }
    }

    private void ReadDaws()
    {
        if (dawTriggers.Count == 0 || context.File() is not { } file) return;
        foreach (var module in file.Tabs.SelectMany(t => t.Tiles).SelectMany(t => t.Modules).Where(m => m.Type == "dawTransport"))
        {
            // Not known until the DAW lights something.
            if (context.Daws.Running(module.Id)?.Phase is not { } now) continue;
            bool known = phases.TryGetValue(module.Id, out var before);
            phases[module.Id] = now;
            if (!known) continue;
            foreach (string what in DawStatus.Events(before, now))
                foreach (var (node, settings) in dawTriggers)
                    if ((settings.Str("event") ?? "playStarted") == what && (settings.Str("moduleID") is not { } chosen || Json.SameId(chosen, module.Id)))
                        _ = Runtime.Happened(node, "dawTransport", now.ToString());
        }
    }

    private void OnMusic(MusicApp app, MusicEvent what, string song)
    {
        if (!players.ContainsKey(app)) return;
        string name = what switch { MusicEvent.TrackChanged => "trackChanged", MusicEvent.Started => "started", MusicEvent.Paused => "paused", _ => "quit" };
        foreach (var (node, settings) in Runtime.Watching("moduleGroup.musicPlayer"))
            if (MusicApps.From(settings.Str("app")) == app && (settings.Str("event") ?? "trackChanged") == name) _ = Runtime.Happened(node, "musicPlayer", song);
    }

    private static int Source(JsonObject settings) => settings.Int("sourceID") ?? -1;

    // Another cue or input starts fresh.
    private static string TimecodeKey(string node, JsonObject settings) => $"{node} {Source(settings)} {settings.Str("event")} {settings.Str("timecode")}";

    private void ReadTimecode()
    {
        foreach (var (node, settings) in timecodeTriggers)
        {
            if (!timecodes.TryGetValue(Source(settings), out var lease)) continue;
            string key = TimecodeKey(node, settings);
            var now = lease.Value.Read();
            bool fires = TimecodeTrigger.Fires(settings, timecodeBefore.GetValueOrDefault(key), now);
            timecodeBefore[key] = now;
            if (fires) _ = Runtime.Happened(node, "timecode", now.Text);
        }
    }

    // Wireless

    private void NoteClips()
    {
        if (shure.Count == 0) return;
        var now = Gear.Network.Now();
        foreach (var (id, (_, lease)) in shure)
            foreach (var channel in lease.Value.State.Channels)
                if (channel.Clip) clipped[(id, channel.Number)] = now;
    }

    private void CheckWireless()
    {
        var watched = new List<(string, WirelessTrigger)>();
        foreach (var (node, settings) in Runtime.Watching("moduleGroup.shure")) watched.Add((node, WirelessTrigger.From(settings, true)));
        foreach (var (node, settings) in Runtime.Watching("moduleGroup.sennheiser")) watched.Add((node, WirelessTrigger.From(settings, false)));
        foreach (var (node, text, number) in wireless.Check(watched, Gear.Network.Now(), Receiver))
            _ = Runtime.Happened(node, watched.First(w => w.Item1 == node).Item2.IsShure ? "shure" : "sennheiser", text, number, 0);
    }

    /// <summary>A receiver as triggers see it, or null for one that isn't being followed.</summary>
    public WirelessReceiver? Receiver(string id)
    {
        var now = Gear.Network.Now();
        if (shure.TryGetValue(id, out var s))
        {
            var receiver = s.Lease.Value;
            return new(s.Device.Name, receiver.IsConnected && now - receiver.HeardAt < ShureQuiet, [.. receiver.State.Channels.Select(c => new TriggerReading(c.Number,
                c.Name ?? s.Device.ChannelName(c.Number) ?? $"CH {c.Number}", c.BatteryPercent, c.RfBars, c.LevelNow(now), clipped.TryGetValue((id, c.Number), out var at) && now - at < ClipLasts,
                c.IsOn(now) == true, c.Status.Interference, c.Status.EncryptionMismatch))]);
        }
        if (!sennheiser.TryGetValue(id, out var e)) return null;
        bool isSpectera = e.Device.Model?.Id == SennheiserModels.Spectera;
        return new(e.Device.Name, isSpectera ? e.Lease.Value.IsConnected : now - e.Lease.Value.HeardAt < SennheiserQuiet,
            [.. e.Lease.Value.State.Channels.Select(c => new TriggerReading(c.Number, c.Name ?? $"CH {c.Number}", c.Battery, c.Rf, c.Audio, IsOn: c.Battery is not null && c.Rf >= 0.05))],
            isSpectera ? SpecteraDrop : 5);
    }

    /// <summary>For when the dashboard closes.</summary>
    public void Clear()
    {
        used.Clear();
        Release(processors, _ => false);
        foreach (var (_, lease) in shure.Values)
        {
            lease.Value.Want(this, null);
            lease.Dispose();
        }
        shure.Clear();
        foreach (var (_, lease) in sennheiser.Values) lease.Dispose();
        sennheiser.Clear();
        Release(presenters, _ => false);
        Release(players, _ => false);
        Release(timecodes, _ => false);
        timecodeTimer.Stop();
        (timecodeTriggers, dawTriggers, hasMeters) = ([], [], false);
        presented.Clear();
        timecodeBefore.Clear();
        phases.Clear();
        measured.Clear();
        clipped.Clear();
        compositions.Clear();
    }

    public void Dispose()
    {
        context.Tick -= OnTick;
        Clear();
    }
}
