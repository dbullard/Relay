using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Relay.Core.Online;

namespace Relay.Core.Music;

/// <summary>A computer or phone with Spotify open, signed in to the same account.</summary>
public sealed record SpotifyDevice(string? Id, string Name, int? Volume)
{
    public static SpotifyDevice? From(JsonObject? json) => json?.Str("name") is { } name ? new(json.Str("id"), name, json.Int("volume_percent")) : null;
    public bool IsCalled(string name) => Name.Trim().Equals(name.Trim(), StringComparison.OrdinalIgnoreCase);
}

/// <summary>
/// Spotify on another computer, through Spotify Connect: every Spotify app signed in to the account can be
/// played from here. Spotify only takes these commands for Premium accounts.
/// </summary>
/// <param name="device">The computer to control, by its Spotify name. Empty means whichever is playing.</param>
public sealed class SpotifyAccountPlayer(HttpClient http, OnlineAccount account, Func<string> device, Func<DateTimeOffset> now) : IMusicBackend
{
    private const string Api = "https://api.spotify.com/v1/";
    private const int PlaylistLimit = 200;

    private readonly Dictionary<string, string> names = [];
    private IReadOnlyList<SpotifyDevice> devices = [];
    private IReadOnlyList<MusicPlaylist> playlists = [];
    private DateTimeOffset devicesAt, playlistsAt, blockedUntil;

    /// <summary>Spotify doesn't say how often it may be asked, so this is unhurried.</summary>
    public TimeSpan ReadsEvery => TimeSpan.FromSeconds(5);
    public double FadeStep => 0.5;
    public void OpenApp() { }

    public void Forget()
    {
        (devices, playlists, devicesAt, playlistsAt, blockedUntil) = ([], [], default, default, default);
        names.Clear();
    }

    /// <summary>Spotify refused, for a reason the caller may handle.</summary>
    private sealed class Refusal(int status) : Exception
    {
        public int Status => status;
    }

