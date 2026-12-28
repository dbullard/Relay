using System.Net;
using System.Net.Sockets;

namespace Relay.Core;

/// <summary>
/// Tells the network about one service on this computer over Bonjour, until it's disposed. Reading and writing the
/// messages is <see cref="Bonjour"/>'s.
/// </summary>
public sealed class ServiceAnnouncer : IDisposable
{
    private readonly object gate = new();
    private readonly string service, name, host;
    private readonly int port;
    private readonly CancellationTokenSource stopping = new();
    private readonly Socket? socket;
    private int renames;

    /// <param name="type">Such as "_apple-midi._udp".</param>
    public ServiceAnnouncer(string type, string name, int port) : this(type, name, port, listens: true) { }

    internal ServiceAnnouncer(string type, string name, int port, bool listens)
    {
        (service, this.name, this.port, host) = (type.TrimEnd('.') + ".local", name, port, $"relay-{Random.Shared.NextInt64():x16}.local");
        if (!listens) return;
        try { socket = Bonjour.Open(); }
        // Another app keeps the port to itself. Other computers can still connect by address.
        catch (SocketException) { return; }
        _ = Task.Run(Listen);
        _ = Task.Run(Repeat);
    }

    /// <summary>The name other computers see.</summary>
    public string Instance => Bonjour.Name(name, renames);

    private byte[] Announcement(bool goodbye = false, Bonjour.Packet? replyTo = null) => Bonjour.Announcement(service, Instance, host, port, [], goodbye, replyTo);

    private void Send(byte[] message)
    {
        if (socket is not null && !stopping.IsCancellationRequested) Bonjour.SendEverywhere(socket, message);
    }

    private async Task Repeat()
    {
        try
        {
            for (int round = 0; ; round++)
            {
                lock (gate) Send(Announcement());
                await Task.Delay(TimeSpan.FromSeconds(round < 3 ? 1 : 60), stopping.Token);
            }
        }
        catch (OperationCanceledException) { }
    }

    private async Task Listen()
    {
        byte[] buffer = new byte[9000];
        while (!stopping.IsCancellationRequested)
        {
            try
            {
                var got = await socket!.ReceiveFromAsync(buffer, SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), stopping.Token);
                var from = (IPEndPoint)got.RemoteEndPoint;
                lock (gate)
                    foreach (var (message, answersAll) in Answer(buffer.AsSpan(0, got.ReceivedBytes), from, Bonjour.Addresses().Contains(from.Address)))
                    {
                        if (answersAll) Send(message);
                        else if (!stopping.IsCancellationRequested) socket.SendTo(message, from);
                    }
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            // Windows reports an earlier message nobody received here; the socket still works.
            catch (SocketException) { }
        }
    }

    /// <summary>What to say to a message, and whether everyone gets it or only who asked.</summary>
    internal IReadOnlyList<(byte[] Message, bool ToAll)> Answer(ReadOnlySpan<byte> data, IPEndPoint from, bool isThisComputer)
    {
        if (Bonjour.Packet.Read(data) is not { } packet) return [];
        if (packet.IsResponse)
        {
            // Another computer has this name. Of two, one has to take another, and that's this one.
            if (isThisComputer || !packet.Records.Any(r => r.Port > 0 && r.Ttl > 0 && r.Name.Equals($"{Instance}.{service}", StringComparison.OrdinalIgnoreCase))) return [];
            renames++;
            return [(Announcement(), true)];
        }
        var answers = new List<(byte[], bool)>();
        if (Bonjour.AsksForList(packet)) answers.Add((Bonjour.InList(service), true));
        // A simple client asks from its own port and only hears an answer sent back there.
        if (Bonjour.AsksFor(packet, service, Instance, host)) answers.Add(from.Port == 5353 ? (Announcement(), true) : (Announcement(replyTo: packet), false));
        return answers;
    }

    public void Dispose()
    {
        lock (gate)
        {
            if (stopping.IsCancellationRequested) return;
            Send(Announcement(goodbye: true));
            stopping.Cancel();
            socket?.Dispose();
        }
    }
}
