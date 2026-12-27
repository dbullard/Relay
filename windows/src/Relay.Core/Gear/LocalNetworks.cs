using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;

namespace Relay.Core.Gear;

/// <summary>A network this computer is on: its own address there, and how much of it names the network.</summary>
public readonly record struct Subnet(uint Address, int Prefix)
{
    // A bigger network than this would take minutes to go through, so only the part around this computer is.
    private const int MostHosts = 512;

    public uint Mask => Prefix <= 0 ? 0 : uint.MaxValue << (32 - Prefix);
    public IPAddress Own => Ip(Address);
    public IPAddress Broadcast => Ip(Address | ~Mask);
    public bool IsLinkLocal => Address >> 16 == 0xA9FE;

    /// <summary>Only networks a building runs itself. Nothing on the internet is ever scanned.</summary>
    public bool IsPrivate => Address >> 24 == 10 || Address >> 20 == 0xAC1 || Address >> 16 == 0xC0A8 || IsLinkLocal;

    /// <summary>Every other address on it.</summary>
    public IEnumerable<string> Hosts
    {
        get
        {
            var part = ~Mask <= MostHosts ? this : this with { Prefix = 24 };
            uint first = (part.Address & part.Mask) + 1, last = (part.Address | ~part.Mask) - 1, own = Address;
            for (uint host = first; host <= last && host >= first; host++)
                if (host != own) yield return Ip(host).ToString();
        }
    }

    public static Subnet? Around(string host) => IPAddress.TryParse(host, out var ip) && ip.AddressFamily == AddressFamily.InterNetwork && new Subnet(Number(ip), 24) is { IsPrivate: true } found ? found : null;
    public static Subnet Of(IPAddress address, int prefix) => new(Number(address), prefix);

    private static uint Number(IPAddress ip) => System.Buffers.Binary.BinaryPrimitives.ReadUInt32BigEndian(ip.GetAddressBytes());

    private static IPAddress Ip(uint number)
    {
        Span<byte> bytes = stackalloc byte[4];
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(bytes, number);
        return new(bytes);
    }

    /// <summary>The networks this computer is on, the ones that lead somewhere first.</summary>
    public static IReadOnlyList<Subnet> Local()
    {
        try
        {
            return [.. NetworkInterface.GetAllNetworkInterfaces()
                // A PC with virtual machines has networks inside itself, with nothing on them.
                .Where(n => n.OperationalStatus == OperationalStatus.Up && n.NetworkInterfaceType is not (NetworkInterfaceType.Loopback or NetworkInterfaceType.Tunnel)
                    && !Virtual.Any(v => $"{n.Name} {n.Description}".Contains(v, StringComparison.OrdinalIgnoreCase)))
                .Select(n => n.GetIPProperties()).OrderByDescending(p => p.GatewayAddresses.Count > 0)
                .SelectMany(p => p.UnicastAddresses).Where(a => a.Address.AddressFamily == AddressFamily.InterNetwork)
                .Select(a => Of(a.Address, a.PrefixLength)).Where(s => s.IsPrivate && s.Prefix < 31).Distinct().OrderBy(s => s.IsLinkLocal)];
        }
        catch (NetworkInformationException) { return []; }
    }

    private static readonly string[] Virtual = ["vEthernet", "Hyper-V", "VirtualBox", "VMware", "Npcap Loopback"];
}

/// <summary>A UDP port that can talk with anything on the network, unlike <see cref="IGearDatagrams"/>.</summary>
public interface IOpenPort : IDisposable
{
    int LocalPort { get; }

    /// <summary>To one address, a broadcast address, or a group. A group is told on every network.</summary>
    Task Send(ReadOnlyMemory<byte> data, IPEndPoint to, CancellationToken stop);
    Task<(byte[] Data, IPEndPoint From)> Receive(CancellationToken stop);
}

/// <param name="Port">0 takes any free one.</param>
/// <param name="Group">A group whose messages should come in too.</param>
/// <param name="IsShared">Whether other apps may use the port at the same time.</param>
public sealed record PortChoice(int Port = 0, IPAddress? Group = null, bool IsShared = false);

internal sealed class OpenPort(Socket socket) : IOpenPort
{
    private readonly byte[] buffer = new byte[65536];

    public int LocalPort { get; } = ((IPEndPoint)socket.LocalEndPoint!).Port;

    public static IOpenPort Open(PortChoice choice)
    {
        var socket = new Socket(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp) { EnableBroadcast = true };
        try
        {
            // Without this, Windows ends every wait with an error once anything has refused one message.
            if (OperatingSystem.IsWindows()) socket.IOControl(unchecked((int)0x9800000C), [0], null);
            if (choice.IsShared) socket.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
            else socket.ExclusiveAddressUse = true;
            socket.Bind(new IPEndPoint(IPAddress.Any, choice.Port));
            if (choice.Group is { } group)
                foreach (var address in Bonjour.Addresses())
                {
                    try { socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.AddMembership, new MulticastOption(group, address)); }
                    catch (SocketException) { }
                }
            return new OpenPort(socket);
        }
        catch (SocketException e)
        {
            socket.Dispose();
            throw new GearException(e.SocketErrorCode is SocketError.AddressAlreadyInUse or SocketError.AccessDenied
                ? $"Another app is using port {choice.Port} on this computer." : GearNetwork.Reason(e));
        }
    }

    public async Task Send(ReadOnlyMemory<byte> data, IPEndPoint to, CancellationToken stop)
    {
        try
        {
            if (to.Address.GetAddressBytes()[0] is < 224 or > 239)
            {
                await socket.SendToAsync(data, SocketFlags.None, to, stop);
                return;
            }
            foreach (var address in Bonjour.Addresses())
            {
                socket.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, address.GetAddressBytes());
                try { await socket.SendToAsync(data, SocketFlags.None, to, stop); }
                catch (SocketException) { }
            }
        }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { throw new GearException(GearNetwork.Reason(e)); }
    }

    public async Task<(byte[] Data, IPEndPoint From)> Receive(CancellationToken stop)
    {
        try
        {
            var got = await socket.ReceiveFromAsync(buffer.AsMemory(), SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), stop);
            return (buffer[..got.ReceivedBytes], (IPEndPoint)got.RemoteEndPoint);
        }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { throw new GearException(GearNetwork.Reason(e)); }
    }

    public void Dispose() => socket.Dispose();
}
