using System.Buffers;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;

namespace Relay.Core;

public sealed record LinkRequest(string Method, string Target, IReadOnlyDictionary<string, string> Headers, byte[] Body)
{
    public string Path => Target.Split('?', 2)[0];
    public string? Header(string name) => Headers.GetValueOrDefault(name.ToLowerInvariant());

    public string? Query(string name)
    {
        if (Target.Split('?', 2) is not [_, var query]) return null;
        foreach (string part in query.Split('&'))
            if (part.Split('=', 2) is [var key, var value] && key == name) return Uri.UnescapeDataString(value);
        return null;
    }
}

public sealed record LinkResponse(int Status, byte[] Body, string ContentType = "application/json")
{
    public static LinkResponse Json(string json, int status = 200) => new(status, Encoding.UTF8.GetBytes(json));
    public static LinkResponse Json(System.Text.Json.Nodes.JsonNode json, int status = 200) => new(status, SharedTab.Bytes(json));
    public static readonly LinkResponse NotFound = Json("""{"error":"not_found"}""", 404);
    public static readonly LinkResponse Unauthorized = Json("""{"error":"unauthorized"}""", 401);
    public static readonly LinkResponse BadRequest = Json("""{"error":"bad_request"}""", 400);
    public static readonly LinkResponse NoContent = new(204, []);
}

/// <summary>
/// Answers other Relay computers over plain HTTP, one request per connection, as Relay for Mac does. Its own
/// small server because Windows only lets administrators open one with the built-in listener.
/// </summary>
public sealed class LinkServer : IDisposable
{
    private const int MaxHeaderBytes = 16 * 1024, MaxBodyBytes = 16 * 1024 * 1024, MaxConnections = 64;
    private static readonly TimeSpan IdleLimit = TimeSpan.FromSeconds(10);
    private readonly TcpListener listener;
    private readonly Func<LinkRequest, Task<LinkResponse>> answer;
    private readonly CancellationTokenSource stopped = new();
    private int connections;

    public int Port => ((IPEndPoint)listener.LocalEndpoint).Port;

    private LinkServer(TcpListener listener, Func<LinkRequest, Task<LinkResponse>> answer)
    {
        (this.listener, this.answer) = (listener, answer);
        _ = Task.Run(Accept);
    }

    /// <summary>Listens on the port, or on any free one when another program has it: the others are told which.</summary>
    public static LinkServer Start(int port, Func<LinkRequest, Task<LinkResponse>> answer, IPAddress? address = null)
    {
        foreach (int candidate in new[] { port, 0 })
        {
            var listener = new TcpListener(address ?? IPAddress.Any, candidate);
            try
            {
                listener.Start();
                return new(listener, answer);
            }
            catch (SocketException) when (candidate != 0) { listener.Dispose(); }
        }
        throw new InvalidOperationException("No free port.");
    }

    private async Task Accept()
    {
        while (!stopped.IsCancellationRequested)
        {
            Socket socket;
            try { socket = await listener.AcceptSocketAsync(stopped.Token); }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException or InvalidOperationException) { return; }
            catch (SocketException) { continue; }
            if (Interlocked.Increment(ref connections) > MaxConnections)
            {
                Interlocked.Decrement(ref connections);
                socket.Dispose();
                continue;
            }
            _ = Task.Run(async () =>
            {
                try { await Serve(socket); }
                catch (Exception e) when (e is IOException or SocketException or OperationCanceledException or ObjectDisposedException) { }
                finally
                {
                    socket.Dispose();
                    Interlocked.Decrement(ref connections);
                }
            });
        }
    }

    private async Task Serve(Socket socket)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(stopped.Token);
        await using var stream = new NetworkStream(socket);
        var (request, refused) = await Read(stream, limit);
        limit.CancelAfter(Timeout.InfiniteTimeSpan);
        var response = refused ?? await answer(request!);
        limit.CancelAfter(IdleLimit * 2);
        string head = string.Create(CultureInfo.InvariantCulture,
            $"HTTP/1.1 {response.Status} {(HttpStatusCode)response.Status}\r\nContent-Type: {response.ContentType}\r\nContent-Length: {response.Body.Length}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n");
        await stream.WriteAsync(Encoding.ASCII.GetBytes(head), limit.Token);
        await stream.WriteAsync(response.Body, limit.Token);
        socket.Shutdown(SocketShutdown.Send);
        // Closing while the other side is still sending would cut off the answer.
        byte[] rest = new byte[1024];
        while (await stream.ReadAsync(rest, limit.Token) > 0) { }
    }

    internal static async Task<(LinkRequest?, LinkResponse?)> Read(Stream stream, CancellationTokenSource limit)
    {
        var data = new ArrayBufferWriter<byte>();
        int end;
        while ((end = data.WrittenSpan.IndexOf("\r\n\r\n"u8)) < 0)
        {
            if (data.WrittenCount > MaxHeaderBytes) return (null, LinkResponse.Json("""{"error":"headers_too_large"}""", 431));
            if (!await More()) return (null, LinkResponse.BadRequest);
        }
        if (end > MaxHeaderBytes) return (null, LinkResponse.Json("""{"error":"headers_too_large"}""", 431));
        string[] lines = Encoding.UTF8.GetString(data.WrittenSpan[..end]).Split("\r\n");
        if (lines[0].Split(' ') is not [var method, var target, var version] || !version.StartsWith("HTTP/1.", StringComparison.Ordinal) || !target.StartsWith('/'))
            return (null, LinkResponse.BadRequest);
        var headers = new Dictionary<string, string>();
        foreach (string line in lines.Skip(1))
            if (line.Split(':', 2) is [var name, var value]) headers[name.Trim().ToLowerInvariant()] = value.Trim();
        int length = 0;
        if (headers.TryGetValue("content-length", out string? text) && !int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out length))
            return (null, LinkResponse.BadRequest);
        if (length > MaxBodyBytes) return (null, LinkResponse.Json("""{"error":"body_too_large"}""", 413));
        while (data.WrittenCount < end + 4 + length)
            if (!await More()) return (null, LinkResponse.BadRequest);
        return (new(method, target, headers, data.WrittenSpan.Slice(end + 4, length).ToArray()), null);

        async Task<bool> More()
        {
            limit.CancelAfter(IdleLimit);
            int read = await stream.ReadAsync(data.GetMemory(16 * 1024), limit.Token);
            data.Advance(read);
            return read > 0;
        }
    }

    public void Dispose()
    {
        stopped.Cancel();
        listener.Dispose();
    }
}
