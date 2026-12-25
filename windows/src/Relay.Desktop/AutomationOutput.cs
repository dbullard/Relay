using System.Net;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Text;
using Avalonia.Threading;
using Relay.Core.Automation;

namespace Relay.Desktop;

/// <summary>Where automations' OSC, MIDI and web requests really leave this computer.</summary>
public sealed class AutomationOutput(IMidiPorts midi) : IAutomationOutput, IDisposable
{
    private readonly HttpClient http = new() { Timeout = Timeout.InfiniteTimeSpan };

    public async Task<bool> SendOsc(string host, int port, byte[] message)
    {
        try
        {
            // A name can take a while to look up, so this waits off the window's thread.
            var addresses = IPAddress.TryParse(host, out var typed) ? [typed] : await Dns.GetHostAddressesAsync(host).WaitAsync(TimeSpan.FromSeconds(5));
            var address = addresses.FirstOrDefault(a => a.AddressFamily == AddressFamily.InterNetwork) ?? addresses.FirstOrDefault();
            if (address is null) return false;
            using var socket = new UdpClient(address.AddressFamily) { EnableBroadcast = address.AddressFamily == AddressFamily.InterNetwork };
            return await socket.SendAsync(message, new IPEndPoint(address, port)) == message.Length;
        }
        catch (Exception e) when (e is SocketException or ArgumentException or TimeoutException or InvalidOperationException) { return false; }
    }

    public bool SendMidi(byte[] message, int? destination) => midi.Send(message, destination);

    public async Task<(bool Sent, string Text)> SendHttp(HttpSend request)
    {
        try
        {
            using var message = new HttpRequestMessage(new HttpMethod(request.Method), request.Url);
            if (request.Body.Length > 0) message.Content = new ByteArrayContent(Encoding.UTF8.GetBytes(request.Body));
            foreach (var (name, value) in request.Headers)
            {
                if (message.Headers.TryAddWithoutValidation(name, value)) continue;
                message.Content ??= new ByteArrayContent([]);
                message.Content.Headers.Remove(name);
                message.Content.Headers.TryAddWithoutValidation(name, value);
            }
            // What the Mac's own networking says about a body when nothing else does.
            if (request.Body.Length > 0 && message.Content!.Headers.ContentType is null)
                message.Content.Headers.ContentType = new MediaTypeHeaderValue("application/x-www-form-urlencoded");
            using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(Math.Clamp(request.TimeoutSeconds, 1, 600)));
            using var answer = await http.SendAsync(message, HttpCompletionOption.ResponseHeadersRead, stop.Token);
            int code = (int)answer.StatusCode;
            return answer.IsSuccessStatusCode ? (true, $"HTTP {code}") : (false, $"HTTP {code}{(answer.ReasonPhrase is { Length: > 0 } why ? $" ({why})" : "")}");
        }
        catch (OperationCanceledException) { return (false, "The request timed out."); }
        catch (Exception e) when (e is HttpRequestException or InvalidOperationException or FormatException or ArgumentException) { return (false, "The request failed."); }
    }

    public void Dispose() => http.Dispose();
}

/// <summary>Listens for OSC on the ports automations use, and on no others.</summary>
public sealed class OscInput(Action<OscMessage, int> received) : IDisposable
{
    private readonly Dictionary<int, UdpClient> open = [];
    private readonly HashSet<int> refused = [];

    public bool IsListening(int port) => open.ContainsKey(port);

    /// <summary>Another program has this port.</summary>
    public bool IsRefused(int port) => refused.Contains(port);

    public void Listen(IReadOnlySet<int> ports)
    {
        foreach (int port in open.Keys.Where(p => !ports.Contains(p)).ToList())
        {
            open.Remove(port, out var gone);
            gone!.Dispose();
        }
        refused.IntersectWith(ports);
        foreach (int port in ports.Where(p => !open.ContainsKey(p)))
        {
            try
            {
                var socket = new UdpClient(new IPEndPoint(IPAddress.Any, port));
                open[port] = socket;
                refused.Remove(port);
                _ = Read(socket, port);
            }
            catch (SocketException) { refused.Add(port); }
        }
    }

    private async Task Read(UdpClient socket, int port)
    {
        while (true)
        {
            byte[] packet;
            try { packet = (await socket.ReceiveAsync().ConfigureAwait(false)).Buffer; }
            catch (ObjectDisposedException) { return; }
            // Windows reports an earlier send nobody answered as a failed receive. The socket still works.
            catch (SocketException e) when (e.SocketErrorCode is SocketError.ConnectionReset or SocketError.MessageSize) { continue; }
            catch (SocketException) { return; }
            foreach (var message in OscMessage.Parse(packet))
                Dispatcher.UIThread.Post(() => { if (open.GetValueOrDefault(port) == socket) received(message, port); });
        }
    }

    public void Dispose() => Listen(new HashSet<int>());
}
