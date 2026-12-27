using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>How a page is opened. A different one needs a new browser.</summary>
public sealed record PageKind(string Module, bool IsPrivate, string RenderMode);

/// <summary>A browser in a tile. Tests put a stand-in here.</summary>
public interface IWebPage : IDisposable
{
    Control View { get; }
    bool CanGoBack { get; }
    bool CanGoForward { get; }
    /// <summary>A page began to load, or finished: null when it did, and why when it didn't.</summary>
    event Action? Started;
    event Action<string?>? Finished;
    void Go(Uri url);
    void Back();
    void Forward();
    void Reload();
    /// <summary>Keeps the page alive while its tile is redrawn, until the result is disposed.</summary>
    IDisposable? Hold();
}

/// <summary>
/// The browsers behind Webpage tiles. Editing a tile draws it again, and a page that started over each time
/// would lose its place, so a browser is kept a moment for the tile that replaces its own.
/// </summary>
public sealed class WebPages
{
    public sealed class Open(IWebPage page)
    {
        public IWebPage Page { get; } = page;
        public Uri? Url { get; set; }
        public bool IsLoading { get; set; }
        public bool HasLoaded { get; set; }
        public string? Error { get; set; }
        public DateTime LoadedAt { get; set; }
        internal IDisposable? Held { get; set; }
        internal WebpageView? User { get; set; }
    }

    private readonly Dictionary<PageKind, Open> pages = [];
    /// <summary>Modules whose page takes the mouse while editing.</summary>
    public HashSet<string> Gestures { get; } = [];
    public Func<PageKind, IWebPage> Create { get; init; } = kind => new NativeWebPage(kind);

    internal Open Take(PageKind kind, WebpageView user)
    {
        if (!pages.TryGetValue(kind, out var open))
        {
            open = pages[kind] = new(Create(kind));
            var made = open;
            open.Page.Started += () => { (made.IsLoading, made.Error) = (true, null); made.User?.Update(); };
            open.Page.Finished += error =>
            {
                (made.IsLoading, made.Error, made.LoadedAt) = (false, error, DateTime.UtcNow);
                made.HasLoaded |= error is null;
                made.User?.Update();
            };
        }
        open.User?.LetGo();
        open.User = user;
        return open;
    }

    internal void Attached(Open open)
    {
        open.Held?.Dispose();
        open.Held = null;
    }

    internal void Leave(PageKind kind, Open open, WebpageView user)
    {
        if (open.User != user) return;
        open.User = null;
        open.Held ??= open.Page.Hold();
        DispatcherTimer.RunOnce(() => { if (open.User is null) Close(kind, open); }, TimeSpan.FromSeconds(2));
    }

    private void Close(PageKind kind, Open open)
    {
        if (!pages.TryGetValue(kind, out var known) || known != open) return;
        pages.Remove(kind);
        open.Held?.Dispose();
        open.Page.Dispose();
    }

    public int Count => pages.Count;

    public void Clear()
    {
        Gestures.Clear();
        foreach (var (kind, open) in pages.Where(p => p.Value.User is null).ToList()) Close(kind, open);
    }

    // Saved sign-ins

    private static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Relay", "WebPages");
    /// <summary>Each tile signs in for itself, as on the Mac, so two tiles can use two accounts.</summary>
    public static string SessionFolder(string module) => Path.Combine(Folder, string.Concat(module.Where(char.IsAsciiLetterOrDigit)));

    /// <summary>Signs a tile out of everything. False when the browser still has the files open.</summary>
    public async Task<bool> ClearSession(string module)
    {
        foreach (var (kind, open) in pages.Where(p => p.Key.Module == module).ToList())
        {
            open.User?.LetGo();
            open.User = null;
            Close(kind, open);
        }
        // The browser takes a moment to let go of its files.
        for (int i = 0; i < 20; i++)
        {
            try
            {
                if (Directory.Exists(SessionFolder(module))) Directory.Delete(SessionFolder(module), true);
                return true;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { await Task.Delay(250); }
        }
        return false;
    }

    public static Uri? Address(string? typed)
    {
        string text = (typed ?? "").Trim();
        if (text.Length == 0) return null;
        if (!text.Contains("://")) text = "https://" + text;
        return Uri.TryCreate(text, UriKind.Absolute, out var url) && url.Host.Length > 0 && (url.Scheme == Uri.UriSchemeHttps || url.Scheme == Uri.UriSchemeHttp) ? url : null;
    }

    /// <summary>
    /// The browser's own work can run a moment after it closed, and then fails where nothing catches it. That
    /// must never take Relay down with it.
    /// </summary>
    public static bool IsFromBrowser(Exception e) => e is COMException && e.StackTrace?.Contains("WebView2") == true;

    public static void OpenInBrowser(Uri url)
    {
        if (url.Scheme != Uri.UriSchemeHttps && url.Scheme != Uri.UriSchemeHttp) return;
        try { Process.Start(new ProcessStartInfo(url.AbsoluteUri) { UseShellExecute = true })?.Dispose(); }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
    }
}

/// <summary>Microsoft Edge's engine, which comes with Windows.</summary>
internal sealed class NativeWebPage : IWebPage
{
    private const string Phone = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1";
    private readonly NativeWebView view = new();

