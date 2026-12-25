using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core;

public sealed record PcoTokens(string Access, string? Refresh, DateTimeOffset ExpiresAt)
{
    public string ToJson() => new JsonObject
    {
        ["access"] = Access, ["refresh"] = Refresh, ["expiresAt"] = ExpiresAt.ToUnixTimeSeconds(),
    }.ToJsonString();

    public static PcoTokens? FromJson(string json)
    {
        try
        {
            return JsonNode.Parse(json) is JsonObject o && o.Str("access") is { Length: > 0 } access
                ? new(access, o.Str("refresh"), DateTimeOffset.FromUnixTimeSeconds((long)(o.Num("expiresAt") ?? 0))) : null;
        }
        catch (Exception e) when (e is JsonException or ArgumentException) { return null; }
    }
}

/// <summary>Where this computer keeps the sign-in. Never the dashboard, and never plain text.</summary>
public interface IPcoTokenStore
{
    PcoTokens? Load();
    void Save(PcoTokens? tokens);
}

/// <summary>Forgets the sign-in when Relay closes.</summary>
public sealed class MemoryPcoTokenStore(PcoTokens? tokens = null) : IPcoTokenStore
{
    public PcoTokens? Load() => tokens;
    public void Save(PcoTokens? value) => tokens = value;
}

/// <summary>Something Planning Center or the network said no to. <see cref="Status"/> is 0 when nothing answered.</summary>
public sealed class PcoException(int status, string message, Exception? inner = null) : Exception(message, inner)
{
    public int Status { get; } = status;
    public const string SignInExpired = "Planning Center sign-in expired";

    /// <summary>A short reason for a tile, without the address and body.</summary>
    public string Reason => Status switch
    {
        0 => "Can't reach Planning Center",
        401 => SignInExpired,
        429 => "Planning Center is limiting requests",
        >= 400 => $"Planning Center returned HTTP {Status}",
        _ => "Couldn't load Planning Center data",
    };
}

/// <summary>
/// Signs in to Planning Center with the person's own Planning Center app: OAuth with PKCE, in the
/// browser, with no client secret. The same registration works for Relay on a Mac.
/// </summary>
public sealed class PcoAuth(HttpClient http, IPcoTokenStore store, Func<string> clientId)
{
    public const string Scheme = "app.relay.pco", RedirectUri = Scheme + "://oauth/callback";
    public const string NotConfigured =
        "Planning Center sign-in needs your own Planning Center app. Add its client ID under App Registration in Settings › Planning Center.";
    private const string Authorize = "https://api.planningcenteronline.com/oauth/authorize", Token = "https://api.planningcenteronline.com/oauth/token";

    private readonly Lock gate = new();
    private Task<PcoTokens>? refresh;
    private (string Verifier, string State)? pending;

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    public bool IsSignedIn => store.Load() is not null;

