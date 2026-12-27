using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Relay.Core.Gear;

namespace Relay.Core.Online;

/// <summary>A web service or the network said no. The message is written for the person.</summary>
public sealed class OnlineException(string message, int status = -1) : Exception(message)
{
    /// <summary>0 when nothing answered, 401 when the sign-in is gone, and -1 for everything that isn't an answer.</summary>
    public int Status { get; } = status;
}

public sealed record OAuthProvider(string Name, string AuthorizeUrl, string TokenUrl, string Scope, params (string Key, string Value)[] Extras)
{
    public static readonly OAuthProvider Spotify = new("Spotify", "https://accounts.spotify.com/authorize", "https://accounts.spotify.com/api/token",
        "user-read-playback-state user-modify-playback-state user-read-currently-playing playlist-read-private playlist-read-collaborative", ("show_dialog", "true"));

    public static readonly OAuthProvider YouTube = new("YouTube", "https://accounts.google.com/o/oauth2/v2/auth", "https://oauth2.googleapis.com/token",
        "https://www.googleapis.com/auth/youtube.readonly", ("access_type", "offline"), ("include_granted_scopes", "true"), ("prompt", "consent"));
}

/// <summary>
/// Relay's sign-in to a service with the person's own registration there: OAuth with PKCE, in the browser. The
/// sign-in is kept encrypted beside this computer's connections, never in a dashboard.
/// </summary>
public sealed class OnlineAccount(OAuthProvider provider, HttpClient http, Connections saved, Func<string> clientId, Func<string>? clientSecret = null)
{
    private readonly record struct Tokens(string Access, string? Refresh, DateTimeOffset ExpiresAt);

    private string Key => provider.Name + "-sign-in";
    private (string Verifier, string State, string Redirect)? pending;
    private Task<Tokens>? refresh;

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    public string Name => provider.Name;
    public bool IsSignedIn => clientId().Length > 0 && Load() is not null;
    private OnlineException SignedOut => new($"Relay isn't signed in to {provider.Name}.", 401);

