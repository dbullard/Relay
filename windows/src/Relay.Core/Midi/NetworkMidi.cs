using System.Diagnostics;
using System.Net;
using System.Net.Sockets;

namespace Relay.Core.Midi;

/// <param name="Problem">Why it isn't connected although it should be. Null while that's still being tried.</param>
public sealed record NetworkMidiPeer(string Name, bool IsWanted, bool IsConnected, string? Problem);

/// <summary>
/// This computer's side of Apple's network MIDI, which Audio MIDI Setup shows on a Mac. It connects to sessions on other
/// computers and keeps those connections. Others can't connect to it, so it isn't announced on the network.
/// Everything sent goes to every connected computer, as in one session on a Mac.
/// </summary>
public sealed class NetworkMidi : IDisposable
{
    public const string Service = "_apple-midi._udp";

    private readonly Func<IServiceBrowser> browse;
    private readonly Lock gate = new();
    private readonly Dictionary<string, Connection> wanted = new(StringComparer.Ordinal);
    private readonly uint id = (uint)Random.Shared.NextInt64(1, uint.MaxValue);
    private readonly Pace pace;
    private IServiceBrowser? browser;
    private int viewers;
    private bool isOn, isDisposed;

    internal sealed record Pace(TimeSpan Answer, int Tries, TimeSpan Retry, TimeSpan FirstClocks, TimeSpan Clock, TimeSpan Silence)
    {
        /// <summary>A Mac lets go of a connection when it hasn't heard the time for about a minute.</summary>
        public static readonly Pace Usual = new(TimeSpan.FromSeconds(1), 5, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(1.5), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(35));
    }

    /// <summary>The name the other computers see.</summary>
    public string Name { get; }

    /// <summary>Can come on any thread.</summary>
    public event Action? Changed;

    /// <summary>One complete message, and when it came in as <see cref="Stopwatch.GetTimestamp"/>. Comes on a thread of its own.</summary>
    public event Action<byte[], long>? Received;

    public NetworkMidi(string name, Func<IServiceBrowser>? browse = null) : this(name, browse, Pace.Usual) { }

    internal NetworkMidi(string name, Func<IServiceBrowser>? browse, Pace pace) =>
        (Name, this.browse, this.pace) = (name, browse ?? (() => new ServiceBrowser(Service)), pace);

    public bool IsOn { get { lock (gate) return isOn; } }

    /// <summary>The computers it should be connected to, whether it is or not.</summary>
    public IReadOnlyList<string> Wanted { get { lock (gate) return [.. wanted.Keys]; } }

    public IReadOnlyList<NetworkMidiPeer> Peers
    {
        get
        {
            lock (gate)
                return [.. wanted.Values.Select(c => new NetworkMidiPeer(c.Name, true, c.IsConnected, c.Problem))
                    .Concat((browser?.Found ?? []).Select(f => f.Name).Distinct().Where(n => !wanted.ContainsKey(n)).Select(n => new NetworkMidiPeer(n, false, false, null)))
                    .OrderBy(p => p.Name, StringComparer.CurrentCultureIgnoreCase)];
        }
    }

    public void TurnOn()
    {
        lock (gate)
        {
            if (isOn || isDisposed) return;
            isOn = true;
        }
        Changed?.Invoke();
    }

    public void Connect(string name)
    {
        TurnOn();
        lock (gate)
        {
            if (isDisposed || wanted.ContainsKey(name)) return;
            var connection = wanted[name] = new(this, name);
            Look();
            connection.Start();
        }
        Changed?.Invoke();
    }

    public void Disconnect(string name)
    {
        Connection? connection;
        lock (gate)
        {
            if (!wanted.Remove(name, out connection)) return;
            Look();
        }
        connection.Dispose();
        Changed?.Invoke();
    }

    /// <summary>Looks for sessions on the network until the result is disposed.</summary>
    public IDisposable Watch()
    {
        lock (gate)
        {
            viewers++;
            Look();
        }
        return new Ending(() =>
        {
            lock (gate)
            {
                viewers--;
                Look();
            }
        });
    }

