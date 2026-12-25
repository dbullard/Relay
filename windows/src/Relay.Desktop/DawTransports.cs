using System.Globalization;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Daw;
using Relay.Core.Gear;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>What a DAW Transport tile shows.</summary>
/// <param name="Counting">Timecode is running in the counter, so it changes every frame.</param>
public sealed record DawReport(string Counter, string? Caption, string Title, string? Subtitle, DawLink Link, bool IsStale, bool IsPlaying, DawRecording Recording, bool HasInput, bool HasOutput,
    string? Warning, TimecodeReading? Counting, string[] Details);

/// <summary>The open dashboard's DAW Transport tiles. Each stays connected while another tab is in view, or the DAW would drop it.</summary>
public sealed class DawTransports
{
    private readonly ModuleContext context;
    private readonly Dictionary<string, DawTransport> open = new(StringComparer.OrdinalIgnoreCase);
    private int ticks;

    public DawTransports(ModuleContext context)
    {
        this.context = context;
        context.Tick += () =>
        {
            if (open.Count == 0 || ++ticks % 10 != 0) return;
            var there = context.File()?.Tabs.SelectMany(t => t.Tiles).SelectMany(t => t.Modules).Select(m => m.Id).ToHashSet(StringComparer.OrdinalIgnoreCase) ?? [];
            foreach (string gone in open.Keys.Where(id => !there.Contains(id)).ToList()) Close(gone);
        };
    }

    public DawTransport For(ModuleModel module)
    {
        var settings = DawTransportSettings.From(module);
        if (!open.TryGetValue(module.Id, out var daw)) open[module.Id] = daw = new(settings, context.Timecodes, context.SendMidi, context.Gear.Network.Clock);
        else daw.Use(settings);
        return daw;
    }

    public DawTransport? Running(string moduleId) => open.GetValueOrDefault(moduleId);

    private void Close(string id)
    {
        open.Remove(id, out var daw);
        daw?.Dispose();
    }

    /// <summary>For when the dashboard closes.</summary>
    public void Clear()
    {
        foreach (string id in open.Keys.ToList()) Close(id);
    }
}

/// <summary>Relay as a control surface for one DAW: its transport buttons, its lights and its counter, over MIDI.</summary>
public sealed class DawTransport : IDisposable
{
    private const double PingLasts = 3, TimecodeLasts = 1, HuiLasts = 5, McuLasts = 15;

    private readonly Timecodes timecodes;
    private readonly Func<byte[], int?, bool> send;
    private readonly Func<long> clock;
    private readonly IDisposable listening;
    private Shared<int, ITimecodeStream>.Lease timecode;
    private DawTransportSettings settings;
    private IDawListener? surface;
    private DawCounter? counter;
    private string? lastTimecode;
    private TimecodeRate? rate;
    private long? counterAt, timecodeAt, pingAt, litAt, portsAt;
    private IReadOnlyList<MidiPort> inputs = [], outputs = [];

    public DawTransport(DawTransportSettings settings, Timecodes timecodes, Func<byte[], int?, bool> send, Func<long> clock)
    {
        (this.settings, this.timecodes, this.send, this.clock) = (settings, timecodes, send, clock);
        surface = Surface();
        timecode = timecodes.HoldMidi(settings.Input);
        listening = timecodes.Ports.Listen(Hear);
    }

    private IDawListener? Surface() => settings.Daw.Surface switch { DawProtocol.Hui => new HuiListener(), DawProtocol.Mcu => new McuListener(), _ => null };

    public void Use(DawTransportSettings now)
    {
        if (now == settings) return;
        bool other = now.Daw != settings.Daw, moved = now.Input != settings.Input;
        settings = now;
        portsAt = null;
        if (moved)
        {
            timecode.Dispose();
            timecode = timecodes.HoldMidi(now.Input);
        }
        if (!other && !moved) return;
        surface = Surface();
        (counter, lastTimecode, rate, counterAt, timecodeAt, pingAt, litAt) = (null, null, null, null, null, null, null);
    }