    /// <summary>The address to open in the browser. Starting again makes the earlier address useless.</summary>
    public Uri Begin(string redirect)
    {
        string verifier = Url64(RandomNumberGenerator.GetBytes(32)), state = Url64(RandomNumberGenerator.GetBytes(24));
        pending = (verifier, state, redirect);
        return new(provider.AuthorizeUrl + "?" + Form([("client_id", clientId()), ("redirect_uri", redirect), ("response_type", "code"), ("scope", provider.Scope),
            ("code_challenge", Url64(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)))), ("code_challenge_method", "S256"), ("state", state), .. provider.Extras]));
    }

    public void Cancel() => pending = null;

    /// <summary>Finishes signing in with the address the browser came back to. False when it belongs to another sign-in.</summary>
    public async Task<bool> Finish(string callback, CancellationToken stop = default)
    {
        if (pending is not { } waiting || !Uri.TryCreate(callback, UriKind.Absolute, out var uri)) return false;
        var query = uri.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries).Select(p => p.Split('=', 2))
            .GroupBy(p => WebUtility.UrlDecode(p[0])).ToDictionary(g => g.Key, g => g.First().Length > 1 ? WebUtility.UrlDecode(g.First()[1]) : "");
        // Any program can open this address, so only one that carries this sign-in's own secret counts.
        if (query.GetValueOrDefault("state") != waiting.State) return false;
        pending = null;
        if (query.TryGetValue("error", out var error))
            throw new OnlineException(error == "access_denied" ? "Sign-in canceled." : $"{provider.Name} refused the sign-in ({error}).");
        if (query.GetValueOrDefault("code") is not { Length: > 0 } code) throw new OnlineException($"{provider.Name} did not return an authorization code.");
        Store(await Exchange(null, stop, ("grant_type", "authorization_code"), ("code", code), ("redirect_uri", waiting.Redirect), ("code_verifier", waiting.Verifier)));
        return true;
    }

    public void SignOut()
    {
        pending = null;
        saved.SetSecret(Key, "");
    }

    /// <summary>A token that's good for the next few minutes. <paramref name="refused"/> is one the service just turned down.</summary>
    public async Task<string> AccessToken(string? refused = null)
    {
        if (clientId().Length == 0 || Load() is not { } tokens) throw SignedOut;
        if (tokens.Access != refused && tokens.ExpiresAt > Now().AddMinutes(5)) return tokens.Access;
        if (string.IsNullOrEmpty(tokens.Refresh)) return tokens.Access != refused && tokens.ExpiresAt > Now() ? tokens.Access : throw SignedOut;
        // A refresh token may work only once, so everyone who needs a new one shares the same refresh.
        // One that has ended is never waited for again, or everyone would keep getting its token.
        Task<Tokens> running;
        lock (saved) running = refresh is { IsCompleted: false } still ? still : refresh = Renew(tokens);
        try { return (await running).Access; }
        // It has a few minutes left, so a passing problem doesn't matter yet.
        catch (OnlineException e) when (e.Status != 401 && tokens.Access != refused && tokens.ExpiresAt > Now().AddSeconds(30)) { return tokens.Access; }
    }

    private async Task<Tokens> Renew(Tokens old)
    {
        await Task.Yield();
        try
        {
            var fresh = await Exchange(old.Refresh, default, ("grant_type", "refresh_token"), ("refresh_token", old.Refresh!));
            // Signing out, or in as someone else, while this ran wins.
            if (Load() is { } now && now.Access == old.Access) Store(fresh);
            return fresh;
        }
        catch (OnlineException e) when (e.Status == 401)
        {
            if (Load() is { } now && now.Access == old.Access) saved.SetSecret(Key, "");
            throw SignedOut;
        }
    }

    private async Task<Tokens> Exchange(string? oldRefresh, CancellationToken stop, params (string, string)[] form)
    {
        var fields = new List<(string, string)>(form) { ("client_id", clientId()) };
        if (clientSecret?.Invoke() is { Length: > 0 } secret) fields.Add(("client_secret", secret));
        try
        {
            using var response = await http.PostAsync(provider.TokenUrl, new StringContent(Form(fields), Encoding.ASCII, "application/x-www-form-urlencoded"), stop);
            JsonObject? json = null;
            try { json = JsonNode.Parse(await response.Content.ReadAsStringAsync(stop)) as JsonObject; }
            catch (JsonException) { }
            if (!response.IsSuccessStatusCode)
            {
                // Only these mean the sign-in itself is gone. Anything else is the service having trouble.
                bool gone = json?.Str("error") is "invalid_grant" or "invalid_client" or "unauthorized_client";
                throw new OnlineException($"{provider.Name} refused the sign-in: {json?.Str("error_description") ?? $"HTTP {(int)response.StatusCode}"}", gone ? 401 : (int)response.StatusCode);
            }
            if (json?.Str("access_token") is not { Length: > 0 } access) throw new OnlineException($"{provider.Name}'s sign-in answer couldn't be read.");
            return new(access, json.Str("refresh_token") ?? oldRefresh, Now().AddSeconds(json.Num("expires_in") ?? 3600));
        }
        catch (Exception e) when (e is HttpRequestException or IOException || e is TaskCanceledException && !stop.IsCancellationRequested)
        {
            throw new OnlineException($"Can't reach {provider.Name}", 0);
        }
    }

    private Tokens? Load()
    {
        try
        {
            return saved.Secret(Key) is { Length: > 0 } text && JsonNode.Parse(text) is JsonObject o && o.Str("access") is { } access
                ? new(access, o.Str("refresh"), DateTimeOffset.FromUnixTimeSeconds((long)(o.Num("expiresAt") ?? 0))) : null;
        }
        catch (JsonException) { return null; }
    }

    private void Store(Tokens tokens) => saved.SetSecret(Key, new JsonObject
    {
        ["access"] = tokens.Access, ["refresh"] = tokens.Refresh, ["expiresAt"] = tokens.ExpiresAt.ToUnixTimeSeconds(),
    }.ToJsonString());

    private static string Form(IEnumerable<(string Key, string Value)> pairs) =>
        string.Join('&', pairs.Select(p => $"{Uri.EscapeDataString(p.Key)}={Uri.EscapeDataString(p.Value)}"));

    private static string Url64(byte[] bytes) => Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
