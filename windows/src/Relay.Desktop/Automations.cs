using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.SharedValues;

namespace Relay.Desktop;

/// <summary>
/// The open dashboard's automations, joined to everything that can set them off: the clock, OSC, MIDI and
/// Planning Center. Ports are only opened while an automation needs them.
/// </summary>
public sealed class Automations : IDisposable
{
    public const int UsualOscPort = 8000;

    private readonly PlanningCenter planning;
    private readonly AppSettings settings;
    private readonly DispatcherTimer second = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly Dictionary<(string Type, string Plan), Followed> followed = [];
    private readonly Dictionary<string, DateTimeOffset?> loaded = [];
    private readonly Dictionary<int, (int Count, DateTime Last)> oscSeen = [];
    private readonly OscInput osc;
    private IDisposable? midiListener;
    private int seconds;

    /// <summary>A plan whose LIVE is checked for an automation, and where LIVE was at the last look.</summary>
    private sealed class Followed(IDisposable following)
    {
        public IDisposable Following { get; } = following;
        public bool Seen { get; set; }
        public string? Item { get; set; }
        public DateTimeOffset? StartedAt { get; set; }
        /// <summary>When the item it's on runs out, by this computer's clock. Null once told, or when it had already run out.</summary>
        public DateTimeOffset? Ends { get; set; }
    }

    public Automations(DashboardSession session, PlanningCenter planning, AppSettings settings, IAutomationHost host, IMidiPorts midi, IAutomationOutput output,
        Gear gear, AutomationRuntime? runtime = null, Relay.Core.SharedValues.SharedValueStore? values = null)
    {
        (Session, this.planning, this.settings, Midi, Gear) = (session, planning, settings, midi, gear);
        Runtime = runtime ?? new AutomationRuntime(session, output, host, null, values);
        (Runtime.Sources.Connections, Runtime.Sources.WirelessName) = (() => gear.Connections, gear.HeardName);
        Runtime.HoldsWhenNotLive = settings.HoldsAutomationsWhenNotLive;
        Buttons = new ButtonPresses(session, Runtime);
        session.Opened += Buttons.Clear;
        osc = new OscInput(OnOsc);
        second.Tick += (_, _) => OnSecond();
        second.Start();
        session.Changed += _ => MatchInputs();
        // A variable that follows an OSC address needs the port open too.
        int membership = -1;
        Runtime.Sources.Values.Changed += () =>
        {
            if (membership == Runtime.Sources.Values.Membership) return;
            membership = Runtime.Sources.Values.Membership;
            MatchInputs();
        };
        planning.Changed += OnPlan;
        planning.Live.Changed += OnLive;
        MatchInputs();
    }

    /// <summary>Joins the transcripts of Live Transcription tiles to Word Trigger nodes.</summary>
    public void HearWords(Transcripts transcripts) => transcripts.Heard += (module, line) => _ = Runtime.Said(module, line);

    public DashboardSession Session { get; }
    public AutomationRuntime Runtime { get; }
    public IMidiPorts Midi { get; }
    public Gear Gear { get; }
    public ButtonPresses Buttons { get; }

    /// <summary>Once a second, for what a card shows that goes out of date by itself.</summary>
    public event Action? Second;

    public int OscPort => settings.OscListenPort;
    public bool IsOscOpen => osc.IsListening(OscPort);
    public bool IsMidiOpen => midiListener is not null;
    public bool IsOscRefused(int port) => osc.IsRefused(port);
    public (int Count, DateTime Last)? OscSeen(int port) => oscSeen.TryGetValue(port, out var seen) ? seen : null;
    public (int Count, DateTime Last)? MidiSeen { get; private set; }

    /// <summary>An OSC or MIDI message came in, whether or not anything used it.</summary>
    public event Action? Heard;

    public void SetOscPort(int port)
    {
        settings.OscListenPort = port;
        settings.Save();
        MatchInputs();
    }

    public void SetHoldsWhenNotLive(bool holds)
    {
        Runtime.HoldsWhenNotLive = settings.HoldsAutomationsWhenNotLive = holds;
        settings.Save();
    }

    public void SetMidiInput(bool on)
    {
        settings.MidiInput = on;
        settings.Save();
        MatchInputs();
    }

    public bool ListensToMidi => settings.MidiInput;

    // Inputs

    private bool Uses(string kind) => Session.File is { } file && AutomationBoards.Running(file).Any(b => b.Graph.Nodes.Values.Any(n => n.Kind.Key == kind));