    private async Task<JsonObject?> Ask(HttpMethod method, string path, JsonObject? body = null)
    {
        if (blockedUntil > now()) throw Busy();
        string? refused = null;
        while (true)
        {
            try
            {
                string token = await account.AccessToken(refused);
                using var request = new HttpRequestMessage(method, Api + path);
                request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
                // Spotify wants a length even when there's nothing to say.
                if (method != HttpMethod.Get) request.Content = body is null ? new ByteArrayContent([]) : new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
                using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(8));
                using var response = await http.SendAsync(request, limit.Token);
                if (response.StatusCode == HttpStatusCode.Unauthorized)
                {
                    if (refused is not null) throw MusicException.SignedOut;
                    refused = token;
                    continue;
                }
                JsonObject? json = null;
                try { json = JsonNode.Parse(await response.Content.ReadAsStringAsync(limit.Token)) as JsonObject; }
                catch (JsonException) { }
                if (response.IsSuccessStatusCode) return json;
                throw Problem(response, json?.Obj("error"));
            }
            catch (OnlineException e)
            {
                throw e.Status switch
                {
                    401 => MusicException.SignedOut, 0 => new MusicException("Couldn’t reach Spotify."),
                    _ => new MusicException("Spotify couldn’t renew the sign-in just now. Relay will try again."),
                };
            }
            catch (Exception e) when (e is HttpRequestException or IOException or OperationCanceledException) { throw new MusicException("Couldn’t reach Spotify."); }
        }
    }

    private Exception Problem(HttpResponseMessage response, JsonObject? error)
    {
        string message = error?.Str("message") ?? "", reason = error?.Str("reason") ?? "";
        bool Says(string word) => message.Contains(word, StringComparison.OrdinalIgnoreCase);
        switch ((int)response.StatusCode)
        {
            case 429:
                blockedUntil = now() + (response.Headers.RetryAfter?.Delta is { TotalSeconds: >= 1 } wait ? wait : TimeSpan.FromSeconds(5));
                return Busy();
            case 403 when reason == "PREMIUM_REQUIRED" || Says("premium"): return new MusicException("Spotify only lets Relay control playback for Premium accounts.");
            case 403 when Says("scope"): return new MusicException("Sign in to Spotify again in Settings › Music so Relay can read your playlists.");
            case 404 when reason == "NO_ACTIVE_DEVICE" || Says("active device"): return MusicException.Offline(device());
            default: return message.Length == 0 && response.StatusCode is HttpStatusCode.NotFound or HttpStatusCode.Forbidden ? new Refusal((int)response.StatusCode)
                : new MusicException(message.Length > 0 ? $"Spotify: {message}" : $"Spotify answered {(int)response.StatusCode}.");
        }
    }

    private MusicException Busy() => new($"Spotify asked Relay to slow down. Try again in {Math.Ceiling((blockedUntil - now()).TotalSeconds)} s.");

    public async Task<IReadOnlyList<SpotifyDevice>> Devices(bool fresh)
    {
        if (!fresh && now() - devicesAt < TimeSpan.FromSeconds(15)) return devices;
        devices = [.. (await Ask(HttpMethod.Get, "me/player/devices"))?.Arr("devices")?.OfType<JsonObject>().Select(SpotifyDevice.From).OfType<SpotifyDevice>() ?? []];
        devicesAt = now();
        return devices;
    }

    public async Task<IReadOnlyList<MusicPlaylist>> Playlists(bool fresh)
    {
        if (!fresh && now() - playlistsAt < TimeSpan.FromMinutes(2)) return playlists;
        var list = new List<MusicPlaylist>();
        while (list.Count < PlaylistLimit)
        {
            var page = await Ask(HttpMethod.Get, $"me/playlists?limit=50&offset={list.Count}");
            // Spotify can leave gaps in the list, so what's missing still counts towards the next page.
            var items = page?.Arr("items") ?? [];
            list.AddRange(items.Select(i => i is JsonObject o && o.Str("uri") is { } uri ? new MusicPlaylist(uri, o.Str("name") ?? "") : new("", "")));
            if (page?.Str("next") is null || items.Count == 0) break;
        }
        playlists = [.. list.Where(p => p.Uri.Length > 0)];
        playlistsAt = now();
        foreach (var playlist in playlists) names[playlist.Uri] = playlist.Name;
        return playlists;
    }

    // Reading

    public async Task<MusicSnapshot> Read(MusicSnapshot previous)
    {
        if (!account.IsSignedIn) return new(MusicState.SignedOut);
        string wanted = device().Trim();
        try
        {
            var player = await Ask(HttpMethod.Get, "me/player?additional_types=episode");
            var playing = SpotifyDevice.From(player?.Obj("device"));
            if (playing is not null && (wanted.Length == 0 || playing.IsCalled(wanted))) return await Named(From(player!, playing));
            if (wanted.Length == 0) return new(MusicState.DeviceOffline);
            // The chosen computer isn't the one playing. Is it there at all?
            return (await Devices(false)).FirstOrDefault(d => d.IsCalled(wanted)) is { } found
                ? new(MusicState.Ready) { DeviceName = found.Name, Volume = found.Volume, ReadAt = now() } : new(MusicState.DeviceOffline) { DeviceName = wanted };
        }
        catch (MusicException e) when (e.IsSignedOut) { return new(MusicState.SignedOut); }
        // What was read last stays through network trouble.
        catch (Exception e) when (e is MusicException or Refusal) { return previous.State == MusicState.SignedOut ? new(MusicState.DeviceOffline) : previous; }
    }

    private MusicSnapshot From(JsonObject player, SpotifyDevice playing)
    {
        MusicTrack? track = null;
        if (player.Obj("item") is { } item)
        {
            var (album, show) = (item.Obj("album"), item.Obj("show"));
            var images = (album?.Arr("images") ?? item.Arr("images") ?? show?.Arr("images"))?.OfType<JsonObject>().ToList() ?? [];
            // The smallest picture that's still sharp on a tile.
            var picture = images.Where(i => i.Int("width") >= 250).MinBy(i => i.Int("width")) ?? images.FirstOrDefault();
            track = new(item.Str("uri") ?? "", item.Str("name") ?? "",
                item.Arr("artists") is { } artists ? string.Join(", ", artists.OfType<JsonObject>().Select(a => a.Str("name"))) : show?.Str("name") ?? "",
                album?.Str("name") ?? show?.Str("name") ?? "", (item.Num("duration_ms") ?? 0) / 1000, picture?.Str("url"));
        }
        return new(MusicState.Ready)
        {
            Playback = player.Bool("is_playing") == true ? MusicPlayback.Playing : track is null ? MusicPlayback.Stopped : MusicPlayback.Paused,
            Track = track, Volume = playing.Volume, DeviceName = playing.Name, Position = (player.Num("progress_ms") ?? 0) / 1000, ReadAt = now(),
            Shuffling = player.Bool("shuffle_state") == true, Repeating = player.Str("repeat_state") is not (null or "off"), ContextUri = player.Obj("context")?.Str("uri"),
        };
    }

    /// <summary>Adds the name of what it's playing from. A playlist's or an artist's is asked for once.</summary>
    private async Task<MusicSnapshot> Named(MusicSnapshot snapshot)
    {
        if (snapshot.ContextUri is not { } uri) return snapshot;
        if (!names.TryGetValue(uri, out string? name))
        {
            if (uri.Split(':') is not ["spotify", var kind, var id]) return snapshot;
            if (kind == "album") return snapshot with { ContextName = snapshot.Track?.Album };
            if (kind is not ("playlist" or "artist") || SpotifyUri.Normalize(uri) is null) return snapshot;
            try { name = (await Ask(HttpMethod.Get, kind == "playlist" ? $"playlists/{id}?fields=name" : $"artists/{id}"))?.Str("name") ?? ""; }
            // Asked again on a later read, unless Spotify keeps this one to itself.
            catch (MusicException) { return snapshot; }
            catch (Refusal) { name = ""; }
            names[uri] = name;
        }
        return name.Length == 0 ? snapshot : snapshot with { ContextName = name };
    }

    public async Task<int> ReadVolume()
    {
        try
        {
            string wanted = device().Trim();
            var found = wanted.Length == 0 ? SpotifyDevice.From((await Ask(HttpMethod.Get, "me/player"))?.Obj("device")) : (await Devices(true)).FirstOrDefault(d => d.IsCalled(wanted));
            if (found is null) throw MusicException.Offline(wanted);
            return found.Volume ?? throw new MusicException($"Spotify on {found.Name} doesn’t take volume changes.");
        }
        catch (Refusal e) { throw new MusicException($"Spotify answered {e.Status}."); }
    }

    // Sending

    public async Task Send(MusicCommand command)
    {
        if (!account.IsSignedIn) throw MusicException.SignedOut;
        try
        {
            string wanted = device().Trim(), at = "";
            if (wanted.Length > 0)
            {
                string? id = (await Devices(false)).FirstOrDefault(d => d.IsCalled(wanted))?.Id ?? (await Devices(true)).FirstOrDefault(d => d.IsCalled(wanted))?.Id;
                at = "device_id=" + Uri.EscapeDataString(id ?? throw MusicException.Offline(wanted));
            }
            async Task Put(string path, JsonObject? body = null) => await Ask(HttpMethod.Put, With(path), body);
            string With(string path) => $"me/player/{path}{(at.Length == 0 ? "" : path.Contains('?') ? "&" : "?")}{at}";
            switch (command.Verb)
            {
                case MusicVerb.Play: await Put("play"); break;
                case MusicVerb.Pause: await Put("pause"); break;
                case MusicVerb.Toggle:
                    var player = await Ask(HttpMethod.Get, "me/player");
                    bool plays = player?.Bool("is_playing") == true && (wanted.Length == 0 || SpotifyDevice.From(player.Obj("device"))?.IsCalled(wanted) == true);
                    await Put(plays ? "pause" : "play");
                    break;
                case MusicVerb.Next: await Ask(HttpMethod.Post, With("next")); break;
                case MusicVerb.Previous: await Ask(HttpMethod.Post, With("previous")); break;
                case MusicVerb.PlayItem:
                    string uri = SpotifyUri.Normalize(command.Item) ?? throw MusicException.BadItem;
                    // A song plays by itself; anything else plays as a list.
                    await Put("play", uri.Split(':')[1] is "track" or "episode" ? new() { ["uris"] = new JsonArray(uri) } : new() { ["context_uri"] = uri });
                    break;
                case MusicVerb.SetVolume: await Put($"volume?volume_percent={Math.Clamp(command.Volume, 0, 100)}"); break;
                case MusicVerb.SetShuffle: await Put($"shuffle?state={(command.On ? "true" : "false")}"); break;
                case MusicVerb.SetRepeat: await Put($"repeat?state={(command.On ? "context" : "off")}"); break;
            }
        }
        catch (Refusal e) { throw new MusicException($"Spotify answered {e.Status}."); }
    }
}
