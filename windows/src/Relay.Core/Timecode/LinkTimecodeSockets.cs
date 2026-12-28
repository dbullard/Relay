using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;

namespace Relay.Core.Timecode;

/// <summary>
/// Follows one computer's timecode: it asks for the time there, often at first and then every two seconds, and
/// takes the positions that computer sends. A port of LinkTimecodeFollower.swift. Read it from any thread.
/// </summary>
public sealed class LinkTimecodeFollower : IDisposable
{
    private const int Burst = 8;
    private static readonly TimeSpan Fast = TimeSpan.FromMilliseconds(50), Steady = TimeSpan.FromSeconds(2);

    private readonly Lock gate = new();
    private readonly LinkTimecodeClock timecode = new();
    private readonly CancellationTokenSource stop = new();
    private readonly Socket socket;
    private readonly ulong session;
    private readonly byte[] key;
    private readonly Func<long> clock;
    private uint sent, taken;

    public LinkTimecodeFollower(IPEndPoint from, ulong session, byte[] key, Func<long> clock)
    {
        (this.session, this.key, this.clock) = (session, key, clock);
        socket = new(from.AddressFamily, SocketType.Dgram, ProtocolType.Udp);
        // Connected, so nothing from any other address is even read.
        socket.Connect(from);
        _ = Task.Run(Ask);
        _ = Task.Run(Listen);
    }

    public TimecodeReading Read()
    {
        lock (gate) return timecode.Read(clock());
    }

    private async Task Ask()
    {
        try
        {
            for (int i = 1; ; i++)
            {
                try { await socket.SendAsync(LinkTimecodePacket.Write(session, ++sent, new LinkTimecodeMessage.Ping((ulong)clock()), key), stop.Token); }
                // Nobody listens there right now. The next one may arrive.
                catch (SocketException) { }
                await Task.Delay(i < Burst ? Fast : Steady, stop.Token);
            }
        }
        catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { }
    }

    private async Task Listen()
    {
        byte[] buffer = new byte[LinkTimecodePacket.MostBytes + 1];
        while (!stop.IsCancellationRequested)
        {
            try
            {
                int length = await socket.ReceiveAsync(buffer, stop.Token);
                long now = clock();
                if (LinkTimecodePacket.Read(buffer.AsSpan(0, length), key) is not { } packet || packet.Session != session || packet.Sequence <= taken) continue;
                taken = packet.Sequence;
                lock (gate) timecode.Take(packet.Message, now);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            // Windows reports that an earlier ping reached nobody. The socket still works.
            catch (SocketException) { await Task.Delay(Fast); }
        }
    }

    public void Dispose()
    {
        stop.Cancel();
        socket.Dispose();
    }
}

/// <summary>
/// Shares this computer's timecode with linked ones that asked for it. A port of LinkTimecodeSource.swift. It
/// answers only pings signed with the key of a session it handed out.
/// </summary>
public sealed class LinkTimecodeSource : IDisposable
{
    private const int MostSessions = 32, Heartbeat = 5;
    private const long SessionLasts = 10_000_000_000;
    private static readonly TimeSpan Beat = TimeSpan.FromMilliseconds(100);

    private sealed class Session(string deviceId, byte[] key, long at)
    {
        public readonly string DeviceId = deviceId;
        public readonly byte[] Key = key;
        public long HeardAt = at;
        public EndPoint? Address;
        public uint Asked, Sent;
    }

    private readonly Lock gate = new();
    private readonly Dictionary<ulong, Session> sessions = [];
    private readonly CancellationTokenSource stop = new();
    private readonly Socket socket;
    private readonly Func<long, TimecodeAnchor?> read;
    private readonly Func<long> clock;
    private TimecodeAnchor? told;

    /// <param name="read">The timecode to share at a time, or null without any. Called from other threads.</param>
    /// <exception cref="SocketException">There's no port to share it on.</exception>
    public LinkTimecodeSource(Func<long, TimecodeAnchor?> read, Func<long> clock, IPAddress? on = null)
    {
        (this.read, this.clock) = (read, clock);
        socket = new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);
        try { socket.Bind(new IPEndPoint(on ?? IPAddress.Any, 0)); }
        catch
        {
            socket.Dispose();
            throw;
        }
        Port = ((IPEndPoint)socket.LocalEndPoint!).Port;
        _ = Task.Run(Listen);
        _ = Task.Run(Tell);
    }

