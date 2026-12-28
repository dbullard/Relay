using System.Buffers.Binary;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text;

namespace Relay.Core;

/// <summary>Another computer with Relay open on this network.</summary>
public sealed record Peer(string DeviceId, string DeviceName, string DeviceKind, IPEndPoint Address, AutomationAd? Automation = null, bool SharesTimecode = false);

/// <summary>What this computer tells the others about itself.</summary>
public sealed record Advert(string DeviceId, string DeviceName, int Port, AutomationAd? Automation = null, bool SharesTimecode = false);

/// <summary>Finds the other computers and lets them find this one. Events can come on any thread.</summary>
public interface INearbyComputers : IDisposable
{
    event Action<Peer>? Found;
    /// <summary>A computer said it is going away.</summary>
    event Action<string>? Left;
    void Start(Advert advert);
    /// <summary>Tells the others that something about this computer changed.</summary>
    void Change(Advert advert);
    void Stop();
}

/// <summary>
/// Bonjour, as Relay for Mac uses it to find others: the service <c>_relay._tcp</c> on this network. Windows has
/// no Bonjour for apps like this one, so this sends and reads the few messages it needs itself. It shares the
/// port with whatever else on the computer listens for them.
/// </summary>
public sealed class Bonjour : INearbyComputers
{
    private const string Service = "_relay._tcp.local", ServiceList = "_services._dns-sd._udp.local";
    private const int A = 1, Ptr = 12, Txt = 16, Srv = 33, Any = 255;
    private const uint HostTtl = 120, ServiceTtl = 4500;
    private static readonly IPAddress Group = IPAddress.Parse("224.0.0.251");
    private static readonly IPEndPoint Everyone = new(Group, 5353);

    private readonly object gate = new();
    private Advert? advert;
    private string instance = "", host = "";
    private int renames;
    private readonly Dictionary<string, int> ports = new(StringComparer.OrdinalIgnoreCase);
    private Socket? socket;
    private CancellationTokenSource? stop;

    public event Action<Peer>? Found;
    public event Action<string>? Left;

    public void Start(Advert advert)
    {
        Stop();
        lock (gate)
        {
            (this.advert, renames) = (advert, 0);
            Name();
            host = $"relay-{new string([.. advert.DeviceId.Where(char.IsAsciiLetterOrDigit)]).ToLowerInvariant()[..12]}.local";
            stop = new();
            socket = Open();
        }
        var token = stop.Token;
        _ = Task.Run(() => Listen(token), token);
        _ = Task.Run(() => Repeat(token), token);
    }

    public void Change(Advert advert)
    {
        CancellationToken token;
        lock (gate)
        {
            if (stop is null) return;
            (this.advert, token) = (advert, stop.Token);
            Send(Announcement(goodbye: false));
        }
        _ = Again();

        // One message can get lost, and who sends the automations hangs on this one.
        async Task Again()
        {
            try { await Task.Delay(TimeSpan.FromSeconds(1), token); }
            catch (OperationCanceledException) { return; }
            lock (gate)
                if (!token.IsCancellationRequested) Send(Announcement(goodbye: false));
        }
    }

    public void Stop()
    {
        lock (gate)
        {
            if (stop is null) return;
            Send(Announcement(goodbye: true));
            stop.Cancel();
            socket?.Dispose();
            (stop, socket, advert) = (null, null, null);
        }
    }

    public void Dispose() => Stop();

    private void Name()
    {
        // A label holds at most 63 bytes. Two computers with one name can't both have it here.
        instance = Name(advert!.DeviceName, renames);
    }

    /// <summary>A name that fits, with a number behind it once another computer turns out to have it.</summary>
    internal static string Name(string name, int renames)
    {
        string suffix = renames == 0 ? "" : $" ({renames + 1})";
        while (Encoding.UTF8.GetByteCount(name + suffix) > 63) name = name[..^1];
        return name + suffix;
    }

