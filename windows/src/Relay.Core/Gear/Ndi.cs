namespace Relay.Core.Gear;

/// <summary>A video source on the network. NDI has no id besides the name, "COMPUTER (Output)".</summary>
public sealed record NdiSource(string Name, string? Url);

/// <summary>One frame, in BGRA, while the runtime still owns it.</summary>
public readonly ref struct NdiFrame(int width, int height, double fps, int stride, ReadOnlySpan<byte> pixels)
{
    public int Width { get; } = width;
    public int Height { get; } = height;
    public double Fps { get; } = fps;
    public int Stride { get; } = stride;
    public ReadOnlySpan<byte> Pixels { get; } = pixels;
}

public delegate void NdiFrameHandler(NdiFrame frame);

public enum NdiRead { Nothing, Frame, Lost }

public interface INdiReceiver : IDisposable
{
    /// <summary>Waits up to a second for something to arrive.</summary>
    NdiRead Read(NdiFrameHandler frame);
    int Connections { get; }
}

/// <summary>The NDI software on this computer. It's licensed separately, so Relay uses the copy that's installed.</summary>
public interface INdi
{
    /// <summary>Why NDI can't be used here, or null when it can.</summary>
    string? Problem { get; }

    /// <summary>What's on the network. It can take a second or two.</summary>
    IReadOnlyList<NdiSource> Find();
    INdiReceiver? Open(string name, string? url);
}

public enum NdiQuality { Poster, Preview, Live }

public static class NdiQualities
{
    public static NdiQuality From(string? raw) => raw switch { "poster" => NdiQuality.Poster, "live" => NdiQuality.Live, _ => NdiQuality.Preview };
    public static int Fps(this NdiQuality quality) => quality switch { NdiQuality.Poster => 1, NdiQuality.Live => 30, _ => 15 };
}

public enum NdiState { Connecting, Connected, Disconnected, Failed }

/// <summary>How a stream is doing. <see cref="Frame"/> counts the pictures kept so far.</summary>
public sealed record NdiStatus(NdiState State, string? Reason = null, int Failures = 0, long Frame = 0, int Width = 0, int Height = 0, double Fps = 0, DateTimeOffset? LastFrame = null)
{
    public bool HasPicture => Width > 0;
}

/// <summary>Receives one source and keeps its newest picture. It connects again by itself, waiting longer each time.</summary>
public sealed class NdiStream : IDisposable
{
    private readonly INdi ndi;
    private readonly string name;
    private readonly Func<string?> url;
    private readonly TimeSpan every;
    private readonly Func<DateTimeOffset> now;
    private readonly Func<TimeSpan, CancellationToken, Task> wait;
    private readonly CancellationTokenSource stop = new();
    private readonly Lock gate = new();
    private byte[] newest = [], next = [];
    private NdiStatus status = new(NdiState.Connecting);

    /// <param name="url">Where discovery says the source is now. It connects faster than the name alone.</param>
    public NdiStream(INdi ndi, string name, Func<string?> url, NdiQuality quality, Func<DateTimeOffset> now, Func<TimeSpan, CancellationToken, Task> wait)
    {
        (this.ndi, this.name, this.url, this.now, this.wait) = (ndi, name, url, now, wait);
        // A little under the interval, so a source at exactly this rate doesn't lose every other frame.
        every = TimeSpan.FromSeconds(0.9 / quality.Fps());
        // Reading blocks, so it has a thread of its own.
        _ = Task.Factory.StartNew(Run, CancellationToken.None, TaskCreationOptions.LongRunning, TaskScheduler.Default);
    }

    public NdiStatus Status { get { lock (gate) return status; } }

    /// <summary>Hands over the newest picture, tightly packed, unless <paramref name="have"/> is already it.</summary>
    public void Copy(long have, Action<NdiStatus, byte[]> take)
    {
        lock (gate)
        {
            if (status.HasPicture && status.Frame != have) take(status, newest);
        }
    }

