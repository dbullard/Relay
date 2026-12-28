using System.Diagnostics;
using System.IO.Pipes;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Microsoft.Win32;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Keeps the sign-in in a file only this Windows account can decrypt.</summary>
public sealed class ProtectedTokenStore(string path) : IPcoTokenStore
{
    private PcoTokens? tokens;
    private bool loaded;

    /// <summary>Windows only: elsewhere, such as a developer's Mac, there's no key to encrypt with, so nothing is written.</summary>
    public static IPcoTokenStore Default() =>
        OperatingSystem.IsWindows() ? new ProtectedTokenStore(Path.Combine(AppSettings.Folder, "planning-center.dat")) : new MemoryPcoTokenStore();

    public PcoTokens? Load()
    {
        lock (this)
        {
            if (loaded || !OperatingSystem.IsWindows()) return tokens;
            loaded = true;
            try { tokens = PcoTokens.FromJson(Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(path), null, DataProtectionScope.CurrentUser))); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException) { }
            return tokens;
        }
    }

    public void Save(PcoTokens? value)
    {
        lock (this)
        {
            (tokens, loaded) = (value, true);
            if (!OperatingSystem.IsWindows()) return;
            try
            {
                if (value is null) File.Delete(path);
                else
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                    File.WriteAllBytes(path, ProtectedData.Protect(Encoding.UTF8.GetBytes(value.ToJson()), null, DataProtectionScope.CurrentUser));
                }
            }
            // The sign-in still works until Relay closes.
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException) { }
        }
    }
}

/// <summary>
/// Brings the browser back to Relay. Windows opens the address by starting Relay again, and that second
/// copy hands it to the one that's waiting, then closes.
/// </summary>
public static class SignInCallback
{
    private const string Pipe = "app.relay.pco.callback";
    private static readonly Dictionary<string, string> Pipes = new() { [PcoAuth.Scheme] = Pipe, [Online.SpotifyScheme] = Online.SpotifyPipe };

    /// <summary>Where a sign-in address that started this copy of Relay should go. Null for anything else.</summary>
    public static string? PipeFor(string text) => Pipes.FirstOrDefault(p => text.StartsWith(p.Key + ":", StringComparison.OrdinalIgnoreCase)).Value;

    /// <summary>Tells Windows, for this account only, that Relay opens the addresses beginning with this, where a service sends people back to.</summary>
    public static void Register(string scheme = PcoAuth.Scheme)
    {
        // Not from the tests or `dotnet`, which couldn't take the address.
        if (!OperatingSystem.IsWindows() || Environment.ProcessPath is not { } exe || Path.GetFileName(exe) != "Relay.exe") return;
        using var key = Registry.CurrentUser.CreateSubKey($@"Software\Classes\{scheme}");
        key.SetValue("", "URL:Relay sign-in");
        key.SetValue("URL Protocol", "");
        using var command = key.CreateSubKey(@"shell\open\command");
        command.SetValue("", $"\"{exe}\" \"%1\"");
    }

    /// <summary>Passes the address to the Relay that's waiting for it. False when none is.</summary>
    public static bool Send(string callback, string pipe = Pipe)
    {
        try
        {
            using var client = new NamedPipeClientStream(".", pipe, PipeDirection.Out, PipeOptions.CurrentUserOnly);
            client.Connect(3000);
            client.Write(Encoding.UTF8.GetBytes(callback));
            return true;
        }
        catch (Exception e) when (e is IOException or TimeoutException or UnauthorizedAccessException) { return false; }
    }

    /// <summary>Waits for the next address.</summary>
    public static async Task<string> Receive(CancellationToken stop, string pipe = Pipe)
    {
        await using var server = new NamedPipeServerStream(pipe, PipeDirection.In, 1, PipeTransmissionMode.Byte, PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
        await server.WaitForConnectionAsync(stop);
        var text = new byte[8192];
        int length = 0;
        while (length < text.Length && await server.ReadAsync(text.AsMemory(length), stop) is > 0 and var read) length += read;
        return Encoding.UTF8.GetString(text, 0, length);
    }
}

/// <summary>Planning Center for the whole app: the sign-in, and keeping the open dashboard's plans current.</summary>
public sealed class PlanningCenter
{
    /// <summary>How the last load of a plan went.</summary>
    public sealed record Status(string? Error = null, DateTimeOffset? SucceededAt = null, bool Loading = false);

