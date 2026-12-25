using System.Collections.Concurrent;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.Online;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>Stands in for Spotify, Google and their picture servers.</summary>
public sealed class FakeWeb : HttpMessageHandler
{
    public const string SpotifyToken = "POST accounts.spotify.com/api/token", GoogleToken = "POST oauth2.googleapis.com/token", Spotify = " api.spotify.com/v1/", YouTube = "GET www.googleapis.com/youtube/v3/";

    /// <summary>Answers by method and address. The longest that the request starts with is used. A number is an error status.</summary>
    public ConcurrentDictionary<string, object> Answers { get; } = [];
    public ConcurrentQueue<(string What, string Body, string? Token)> Asked { get; } = [];
    public IEnumerable<string> Sent => Asked.Where(a => !a.What.StartsWith("GET", StringComparison.Ordinal)).Select(a => a.What);

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken stop)
    {
        string what = $"{request.Method} {request.RequestUri!.Host}{request.RequestUri.PathAndQuery}", body = request.Content is null ? "" : await request.Content.ReadAsStringAsync(stop);
        Asked.Enqueue((what, body, request.Headers.Authorization?.Parameter));
        object? answer = Answers.Where(a => what.StartsWith(a.Key, StringComparison.Ordinal)).OrderByDescending(a => a.Key.Length).Select(a => a.Value).FirstOrDefault();
        return answer switch
        {
            null => new(HttpStatusCode.NotFound) { Content = new StringContent("{\"error\":{\"message\":\"Not made for this test\"}}") },
            int status => new((HttpStatusCode)status) { Content = new ByteArrayContent([]) },
            byte[] data => new() { Content = new ByteArrayContent(data) },
            Func<HttpResponseMessage> make => make(),
            _ => new() { Content = new StringContent(answer.ToString()!, Encoding.UTF8, "application/json") },
        };
    }

    public static string Token(string access, string? refresh = "refresh-1", int seconds = 3600) =>
        new JsonObject { ["access_token"] = access, ["refresh_token"] = refresh, ["expires_in"] = seconds }.ToJsonString();

    public const string Playing = """
        {"device":{"id":"d1","name":"LOBBY-MAC","volume_percent":62},"is_playing":true,"progress_ms":61000,"shuffle_state":true,"repeat_state":"off",
         "context":{"uri":"spotify:playlist:0123456789abcdef"},
         "item":{"uri":"spotify:track:aaaaaaaaaaaa","name":"Morning Light","duration_ms":240000,"artists":[{"name":"The Example Band"},{"name":"A Friend"}],
                 "album":{"name":"Test Album","images":[{"url":"https://i.scdn.co/big","width":640},{"url":"https://i.scdn.co/mid","width":300},{"url":"https://i.scdn.co/small","width":64}]}}}
        """;

    /// <summary>A computer in the lobby, playing.</summary>
    public void PlaySpotify()
    {
        Answers["GET" + Spotify + "me/player"] = Playing;
        Answers["GET" + Spotify + "me/player/devices"] = """{"devices":[{"id":"d1","name":"LOBBY-MAC","volume_percent":62},{"id":"d2","name":"Booth PC","volume_percent":40}]}""";
        Answers["GET" + Spotify + "me/playlists"] = """{"items":[{"uri":"spotify:playlist:0123456789abcdef","name":"Sunday Walk-In"},null,{"uri":"spotify:playlist:fedcba9876543210","name":"Hallway"}],"next":null}""";
        Answers["PUT" + Spotify + "me/player"] = Answers["POST" + Spotify + "me/player"] = "";
    }

    public void StreamYouTube()
    {
        Answers[YouTube + "channels"] = """{"items":[{"snippet":{"title":"Example Church"}}]}""";
        Answers[YouTube + "liveBroadcasts?part=id%2Csnippet%2Cstatus%2CcontentDetails&mine=true"] = """
            {"items":[{"id":"later","snippet":{"title":"Evening Service","scheduledStartTime":"2026-12-06T23:00:00Z"},"status":{"lifeCycleStatus":"ready"}},
                      {"id":"over","snippet":{"title":"Last Week"},"status":{"lifeCycleStatus":"complete"}},
                      {"id":"now","snippet":{"title":"Morning Service"},"status":{"lifeCycleStatus":"live"},"contentDetails":{"boundStreamId":"s1"}}]}
            """;
        Answers[YouTube + "liveBroadcasts?part=id%2Csnippet%2Cstatus%2CcontentDetails&id=now"] =
            """{"items":[{"id":"now","snippet":{"title":"Morning Service"},"status":{"lifeCycleStatus":"live"},"contentDetails":{"boundStreamId":"s1"}}]}""";
        Answers[YouTube + "videos"] = """{"items":[{"liveStreamingDetails":{"concurrentViewers":"1284"}}]}""";
        Answers[YouTube + "liveStreams"] = """{"items":[{"status":{"healthStatus":{"status":"ok","configurationIssues":[{"description":"The bitrate is low.","reason":"bitrateLow"}]}}}]}""";
    }
}

