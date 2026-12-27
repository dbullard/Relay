using System.Threading.Channels;
using Relay.Core.Audio;

namespace Relay.Core.Speech;

/// <summary>Turns speech into text. Loading one takes seconds and a lot of memory, so everything shares it.</summary>
public interface ISpeechRecognizer : IDisposable
{
    /// <param name="language">Such as "es-US", or null for a recognizer that only hears one.</param>
    ISpeechStream Open(string? language);
}

/// <summary>One input being recognized. Used from one thread at a time.</summary>
public interface ISpeechStream : IDisposable
{
    /// <summary>Takes sound at 16 kHz or any other rate, and answers with everything heard since the last pause.</summary>
    (string Text, bool Paused) Hear(float[] samples, int rate);
}

/// <summary>Brings speech to about the level the recognizer was trained with, as Relay for Mac does.</summary>
public sealed class SpeechGain
{
    private double gain = 1;

    /// <param name="sensitivity">Null leaves the sound as it is.</param>
    public void Apply(Span<float> samples, double? sensitivity)
    {
        if (sensitivity is not { } wanted || samples.Length == 0) return;
        double sum = 0;
        foreach (float s in samples) sum += s * s;
        double level = Math.Sqrt(sum / samples.Length);
        // In a pause the gain stays, so the room's noise isn't brought up to the level of speech.
        if (level > 0.0005) gain += (Math.Clamp((0.02 + wanted * 0.10) / level, 0.25, 8) - gain) * 0.3;
        for (int i = 0; i < samples.Length; i++) samples[i] = (float)Math.Clamp(Math.Tanh(2 * samples[i] * gain) / Math.Tanh(2), -1, 1);
    }
}

/// <summary>
/// Listens to one input and recognizes it on a thread of its own, so a busy computer never holds up the
/// device. The events come on that thread.
/// </summary>
public sealed class SpeechListener : IDisposable
{
    /// <summary>How far behind it may get before it lets go of sound to catch up.</summary>
    private static readonly TimeSpan most = TimeSpan.FromSeconds(12);

    private readonly Channel<(float[] Samples, int Rate)> waiting = Channel.CreateUnbounded<(float[], int)>(new() { SingleReader = true });
    private readonly CancellationTokenSource stop = new();
    private readonly AudioLine line;
    private readonly Func<ISpeechRecognizer> recognizer;
    private readonly string? language;
    private readonly List<float> block = [];
    private int blockRate;
    private long queued;
    private double level;

    /// <summary>A line so far, or a whole one.</summary>
    public event Action<string, bool>? Heard;

    public SpeechListener(IAudioCapture capture, Func<DateTimeOffset> now, string? deviceId, int channel, Func<ISpeechRecognizer> recognizer, string? language = null)
    {
        (this.recognizer, this.language) = (recognizer, language);
        line = new(capture, now, deviceId, channel, Take, () => { });
        Finished = Task.Run(Recognize);
    }

    /// <summary>Null when the sound should be left as it is.</summary>
    public double? Sensitivity { get; set; }

    /// <summary>Why nothing is heard, or null.</summary>
    public string? Failure => failure ?? line.Failure;
    private volatile string? failure;

    /// <summary>The recognizer is loaded.</summary>
    public bool IsReady { get; private set; }

    /// <summary>It got so far behind that some sound was let go.</summary>
    public bool IsBehind { get; private set; }

    /// <summary>The loudest recent sample, from 0 to 1.</summary>
    public double Level => Volatile.Read(ref level);

    /// <summary>Done once the thread has let go of the recognizer.</summary>
    public Task Finished { get; }

    public void Use(string? deviceId, int channel) => line.Use(deviceId, channel);

    /// <summary>On the device's own thread, so it only sets the sound aside, a tenth of a second at a time.</summary>
    private void Take(ReadOnlySpan<float> samples, double rate)
    {
        int whole = (int)Math.Round(rate);
        if (whole != blockRate) block.Clear();
        blockRate = whole;
        block.AddRange(samples);
        if (block.Count < whole / 10) return;
        float[] full = [.. block];
        block.Clear();
        Volatile.Write(ref level, full.Max(Math.Abs));
        long ahead = Interlocked.Read(ref queued);
        if (ahead > most.TotalSeconds * 10)
        {
            IsBehind = true;
            return;
        }
        if (ahead < 5) IsBehind = false;
        Interlocked.Increment(ref queued);
        waiting.Writer.TryWrite((full, whole));
    }

    private async Task Recognize()
    {
        try
        {
            using var stream = recognizer().Open(language);
            IsReady = true;
            var gain = new SpeechGain();
            var cutter = new LineCutter();
            string last = "";
            await foreach (var (samples, rate) in waiting.Reader.ReadAllAsync(stop.Token))
            {
                Interlocked.Decrement(ref queued);
                gain.Apply(samples, Sensitivity);
                var (text, paused) = stream.Hear(samples, rate);
                if (stop.IsCancellationRequested) return;
                if (text == last && !paused) continue;
                last = paused ? "" : text;
                foreach (var (part, isFinal) in cutter.Take(text, paused)) Heard?.Invoke(part, isFinal);
            }
        }
        catch (OperationCanceledException) { }
        catch (SpeechException e) { failure = e.Message; }
    }

    public void Dispose()
    {
        line.Dispose();
        stop.Cancel();
    }
}

public sealed class SpeechException(string message) : Exception(message);