    public static readonly TimeSpan LiveInterval = TimeSpan.FromSeconds(120), StaleAfter = LiveInterval * 3;
    private static readonly TimeSpan WarmInterval = TimeSpan.FromSeconds(30), PositionsLife = TimeSpan.FromMinutes(30), ListLife = TimeSpan.FromSeconds(300);

    private readonly AppSettings settings;
    private readonly HttpClient http;
    private readonly Dictionary<string, Status> statuses = [];
    private readonly Dictionary<string, DateTimeOffset> attempts = [];
    private readonly Dictionary<string, (DateTimeOffset At, IReadOnlyDictionary<string, IReadOnlyList<string>> Value)> positions = [];
    private readonly Dictionary<string, (DateTimeOffset At, object Value)> lists = [];
    private readonly Dictionary<string, DateTime> checkedTabs = [];
    private readonly Dictionary<string, Task<Bitmap?>> photos = [];
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(5) };
    private CancellationTokenSource? signingIn;
    private DashboardSession? session;
    private DateTimeOffset nextAdvance;
    private string? shown;

    public PcoAuth Auth { get; }
    public PcoClient Client { get; }
    public PcoLiveStatus Live { get; }
    public PcoLocale Locale { get; init; } = PcoLocale.Current;
    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;
    public Action<Uri> OpenBrowser { get; init; } = uri => Process.Start(new ProcessStartInfo(uri.AbsoluteUri) { UseShellExecute = true });

    /// <summary>Set while Tab Settings is open, so nothing changes the choices under the person's hands.</summary>
    public bool Paused { get; set; }

    /// <summary>The sign-in, a plan or its status changed.</summary>
    public event Action? Changed;

