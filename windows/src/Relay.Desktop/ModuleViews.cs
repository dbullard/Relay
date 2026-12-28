using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.SharedValues;

namespace Relay.Desktop;

/// <summary>What modules share while a dashboard is open: the clock, running timers and loaded images.</summary>
public sealed class ModuleContext
{
    private readonly Dictionary<string, StopwatchState> watches = [];
    private readonly Dictionary<string, (DateTime Written, Bitmap? Image)> images = [];
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(100) };

    public event Action? Tick;
    public bool IsLive { get; set; }
    public Func<DateTime> Now { get; init; } = () => DateTime.Now;

    /// <summary>The app's Planning Center connection. The window sets it before anything is drawn.</summary>
    public PlanningCenter Planning { get; set; } = null!;

    /// <summary>The app's other connections. The window sets it before anything is drawn.</summary>
    public Gear Gear { get; set; } = null!;

    /// <summary>Battery levels in console channel names. The window sets it.</summary>
    public Batteries Batteries { get; set; } = null!;

    /// <summary>Spotify, Apple Music and YouTube. The window sets it before anything is drawn.</summary>
    public Online Online { get; set; } = null!;

    /// <summary>The open dashboard, for tiles that read its rosters.</summary>
    public Func<DashboardFile?> File { get; set; } = () => null;

    /// <summary>What this computer remembers, such as favorite pages.</summary>
    public AppSettings Settings { get; set; } = new();
    public PeoplePhotos People { get; set; } = new(new());
    public WebPages Web { get; init; } = new();
    public Documents Documents { get; init; } = new();

    /// <summary>The team chosen on each PCO Team Assignments tile, by module.</summary>
    public Dictionary<string, string> TeamTabs { get; } = [];

    /// <summary>Which inputs are hidden on each RTA, by module, once its legend was clicked.</summary>
    public Dictionary<string, HashSet<string>> HiddenInputs { get; } = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>The SPL Meters, which go on measuring in Live Mode while another tab is in view.</summary>
    public SplMeters Meters { get; }

    /// <summary>The Live Transcription tiles, which go on listening while another tab is in view.</summary>
    public Transcripts Transcripts { get; }

    /// <summary>What a wireless channel saved in a dashboard is called now, or null when its receiver isn't on this computer's list.</summary>
    public string? ChannelName(System.Text.Json.Nodes.JsonObject channel) => Gear.ChannelName(channel.Str("deviceID"), channel.Int("channelIndex") ?? 1);

    /// <summary>Opens Settings at the page with this name.</summary>
    public Action<string> OpenSettings { get; set; } = _ => { };

    /// <summary>Opens the Rosters window.</summary>
    public Action OpenRosters { get; set; } = () => { };

    /// <summary>Opens the gear of a PCO Team Assignments tile.</summary>
    public Action<ModuleModel> OpenGear { get; set; } = _ => { };

    /// <summary>Draws every tile again, for a change the dashboard itself doesn't show.</summary>
    public Action Redraw { get; set; } = () => { };

    /// <summary>Asks for a file: the title, what it is, and the names to offer, such as "*.pdf".</summary>
    public Func<string, string, string[], Task<string?>> ChooseFile { get; set; } = (_, _, _) => Task.FromResult<string?>(null);

    /// <summary>Asks where to save some text: the title, the name to offer, and the text.</summary>
    public Func<string, string, string, Task> SaveText { get; set; } = (_, _, _) => Task.CompletedTask;

    /// <summary>Shows something over the whole window. It gets what closes it again.</summary>
    public Action<Func<Action, Control>> ShowSheet { get; set; } = _ => { };

    /// <summary>Works with other computers. The app starts it; until then nothing goes over the network.</summary>
    public LinkService? Link { get; set; }
    public LinkStore LinkStore { get; init; } = new(null);

    /// <summary>Where shared timecode listens. Tests keep it inside this computer.</summary>
    public System.Net.IPAddress? ShareOn { get; init; }

    /// <summary>Pictures that came with another computer's tab, by their id.</summary>
    public Func<string?, string?> SharedPicture { get; set; } = _ => null;
    /// <summary>Where those are kept. The window sets it.</summary>
    public SharedFiles? SharedFiles { get; set; }
    /// <summary>Goes up when one arrives, so tiles waiting for it are drawn again.</summary>
    public int PicturesVersion { get; set; }

    /// <summary>The open dashboard's automations. The window sets it before anything is drawn.</summary>
    public Automations Automations { get; set; } = null!;
    /// <summary>Which of the linked computers runs them.</summary>
    public AutomationRunner Runner { get; set; } = null!;

    /// <summary>Shared Values, kept up to date. The window sets it before anything is drawn.</summary>
    public LiveValues Values { get; set; } = null!;

    /// <summary>Where Shared Values are kept. Null keeps them in memory, for tests.</summary>
    public string? ValuesPath { get; init; } = Path.Combine(AppSettings.Folder, "SharedValues.json");

    /// <summary>Opens the Variables window. With an action, the variable that's picked goes to it.</summary>
    public Action<Action<SharedValue>?> OpenVariables { get; set; } = _ => { };

    /// <summary>What joins those automations to gear and other apps. The window sets it before anything is drawn.</summary>
    public GearAutomation GearAutomation { get; set; } = null!;

    /// <summary>MIDI devices and where automations send. The window uses the real ones unless a test sets its own.</summary>
    public IMidiPorts? Midi { get; init; }
    /// <summary>Those and network MIDI. The window sets it before anything is drawn.</summary>
    public NetworkMidiPorts NetworkMidi { get; set; } = null!;
    /// <summary>Looks for network MIDI on other computers. Null for the real search; tests set their own.</summary>
    public Func<Relay.Core.IServiceBrowser>? FindNetworkMidi { get; init; }
    public Relay.Core.Automation.IAutomationOutput? Output { get; init; }

    /// <summary>Sends for a tile someone pressed. False when the destination isn't there. The window sets it before anything is drawn.</summary>
    public Func<byte[], int?, bool> SendMidi { get; set; } = (_, _) => false;

    /// <summary>Timecode from MIDI, from sound and from other computers, shared by every tile that reads the same one.</summary>
    public Timecodes Timecodes => timecodes ??= new(Automations.Midi, Gear, Link);
    private Timecodes? timecodes;

    /// <summary>Timecode this computer gives to linked ones, and sends over MIDI. The window sets them before anything is drawn.</summary>
    public TimecodeShare? TimecodeShare { get; set; }
    public TimecodeOut? TimecodeOut { get; set; }

    /// <summary>The DAWs that DAW Transport tiles are connected to.</summary>
    public DawTransports Daws { get; }

    /// <summary>Asks before a reset in Live Mode, where a stray click would lose the time.</summary>
    public Func<string, string, string, Task<bool>> Confirm { get; set; } = (_, _, _) => Task.FromResult(true);

    /// <summary>Tiles that were opened from their bar in Live Mode.</summary>
    public HashSet<string> OpenTiles { get; } = [];

    /// <summary>Puts live values into a tile's text.</summary>
    public void Fill(RichText text, TabModel? tab) => Automations?.Runtime.Sources.RenderTile(text, Automations.Session.Board, Now(), HostGroup(tab));

    /// <summary>The same for plain text.</summary>
    public string Fill(string text, TabModel? tab) => Automations is null ? text : Automations.Runtime.Sources.RenderTile(text, Automations.Session.Board, Now(), HostGroup(tab));

    private static string? HostGroup(TabModel? tab) => tab is null || SharedTab.IsOwner(tab.Json) ? null : SharedTab.Group(tab.Json);

    public ModuleContext()
    {
        Meters = new(this);
        Daws = new(this);
        Transcripts = new(this);
        timer.Tick += (_, _) => Tick?.Invoke();
        timer.Start();
    }

    public StopwatchState Watch(string moduleId, string mode)
    {
        string key = $"{moduleId}-{mode}";
        return watches.TryGetValue(key, out var watch) ? watch : watches[key] = new StopwatchState();
    }

    public void Clear()
    {
        watches.Clear();
        images.Clear();
        OpenTiles.Clear();
        TeamTabs.Clear();
        HiddenInputs.Clear();
        GearAutomation?.Clear();
        Meters.Clear();
        Daws.Clear();
        Transcripts.Clear();
        Web.Clear();
    }

    /// <summary>Starts the timers set to run when Live Mode begins, as the Mac app does.</summary>
    public void StartLive(DashboardFile file)
    {
        OpenTiles.Clear();
        foreach (var module in file.Tabs.SelectMany(t => t.Tiles).SelectMany(t => t.Modules).Where(m => m.Type == "time"))
        {
            var settings = TimeSettings.From(module);
            if (settings.Mode == "countdown" && settings.AutoStartCountdown || settings.Mode == "timer" && settings.AutoStartTimer)
                Watch(module.Id, settings.Mode).Start();
        }
    }

    public Bitmap? Image(string? path)
    {
        if (string.IsNullOrEmpty(path) || !System.IO.File.Exists(path)) return null;
        var written = System.IO.File.GetLastWriteTimeUtc(path);
        if (images.TryGetValue(path, out var known) && known.Written == written) return known.Image;
        Bitmap? image = null;
        try
        {
            using var stream = System.IO.File.OpenRead(path);
            image = new Bitmap(stream);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException) { }
        images[path] = (written, image);
        return image;
    }
}