    public int Port { get; }

    public int Followers
    {
        get { lock (gate) return sessions.Count; }
    }

    /// <summary>A computer has one session at most. Null when too many follow already.</summary>
    public LinkTimecodeSession? Open(string deviceId, byte[] pairingSecret)
    {
        byte[] nonce = RandomNumberGenerator.GetBytes(16);
        lock (gate)
        {
            foreach (ulong old in sessions.Where(s => s.Value.DeviceId == deviceId).Select(s => s.Key).ToList()) sessions.Remove(old);
            if (sessions.Count >= MostSessions || stop.IsCancellationRequested) return null;
            ulong id;
            do id = BitConverter.ToUInt64(RandomNumberGenerator.GetBytes(8)); while (id == 0 || sessions.ContainsKey(id));
            sessions[id] = new(deviceId, LinkTimecodePacket.Key(pairingSecret, nonce), clock());
            return new(id, nonce, Port);
        }
    }

    /// <summary>Ends the session of a computer that is no longer linked.</summary>
    public void Close(string deviceId)
    {
        lock (gate)
            foreach (var (id, session) in sessions.Where(s => s.Value.DeviceId == deviceId).ToList())
            {
                Send(id, session, new LinkTimecodeMessage.Bye());
                sessions.Remove(id);
            }
    }

    private async Task Listen()
    {
        byte[] buffer = new byte[LinkTimecodePacket.MostBytes + 1];
        while (!stop.IsCancellationRequested)
        {
            try
            {
                var got = await socket.ReceiveFromAsync(buffer, SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), stop.Token);
                Take(buffer.AsSpan(0, got.ReceivedBytes), got.RemoteEndPoint, clock());
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            // A follower that quit makes Windows report the message that didn't reach it.
            catch (SocketException) { }
        }
    }

    private void Take(ReadOnlySpan<byte> bytes, EndPoint from, long now)
    {
        lock (gate)
        {
            if (LinkTimecodePacket.Session(bytes) is not { } id || !sessions.TryGetValue(id, out var session)
                || LinkTimecodePacket.Read(bytes, session.Key) is not (_, var sequence, LinkTimecodeMessage.Ping ping) || sequence <= session.Asked) return;
            bool isNew = !from.Equals(session.Address);
            (session.Asked, session.HeardAt, session.Address) = (sequence, now, from);
            Send(id, session, new LinkTimecodeMessage.Pong(ping.Sent, (ulong)now, (ulong)clock()));
            if (isNew) Send(id, session, new LinkTimecodeMessage.Anchor(read(now), (ulong)now));
        }
    }

    private void Send(ulong id, Session session, LinkTimecodeMessage message)
    {
        if (session.Address is not { } to) return;
        try { socket.SendTo(LinkTimecodePacket.Write(id, ++session.Sent, message, session.Key), to); }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
    }

    /// <summary>Sends the position twice a second, and at once when it starts, stops, jumps or changes its rate.</summary>
    private async Task Tell()
    {
        using var beat = new PeriodicTimer(Beat);
        for (int i = 1; ; i++)
        {
            try { await beat.WaitForNextTickAsync(stop.Token); }
            catch (OperationCanceledException) { return; }
            lock (gate)
            {
                long now = clock();
                foreach (ulong old in sessions.Where(s => now - s.Value.HeardAt >= SessionLasts).Select(s => s.Key).ToList()) sessions.Remove(old);
                if (sessions.Count == 0) continue;
                var anchor = read(now);
                if (i % Heartbeat != 0 && !IsNews(told, anchor, now)) continue;
                told = anchor;
                foreach (var (id, session) in sessions) Send(id, session, new LinkTimecodeMessage.Anchor(anchor, (ulong)now));
            }
        }
    }

    private static bool IsNews(TimecodeAnchor? before, TimecodeAnchor? after, long now) => before is null || after is null ? before != after
        : before.Running != after.Running || before.Rate != after.Rate || Math.Abs(before.FramesAt(now) - after.FramesAt(now)) > 1;

    public void Dispose()
    {
        lock (gate)
        {
            if (stop.IsCancellationRequested) return;
            foreach (var (id, session) in sessions) Send(id, session, new LinkTimecodeMessage.Bye());
            sessions.Clear();
            stop.Cancel();
        }
        socket.Dispose();
    }
}
