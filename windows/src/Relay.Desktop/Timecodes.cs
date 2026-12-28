using System.Globalization;
using System.Text.Json.Nodes;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Gear;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>Where a Timecode tile reads from: MIDI, sound, or another computer running Relay.</summary>
/// <param name="Midi">Null is every MIDI input together.</param>
/// <param name="Channel">Counted from 0.</param>
/// <param name="Link">Set for another computer. The other choices are kept for switching back.</param>
public sealed record TimecodeSource(int? Midi, string? Device, int Channel, string? DeviceName, string? Link, string? LinkName)
{
    public static TimecodeSource From(JsonObject? o) => new(o?.Int("timecodeMIDISourceID") is { } id and not -1 ? id : null, o?.Str("ltcDeviceUID") is { Length: > 0 } device ? device : null,
        Math.Clamp(o?.Int("ltcChannel") ?? 0, 0, AudioInput.MostChannels - 1), o?.Str("ltcDeviceName"), o?.Str("linkSourceDeviceID"), o?.Str("linkSourceName"));

    /// <summary>Reads a choice kept in this computer's settings, in the Mac's form: auto, midi:1, ltc:0:device or link:computer. Null for off.</summary>
    public static TimecodeSource? Stored(string? text, string? name = null) => text?.Split(':', 2) switch
    {
        ["auto"] => new(null, null, 0, null, null, null),
        ["midi", var id] when int.TryParse(id, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out int midi) => new(midi, null, 0, null, null, null),
        ["ltc", var rest] when rest.Split(':', 2) is [var channel, { Length: > 0 } device] && int.TryParse(channel, NumberStyles.None, CultureInfo.InvariantCulture, out int c) =>
            new(null, device, Math.Min(c, AudioInput.MostChannels - 1), name, null, null),
        ["link", { Length: > 0 } computer] => new(null, null, 0, null, computer, name),
        _ => null,
    };

    public string ToStored() => Link is not null ? $"link:{Link}" : Device is not null ? string.Create(CultureInfo.InvariantCulture, $"ltc:{Channel}:{Device}") : Midi is { } id ? string.Create(CultureInfo.InvariantCulture, $"midi:{id}") : "auto";
}

/// <summary>One timecode being read. Any thread can ask.</summary>
public interface ITimecodeStream : IDisposable
{
    TimecodeReading Read();

    /// <summary>What to share with other computers. Null without a signal, and for one that came from another computer.</summary>
    TimecodeAnchor? Anchor(long now) => null;

    /// <summary>Why it can't be read at all, or null.</summary>
    string? Failure { get; }
}

public sealed class Timecodes
{
    private const int Automatic = -1;

    private readonly IMidiPorts midi;
    private readonly LinkService? link;

    public Shared<int, ITimecodeStream> Midi { get; }
    public Shared<(string Device, int Channel), ITimecodeStream> Audio { get; }
    public Shared<string, ITimecodeStream> Links { get; }

    public Timecodes(IMidiPorts midi, Gear gear, LinkService? link)
    {
        (this.midi, this.link) = (midi, link);
        Midi = new(id => new FromMidi(this, id, gear.Network.Clock));
        Audio = new(k => new FromAudio(gear, k.Device, k.Channel));
        Links = new(id => new FromLink(link, id, gear.Network.Clock));
    }

    public IMidiPorts Ports => midi;

    /// <summary>The port this computer sends timecode to. "Any MIDI input" leaves it out, or a loopback port would bring it straight back.</summary>
    public string? SendsTo { get; set; }

    public Shared<int, ITimecodeStream>.Lease HoldMidi(int? input) => Midi.Hold(input ?? Automatic);

    public (IDisposable Lease, ITimecodeStream Stream) Hold(TimecodeSource source)
    {
        if (source.Link is { } computer)
        {
            var other = Links.Hold(computer);
            return (other, other.Value);
        }
        if (source.Device is { } device)
        {
            var sound = Audio.Hold((device, source.Channel));
            return (sound, sound.Value);
        }
        var port = HoldMidi(source.Midi);
        return (port, port.Value);
    }

    /// <summary>The one that's open now, without holding it.</summary>
    public ITimecodeStream? Peek(TimecodeSource source) =>
        source.Link is { } computer ? Links.Peek(computer) : source.Device is { } device ? Audio.Peek((device, source.Channel)) : Midi.Peek(source.Midi ?? Automatic);

    public string NameOf(TimecodeSource source) => source.Link is { } computer ? link?.NameOf(computer) is { Length: > 0 } known ? known : source.LinkName ?? "another computer"
        : source.Device is not null ? source.DeviceName ?? "the saved input"
        : source.Midi is not { } id ? "any MIDI input" : midi.Inputs.FirstOrDefault(p => p.Id == id)?.Name ?? "the saved MIDI input";

