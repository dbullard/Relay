using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Daw;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.SharedValues;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>
/// Keeps this computer's Shared Values up to date with everything Relay is connected to. It only opens
/// connections of its own in Live Mode, and only for values that something uses.
/// </summary>
public sealed class LiveValues : IDisposable
{
    private static readonly TimeSpan CleanAfter = TimeSpan.FromMinutes(5), CleanEvery = TimeSpan.FromHours(1);

    private readonly ModuleContext context;
    private readonly DashboardSession session;
    private readonly Dictionary<(string Type, string Plan), IDisposable> plans = [];
    private readonly Dictionary<MusicApp, IDisposable> players = [];
    private readonly Dictionary<string, (string Reads, CompanionReader Reader)> companions = new(StringComparer.OrdinalIgnoreCase);
    private IDisposable? timecode;
    private HashSet<string>? mentioned;
    private int ticks, membership = -1;
    private DateTime cleanAt = DateTime.UtcNow + CleanAfter;

    public LiveValues(ModuleContext context, DashboardSession session, SharedValueStore store)
    {
        (this.context, this.session, Store) = (context, session, store);
        store.IsFollowed = _ => session.IsLive;
        context.Tick += OnTick;
        session.Changed += OnChanged;
    }

    public SharedValueStore Store { get; }
    private Gear Gear => context.Gear;
    private Connections Connections => Gear.Connections;

    /// <summary>The receivers whose values something uses.</summary>
    public IReadOnlySet<string> Receivers { get; private set; } = new HashSet<string>();

    /// <summary>The KLANG processors and Companion connections whose values something uses, by the start of their names.</summary>
    public bool Uses(string prefix) => Mentioned.Any(n => n.StartsWith(SharedValue.Normalize(prefix) + "_", StringComparison.Ordinal));

    /// <summary>The whole dashboard as text, to see which values it uses.</summary>
    public string Document => session.File?.Root.ToJsonString() ?? "";

    private HashSet<string> Mentioned
    {
        get
        {
            if (mentioned is not null && membership == Store.Membership) return mentioned;
            membership = Store.Membership;
            return mentioned = Store.Mentioned(Document);
        }
    }

    private void OnChanged(SessionChange change) => mentioned = null;

    private void OnTick()
    {
        // Wireless twice a second, and the rest once.
        if (++ticks % 5 != 0) return;
        if (ticks % 10 == 0) Update();
        else SyncWireless();
    }

    public void Update()
    {
        MatchConnections();
        Store.Sync(Everything(), DateTime.Now);
        Store.SuggestWireless(Connections.Devices.Where(d => d.Kind is DeviceProfile.Shure or DeviceProfile.Sennheiser)
            .Select(d => (d.Id, d.Name, d.Kind == DeviceProfile.Shure, d.Channels, (Func<int, string?>)(n => Gear.HeardName(d, n)))));
        SyncWireless();
        if (DateTime.UtcNow < cleanAt) return;
        cleanAt = DateTime.UtcNow + CleanEvery;
        if (Store.Unused(Document, false, DateTime.Now) is { Count: > 0 } unused) Store.Delete(unused);
    }

    private void SyncWireless() => Store.SyncWireless((device, channel) =>
    {
        if (!session.IsLive || context.GearAutomation.Receiver(device) is not { } receiver) return null;
        var reading = receiver.Channels.FirstOrDefault(c => c.Channel == channel);
        return (reading?.Battery, reading?.Rf, reading?.Audio, receiver.IsConnected);
    }, DateTime.Now);

