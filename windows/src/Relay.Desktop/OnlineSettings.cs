using System.ComponentModel;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core.Music;
using Relay.Core.Online;

namespace Relay.Desktop;

/// <summary>A Settings page with a sign-in and the person's own registration behind it.</summary>
public abstract class OnlineSettingsPage : UserControl
{
    private const string Guide = "https://github.com/dbullard/Relay/blob/main/docs/INTEGRATIONS.md";
    private readonly List<(TextBox Box, Func<string> Saved, Action<string> Save)> fields = [];

    protected Online Online { get; }
    protected string? Error { get; set; }
    protected string? SavedWord { get; private set; }

    protected OnlineSettingsPage(Online online) => Online = online;

    /// <summary>A field that's saved on Return or on leaving it.</summary>
    protected TextBox Field(string name, Func<string> saved, Action<string> save, bool secret = false)
    {
        var box = Ui.Field(name, saved(), _ => { }, name);
        if (secret) box.PasswordChar = '•';
        box.LostFocus += (_, _) => Commit();
        box.KeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter) return;
            e.Handled = true;
            Commit();
        };
        fields.Add((box, saved, save));
        return box;
    }

    protected void Commit()
    {
        bool changed = false;
        foreach (var (box, saved, save) in fields)
        {
            string typed = box.Text?.Trim() ?? "";
            if (typed == saved()) continue;
            save(typed);
            (SavedWord, Error, changed) = (typed.Length > 0 ? "Saved" : "Removed", null, true);
        }
        if (changed) Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Online.Changed += Refresh;
        Refresh();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Online.Changed -= Refresh;
        Commit();
        Online.CancelSignIn();
        base.OnDetachedFromVisualTree(e);
    }

    protected async void Connect(Func<Task<bool>> signIn, Action done)
    {
        Commit();
        Error = null;
        try
        {
            // The browser is in front by now.
            if (await signIn())
            {
                (TopLevel.GetTopLevel(this) as Window)?.Activate();
                done();
            }
        }
        catch (OnlineException e) { Error = e.Message; }
        if (VisualRoot is not null) Refresh();
    }

    protected void Refresh()
    {
        var typing = fields.Select(f => f.Box).FirstOrDefault(b => b.IsKeyboardFocusWithin);
        foreach (var (box, _, _) in fields) (box.Parent as Panel)?.Children.Remove(box);
        Content = Draw();
        typing?.Focus();
    }

    protected abstract Control Draw();

    protected static Button Link(string text, Action action)
    {
        var link = Ui.Button(Ui.Text(text, 12, 600, Ui.Accent), action);
        link.Padding = new(2);
        return link;
    }

    protected Button GuideLink() => Link("Setup guide", () => Open(Guide));

    protected void Open(string address)
    {
        try { Online.OpenBrowser(new(address)); }
        catch (Exception e) when (e is Win32Exception or PlatformNotSupportedException)
        {
            Error = $"Relay couldn't open the browser. The address is {address}";
            Refresh();
        }
    }

    public static StackPanel StatusRow(bool on, string text)
    {
        var dot = new Ellipse { Width = 10, Height = 10, Fill = on ? Brushes.LimeGreen : Ui.Red, VerticalAlignment = VerticalAlignment.Center };
        return Ui.Row(10, dot, Ui.Text(text, 13, 400, on ? Ui.Primary : Ui.Secondary));
    }

    protected static T Left<T>(T control) where T : Control
    {
        control.HorizontalAlignment = HorizontalAlignment.Left;
        return control;
    }

    protected StackPanel Waiting() => Left(Ui.Row(10, new ProgressBar { IsIndeterminate = true, Width = 90, MinWidth = 0, VerticalAlignment = VerticalAlignment.Center },
        Ui.Text("Waiting for the browser…", 13, 400, Ui.Secondary), Ui.Plain("Cancel", Online.CancelSignIn)));
}

/// <summary>Settings › Live Stream: the YouTube sign-in.</summary>
public sealed class LiveStreamSettingsPage : OnlineSettingsPage
{
    private readonly TextBox id, secret, redirect;
    private string? channel;

    public LiveStreamSettingsPage(Online online) : base(online)
    {
        id = Field("Google OAuth client ID", () => Online.GoogleClientId, v => Online.GoogleClientId = v);
        secret = Field("Client secret (only if your client has one)", () => Online.GoogleSecret, v => Online.GoogleSecret = v, true);
        redirect = Field("Redirect URI (leave blank for the default)", () => Online.GoogleRedirect, v => Online.GoogleRedirect = v);
        if (online.YouTube.IsSignedIn) LoadName();
    }