/// <summary>A music app on this PC.</summary>
public sealed class FakePlayer : IMusicBackend
{
    public MusicSnapshot Now { get; set; } = new(MusicState.NotRunning);
    public List<MusicCommand> Sent { get; } = [];
    public string? Refuses { get; set; }
    public int Opened { get; private set; }
    public TimeSpan ReadsEvery => TimeSpan.FromSeconds(1);
    public double FadeStep => 1;
    public Task<MusicSnapshot> Read(MusicSnapshot previous) => Task.FromResult(Now);
    public Task<int> ReadVolume() => Task.FromResult(Now.Volume ?? 0);
    public Task<IReadOnlyList<MusicPlaylist>> Playlists(bool fresh) => Task.FromResult<IReadOnlyList<MusicPlaylist>>([]);
    public void OpenApp() => Opened++;

    public Task Send(MusicCommand command)
    {
        if (Refuses is not null) throw new MusicException(Refuses);
        Sent.Add(command);
        if (command.Verb == MusicVerb.SetVolume) Now = Now with { Volume = command.Volume };
        if (command.Verb == MusicVerb.Toggle) Now = Now with { Playback = Now.IsPlaying ? MusicPlayback.Paused : MusicPlayback.Playing };
        if (command.Verb is MusicVerb.Pause or MusicVerb.Play) Now = Now with { Playback = command.Verb == MusicVerb.Pause ? MusicPlayback.Paused : MusicPlayback.Playing };
        return Task.CompletedTask;
    }
}

