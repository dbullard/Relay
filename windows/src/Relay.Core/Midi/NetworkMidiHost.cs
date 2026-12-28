using System.Diagnostics;
using System.Net;
using System.Net.Sockets;

namespace Relay.Core.Midi;

/// <summary>
/// This computer's own network MIDI session, which other computers find and connect to. Like a session on a Mac that
/// lets anyone in, it takes everyone who asks.
/// </summary>
internal sealed class NetworkMidiHost : IDisposable
{
    /// <summary>Where a session usually is. Another program can have it, and then it's the next free pair.</summary>
    private const int UsualPort = 5004, MostGuests = 16;

    private readonly NetworkMidi owner;
    private readonly uint id;
    private readonly NetworkMidi.Pace pace;
    private readonly Socket control, data;
    private readonly IDisposable announced;
    private readonly CancellationTokenSource closing = new();
    private readonly Lock gate = new();
    private readonly List<Guest> guests = [];
    private readonly long startedAt = Stopwatch.GetTimestamp();

    /// <summary>One computer that connected. It counts from when both of its ports have asked.</summary>
    private sealed class Guest(uint session, uint token, string name, IPEndPoint control)
    {
        public uint Session => session;
        public uint Token { get; set; } = token;
        public string Name => name;
        public IPEndPoint Control { get; set; } = control;
        public IPEndPoint? Data { get; set; }
        public RtpMidi.Reader Reader { get; } = new();
        public ushort? Told { get; set; }
        public ushort Sequence { get; set; } = (ushort)Random.Shared.Next(ushort.MaxValue);
        public long HeardAt { get; set; } = Stopwatch.GetTimestamp();
    }

    public int Port { get; }

    /// <exception cref="SocketException">This computer has no port left for it.</exception>
    public NetworkMidiHost(NetworkMidi owner, uint id, NetworkMidi.Pace pace, IPAddress address, Func<string, int, IDisposable> announce)
    {
        (this.owner, this.id, this.pace) = (owner, id, pace);
        (control, data) = Pair(address);
        Port = ((IPEndPoint)control.LocalEndPoint!).Port;
        // Away from the window's thread, which can be busy.
        _ = Task.Run(() => Listen(control, false));
        _ = Task.Run(() => Listen(data, true));
        _ = Task.Run(Keep);
        announced = announce(owner.Name, Port);
    }

    private static (Socket Control, Socket Data) Pair(IPAddress address)
    {
        for (int tries = 0; ; tries++)
        {
            var (first, second) = (new Socket(address.AddressFamily, SocketType.Dgram, ProtocolType.Udp), new Socket(address.AddressFamily, SocketType.Dgram, ProtocolType.Udp));
            try
            {
                first.Bind(new IPEndPoint(address, UsualPort + tries * 2));
                second.Bind(new IPEndPoint(address, UsualPort + tries * 2 + 1));
                return (first, second);
            }
            catch (SocketException)
            {
                first.Dispose();
                second.Dispose();
                if (tries == 40) throw;
            }
        }
    }

    public IReadOnlyList<(uint Session, string Name)> Guests { get { lock (gate) return [.. guests.Where(g => g.Data is not null).Select(g => (g.Session, g.Name))]; } }

    public bool Has(uint session) { lock (gate) return guests.Any(g => g.Session == session && g.Data is not null); }

    private ulong Time => (ulong)(Stopwatch.GetElapsedTime(startedAt).Ticks / 1000);

    private static void Put(Socket socket, IPEndPoint to, byte[] packet)
    {
        // The network can be gone for a moment. Silence then ends the connection.
        try { socket.SendTo(packet, to); }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { }
    }