public static class ModuleViews
{
    public static Control Create(ModuleModel module, TileModel tile, TabModel tab, ModuleContext context) => module.Type switch
    {
        "time" => new TimeView(module, tile, context),
        "text" => new TextNoteView(() => TextNote(module, tile, tab, context), RichText.Read(module.Settings["content"]).Text + module.Settings.Str("header"), tab, context),
        "person" => new PersonPhotoView(module, tile, tab, context) { Front = Person(PersonCard.From(module, tab), tile) },
        "image" => Picture(module, tab, context),
        "separator" => new SeparatorView(module, tile),
        "pcoRundown" => new RundownView(module, tile, tab, context),
        "pcoLive" => new LiveView(module, tab, context),
        "proPresenter" => new ProPresenterView(module, tile, context),
        "resolume" => new ResolumeView(module, tile, context),
        "pcoTeamAssignments" => new TeamAssignmentsView(module, tile, tab, context),
        "rosterTeamAssignments" => RosterViews.Team(module, tab, context),
        "rosterPicker" => RosterViews.Picker(module, tile, tab, context),
        "shureWireless" => new ShureView(module, tile, context),
        "shureOverview" => new OverviewView(module, tile, tab, context),
        "sennheiserWireless" => new SennheiserView(module, tile, context),
        "consoleMeters" => new ConsoleMetersView(module, context),
        "klangCue" => new KlangCueView(module, context),
        "dbReader" => new SplMeterView(module, tile, context),
        "rta" => new RtaView(module, context),
        "spectrograph" => new SpectrographView(module, tab, context),
        "timecode" => new TimecodeView(module, tile, context),
        "dawTransport" or "proToolsTransport" => new DawTransportView(module, tile, context),
        "musicPlayer" => new MusicPlayerView(module, context),
        "youtubeStreamMonitor" => new YouTubeView(module, context),
        "ndi" => new NdiView(module, context),
        "liveTranscription" => new TranscriptionView(module, tile, context),
        "webpage" => new WebpageView(module, context),
        "document" => new DocumentView(module, context),
        "button" => new ButtonView(module, tile, context),
        _ => Unavailable($"{module.Kind.Title} isn't on Windows yet", "It stays in the dashboard and still works in Relay for Mac."),
    };

