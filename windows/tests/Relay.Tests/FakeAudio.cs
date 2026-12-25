using System.Collections.Concurrent;
using Relay.Core.Audio;

namespace Relay.Tests;

/// <summary>Pretend microphones. A test plays tones into them, and the pretend clock moves along with the sound.</summary>
public sealed class FakeAudio(FakeGear gear) : IAudioCapture
{
    private readonly ConcurrentDictionary<int, (string? Device, int Channel, AudioSamples Heard)> open = [];
    private int opened;

    public List<AudioDevice> Listed { get; } = [new("usb", "USB Interface"), new("mic", "Measurement Mic")];
    public string? Refusal { get; set; }
    public IReadOnlyCollection<(string? Device, int Channel)> Open => [.. open.Values.Select(o => (o.Device, o.Channel))];
    public int Opened => opened;

    IReadOnlyList<AudioDevice> IAudioCapture.Devices() => Listed;

    IDisposable IAudioCapture.Open(string? deviceId, int channel, AudioSamples heard)
    {
        if (Refusal is not null) throw new AudioException(Refusal);
        int id = Interlocked.Increment(ref opened);
        open[id] = (deviceId, channel, heard);
        return new Closing(() => open.TryRemove(id, out _));
    }

    private sealed class Closing(Action close) : IDisposable
    {
        public void Dispose() => close();
    }

    public void Tone(double hz, double peak, double seconds, double rate = 48000)
    {
        const int block = 480;
        var samples = new float[block];
        for (int at = 0; at < seconds * rate; at += block)
        {
            for (int i = 0; i < block; i++) samples[i] = (float)(peak * Math.Sin(2 * Math.PI * hz * (at + i) / rate));
            gear.Now += TimeSpan.FromSeconds(block / rate);
            foreach (var (_, _, heard) in open.Values) heard(samples, rate);
        }
    }

    /// <summary>Plays recorded sound into every open input.</summary>
    public void Send(float[] sound, double rate = 48000)
    {
        for (int at = 0; at < sound.Length; at += 480)
        {
            var block = sound.AsSpan(at, Math.Min(480, sound.Length - at));
            gear.Now += TimeSpan.FromSeconds(block.Length / rate);
            foreach (var (_, _, heard) in open.Values) heard(block, rate);
        }
    }
}
