using System.Net.Sockets;
using System.Security.Authentication;
using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>One channel of a Sennheiser receiver. Levels run from 0 to 1; a value its family doesn't report stays null.</summary>
public sealed record SennheiserChannel(int Number)
{
    public string? RemoteId { get; init; }
    public string? Name { get; init; }
    public double? Megahertz { get; init; }
    public double? Rf { get; init; }
    public double? Audio { get; init; }
    public int? Battery { get; init; }
    public bool IsMuted { get; init; }
    public DateTimeOffset? HeardAt { get; init; }

    public bool? IsOn => Battery is not null ? true : Rf is < 0.05 ? false : null;
}

/// <summary>What a receiver has said so far, whichever of Sennheiser's protocols it came by.</summary>
public sealed class SennheiserState(string? model, int channels)
{
    private readonly SennheiserChannel[] all = [.. Enumerable.Range(1, Math.Max(1, channels)).Select(n => new SennheiserChannel(n))];

    public IReadOnlyList<SennheiserChannel> Channels { get; private set; } = [];

    public SennheiserChannel? this[int number] => Channels.FirstOrDefault(c => c.Number == number);

    private void Set(int number, DateTimeOffset now, Func<SennheiserChannel, SennheiserChannel> change)
    {
        if (number < 1 || number > all.Length) return;
        all[number - 1] = change(all[number - 1]) with { HeardAt = now };
        Channels = [.. all];
    }

    public void Take(byte[] data, DateTimeOffset now)
    {
        if (IsMcp(model))
        {
            TakeLines(Encoding.UTF8.GetString(data), now);
            return;
        }
        JsonObject? json;
        try { json = JsonNode.Parse(data) as JsonObject; }
        catch (JsonException) { return; }
        if (json is null) return;
        if (json.Obj("osc") is { } osc) json = osc.Obj("state") ?? osc;
        if (model == "EM 6000") TakeDigital6000(json, now);
        else TakeEwDx(json, now);
    }

    internal static bool IsMcp(string? model) => model is not null && (model.StartsWith("EW G", StringComparison.Ordinal) || model.Contains("IEM"));

    private void TakeEwDx(JsonObject json, DateTimeOffset now)
    {
        for (int n = 1; n <= all.Length; n++)
        {
            if (json.Obj("m")?.Obj($"rx{n}")?.Num("rsqi") is { } quality) Set(n, now, c => c with { Rf = Part(quality / 100) });
            if (json.Obj("mates")?.Obj($"tx{n}")?.Obj("battery")?.Int("gauge") is { } gauge) Set(n, now, c => c with { Battery = Math.Clamp(gauge, 0, 100) });
            if (json.Obj($"rx{n}") is { } rx)
                Set(n, now, c => c with { Name = rx.Str("name") ?? c.Name, Megahertz = rx.Num("frequency") is { } f ? f > 1000 ? f / 1000 : f : c.Megahertz, IsMuted = rx.Bool("mute") ?? c.IsMuted });
        }
    }

    private void TakeDigital6000(JsonObject json, DateTimeOffset now)
    {
        var meters = json.Arr("mm") ?? [];
        for (int i = 0; i < meters.Count; i++)
        {
            // Two antennas, then others, the link's quality seventh and the audio level eighth.
            if (meters[i] is not JsonArray row) continue;
            double? At(int place) => place < row.Count ? Json.Num(row[place]) : null;
            double? rf = At(6) is { } quality ? quality / 255 : At(0) is { } a && At(1) is { } b ? (((a + b) / 2 - 255) / 2 + 120) / 90 : null;
            double? audio = At(7) is { } level ? ((level + 1) / 2 - 128 + 60) / 60 : null;
            Set(i + 1, now, c => c with { Rf = Part(rf) ?? c.Rf, Audio = Part(audio) ?? c.Audio });
        }
        for (int n = 1; n <= all.Length; n++)
        {
            if (json.Obj($"rx{n}") is not { } rx) continue;
            var transmitter = rx.Obj("skx");
            int? battery = transmitter?.Arr("battery") is { Count: > 0 } b && Json.Num(b[0]) is { } p ? (int)Math.Clamp(p, 0, 100) : null;
            Set(n, now, c => c with
            {
                Name = transmitter?.Str("name") ?? rx.Str("name") ?? c.Name, Megahertz = rx.Num("carrier") / 1000 ?? c.Megahertz, Battery = battery ?? c.Battery,
            });
        }
    }