    public static TextAlignment Alignment(Justify justify) => justify switch
    {
        Justify.Center => TextAlignment.Center,
        Justify.Trailing => TextAlignment.Right,
        _ => TextAlignment.Left,
    };

    public static HorizontalAlignment Horizontal(Justify justify) => justify switch
    {
        Justify.Center => HorizontalAlignment.Center,
        Justify.Trailing => HorizontalAlignment.Right,
        _ => HorizontalAlignment.Left,
    };

    public static VerticalAlignment Vertical(TileModel tile) => tile.Json.Str("textVerticalAlignment") switch
    {
        "center" => VerticalAlignment.Center,
        "bottom" => VerticalAlignment.Bottom,
        _ => VerticalAlignment.Top,
    };

    /// <summary>Says why a module has nothing to show, like UnavailableModuleView on the Mac.</summary>
    public static Control Unavailable(string title, string message)
    {
        var heading = OnBlack.Text(title, 14, 600, Brushes.White);
        var detail = OnBlack.Wrapped(message, 11.5, OnBlack.White(0.7));
        (heading.TextWrapping, heading.TextAlignment, detail.TextAlignment) = (TextWrapping.Wrap, TextAlignment.Center, TextAlignment.Center);
        var icon = OnBlack.Icon(Icons.Warning, 20, OnBlack.White(0.7));
        icon.HorizontalAlignment = HorizontalAlignment.Center;
        var column = OnBlack.Column(6, icon, heading, detail);
        (column.MaxWidth, column.HorizontalAlignment, column.VerticalAlignment) = (260, HorizontalAlignment.Center, VerticalAlignment.Center);
        return new Border
        {
            Padding = new(8),
            Child = new Viewbox { Child = column, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly },
        };
    }