    private double? Since(long? at) => at is { } then ? (clock() - then) / 1e9 : null;

    private void Hear(string port, byte[] message, TimeSpan ago)
    {
        if (settings.Input is { } chosen && WindowsMidiPorts.IdOf(port) != chosen) return;
        long at = clock();
        if (settings.Daw.Surface == DawProtocol.Hui && DawMessages.HasPing(message))
        {
            pingAt = at;
            Ports();
            if (HasOutput) send(DawMessages.PingReply, settings.Output);
        }
        if (MidiTimecode.Completes(message)) timecodeAt = at;
        if (surface is null) return;
        if (surface.Lights(message))
        {
            if (surface.Lit.GetValueOrDefault(DawCommand.Record)) litAt = at;
            if (settings.Daw.Surface == DawProtocol.Mcu) counterAt = at;
        }
        if (surface.Counter(message) is { } raw) (counter, counterAt) = (DawCounter.Read(raw, surface.Mode), at);
    }

    /// <summary>Asking Windows for its devices takes a moment, so not each time something is drawn.</summary>
    private void Ports()
    {
        if (Since(portsAt) is < 2) return;
        (portsAt, inputs, outputs) = (clock(), timecodes.Ports.Inputs, timecodes.Ports.Outputs);
    }

    private bool HasInput => settings.Input is { } id ? inputs.Any(p => p.Id == id) : inputs.Count > 0;
    private MidiPort? Output => settings.Output is { } id ? outputs.FirstOrDefault(p => p.Id == id) : outputs.FirstOrDefault(p => p.Name != WindowsMidiPorts.Synth);
    private bool HasOutput => Output is not null;
    private DawProtocol Protocol => DawMessages.Protocol(settings.Daw, HasInput, HasOutput);

    /// <summary>Record only gets Pro Tools ready, and Play starts it. Elsewhere Record starts recording at once.</summary>
    public bool RecordOnlyArms => settings.Daw == DawProfile.ProTools && Protocol == DawProtocol.Hui;

    /// <summary>Null until the DAW has sent its lights.</summary>
    public DawPhase? Phase => surface is not { Lit.Count: > 0 } ? null : Recording == DawRecording.On ? DawPhase.Recording : IsPlaying ? DawPhase.Playing : DawPhase.Stopped;

    private bool IsPlaying => surface?.Lit.GetValueOrDefault(DawCommand.Play) == true;
    private DawRecording Recording => DawStatus.Record(surface?.Lit.GetValueOrDefault(DawCommand.Record) == true, Since(litAt) is { } s ? TimeSpan.FromSeconds(s) : null, IsPlaying, RecordOnlyArms);

    /// <summary>Presses a button, and lets go of it a moment later.</summary>
    public bool Press(DawCommand command)
    {
        portsAt = null;
        Ports();
        var protocol = Protocol;
        int? output = settings.Output;
        if (!HasOutput || !DawMessages.Press(command, protocol).All(m => send(m, output))) return false;
        DispatcherTimer.RunOnce(() => { foreach (var message in DawMessages.Release(command, protocol)) send(message, output); }, TimeSpan.FromMilliseconds(50));
        return true;
    }