    private void MatchConnections()
    {
        bool live = session.IsLive && session.File is not null;
        Receivers = Store.Values.Where(v => v.Binding is ValueBinding.Wireless && (!v.IsSuggested || Mentioned.Contains(v.Name))).Select(v => ((ValueBinding.Wireless)v.Binding).DeviceId).ToHashSet();

        // These were each chosen in Settings, so they're read in Edit Mode too, as on the Mac.
        var reading = session.File is null ? [] : Connections.Companions.Where(p => p.IsEnabled && p.Watched.Count > 0).ToDictionary(p => p.Id, p => (Profile: p, Reads: $"{p.Endpoint} {p.Json["watchedValues"]!.ToJsonString()}"), StringComparer.OrdinalIgnoreCase);
        foreach (string id in companions.Keys.Where(k => reading.GetValueOrDefault(k).Reads != companions[k].Reads).ToList())
        {
            companions.Remove(id, out var gone);
            gone.Reader.Dispose();
        }
        foreach (var (id, (profile, reads)) in reading) if (!companions.ContainsKey(id)) companions[id] = (reads, new(profile.Endpoint, profile.Watched, Gear.Network));

        var wantedPlans = new HashSet<(string, string)>();
        if (live && context.Planning.IsSignedIn)
            foreach (var tab in session.File!.Tabs.Where(t => Uses($"planning_center_{t.Name}_live")))
                if (tab.Json.Str("serviceTypeID")?.Trim() is { Length: > 0 } type && tab.Json.Str("planID")?.Trim() is { Length: > 0 } plan) wantedPlans.Add((type, plan));
        Match(plans, wantedPlans, p => context.Planning.Live.Follow(p.Item1, p.Item2));
        Match(players, live ? GearForms.Players.Where(a => Uses(Prefix(a))).ToHashSet() : [], a => context.Online.Music(a).Watch());

        if (live && Mentioned.Any(n => n.StartsWith("timecode_midi", StringComparison.Ordinal))) timecode ??= context.Timecodes.HoldMidi(null);
        else
        {
            timecode?.Dispose();
            timecode = null;
        }
    }

    private static void Match<T>(Dictionary<T, IDisposable> held, HashSet<T> wanted, Func<T, IDisposable> hold) where T : notnull
    {
        foreach (var key in held.Keys.Where(k => !wanted.Contains(k)).ToList())
        {
            held.Remove(key, out var gone);
            gone!.Dispose();
        }
        foreach (var key in wanted) if (!held.ContainsKey(key)) held[key] = hold(key);
    }

    private static string Prefix(MusicApp app) => app switch { MusicApp.AppleMusic => "apple_music", MusicApp.SpotifyAccount => "spotify_account", _ => "spotify" };

    private static ValueStatus When(bool isConnected) => isConnected ? ValueStatus.Live : ValueStatus.Disconnected;

    private IEnumerable<Observation> Everything()
    {
        var all = ValueCatalog.Clock(new DateTimeOffset(context.Now()), Connections.Settings(ValueCatalog.Formats));
        foreach (var tab in session.File?.Tabs ?? [])
        {
            all = all.Concat(ValueCatalog.Tab(tab, group => context.Link?.Group(group) is not { HostIsVisible: true }));
            if (context.Planning.Live.Get(tab.Json.Str("serviceTypeID")?.Trim(), tab.Json.Str("planID")?.Trim()) is { State: { } state } live)
                all = all.Concat(ValueCatalog.Live(tab, state, live.Outline, live.Error is null, context.Planning.Now() + context.Planning.Client.ClockOffset));
        }
        foreach (var device in Connections.Devices) all = all.Concat(ValueCatalog.Device(device, context.Automations.Runtime.Sources.ConsoleNames(device)));
        foreach (var module in (session.File?.Tabs ?? []).SelectMany(t => t.Tiles).SelectMany(t => t.Modules)) all = all.Concat(Module(module));
        foreach (var profile in Connections.Companions) if (companions.TryGetValue(profile.Id, out var companion)) all = all.Concat(companion.Reader.Observe(profile));
        return all.Concat(Receiving()).Concat(Klang()).Concat(GearForms.Players.SelectMany(Music)).Concat(MidiTimecode());
    }

    private IEnumerable<Observation> Module(ModuleModel module)
    {
        string id = ValueCatalog.Key(module.Id), start = id[..Math.Min(8, id.Length)];
        switch (module.Type)
        {
            case "proPresenter":
                var settings = ProPresenterSettings.From(module);
                if (Connections.ProPresenterFor(settings.ProfileId) is not { } profile || Gear.ProPresenter.Peek(new(profile.Endpoint, Connections.Secret(profile.Id), profile.Transport, settings.Feed,
                    settings.Interval ?? Gear.ProPresenterInterval)) is not { } monitor) return [];
                return ProPresenter($"propresenter:{id}:", $"propresenter_{start}_", monitor.State, monitor is { SucceededAt: not null, Error: null });
            case "liveTranscription":
                var heard = context.Transcripts[module.Id];
                Observation level = new($"transcription:{id}:input_level", $"transcription_{start}_input_level", ValuePayload.Of(heard.Level));
                return heard.Transcript.Lines.Count == 0 ? [level] : heard.Transcript.Lines[^1] is var line ?
                [
                    new($"transcription:{id}:text", $"transcription_{start}_latest_text", ValuePayload.Of(line.Text)), new($"transcription:{id}:source", $"transcription_{start}_source", ValuePayload.Of(line.Source)),
                    new($"transcription:{id}:final", $"transcription_{start}_is_final", ValuePayload.Of(line.IsFinal)), level,
                ] : [];
            case "dawTransport" or "proToolsTransport":
                if (context.Daws.Running(module.Id) is not { Phase: { } phase } daw) return [];
                var report = daw.Report();
                var status = When(report.Link is DawLink.Connected or DawLink.Paused);
                string key = $"daw:{id}:", name = $"daw_{start}_";
                List<Observation> found =
                [
                    new(key + "state", name + "state", ValuePayload.Of(phase.ToString().ToLowerInvariant()), status), new(key + "playing", name + "playing", ValuePayload.Of(phase != DawPhase.Stopped), status),
                    new(key + "recording", name + "recording", ValuePayload.Of(phase == DawPhase.Recording), status),
                ];
                if (report.Counter.Any(char.IsDigit)) found.Add(new(key + "counter", name + "counter", ValuePayload.Of(report.Counter), status));
                return found;
            default: return [];
        }
    }