    private static Control TextNote(ModuleModel module, TileModel tile, TabModel? tab, ModuleContext context)
    {
        var settings = module.Settings;
        var body = RichTexts.Block(settings, tile, text => context.Fill(text, tab));
        var justify = RichTexts.Paragraphs(settings, tile).Justify;
        var panel = new DockPanel { Margin = new(10, 6), LastChildFill = true };
        if (settings.Str("header")?.Trim() is { Length: > 0 } header)
        {
            var title = OnBlack.Text(TextStyle.Capitalize(context.Fill(header, tab), tile.TextCapitalization), 12, 600, Brushes.White);
            title.TextTrimming = TextTrimming.CharacterEllipsis;
            var chip = new Border
            {
                Child = title, Padding = new(8, 4), CornerRadius = new(6), Margin = new(0, 0, 0, 6),
                HorizontalAlignment = Horizontal(justify),
                Background = settings.Bool("showsHeaderBackground") ?? true ? new SolidColorBrush(Colors.Black, 0.35) : null,
            };
            DockPanel.SetDock(chip, Dock.Top);
            panel.Children.Add(chip);
        }
        panel.Children.Add(body);
        return panel;
    }

    private static Control Person(PersonCard person, TileModel tile)
    {
        double size = tile.TextFontSize ?? 24;
        var color = tile.TextColor;
        TextBlock Line(string text, double fontSize, int weight, double opacity)
        {
            var line = OnBlack.Text(TextStyle.Capitalize(text, tile.TextCapitalization), fontSize, weight, color.Faded(opacity).ToBrush());
            line.TextTrimming = TextTrimming.CharacterEllipsis;
            return line;
        }

        var names = OnBlack.Column(2, Line(person.Name.Length > 0 ? person.Name : "Person", size, tile.TextWeight(600), 1));
        if (person.Role.Length > 0) names.Children.Add(Line(person.Role, Math.Max(12, size * 0.65), 400, 0.85));
        if (!string.IsNullOrEmpty(person.Team)) names.Children.Add(Line(person.Team, Math.Max(11, size * 0.5), 400, 0.6));
        names.VerticalAlignment = VerticalAlignment.Center;

        var initials = OnBlack.Text(person.Initials, 15, 600, Brushes.White);
        initials.HorizontalAlignment = HorizontalAlignment.Center;
        var circle = new Border
        {
            Width = 40, Height = 40, CornerRadius = new(20), Background = new RelayColor(0.26, 0.26, 0.26).ToBrush(), Child = initials,
            VerticalAlignment = VerticalAlignment.Center,
        };
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 12 };
        row.Children.Add(circle);
        Grid.SetColumn(names, 1);
        row.Children.Add(names);
        if (person.ShowsBadge)
        {
            var badge = new Border
            {
                Child = OnBlack.Text("PCO", 10, 700, Brushes.White), Padding = new(7, 3), CornerRadius = new(9), Background = OnBlack.White(0.15),
                VerticalAlignment = VerticalAlignment.Top,
            };
            Grid.SetColumn(badge, 2);
            row.Children.Add(badge);
        }
        row.VerticalAlignment = person.HeaderAtBottom ? VerticalAlignment.Bottom : VerticalAlignment.Top;
        return new Border { Padding = new(16), Child = row };
    }

    private static Control Picture(ModuleModel module, TabModel tab, ModuleContext context)
    {
        var settings = module.Settings;
        string? path = settings.Str("cachedFilePath");
        string? shared = settings.Str("relayFileHash");
        if ((context.Image(path) ?? context.Image(context.SharedPicture(shared))) is { } image)
            return new Border
            {
                Background = RelayColor.From(settings.Obj("backgroundColor"))?.ToBrush(),
                Child = new Image { Source = image, Stretch = settings.Str("contentMode") == "fill" ? Stretch.UniformToFill : Stretch.Uniform },
            };
        if (!string.IsNullOrEmpty(shared) && tab.SyncGroup is not null)
            return Unavailable("Waiting for the other computer…", "The picture appears when that computer is on and Relay is open there.");
        return string.IsNullOrEmpty(path)
            ? Unavailable("No image selected", "Choose an image in the tile's settings.")
            : Unavailable("Image isn't on this computer", "The dashboard points to a picture on the computer it was made on. Choose it again here to see it.");
    }
}

