namespace Relay.Core.Audio;

/// <summary>
/// Keeps one channel of a device open. When the device goes away or won't open, <c>lost</c> is told once, and it's
/// tried again every two seconds. Both are called on the device's own thread, or a timer's.
/// </summary>
public sealed class AudioLine : IDisposable
{
    private static readonly TimeSpan Lost = TimeSpan.FromSeconds(1.5), Retry = TimeSpan.FromSeconds(2);

    private readonly Lock gate = new();
    private readonly IAudioCapture capture;
    private readonly Func<DateTimeOffset> now;
    private readonly AudioSamples heard;
    private readonly Action lost;
    private readonly Timer watchdog;
    private Task device = Task.CompletedTask;
    private IDisposable? open;
    private string? deviceId;
    private int channel, generation;
    private DateTimeOffset heardAt, triedAt;
    private bool isLost, disposed;

    public AudioLine(IAudioCapture capture, Func<DateTimeOffset> now, string? deviceId, int channel, AudioSamples heard, Action lost)
    {
        (this.capture, this.now, this.deviceId, this.channel, this.heard, this.lost) = (capture, now, deviceId, channel, heard, lost);
        Open();
        watchdog = new(_ => Check(), null, 1000, 1000);
    }

    /// <summary>Why the device isn't open, or null.</summary>
    public string? Failure { get; private set; }

    /// <summary>Changes to another device or channel. The same one goes on without a gap.</summary>
    public void Use(string? device, int number)
    {
        lock (gate)
        {
            if (device == deviceId && number == channel) return;
            (deviceId, channel) = (device, number);
        }
        Open();
    }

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
                try { open = capture.Open(id, number, (samples, rate) => { if (mine == generation) Hear(samples, rate); }); }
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

    private void Hear(ReadOnlySpan<float> samples, double rate)
    {
        if (samples.Length == 0 || rate <= 0) return;
        lock (gate)
        {
            if (disposed) return;
            heardAt = now();
            (Failure, isLost) = (null, false);
        }
        heard(samples, rate);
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
        lock (gate)
        {
            if (isLost || disposed) return;
            isLost = true;
        }
        lost();
    }

    public void Dispose()
    {
        watchdog.Dispose();
        lock (gate)
        {
            disposed = true;
            generation++;
            device = device.ContinueWith(_ => { open?.Dispose(); open = null; }, TaskScheduler.Default);
        }
    }
}