    private static IEnumerable<Observation> ProPresenter(string key, string name, ProPresenterState now, bool isConnected)
    {
        yield return new(key + "connected", name + "connected", ValuePayload.Of(isConnected));
        var status = When(isConnected);
        if (now.Presentation is { Length: > 0 } presentation) yield return new(key + "presentation", name + "presentation", ValuePayload.Of(presentation), status);
        if (now.Slide is { } slide) yield return new(key + "slide_number", name + "slide_number", ValuePayload.Of(slide + 1.0), status);
        if (now.Total is { } total) yield return new(key + "slide_total", name + "slide_total", ValuePayload.Of((double)total), status);
        if (now.Text is { Length: > 0 } text) yield return new(key + "slide_text", name + "slide_text", ValuePayload.Of(text), status);
        if (now.GroupOf(now.Slide)?.Name is { Length: > 0 } group) yield return new(key + "group", name + "group", ValuePayload.Of(group), status);
    }

    /// <summary>Whether the receivers and Resolume computers Relay is connected to answer.</summary>
    private IEnumerable<Observation> Receiving()
    {
        foreach (var profile in Connections.Resolume)
            if (Gear.Resolume.Running.Where(m => m.Endpoint == profile.Endpoint && m.Health != GearHealth.Connecting).ToList() is { Count: > 0 } monitors)
                yield return new($"integration:{ValueCatalog.Key(profile.Id)}:resolume_online", $"integration_{profile.Name}_online", ValuePayload.Of(monitors.Any(m => m.Health == GearHealth.Live)));
        foreach (var device in Connections.Devices.Where(d => d.Kind is DeviceProfile.Shure or DeviceProfile.Sennheiser))
            if (context.GearAutomation.Receiver(device.Id) is { } receiver)
                yield return new($"integration:{ValueCatalog.Key(device.Id)}:{(device.Kind == DeviceProfile.Shure ? "shure" : "sennheiser")}_online", $"integration_{device.Name}_online", ValuePayload.Of(receiver.IsConnected));
    }