/// <summary>A clock, countdown or timer.</summary>
public sealed class TimeView : Decorator
{
    private readonly ModuleContext context;
    private readonly TimeSettings settings;
    private readonly StopwatchState watch;
    private readonly IBrush color;
    private readonly TextBlock time, date, over;
    private readonly Button? start;
    private bool? shownRunning;

    public TimeView(ModuleModel module, TileModel tile, ModuleContext context)
    {
        this.context = context;
        settings = TimeSettings.From(module);
        watch = context.Watch(module.Id, settings.Mode);
        color = tile.TextColor.ToBrush();
        double size = tile.TextFontSize ?? 24;
        int weight = tile.TextWeight(600);
        var align = ModuleViews.Horizontal(tile.TextJustification);
        TextBlock Line(double fontSize, int w, double opacity) => new()
        {
            FontSize = fontSize, FontWeight = (FontWeight)w, Foreground = tile.TextColor.Faded(opacity).ToBrush(), HorizontalAlignment = align,
            FontFeatures = FontFeatureCollection.Parse("tnum"),
        };
        time = Line(size * 1.3, weight, 1);
        date = Line(size * 0.7, 400, 0.7);
        over = Line(size * 0.7, 700, 1);
        (over.Text, over.Foreground) = ("OVER", OnBlack.Red);

        var stack = OnBlack.Column(4);
        if (settings.Mode == "clock")
        {
            stack.Children.Add(time);
            if (settings.ShowsDate) stack.Children.Add(date);
        }
        else
        {
            if (settings.ShowsHeader)
            {
                var header = Line(size * 0.85, 600, 1);
                header.Text = settings.Mode == "countdown" ? "Countdown" : "Timer";
                stack.Children.Add(header);
            }
            stack.Children.Add(time);
            stack.Children.Add(over);
            start = OnBlack.Plain("Start", Toggle);
            var buttons = OnBlack.Row(8, start, OnBlack.Plain("Reset", Reset));
            buttons.HorizontalAlignment = align;
            stack.Children.Add(buttons);
        }
        bool fills = settings.Mode == "clock" && settings.FillsTile;
        Child = new Viewbox
        {
            Child = stack, Margin = new(fills ? 6 : 4), Stretch = Stretch.Uniform,
            StretchDirection = fills ? StretchDirection.Both : StretchDirection.DownOnly,
            HorizontalAlignment = align, VerticalAlignment = fills ? VerticalAlignment.Center : ModuleViews.Vertical(tile),
        };
        Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        context.Tick += Refresh;
        Refresh();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        context.Tick -= Refresh;
        base.OnDetachedFromVisualTree(e);
    }

