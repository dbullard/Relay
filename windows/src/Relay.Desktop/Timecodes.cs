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
}

/// <summary>One timecode being read.</summary>
public interface ITimecodeStream : IDisposable
{
    TimecodeReading Read();

    /// <summary>Why it can't be read at all, or null.</summary>
    string? Failure { get; }
}

public sealed class Timecodes(IMidiPorts midi, Gear gear)
{
    private const int Automatic = -1;

    public Shared<int, ITimecodeStream> Midi { get; } = new(id => new FromMidi(midi, id, gear.Network.Clock));
    public Shared<(string Device, int Channel), ITimecodeStream> Audio { get; } = new(k => new FromAudio(gear, k.Device, k.Channel));
    public IMidiPorts Ports => midi;

    public Shared<int, ITimecodeStream>.Lease HoldMidi(int? input) => Midi.Hold(input ?? Automatic);

    /// <summary>Null for another computer's timecode, which Windows can't follow yet.</summary>
    public (IDisposable Lease, ITimecodeStream Stream)? Hold(TimecodeSource source)
    {
        if (source.Link is not null) return null;
        if (source.Device is { } device)
        {
            var sound = Audio.Hold((device, source.Channel));
            return (sound, sound.Value);
        }
        var port = HoldMidi(source.Midi);
        return (port, port.Value);
    }

    public string NameOf(TimecodeSource source) => source.Link is not null ? source.LinkName ?? "another computer"
        : source.Device is not null ? source.DeviceName ?? "the saved input"
        : source.Midi is not { } id ? "any MIDI input" : midi.Inputs.FirstOrDefault(p => p.Id == id)?.Name ?? "the saved MIDI input";

    private sealed class FromMidi : ITimecodeStream
    {
        private readonly MidiTimecode timecode = new();
        private readonly Func<long> clock;
        private readonly IDisposable listening;

        public FromMidi(IMidiPorts midi, int id, Func<long> clock)
        {
            this.clock = clock;
            listening = midi.Listen((port, message, ago) =>
            {
                if (message[0] is 0xF1 or 0xF0 && (id == Automatic || WindowsMidiPorts.IdOf(port) == id))
                    timecode.Hear(message, clock() - ago.Ticks * 100);
            });
        }

        public TimecodeReading Read() => timecode.Read(clock());
        public string? Failure => null;
        public void Dispose() => listening.Dispose();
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
        if (reading?.Status != TimecodeStatus.Locked) timer.Stop();
        else if (!timer.IsEnabled)
        {
            timer.Interval = reading.ToNextFrame;
            timer.Start();
        }
    }

    public void Stop() => timer.Stop();
}