    public event Action? Started;
    public event Action<string?>? Finished;
    public Control View => view;
    public bool CanGoBack => view.CanGoBack;
    public bool CanGoForward => view.CanGoForward;

    public NativeWebPage(PageKind kind)
    {
        view.EnvironmentRequested += (_, e) =>
        {
            if (e is not WindowsWebView2EnvironmentRequestedEventArgs windows) return;
            windows.UserDataFolder = WebPages.SessionFolder(kind.Module);
            windows.IsInPrivateModeEnabled = kind.IsPrivate;
            // Drawn with the rest of the window, so the page scales with the canvas and panels go over it.
            windows.ExperimentalOffscreen = true;
        };
        if (kind.RenderMode == "mobile") view.UserAgent = Phone;
        view.NavigationStarted += (_, _) => Started?.Invoke();
        view.NavigationCompleted += (_, e) => Finished?.Invoke(e.IsSuccess ? null : "The page didn't answer.");
        view.ProcessTerminated += (_, _) => Finished?.Invoke("The page stopped working.");
        view.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            if (e.Request is { } url) WebPages.OpenInBrowser(url);
        };
    }

    public void Go(Uri url) => view.Navigate(url);
    public void Back() => view.GoBack();
    public void Forward() => view.GoForward();
    public void Reload() => view.Refresh();
    public IDisposable? Hold() => view.BeginReparenting(false);
    public void Dispose() => (view.Parent as Panel)?.Children.Remove(view);
}

/// <summary>One webpage, with a small toolbar while editing.</summary>
public sealed class WebpageView : DockPanel
{
    private readonly ModuleContext context;
    private readonly PageKind kind;
    private ModuleModel module;
    private Uri? url;
    private double every;
    private Control? bar;
    private readonly Panel holder = new();
    private readonly Border loading, failed;
    private readonly TextBlock reason;
    private Button? back, forward;
    private Control? gesture;
    private WebPages.Open? open;

    public WebpageView(ModuleModel module, ModuleContext context)
    {
        (this.module, this.context) = (module, context);
        var s = module.Settings;
        url = WebPages.Address(s.Str("urlString"));
        kind = KindOf(module);
        reason = OnBlack.Text("", 11.5);
        (reason.TextWrapping, reason.MaxLines, reason.TextTrimming) = (TextWrapping.Wrap, 2, TextTrimming.CharacterEllipsis);
        loading = new Border
        {
            Child = OnBlack.Text("Loading…", 11, 500), Padding = new(8, 4), Margin = new(8), CornerRadius = new(99), Background = OnBlack.Solid, IsVisible = false, IsHitTestVisible = false,
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
        };
        var retry = OnBlack.Plain("Retry", Reload);
        failed = new Border
        {
            Child = OnBlack.Split(OnBlack.Row(8, OnBlack.Icon(Icons.Warning, 13, Brushes.Orange), reason), retry), Padding = new(10, 6), Margin = new(8), CornerRadius = new(8), Background = OnBlack.Solid,
            IsVisible = false, VerticalAlignment = VerticalAlignment.Bottom,
        };

        string? typed = s.Str("urlString")?.Trim();
        Children.Add(url is null ? string.IsNullOrEmpty(typed) ? ModuleViews.Unavailable("No webpage URL", "Open module settings and add a URL.")
            : ModuleViews.Unavailable("Invalid URL", "Use an http or https webpage address.") : new Panel { Children = { holder, loading, failed } });
        Settle();
    }

    private static PageKind KindOf(ModuleModel module) =>
        new(module.Id, module.Settings.Str("sessionMode") == "privateSession", module.Settings.Str("renderMode") ?? "automatic");

    /// <summary>Takes changed settings, or Live Mode turning on or off, with the page left open. False when it needs another browser.</summary>
    internal bool Show(ModuleModel changed)
    {
        if (url is null || KindOf(changed) != kind || WebPages.Address(changed.Settings.Str("urlString")) is not { } address) return false;
        (module, url) = (changed, address);
        Settle();
        Load();
        Update();
        return true;
    }