    private async Task Listen(Socket socket, bool isData)
    {
        var buffer = new byte[65536];
        EndPoint anyone = new IPEndPoint(((IPEndPoint)socket.LocalEndPoint!).AddressFamily == AddressFamily.InterNetworkV6 ? IPAddress.IPv6Any : IPAddress.Any, 0);
        while (!closing.IsCancellationRequested)
        {
            try
            {
                var got = await socket.ReceiveFromAsync(buffer, SocketFlags.None, anyone, closing.Token);
                Hear(buffer.AsSpan(0, got.ReceivedBytes), (IPEndPoint)got.RemoteEndPoint, isData);
            }
            // Windows reports here that an earlier packet found nobody.
            catch (SocketException) when (!closing.IsCancellationRequested) { await Task.Delay(50); }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or SocketException) { return; }
        }
    }

    private void Hear(ReadOnlySpan<byte> packet, IPEndPoint from, bool isData)
    {
        long at = Stopwatch.GetTimestamp();
        string? command = NetworkMidiCommand.Of(packet);
        if (command == NetworkMidiCommand.Invite && packet.Length >= 16)
        {
            Invited(packet, from, isData);
            return;
        }
        uint session = NetworkMidiCommand.Number(packet, command switch { null => 8, NetworkMidiCommand.End => 12, _ => 4 });
        Guest? guest;
        IReadOnlyList<byte[]> messages = [];
        lock (gate)
        {
            guest = guests.FirstOrDefault(g => g.Session == session && g.Control.Address.Equals(from.Address));
            if (guest is null) return;
            guest.HeardAt = at;
            if (command == NetworkMidiCommand.End) guests.Remove(guest);
            else if (command is null && isData && guest.Data is not null) messages = guest.Reader.Read(packet);
        }
        if (command == NetworkMidiCommand.End) owner.Tell();
        else if (command == NetworkMidiCommand.Clock && isData && packet.Length >= 36 && packet[8] == 0) Put(data, from, NetworkMidiCommand.Time(id, 1, NetworkMidiCommand.Long(packet, 12), Time));
        foreach (byte[] message in messages) owner.Hear(message, at);
    }

    /// <summary>It asks on one port and then on the other, and again when an answer got lost.</summary>
    private void Invited(ReadOnlySpan<byte> packet, IPEndPoint from, bool isData)
    {
        uint token = NetworkMidiCommand.Number(packet, 8), session = NetworkMidiCommand.Number(packet, 12);
        var text = packet[16..];
        if (text.IndexOf((byte)0) is >= 0 and var end) text = text[..end];
        string name = System.Text.Encoding.UTF8.GetString(text[..Math.Min(text.Length, 200)]).Trim();
        bool accepts, joined = false;
        // A connection this computer made is enough, and it's never connected to itself.
        bool twice = session == id || owner.HasJoined(session);
        lock (gate)
        {
            var guest = guests.FirstOrDefault(g => g.Session == session && g.Control.Address.Equals(from.Address));
            if (isData)
            {
                accepts = guest is not null && guest.Token == token;
                if (accepts) (joined, guest!.Data) = (guest.Data is null, from);
            }
            else if (twice || guest is null && guests.Count >= MostGuests) accepts = false;
            else
            {
                accepts = true;
                if (guest is not null && guest.Token != token)
                {
                    // It started over, for example after its app closed without a word.
                    guests.Remove(guest);
                    guest = null;
                }
                if (guest is null) guests.Add(new(session, token, name.Length > 0 ? name : from.Address.ToString(), from));
                else guest.Control = from;
            }
        }
        Put(isData ? data : control, from, NetworkMidiCommand.Session(accepts ? NetworkMidiCommand.Accept : NetworkMidiCommand.Refuse, token, id, accepts ? owner.Name : null));
        if (joined) owner.Tell();
    }

    /// <summary>Says how far each guest's packets got, and forgets the ones that went quiet.</summary>
    private async Task Keep()
    {
        var wait = TimeSpan.FromTicks(Math.Min(TimeSpan.TicksPerSecond, pace.FirstClocks.Ticks));
        try
        {
            while (true)
            {
                await Task.Delay(wait, closing.Token);
                var gone = new List<Guest>();
                lock (gate)
                {
                    foreach (var guest in guests)
                    {
                        // The one that connects sends the time, and how often is up to it.
                        if (Stopwatch.GetElapsedTime(guest.HeardAt) > pace.Silence * 2) gone.Add(guest);
                        else if (guest.Reader.Sequence is { } heard && heard != guest.Told)
                        {
                            guest.Told = heard;
                            Put(control, guest.Control, NetworkMidiCommand.Received(id, heard));
                        }
                    }
                }
                LetGo(gone);
            }
        }
        catch (OperationCanceledException) { }
    }

    public void LetGo(string name)
    {
        List<Guest> these;
        lock (gate) these = [.. guests.Where(g => g.Name == name)];
        LetGo(these);
    }

    public void LetGo(uint session)
    {
        List<Guest> these;
        lock (gate) these = [.. guests.Where(g => g.Session == session)];
        LetGo(these);
    }

    private void LetGo(List<Guest> these)
    {
        if (these.Count == 0) return;
        lock (gate) guests.RemoveAll(these.Contains);
        foreach (var guest in these) Put(control, guest.Control, NetworkMidiCommand.Session(NetworkMidiCommand.End, guest.Token, id));
        owner.Tell();
    }

    /// <summary>Sends one complete message to every guest. False when there's none.</summary>
    public bool Send(byte[] message)
    {
        lock (gate)
        {
            bool sent = false;
            foreach (var guest in guests)
            {
                if (guest.Data is not { } to) continue;
                foreach (byte[] part in RtpMidi.Split(message)) Put(data, to, RtpMidi.Packet(part, ++guest.Sequence, (uint)Time, id));
                sent = true;
            }
            return sent;
        }
    }

    public void Dispose()
    {
        announced.Dispose();
        List<Guest> these;
        lock (gate) these = [.. guests];
        LetGo(these);
        closing.Cancel();
        control.Dispose();
        data.Dispose();
    }
}