public sealed class OnlineTests
{
    private readonly FakeWeb web = new();
    private readonly Connections saved = new(box: new PlainBox());
    private static CancellationToken Stop => TestContext.Current.CancellationToken;
    private DateTimeOffset now = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero);

    private OnlineAccount Account(OAuthProvider provider, string secret = "") => new(provider, new(web), saved, () => "client-1", () => secret) { Now = () => now };

    private async Task<OnlineAccount> SignedIn(OAuthProvider provider)
    {
        web.Answers[provider == OAuthProvider.Spotify ? FakeWeb.SpotifyToken : FakeWeb.GoogleToken] = FakeWeb.Token("access-1");
        var account = Account(provider);
        var uri = account.Begin("app.test://callback");
        Assert.True(await account.Finish("app.test://callback?code=abc&state=" + Part(uri, "state"), Stop));
        return account;
    }

    private static string Part(Uri uri, string name) => uri.Query.TrimStart('?').Split('&').Select(p => p.Split('=')).First(p => p[0] == name)[1];

    [Fact]
    public async Task Signs_in_only_with_its_own_answer()
    {
        web.Answers[FakeWeb.GoogleToken] = FakeWeb.Token("access-1");
        var account = Account(OAuthProvider.YouTube, "shh");
        var uri = account.Begin("http://127.0.0.1:5000");
        Assert.Equal("S256", Part(uri, "code_challenge_method"));
        Assert.Equal("offline", Part(uri, "access_type"));
        Assert.DoesNotContain("shh", uri.AbsoluteUri);
        Assert.False(await account.Finish("http://127.0.0.1:5000/?code=abc&state=someone-else", Stop));
        Assert.Empty(web.Asked);
        Assert.True(await account.Finish("http://127.0.0.1:5000/?code=abc&state=" + Part(uri, "state"), Stop));
        Assert.True(account.IsSignedIn);
        string sent = web.Asked.Single().Body;
        Assert.Contains("client_secret=shh", sent);
        Assert.Contains("code_verifier=", sent);
        Assert.Contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A5000", sent);
        // Used once.
        Assert.False(await account.Finish("http://127.0.0.1:5000/?code=abc&state=" + Part(uri, "state"), Stop));
        account.SignOut();
        Assert.False(account.IsSignedIn);
    }

    [Fact]
    public async Task Says_when_the_person_refused()
    {
        var account = Account(OAuthProvider.Spotify);
        var uri = account.Begin("app.test://callback");
        var e = await Assert.ThrowsAsync<OnlineException>(() => account.Finish("app.test://callback?error=access_denied&state=" + Part(uri, "state"), Stop));
        Assert.Equal("Sign-in canceled.", e.Message);
    }

    [Fact]
    public async Task Renews_a_sign_in_once_for_everyone_and_keeps_it_through_trouble()
    {
        var account = await SignedIn(OAuthProvider.Spotify);
        Assert.Equal("access-1", await account.AccessToken());
        now = now.AddMinutes(58);
        // The service is having trouble, and this token still has two minutes.
        web.Answers[FakeWeb.SpotifyToken] = 503;
        Assert.Equal("access-1", await account.AccessToken());
        web.Asked.Clear();
        web.Answers[FakeWeb.SpotifyToken] = FakeWeb.Token("access-2", null);
        Assert.Equal(["access-2", "access-2"], await Task.WhenAll(account.AccessToken(), account.AccessToken()));
        Assert.Single(web.Asked);
        now = now.AddHours(2);
        // Without a new refresh token the old one is kept.
        web.Answers[FakeWeb.SpotifyToken] = FakeWeb.Token("access-3");
        Assert.Equal("access-3", await account.AccessToken());
        Assert.Contains("refresh_token=refresh-1", web.Asked.Last().Body);
        now = now.AddHours(2);
        web.Answers[FakeWeb.SpotifyToken] = (Func<HttpResponseMessage>)(() => new(HttpStatusCode.BadRequest) { Content = new StringContent("{\"error\":\"invalid_grant\"}") });
        Assert.Equal(401, (await Assert.ThrowsAsync<OnlineException>(() => account.AccessToken())).Status);
        Assert.False(account.IsSignedIn);
    }

    [Fact]
    public async Task Takes_the_browser_back_on_this_pc_only()
    {
        using var back = new BrowserReturn("");
        Assert.StartsWith("http://127.0.0.1:", back.Address);
        var waiting = back.Receive(Stop);
        using var browser = new HttpClient(new SocketsHttpHandler { UseProxy = false });
        Assert.Equal(HttpStatusCode.NotFound, (await browser.GetAsync(back.Address + "/favicon.ico", Stop)).StatusCode);
        Assert.False(waiting.IsCompleted);
        Assert.Contains("return to Relay", await browser.GetStringAsync(back.Address + "/?state=s&code=c", Stop), StringComparison.OrdinalIgnoreCase);
        Assert.Equal(back.Address + "/?state=s&code=c", await waiting);
        Assert.Throws<OnlineException>(() => new BrowserReturn("https://example.com/callback"));
        Assert.Throws<OnlineException>(() => new BrowserReturn("com.example.app:/oauth"));
    }

    // Spotify

    [Fact]
    public async Task Reads_spotify_on_another_computer()
    {
        var account = await SignedIn(OAuthProvider.Spotify);
        web.PlaySpotify();
        web.Answers["GET" + FakeWeb.Spotify + "playlists/0123456789abcdef"] = """{"name":"Sunday Walk-In"}""";
        string device = "";
        var player = new SpotifyAccountPlayer(new(web), account, () => device, () => now);
        var read = await player.Read(new(MusicState.SignedOut));
        Assert.Equal((MusicState.Ready, MusicPlayback.Playing, "LOBBY-MAC", 62, true, "Sunday Walk-In"), (read.State, read.Playback, read.DeviceName, read.Volume, read.Shuffling, read.ContextName));
        Assert.Equal(("Morning Light", "The Example Band, A Friend", 240.0, "https://i.scdn.co/mid"), (read.Track!.Title, read.Track.Artist, read.Track.Duration, read.Track.ArtworkUrl));
        Assert.Equal(71, read.PositionAt(now.AddSeconds(10)));
        // Another computer than the one playing: it's there, but nothing about the song is its own.
        device = "booth pc";
        read = await player.Read(read);
        Assert.Equal((MusicState.Ready, "Booth PC", null), (read.State, read.DeviceName, read.Track));
        device = "Gone";
        read = await player.Read(read);
        Assert.Equal((MusicState.DeviceOffline, "Gone"), (read.State, read.DeviceName));
        Assert.Equal(["Sunday Walk-In", "Hallway"], (await player.Playlists(false)).Select(p => p.Name));
    }

    [Fact]
    public async Task Sends_spotify_commands_to_the_chosen_computer()
    {
        var account = await SignedIn(OAuthProvider.Spotify);
        web.PlaySpotify();
        web.Asked.Clear();
        var player = new SpotifyAccountPlayer(new(web), account, () => "Booth PC", () => now);
        await player.Send(new(MusicVerb.SetVolume, 30));
        // The lobby is playing, not the booth, so this starts the booth.
        await player.Send(new(MusicVerb.Toggle));
        await player.Send(new(MusicVerb.PlayItem, Item: "https://open.spotify.com/intl-de/playlist/fedcba9876543210?si=x"));
        await player.Send(new(MusicVerb.Next));
        Assert.Equal(["PUT api.spotify.com/v1/me/player/volume?volume_percent=30&device_id=d2", "PUT api.spotify.com/v1/me/player/play?device_id=d2",
            "PUT api.spotify.com/v1/me/player/play?device_id=d2", "POST api.spotify.com/v1/me/player/next?device_id=d2"], web.Sent);
        Assert.Contains(web.Asked, a => a.Body.Contains("\"context_uri\":\"spotify:playlist:fedcba9876543210\"") && a.Token == "access-1");

        web.Answers["POST" + FakeWeb.Spotify + "me/player"] = (Func<HttpResponseMessage>)(() =>
            new(HttpStatusCode.Forbidden) { Content = new StringContent("{\"error\":{\"message\":\"Player command failed: Premium required\",\"reason\":\"PREMIUM_REQUIRED\"}}") });
        Assert.Contains("Premium accounts", (await Assert.ThrowsAsync<MusicException>(() => player.Send(new(MusicVerb.Next)))).Message);
        web.Answers["POST" + FakeWeb.Spotify + "me/player"] = (Func<HttpResponseMessage>)(() =>
        {
            var busy = new HttpResponseMessage(HttpStatusCode.TooManyRequests) { Content = new ByteArrayContent([]) };
            busy.Headers.RetryAfter = new RetryConditionHeaderValue(TimeSpan.FromSeconds(20));
            return busy;
        });
        Assert.Contains("20 s", (await Assert.ThrowsAsync<MusicException>(() => player.Send(new(MusicVerb.Next)))).Message);
        // It isn't asked again until then.
        int asked = web.Asked.Count;
        await Assert.ThrowsAsync<MusicException>(() => player.Send(new(MusicVerb.Next)));
        Assert.Equal(asked, web.Asked.Count);
    }

    [Theory]
    [InlineData("spotify:playlist:0123456789abcdef", "spotify:playlist:0123456789abcdef")]
    [InlineData(" https://open.spotify.com/track/0123456789abcdef?si=1 ", "spotify:track:0123456789abcdef")]
    [InlineData("spotify:user:someone:playlist:0123456789abcdef", "spotify:playlist:0123456789abcdef")]
    [InlineData("https://example.com/track/0123456789abcdef", null)]
    [InlineData("spotify:track:../me", null)]
    [InlineData("", null)]
    public void Understands_spotify_links(string raw, string? uri) => Assert.Equal(uri, SpotifyUri.Normalize(raw));

    // The hub

    private static readonly MusicTrack Song = new("t1", "Morning Light", "The Example Band", "", 200, null);

    private MusicHub Hub(FakePlayer player, Func<TimeSpan, CancellationToken, Task>? wait = null) => new(MusicApp.Spotify, player, () => now, wait ?? ((_, _) => Task.CompletedTask));

    [Fact]
    public async Task Fades_out_pauses_and_puts_the_volume_back()
    {
        var player = new FakePlayer { Now = new(MusicState.Ready) { Playback = MusicPlayback.Playing, Track = Song, Volume = 60 } };
        var hub = Hub(player, (time, _) =>
        {
            now += time;
            return Task.CompletedTask;
        });
        await hub.Refresh();
        Assert.Null(await hub.Perform(MusicCommand.FadeOut(3)));
        for (int i = 0; i < 100 && hub.IsFading; i++) await Task.Delay(5, Stop);
        Assert.Equal([(MusicVerb.SetVolume, 40), (MusicVerb.SetVolume, 20), (MusicVerb.SetVolume, 0), (MusicVerb.Pause, 0), (MusicVerb.SetVolume, 60)],
            player.Sent.Select(c => (c.Verb, c.Verb == MusicVerb.SetVolume ? c.Volume : 0)));
    }

    [Fact]
    public async Task Tells_automations_what_happened_and_keeps_the_reason_a_command_failed()
    {
        var player = new FakePlayer { Now = new(MusicState.Ready) { Playback = MusicPlayback.Paused, Track = Song, Volume = 60 } };
        var hub = Hub(player);
        await hub.Refresh();
        var heard = new List<(MusicEvent, string)>();
        hub.Happened += (what, song) => heard.Add((what, song));
        player.Now = player.Now with { Playback = MusicPlayback.Playing };
        await hub.Refresh();
        player.Now = player.Now with { Track = Song with { Id = "t2", Title = "Evening" } };
        await hub.Refresh();
        player.Now = new(MusicState.NotRunning);
        await hub.Refresh();
        Assert.Equal([(MusicEvent.Started, "Morning Light — The Example Band"), (MusicEvent.TrackChanged, "Evening — The Example Band"), (MusicEvent.Quit, "")], heard);
        player.Refuses = "Spotify is busy.";
        Assert.Equal("Spotify is busy.", await hub.Perform(new(MusicVerb.Next)));
        Assert.Equal("Spotify is busy.", hub.Error);
    }

    // YouTube

    [Fact]
    public async Task Reads_youtube_broadcasts_and_how_one_is_doing()
    {
        var account = await SignedIn(OAuthProvider.YouTube);
        web.StreamYouTube();
        var client = new YouTubeClient(new(web), account) { Now = () => now };
        Assert.Equal("Example Church", await client.Channel());
        var list = await client.Broadcasts();
        Assert.Equal([("now", "Live", "s1"), ("later", "Ready", null)], list.Select(b => (b.Id, b.State, b.StreamId)));
        Assert.StartsWith("Evening Service • Ready • 12/", list[1].Label(CultureInfo.GetCultureInfo("en-US")));
        var status = await client.Status("now");
        Assert.Equal((YouTubeLive.Live, 1284, YouTubeHealth.Warning, "The bitrate is low. • bitrateLow"), (status.Live, status.Viewers, status.Health, status.Summary));
        Assert.Equal("https://www.youtube.com/watch?v=now", status.Url);
        web.Answers[FakeWeb.YouTube + "videos"] = (Func<HttpResponseMessage>)(() => new(HttpStatusCode.Forbidden) { Content = new StringContent("{\"error\":{\"errors\":[{\"message\":\"Quota exceeded.\"}]}}") });
        Assert.Equal("Quota exceeded.", (await Assert.ThrowsAsync<OnlineException>(() => client.Status("now"))).Message);
    }
}
