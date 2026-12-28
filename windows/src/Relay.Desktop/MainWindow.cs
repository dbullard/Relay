using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform;
using Avalonia.Platform.Storage;
using Avalonia.Styling;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Automation;
using KeyModifiers = Avalonia.Input.KeyModifiers;

namespace Relay.Desktop;

public sealed class MainWindow : Window, IAutomationHost
{
    private readonly AppSettings settings;
    private readonly DashboardCanvas canvas;
    private readonly AutomationView automation;
    private readonly AutomationControls automationControls;
    private readonly Toolbar toolbar;
    private readonly Sidebar sidebar;
    private readonly HealthWatch health;
    private readonly Inspector inspector;
    /// <summary>Questions about other computers get their own layer: they can come up over any panel, which has to stay open.</summary>
    private readonly ModalHost modal = new(), dialogs = new();
    private readonly SharingUi sharing;
    private readonly SharedTabPainter painter;
    private string badges = "";
    private readonly Border zoomBar, banner, revealHandle;
    private readonly LearnOffer offer = new();
    private readonly Spotlight spotlight = new();
    private Button? addButton;
    private readonly StackPanel corner = Ui.Column(10);
    private readonly TextBlock zoomLabel = Ui.Text("100%", 12, 500, Ui.Secondary);
    private readonly DispatcherTimer bannerTimer = new() { Interval = TimeSpan.FromSeconds(2.5) }, hideTimer = new() { Interval = TimeSpan.FromSeconds(1.5) };
    private readonly List<Command> commands;
    private WindowState stateBeforeLive;
    private readonly HashSet<Key> heldKeys = [];
    private readonly IMidiPorts midi;
    private bool addMenuOpen, closing, busy, fitPending, offerIsForAutomation;

    public DashboardSession Session { get; } = new();
    internal IReadOnlyList<Command> Commands => commands;
    public ModuleContext Modules { get; }
    public bool IsHomeShown { get; private set; }

    public MainWindow(AppSettings settings, ModuleContext? modules = null)
    {
        this.settings = settings;
        Modules = modules ?? new ModuleContext();
        Modules.Planning ??= new PlanningCenter(settings, ProtectedTokenStore.Default());
        Modules.Gear ??= Gear.Default();
        Modules.Online ??= new Online(Modules.Gear.Connections);
        midi = Modules.NetworkMidi = new(Modules.Midi ?? new WindowsMidiPorts(), Modules.NetworkMidiSession ?? new(Modules.LinkStore.DeviceName), settings);
        var output = Modules.Output ?? new AutomationOutput(midi);
        Modules.Automations = new Automations(Session, Modules.Planning, settings, this, midi, output, Modules.Gear, values: new(Modules.ValuesPath));
        Modules.Automations.HearWords(Modules.Transcripts);
        Modules.Values = new LiveValues(Modules, Session, Modules.Automations.Runtime.Sources.Values);
        Modules.OpenVariables = OpenVariables;
        Modules.GearAutomation = new GearAutomation(Modules);
        Modules.SendMidi = output.SendMidi;
        Modules.Gear.ShowAlerts = ShowAlerts;
        Modules.OpenSettings = OpenSettings;
        Modules.OpenRosters = OpenRosters;
        Modules.OpenGear = OpenGear;
        Modules.File = () => Session.File;
        (Modules.Settings, Modules.People) = (settings, new(settings));
        Modules.ChooseFile = ChooseFile;
        Modules.SaveText = SaveText;
        Modules.ShowSheet = sheet => modal.Show(sheet(modal.Close), modal.Close);
        Modules.Link ??= new LinkService(Modules.LinkStore, new Bonjour(), typeof(MainWindow).Assembly.GetName().Version?.ToString(3) ?? "0");
        health = new(Modules, () => Session.IsOpen);
        var values = Modules.Values.Store;
        Modules.Link.Variables.Here = () => values.Values.Select(v => v.ForOthers());
        Modules.Link.Variables.Changed += values.LinkedChanged;
        values.Linked = name => Modules.Link.Variables.Find(name) is { } there ? Relay.Core.SharedValues.SharedValue.From(there) : null;
        values.AllLinked = () => Modules.Link.Variables.Entries.Select(Relay.Core.SharedValues.SharedValue.From);
        Modules.TimecodeShare = new(settings, Modules.Timecodes, Modules.Link, Modules.Gear.Network.Clock, Modules.ShareOn);
        Modules.TimecodeOut = new(settings, Modules.Timecodes, output.SendMidi, Modules.Gear.Network.Clock);
        var files = new SharedFiles(Path.Combine(LinkStore.DefaultFolder, "SharedFiles"));
        (Modules.SharedPicture, Modules.SharedFiles, Modules.Link.PersonPhoto) = (files.Copy, files, Modules.People.Named);
        sharing = new SharingUi(Session, new TabSharing(Session, Modules.Link, files, Modules.LinkStore.ViewOnlyTabs, Modules.LinkStore.Save), Modules.Link, dialogs, () => OpenSettings("Linked Computers"));
        Modules.Runner = new AutomationRunner(Session, Modules.Link, Modules.Automations.Runtime);
        Modules.Automations.Runtime.Notices = Modules.Link.Notify;
        Modules.Link.NoticeCame += (notice, from) => ((IAutomationHost)this).Notify(notice.Title.Length > 0 || notice.Message.Length > 0 ? notice.Title : from, notice.Message, notice.Seconds);
        Modules.Batteries = new(Modules.Gear, Session, Modules.Automations.Runtime, () => Modules.Link.DeviceId, (title, message) => Say(title, message, 6));
        Modules.Link.Batteries = Modules.Batteries.Names;
        Modules.Batteries.Names.Start();
        Modules.Automations.Buttons.PressElsewhere = Modules.Runner.PressOnHost;
        painter = new SharedTabPainter(Session, Modules);
        sharing.Sharing.Draw = painter.Draw;
        Modules.Confirm = async (title, message, confirm) => await modal.Ask(title, message, [confirm]) == 0;
        (Width, Height, MinWidth, MinHeight, Background, WindowStartupLocation) = (1440, 860, 900, 560, Brushes.Black, WindowStartupLocation.CenterScreen);
        Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://Relay/Assets/relay.ico")));

        commands = BuildCommands();
        canvas = new DashboardCanvas(Session, Modules, settings) { Covered = new(16, 84, 16, 16), Working = sharing.Working };
        Modules.Redraw = canvas.RedrawAll;
        Modules.People.Loaded = () => Modules.Redraw();
        files.Arrived += () => { Modules.PicturesVersion++; canvas.Refresh(); };
        sharing.Changed += SharingChanged;
        automation = new AutomationView(Modules.Automations, Modules, settings, AddNode) { IsVisible = false, Covered = canvas.Covered };
        automationControls = new AutomationControls(Modules.Automations, Modules.Runner, (title, message, choices) => modal.Ask(title, message, choices, cancel: false));
        inspector = new Inspector(Session, () => ShowInspector(false), PickModule, ChooseImage, Modules, () => OpenTabSettings(true))
        {
            IsVisible = false, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 14, 14, 14),
        };
        sidebar = new Sidebar(Session, () => ShowSidebar(false), TileMenu, EditGroup, health.Center)
        {
            IsVisible = false, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(14, 82, 0, 14),
        };
        toolbar = new Toolbar(Session, commands,
            new(() => ShowSidebar(!sidebar.IsVisible), () => ShowInspector(!inspector.IsVisible), Session.AddTab, ToggleLive, RenameTab, DeleteTab, CanvasSize, () => OpenTabSettings(false), sharing, Modules.Runner, ShowAutomation, health.Center),
            () => new(sidebar!.IsVisible, inspector.IsVisible, automation.IsVisible), Modules.Automations)
        {
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top, Margin = new(14, 12), MaxWidth = 1100,
        };
        zoomBar = Ui.Glass(ZoomButtons(), 12);
        (zoomBar.HorizontalAlignment, zoomBar.VerticalAlignment, zoomBar.Margin) = (HorizontalAlignment.Center, VerticalAlignment.Bottom, new(0, 0, 0, 14));
        (corner.HorizontalAlignment, corner.VerticalAlignment, corner.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Bottom, new(36));
        banner = Ui.Glass(new Panel(), 12);
        (banner.IsVisible, banner.IsHitTestVisible, banner.Padding, banner.HorizontalAlignment, banner.VerticalAlignment, banner.Margin) =
            (false, false, new(14, 8), HorizontalAlignment.Center, VerticalAlignment.Bottom, new(0, 0, 0, 70));
        var pill = new Border { Width = 44, Height = 6, CornerRadius = new(3), Background = Ui.White(0.6), VerticalAlignment = VerticalAlignment.Top, Margin = new(0, 8) };
        revealHandle = Ui.Label(new Border
        {
            Width = 60, Height = 44, Background = Brushes.Transparent, Child = pill, HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Top, Opacity = 0.5,
        }, "Show toolbar");
        revealHandle.PointerEntered += (_, _) => RevealToolbar();
        revealHandle.PointerPressed += (_, _) => RevealToolbar();