    private void MatchInputs()
    {
        var ports = new HashSet<int>(Runtime.OscPorts);
        if (Uses("moduleGroup.oscReceive") || Session.File is not null && Runtime.Sources.Values.Values.Any(v => v.Binding is ValueBinding.Osc)) ports.Add(OscPort);
        osc.Listen(ports);

        bool wantsMidi = settings.MidiInput && Uses("moduleGroup.midiReceive");
        if (wantsMidi) midiListener ??= Midi.Listen(OnMidi);
        else
        {
            midiListener?.Dispose();
            midiListener = null;
        }
        FollowLive();
    }

    private void OnOsc(OscMessage message, int port)
    {
        oscSeen[port] = (oscSeen.GetValueOrDefault(port).Count + 1, DateTime.Now);
        Heard?.Invoke();
        _ = Runtime.Osc(message, port, port == OscPort);
    }

    private void OnMidi(string source, byte[] message, TimeSpan ago)
    {
        // Clock and active sensing arrive many times a second and no trigger uses them.
        if (message[0] is 0xF8 or 0xFE) return;
        MidiSeen = ((MidiSeen?.Count ?? 0) + 1, DateTime.Now);
        Heard?.Invoke();
        _ = Runtime.MidiReceived(message);
    }

    private void OnSecond()
    {
        _ = Runtime.Tick();
        CheckOverruns();
        Second?.Invoke();
        if (++seconds % 5 != 0) return;
        Midi.Refresh();
        // A port another program had may be free now.
        MatchInputs();
    }

    // Planning Center

    private void OnPlan()
    {
        if (Session.File is not { } file) return;
        foreach (var tab in file.Tabs.Where(t => !t.IsMirror && PlanningCenter.IsConfigured(t)))
        {
            string key = PcoSnapshot.Key(tab.Json);
            if (planning.StatusOf(tab) is not { SucceededAt: { } at } || loaded.TryGetValue(key, out var last) && last == at) continue;
            loaded[key] = at;
            _ = Runtime.PlanUpdated(PlanTitles(tab));
        }
        FollowLive();
    }

    public static IReadOnlyList<string> PlanTitles(TabModel tab) =>
        [.. (tab.Json.Arr("pcoCachedRundownRows") ?? []).OfType<System.Text.Json.Nodes.JsonObject>().Select(r => r.Str("title")).Where(t => !string.IsNullOrWhiteSpace(t)).Distinct()!];

    /// <summary>Checks LIVE for each tab's plan while a Planning Center trigger waits for it.</summary>
    private void FollowLive()
    {
        var wanted = new HashSet<(string, string)>();
        if (planning.IsSignedIn && Session.File is { } file && Runtime.WantsLive)
            foreach (var tab in file.Tabs.Where(t => !t.IsMirror))
                if (tab.Json.Str("serviceTypeID")?.Trim() is { Length: > 0 } type && tab.Json.Str("planID")?.Trim() is { Length: > 0 } plan) wanted.Add((type, plan));
        foreach (var gone in followed.Keys.Where(k => !wanted.Contains(k)).ToList())
        {
            followed.Remove(gone, out var old);
            old!.Following.Dispose();
        }
        foreach (var (type, plan) in wanted)
            if (!followed.ContainsKey((type, plan))) followed[(type, plan)] = new(planning.Live.Follow(type, plan));
    }

    private void OnLive()
    {
        foreach (var ((type, plan), last) in followed.ToList())
        {
            if (planning.Live.Get(type, plan) is not { Error: null, State: { } state } live) continue;
            string? before = last.Item;
            bool moved = state.ItemId != before || state.StartedAt != last.StartedAt;
            (last.Item, last.StartedAt) = (state.ItemId, state.StartedAt);
            var item = live.Outline?.Find(state.ItemId);
            if (moved || !last.Seen)
            {
                int length = item?.Length ?? state.ItemTimeLength ?? 0;
                var ends = state.ItemId is null || length <= 0 ? null : state.StartedAt?.AddSeconds(length) - planning.Client.ClockOffset;
                // One that had run out before Relay looked isn't news.
                last.Ends = ends > planning.Now().AddSeconds(-1) ? ends : null;
            }
            // The first look only learns where LIVE is. Nothing moved.
            if (last.Seen && state.ItemId is not null && state.ItemId != before) _ = Runtime.LiveItem(item?.Title ?? "", false);
            last.Seen = true;
        }
    }

    private void CheckOverruns()
    {
        foreach (var ((type, plan), last) in followed.ToList())
        {
            if (last.Ends is not { } ends || planning.Now() < ends) continue;
            last.Ends = null;
            _ = Runtime.LiveItem(planning.Live.Get(type, plan)?.Outline?.Find(last.Item)?.Title ?? "", true);
        }
    }

    public void Dispose()
    {
        second.Stop();
        osc.Dispose();
        midiListener?.Dispose();
        foreach (var follow in followed.Values) follow.Following.Dispose();
        followed.Clear();
        Midi.Dispose();
    }
}