    public DawReport Report()
    {
        Ports();
        var daw = settings.Daw;
        var reading = timecode.Value.Read();
        double? counted = Since(counterAt), clocked = Since(timecodeAt), pinged = Since(pingAt);
        bool? pinging = pinged is null ? null : pinged <= PingLasts;
        // While the DAW asks for Relay, its last counter is still right: it's only sent when it changes.
        bool counterFresh = pinging != false && counted <= (daw.Surface == DawProtocol.Mcu ? McuLasts : HuiLasts), counterGood = counterFresh || pinging == true && counter is not null;
        bool timecodeFresh = reading.Status == TimecodeStatus.Locked || clocked <= TimecodeLasts;
        (rate, lastTimecode) = (reading.Rate ?? rate, reading.Text ?? lastTimecode);
        bool ended = reading.Status == TimecodeStatus.Stopped, known = surface is { Lit.Count: > 0 };

        bool fresh = timecodeFresh || !settings.Timecode && counterFresh;
        var link = DawStatus.Link(fresh, counter is not null || lastTimecode is not null, known && !IsPlaying || ended, pinging);
        string rateName = rate?.Name ?? "detecting";

        string shown, status;
        string? caption = null;
        bool stale = false, counting = false;
        double? age = null;
        if (!settings.Timecode && counter is not null && (counterGood || !timecodeFresh))
        {
            bool both = settings.Both && lastTimecode is not null && timecodeFresh && counterGood;
            (shown, age, stale) = (both ? $"{counter.Text}\n{lastTimecode}" : counter.Text, counted, !counterGood);
            (caption, counting) = (both ? rate?.Name : null, both);
            status = link == DawLink.Paused ? "Paused" : stale ? $"{counter.Receiving} stale" : $"Receiving {counter.Receiving}{(both ? " + MTC" : "")}";
        }
        else if (lastTimecode is not null)
        {
            (shown, age, stale, counting) = (lastTimecode, clocked, !timecodeFresh, true);
            caption = TimecodeReading.Caption(rate, stale && ended ? "Stopped" : null);
            status = link == DawLink.Paused ? "Paused" : stale ? "MTC stale" : "Receiving MTC";
        }
        else
        {
            shown = settings.Timecode ? "--:--:--:--" : "--------";
            status = settings.Timecode ? "Waiting for MTC" : "Waiting for MTC or MCU/HUI display";
        }

        string? output = Output?.Name, input = settings.Input is { } id ? inputs.FirstOrDefault(p => p.Id == id)?.Name : null;
        string title = settings.Name.Length > 0 ? settings.Name : output ?? input ?? daw.Title;
        string[] details = !settings.ShowsDetails ? [] :
        [
            $"Transport: {Protocol.ToString().ToUpperInvariant()}", status, $"Rate: {(counter is not null && !settings.Timecode ? "DAW display" : rateName)}",
            age is { } a ? a < 1 ? "Last: <1s ago" : string.Create(CultureInfo.InvariantCulture, $"Last: {a:0.0}s ago") : "Last: -",
            $"Input: {input ?? "Automatic"} {(HasInput ? "connected" : "missing")}", $"Output: {output ?? "Automatic"} {(HasOutput ? "connected" : "missing")}",
        ];
        return new(shown, caption, title, title == daw.Title ? null : daw.Title, link, stale, IsPlaying, Recording, HasInput, HasOutput, Warning(link, stale, pinging),
            counting && reading.Status == TimecodeStatus.Locked ? reading : null, details);
    }

    private string? Warning(DawLink link, bool stale, bool? pinging)
    {
        var daw = settings.Daw;
        if (!HasOutput) return "Select a MIDI output port to enable DAW transport commands.";
        if (!HasInput)
            return daw.AnswersPings ? "Pro Tools HUI needs the MIDI input online so Relay can answer HUI ping messages."
                : daw.HasCounter ? "Select a valid MIDI input port to receive MTC or MCU/HUI display data." : "Select a valid MIDI input port to receive MIDI Timecode.";
        if (pinging == false) return $"{daw.Title} stopped checking in over HUI. Check the MIDI connection and the DAW's control surface setup.";
        if (!stale || link != DawLink.Stale) return null;
        return daw.HasCounter ? $"DAW timing display is stale. Check that {daw.Title} is still transmitting MTC or MCU/HUI display data."
            : $"MIDI Timecode is stale. Check that {daw.Title} is still transmitting MTC.";
    }

    public void Dispose()
    {
        listening.Dispose();
        timecode.Dispose();
    }
}