    /// <summary>The address to open in the browser. Starting again makes the earlier address useless.</summary>
    public Uri Begin()
    {
        string id = clientId().Trim();
        if (id.Length == 0) throw new PcoException(-1, NotConfigured);
        string verifier = Url64(RandomNumberGenerator.GetBytes(32)), state = Url64(RandomNumberGenerator.GetBytes(16));
        pending = (verifier, state);
        return new Uri(Authorize + "?" + Form(
            ("response_type", "code"), ("client_id", id), ("redirect_uri", RedirectUri),
            ("code_challenge", Url64(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)))), ("code_challenge_method", "S256"),
            ("scope", "services people"), ("state", state)));
    }

    public void Cancel() => pending = null;

    public static bool IsCallback(string? text) => text?.StartsWith(Scheme + ":", StringComparison.OrdinalIgnoreCase) == true;

    /// <summary>Finishes signing in with the address the browser came back to. False when nothing was waiting for it.</summary>
    public async Task<bool> Finish(string callback, CancellationToken stop = default)
    {
        if (pending is not { } waiting || !Uri.TryCreate(callback, UriKind.Absolute, out var uri) || !IsCallback(callback)) return false;
        var query = uri.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries).Select(p => p.Split('=', 2))
            .GroupBy(p => WebUtility.UrlDecode(p[0])).ToDictionary(g => g.Key, g => g.First().Length > 1 ? WebUtility.UrlDecode(g.First()[1]) : "");
        // Any program can open this address, so one that belongs to another sign-in is ignored.
        if (query.TryGetValue("state", out var state) && state != waiting.State) return false;
        pending = null;
        if (query.TryGetValue("error", out var error))
            throw new PcoException(-1, error == "access_denied" ? "Sign-in canceled." : $"Planning Center refused the sign-in ({error}).");
        if (!query.TryGetValue("code", out var code) || code.Length == 0)
            throw new PcoException(-1, "Planning Center did not return an authorization code.");
        store.Save(await Exchange(null, stop, ("grant_type", "authorization_code"), ("client_id", clientId().Trim()), ("code", code),
            ("redirect_uri", RedirectUri), ("code_verifier", waiting.Verifier)).ConfigureAwait(false));
        return true;
    }

    public void SignOut()
    {
        pending = null;
        store.Save(null);
    }

    /// <summary>A token that's good for the next few minutes. <paramref name="refused"/> is one Planning Center just turned down.</summary>
    public async Task<string> AccessToken(string? refused = null)
    {
        var tokens = store.Load() ?? throw new PcoException(401, PcoException.SignInExpired);
        if (tokens.Access != refused && tokens.ExpiresAt > Now().AddMinutes(5)) return tokens.Access;
        if (string.IsNullOrEmpty(tokens.Refresh)) throw new PcoException(401, PcoException.SignInExpired);
        Task<PcoTokens> running;
        // A refresh token works once, so everyone who needs a new one shares the same refresh.
        lock (gate) running = refresh ??= Refresh(tokens);
        return (await running.ConfigureAwait(false)).Access;
    }

    private async Task<PcoTokens> Refresh(PcoTokens old)
    {
        await Task.Yield();
        try
        {
            var fresh = await Exchange(old.Refresh, default, ("grant_type", "refresh_token"), ("client_id", clientId().Trim()), ("refresh_token", old.Refresh!))
                .ConfigureAwait(false);
            // Signing out while this ran wins.
            if (store.Load() is not null) store.Save(fresh);
            return fresh;
        }
        catch (PcoException e) when (e.Status is 400 or 401) { throw new PcoException(401, PcoException.SignInExpired, e); }
        finally { lock (gate) refresh = null; }
    }

    private async Task<PcoTokens> Exchange(string? oldRefresh, CancellationToken stop, params (string, string)[] form)
    {
        try
        {
            using var response = await http.PostAsync(Token,
                new StringContent(Form(form), Encoding.ASCII, "application/x-www-form-urlencoded"), stop).ConfigureAwait(false);
            string body = await response.Content.ReadAsStringAsync(stop).ConfigureAwait(false);
            JsonObject? json = null;
            try { json = JsonNode.Parse(body) as JsonObject; }
            catch (JsonException) { }
            if (!response.IsSuccessStatusCode)
                throw new PcoException((int)response.StatusCode, json?.Str("error_description") ?? $"Planning Center refused the sign-in (HTTP {(int)response.StatusCode}).");
            if (json?.Str("access_token") is not { Length: > 0 } access) throw new PcoException(-1, "Planning Center's sign-in answer couldn't be read.");
            return new(access, json.Str("refresh_token") ?? oldRefresh, Now().AddSeconds(json.Num("expires_in") ?? 7200));
        }
        catch (Exception e) when (e is HttpRequestException or IOException || e is TaskCanceledException && !stop.IsCancellationRequested)
        {
            throw new PcoException(0, "Can't reach Planning Center", e);
        }
    }

    private static string Form(params (string Key, string Value)[] pairs) =>
        string.Join('&', pairs.Select(p => $"{Uri.EscapeDataString(p.Key)}={Uri.EscapeDataString(p.Value)}"));

    private static string Url64(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
