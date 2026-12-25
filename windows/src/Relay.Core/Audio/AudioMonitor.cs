namespace Relay.Core.Audio;

/// <summary>
/// Listens to one input for every tile that shows it. When the device goes away or won't open, everyone is told
/// once, and it's tried again every two seconds. The events come on the device's own thread.
/// </summary>
public sealed class AudioMonitor : IDisposable
{
    private const int LongWindow = 8;
    private static readonly TimeSpan Lost = TimeSpan.FromSeconds(1.5), Retry = TimeSpan.FromSeconds(2);

    private readonly Lock gate = new();
    private readonly IAudioCapture capture;
    private readonly Func<DateTimeOffset> now;
    private readonly Timer watchdog;
    private readonly List<Listener> listeners = [];
    private Task device = Task.CompletedTask;
    private IDisposable? open;
    private string? deviceId;
    private int channel, generation;
    private double calibration, rate, aEnergy, cEnergy, zEnergy, samples;
    private SplMeterDsp? meter;
    private DateTimeOffset heardAt, triedAt;
    private bool lost, disposed;

    // Sound for the spectrum, newest last.
    private float[] ring = [];
    private long written, nextFrame;
    private int size, sinceLow;
    private SpectrumAnalyzer? analyzer, longAnalyzer;
    private float[]? low;

    private sealed record Listener(string Resolution, Action<Spectrum?> Heard);

    /// <summary>The level, every time the device sends sound.</summary>
    public event Action<SplReading>? Measured;

    public AudioMonitor(AudioInput input, IAudioCapture capture, Func<DateTimeOffset> now)
    {
        (this.capture, this.now, InputId, deviceId, channel, calibration) = (capture, now, input.Id, input.DeviceId, input.Channel, input.Calibration);
        Open();
        watchdog = new(_ => Check(), null, 1000, 1000);
    }

    public string InputId { get; }

    /// <summary>Why the device isn't open, or null.</summary>
    public string? Failure { get; private set; }

    /// <summary>The last thing measured, or null before there was any.</summary>
    public SplReading? Reading { get; private set; }

    /// <summary>Takes a changed input. Only another device or channel interrupts the sound.</summary>
    public void Update(AudioInput input)
    {
        lock (gate)
        {
            calibration = input.Calibration;
            if (input.DeviceId == deviceId && input.Channel == channel) return;
            (deviceId, channel) = (input.DeviceId, input.Channel);
        }
        Open();
    }

    /// <summary>Hands over the spectrum about 23 times a second at 48 kHz, and null when the sound stops.</summary>
    public IDisposable Listen(string resolution, Action<Spectrum?> heard)
    {
        var listener = new Listener(resolution, heard);
        lock (gate)
        {
            listeners.Add(listener);
            Resize();
        }
        return new Leaving(() =>
        {
            lock (gate)
            {
                listeners.Remove(listener);
                Resize();
            }
        });
    }

    private sealed class Leaving(Action leave) : IDisposable
    {
        public void Dispose() => leave();
    }

    // The device

    /// <summary>Opening can take seconds, or wait on a driver, so it happens elsewhere, one at a time.</summary>
    private void Open()
    {
        lock (gate)
        {
            int mine = ++generation;
            triedAt = heardAt = now();
            device = device.ContinueWith(_ =>
            {
                open?.Dispose();
                open = null;
                string? id;
                int number;
                lock (gate)
                {
                    if (disposed || mine != generation) return;
                    (id, number) = (deviceId, channel);
                }
                string? failure = null;
                try { open = capture.Open(id, number, (heard, at) => { if (mine == generation) Hear(heard, at); }); }
                catch (AudioException e) { failure = e.Message; }
                lock (gate)
                {
                    Failure = failure;
                    heardAt = now();
                }
                if (failure is not null) Lose();
            }, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
        }
    }

    /// <summary>Notices a device that went quiet, and tries it again.</summary>
    public void Check()
    {
        bool quiet, again;
        lock (gate)
        {
            if (disposed || !device.IsCompleted) return;
            quiet = open is null || now() - heardAt > Lost;
            again = quiet && now() - triedAt >= Retry;
        }
        if (quiet) Lose();
        if (again) Open();
    }

    private void Lose()
    {
        Listener[] told;
        SplReading reading;
        lock (gate)
        {
            if (lost || disposed) return;
            lost = true;
            told = [.. listeners];
            Reading = reading = new() { IsLost = true, At = now(), Calibration = calibration, AEnergy = aEnergy, CEnergy = cEnergy, ZEnergy = zEnergy, Samples = samples };
        }
        Measured?.Invoke(reading);
        foreach (var listener in told) listener.Heard(null);
    }

    // The sound

    private void Hear(ReadOnlySpan<float> heard, double at)
    {
        if (heard.Length == 0 || at <= 0) return;
        SplReading reading;
        Spectrum? spectrum = null;
        Listener[] told = [];
        lock (gate)
        {
            if (disposed) return;
            heardAt = now();
            Failure = null;
            // The levels from before a gap are old news.
            if (lost || at != rate || meter is null) meter = new(at);
            lost = false;
            if (at != rate)
            {
                rate = at;
                Resize();
            }
            var block = meter.Process(heard);
            double power = Math.Pow(10, calibration / 10);
            aEnergy += block.AEnergy * power;
            cEnergy += block.CEnergy * power;
            zEnergy += block.ZEnergy * power;
            samples += heard.Length;
            Reading = reading = new()
            {
                AFast = block.AFast + calibration, ASlow = block.ASlow + calibration, CFast = block.CFast + calibration, CSlow = block.CSlow + calibration,
                ZFast = block.ZFast + calibration, ZSlow = block.ZSlow + calibration, Raw = block.ZFast, RawPeak = Decibels.FromPeak(block.Peak),
                AEnergy = aEnergy, CEnergy = cEnergy, ZEnergy = zEnergy, Samples = samples, Calibration = calibration, Rate = rate, At = heardAt,
            };
            if (size > 0)
            {
                foreach (float sample in heard) ring[written++ % ring.Length] = sample;
                if (written >= nextFrame)
                {
                    spectrum = Frame();
                    nextFrame = written + Math.Min(size / 4, 2048);
                    told = [.. listeners];
                }
            }
        }
        Measured?.Invoke(reading);
        foreach (var listener in told) listener.Heard(spectrum);
    }

    private Spectrum Frame()
    {
        // The long stretch changes slowly, so every fourth time is enough.
        if (written >= longAnalyzer!.Size && (low is null || ++sinceLow >= 4)) (low, sinceLow) = (longAnalyzer.Analyze(ring, written), 0);
        return new(analyzer!.Analyze(ring, written), low, rate, calibration, heardAt);
    }

    /// <summary>Analyzes as finely as the most demanding tile asks for.</summary>
    private void Resize()
    {
        int needed = listeners.Count == 0 || rate <= 0 ? 0 : listeners.Max(l => RtaBands.FftSize(l.Resolution, rate));
        // Starting over leaves every tile without a picture for a moment.
        if (needed == size) return;
        (size, written, nextFrame, low, sinceLow) = (needed, 0, needed, null, 0);
        (analyzer, longAnalyzer) = needed == 0 ? default : (new SpectrumAnalyzer(needed), new SpectrumAnalyzer(needed * LongWindow));
        ring = new float[needed * LongWindow];
    }

    public void Dispose()
    {
        watchdog.Dispose();
        lock (gate)
        {
            disposed = true;
            generation++;
            listeners.Clear();
            device = device.ContinueWith(_ => { open?.Dispose(); open = null; }, TaskScheduler.Default);
        }
    }
}