        Content = new Panel { Children = { painter.Host, new ThemeVariantScope { RequestedThemeVariant = ThemeVariant.Dark, Child = new Panel { Children = { canvas, automation } } }, automationControls, zoomBar, corner, sidebar, offer, sharing.Mirror, toolbar, revealHandle, inspector, banner, sharing.Notices, spotlight, modal, dialogs } };

        canvas.OpenInspector += () => ShowInspector(true);
        canvas.TileMenuRequested += () => TileMenu(canvas);
        canvas.CanvasMenuRequested += CanvasMenu;
        canvas.ViewportChanged += ShowZoom;
        automation.ViewportChanged += ShowZoom;
        canvas.SizeChanged += (_, _) => { if (fitPending) { fitPending = false; canvas.Fit(); } };
        Session.Changed += _ => UpdateChrome();
        Modules.Automations.Runtime.HeldChanged += toolbar.Refresh;
        Modules.Runner.Changed += toolbar.Refresh;
        AutomationSandbox.Shared.Switched += OnSandbox;
        toolbar.PointerExited += (_, _) => { if (HidesToolbar) hideTimer.Start(); };
        toolbar.PointerEntered += (_, _) => hideTimer.Stop();
        // Above Automations Held, the sandbox and its log, never over their buttons.
        automationControls.SizeChanged += (_, e) => (banner.Margin, sharing.Notices.Margin) = (new(0, 0, 0, 70 + e.NewSize.Height), new(0, 0, 0, 120 + e.NewSize.Height));
        bannerTimer.Tick += (_, _) => { bannerTimer.Stop(); banner.IsVisible = false; };
        hideTimer.Tick += (_, _) => { hideTimer.Stop(); toolbar.IsVisible = !HidesToolbar; UpdateHandle(); };
        AddHandler(KeyDownEvent, OnShortcut, RoutingStrategies.Tunnel);
        AddHandler(KeyUpEvent, (_, e) => heldKeys.Remove(e.Key), RoutingStrategies.Tunnel, true);
        Deactivated += (_, _) => heldKeys.Clear();
        DragDrop.SetAllowDrop(this, true);
        AddHandler(DragDrop.DropEvent, (_, e) =>
        {
            if (e.DataTransfer.TryGetFiles()?.FirstOrDefault()?.TryGetLocalPath() is { } path) OpenFile(path);
        });
        UpdateChrome();
        Modules.Planning.Attach(Session);
        if (Modules.Gear.SplLogging.WasLogging) Modules.Gear.SplLogging.Start();
        ShowHome();
    }

    // Commands

    private List<Command> BuildCommands()
    {
        static KeyGesture Key_(Key key, KeyModifiers extra = 0) => new(key, KeyModifiers.Control | extra);
        const KeyModifiers shift = KeyModifiers.Shift, alt = KeyModifiers.Alt;
        bool Open() => Session.IsOpen;
        bool Editing() => Session.IsOpen && !Session.IsLive;
        bool Tile() => Session.CanEdit && Session.SelectedTile is not null;
        bool Edit_() => Session.CanEdit;
        bool One() => Tile() && Session.SelectedTileIds.Count == 1;
        bool Several() => Session.CanArrange;
        // "Delete Tile" for one, "Delete 3 Tiles" for several.
        Func<string> Counted(string one, string several) => () => Session.SelectedTileIds.Count > 1 ? string.Format(several, Session.SelectedTileIds.Count) : one;
        Command Arrange(string title, Action run, Func<bool> enabled, string? under = null, string? menuTitle = null, bool starts = false) =>
            new(title, Icons.Grid, run, null, enabled) { Submenu = under is null ? "Arrange" : $"Arrange/{under}", MenuTitle = menuTitle, StartsGroup = starts };
        Command Align(string edge, TileAlignment to, bool starts = false) => Arrange($"Align {edge}", () => Session.AlignTiles(to), Several, "Align", edge, starts);
        Command Match(string size, MatchDimension dimension) => Arrange($"Match {size}", () => Session.MatchTileSize(dimension), Several, "Match Size", size);
        return
        [
            new("Command Palette…", Icons.Search, () => modal.ShowPalette(commands), Key_(Key.K)),
            new("Home", Icons.Home, ShowHome, Key_(Key.D0, shift), () => !Session.IsLive),
            new("New Dashboard", Icons.NewFile, NewFromSizes, Key_(Key.N), () => !Session.IsLive) { StartsGroup = true },
            new("New from Setup Wizard…", Icons.Sparkles, ShowSetup, null, () => !Session.IsLive),
            new("Open…", Icons.Folder, OpenDialog, Key_(Key.O), () => !Session.IsLive),
            new("Save", Icons.Save, () => _ = Save(), Key_(Key.S), Open) { StartsGroup = true },
            new("Save As…", Icons.Save, () => _ = SaveAs(), Key_(Key.S, shift), Open),
            new("Undo", Icons.Undo, Session.Undo, Key_(Key.Z), () => Editing() && Session.UndoName is not null, InMenu: false),
            new("Redo", Icons.Redo, Session.Redo, Key_(Key.Y), () => Editing() && Session.RedoName is not null, InMenu: false),
            new("Add Tile", Icons.Plus, AddTile, Key_(Key.N, shift), Edit_) { StartsGroup = true },
            new("Duplicate Tile", Icons.Copy, Session.DuplicateSelectedTiles, Key_(Key.D), () => Session.CanDuplicate) { Label = Counted("Duplicate Tile", "Duplicate {0} Tiles") },
            new("Select All", Icons.Check, Session.SelectAllTiles, Key_(Key.A), () => Editing() && Session.Tab!.Tiles.Any(t => !t.IsHidden), InMenu: false),
            new("Rename Tile…", Icons.Pencil, RenameTile, null, One, InMenu: false),
            new("Copy Style", Icons.Brush, Session.CopyStyle, Key_(Key.C, alt), One),
            new("Paste Style", Icons.Brush, Session.PasteStyle, Key_(Key.V, alt), () => Tile() && Session.HasCopiedStyle) { Label = Counted("Paste Style", "Paste Style to {0} Tiles") },
            new("Reset Style", Icons.Reset, Session.ResetStyle, null, Tile) { Label = Counted("Reset Style", "Reset Style of {0} Tiles") },
            new("Hide", Icons.EyeOff, Session.ToggleSelectedTilesHidden, Key_(Key.H, shift), Tile) { Label = () => Session.SelectedTiles is { Count: > 0 } t && t.All(x => x.IsHidden) ? "Show" : "Hide" },
            new("Delete Tile", Icons.Trash, Session.DeleteSelectedTiles, null, Tile, InMenu: false) { Label = Counted("Delete Tile", "Delete {0} Tiles") },
            new("Group Selected Tiles…", Icons.Grid, GroupTiles, Key_(Key.G), Tile),
            Align("Left Edges", TileAlignment.Left),
            Align("Horizontal Centers", TileAlignment.HorizontalCenters),
            Align("Right Edges", TileAlignment.Right),
            Align("Top Edges", TileAlignment.Top, true),
            Align("Vertical Centers", TileAlignment.VerticalCenters),
            Align("Bottom Edges", TileAlignment.Bottom),
            Match("Width", MatchDimension.Width),
            Match("Height", MatchDimension.Height),
            Match("Width and Height", MatchDimension.Both),
            Arrange("Distribute Horizontally", () => Session.DistributeTiles(true), Several, starts: true),
            Arrange("Distribute Vertically", () => Session.DistributeTiles(false), Several),
            Arrange("Fill Horizontally", () => Session.FillTiles(true), Several),
            Arrange("Fill Vertically", () => Session.FillTiles(false), Several),
            Arrange("Align to Grid", () => Session.AlignTilesToGrid(DashboardCanvas.GridSize), Tile, starts: true),
            Arrange("Resolve Overlaps", () => Session.ResolveOverlaps(DashboardCanvas.GridSize), () => Edit_() && Session.Tab!.Tiles.Any()),
            new("Canvas Size…", Icons.Grid, CanvasSize, null, Edit_),
            new("Tab Settings…", Icons.Gear, () => OpenTabSettings(false), null, Edit_),
            new("Rosters…", Icons.Table, OpenRosters, Key_(Key.R, alt), Editing),
            new("Variables…", NodeIcons.Hash, () => OpenVariables(null), Key_(Key.V, alt | shift), Open),
            new("New Tab", Icons.NewTab, Session.AddTab, Key_(Key.T), Editing, InMenu: false),
            new("Rename Tab…", Icons.Pencil, () => RenameTab(Session.TabIndex), null, Edit_, InMenu: false),
            new("Select Previous Tab", Icons.Undo, () => Session.MoveTab(-1), Key_(Key.OemOpenBrackets), Open, InMenu: false),
            new("Select Next Tab", Icons.Redo, () => Session.MoveTab(1), Key_(Key.OemCloseBrackets), Open, InMenu: false),
            new("Select First Tab", Icons.Undo, () => Session.SelectTab(0), Key_(Key.OemOpenBrackets, alt), Open, InMenu: false),
            new("Select Last Tab", Icons.Redo, () => Session.SelectTab(Session.File!.Tabs.Count - 1), Key_(Key.OemCloseBrackets, alt), Open, InMenu: false),
            new("Show Sidebar", Icons.Sidebar, () => ShowSidebar(!sidebar!.IsVisible), Key_(Key.S, alt), Editing, () => sidebar!.IsVisible, false),
            new("Show Inspector", Icons.Inspector, () => ShowInspector(!inspector!.IsVisible), Key_(Key.I, alt), Editing, () => inspector!.IsVisible, false),
            new("Canvas View", Icons.Grid, () => ShowAutomation(false), Key_(Key.D1), Open, () => !automation!.IsVisible, false),
            new("Automation View", Icons.Swap, () => ShowAutomation(true), Key_(Key.D2), Open, () => automation!.IsVisible, false),
            new("Zoom In", Icons.ZoomIn, () => ZoomTo(Zoom + DashboardCanvas.ZoomStep), Key_(Key.OemPlus), Editing, InMenu: false),
            new("Zoom Out", Icons.ZoomOut, () => ZoomTo(Zoom - DashboardCanvas.ZoomStep), Key_(Key.OemMinus), Editing, InMenu: false),
            new("Actual Size", Icons.Search, () => ZoomTo(1), Key_(Key.D0), Editing, InMenu: false),
            new("Fit Canvas", Icons.Fit, Fit, null, Editing, InMenu: false),
            new("Auto-hide Toolbar", Icons.EyeOff, ToggleAutoHide, Key_(Key.T, alt), null, () => settings.AutoHideToolbar) { StartsGroup = true },
            new("Live Mode", Icons.PlaySquare, ToggleLive, Key_(Key.L), Open, () => Session.IsLive) { StartsGroup = true },
            new("Hold Automations", Icons.Pause, () => Modules.Automations.Runtime.SetHeld(!Modules.Automations.Runtime.IsHeld), KeyGesture.Parse(AutomationControls.HoldKeys), Open,
                () => Modules.Automations.Runtime.IsHeld),
            new("Sandbox Mode", NodeIcons.TestTube, () => AutomationSandbox.Shared.SetOn(!AutomationSandbox.Shared.IsOn), null, Open, () => AutomationSandbox.Shared.IsOn),
            new("Snap to Grid", Icons.Grid, () => Toggle(s => s.SnapToGrid = !s.SnapToGrid), Key_(Key.OemQuotes, shift), null, () => settings.SnapToGrid),
            new("Show Grid", Icons.Grid, () => Toggle(s => s.ShowGrid = !s.ShowGrid), Key_(Key.OemQuotes), null, () => settings.ShowGrid),
            new("Show Guides", Icons.GuideV, () => Toggle(s => s.ShowGuides = !s.ShowGuides), Key_(Key.OemSemicolon), null, () => settings.ShowGuides),
            // From Automation, on its lesson. Elsewhere, on the first one that wasn't watched.
            new("Learn Relay…", Icons.Graduation, () => OpenLearn(automation!.IsVisible ? "automation-basics" : null), null, () => !Session.IsLive) { StartsGroup = true, Keywords = "help tutorial lessons" },
            new("Settings…", Icons.Gear, OpenSettings, Key_(Key.OemComma)),
        ];
    }

    private void Toggle(Action<AppSettings> change)
    {
        change(settings);
        settings.Save();
        canvas.Refresh();
        if (automation.IsVisible) automation.Refresh(SessionChange.Content);
    }

    // The zoom buttons work on whichever view is showing.
    private double Zoom => automation.IsVisible ? automation.Zoom : canvas.Zoom;
    private void ShowZoom() => zoomLabel.Text = $"{Zoom * 100:0}%";

    private void ZoomTo(double value)
    {
        if (automation.IsVisible) automation.ZoomTo(value);
        else canvas.ZoomTo(value);
    }

    private void Fit()
    {
        if (automation.IsVisible) automation.Fit();
        else canvas.Fit();
    }

    private void OnShortcut(object? sender, KeyEventArgs e)
    {
        bool isRepeat = !heldKeys.Add(e.Key);
        if (automation.IsRecording && e.Key != Key.Escape)
        {
            automation.RecordKey(KeyName(e.Key), Held(e.KeyModifiers));
            e.Handled = true;
            return;
        }
        if (e.Key == Key.Escape)
        {
            e.Handled = Escape();
            return;
        }
        if (modal.IsOpen || dialogs.IsOpen || spotlight.IsVisible) return;
        bool typing = FocusManager?.GetFocusedElement() is TextBox;
        // A Keystroke Trigger fires without taking the key from what else uses it, as on the Mac.
        if (KeyName(e.Key) is { } name) Modules.Automations.Runtime.Key(name, Held(e.KeyModifiers), isRepeat, typing);
        if (automation.IsVisible)
        {
            if (!typing && automation.OnShortcut(e))
            {
                e.Handled = true;
                return;
            }
        }
        else if (e.KeyModifiers == KeyModifiers.Control && !typing)
        {
            switch (e.Key)
            {
                case Key.C: Session.CopySelectedTiles(); e.Handled = true; return;
                case Key.V: Session.PasteTiles(canvas.EmptyPoint); e.Handled = true; return;
                case Key.X: CutTiles(); e.Handled = true; return;
            }
        }
        if (e.Key == Key.Delete && e.KeyModifiers == 0 && !typing && !automation.IsVisible)
        {
            Session.DeleteSelectedTiles();
            e.Handled = true;
            return;
        }
        // In a text field these undo typing or select its text; Relay's own take over outside it.
        if (typing && e.KeyModifiers == KeyModifiers.Control && e.Key is Key.Z or Key.Y or Key.A) return;
        var match = commands.FirstOrDefault(c => c.Keys is { } keys && keys.Key == MainRow(e.Key) && keys.KeyModifiers == e.KeyModifiers);
        if (match is null && e.Key == Key.Z && e.KeyModifiers == (KeyModifiers.Control | KeyModifiers.Shift)) match = commands.First(c => c.Title == "Redo");
        if (match is null) return;
        e.Handled = true;
        if (match.CanRun) match.Run();
    }

    private static Relay.Core.Automation.KeyModifiers Held(KeyModifiers keys) => (keys.HasFlag(KeyModifiers.Control) ? Relay.Core.Automation.KeyModifiers.Ctrl : 0)
        | (keys.HasFlag(KeyModifiers.Shift) ? Relay.Core.Automation.KeyModifiers.Shift : 0) | (keys.HasFlag(KeyModifiers.Alt) ? Relay.Core.Automation.KeyModifiers.Alt : 0);

    /// <summary>The one character a Keystroke Trigger is saved with, or null for a key that can't be one.</summary>
    private static string? KeyName(Key key) => key switch
    {
        >= Key.A and <= Key.Z => ((char)('a' + (key - Key.A))).ToString(), >= Key.D0 and <= Key.D9 => ((char)('0' + (key - Key.D0))).ToString(),
        >= Key.NumPad0 and <= Key.NumPad9 => ((char)('0' + (key - Key.NumPad0))).ToString(), Key.OemComma => ",", Key.OemPeriod => ".", Key.OemQuestion => "/", Key.OemSemicolon => ";",
        Key.OemQuotes => "'", Key.OemOpenBrackets => "[", Key.OemCloseBrackets => "]", Key.OemPipe => "\\", Key.OemMinus => "-", Key.OemPlus => "=", Key.OemTilde => "`", _ => null,
    };

    private static Key MainRow(Key key) => key switch { Key.Add => Key.OemPlus, Key.Subtract => Key.OemMinus, Key.NumPad0 => Key.D0, _ => key };

    private bool Escape()
    {
        if (dialogs.Dismiss() || dialogs.IsOpen) return true;
        if (modal.Dismiss()) return true;
        if (modal.IsOpen) return true;
        if (spotlight.Close()) return true;
        if (automation.IsVisible && automation.Escape()) return true;
        if (canvas.CancelDrag()) return true;
        if (addMenuOpen)
        {
            addMenuOpen = false;
            UpdateChrome();
            return true;
        }
        if (Session.IsLive)
        {
            ToggleLive();
            return true;
        }
        if (Session.SelectedTileId is null) return false;
        Session.SelectTile(null);
        return true;
    }

    private void CutTiles()
    {
        if (!Session.CanDuplicate) return;
        Session.CopySelectedTiles();
        Session.DeleteSelectedTiles();
    }

    private void AddTile()
    {
        addMenuOpen = false;
        ShowAutomation(false);
        Session.AddTile(canvas.Center);
        ShowInspector(true);
    }

    private void AddGuide(bool vertical)
    {
        addMenuOpen = false;
        if (!settings.ShowGuides) Toggle(s => s.ShowGuides = true);
        var (x, y) = canvas.Center;
        Session.AddGuide(vertical, Math.Round(vertical ? x : y));
    }

    private void PickModule() => modal.Show(new ModulePicker(module =>
    {
        modal.Close();
        Session.AddModule(module);
    }, () => modal.Dismiss(), type => type == "ndi" && Session.Tab?.Tiles.Sum(t => t.Modules.Count(m => m.Type == "ndi")) >= NdiVideo.MaxStreams
        ? "Limit reached — 2 NDI modules per tab" : null), () => { });

    private static MenuItem Item(string title, Action action, bool enabled = true)
    {
        var item = new MenuItem { Header = title, IsEnabled = enabled };
        item.Click += (_, _) => action();
        return item;
    }

    /// <summary>The menu for the selected tiles. With several, it leaves out what only makes sense for one.</summary>
    private void TileMenu(Control over)
    {
        int count = Session.SelectedTileIds.Count;
        if (count == 0) return;
        bool edit = Session.CanEdit, copy = Session.CanDuplicate, one = count == 1;
        string Titled(string command) => commands.First(c => c.Title == command).ShownTitle;
        var menu = new ContextMenu();
        void Add(params Control[] items) => items.ToList().ForEach(i => menu.Items.Add(i));
        Add(Item(one ? "Edit Tile…" : $"Edit {count} Tiles…", () => ShowInspector(true)));
        if (one) Add(Item("Rename Tile…", RenameTile, edit));
        Add(new Separator(), Item("Cut", CutTiles, copy), Item("Copy", Session.CopySelectedTiles, copy));
        if (one) Add(Item("Copy Style", Session.CopyStyle));
        Add(Item(Titled("Paste Style"), Session.PasteStyle, edit && Session.HasCopiedStyle), Item(Titled("Reset Style"), Session.ResetStyle, edit));
        if (one) Add(Item("Set as Default Style", Session.SetDefaultStyle, edit));
        Add(Item(Titled("Duplicate Tile"), Session.DuplicateSelectedTiles, copy));
        if (!one) Add(Item($"Group {count} Tiles…", GroupTiles, edit));
        Add(Item(Titled("Hide"), Session.ToggleSelectedTilesHidden, edit), new Separator());
        Command.Fill(menu.Items, commands.Where(c => c.Submenu is not null));
        if (one) Add(new Separator(), Item("Bring Forward", () => Session.MoveSelectedTile(1), edit), Item("Send Backward", () => Session.MoveSelectedTile(-1), edit));
        Add(new Separator(), Item(Titled("Delete Tile"), Session.DeleteSelectedTiles, edit));
        menu.Open(over);
    }

    /// <summary>The menu for the empty canvas. Add Tile and Paste use the spot that was clicked.</summary>
    private void CanvasMenu((double X, double Y) at)
    {
        bool edit = Session.CanEdit;
        var menu = new ContextMenu
        {
            Items =
            {
                Item("Add Tile", () => { Session.AddTile(at); ShowInspector(true); }, edit),
                Item("Paste", () => Session.PasteTiles(at), edit && Session.HasCopiedTiles),
                Item("Select All", Session.SelectAllTiles, Session.Tab!.Tiles.Any(t => !t.IsHidden)),
                new Separator(),
            },
        };
        foreach (string title in new[] { "Show Grid", "Snap to Grid", "Show Guides" }) menu.Items.Add(commands.First(c => c.Title == title).MenuItem());
        menu.Items.Add(new Separator());
        menu.Items.Add(Item("Canvas Size…", CanvasSize, edit));
        menu.Open(canvas);
    }

    private async void GroupTiles()
    {
        if (!Session.CanEdit || Session.SelectedTileIds.Count == 0) return;
        if (await modal.ChooseGroup(new(Session.NextGroupName(), TileGroupModel.Blue, Session.SelectedTileIds), null) is { } group)
            Session.GroupSelectedTiles(group.Name, group.Color);
    }

    private async void EditGroup(TileGroupModel group)
    {
        if (!Session.CanEdit) return;
        var tiles = Session.Tab!.Tiles.Select((t, i) => (t.Id, Sidebar.TileTitle(t, i))).ToList();
        if (await modal.ChooseGroup(new(group.Name, group.Color, Session.TilesIn(group)), tiles) is { } edited)
            Session.EditGroup(group.Id, edited.Name, edited.Color, edited.TileIds);
    }

    private async void RenameTile()
    {
        if (Session.SelectedTile is not { } tile) return;
        if (await modal.Prompt("Rename Tile", tile.Name, "Rename") is { } name) Session.EditTile("Rename Tile", t => t.Name = name, SessionChange.Structure);
    }

    private async void RenameTab(int index)
    {
        Session.SelectTab(index);
        if (!Session.CanEdit) return;
        if (await modal.Prompt("Rename Tab", Session.Tab!.Name, "Rename") is { } name) Session.RenameTab(name);
    }

    private async void DeleteTab(int index)
    {
        Session.SelectTab(index);
        if (Session.Tab is { SyncGroup: not null } shared && !Session.IsLive)
        {
            await sharing.Delete(shared);
            return;
        }
        if (!Session.CanEdit || Session.File!.Tabs.Count < 2) return;
        if (await modal.Ask($"Delete “{Session.Tab!.Name}”?", "Its tiles are deleted too. Undo brings the tab back.", ["Delete Tab"], danger: true) == 0)
            Session.DeleteTab();
    }

    private async void CanvasSize()
    {
        if (!Session.CanEdit) return;
        if (await modal.ChooseSize("Canvas Size", "Set Size", Session.File!.CanvasSize(Session.Tab!), DisplaySize()) is not { } size) return;
        Session.SetCanvasSize(size.Width, size.Height);
        canvas.Fit();
    }

    public void OpenTabSettings(bool planningCenter)
    {
        if (!Session.CanEdit) return;
        void Closed() => Modules.Planning.Paused = false;
        Modules.Planning.Paused = true;
        modal.Show(new TabSettings(Session, Modules.Planning, planningCenter, () => { modal.Close(); Closed(); }, OpenSettings, sharing), Closed);
    }

    /// <summary>Badges and rings follow the other computers. An open menu would close if the toolbar were drawn again for nothing.</summary>
    private void SharingChanged()
    {
        canvas.RefreshOverlay();
        if (sharing.BadgeKey == badges) return;
        badges = sharing.BadgeKey;
        toolbar.Refresh();
    }

    public void OpenRosters()
    {
        if (!Session.IsOpen || Session.IsLive) return;
        modal.Show(new RostersPanel(Session.File!, Session.TabIndex, () => ChooseFile("Import Roster", "Spreadsheet", ["*.csv", "*.txt", "*.xlsx"]), edited =>
        {
            modal.Close();
            if (edited is not null) Session.EditRosters(edited);
        }), () => { });
    }

    /// <summary>Opens the Variables window, which gives what's clicked to <paramref name="pick"/> when something asked for it.</summary>
    private void OpenVariables(Action<Relay.Core.SharedValues.SharedValue>? pick) => modal.Show(new VariablesPanel(Modules, pick is null ? null : value =>
    {
        modal.Close();
        pick(value);
    }, modal.Close), () => { });

    /// <summary>Opens the gear of a PCO Team Assignments tile.</summary>
    private void OpenGear(ModuleModel module)
    {
        if (!Session.CanEdit || Session.Tab is not { } tab) return;
        var settings = new TeamAssignmentSettings(module.Json.Obj("pcoConfig"));
        modal.Show(new GearPanel(settings.Extras, tab, Rosters.For(Session.File!, tab, RosterModel.Equipment), Modules.Gear.Channels(), Photo, edited =>
        {
            modal.Close();
            if (edited is not null) Session.Edit("Edit Gear", () => module.Config("pcoConfig")["teamExtras"] = edited, SessionChange.Structure);
        }), () => { });

        // The tile behind this has already loaded the ones from Planning Center.
        Avalonia.Media.Imaging.Bitmap? Photo(TeamMember m) =>
            settings.PhotoSource != "planningCenter" && Modules.People.Find(m.Person, m.PersonId) is { } local ? local
            : settings.PhotoSource != "localFolder" && Modules.Planning.Photo(m.Photo) is { IsCompletedSuccessfully: true } task ? task.Result : null;
    }

    public void OpenSettings() => OpenSettings("Planning Center");

    /// <param name="page">The name of the page to open at.</param>
    public void OpenSettings(string page) => modal.Show(new SettingsPanel(SettingsPages(page == ModuleCards.TranscriptionPage), page == ModuleCards.TranscriptionPage ? ModuleCards.AudioPage : page, () => { modal.Close(); HomeIfEmpty(); }), HomeIfEmpty);

    /// <summary>In the Mac app's order. Each connected system has its own page.</summary>
    private IReadOnlyList<SettingsPage> SettingsPages(bool transcription) =>
    [
        new("General", SettingsPage.General, Icons.Gear, ["live mode", "automations", "when not live", "hold", "send", "photos", "person images", "avatars", "folder"],
            () => new GeneralSettings(Modules.Automations, settings, new PhotosFolderCard(settings, ChooseFolder, canvas.RedrawAll))),
        new("Planning Center", SettingsPage.Connections, Icons.Calendar,
            ["pco", "sign in", "account", "client id", "redirect", "credentials", "services", "plans"], () => new PlanningCenterSettings(Modules.Planning)),
        new("ProPresenter", SettingsPage.Connections, Icons.Slides, ["slides", "presentation", "host", "port", "profiles"], () => new ProPresenterSettingsPage(Modules.Gear)),
        new("Resolume", SettingsPage.Connections, Icons.Grid, ["resolume", "arena", "avenue", "clips", "layers", "vj"], () => new ResolumeSettingsPage(Modules.Gear)),
        new("Companion", SettingsPage.Connections, Icons.Grid, ["bitfocus", "companion", "stream deck", "buttons", "variables"], () => new CompanionSettingsPage(Modules.Gear, Modules.Values)),
        new("Smart Lights", SettingsPage.Connections, NodeIcons.Bulb, ["hue", "philips", "govee", "bridge", "bulb", "lamp", "scene", "api key"], () => new SmartLightSettingsPage(Modules.Gear, uri => Modules.Online.OpenBrowser(uri))),
        new("Music", SettingsPage.Connections, Icons.Music,
            ["spotify", "apple music", "itunes", "music player", "hallway", "walk-in", "connect", "premium", "client id", "sign in", "automation"], () => new MusicSettingsPage(Modules.Online)),
        new("Live Stream", SettingsPage.Connections, Icons.Wireless, ["youtube", "stream", "google", "client id", "credentials"], () => new LiveStreamSettingsPage(Modules.Online)),
        new("External Devices", SettingsPage.Connections, Icons.Wireless,
            ["devices", "shure", "sennheiser", "klang", "mixer", "console", "x32", "m32", "wing", "digico", "wireless", "mic", "iem", "receiver"], () => new DeviceSettingsPage(Modules.Gear, midi, Modules.Batteries)),
        new("Audio Inputs", SettingsPage.Connections, Icons.Mic, ["audio", "microphone", "mic", "spl", "calibration", "channel", "measurement", "logging", "transcription", "speech", "words", "profanity"],
            () => new AudioInputsPage(Modules.Gear, ChooseFolder, Modules.Confirm, transcription)),
        new("MIDI, OSC & Timecode", SettingsPage.Connections, Icons.Piano, ["midi", "osc", "listen port", "input", "monitor", "timecode", "mtc", "ltc", "send"], () => new ControlInputSettings(Modules)),
        new("Linked Computers", SettingsPage.Network, SharingUi.MonitorIcon,
            ["sharing", "share", "pair", "pairing", "network", "mac", "sync", "port", "blocked", "other computers", "timecode", "variables", "battery names"], () => new LinkedComputersSettings(sharing, dialogs, Modules)),
    ];

    // Automation

    /// <summary>Switches between Canvas View and Automation View.</summary>
    public void ShowAutomation(bool show)
    {
        if (!Session.IsOpen || show == automation.IsVisible) return;
        addMenuOpen = false;
        if (show) ShowInspector(false);
        (canvas.IsVisible, automation.IsVisible) = (!show, show);
        ShowZoom();
        LayoutPanels();
        UpdateChrome();
        if (show) automation.Focus();
        else canvas.Focus();
        if (show && !settings.HasOfferedAutomationLesson)
        {
            settings.HasOfferedAutomationLesson = true;
            settings.Save();
            Offer(true, 0.35);
        }
    }

    // Learn Relay

    /// <summary>Opens Learn Relay on this lesson, or on the first one that wasn't watched.</summary>
    public void OpenLearn(string? lesson)
    {
        offer.Hide();
        spotlight.Close();
        IsHomeShown = false;
        modal.Show(new LearnView(settings, lesson, Session.IsOpen, PointOut, () => { modal.Close(); HomeIfEmpty(); }), HomeIfEmpty);
    }

    private void PointOut(LearnLesson lesson)
    {
        modal.Close();
        switch (lesson.ShowMe)
        {
            case ShowMe.Settings page: OpenSettings(page.Page); break;
            case ShowMe.Variables: OpenVariables(null); break;
            case ShowMe.Spotlight point:
                if (Session.IsLive) ToggleLive();
                ShowAutomation(false);
                addMenuOpen = false;
                BuildCorner();
                spotlight.Show(() => point.Target == LearnTarget.AddButton ? addButton : toolbar.Find(point.Target), point.Title, point.Message, () => OpenLearn(lesson.Id));
                break;
        }
    }

    /// <summary>
    /// Offers a lesson in a small card once: with someone's first dashboard, and the first time they open Automation.
    /// It leaves the canvas usable, and waits a moment so what was open can go away first.
    /// </summary>
    private void Offer(bool forAutomation, double seconds) => DispatcherTimer.RunOnce(() =>
    {
        if (!Session.IsOpen || modal.IsOpen || spotlight.IsVisible || closing) return;
        if (forAutomation) offer.Show(NodeIcons.Branch, "This is Automation", "Wire triggers to actions so Relay does things for you during a service.",
            ("Watch the Lesson", () => OpenLearn("automation-basics")), null);
        else offer.Show(Icons.Graduation, "New to Relay?", "Short lessons with clips of the app show how tiles, Live Mode and automation fit together.",
            ("Learn Relay", () => OpenLearn(null)), ("Set Up with Wizard", ShowSetup));
        offerIsForAutomation = forAutomation;
        PlaceOffer();
    }, TimeSpan.FromSeconds(seconds));

    /// <summary>Beside the sidebar, and out of the way in Live Mode. The one about Automation shows only there.</summary>
    private void PlaceOffer()
    {
        offer.IsVisible = offer.IsOffering && Session.IsOpen && !Session.IsLive && (!offerIsForAutomation || automation.IsVisible);
        offer.Margin = new(sidebar.IsVisible ? sidebar.Width + 34 : 20, 0, 20, 20);
    }

    private void AddNode(PendingLink? link, Point at) => modal.Show(new AddNodePanel(settings, link, kind =>
    {
        modal.Close();
        automation.Add(kind, at, link);
    }, () => modal.Dismiss()), () => { });

    private void OnSandbox(bool on) => toolbar.Refresh();

    void IAutomationHost.Notify(string title, string message, double seconds) =>
        Say(title.Trim().Length > 0 ? title : message, title.Trim().Length > 0 && message.Trim().Length > 0 ? message : null, seconds);

    string? IAutomationHost.Run(string command)
    {
        if (!Session.IsOpen) return "No dashboard is open.";
        switch (command)
        {
            case "selectFirstTab": Session.SelectTab(0); return null;
            case "selectPreviousTab": Session.MoveTab(-1); return null;
            case "selectNextTab": Session.MoveTab(1); return null;
            case "selectLastTab": Session.SelectTab(Session.File!.Tabs.Count - 1); return null;
            case "refreshPCO":
                if (!Modules.Planning.IsSignedIn) return "Sign in to Planning Center first.";
                foreach (var tab in Session.File!.Tabs.Where(t => !t.IsMirror && PlanningCenter.IsConfigured(t))) _ = Modules.Planning.Refresh(tab);
                return null;
            case "switchToCanvasView": ShowAutomation(false); return null;
            case "switchToAutomationView": ShowAutomation(true); return null;
            case "enterLiveMode": if (!Session.IsLive) ToggleLive(); return null;
            case "exitLiveMode": if (Session.IsLive) ToggleLive(); return null;
            case "toggleLiveMode": ToggleLive(); return null;
            case "clearSplMeters": Modules.Meters.Reset(); return null;
            case "clearLiveTranscript": return Modules.Transcripts.Clear(Session.Tab) ? null : "No live transcript found.";
            case "startSplLogging": return StartLogging();
            case "stopSplLogging": Modules.Gear.SplLogging.Stop(); return null;
            case "toggleSplLogging":
                if (!Modules.Gear.SplLogging.IsLogging) return StartLogging();
                Modules.Gear.SplLogging.Stop();
                return null;
            case "saveDashboard": _ = Save(); return null;
            case "saveDashboardAs": _ = SaveAs(); return null;
            default: return "This version of Relay doesn’t know this command.";
        }
    }

    private string? StartLogging() => Modules.Gear.SplLogging.Start() ? null : Modules.Gear.SplLogging.Failure;

    // Panels

    private void ShowInspector(bool show)
    {
        inspector.IsVisible = show && !Session.IsLive;
        if (inspector.IsVisible) inspector.Refresh();
        LayoutPanels();
    }

    private void ShowSidebar(bool show)
    {
        sidebar.IsVisible = show && !Session.IsLive;
        if (sidebar.IsVisible) sidebar.Refresh();
        LayoutPanels();
    }

    private void LayoutPanels()
    {
        double left = sidebar.IsVisible ? sidebar.Width + 28 : 16, right = inspector.IsVisible ? inspector.Width + 28 : 16;
        canvas.Covered = automation.Covered = new(left, 84, right, 16);
        // The bar and buttons move out from under the inspector, as they do on the Mac.
        double bar = inspector.IsVisible ? inspector.Width + 14 : 0;
        toolbar.Margin = new(14, 12, 14 + bar, 12);
        zoomBar.Margin = new(0, 0, bar, 14);
        corner.Margin = new(0, 0, 36 + bar, 36);
        automationControls.Margin = new(0, 0, bar, 62);
        PlaceOffer();
        toolbar.Refresh();
    }

    private bool HidesToolbar => Session.IsLive || settings.AutoHideToolbar && Session.IsOpen;

    private void ToggleAutoHide()
    {
        settings.AutoHideToolbar = !settings.AutoHideToolbar;
        settings.Save();
        UpdateChrome();
        if (HidesToolbar) Say("Toolbar hidden", "Point at the handle at the top to bring it back");
    }

    private void RevealToolbar()
    {
        toolbar.IsVisible = true;
        hideTimer.Stop();
        hideTimer.Start();
        UpdateHandle();
    }

    private void UpdateHandle() => revealHandle.IsVisible = HidesToolbar && !toolbar.IsVisible;

    private void UpdateChrome()
    {
        Title = Session.IsOpen ? $"{Session.Title}{(Session.HasUnsavedChanges ? "*" : "")} — Relay" : "Relay";
        bool editing = Session.IsOpen && !Session.IsLive;
        if (!hideTimer.IsEnabled) toolbar.IsVisible = !HidesToolbar;
        UpdateHandle();
        zoomBar.IsVisible = editing;
        corner.IsVisible = editing;
        if (!editing && (inspector.IsVisible || sidebar.IsVisible))
        {
            inspector.IsVisible = sidebar.IsVisible = false;
            LayoutPanels();
        }
        automationControls.Refresh();
        BuildCorner();
        PlaceOffer();
    }

    private void BuildCorner()
    {
        corner.Children.Clear();
        if (!Session.IsOpen || Session.IsLive) return;
        Button Round(string icon, string tip, Action action, IBrush background)
        {
            var button = OnBlack.Button(OnBlack.Icon(icon, 20, Brushes.White), action, tip, 26, background);
            (button.Width, button.Height, button.Padding, button.BorderBrush, button.BorderThickness, button.HorizontalAlignment) =
                (52, 52, default, OnBlack.White(0.3), new(1.2), HorizontalAlignment.Right);
            return button;
        }
        if (automation.IsVisible)
        {
            var node = Round(Icons.Plus, "Add Node", () => AddNode(null, automation.Center), new SolidColorBrush(Color.FromArgb(0xF0, 0x3A, 0x3A, 0x3D)));
            node.IsEnabled = Session.CanEdit && Session.Board is not null;
            corner.Children.Add(node);
            return;
        }
        if (addMenuOpen)
        {
            Button MenuRow(string icon, string text, Action action, bool primary = false)
            {
                var tile = new Border { Width = 28, Height = 28, CornerRadius = new(8), Background = OnBlack.White(primary ? 0.2 : 0.1), Child = OnBlack.Icon(icon, 14, Brushes.White) };
                var row = OnBlack.Button(OnBlack.Row(10, tile, OnBlack.Text(text, 13, 600, Brushes.White)), action, null, 10, primary ? OnBlack.Accent : null);
                (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(8, 6));
                return row;
            }
            var panel = OnBlack.Glass(new Border
            {
                Padding = new(8), Child = OnBlack.Column(4, MenuRow(Icons.Grid, "Add Tile", AddTile, true), OnBlack.Divider(),
                    MenuRow(Icons.GuideV, "Vertical Guide", () => AddGuide(true)), MenuRow(Icons.GuideH, "Horizontal Guide", () => AddGuide(false))),
            }, 16);
            panel.Width = 240;
            corner.Children.Add(panel);
        }
        if (Session.SelectedTile is not null && Session.CanEdit && !addMenuOpen)
            corner.Children.Add(Round(Icons.Trash, "Delete selected tiles", Session.DeleteSelectedTiles, new SolidColorBrush(Color.FromRgb(0xC7, 0x29, 0x29))));

        var bottom = OnBlack.Row(10);
        bottom.HorizontalAlignment = HorizontalAlignment.Right;
        int hidden = Session.Tab!.Tiles.Count(t => t.IsHidden);
        if (hidden > 0)
        {
            var show = OnBlack.Button(OnBlack.Row(6, OnBlack.Icon(Icons.EyeOff, 12, Brushes.White), OnBlack.Text($"{hidden} {(hidden == 1 ? "Tile" : "Tiles")} Hidden", 11.5, 600, Brushes.White)),
                Session.ShowAllTiles, "Show hidden tiles", 12, OnBlack.Panel);
            (show.BorderBrush, show.BorderThickness) = (OnBlack.Hairline, new(1));
            bottom.Children.Add(show);
        }
        var add = Round(addMenuOpen ? Icons.Close : Icons.Plus, addMenuOpen ? "Close add menu" : "Open add menu", () =>
        {
            addMenuOpen = !addMenuOpen;
            BuildCorner();
        }, new SolidColorBrush(Color.FromArgb(0xF0, 0x3A, 0x3A, 0x3D)));
        add.IsEnabled = Session.CanEdit;
        addButton = add;
        bottom.Children.Add(add);
        corner.Children.Add(bottom);
    }

    private StackPanel ZoomButtons()
    {
        var menu = new MenuFlyout { Placement = PlacementMode.Top };
        foreach (double level in new[] { 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3 })
        {
            var item = new MenuItem { Header = $"{level * 100:0}%" };
            item.Click += (_, _) => ZoomTo(level);
            menu.Items.Add(item);
        }
        var level_ = Ui.Button(Ui.Row(4, zoomLabel, Ui.Icon(Icons.ChevronDown, 11, Ui.Secondary)), () => { }, "Zoom presets");
        level_.Flyout = menu;
        zoomLabel.FontFeatures = FontFeatureCollection.Parse("tnum");
        var row = Ui.Row(4,
            Ui.Glyph(Icons.ZoomIn, "Zoom In (Ctrl+Plus)", () => ZoomTo(Zoom + DashboardCanvas.ZoomStep), Ui.Primary, 15),
            Ui.Glyph(Icons.ZoomOut, "Zoom Out (Ctrl+Minus)", () => ZoomTo(Zoom - DashboardCanvas.ZoomStep), Ui.Primary, 15),
            level_, Ui.Glyph(Icons.Fit, "Fit Canvas", Fit, Ui.Primary, 15));
        row.Margin = new(8, 3);
        return row;
    }

    private void Say(string text, string? detail = null, double seconds = 2.5)
    {
        var title = Ui.Text(text, 13, 700);
        title.HorizontalAlignment = HorizontalAlignment.Center;
        var column = Ui.Column(3, title);
        if (detail is not null) column.Children.Add(Ui.Text(detail, 12, 400, Ui.Secondary));
        banner.Child = column;
        banner.IsVisible = true;
        bannerTimer.Stop();
        bannerTimer.Interval = TimeSpan.FromSeconds(double.IsFinite(seconds) ? Math.Clamp(seconds, 1, 60) : 2.5);
        bannerTimer.Start();
    }

    private void ShowAlerts(IReadOnlyList<Relay.Core.Gear.WirelessAlert> alerts, bool sound)
    {
        if (alerts.Count == 1) Say(alerts[0].Title, alerts[0].Body, 8);
        else Say($"{alerts.Count} wireless alerts", string.Join('\n', alerts.Select(a => a.Title)), 8);
        if (sound && OperatingSystem.IsWindows()) MessageBeep(0x30);
    }

    /// <summary>Plays a Windows sound: 0x30 is the one for warnings.</summary>
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool MessageBeep(uint type);

    // Live Mode

    public void ToggleLive()
    {
        if (!Session.IsOpen) return;
        bool live = !Session.IsLive;
        if (live)
        {
            stateBeforeLive = WindowState;
            addMenuOpen = false;
            // Live Mode opens on the canvas. The bar at the top can still switch to the automations.
            ShowAutomation(false);
            Modules.StartLive(Session.File!);
        }
        hideTimer.Stop();
        Session.SetLive(live);
        // The canvas is refitted when the window has its new size, or now if that doesn't change.
        fitPending = true;
        WindowState = live ? WindowState.FullScreen : stateBeforeLive;
        canvas.Fit();
        if (live) Say("Live Mode", "Press Escape to leave");
        if (live) automationControls.OnLive();
    }

    // Files

    private static readonly FilePickerFileType RelayFiles = new("Relay Dashboard") { Patterns = ["*.relay", "*.pld"] };

    private (double, double) DisplaySize()
    {
        var screen = Screens.ScreenFromWindow(this) ?? Screens.Primary;
        return screen is null ? (1920, 1080) : (Math.Round(screen.Bounds.Width / screen.Scaling), Math.Round(screen.Bounds.Height / screen.Scaling));
    }

    public void ShowHome()
    {
        IsHomeShown = true;
        bool canClose = Session.IsOpen;
        void Hide()
        {
            IsHomeShown = false;
            modal.Dismiss();
        }
        modal.Show(new HomeView(settings, new(
            (w, h) => New(w, h), NewFromSizes, ShowSetup, OpenDialog, path => OpenFile(path), Close, canClose ? Hide : null, DisplaySize)) { Focusable = true },
            canClose ? () => IsHomeShown = false : null);
    }

    /// <summary>Puts Home back after a question that replaced it, when there's no dashboard to go back to.</summary>
    private void HomeIfEmpty()
    {
        if (!Session.IsOpen) ShowHome();
    }

    /// <summary>Opens the Setup Wizard, which makes a dashboard from what it helps connect.</summary>
    public void ShowSetup()
    {
        IsHomeShown = false;
        SetupWizard wizard = null!;
        bool isAsking = false;
        void Show() => modal.Show(wizard, () => { if (!isAsking) HomeIfEmpty(); });
        // A question takes the wizard's place. It comes back as it was once that's answered.
        async Task<T> Ask<T>(Func<Task<T>> question)
        {
            isAsking = true;
            try { return await question(); }
            finally { isAsking = false; }
        }
        wizard = new(Modules.Gear, midi, Modules.Planning, Modules.Online, new(
            name => name == ModuleCards.AudioPage ? new AudioInputsPage(Modules.Gear, ChooseFolder, async (title, message, confirm) =>
            {
                bool yes = await Ask(() => Modules.Confirm(title, message, confirm));
                Show();
                return yes;
            }) : SettingsPages(false).First(p => p.Name == name).Create(),
            DisplaySize,
            async (plan, name) =>
            {
                if (!await Ask(() => MayDiscard("creating a new one")))
                {
                    Show();
                    return;
                }
                Modules.Clear();
                Session.Open(plan.Create(name), null);
                Shown();
            },
            () => { modal.Close(); HomeIfEmpty(); }));
        Show();
    }

    private async void NewFromSizes()
    {
        if (await modal.ChooseSize("New Dashboard", "Create", (1920, 1080), DisplaySize()) is { } size) New(size.Width, size.Height);
        else HomeIfEmpty();
    }

    public async void New(double width, double height)
    {
        if (!await MayDiscard("creating a new one")) return;
        Modules.Clear();
        Session.New(width, height);
        Shown();
    }

    private void Shown()
    {
        IsHomeShown = false;
        modal.Close();
        ShowAutomation(false);
        canvas.Fit();
        canvas.Focus();
        if (settings.HasOfferedLessons) return;
        settings.HasOfferedLessons = true;
        settings.Save();
        Offer(false, 0.6);
    }

    private async void OpenDialog()
    {
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { Title = "Open", FileTypeFilter = [RelayFiles, FilePickerFileTypes.All] });
        if (files.FirstOrDefault()?.TryGetLocalPath() is { } path) OpenFile(path);
    }

    public async void OpenFile(string path)
    {
        if (busy || Session.IsLive) return;
        busy = true;
        try
        {
            // Read before asking about unsaved work, so a damaged file never costs what's open.
            DashboardFile file;
            try { file = await Task.Run(() => DashboardFile.Load(path)); }
            catch (DashboardFileException e)
            {
                await modal.Tell("Couldn't open the dashboard", e.Message);
                HomeIfEmpty();
                return;
            }
            if (!await MayDiscard("opening another one")) return;
            Modules.Clear();
            Session.Open(file, path);
            settings.AddRecent(path);
            Shown();
            if (file.IsNewer) await modal.Tell("Made with a newer Relay", "This dashboard was saved by a newer version of Relay. Anything this version doesn't know is kept, but may not show.");
        }
        finally { busy = false; }
    }

    private async Task<bool> MayDiscard(string before)
    {
        if (!Session.HasUnsavedChanges) return true;
        return await modal.Ask("Unsaved Dashboard", $"You have unsaved changes. Do you want to save your current dashboard before {before}?", ["Save", "Don’t Save"]) switch
        {
            0 => await Save(),
            1 => true,
            _ => false,
        };
    }

    public async Task<bool> Save() => Session.Path is { } path ? await SaveTo(path) : await SaveAs();

    private async Task<bool> SaveAs()
    {
        var file = await StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions
        {
            Title = "Save As", SuggestedFileName = Session.Title, DefaultExtension = "relay", FileTypeChoices = [new("Relay Dashboard") { Patterns = ["*.relay"] }],
        });
        return file?.TryGetLocalPath() is { } path && await SaveTo(path);
    }

    private async Task<bool> SaveTo(string path)
    {
        try { Session.Save(path); }
        catch (DashboardFileException e)
        {
            await modal.Tell("Couldn't save the dashboard", e.Message);
            return false;
        }
        settings.AddRecent(path);
        Say("Saved");
        return true;
    }

    protected override void OnClosing(WindowClosingEventArgs e)
    {
        base.OnClosing(e);
        if (closing) return;
        bool isShutdown = e.CloseReason == WindowCloseReason.OSShutdown;
        // Nobody is there to answer about the iPad when the PC itself shuts down.
        if (Session.HasUnsavedChanges || Modules.Gear.Sharing.Sharing.Count > 0 && !isShutdown) ConfirmClose();
        else if (!Modules.Batteries.Names.HasNamesToRestore) return;
        else if (isShutdown)
        {
            // Holding this window open would call off the shutdown, so the names go back while Windows waits.
            var wait = new DispatcherFrame();
            _ = RestoreNames().ContinueWith(_ => wait.Continue = false, TaskScheduler.Default);
            Dispatcher.UIThread.PushFrame(wait);
            return;
        }
        else RestoreAndClose();
        e.Cancel = true;
    }

    protected override void OnClosed(EventArgs e)
    {
        base.OnClosed(e);
        AutomationSandbox.Shared.Switched -= OnSandbox;
        health.Dispose();
        Modules.Values.Dispose();
        Modules.Batteries.Dispose();
        Modules.TimecodeShare?.Dispose();
        Modules.TimecodeOut?.Dispose();
        Modules.GearAutomation.Dispose();
        Modules.Automations.Dispose();
        Modules.Meters.Clear();
        Modules.Gear.SplLogging.Dispose();
        Modules.Gear.Sharing.Dispose();
    }

    private async void ConfirmClose()
    {
        if (!await MayDiscard("quitting Relay")) return;
        if (DigicoRelay.QuitWarning(Modules.Gear.Sharing.Sharing) is var (title, message) && await modal.Ask(title, message, ["Quit Anyway"], danger: true) is null) return;
        RestoreAndClose();
    }

    /// <summary>Consoles get their own channel names back first, unless one keeps Relay waiting.</summary>
    private Task RestoreNames() => Task.WhenAny(Modules.Batteries.Names.Finish(), Task.Delay(1500));

    private async void RestoreAndClose()
    {
        closing = true;
        await RestoreNames();
        Close();
    }

    private async Task<string?> ChooseFile(string title, string kind, string[] names)
    {
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { Title = title, FileTypeFilter = [new(kind) { Patterns = names }] });
        return files.FirstOrDefault()?.TryGetLocalPath();
    }

    private async Task<string?> ChooseFolder(string title)
    {
        var folders = await StorageProvider.OpenFolderPickerAsync(new FolderPickerOpenOptions { Title = title });
        return folders.FirstOrDefault()?.TryGetLocalPath();
    }

    private async Task SaveText(string title, string name, string text)
    {
        var file = await StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions { Title = title, SuggestedFileName = name, FileTypeChoices = [new(name.EndsWith(".txt", StringComparison.Ordinal) ? "Text" : "CSV") { Patterns = ["*" + Path.GetExtension(name)] }] });
        if (file?.TryGetLocalPath() is not { } path) return;
        try { await File.WriteAllTextAsync(path, text); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { Say("Couldn't save the file", e.Message, 6); }
    }

    private async Task<string?> ChooseImage()
    {
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { Title = "Choose Image", FileTypeFilter = [new("Pictures") { Patterns = Pictures.Patterns }] });
        return files.FirstOrDefault()?.TryGetLocalPath();
    }
}