    private void TakeLines(string text, DateTimeOffset now)
    {
        foreach (string line in text.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
        {
            var words = line.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            double? value = words.Length > 1 && double.TryParse(words[1], System.Globalization.CultureInfo.InvariantCulture, out double v) && double.IsFinite(v) ? v : null;
            switch (words[0].ToUpperInvariant())
            {
                case "RF" when value is { } rf: Set(1, now, c => c with { Rf = Part(rf / 100) }); break;
                case "AF" when value is { } af: Set(1, now, c => c with { Audio = Part(af / 100), IsMuted = words.Length > 3 ? words[3] != "0" : c.IsMuted }); break;
                case "BAT" when value is { } battery: Set(1, now, c => c with { Battery = (int)Math.Clamp(battery, 0, 100) }); break;
                case "NAME" when line.Length > 5: Set(1, now, c => c with { Name = line[5..].Trim() }); break;
                case "FREQUENCY" when value is { } f: Set(1, now, c => c with { Megahertz = f / 1000 }); break;
            }
        }
    }

    /// <summary>Spectera's connected beltpacks with an open microphone link, in name order.</summary>
    internal void TakeSpectera(JsonArray paired, DateTimeOffset now) => Channels =
    [
        .. paired.OfType<JsonObject>().Where(d => (d.Bool("isConnected") ?? string.Equals(d.Str("state"), "connected", StringComparison.OrdinalIgnoreCase))
                && Id(d["micAudiolinkId"]) is { } link && link != "-1" && d.Bool("micAudiolinkActive") != false)
            .Select(d => (Id: Id(d["mtUid"]) ?? "", Name: d.Str("name") ?? Id(d["mtUid"]) ?? ""))
            .OrderBy(d => d.Name, StringComparer.CurrentCultureIgnoreCase).Select((d, i) => new SennheiserChannel(i + 1) { RemoteId = d.Id, Name = d.Name, HeardAt = now }),
    ];

    private static string? Id(JsonNode? node) => node is JsonValue v ? v.TryGetValue(out string? s) ? s : Json.Num(node)?.ToString("0") : null;
    private static double? Part(double? value) => value is { } v ? Math.Clamp(v, 0, 1) : null;
}

/// <summary>A live connection to one Sennheiser receiver. It only reads.</summary>
public sealed class SennheiserReceiver : IDisposable
{
    public sealed record Key(string DeviceId, Endpoint Endpoint, string? Model, int Channels, double Interval, string Password, string? Certificate);

    private readonly Key key;
    private readonly GearNetwork network;
    private readonly CancellationTokenSource stopping = new();

    public string DeviceId => key.DeviceId;
    public SennheiserState State { get; }
    public string? Error { get; private set; }
    public DateTimeOffset? HeardAt { get; private set; }

    /// <summary>The certificate a Spectera showed that nobody has trusted yet.</summary>
    public string? UntrustedCertificate { get; private set; }

    /// <summary>These send whatever changed as it changes, so a quiet minute doesn't mean it's gone.</summary>
    private bool IsSpectera => key.Model == SennheiserModels.Spectera;
    public TimeSpan StaleAfter => TimeSpan.FromSeconds(IsSpectera ? 20 : Math.Max(6, key.Interval * 3));
    public bool IsConnected => HeardAt is { } at && network.Now() - at <= StaleAfter;

    public SennheiserReceiver(Key key, GearNetwork network)
    {
        (this.key, this.network, State) = (key, network, new(key.Model, key.Channels));
        _ = Run();
    }