    private void Run()
    {
        double pause = 1;
        while (!stop.IsCancellationRequested)
        {
            Set(s => s with { State = NdiState.Connecting, Reason = null });
            using (var receiver = ndi.Open(name, url()))
            {
                if (receiver is null) Set(s => s with { State = NdiState.Failed, Failures = s.Failures + 1 });
                else if (Receive(receiver)) pause = 1;
            }
            if (stop.IsCancellationRequested) return;
            try { wait(TimeSpan.FromSeconds(pause), stop.Token).Wait(stop.Token); }
            catch (Exception e) when (e is OperationCanceledException or AggregateException) { return; }
            pause = Math.Min(pause * 2, 30);
        }
    }

    /// <summary>Reads until the source is gone. True when it sent any picture.</summary>
    private bool Receive(INdiReceiver receiver)
    {
        bool any = false;
        for (int quiet = 0; !stop.IsCancellationRequested;)
        {
            switch (receiver.Read(Keep))
            {
                case NdiRead.Frame:
                    (any, quiet) = (true, 0);
                    break;
                case NdiRead.Lost: return Lose("The NDI connection was lost.");
                case NdiRead.Nothing when ++quiet >= 10 && receiver.Connections == 0: return Lose($"Lost connection to {name}. Trying to reconnect.");
            }
        }
        return any;

        bool Lose(string reason)
        {
            // What it sent last isn't true any more.
            Set(s => any ? new NdiStatus(NdiState.Disconnected, reason, 0, s.Frame) : s with { State = NdiState.Failed, Failures = s.Failures + 1 });
            return any;
        }
    }

    private void Keep(NdiFrame frame)
    {
        var at = now();
        if (status.LastFrame is { } last && at - last < every || frame.Width <= 0 || frame.Height <= 0) return;
        int row = frame.Width * 4, size = row * frame.Height;
        if (next.Length != size) next = new byte[size];
        for (int y = 0; y < frame.Height; y++) frame.Pixels.Slice(y * frame.Stride, row).CopyTo(next.AsSpan(y * row));
        lock (gate)
        {
            (newest, next) = (next, newest);
            status = new(NdiState.Connected, null, 0, status.Frame + 1, frame.Width, frame.Height, frame.Fps, at);
        }
    }

    private void Set(Func<NdiStatus, NdiStatus> change)
    {
        lock (gate) status = change(status);
    }

    public void Dispose() => stop.Cancel();
}

/// <summary>The sources on the network, and the streams tiles show.</summary>
public sealed class NdiVideo(INdi ndi, Func<DateTimeOffset> now, Func<TimeSpan, CancellationToken, Task> wait)
{
    /// <summary>As on the Mac: more at once is too much for many computers.</summary>
    public const int MaxStreams = 2;

    private Shared<(string Name, NdiQuality Quality), NdiStream>? streams;
    private Task? finding;
    private DateTimeOffset foundAt;

    public string? Problem => ndi.Problem;
    public IReadOnlyList<NdiSource> Sources { get; private set; } = [];
    public bool IsFinding => finding is not null;

    private Shared<(string Name, NdiQuality Quality), NdiStream> Streams =>
        streams ??= new(k => new(ndi, k.Name, () => Sources.FirstOrDefault(s => s.Name == k.Name)?.Url, k.Quality, now, wait));

    /// <summary>Looks at the network again, unless it just did.</summary>
    public Task Refresh(bool fresh = false)
    {
        if (finding is not null) return finding;
        if (ndi.Problem is not null || !fresh && now() - foundAt < TimeSpan.FromSeconds(10)) return Task.CompletedTask;
        return finding = Find();
    }

    private async Task Find()
    {
        try
        {
            Sources = await Task.Run(() => ndi.Find().OrderBy(s => s.Name, StringComparer.CurrentCultureIgnoreCase).ToList());
            foundAt = now();
        }
        finally { finding = null; }
    }

    /// <summary>Null when two other streams are already running.</summary>
    public Shared<(string Name, NdiQuality Quality), NdiStream>.Lease? Hold(string name, NdiQuality quality) =>
        Streams.Peek((name, quality)) is null && !HasRoom ? null : Streams.Hold((name, quality));

    public bool HasRoom => Streams.Running.Count() < MaxStreams;
}
