using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Relay.Core;
using Relay.Core.Music;
using Relay.Desktop;
using SkiaSharp;
using Xunit;

namespace Relay.Tests;

/// <summary>The Music Player and YouTube modules, and their Settings pages.</summary>
public sealed partial class WindowTests
{
    private void SignInOnline()
    {
        string tokens = new JsonObject { ["access"] = "good", ["refresh"] = "again", ["expiresAt"] = gear.Now.AddYears(1).ToUnixTimeSeconds() }.ToJsonString();
        (online.SpotifyClientId, online.GoogleClientId) = ("client-1", "client-2");
        kept.SetSecret("Spotify-sign-in", tokens);
        kept.SetSecret("YouTube-sign-in", tokens);
    }

    private static byte[] Cover()
    {
        using var bitmap = new SKBitmap(300, 300);
        using (var canvas = new SKCanvas(bitmap))
        using (var paint = new SKPaint { Color = SKColors.Goldenrod })
        {
            canvas.Clear(SKColors.DarkSlateBlue);
            canvas.DrawCircle(150, 150, 90, paint);
        }
        using var data = bitmap.Encode(SKEncodedImageFormat.Png, 90);
        return data.ToArray();
    }

    private MusicSnapshot Song(int volume = 62) => new(MusicState.Ready)
    {
        Playback = MusicPlayback.Playing, Track = new("t1", "Morning Light", "The Example Band", "Test Album", 240, Artwork: cover ??= Cover()), Volume = volume, Position = 61, ReadAt = gear.Now,
    };

    private byte[]? cover;

    [AvaloniaFact]
    public async Task Music_player_plays_only_in_Live_Mode()
    {
        window.New(1920, 1080);
        music.Now = Song();
        AddTile("Music", 40, 60, 700, 320, ModuleModel.CreateMusicPlayer());
        AddTile("Small", 800, 60, 260, 300, ModuleModel.CreateMusicPlayer());
        DrawTiles();
        await Until(() => Shows("Morning Light") && Shows("1:01") && Shows("−2:59"));
        Assert.True(Shows("Controls work in Live Mode."));
        window.ToggleLive();
        Settle();
        Snapshot("music-player");
        Assert.False(Shows("Controls work in Live Mode."));
        Click(Find<Button>("Next Track"));
        Click(Find<Button>("Pause"));
        await Until(() => Shows("Paused"));
        Assert.Equal([MusicVerb.Next, MusicVerb.Toggle], music.Sent.Select(s => s.Verb).Take(2));
        // The slider is sent once, when it's let go.
        music.Sent.Clear();
        var slider = Find<Slider>("Volume");
        var middle = Middle(slider);
        window.MouseDown(middle, MouseButton.Left);
        window.MouseMove(middle + new Avalonia.Vector(12, 0));
        window.MouseMove(middle + new Avalonia.Vector(20, 0));
        Assert.Empty(music.Sent);
        window.MouseUp(middle + new Avalonia.Vector(20, 0), MouseButton.Left);
        await Until(() => music.Sent.Count > 0);
        Assert.Equal(MusicVerb.SetVolume, Assert.Single(music.Sent).Verb);
        music.Refuses = "Spotify didn’t answer.";
        Click(Find<Button>("Next Track"));
        await Until(() => Shows("Spotify didn’t answer."));
    }

    [AvaloniaFact]
    public async Task Music_player_says_what_it_needs()
    {
        window.New(1920, 1080);
        AddTile("Here", 40, 60, 400, 260, ModuleModel.CreateMusicPlayer());
        AddTile("There", 500, 60, 400, 260, Kind(ModuleModel.CreateMusicPlayer(), ("app", "spotifyAccount"), ("worksWhileEditing", true)));
        DrawTiles();
        await Until(() => Shows("Spotify isn’t open") && Shows("Not signed in to Spotify"));
        Assert.True(Shows("Use “Open Spotify” in the tile’s settings, or in Live Mode."));
        Snapshot("music-setup");
        window.ToggleLive();
        Settle();
        Click(WithText("Open Spotify"));
        Assert.Equal(1, music.Opened);
    }

    [AvaloniaFact]
    public async Task Music_settings_follow_the_player_that_is_chosen()
    {
        window.New(1920, 1080);
        music.Now = Song();
        Session.AddTile(module: ModuleModel.CreateMusicPlayer());
        OpenSidebar();
        await Until(() => Shows("Connected"));
        Assert.False(Shows("Playlists menu"));
        Snapshot("music-settings-tile");
        Choose("Player", "Spotify account (another computer)");
        Assert.Equal("spotifyAccount", Session.SelectedTile!.Modules[0].Settings.Str("app"));
        Assert.True(Shows("Playlists menu"));
        await Until(() => Shows("Not signed in"));
    }

    [AvaloniaFact]
    public async Task Signs_in_to_Spotify_and_chooses_a_computer()
    {
        internet.PlaySpotify();
        internet.Answers[FakeWeb.SpotifyToken] = FakeWeb.Token("good");
        window.OpenSettings("Music");
        await Until(() => Shows("Add a Client ID below first"));
        Snapshot("music-page-new");
        Fill("Client ID", "client-1");
        Press(Key.Enter);
        Assert.Equal("client-1", online.SpotifyClientId);
        Click(WithText("Sign In…"));
        await Until(() => opened is not null && Shows("Waiting for the browser…"));
        Assert.Equal("accounts.spotify.com", opened!.Host);
        Assert.Contains("redirect_uri=app.relay.spotify%3A%2F%2Fcallback", opened.Query);
        string state = opened.Query.Split("state=")[1].Split('&')[0];
        Assert.True(await Task.Run(() => SignInCallback.Send($"{Online.SpotifyRedirect}?code=abc&state={state}", Online.SpotifyPipe), TestContext.Current.CancellationToken));
        await Until(() => Shows("Signed in") && Shows("Connected to LOBBY-MAC"));
        Choose("Computer", "Booth PC");
        Assert.Equal("Booth PC", online.SpotifyDevice);
        Snapshot("music-page");
        Click(WithText("Sign Out"));
        await Until(() => Shows("Not signed in"));
        Assert.False(online.Spotify.IsSignedIn);
    }