    private async Task Run()
    {
        var stop = stopping.Token;
        while (!stop.IsCancellationRequested)
        {
            try
            {
                if (key.Model is null) throw new GearException("Pick this receiver's model in Settings › External Devices.");
                if (SennheiserModels.All.First(m => m.Id == key.Model) is { OnNetwork: false }) throw new GearException("This model has no network control Relay can use.");
                if (IsSpectera) await ReadSpectera(stop);
                else await Listen(stop);
            }
            catch (OperationCanceledException) { }
            catch (GearException e) { Error = e.Message; }
            await network.Wait(TimeSpan.FromSeconds(5), stop);
        }
    }

    private async Task Listen(CancellationToken stop)
    {
        using var link = await network.OpenUdp(key.Endpoint, 0, stop);
        using var closing = CancellationTokenSource.CreateLinkedTokenSource(stop);
        var asking = Ask(link, closing.Token);
        try
        {
            while (true)
            {
                var next = link.Receive(closing.Token);
                if (await Task.WhenAny(next, asking) == asking) await asking;
                byte[] data = await next;
                (HeardAt, Error) = (network.Now(), null);
                State.Take(data, network.Now());
            }
        }
        finally { closing.Cancel(); }
    }

    /// <summary>A subscription runs out by itself, so it's asked for again before then.</summary>
    private async Task Ask(IGearDatagrams link, CancellationToken stop)
    {
        var (messages, seconds) = Subscriptions(key.Model!, Math.Max(1, key.Channels));
        while (true)
        {
            foreach (string message in messages) await link.Send(Encoding.UTF8.GetBytes(message), stop);
            await network.Wait(TimeSpan.FromSeconds(seconds), stop);
            stop.ThrowIfCancellationRequested();
            if (!IsConnected) Error = "The receiver isn't answering.";
        }
    }

    internal static (string[] Messages, int Seconds) Subscriptions(string model, int channels)
    {
        if (SennheiserState.IsMcp(model)) return (["Push 5 400 1\r", "Name\r", "Frequency\r"], 4);
        static string Subscribe(string what) => """{"osc":{"state":{"subscribe":[{""" + what + "}]}}}";
        // "#" stands for the channel's number.
        string Each(string what) => string.Join(',', Enumerable.Range(1, channels).Select(n => what.Replace("#", n.ToString())));
        if (model != "EM 6000")
            return ([
                Subscribe("\"#\":{\"lifetime\":10},\"m\":{" + Each("\"rx#\":{\"rsqi\":null,\"divi\":null}") + "}"),
                Subscribe("\"#\":{\"lifetime\":60}," + Each("\"rx#\":{\"name\":null,\"frequency\":null,\"mute\":null,\"warnings\":null}")),
                Subscribe("\"#\":{\"lifetime\":60},\"mates\":{" + Each("\"tx#\":{\"name\":null,\"battery\":{\"gauge\":null,\"lifetime\":null},\"mute\":null}") + "}"),
            ], 9);
        const string Often = "\"#\":{\"min\":50,\"max\":50,\"lifetime\":20,\"count\":1000},", Changes = "\"#\":{\"min\":50,\"max\":10000,\"lifetime\":20,\"count\":1000},";
        return ([
            Subscribe(Often + "\"mm\":null"),
            .. Enumerable.Range(1, channels).SelectMany(n => new[]
            {
                Subscribe($"{Changes}\"rx{n}\":" + """{"audio_mute":null,"name":null,"active_warnings":null}"""),
                Subscribe($"{Changes}\"rx{n}\":" + """{"skx":{"type":null,"name":null,"battery":null}}"""),
                $"{{\"rx{n}\":" + """{"carrier":null}}""",
            }),
        ], 19);
    }

    private async Task ReadSpectera(CancellationToken stop)
    {
        if (key.Password.Length == 0) throw new GearException("Spectera password missing");
        while (!stop.IsCancellationRequested)
        {
            var (version, seen) = await network.GetPinned(key.Endpoint, "/api/ssc/version", key.Password, key.Certificate, stop);
            if (version is null)
            {
                UntrustedCertificate = seen;
                throw new GearException("Spectera's certificate must be verified and trusted before Relay can connect");
            }
            if ((version as JsonObject)?.Str("protocol")?.StartsWith("2.", StringComparison.Ordinal) != true) throw new GearException("Unsupported Spectera SSCv2 version");
            var (paired, _) = await network.GetPinned(key.Endpoint, "/api/mts/paired/all", key.Password, key.Certificate, stop);
            State.TakeSpectera(paired as JsonArray ?? throw new GearException("Spectera returned invalid monitoring data"), network.Now());
            (HeardAt, Error, UntrustedCertificate) = (network.Now(), null, null);
            await network.Wait(TimeSpan.FromSeconds(5), stop);
        }
    }