    internal static Socket Open()
    {
        var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp) { MulticastLoopback = true };
        socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        socket.Bind(new IPEndPoint(IPAddress.Any, 5353));
        socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastTimeToLive, 255);
        return socket;
    }

    /// <summary>The addresses of this computer that reach a network, so a virtual or unplugged adapter is no dead end.</summary>
    internal static IReadOnlyList<IPAddress> Addresses()
    {
        try
        {
            return NetworkInterface.GetAllNetworkInterfaces()
                .Where(n => n.OperationalStatus == OperationalStatus.Up && n.SupportsMulticast && n.NetworkInterfaceType != NetworkInterfaceType.Loopback)
                .SelectMany(n => n.GetIPProperties().UnicastAddresses).Select(a => a.Address)
                .Where(a => a.AddressFamily == AddressFamily.InterNetwork).Distinct().ToList();
        }
        catch (NetworkInformationException) { return []; }
    }

    private async Task Repeat(CancellationToken token)
    {
        try
        {
            // Often at first, so computers find each other at once, then only to notice changes.
            foreach (int seconds in new[] { 0, 1, 2 })
            {
                await Task.Delay(TimeSpan.FromSeconds(seconds), token);
                Round();
            }
            while (true)
            {
                await Task.Delay(TimeSpan.FromSeconds(10), token);
                Round();
            }
        }
        catch (OperationCanceledException) { }

        void Round()
        {
            lock (gate)
            {
                if (token.IsCancellationRequested) return;
                Send(Announcement(goodbye: false));
                Send(Message(response: false, w => Question(w, Service, Ptr)));
            }
        }
    }

    private async Task Listen(CancellationToken token)
    {
        byte[] buffer = new byte[9000];
        while (!token.IsCancellationRequested)
        {
            try
            {
                var got = await socket!.ReceiveFromAsync(buffer, SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), token);
                if (Packet.Read(buffer.AsSpan(0, got.ReceivedBytes)) is { } packet) Handle(packet, (IPEndPoint)got.RemoteEndPoint);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or NullReferenceException) { return; }
            // Windows reports an earlier message nobody received here; the socket still works.
            catch (SocketException) { }
        }
    }

    private void Send(byte[] message)
    {
        if (socket is not null) SendEverywhere(socket, message);
    }

    /// <summary>What <see cref="ServiceBrowser"/> asks.</summary>
    internal static byte[] Questions(IReadOnlyList<(string Name, int Type)> questions) => Message(response: false, w =>
    {
        foreach (var (name, type) in questions) Question(w, name, type);
    });

    /// <summary>Joins on every network, also ones that came since, and sends there. A failure on one never stops the others.</summary>
    internal static void SendEverywhere(Socket socket, byte[] message)
    {
        foreach (var address in Addresses())
        {
            try { socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership, new MulticastOption(Group, address)); }
            catch (SocketException) { }
            try
            {
                socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, address.GetAddressBytes());
                socket.SendTo(message, Everyone);
            }
            catch (SocketException) { }
        }
    }

    private void Handle(Packet packet, IPEndPoint from)
    {
        if (packet.IsResponse) Learn(packet, from);
        else Answer(packet, from);
    }

    private void Answer(Packet packet, IPEndPoint from)
    {
        lock (gate)
        {
            if (advert is null || socket is null) return;
            if (AsksForList(packet)) Send(InList(Service));
            if (!AsksFor(packet, Service, instance, host)) return;
            // A simple client asks from its own port and only hears an answer sent back there.
            if (from.Port != 5353)
            {
                try { socket.SendTo(Announcement(goodbye: false, packet), from); } catch (SocketException) { }
                return;
            }
            Send(Announcement(goodbye: false));
        }
    }

    internal static bool AsksForList(Packet packet) => packet.Questions.Any(q => Same(q.Name, ServiceList) && (q.Type is Ptr or Any));

    /// <summary>The answer to which kinds of service there are.</summary>
    internal static byte[] InList(string service) => Message(response: true, w => Record(w, ServiceList, Ptr, ServiceTtl, false, d => WriteName(d, service)));

    internal static bool AsksFor(Packet packet, string service, string instance, string host) => packet.Questions.Any(q =>
        (Same(q.Name, service) && (q.Type is Ptr or Any)) || (Same(q.Name, $"{instance}.{service}") && (q.Type is Srv or Txt or Any)) || (Same(q.Name, host) && (q.Type is A or Any)));

    private void Learn(Packet packet, IPEndPoint from)
    {
        foreach (var text in packet.Records.Where(r => r.Type == Txt && r.Name.EndsWith($".{Service}", StringComparison.OrdinalIgnoreCase)))
        {
            var values = text.Texts;
            if (values.GetValueOrDefault("deviceId") is not { Length: > 0 and <= 64 } id) continue;
            lock (gate)
            {
                if (advert is null) return;
                if (id == advert.DeviceId) continue;
                // A Mac takes another name by itself too; of two PCs, one has to keep its own.
                if (Same(text.Name, $"{instance}.{Service}") && text.Ttl > 0
                    && (values.GetValueOrDefault("deviceKind") != "windowsPC" || string.CompareOrdinal(advert.DeviceId, id) > 0))
                {
                    renames++;
                    Name();
                    Send(Announcement(goodbye: false));
                }
            }
            if (text.Ttl == 0 || values.GetValueOrDefault("enabled") == "0")
            {
                lock (gate) ports.Remove(id);
                Left?.Invoke(id);
                continue;
            }
            // A Mac that only has news about its automations sends no port with it.
            int port = packet.Records.FirstOrDefault(r => r.Type == Srv && r.Ttl > 0 && Same(r.Name, text.Name))?.Port ?? KnownPort(id);
            if (port <= 0)
            {
                lock (gate) Send(Message(response: false, w => { Question(w, text.Name, Srv); Question(w, text.Name, Txt); }));
                continue;
            }
            lock (gate)
                if (ports.Count < 256 || ports.ContainsKey(id)) ports[id] = port;
            // The address it speaks from is one this computer can reach; the ones it lists may not be.
            Found?.Invoke(new(id, values.GetValueOrDefault("deviceName") ?? text.Name[..^(Service.Length + 1)],
                values.GetValueOrDefault("deviceKind") ?? "unknown", new(from.Address, port), AutomationAd.From(values), values.GetValueOrDefault("tc") == "1"));
        }
        // Apple's answers can hold only the service's name; ask for the rest.
        foreach (var pointer in packet.Records.Where(r => r.Type == Ptr && r.Ttl > 0 && Same(r.Name, Service)))
        {
            if (packet.Records.Any(r => r.Type == Txt && Same(r.Name, pointer.Target))) continue;
            lock (gate)
                if (!Same(pointer.Target, $"{instance}.{Service}"))
                    Send(Message(response: false, w => { Question(w, pointer.Target, Srv); Question(w, pointer.Target, Txt); }));
        }
    }

    private int KnownPort(string deviceId)
    {
        lock (gate) return ports.GetValueOrDefault(deviceId);
    }

    private static bool Same(string a, string b) => string.Equals(a.TrimEnd('.'), b.TrimEnd('.'), StringComparison.OrdinalIgnoreCase);

    // Messages

    private byte[] Announcement(bool goodbye, Packet? replyTo = null)
    {
        var me = advert!;
        return Announcement(Service, instance, host, me.Port,
        [
            $"deviceId={me.DeviceId}", $"deviceName={me.DeviceName}", "deviceKind=windowsPC", "proto=1", "pairing=1", "enabled=1", me.SharesTimecode ? "tc=1" : "tc=0", .. me.Automation?.ToTexts() ?? [],
        ], goodbye, replyTo);
    }

    /// <summary>What a service on this computer says about itself, or that it's going away.</summary>
    /// <param name="service">Such as "_relay._tcp.local".</param>
    internal static byte[] Announcement(string service, string instance, string host, int port, IReadOnlyList<string> texts, bool goodbye, Packet? replyTo = null)
    {
        string name = $"{instance}.{service}";
        uint Ttl(uint usual) => goodbye ? 0 : replyTo is null ? usual : 10;
        bool unique = replyTo is null;
        return Message(response: true, w =>
        {
            Record(w, service, Ptr, Ttl(ServiceTtl), false, d => WriteService(d, instance, service));
            Record(w, name, Srv, Ttl(HostTtl), unique, d =>
            {
                Short(d, 0);
                Short(d, 0);
                Short(d, port);
                WriteName(d, host);
            }, (instance, service));
            Record(w, name, Txt, Ttl(ServiceTtl), unique, d =>
            {
                // Nothing to say is still one text, an empty one.
                foreach (string entry in texts.DefaultIfEmpty(""))
                {
                    byte[] bytes = Encoding.UTF8.GetBytes(entry);
                    d.Write([(byte)Math.Min(255, bytes.Length)]);
                    d.Write(bytes.AsSpan(0, Math.Min(255, bytes.Length)));
                }
            }, (instance, service));
            if (!goodbye)
                foreach (var address in Addresses()) Record(w, host, A, Ttl(HostTtl), unique, d => d.Write(address.GetAddressBytes()));
        }, replyTo);
    }

    private sealed class Writer
    {
        public readonly MemoryStream Data = new();
        public int Questions, Answers;
    }

    private static byte[] Message(bool response, Action<Writer> body, Packet? replyTo = null)
    {
        var w = new Writer();
        w.Data.Write(new byte[12]);
        if (replyTo is not null) foreach (var q in replyTo.Questions) Question(w, q.Name, q.Type);
        body(w);
        byte[] bytes = w.Data.ToArray();
        BinaryPrimitives.WriteUInt16BigEndian(bytes, (ushort)(replyTo?.Id ?? 0));
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(2), (ushort)(response ? 0x8400 : 0));
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(4), (ushort)w.Questions);
        BinaryPrimitives.WriteUInt16BigEndian(bytes.AsSpan(6), (ushort)w.Answers);
        return bytes;
    }

    private static void Question(Writer w, string name, int type)
    {
        // The name in front of a service is one label, even with dots in it.
        int service = name.LastIndexOf("._", StringComparison.Ordinal) is > 0 and var protocol ? name.LastIndexOf("._", protocol - 1, StringComparison.Ordinal) : -1;
        if (service > 0) WriteLabel(w.Data, name[..service]);
        WriteName(w.Data, service > 0 ? name[(service + 1)..] : name);
        Short(w.Data, type);
        Short(w.Data, 1);
        w.Questions++;
    }

    /// <param name="named">The computer's name and the service, since the name can itself hold dots.</param>
    private static void Record(Writer w, string name, int type, uint ttl, bool unique, Action<Stream> write, (string Label, string Service)? named = null)
    {
        if (named is not { } n) WriteName(w.Data, name);
        else WriteService(w.Data, n.Label, n.Service);
        Short(w.Data, type);
        Short(w.Data, unique ? 0x8001 : 1);
        Short(w.Data, (int)(ttl >> 16));
        Short(w.Data, (int)(ttl & 0xFFFF));
        using var data = new MemoryStream();
        write(data);
        Short(w.Data, (int)data.Length);
        data.WriteTo(w.Data);
        w.Answers++;
    }

    private static void WriteService(Stream s, string label, string service)
    {
        WriteLabel(s, label);
        WriteName(s, service);
    }

    private static void WriteName(Stream s, string name)
    {
        foreach (string label in name.Split('.', StringSplitOptions.RemoveEmptyEntries)) WriteLabel(s, label);
        s.WriteByte(0);
    }

    private static void WriteLabel(Stream s, string label)
    {
        byte[] bytes = Encoding.UTF8.GetBytes(label);
        s.WriteByte((byte)Math.Min(63, bytes.Length));
        s.Write(bytes.AsSpan(0, Math.Min(63, bytes.Length)));
    }

    private static void Short(Stream s, int value)
    {
        s.WriteByte((byte)(value >> 8));
        s.WriteByte((byte)value);
    }

    internal sealed record Asked(string Name, int Type);

    internal sealed record Entry(string Name, int Type, uint Ttl, int Port, string Target, IReadOnlyDictionary<string, string> Texts);

    /// <summary>One message read from the network. Anyone can send one, so nothing in it is trusted.</summary>
    internal sealed record Packet(int Id, bool IsResponse, IReadOnlyList<Asked> Questions, IReadOnlyList<Entry> Records)
    {
        public static Packet? Read(ReadOnlySpan<byte> data)
        {
            if (data.Length < 12) return null;
            int at = 12;
            int U16(ReadOnlySpan<byte> d, int i) => i + 2 <= d.Length ? BinaryPrimitives.ReadUInt16BigEndian(d[i..]) : -1;
            var questions = new List<Asked>();
            var records = new List<Entry>();
            for (int n = U16(data, 4); n > 0; n--)
            {
                if (ReadName(data, ref at) is not { } name || at + 4 > data.Length) return null;
                questions.Add(new(name, U16(data, at)));
                at += 4;
            }
            for (int n = U16(data, 6) + U16(data, 8) + U16(data, 10); n > 0; n--)
            {
                if (ReadName(data, ref at) is not { } name || at + 10 > data.Length) return null;
                int type = U16(data, at), length = U16(data, at + 8);
                uint ttl = BinaryPrimitives.ReadUInt32BigEndian(data[(at + 4)..]);
                at += 10;
                if (at + length > data.Length) return null;
                int inside = at, port = 0;
                string target = "";
                var texts = new Dictionary<string, string>();
                switch (type)
                {
                    case Ptr:
                        target = ReadName(data, ref inside) ?? "";
                        break;
                    case Srv when length > 6:
                        port = U16(data, at + 4);
                        inside += 6;
                        target = ReadName(data, ref inside) ?? "";
                        break;
                    case Txt:
                        while (inside < at + length)
                        {
                            int size = data[inside++];
                            if (inside + size > at + length) break;
                            if (Encoding.UTF8.GetString(data.Slice(inside, size)).Split('=', 2) is [var key, var value]) texts.TryAdd(key, value);
                            inside += size;
                        }
                        break;
                }
                records.Add(new(name, type, ttl, port, target, texts));
                at += length;
            }
            return new(U16(data, 0), (data[2] & 0x80) != 0, questions, records);
        }

        private static string? ReadName(ReadOnlySpan<byte> data, ref int at)
        {
            var name = new StringBuilder();
            int i = at;
            bool jumped = false;
            for (int steps = 0; steps < 128; steps++)
            {
                if (i >= data.Length) return null;
                int size = data[i];
                if (size == 0)
                {
                    if (!jumped) at = i + 1;
                    return name.ToString();
                }
                if ((size & 0xC0) == 0xC0)
                {
                    if (i + 1 >= data.Length) return null;
                    if (!jumped) at = i + 2;
                    jumped = true;
                    i = ((size & 0x3F) << 8) | data[i + 1];
                    continue;
                }
                if (size > 63 || i + 1 + size > data.Length) return null;
                if (name.Length > 0) name.Append('.');
                name.Append(Encoding.UTF8.GetString(data.Slice(i + 1, size)));
                i += size + 1;
            }
            return null;
        }
    }
}