    private sealed class FromMidi : ITimecodeStream
    {
        private readonly Lock gate = new();
        private readonly MidiTimecode timecode = new();
        private readonly Func<long> clock;
        private readonly IDisposable listening;

        public FromMidi(Timecodes owner, int id, Func<long> clock)
        {
            this.clock = clock;
            listening = owner.Ports.Listen((port, message, ago) =>
            {
                if (message[0] is not (0xF1 or 0xF0) || (id == Automatic ? port == owner.SendsTo : WindowsMidiPorts.IdOf(port) != id)) return;
                lock (gate) timecode.Hear(message, clock() - ago.Ticks * 100);
            });
        }

        public TimecodeReading Read()
        {
            lock (gate) return timecode.Read(clock());
        }

        public TimecodeAnchor? Anchor(long now)
        {
            lock (gate) return timecode.Anchor(now);
        }

        public string? Failure => null;
        public void Dispose() => listening.Dispose();
    }

    /// <summary>Another computer's timecode. It keeps asking while that computer is away.</summary>
    private sealed class FromLink : ITimecodeStream
    {
        private static readonly TimeSpan Retry = TimeSpan.FromSeconds(5);
        private readonly CancellationTokenSource stop = new();
        private readonly LinkService? link;
        private readonly string computer;
        private readonly Func<long> clock;
        private volatile LinkTimecodeFollower? follower;

        public FromLink(LinkService? link, string computer, Func<long> clock)
        {
            (this.link, this.computer, this.clock) = (link, computer, clock);
            if (link is null) return;
            link.Changed += Check;
            _ = Follow();
        }

        private bool asking;

        private async Task Follow()
        {
            while (!stop.IsCancellationRequested)
            {
                await Ask();
                try { await Task.Delay(Retry, stop.Token); }
                catch (OperationCanceledException) { return; }
            }
        }

        /// <summary>The computer may have just come back, or begun to share.</summary>
        private void Check()
        {
            if (follower is null) _ = Ask();
        }

        private async Task Ask()
        {
            if (asking) return;
            asking = true;
            try
            {
                if (follower is { } now)
                {
                    // The first round of questions is long over by the time this is asked again.
                    if (now.Read().Status is not (TimecodeStatus.Lost or TimecodeStatus.Ended or TimecodeStatus.Starting)) return;
                    follower = null;
                    now.Dispose();
                }
                var found = await link!.FollowTimecode(computer, clock);
                if (stop.IsCancellationRequested) found?.Dispose();
                else follower = found;
            }
            finally { asking = false; }
        }

        public TimecodeReading Read() => follower?.Read() ?? new(TimecodeStatus.Waiting);
        public string? Failure => null;

        public void Dispose()
        {
            if (link is not null) link.Changed -= Check;
            stop.Cancel();
            follower?.Dispose();
            follower = null;
        }
    }

    private sealed class FromAudio : ITimecodeStream
    {
        private readonly Lock gate = new();
        private readonly Func<long> clock;
        private readonly AudioLine line;
        private AudioTimecode? timecode;

        public FromAudio(Gear gear, string device, int channel)
        {
            clock = gear.Network.Clock;
            line = new(gear.Audio, () => gear.Network.Now(), device, channel, Hear, () => { lock (gate) timecode = null; });
        }

        private void Hear(ReadOnlySpan<float> samples, double rate)
        {
            // It's handed over when its last sample is in.
            long at = clock() - (long)(samples.Length / rate * 1e9);
            lock (gate)
            {
                if (timecode?.Rate != rate) timecode = new(rate);
                timecode.Hear(samples, at);
            }
        }

        public TimecodeReading Read()
        {
            lock (gate) return timecode?.Read(clock()) ?? new(TimecodeStatus.Starting);
        }

        public TimecodeAnchor? Anchor(long now)
        {
            lock (gate) return timecode?.Anchor(now);
        }

        public string? Failure => line.Failure;
        public void Dispose() => line.Dispose();
    }
}

/// <summary>Redraws running timecode just after each frame begins.</summary>
internal sealed class FrameTimer
{
    private readonly DispatcherTimer timer = new(DispatcherPriority.Render);

    public FrameTimer(Action frame) => timer.Tick += (_, _) =>
    {
        timer.Stop();
        frame();
    };

    /// <summary>Waits for the frame after this one. Nothing is due while it isn't running.</summary>
    public void After(TimecodeReading? reading)
    {
        if (reading?.IsRunning != true) timer.Stop();
        else if (!timer.IsEnabled)
        {
            timer.Interval = reading.ToNextFrame;
            timer.Start();
        }
    }

    public void Stop() => timer.Stop();
}