    private void Toggle()
    {
        if (watch.IsRunning) watch.Pause();
        else watch.Start();
        Refresh();
    }

    private async void Reset()
    {
        string what = settings.Mode == "countdown" ? "countdown" : "timer";
        if (context.IsLive && !await context.Confirm($"Reset the {what}?", "You're in Live Mode.", "Reset")) return;
        watch.Reset();
        Refresh();
    }

    private void Refresh()
    {
        switch (settings.Mode)
        {
            case "countdown":
                int past = watch.Overrun(settings.CountdownSeconds);
                bool isOver = past > 0 && settings.CountdownSeconds > 0;
                time.Text = isOver ? "+" + TimeSettings.Format(past) : TimeSettings.Format(watch.Remaining(settings.CountdownSeconds));
                time.Foreground = isOver ? OnBlack.Red : color;
                over.IsVisible = isOver;
                break;
            case "timer":
                int elapsed = watch.ElapsedSeconds;
                time.Text = TimeSettings.Format(elapsed);
                time.Foreground = settings.AlertSeconds is { } limit && elapsed >= limit ? settings.AlertColor.ToBrush() : color;
                over.IsVisible = false;
                break;
            default:
                var now = context.Now();
                time.Text = SwiftDateFormat.Format(now, settings.TimeFormat);
                date.Text = SwiftDateFormat.Format(now, settings.DateFormat);
                break;
        }
        if (start is not null && shownRunning != watch.IsRunning)
        {
            shownRunning = watch.IsRunning;
            ((TextBlock)start.Content!).Text = watch.IsRunning ? "Pause" : "Start";
        }
    }
}

/// <summary>A line between modules: across a vertical tile, or down a horizontal one.</summary>
public sealed class SeparatorView(ModuleModel module, TileModel tile) : Control
{
    private readonly double thickness = Math.Clamp(module.Settings.Num("thickness") ?? 2, 0.5, 40);
    private readonly string style = module.Settings.Str("style") ?? "solid";
    private readonly IBrush brush = (RelayColor.From(module.Settings.Obj("color")) ?? RelayColor.White.Faded(0.85)).ToBrush();
    private readonly bool vertical = tile.IsHorizontal;

    public override void Render(DrawingContext context)
    {
        var dash = style switch
        {
            "dashed" => new DashStyle([4, 3], 0),
            "dotted" => new DashStyle([0.01, 2], 0),
            _ => null,
        };
        var pen = new Pen(brush, thickness, dash, style == "dotted" ? PenLineCap.Round : PenLineCap.Flat);
        var middle = new Point(Bounds.Width / 2, Bounds.Height / 2);
        if (vertical) context.DrawLine(pen, new(middle.X, 0), new(middle.X, Bounds.Height));
        else context.DrawLine(pen, new(0, middle.Y), new(Bounds.Width, middle.Y));
    }
}

/// <summary>A Text tile, drawn again when a value in it changes.</summary>
public sealed class TextNoteView : Decorator
{
    private readonly Func<Control> draw;
    private readonly string text;
    private readonly TabModel? tab;
    private readonly ModuleContext context;
    private string shown = "";

    public TextNoteView(Func<Control> draw, string text, TabModel? tab, ModuleContext context)
    {
        (this.draw, this.text, this.tab, this.context) = (draw, text, tab, context);
        shown = context.Fill(text, tab);
        Child = draw();
    }

    private void Refresh()
    {
        string now = context.Fill(text, tab);
        if (now == shown) return;
        shown = now;
        Child = draw();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        if (text.Contains('#') || text.Contains('{')) context.Tick += Refresh;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        context.Tick -= Refresh;
        base.OnDetachedFromVisualTree(e);
    }
}
