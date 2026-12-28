using System.Diagnostics;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>Gear didn't answer, or answered something else. The message is written for the person.</summary>
public sealed class GearException(string message, bool answered = false, bool timedOut = false) : Exception(message)
{
    /// <summary>It did answer, but refused. Trying it another way won't help.</summary>
    public bool Answered { get; } = answered;
    /// <summary>No answer came, so what was asked may still have happened.</summary>
    public bool TimedOut { get; } = timedOut;
}

public interface IGearSocket : IDisposable
{
    Task Send(string text, CancellationToken stop);

    /// <summary>The next message, or null once the other end has closed.</summary>
    Task<string?> Receive(CancellationToken stop);
}

/// <summary>Messages to and from one address over UDP.</summary>
public interface IGearDatagrams : IDisposable
{
    /// <summary>The port on this computer, for gear that has to be told where to answer.</summary>
    int LocalPort { get; }
    Task Send(ReadOnlyMemory<byte> data, CancellationToken stop);
    Task<byte[]> Receive(CancellationToken stop);
}

/// <summary>How gear is reached: web requests, sockets and the clock. Tests put stand-ins here.</summary>
public sealed class GearNetwork
{
    // Gear is on the local network, so a computer's web proxy never applies.
    private readonly HttpClient http;
    /// <summary>For services on the internet, which may be behind that proxy.</summary>
    private readonly HttpClient web;

    public GearNetwork(HttpMessageHandler? handler = null)
    {
        web = new(handler ?? new SocketsHttpHandler { ConnectTimeout = TimeSpan.FromSeconds(5), PooledConnectionLifetime = TimeSpan.FromMinutes(5) }) { Timeout = Timeout.InfiniteTimeSpan };
        http = new(handler ?? new SocketsHttpHandler { UseProxy = false, ConnectTimeout = TimeSpan.FromSeconds(3), PooledConnectionLifetime = TimeSpan.FromMinutes(5) })
        {
            Timeout = Timeout.InfiniteTimeSpan,
        };
    }

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;

    /// <summary>Nanoseconds on a clock that never jumps, as the one on the wall can. Timecode counts on it.</summary>
    public Func<long> Clock { get; init; } = () => (long)(Stopwatch.GetTimestamp() * (1e9 / Stopwatch.Frequency));

    /// <summary>Waits, and comes back early instead of throwing when stopped.</summary>
    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = async (time, stop) =>
    {
        try { await Task.Delay(time, stop); }
        catch (OperationCanceledException) { }
    };

    public Func<Uri, CancellationToken, Task<IGearSocket>> OpenSocket { get; init; } = WebGearSocket.Open;

    /// <summary>A plain connection, for gear that talks in lines or bytes.</summary>
    public Func<Endpoint, CancellationToken, Task<Stream>> OpenTcp { get; init; } = async (endpoint, stop) =>
    {
        var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
        try
        {
            await socket.ConnectAsync(endpoint.Host, endpoint.Port, stop);
            return new NetworkStream(socket, true);
        }
        catch
        {
            socket.Dispose();
            throw;
        }
    };

    /// <summary>Opens a port of its own to talk over UDP, or the port asked for when the gear only answers to that one.</summary>
    public Func<Endpoint, int, CancellationToken, Task<IGearDatagrams>> OpenUdp { get; init; } = GearDatagrams.Open;

    /// <summary>A UDP port for finding gear, open to every address. Throws a <see cref="GearException"/> when it's taken.</summary>
    public Func<PortChoice, IOpenPort> OpenPort { get; init; } = Gear.OpenPort.Open;

    /// <summary>Looks for services by type over Bonjour.</summary>
    public Func<string[], IServiceBrowser> Browse { get; init; } = types => new ServiceBrowser(types);

    /// <summary>The networks this computer is on.</summary>
    public Func<IReadOnlyList<Subnet>> Networks { get; init; } = Subnet.Local;

    /// <summary>The address this computer has on the network that leads there. Nothing is sent to find out.</summary>
    public Func<IPAddress, IPAddress?> OwnAddress { get; init; } = there =>
    {
        try
        {
            using var socket = new Socket(there.AddressFamily, SocketType.Dgram, ProtocolType.Udp);
            socket.Connect(there, 9);
            return (socket.LocalEndPoint as IPEndPoint)?.Address;
        }
        catch (SocketException) { return null; }
    };