    public PlanningCenter(AppSettings settings, IPcoTokenStore store, HttpMessageHandler? handler = null, Func<TimeSpan, CancellationToken, Task>? wait = null)
    {
        this.settings = settings;
        http = new HttpClient(handler ?? new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(5) }) { Timeout = TimeSpan.FromSeconds(30) };
        Auth = new PcoAuth(http, store, () => settings.PlanningCenterClientId ?? "");
        Client = new PcoClient(http, Auth) { Wait = wait ?? Task.Delay };
        Live = new PcoLiveStatus(Client.Live, async (type, plan, stop) => new PcoOutline(await Client.PlanItems(type, plan, stop), Locale));
        timer.Tick += (_, _) => OnTick();
    }

    // Signing in

    public bool IsSignedIn => Auth.IsSignedIn;
    public bool IsSigningIn => signingIn is not null;
    public bool HasClientId => !string.IsNullOrWhiteSpace(settings.PlanningCenterClientId);
    public string ClientId => settings.PlanningCenterClientId ?? "";
    public string? AccountName => settings.PlanningCenterAccount;

    public void SetClientId(string id)
    {
        settings.PlanningCenterClientId = id.Trim() is { Length: > 0 } typed ? typed : null;
        settings.Save();
        Changed?.Invoke();
    }

    /// <summary>Opens the browser and waits for it to come back. False when the person canceled.</summary>
    public async Task<bool> SignIn()
    {
        CancelSignIn();
        var uri = Auth.Begin();
        var waiting = signingIn = new CancellationTokenSource(TimeSpan.FromMinutes(10));
        Changed?.Invoke();
        try
        {
            SignInCallback.Register();
            var callback = SignInCallback.Receive(waiting.Token);
            OpenBrowser(uri);
            while (!await Auth.Finish(await callback, waiting.Token)) callback = SignInCallback.Receive(waiting.Token);
        }
        catch (OperationCanceledException) { return false; }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        {
            throw new PcoException(-1, "Relay couldn't open the browser to sign in. Close other copies of Relay and try again.", e);
        }
        finally
        {
            if (signingIn == waiting)
            {
                signingIn = null;
                Auth.Cancel();
            }
            waiting.Dispose();
            Changed?.Invoke();
        }
        await SignedIn();
        return true;
    }

    /// <summary>What follows a sign-in: the name for Settings, and the plan on screen.</summary>
    public async Task SignedIn()
    {
        statuses.Clear();
        attempts.Clear();
        lists.Clear();
        settings.PlanningCenterAccount = null;
        Changed?.Invoke();
        _ = RefreshShown(TimeSpan.Zero);
        // The name is only for show; being signed in doesn't depend on it.
        try { settings.PlanningCenterAccount = await Client.AccountName(); }
        catch (PcoException) { }
        settings.Save();
        Changed?.Invoke();
    }

    public void CancelSignIn()
    {
        signingIn?.Cancel();
        signingIn = null;
        Auth.Cancel();
    }

    public void SignOut()
    {
        CancelSignIn();
        Auth.SignOut();
        settings.PlanningCenterAccount = null;
        settings.Save();
        lists.Clear();
        statuses.Clear();
        Changed?.Invoke();
    }

    // The open dashboard

    /// <summary>Keeps this dashboard's plans current from now on.</summary>
    public void Attach(DashboardSession session)
    {
        this.session = session;
        session.Changed += change => { if (change == SessionChange.Structure) OnShown(); };
        timer.Start();
        OnShown();
    }

    private void OnShown()
    {
        string? now = session?.Tab is { } tab && IsConfigured(tab) ? $"{tab.Id}|{PcoSnapshot.Key(tab.Json)}|{session.IsLive}" : null;
        if (now == shown) return;
        shown = now;
        _ = RefreshShown(WarmInterval);
    }

    private async Task RefreshShown(TimeSpan every)
    {
        if (!Paused && IsSignedIn && session?.Tab is { IsMirror: false } tab && IsConfigured(tab)) await Refresh(tab, every);
    }

    private void OnTick()
    {
        if (Paused || !IsSignedIn || session?.File is null) return;
        if (session.IsLive) _ = RefreshShown(LiveInterval);
        if (Now() >= nextAdvance)
        {
            nextAdvance = Now().AddSeconds(60);
            _ = AutoAdvance();
        }
    }

    public static bool IsConfigured(TabModel tab) => !string.IsNullOrWhiteSpace(tab.Json.Str("serviceTypeID"))
        && !string.IsNullOrWhiteSpace(tab.Json.Str("planID")) && PcoText.Labels(tab.Json.Str("serviceTimeName")).Count > 0;

    public Status StatusOf(TabModel tab) => statuses.GetValueOrDefault(PcoSnapshot.Key(tab.Json)) ?? new Status();

    /// <summary>Loads the tab's plan again, unless that was tried less than <paramref name="every"/> ago. What's on screen stays when it fails.</summary>
    public async Task<bool> Refresh(TabModel tab, TimeSpan every = default)
    {
        string key = PcoSnapshot.Key(tab.Json), id = tab.Id;
        var status = StatusOf(tab);
        if (status.Loading || every > TimeSpan.Zero && attempts.TryGetValue(key, out var last) && Now() - last < every) return false;
        attempts[key] = Now();
        SetStatus(key, status with { Loading = true });
        try
        {
            var fields = await Load(tab.Json.Str("serviceTypeID")!, tab.Json.Str("planID")!, tab.Json.Str("serviceTimeName"));
            session?.StorePlan(id, key, fields);
            SetStatus(key, new(SucceededAt: Now()));
            return true;
        }
        catch (PcoException e)
        {
            SetStatus(key, status with { Error = e.Reason, Loading = false });
            return false;
        }
        catch (Exception)
        {
            // An answer that makes no sense must not leave the tile loading for good.
            SetStatus(key, status with { Error = "Couldn't load Planning Center data", Loading = false });
            throw;
        }
    }

    private void SetStatus(string key, Status status)
    {
        statuses[key] = status;
        Changed?.Invoke();
    }

    /// <summary>Everything a tab saves about a plan.</summary>
    public async Task<Dictionary<string, JsonNode?>> Load(string type, string plan, string? times)
    {
        var data = await Client.PlanItems(type, plan);
        var members = await Client.Members(type, plan);
        var ids = PcoTime.Ids(PcoTime.From(data.Times, Locale), times);
        var leaders = await Client.Leaders(type, data, members, ids);
        // Only a Person tile's list of empty positions needs these, so a rundown shows without them.
        if (!positions.TryGetValue(type, out var known) || Now() - known.At > PositionsLife)
        {
            try { positions[type] = known = (Now(), await Client.TeamPositions(type)); }
            catch (PcoException) { }
        }
        return PcoSnapshot.Fields(type, plan, times, data, members, leaders, known.Value, Locale);
    }

    internal async Task AutoAdvance()
    {
        if (session?.File is not { } file) return;
        foreach (var tab in file.Tabs.Where(t => !t.IsMirror && t.Json.Bool("pcoAutoAdvanceEnabled") == true && IsConfigured(t)).ToList())
        {
            var now = TimeZoneInfo.ConvertTime(Now(), Locale.Zone);
            var check = PcoAutoAdvance.Checkpoint(tab.Json.Int("pcoAutoAdvanceCheckWeekday") ?? 2, tab.Json.Int("pcoAutoAdvanceCheckTimeMinutes") ?? 900, now.DateTime);
            string id = tab.Id, key = PcoSnapshot.Key(tab.Json), type = tab.Json.Str("serviceTypeID")!;
            if (checkedTabs.TryGetValue(id + key, out var done) && done >= check) continue;
            try
            {
                var due = new DateTimeOffset(check, Locale.Zone.GetUtcOffset(check));
                if (PcoAutoAdvance.Next(await Client.Plans(type), tab.Json.Str("planID")!, due) is { } next)
                {
                    // The new plan and its rundown go in together, so the tile never shows one with the other's name.
                    var fields = await Load(type, next.Id, tab.Json.Str("serviceTimeName"));
                    (fields["planID"], fields["planTitle"], fields["planDateLabel"]) = (next.Id, next.Title, next.Date is { } d ? Locale.Day(d) : null);
                    if (Paused || session.StorePlan(id, key, fields) is false) continue;
                    if (session.Tab is { } now_ && Json.SameId(now_.Id, id)) SetStatus(PcoSnapshot.Key(now_.Json), new(SucceededAt: Now()));
                }
                checkedTabs[id + key] = check;
            }
            // Tried again in a minute.
            catch (PcoException) { }
        }
    }

    // Lists for Tab Settings

    public Task<IReadOnlyList<PcoServiceType>> ServiceTypes() => Cached("types", () => Client.ServiceTypes());
    public Task<IReadOnlyList<PcoPlanChoice>> Plans(string type) => Cached("plans-" + type, () => Client.Plans(type));

    private async Task<IReadOnlyList<T>> Cached<T>(string key, Func<Task<IReadOnlyList<T>>> load)
    {
        if (lists.TryGetValue(key, out var known) && Now() - known.At < ListLife) return (IReadOnlyList<T>)known.Value;
        var fresh = await load();
        lists[key] = (Now(), fresh);
        return fresh;
    }

    public void ForgetLists() => lists.Clear();

    // Photos

    /// <summary>A person's Planning Center photo. The links are public, so the sign-in isn't sent with them.</summary>
    public Task<Bitmap?> Photo(string? url, int width = 128)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps) return Task.FromResult<Bitmap?>(null);
        if (width > 128) uri = PcoPhoto.Sized(uri, width);
        if (photos.TryGetValue(uri.AbsoluteUri, out var known) && !(known.IsCompleted && known.Result is null)) return known;
        return photos[uri.AbsoluteUri] = Load();

        async Task<Bitmap?> Load()
        {
            try
            {
                using var response = await http.GetAsync(uri);
                if (!response.IsSuccessStatusCode || response.Content.Headers.ContentLength > 5_000_000) return null;
                using var stream = new MemoryStream(await response.Content.ReadAsByteArrayAsync());
                return Bitmap.DecodeToWidth(stream, width);
            }
            catch (Exception e) when (e is HttpRequestException or IOException or TaskCanceledException or ArgumentException or InvalidOperationException) { return null; }
        }
    }
}
