using System.ComponentModel;
using System.Net;
using System.Net.Sockets;
using System.Text;
using Avalonia.Media.Imaging;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.Online;

namespace Relay.Desktop;

/// <summary>The services Relay signs in to on the web, and the music players.</summary>
public sealed class Online
{
    public const string SpotifyScheme = "app.relay.spotify", SpotifyRedirect = SpotifyScheme + "://callback", SpotifyPipe = SpotifyScheme + ".callback";
    private const string SpotifyId = "spotifyClientId", SpotifyComputer = "spotifyDevice", GoogleId = "youTubeClientId", GoogleSecretKey = "youTube-client-secret", GoogleRedirectKey = "youTubeRedirect";
    private const int PicturesKept = 12;

    private readonly Connections saved;
    private readonly HttpClient http;
    private readonly Dictionary<object, Task<Bitmap?>> pictures = [];
    private readonly Dictionary<MusicApp, MusicHub> hubs;
    private CancellationTokenSource? signingIn;

    public OnlineAccount Spotify { get; }
    public SpotifyAccountPlayer SpotifyPlayer { get; }
    public OnlineAccount YouTube { get; }
    public YouTubeClient YouTubeClient { get; }
    public Shared<(string Broadcast, double Seconds), YouTubeMonitor> Broadcasts { get; }
    public Func<DateTimeOffset> Now { get; }
    public Action<Uri> OpenBrowser { get; init; } = uri => System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true })?.Dispose();

    /// <summary>A sign-in began or ended.</summary>
    public event Action? Changed;

    /// <param name="player">The players on this PC. Tests put stand-ins here.</param>
    public Online(Connections saved, HttpMessageHandler? handler = null, GearNetwork? clock = null, Func<MusicApp, IMusicBackend>? player = null)
    {
        this.saved = saved;
        clock ??= new();
        Now = clock.Now;
        http = new(handler ?? new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(5) }) { Timeout = TimeSpan.FromSeconds(30) };
        Spotify = new(OAuthProvider.Spotify, http, saved, () => SpotifyClientId) { Now = Now };
        SpotifyPlayer = new(http, Spotify, () => SpotifyDevice, Now);
        YouTube = new(OAuthProvider.YouTube, http, saved, () => GoogleClientId, () => GoogleSecret) { Now = Now };
        YouTubeClient = new(http, YouTube) { Now = Now };
        Broadcasts = new(k => new(YouTubeClient, k.Broadcast, k.Seconds, clock.Wait));
        hubs = Enum.GetValues<MusicApp>().ToDictionary(a => a, a => new MusicHub(a, a == MusicApp.SpotifyAccount ? SpotifyPlayer : player?.Invoke(a) ?? ThisPc(a, Now), Now, clock.Wait));
    }

    private static IMusicBackend ThisPc(MusicApp app, Func<DateTimeOffset> now) => OperatingSystem.IsWindowsVersionAtLeast(10, 0, 17763) ? new WindowsMusic(app, now) : new NoMusic();

    public MusicHub Music(MusicApp app) => hubs[app];
    public IEnumerable<MusicHub> Players => hubs.Values;

    // The person's own registrations. Only the secret is one, so only that is encrypted.

    public string SpotifyClientId { get => saved.Value(SpotifyId) ?? ""; set => Keep(SpotifyId, value); }

    /// <summary>The computer to control, by its Spotify name. Empty means whichever is playing.</summary>
    public string SpotifyDevice { get => saved.Value(SpotifyComputer) ?? ""; set => Keep(SpotifyComputer, value); }
    public string GoogleClientId { get => saved.Value(GoogleId) ?? ""; set => Keep(GoogleId, value); }
    public string GoogleSecret { get => saved.Secret(GoogleSecretKey); set => saved.SetSecret(GoogleSecretKey, value.Trim()); }
    public string GoogleRedirect { get => saved.Value(GoogleRedirectKey) ?? ""; set => Keep(GoogleRedirectKey, value); }

    private void Keep(string key, string value) => saved.SetValue(key, value.Trim() is { Length: > 0 } text ? text : null);

    // Signing in

    public bool IsSigningIn => signingIn is not null;

    public Task<bool> SignInToSpotify() => SignIn(Spotify, stop =>
    {
        SignInCallback.Register(SpotifyScheme);
        return (SpotifyRedirect, () => SignInCallback.Receive(stop, SpotifyPipe), null);
    }, () =>
    {
        ForgetSpotify();
        _ = Music(MusicApp.SpotifyAccount).LoadPlaylists(true);
    });

    public Task<bool> SignInToYouTube() => SignIn(YouTube, stop =>
    {
        var listener = new BrowserReturn(GoogleRedirect);
        return (listener.Address, () => listener.Receive(stop), listener);
    });

    public void SignOutOfSpotify()
    {
        Spotify.SignOut();
        ForgetSpotify();
    }

    private void ForgetSpotify()
    {
        SpotifyPlayer.Forget();
        Music(MusicApp.SpotifyAccount).Forget();
        _ = Music(MusicApp.SpotifyAccount).Refresh();
    }

    /// <summary>Opens the browser and waits for it to come back. False when the person canceled.</summary>
    private async Task<bool> SignIn(OnlineAccount account, Func<CancellationToken, (string Redirect, Func<Task<string>> Next, IDisposable? Listener)> prepare, Action? done = null)
    {
        CancelSignIn();
        var waiting = signingIn = new(TimeSpan.FromMinutes(10));
        Changed?.Invoke();
        IDisposable? listener = null;
        try
        {
            (string redirect, var next, listener) = prepare(waiting.Token);
            var uri = account.Begin(redirect);
            var callback = next();
            OpenBrowser(uri);
            while (!await account.Finish(await callback, waiting.Token)) callback = next();
            done?.Invoke();
            return true;
        }
        catch (OperationCanceledException) { return false; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or Win32Exception)
        {
            throw new OnlineException("Relay couldn't open the browser to sign in. Close other copies of Relay and try again.");
        }
        catch (SocketException) { throw new OnlineException("Another app is using the port in the redirect URI, so the browser can't come back to Relay."); }
        finally
        {
            waiting.Cancel();
            listener?.Dispose();
            if (signingIn == waiting)
            {
                signingIn = null;
                account.Cancel();
            }
            Changed?.Invoke();
        }
    }

    public void CancelSignIn()
    {
        signingIn?.Cancel();
        signingIn = null;
    }

    // Album art

    /// <summary>A track's picture. The addresses are public, so the sign-in isn't sent with them.</summary>
    public Task<Bitmap?> Picture(MusicTrack? track)
    {
        object? key = (object?)track?.Artwork ?? track?.ArtworkUrl;
        if (key is null) return Task.FromResult<Bitmap?>(null);
        if (pictures.TryGetValue(key, out var known) && !(known.IsCompleted && known.Result is null)) return known;
        if (pictures.Count >= PicturesKept) pictures.Clear();
        return pictures[key] = Load();

        async Task<Bitmap?> Load()
        {
            try
            {
                byte[]? data = track!.Artwork;
                if (data is null)
                {
                    if (!Uri.TryCreate(track.ArtworkUrl, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps) return null;
                    data = await http.GetByteArrayAsync(uri);
                }
                return Bitmap.DecodeToWidth(new MemoryStream(data), 560);
            }
            catch (Exception e) when (e is HttpRequestException or IOException or TaskCanceledException or ArgumentException or InvalidOperationException) { return null; }
        }
    }
}