    public void Dispose()
    {
        stopping.Cancel();
        stopping.Dispose();
    }
}

/// <summary>Reads from gear that signs its own certificate, which is trusted once by hand and must stay the same after that.</summary>
public static class PinnedWeb
{
    public static string Fingerprint(X509Certificate2 certificate) => string.Join(':', SHA256.HashData(certificate.RawData).Select(b => b.ToString("X2")));

    private static string Plain(string? fingerprint) => (fingerprint ?? "").Replace(":", "").Trim().ToUpperInvariant();

    internal static async Task<(Stream Stream, string Fingerprint)> Open(Endpoint endpoint, string? trusted, CancellationToken stop)
    {
        string seen = "";
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(TimeSpan.FromSeconds(4));
        var socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
        SslStream? stream = null;
        try
        {
            await socket.ConnectAsync(endpoint.Host, endpoint.Port, limited.Token);
            stream = new(new NetworkStream(socket, true));
            await stream.AuthenticateAsClientAsync(new SslClientAuthenticationOptions
            {
                TargetHost = endpoint.Host,
                RemoteCertificateValidationCallback = (_, certificate, _, _) =>
                {
                    if (certificate is null) return false;
                    using var full = new X509Certificate2(certificate);
                    seen = Plain(Fingerprint(full));
                    return Plain(trusted) is not { Length: > 0 } pinned || pinned == seen;
                },
            }, limited.Token);
            return (stream, seen);
        }
        catch (Exception e) when (e is SocketException or IOException or AuthenticationException or OperationCanceledException && !stop.IsCancellationRequested)
        {
            if (stream is not null) await stream.DisposeAsync();
            socket.Dispose();
            throw new GearException(e switch
            {
                AuthenticationException when seen.Length > 0 && Plain(trusted).Length > 0 && Plain(trusted) != seen => "Its certificate isn't the one Relay trusted before.",
                OperationCanceledException => "The request timed out.", _ => GearNetwork.Reason(e),
            });
        }
    }

    /// <summary>The answer, or only the fingerprint shown when it isn't the trusted one. The password isn't sent in that case.</summary>
    internal static async Task<(JsonNode? Answer, string? Untrusted)> Get(Endpoint endpoint, string path, string password, string? trusted, CancellationToken stop)
    {
        string? seen = null;
        using var handler = new SocketsHttpHandler
        {
            UseProxy = false, ConnectTimeout = TimeSpan.FromSeconds(4),
            SslOptions = new SslClientAuthenticationOptions
            {
                RemoteCertificateValidationCallback = (_, certificate, _, _) =>
                {
                    if (certificate is null) return false;
                    using var full = new X509Certificate2(certificate);
                    return (seen = Fingerprint(full)) == trusted;
                },
            },
        };
        using var http = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(8) };
        if (endpoint.Url(path, "https") is not { } url) throw new GearException($"{endpoint} isn't an address Relay can use.");
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.Authorization = new("Basic", Convert.ToBase64String(Encoding.UTF8.GetBytes($"controlSennheiser:{password}")));
        try
        {
            using var response = await http.SendAsync(request, stop);
            if ((int)response.StatusCode is 401 or 403) throw new GearException("Spectera authentication failed", true);
            if (!response.IsSuccessStatusCode) throw new GearException($"Spectera request failed (HTTP {(int)response.StatusCode})", true);
            return (JsonNode.Parse(await response.Content.ReadAsByteArrayAsync(stop)), null);
        }
        catch (HttpRequestException) when (seen is not null && seen != trusted) { return (null, seen); }
        catch (HttpRequestException e) { throw new GearException(GearNetwork.Reason(e)); }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new GearException("The request timed out."); }
        catch (JsonException) { throw new GearException("Spectera returned invalid monitoring data"); }
    }
}
