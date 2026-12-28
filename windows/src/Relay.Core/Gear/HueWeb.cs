using System.Collections.Concurrent;
using System.Net.Http.Headers;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>
/// Requests to a Hue bridge. Its certificate is signed by its maker and names the bridge rather than an address, so
/// Windows can't vouch for it. Relay learns the bridge's ID from it on first use, and refuses another bridge later.
/// </summary>
internal static class HueWeb
{
    private sealed class Line(string? expected)
    {
        public string? Seen { get; private set; }
        public string? Refusal { get; private set; }

        public bool Check(X509Certificate? certificate)
        {
            string? name = null;
            if (certificate is not null)
            {
                using var full = new X509Certificate2(certificate);
                name = BridgeId(full.GetNameInfo(X509NameType.SimpleName, false));
            }
            Refusal = Refuse(name, expected, certificate is not null);
            if (Refusal is null) Seen = name;
            return Refusal is null;
        }
    }

    // A bridge takes only a few connections, so each keeps one that's used again.
    private static readonly ConcurrentDictionary<(string Host, string? Bridge), Lazy<(HttpClient Http, Line Line)>> lines = [];

    /// <summary>A bridge's ID in lower case, or null for something else. It's 16 hex digits.</summary>
    public static string? BridgeId(string? text) => text?.Trim().ToLowerInvariant() is { Length: 16 } id && id.All(char.IsAsciiHexDigit) ? id : null;

    /// <summary>Why the one that answered isn't to be talked to, or null.</summary>
    internal static string? Refuse(string? name, string? expected, bool hasCertificate = true) => (name, expected) switch
    {
        _ when !hasCertificate => "The Hue bridge did not present a certificate.",
        (null, null) => "The device at this address did not identify itself as a Hue bridge.",
        (null, { } saved) => $"The device at this address is not the saved Hue bridge {saved.ToUpperInvariant()}.",
        ({ } now, { } saved) when now != saved =>
            $"This address now answers as Hue bridge {now.ToUpperInvariant()}, not the saved bridge {saved.ToUpperInvariant()}. If the bridge was replaced or its IP address changed, update the address or pair again.",
        _ => null,
    };

    private static (HttpClient, Line) Open((string Host, string? Bridge) to)
    {
        var line = new Line(to.Bridge);
        var handler = new SocketsHttpHandler
        {
            UseProxy = false, ConnectTimeout = TimeSpan.FromSeconds(4), MaxConnectionsPerServer = 4, AllowAutoRedirect = false, PooledConnectionLifetime = TimeSpan.FromMinutes(10),
            SslOptions = new SslClientAuthenticationOptions { RemoteCertificateValidationCallback = (_, certificate, _, _) => line.Check(certificate) },
        };
        return (new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan }, line);
    }

    internal static async Task<(int Status, byte[] Body, string? Bridge)> Ask(HttpMethod method, string host, string path, string key, JsonNode? body, string? bridge, CancellationToken stop)
    {
        if (!Uri.TryCreate($"https://{host}{path}", UriKind.Absolute, out var url)) throw new GearException("The saved Hue bridge address is invalid.", true);
        var (http, line) = lines.GetOrAdd((host.ToLowerInvariant(), bridge), to => new(() => Open(to))).Value;
        using var request = new HttpRequestMessage(method, url);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        if (key.Length > 0) request.Headers.TryAddWithoutValidation("hue-application-key", key);
        if (body is not null) request.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(TimeSpan.FromSeconds(5));
        try
        {
            using var response = await http.SendAsync(request, limited.Token);
            return ((int)response.StatusCode, await response.Content.ReadAsByteArrayAsync(limited.Token), line.Seen);
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new GearException("The request timed out.", timedOut: true); }
        catch (HttpRequestException e) when (e.HttpRequestError == HttpRequestError.SecureConnectionError)
        {
            throw new GearException(line.Refusal ?? "Relay could not verify the Hue bridge's secure certificate. Check the saved host or bridge ID and try again.", true);
        }
        catch (Exception e) when (e is HttpRequestException or IOException) { throw new GearException($"Relay could not reach {host}."); }
    }
}