    /// <summary>Asking the network goes on only while someone looks at the list, or a computer has to be found.</summary>
    private void Look()
    {
        bool looks = !isDisposed && (viewers > 0 || wanted.Values.Any(c => !c.IsConnected));
        if (looks && browser is null)
        {
            browser = browse();
            browser.Changed += OnFound;
        }
        else if (!looks && browser is { } old)
        {
            browser = null;
            old.Changed -= OnFound;
            // Its own lock can be held by a thread that waits for this one.
            _ = Task.Run(old.Dispose);
        }
    }

    private void OnFound() => Changed?.Invoke();

    private IPEndPoint? AddressOf(string name)
    {
        lock (gate) return browser?.Found.FirstOrDefault(f => f.Name == name)?.Address;
    }

    /// <summary>Sends one complete message. False when no computer is connected.</summary>
    public bool Send(byte[] message)
    {
        if (message.Length == 0) return false;
        Connection[] to;
        lock (gate) to = [.. wanted.Values.Where(c => c.IsConnected)];
        bool sent = false;
        foreach (var connection in to) sent |= connection.Send(message);
        return sent;
    }

    private void Update()
    {
        lock (gate) Look();
        Changed?.Invoke();
    }

    /// <summary>Tells the other computers that this one leaves.</summary>
    public void Dispose()
    {
        Connection[] ending;
        lock (gate)
        {
            if (isDisposed) return;
            isDisposed = true;
            ending = [.. wanted.Values];
            wanted.Clear();
            Look();
        }
        foreach (var connection in ending) connection.Dispose();
    }

    private sealed class Ending(Action end) : IDisposable
    {
        private Action? end = end;
        public void Dispose() => Interlocked.Exchange(ref end, null)?.Invoke();
    }

    /// <summary>One other computer: finds it, joins its session, and joins again when that's lost.</summary>
    private sealed class Connection(NetworkMidi owner, string name) : IDisposable
    {
        private readonly CancellationTokenSource stopping = new();
        private volatile Session? session;

        public string Name => name;
        public bool IsConnected => session is not null;
        public string? Problem { get; private set; }

        public void Start() => _ = Task.Run(Run);

        public bool Send(byte[] message) => session?.Send(message) == true;

        private async Task Run()
        {
            var stop = stopping.Token;
            long lookingSince = Stopwatch.GetTimestamp();
            try
            {
                while (true)
                {
                    if (owner.AddressOf(name) is { } address)
                    {
                        string? problem;
                        try { problem = await Join(address, stop); }
                        catch (SocketException e) { problem = e.Message; }
                        Show(problem);
                        await Task.Delay(owner.pace.Retry, stop);
                        lookingSince = Stopwatch.GetTimestamp();
                    }
                    else
                    {
                        if (Stopwatch.GetElapsedTime(lookingSince) > owner.pace.Retry) Show("Not found on the network");
                        await Task.Delay(TimeSpan.FromMilliseconds(250), stop);
                    }
                }
            }
            catch (OperationCanceledException) { }
        }

        /// <summary>Comes back when the connection has ended, with why.</summary>
        private async Task<string?> Join(IPEndPoint address, CancellationToken stop)
        {
            using var joining = new Session(owner, address);
            if (await joining.Join(stop) is { } problem) return problem;
            session = joining;
            Problem = null;
            owner.Update();
            try { return await joining.Keep(stop); }
            finally
            {
                session = null;
                // Looks for it again, unless it was let go of.
                if (!stop.IsCancellationRequested) owner.Update();
            }
        }

        private void Show(string? problem)
        {
            if (Problem == problem) return;
            Problem = problem;
            owner.Changed?.Invoke();
        }

        public void Dispose()
        {
            // The goodbye goes out now, since the app may be closing.
            session?.Leave();
            stopping.Cancel();
        }
    }