    private async void LoadName()
    {
        try { channel = await Online.YouTubeClient.Channel(); }
        catch (OnlineException e) { Error = e.Message; }
        if (VisualRoot is not null) Refresh();
    }

    protected override Control Draw()
    {
        var help = SettingsPanel.Help("How to connect YouTube", "Connect YouTube", "Sign in through the browser and approve access. Relay stores the token locally.",
            "1. Click “Connect YouTube…”\n2. Complete the browser sign-in and approval.\n3. Return to Relay; status should show connected.");
        bool connected = Online.YouTube.IsSignedIn, registered = Online.GoogleClientId.Length > 0;
        var body = Ui.Column(16, StatusRow(connected, !connected ? "Not connected" : channel is { Length: > 0 } ? $"Connected as {channel}" : "Connected to YouTube"));
        if (connected) body.Children.Add(Left(Ui.Button(Ui.Text("Disconnect YouTube", 13, 500, Ui.Red), () =>
        {
            channel = null;
            Online.YouTube.SignOut();
            Refresh();
        }, null, 7, Ui.Fill)));
        else if (Online.IsSigningIn) body.Children.Add(Waiting());
        else
        {
            var connect = Ui.Prominent("Connect YouTube…", () => Connect(Online.SignInToYouTube, LoadName));
            connect.IsEnabled = registered;
            body.Children.Add(Left(connect));
            if (!registered) body.Children.Add(Ui.Wrapped("Relay uses your own Google OAuth client to sign in to YouTube. Add its client ID under App Registration below, then connect."));
        }
        if (Error is not null) body.Children.Add(Ui.Wrapped(Error, 12, Ui.Red));
        body.Children.Add(Ui.Wrapped("Use this connection for the YouTube Stream Monitor module. Relay opens Google sign-in in your browser, then securely stores the token for live status, viewer counts, and health checks."));
        body.Children.Add(Ui.Card("App Registration",
            Ui.Wrapped("Relay can't include shared keys for this service, so it uses your own app registration. These values stay on this device.", 11),
            StatusRow(registered, registered ? "Configured" : "Not configured"), id, secret, redirect,
            Ui.Wrapped("In Google Cloud, choose “Desktop app” as the client type. It comes with a client secret, and needs no redirect URI.", 11),
            Ui.Row(12, Link("Open Google Cloud credentials", () => Open("https://console.cloud.google.com/apis/credentials")), GuideLink()),
            SavedWord is not null ? Ui.Text(SavedWord, 11, 400, Brushes.LimeGreen)
                : Ui.Wrapped("Changes save when you press Return or leave a field. Clearing a field removes the saved value.", 11)));
        return SettingsPanel.Frame("Live Stream", help, body);
    }
}