    /// <summary>Everything that can change while the page stays open.</summary>
    private void Settle()
    {
        every = module.Settings.Num("refreshIntervalSeconds") is > 0 and { } seconds ? Math.Clamp(seconds, 15, 3600) : 0;
        holder.IsHitTestVisible = TakesMouse;
        AutomationProperties.SetName(holder, url is null ? "Webpage" : $"Webpage {url.Host}");
        if (bar is not null) Children.Remove(bar);
        (bar, back, forward) = (null, null, null);
        if (!context.IsLive)
        {
            back = Tool(Icons.ChevronLeft, "Back", () => open?.Page.Back());
            forward = Tool(Icons.ChevronRight, "Forward", () => open?.Page.Forward());
            var browser = Tool(Icons.ExternalLink, "Open in Browser", () => { if (url is not null) WebPages.OpenInBrowser(url); });
            browser.IsEnabled = url is not null;
            var holdGesture = new ContentControl();
            gesture = holdGesture;
            ShowGesture();
            bar = new Border
            {
                Child = OnBlack.Split(OnBlack.Row(4, back, forward, Tool(Icons.Refresh, "Reload", Reload), holdGesture), browser), Padding = new(8, 5), Background = OnBlack.White(0.06),
            };
            SetDock(bar, Dock.Top);
            bar.SizeChanged += (_, e) => browser.IsVisible = e.NewSize.Width >= 170;
            Children.Insert(0, bar);
        }
    }

    private static Button Tool(string icon, string tip, Action action) => OnBlack.Glyph(icon, tip, action, OnBlack.Primary, 15);

    private bool TakesMouse => context.IsLive ? module.Settings.Bool("allowInteractionInLiveMode") ?? false : context.Web.Gestures.Contains(module.Id);

    private void ShowGesture()
    {
        bool on = context.Web.Gestures.Contains(module.Id);
        var button = OnBlack.Button(OnBlack.Icon(Icons.Hand, 15, on ? OnBlack.Red : OnBlack.Primary), () =>
        {
            if (!context.Web.Gestures.Remove(module.Id)) context.Web.Gestures.Add(module.Id);
            ShowGesture();
            holder.IsHitTestVisible = TakesMouse;
        }, on ? "Disable webpage gesture mode" : "Enable webpage gesture mode so clicks and scrolling go to the webpage", 7, on ? new SolidColorBrush(Color.FromArgb(0x29, 0xFF, 0x45, 0x3A)) : null);
        button.Padding = new(6);
        AutomationProperties.SetName(button, "Webpage Gesture Mode");
        ((ContentControl)gesture!).Content = button;
    }

    private void Reload()
    {
        if (open is null || url is null) return;
        // A page that never loaded has nothing to reload.
        if (open.HasLoaded) open.Page.Reload();
        else open.Page.Go(url);
    }

    private void Load()
    {
        if (open is null || url is null || open.Url == url) return;
        (open.Url, open.HasLoaded) = (url, false);
        open.Page.Go(url);
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        if (url is null) return;
        open = context.Web.Take(kind, this);
        if (open.Page.View.Parent is Panel old && old != holder) old.Children.Remove(open.Page.View);
        if (!holder.Children.Contains(open.Page.View)) holder.Children.Add(open.Page.View);
        context.Web.Attached(open);
        Load();
        context.Tick += Tick;
        Update();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        context.Tick -= Tick;
        if (open is not null) context.Web.Leave(kind, open, this);
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>Another view of the same tile is taking the page over.</summary>
    internal void LetGo()
    {
        if (open is not null) holder.Children.Remove(open.Page.View);
        open = null;
    }

    private void Tick()
    {
        if (every <= 0 || open is not { IsLoading: false } || DateTime.UtcNow - open.LoadedAt < TimeSpan.FromSeconds(every)) return;
        open.LoadedAt = DateTime.UtcNow;
        Reload();
    }

    internal void Update()
    {
        if (open is null) return;
        // In Live Mode only the first load says so, so a refresh never flickers on screen.
        loading.IsVisible = open.IsLoading && (!context.IsLive || !open.HasLoaded);
        failed.IsVisible = open.Error is not null;
        reason.Text = $"Couldn't load page: {open.Error}";
        if (back is not null) back.IsEnabled = open.Page.CanGoBack;
        if (forward is not null) forward.IsEnabled = open.Page.CanGoForward;
    }
}