    /// <summary>
    /// The two ports one connection uses: one to agree on things, and the next one up for MIDI and the time.
    /// </summary>
    private sealed class Session : IDisposable
    {
        private readonly NetworkMidi owner;
        private readonly IPEndPoint control, data;
        private readonly Socket controlSocket, dataSocket;
        private readonly CancellationTokenSource closing = new();
        private readonly TaskCompletionSource<string> ended = new(TaskCreationOptions.RunContinuationsAsynchronously);
        private readonly RtpMidi.Reader reader = new();
        private readonly Lock sending = new();
        private readonly uint token = (uint)Random.Shared.NextInt64(1, uint.MaxValue);
        private readonly long startedAt = Stopwatch.GetTimestamp();
        private TaskCompletionSource<bool>? answer;
        private ushort sequence = (ushort)Random.Shared.Next(ushort.MaxValue);
        private uint other;
        private long heardAt = Stopwatch.GetTimestamp();
        private bool isOver;

        public Session(NetworkMidi owner, IPEndPoint address)
        {
            this.owner = owner;
            (control, data) = (address, new(address.Address, address.Port + 1));
            (controlSocket, dataSocket) = Pair(address.AddressFamily);
            _ = Listen(controlSocket, control);
            _ = Listen(dataSocket, data);
        }

        private static (Socket Control, Socket Data) Pair(AddressFamily family)
        {
            var any = family == AddressFamily.InterNetworkV6 ? IPAddress.IPv6Any : IPAddress.Any;
            for (int tries = 0; ; tries++)
            {
                var (first, second) = (new Socket(family, SocketType.Dgram, ProtocolType.Udp), new Socket(family, SocketType.Dgram, ProtocolType.Udp));
                try
                {
                    first.Bind(new IPEndPoint(any, 0));
                    second.Bind(new IPEndPoint(any, ((IPEndPoint)first.LocalEndPoint!).Port + 1));
                    return (first, second);
                }
                catch (Exception e) when (e is SocketException or ArgumentOutOfRangeException)
                {
                    first.Dispose();
                    second.Dispose();
                    if (tries == 20) throw;
                }
            }
        }

        private ulong Time => (ulong)(Stopwatch.GetElapsedTime(startedAt).Ticks / 1000);

        private void Put(Socket socket, IPEndPoint to, byte[] packet)
        {
            // The network can be gone for a moment. Silence then ends the connection.
            try { socket.SendTo(packet, to); }
            catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
        }

        /// <summary>Null once both ports are open to MIDI, or why not.</summary>
        public async Task<string?> Join(CancellationToken stop) => await Invite(controlSocket, control, stop) ?? await Invite(dataSocket, data, stop);

        private async Task<string?> Invite(Socket socket, IPEndPoint to, CancellationToken stop)
        {
            var waiting = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            Volatile.Write(ref answer, waiting);
            for (int i = 0; i < owner.pace.Tries; i++)
            {
                Put(socket, to, NetworkMidiCommand.Session(NetworkMidiCommand.Invite, token, owner.id, owner.Name));
                if (await Task.WhenAny(waiting.Task, Task.Delay(owner.pace.Answer, stop)) == waiting.Task)
                    return await waiting.Task ? null : "It turned the connection down. Set “Who may connect to me” to Anyone there.";
                stop.ThrowIfCancellationRequested();
            }
            return "It doesn’t answer";
        }