    /// <summary>A secure read from gear with its own certificate: address, path, password, trusted fingerprint.</summary>
    public Func<Endpoint, string, string, string?, CancellationToken, Task<(JsonNode? Answer, string? Untrusted)>> GetPinned { get; init; } = PinnedWeb.Get;

    /// <summary>
    /// A secure connection to gear with its own certificate, and that certificate's fingerprint. With no trusted
    /// one yet, any is taken, and the caller remembers it.
    /// </summary>
    public Func<Endpoint, string?, CancellationToken, Task<(Stream Stream, string Fingerprint)>> OpenTls { get; init; } = PinnedWeb.Open;

    /// <summary>A request to a Hue bridge: method, address, path, key, body, and the ID of the bridge it has to be. The last part of the answer is the bridge that gave it.</summary>
    public Func<HttpMethod, string, string, string, JsonNode?, string?, CancellationToken, Task<(int Status, byte[] Body, string? Bridge)>> AskHue { get; init; } = HueWeb.Ask;

    public async Task<byte[]> Send(HttpMethod method, Endpoint endpoint, string path, TimeSpan limit, CancellationToken stop,
        JsonNode? body = null, Action<HttpRequestHeaders>? headers = null)
    {
        var (status, answer) = await Ask(method, endpoint, path, limit, stop, body, headers);
        return status is >= 200 and < 300 ? answer : throw new GearException($"It answered with error {status}.", true);
    }

    /// <summary>The same, for gear whose status says more than that it didn't work.</summary>
    public Task<(int Status, byte[] Body)> Ask(HttpMethod method, Endpoint endpoint, string path, TimeSpan limit, CancellationToken stop,
        JsonNode? body = null, Action<HttpRequestHeaders>? headers = null) =>
        Fetch(http, method, endpoint.Url(path) ?? throw new GearException($"{endpoint} isn't an address Relay can use."), limit, stop, body, headers);

    /// <summary>The same, for a service on the internet.</summary>
    public Task<(int Status, byte[] Body)> AskWeb(HttpMethod method, Uri url, TimeSpan limit, CancellationToken stop, JsonNode? body = null, Action<HttpRequestHeaders>? headers = null) =>
        Fetch(web, method, url, limit, stop, body, headers);

    private static async Task<(int Status, byte[] Body)> Fetch(HttpClient http, HttpMethod method, Uri url, TimeSpan limit, CancellationToken stop, JsonNode? body, Action<HttpRequestHeaders>? headers)
    {
        using var request = new HttpRequestMessage(method, url);
        request.Headers.Accept.ParseAdd("application/json, */*");
        headers?.Invoke(request.Headers);
        if (body is not null) request.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(limit);
        try
        {
            using var response = await http.SendAsync(request, limited.Token);
            return ((int)response.StatusCode, await response.Content.ReadAsByteArrayAsync(limited.Token));
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new GearException("The request timed out.", timedOut: true); }
        catch (Exception e) when (e is HttpRequestException or IOException) { throw new GearException(Reason(e)); }
    }

    public async Task<JsonNode?> GetJson(Endpoint endpoint, string path, TimeSpan limit, CancellationToken stop, Action<HttpRequestHeaders>? headers = null)
    {
        byte[] data = await Send(HttpMethod.Get, endpoint, path, limit, stop, null, headers);
        if (data.Length == 0) return null;
        try { return JsonNode.Parse(data); }
        catch (JsonException) { throw new GearException("It answered with something Relay can't read."); }
    }

    public static string Reason(Exception e) => (e as SocketException ?? e.InnerException as SocketException)?.SocketErrorCode switch
    {
        SocketError.ConnectionRefused => "Nothing is listening at that address.",
        SocketError.HostNotFound or SocketError.NoData or SocketError.TryAgain => "No computer has that name.",
        SocketError.TimedOut => "The request timed out.",
        SocketError.NetworkUnreachable or SocketError.HostUnreachable => "That address can't be reached from this network.",
        _ => "The connection was lost.",
    };
}

internal sealed class GearDatagrams(Socket socket, IPEndPoint gear) : IGearDatagrams
{
    private readonly byte[] buffer = new byte[65536];

    public int LocalPort { get; } = ((IPEndPoint)socket.LocalEndPoint!).Port;