    [AvaloniaFact]
    public async Task Playlists_play_on_the_other_computer()
    {
        SignInOnline();
        internet.PlaySpotify();
        internet.Answers["GET i.scdn.co/mid"] = Cover();
        window.New(1920, 1080);
        AddTile("Lobby", 40, 60, 760, 360, Kind(ModuleModel.CreateMusicPlayer(), ("app", "spotifyAccount")));
        DrawTiles();
        await Until(() => Shows("Morning Light") && Shows("LOBBY-MAC") && Shows("Sunday Walk-In"));
        window.ToggleLive();
        Settle();
        Snapshot("music-account");
        // The picture's server isn't shown the sign-in.
        await Until(() => internet.Asked.Any(a => a.What == "GET i.scdn.co/mid"));
        Assert.Null(internet.Asked.First(a => a.What == "GET i.scdn.co/mid").Token);
        var menu = (MenuFlyout)Find<Button>("Play a playlist").Flyout!;
        Click(Find<Button>("Play a playlist"));
        var item = menu.Items.OfType<MenuItem>().First(i => (i.Header as TextBlock)?.Text == "Hallway");
        item.RaiseEvent(new(MenuItem.ClickEvent));
        menu.Hide();
        await Until(() => internet.Asked.Any(a => a.Body.Contains("spotify:playlist:fedcba9876543210")));
    }

    [AvaloniaFact]
    public async Task Connects_YouTube_through_the_browser()
    {
        internet.StreamYouTube();
        internet.Answers[FakeWeb.GoogleToken] = FakeWeb.Token("good");
        window.OpenSettings("Live Stream");
        Settle();
        Assert.False(WithText("Connect YouTube…").IsEnabled);
        Snapshot("live-stream-new");
        Fill("Google OAuth client ID", "client-2");
        Press(Key.Enter);
        Click(WithText("Connect YouTube…"));
        await Until(() => opened is not null);
        string redirect = Uri.UnescapeDataString(opened!.Query.Split("redirect_uri=")[1].Split('&')[0]), state = opened.Query.Split("state=")[1].Split('&')[0];
        using (var browser = new HttpClient(new SocketsHttpHandler { UseProxy = false }))
            await browser.GetStringAsync($"{redirect}/?state={state}&code=abc", TestContext.Current.CancellationToken);
        await Until(() => Shows("Connected as Example Church"));
        Snapshot("live-stream");
        Click(WithText("Disconnect YouTube"));
        await Until(() => Shows("Not connected"));
        Click(WithText("Connect YouTube…"));
        await Until(() => Shows("Waiting for the browser…"));
        Click(WithText("Cancel"));
        await Until(() => !Shows("Waiting for the browser…"));
    }

    [AvaloniaFact]
    public async Task YouTube_tile_shows_the_stream_and_says_when_it_is_old()
    {
        SignInOnline();
        internet.StreamYouTube();
        window.New(1920, 1080);
        AddTile("Stream", 40, 60, 480, 340, Kind(ModuleModel.CreateYouTube(), ("selectedBroadcastID", "now")));
        AddTile("None", 560, 60, 480, 340, ModuleModel.CreateYouTube());
        DrawTiles();
        await Until(() => Shows("Morning Service") && Shows("LIVE") && Shows("The bitrate is low. • bitrateLow"));
        Assert.True(ShowsPart("284"));
        Assert.True(Shows("No Broadcast Selected"));
        Click(WithText("Open"));
        Assert.Equal("https://www.youtube.com/watch?v=now", opened!.AbsoluteUri);
        Snapshot("youtube-tile");
        foreach (string key in internet.Answers.Keys.Where(k => k.StartsWith(FakeWeb.YouTube))) internet.Answers[key] = 500;
        await Until(() => ShowsPart("Offline"));
        Assert.True(Shows("Morning Service"));
    }

    [AvaloniaFact]
    public async Task YouTube_settings_choose_a_broadcast()
    {
        SignInOnline();
        internet.StreamYouTube();
        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateYouTube());
        OpenSidebar();
        // The one that's live is chosen for them, once.
        await Until(() => Shows("Connected as Example Church") && Session.SelectedTile!.Modules[0].Settings.Str("selectedBroadcastID") == "now");
        Assert.Equal(("Morning Service", "s1"), (Session.SelectedTile!.Modules[0].Settings.Str("selectedBroadcastTitle"), Session.SelectedTile.Modules[0].Settings.Str("selectedStreamID")));
        Snapshot("youtube-settings");
        Choose("Broadcast", "None");
        Assert.Null(Session.SelectedTile!.Modules[0].Settings.Str("selectedBroadcastID"));
        Click(WithText("Refresh broadcasts"));
        await Until(() => Shows("Refresh broadcasts"));
        Assert.Null(Session.SelectedTile!.Modules[0].Settings.Str("selectedBroadcastID"));
    }
}