        /// <summary>Tells it the time now and then, which keeps the connection. Comes back when that's over, with why.</summary>
        public async Task<string?> Keep(CancellationToken stop)
        {
            ushort? told = null;
            var pace = owner.pace;
            var nextClock = TimeSpan.Zero;
            Volatile.Write(ref heardAt, Stopwatch.GetTimestamp());
            var since = Stopwatch.StartNew();
            for (int clocks = 0; ;)
            {
                if (since.Elapsed >= nextClock)
                {
                    Put(dataSocket, data, NetworkMidiCommand.Time(owner.id, 0, Time));
                    // A few soon after another, so it learns the difference between the two clocks.
                    nextClock = since.Elapsed + (++clocks < 6 ? pace.FirstClocks : pace.Clock);
                }
                if (reader.Sequence is { } heard && heard != told)
                {
                    told = heard;
                    Put(controlSocket, control, NetworkMidiCommand.Received(owner.id, heard));
                }
                var wait = TimeSpan.FromTicks(Math.Min(TimeSpan.TicksPerSecond, pace.FirstClocks.Ticks));
                if (await Task.WhenAny(ended.Task, Task.Delay(wait, stop)) == ended.Task) return await ended.Task;
                stop.ThrowIfCancellationRequested();
                if (Stopwatch.GetElapsedTime(Volatile.Read(ref heardAt)) > pace.Silence)
                {
                    Leave();
                    return "It stopped answering";
                }
            }
        }

        private async Task Listen(Socket socket, IPEndPoint from)
        {
            var buffer = new byte[65536];
            EndPoint anyone = new IPEndPoint(from.AddressFamily == AddressFamily.InterNetworkV6 ? IPAddress.IPv6Any : IPAddress.Any, 0);
            while (!closing.IsCancellationRequested)
            {
                try
                {
                    var got = await socket.ReceiveFromAsync(buffer, SocketFlags.None, anyone, closing.Token);
                    if (got.RemoteEndPoint is IPEndPoint sender && sender.Address.Equals(from.Address)) Hear(buffer.AsSpan(0, got.ReceivedBytes));
                }
                // Windows reports here that an earlier packet found nobody.
                catch (SocketException) when (!closing.IsCancellationRequested) { await Task.Delay(50); }
                catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or SocketException) { return; }
            }
        }

        private void Hear(ReadOnlySpan<byte> packet)
        {
            long at = Stopwatch.GetTimestamp();
            switch (NetworkMidiCommand.Of(packet))
            {
                case NetworkMidiCommand.Accept when NetworkMidiCommand.Number(packet, 8) == token:
                    other = NetworkMidiCommand.Number(packet, 12);
                    Volatile.Read(ref answer)?.TrySetResult(true);
                    break;
                case NetworkMidiCommand.Refuse when NetworkMidiCommand.Number(packet, 8) == token: Volatile.Read(ref answer)?.TrySetResult(false); break;
                case NetworkMidiCommand.End when NetworkMidiCommand.Number(packet, 12) == other:
                    lock (sending) isOver = true;
                    ended.TrySetResult("It ended the connection");
                    break;
                case NetworkMidiCommand.Clock when packet.Length >= 36 && NetworkMidiCommand.Number(packet, 4) == other:
                    Volatile.Write(ref heardAt, at);
                    if (packet[8] == 0) Put(dataSocket, data, NetworkMidiCommand.Time(owner.id, 1, NetworkMidiCommand.Long(packet, 12), Time));
                    if (packet[8] == 1) Put(dataSocket, data, NetworkMidiCommand.Time(owner.id, 2, NetworkMidiCommand.Long(packet, 12), NetworkMidiCommand.Long(packet, 20), Time));
                    break;
                case null when NetworkMidiCommand.Number(packet, 8) == other && other != 0:
                    foreach (byte[] message in reader.Read(packet)) owner.Received?.Invoke(message, at);
                    break;
            }
        }

        public bool Send(byte[] message)
        {
            lock (sending)
            {
                if (isOver) return false;
                foreach (byte[] part in RtpMidi.Split(message)) Put(dataSocket, data, RtpMidi.Packet(part, ++sequence, (uint)Time, owner.id));
                return true;
            }
        }

        public void Leave()
        {
            lock (sending)
            {
                if (isOver) return;
                isOver = true;
            }
            Put(controlSocket, control, NetworkMidiCommand.Session(NetworkMidiCommand.End, token, owner.id));
        }

        public void Dispose()
        {
            Leave();
            closing.Cancel();
            controlSocket.Dispose();
            dataSocket.Dispose();
        }
    }
}