/// <summary>Settings › Music: the apps on this PC, which need nothing, and the Spotify account, which needs a sign-in.</summary>
public sealed class MusicSettingsPage : OnlineSettingsPage
{
    private readonly TextBox id;
    private readonly List<IDisposable> watching = [];
    private readonly Avalonia.Threading.DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(500) };
    private IReadOnlyList<SpotifyDevice> devices = [];
    private bool showsApp;
    private object? shown;

    public MusicSettingsPage(Online online) : base(online)
    {
        id = Field("Client ID", () => Online.SpotifyClientId, v => Online.SpotifyClientId = v);
        id.PlaceholderText = "Paste from Spotify";
        id.Width = 300;
        showsApp = online.SpotifyClientId.Length == 0;
        timer.Tick += (_, _) => Follow();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        foreach (var player in Online.Players) watching.Add(player.Watch());
        timer.Start();
        if (Online.Spotify.IsSignedIn) LoadDevices();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        timer.Stop();
        foreach (var watch in watching) watch.Dispose();
        watching.Clear();
        base.OnDetachedFromVisualTree(e);
    }

    private void Follow()
    {
        object now = string.Join('\n', Online.Players.Select(p => MusicSetup.Of(p).Text));
        if (now.Equals(shown)) return;
        shown = now;
        Refresh();
    }

    private async void LoadDevices()
    {
        try { (devices, Error) = (await Online.SpotifyPlayer.Devices(true), null); }
        catch (MusicException e) { if (!e.IsSignedOut) Error = e.Message; }
        if (VisualRoot is not null) Refresh();
    }

    protected override Control Draw()
    {
        var body = Ui.Column(20, Ui.Wrapped("Control a music app on this PC, or Spotify on another computer.", 13),
            Ui.Column(6, Ui.Card("On This PC", [.. MusicApps.OnThisPc.Select(AppRow)]), Ui.Wrapped("No sign-in. The volume is the app’s own in Windows’ volume mixer.", 11)),
            Ui.Column(6, Ui.Card("On Another Computer", AccountRow(), Online.Spotify.IsSignedIn ? ComputerRow() : null, DeveloperApp()),
                Ui.Wrapped("Through Spotify Connect: Spotify must be open on that computer, signed in to the same account. Needs Spotify Premium. Apple Music can’t be controlled on another computer.", 11)));
        return SettingsPanel.Frame("Music", null, body);
    }

    private static Grid Row(string icon, string title, string status, IBrush color, Control end)
    {
        var tile = new Border { Width = 28, Height = 28, CornerRadius = new(7), Background = Ui.Fill, Child = Ui.Icon(icon, 15, Ui.Secondary) };
        return Ui.Split(Ui.Row(12, tile, Ui.Column(2, Ui.Text(title), Ui.Text(status, 12, 400, color))), end);
    }

    private Control AppRow(MusicApp app)
    {
        var setup = MusicSetup.Of(Online.Music(app));
        return Row(Icons.Music, app.Title(), setup.Text, setup.IsReady ? Ui.Green : Ui.Secondary, setup.Button is null ? new Panel() : Ui.Plain(setup.Button, setup.Act!));
    }

    private Control AccountRow()
    {
        bool signedIn = Online.Spotify.IsSignedIn, registered = Online.SpotifyClientId.Length > 0;
        Control end = Online.IsSigningIn ? Waiting() : signedIn ? Ui.Plain("Sign Out", () =>
        {
            devices = [];
            Online.SignOutOfSpotify();
            Refresh();
        }) : Ui.Plain("Sign In…", () => Connect(Online.SignInToSpotify, LoadDevices), enabled: registered || id.Text?.Trim().Length > 0);
        var row = Row(Icons.Person, "Spotify account", signedIn ? "Signed in" : registered ? "Not signed in" : "Add a Client ID below first",
            signedIn ? Ui.Green : registered ? Ui.Secondary : Brushes.Orange, end);
        return Error is null ? row : Ui.Column(6, row, Ui.Wrapped(Error, 11, Brushes.Orange));
    }

    private Control ComputerRow()
    {
        var setup = MusicSetup.Of(Online.Music(MusicApp.SpotifyAccount));
        string chosen = Online.SpotifyDevice;
        var choices = new List<(string, string)> { ("", "Whichever is playing") };
        choices.AddRange(devices.Select(d => d.Name).Distinct(StringComparer.OrdinalIgnoreCase).Select(n => (n, n)));
        if (choices.All(c => c.Item1 != chosen)) choices.Add((chosen, $"{chosen} (not open now)"));
        var picker = Ui.Choice("Computer", choices, chosen, name =>
        {
            Online.SpotifyDevice = name;
            _ = Online.Music(MusicApp.SpotifyAccount).Refresh();
        });
        picker.MaxWidth = 240;
        return Row(Icons.Monitor, "Computer", setup.Text, setup.IsReady ? Ui.Green : Ui.Secondary, Ui.Row(4, picker, Ui.Glyph(Icons.Refresh, "Look for computers again", LoadDevices)));
    }

    private Control DeveloperApp()
    {
        bool registered = Online.SpotifyClientId.Length > 0;
        var face = Ui.Split(Ui.Row(8, Ui.Icon(showsApp ? Icons.ChevronDown : Icons.ChevronRight, 13, Ui.Secondary), Ui.Text("Spotify developer app")),
            Ui.Text(registered ? "Client ID added" : "Needed to sign in", 12, 400, Ui.Secondary));
        var head = Ui.Button(face, () =>
        {
            showsApp = !showsApp;
            Refresh();
        });
        (head.HorizontalAlignment, head.HorizontalContentAlignment, head.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(0, 4));
        AutomationProperties.SetName(head, "Spotify developer app");
        if (!showsApp) return head;
        var uri = new SelectableTextBlock { Text = Online.SpotifyRedirect, FontSize = 13, Foreground = Ui.Primary, VerticalAlignment = VerticalAlignment.Center };
        return Ui.Column(10, head, Ui.Setting("Client ID", id),
            Ui.Setting("Redirect URI", Ui.Row(8, uri, Link("Copy", () => _ = TopLevel.GetTopLevel(this)?.Clipboard?.SetTextAsync(Online.SpotifyRedirect)))),
            Ui.Wrapped("1. At developer.spotify.com, create an app and tick Web API.\n2. Add the Redirect URI above to the app.\n3. Under User Management, add the music account’s email.\n4. Paste the app’s Client ID above, then sign in.", 11),
            Ui.Row(12, Link("Open Spotify dashboard", () => Open("https://developer.spotify.com/dashboard")), GuideLink()));
    }
}