    public static async Task<IGearDatagrams> Open(Endpoint endpoint, int localPort, CancellationToken stop)
    {
        try
        {
            var found = await Dns.GetHostAddressesAsync(endpoint.Host, stop);
            var address = found.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork) ?? found.FirstOrDefault()
                ?? throw new SocketException((int)SocketError.HostNotFound);
            var socket = new Socket(address.AddressFamily, SocketType.Dgram, ProtocolType.Udp);
            try
            {
                // Without this, Windows ends every wait with an error once the gear has refused one message.
                if (OperatingSystem.IsWindows()) socket.IOControl(unchecked((int)0x9800000C), [0], null);
                socket.Bind(new IPEndPoint(address.AddressFamily == AddressFamily.InterNetwork ? IPAddress.Any : IPAddress.IPv6Any, localPort));
                return new GearDatagrams(socket, new(address, endpoint.Port));
            }
            catch
            {
                socket.Dispose();
                throw;
            }
        }
        catch (SocketException e)
        {
            throw new GearException(e.SocketErrorCode == SocketError.AddressAlreadyInUse ? $"Another app is using port {localPort} on this computer." : GearNetwork.Reason(e));
        }
    }

    public async Task Send(ReadOnlyMemory<byte> data, CancellationToken stop)
    {
        try { await socket.SendToAsync(data, SocketFlags.None, gear, stop); }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { throw new GearException(GearNetwork.Reason(e)); }
    }

    /// <summary>Some gear answers from another port than the one it listens on, so only the address has to match.</summary>
    public async Task<byte[]> Receive(CancellationToken stop)
    {
        try
        {
            while (true)
            {
                var got = await socket.ReceiveFromAsync(buffer.AsMemory(), SocketFlags.None, new IPEndPoint(gear.AddressFamily == AddressFamily.InterNetwork ? IPAddress.Any : IPAddress.IPv6Any, 0), stop);
                if (((IPEndPoint)got.RemoteEndPoint).Address.Equals(gear.Address)) return buffer[..got.ReceivedBytes];
            }
        }
        catch (Exception e) when (e is SocketException or ObjectDisposedException) { throw new GearException(GearNetwork.Reason(e)); }
    }

    public void Dispose() => socket.Dispose();
}

internal sealed class WebGearSocket(ClientWebSocket socket) : IGearSocket
{
    // Resolume sends its whole state on connecting, which runs to several megabytes.
    private const int Largest = 16 * 1024 * 1024;
    private readonly SemaphoreSlim sending = new(1);

    public static async Task<IGearSocket> Open(Uri url, CancellationToken stop)
    {
        var socket = new ClientWebSocket();
        socket.Options.Proxy = null;
        try
        {
            using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
            limited.CancelAfter(TimeSpan.FromSeconds(5));
            await socket.ConnectAsync(url, limited.Token);
            return new WebGearSocket(socket);
        }
        catch (Exception e) when (e is WebSocketException or OperationCanceledException or HttpRequestException)
        {
            socket.Dispose();
            throw new GearException(e is OperationCanceledException ? "The request timed out." : GearNetwork.Reason(e.InnerException ?? e));
        }
    }

    public async Task Send(string text, CancellationToken stop)
    {
        await sending.WaitAsync(stop);
        try { await socket.SendAsync(Encoding.UTF8.GetBytes(text), WebSocketMessageType.Text, true, stop); }
        catch (Exception e) when (e is WebSocketException or ObjectDisposedException or InvalidOperationException) { throw new GearException("The connection was lost."); }
        finally { sending.Release(); }
    }

    public async Task<string?> Receive(CancellationToken stop)
    {
        var part = new byte[64 * 1024];
        using var whole = new MemoryStream();
        try
        {
            while (true)
            {
                var got = await socket.ReceiveAsync(part.AsMemory(), stop);
                if (got.MessageType == WebSocketMessageType.Close) return null;
                if (whole.Length + got.Count > Largest) throw new GearException("It sent more than Relay can take in.");
                whole.Write(part, 0, got.Count);
                if (got.EndOfMessage) return Encoding.UTF8.GetString(whole.GetBuffer(), 0, (int)whole.Length);
            }
        }
        catch (Exception e) when (e is WebSocketException or ObjectDisposedException or InvalidOperationException) { throw new GearException("The connection was lost."); }
    }

    public void Dispose() => socket.Dispose();
}