    /// <summary>Everything the KLANG processors Relay is connected to say, by numbers that stay when a mix is renamed.</summary>
    private IEnumerable<Observation> Klang()
    {
        foreach (var device in Connections.Devices.Where(d => d.Kind == DeviceProfile.Klang))
        {
            if (Gear.Klang.Peek(device.Endpoint with { Port = 9110 }) is not { } processor) continue;
            bool isOnline = processor.Phase == KlangPhase.Online;
            string id = ValueCatalog.Key(device.Id), key = $"klang:{id}:", name = $"klang_{device.Name}_";
            var status = When(isOnline);
            if (processor.Phase != KlangPhase.Connecting) yield return new($"integration:{id}:klang_online", $"integration_{device.Name}_online", ValuePayload.Of(isOnline));
            yield return new(key + "connected", name + "connected", ValuePayload.Of(isOnline));
            if (processor.Unit is { Name.Length: > 0 } unit) yield return new(key + "unit_name", name + "unit_name", ValuePayload.Of(unit.Name), status);
            if (processor.Unit is { Kos.Length: > 0 } system) yield return new(key + "kos", name + "kos", ValuePayload.Of(system.Kos), status);
            foreach (var (number, mix) in processor.States)
            {
                string mixKey = $"{key}mix:{number}:", mixName = $"{name}mix_{number}_";
                if (processor.Mixes.GetValueOrDefault(number) is { Length: > 0 } called) yield return new(mixKey + "name", mixName + "name", ValuePayload.Of(called), status);
                if (mix.OutputDb is { } level) yield return new(mixKey + "output_level_db", mixName + "output_level_db", ValuePayload.Of(level), status);
                if (isOnline && processor.Frame?.Levels is { } levels && number <= levels.Length) yield return new(mixKey + "meter_db", mixName + "meter_db", ValuePayload.Of(Math.Round((double)levels[number - 1], 1)));
                if (mix.Channels.Count == 0) continue;
                yield return new(mixKey + "muted_count", mixName + "muted_count", ValuePayload.Of((double)mix.Muted), status);
                foreach (var channel in mix.Channels.Values.Where(c => c.IsVisible))
                {
                    yield return new($"{mixKey}input:{channel.Input}:gain_db", $"{mixName}input_{channel.Input}_gain_db", ValuePayload.Of(Math.Round(channel.GainDb, 1)), status);
                    yield return new($"{mixKey}input:{channel.Input}:muted", $"{mixName}input_{channel.Input}_muted", ValuePayload.Of(channel.IsMuted), status);
                }
            }
            foreach (var (input, called) in processor.InputNames) yield return new($"{key}input:{input}:name", $"{name}input_{input}_name", ValuePayload.Of(called), status);
        }
    }

    private IEnumerable<Observation> Music(MusicApp app)
    {
        var now = context.Online.Music(app).Snapshot;
        bool isReady = now.State == MusicState.Ready;
        string key = $"music:{app.Raw()}:", name = Prefix(app) + "_";
        // Values for a player nobody uses would only be in the way.
        if (!isReady && !players.ContainsKey(app)) yield break;
        var status = When(isReady);
        yield return new(key + "connected", name + "connected", ValuePayload.Of(isReady));
        yield return new(key + "playing", name + "playing", ValuePayload.Of(now.IsPlaying), status);
        yield return new(key + "state", name + "state", ValuePayload.Of(isReady ? now.Playback.ToString().ToLowerInvariant() : "unavailable"), status);
        if (now.Volume is { } volume) yield return new(key + "volume", name + "volume", ValuePayload.Of((double)volume), status);
        if (now.Track is { } track)
        {
            yield return new(key + "title", name + "title", ValuePayload.Of(track.Title), status);
            yield return new(key + "artist", name + "artist", ValuePayload.Of(track.Artist), status);
            yield return new(key + "album", name + "album", ValuePayload.Of(track.Album), status);
            yield return new(key + "now_playing", name + "now_playing", ValuePayload.Of(track.Summary), status);
        }
        if (now.ContextName is { Length: > 0 } from) yield return new(key + "playing_from", name + "playing_from", ValuePayload.Of(from), status);
    }

    private IEnumerable<Observation> MidiTimecode()
    {
        // -1 is any input.
        if (context.Timecodes.Midi.Peek(-1)?.Read() is not { Text: { } text, Rate: { } rate } reading) yield break;
        var status = When(reading.Status is TimecodeStatus.Locked or TimecodeStatus.Stopped);
        yield return new("timecode:midi:value", "timecode_midi", ValuePayload.Of(text), status);
        yield return new("timecode:midi:running", "timecode_midi_running", ValuePayload.Of(reading.Status == TimecodeStatus.Locked), status);
        yield return new("timecode:midi:seconds", "timecode_midi_seconds", ValuePayload.Of(Math.Round(reading.Position / rate.Numbers, 2)), status);
    }

    /// <summary>What a Companion's chosen values say now, for Settings.</summary>
    public CompanionReader? Companion(string id) => companions.GetValueOrDefault(id).Reader;

    public void SetClockFormat(string key, ClockFormat format)
    {
        Connections.EditSettings(ValueCatalog.Formats, all => all[key] = format.ToJson());
        Update();
    }

    public ClockFormat? ClockFormatOf(string key) => ClockFormat.From(Connections.Settings(ValueCatalog.Formats)?.Obj(key));

    public void Dispose()
    {
        context.Tick -= OnTick;
        session.Changed -= OnChanged;
        Match(plans, [], _ => null!);
        Match(players, [], _ => null!);
        foreach (var (_, reader) in companions.Values) reader.Dispose();
        companions.Clear();
        timecode?.Dispose();
        Store.Save();
    }
}