/// <summary>
/// Takes the browser back from Google, which only returns to desktop apps through an address on the computer
/// itself. Nothing outside this PC can reach it, and it closes with the sign-in.
/// </summary>
internal sealed class BrowserReturn : IDisposable
{
    private const string Page = "<!doctype html><meta charset=utf-8><title>Relay</title><body style=\"font-family:system-ui;padding:32px;background:#111;color:#fff\"><h2>Return to Relay</h2><p>You can close this window.</p>";
    private readonly TcpListener listener;

    /// <summary>The redirect URI to give Google.</summary>
    public string Address { get; }

    /// <param name="registered">The person's own redirect URI, or empty for a free port, which Google allows for desktop apps.</param>
    public BrowserReturn(string registered)
    {
        int port = 0;
        if (registered.Length > 0)
        {
            if (!Uri.TryCreate(registered, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttp || uri.IsDefaultPort || uri.Host is not ("127.0.0.1" or "localhost"))
                throw new OnlineException($"The YouTube OAuth redirect URI is invalid on Windows: {registered}. Leave it blank, or use http://127.0.0.1 with a port.");
            port = uri.Port;
        }
        listener = new(IPAddress.Loopback, port);
        listener.Start();
        Address = registered.Length > 0 ? registered : $"http://127.0.0.1:{((IPEndPoint)listener.LocalEndpoint).Port}";
    }

    /// <summary>The next address the browser opens here. Browsers also ask for an icon, and open connections they don't use.</summary>
    public async Task<string> Receive(CancellationToken stop)
    {
        while (true)
        {
            using var client = await listener.AcceptTcpClientAsync(stop);
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(stop);
            limit.CancelAfter(TimeSpan.FromSeconds(5));
            try
            {
                var stream = client.GetStream();
                using var reader = new StreamReader(stream, Encoding.ASCII, leaveOpen: true);
                string? line = await reader.ReadLineAsync(limit.Token);
                while (await reader.ReadLineAsync(limit.Token) is { Length: > 0 }) { }
                bool ours = line?.Split(' ') is ["GET", var asked, ..] && asked.Contains("state=", StringComparison.Ordinal);
                byte[] body = Encoding.UTF8.GetBytes(ours ? Page : "");
                await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 {(ours ? "200 OK" : "404 Not Found")}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {body.Length}\r\nConnection: close\r\n\r\n"), limit.Token);
                await stream.WriteAsync(body, limit.Token);
                if (ours) return new Uri(new Uri(Address), line!.Split(' ')[1]).AbsoluteUri;
            }
            catch (Exception e) when (e is IOException or OperationCanceledException && !stop.IsCancellationRequested) { }
        }
    }

    public void Dispose() => listener.Dispose();
}
