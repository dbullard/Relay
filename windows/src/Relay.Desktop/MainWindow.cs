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
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

public sealed class MainWindow : Window
{
    private readonly AppSettings settings;
    private readonly DashboardCanvas canvas;
    private readonly Toolbar toolbar;
    private readonly Sidebar sidebar;
    private readonly Inspector inspector;
    private readonly ModalHost modal = new();
    private readonly Border zoomBar, banner, revealHandle;
    private readonly StackPanel corner = Ui.Column(10);
    private readonly TextBlock zoomLabel = Ui.Text("100%", 12, 500, Ui.Secondary);
    private readonly DispatcherTimer bannerTimer = new() { Interval = TimeSpan.FromSeconds(2.5) }, hideTimer = new() { Interval = TimeSpan.FromSeconds(1.5) };
    private readonly List<Command> commands;
    private WindowState stateBeforeLive;
    private bool addMenuOpen, closing, busy, fitPending;

    public DashboardSession Session { get; } = new();
    public ModuleContext Modules { get; }
    public bool IsHomeShown { get; private set; }

    public MainWindow(AppSettings settings, ModuleContext? modules = null)
    {
        this.settings = settings;
        Modules = modules ?? new ModuleContext();
        Modules.Planning ??= new PlanningCenter(settings, ProtectedTokenStore.Default());
        Modules.Gear ??= Gear.Default();
        Modules.OpenSettings = OpenSettings;
        Modules.OpenRosters = OpenRosters;
        Modules.OpenGear = OpenGear;
        Modules.File = () => Session.File;
        (Modules.Settings, Modules.People) = (settings, new(settings));
        Modules.ChooseFile = ChooseFile;
        Modules.Confirm = async (title, message, confirm) => await modal.Ask(title, message, [confirm]) == 0;
        (Width, Height, MinWidth, MinHeight, Background, WindowStartupLocation) = (1440, 860, 900, 560, Brushes.Black, WindowStartupLocation.CenterScreen);
        Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://Relay/Assets/relay.ico")));

        commands = BuildCommands();
        canvas = new DashboardCanvas(Session, Modules, settings) { Covered = new(16, 84, 16, 16) };
        Modules.Redraw = canvas.RedrawAll;
        inspector = new Inspector(Session, () => ShowInspector(false), PickModule, ChooseImage, Modules, () => OpenTabSettings(true))
        {
            IsVisible = false, HorizontalAlignment = HorizontalAlignment.Right, Margin = new(0, 14, 14, 14),
        };
        sidebar = new Sidebar(Session, () => ShowSidebar(false), TileMenu)
        {
            IsVisible = false, HorizontalAlignment = HorizontalAlignment.Left, Margin = new(14, 82, 0, 14),
        };
        toolbar = new Toolbar(Session, commands,
            new(() => ShowSidebar(!sidebar.IsVisible), () => ShowInspector(!inspector.IsVisible), Session.AddTab, ToggleLive, RenameTab, DeleteTab, CanvasSize, () => OpenTabSettings(false)),
            () => new(sidebar!.IsVisible, inspector.IsVisible))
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

        Content = new Panel { Children = { canvas, zoomBar, corner, sidebar, toolbar, revealHandle, inspector, banner, modal } };

        canvas.OpenInspector += () => ShowInspector(true);
        canvas.TileMenuRequested += (_, _) => TileMenu(canvas);
        canvas.ViewportChanged += () => zoomLabel.Text = $"{canvas.Zoom * 100:0}%";
        canvas.SizeChanged += (_, _) => { if (fitPending) { fitPending = false; canvas.Fit(); } };
        Session.Changed += _ => UpdateChrome();
        toolbar.PointerExited += (_, _) => { if (HidesToolbar) hideTimer.Start(); };
        toolbar.PointerEntered += (_, _) => hideTimer.Stop();
        bannerTimer.Tick += (_, _) => { bannerTimer.Stop(); banner.IsVisible = false; };
        hideTimer.Tick += (_, _) => { hideTimer.Stop(); toolbar.IsVisible = !HidesToolbar; UpdateHandle(); };
        AddHandler(KeyDownEvent, OnShortcut, RoutingStrategies.Tunnel);
        DragDrop.SetAllowDrop(this, true);
        AddHandler(DragDrop.DropEvent, (_, e) =>
        {
            if (e.DataTransfer.TryGetFiles()?.FirstOrDefault()?.TryGetLocalPath() is { } path) OpenFile(path);
        });
        UpdateChrome();
        Modules.Planning.Attach(Session);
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
        return
        [
            new("Command Palette…", Icons.Search, () => modal.ShowPalette(commands), Key_(Key.K)),
            new("Home", Icons.Home, ShowHome, Key_(Key.D0, shift), () => !Session.IsLive),
            new("New Dashboard", Icons.NewFile, NewFromSizes, Key_(Key.N), () => !Session.IsLive) { StartsGroup = true },
            new("Open…", Icons.Folder, OpenDialog, Key_(Key.O), () => !Session.IsLive),
            new("Save", Icons.Save, () => _ = Save(), Key_(Key.S), Open) { StartsGroup = true },
            new("Save As…", Icons.Save, () => _ = SaveAs(), Key_(Key.S, shift), Open),
            new("Undo", Icons.Undo, Session.Undo, Key_(Key.Z), () => Editing() && Session.UndoName is not null, InMenu: false),
            new("Redo", Icons.Redo, Session.Redo, Key_(Key.Y), () => Editing() && Session.RedoName is not null, InMenu: false),
            new("Add Tile", Icons.Plus, AddTile, Key_(Key.N, shift), Edit_) { StartsGroup = true },
            new("Duplicate Tile", Icons.Copy, Session.DuplicateSelectedTile, Key_(Key.D), () => Session.CanDuplicate),
            new("Rename Tile…", Icons.Pencil, RenameTile, null, Tile, InMenu: false),
            new("Copy Style", Icons.Brush, Session.CopyStyle, Key_(Key.C, alt), Tile),
            new("Paste Style", Icons.Brush, Session.PasteStyle, Key_(Key.V, alt), () => Tile() && Session.HasCopiedStyle),
            new("Reset Style", Icons.Reset, Session.ResetStyle, null, Tile),
            new("Hide", Icons.EyeOff, () => Session.SetTileHidden(Session.SelectedTileId!, true), Key_(Key.H, shift), Tile),
            new("Delete Tile", Icons.Trash, Session.DeleteSelectedTile, null, Tile, InMenu: false),
            new("Canvas Size…", Icons.Grid, CanvasSize, null, Edit_),
            new("Tab Settings…", Icons.Gear, () => OpenTabSettings(false), null, Edit_),
            new("Rosters…", Icons.Table, OpenRosters, Key_(Key.R, alt), Editing),
            new("New Tab", Icons.NewTab, Session.AddTab, Key_(Key.T), Editing, InMenu: false),
            new("Rename Tab…", Icons.Pencil, () => RenameTab(Session.TabIndex), null, Edit_, InMenu: false),
            new("Select Previous Tab", Icons.Undo, () => Session.MoveTab(-1), Key_(Key.OemOpenBrackets), Open, InMenu: false),
            new("Select Next Tab", Icons.Redo, () => Session.MoveTab(1), Key_(Key.OemCloseBrackets), Open, InMenu: false),
            new("Select First Tab", Icons.Undo, () => Session.SelectTab(0), Key_(Key.OemOpenBrackets, alt), Open, InMenu: false),
            new("Select Last Tab", Icons.Redo, () => Session.SelectTab(Session.File!.Tabs.Count - 1), Key_(Key.OemCloseBrackets, alt), Open, InMenu: false),
            new("Show Sidebar", Icons.Sidebar, () => ShowSidebar(!sidebar!.IsVisible), Key_(Key.S, alt), Editing, () => sidebar!.IsVisible, false),
            new("Show Inspector", Icons.Inspector, () => ShowInspector(!inspector!.IsVisible), Key_(Key.I, alt), Editing, () => inspector!.IsVisible, false),
            new("Zoom In", Icons.ZoomIn, () => canvas!.ZoomTo(canvas.Zoom + DashboardCanvas.ZoomStep), Key_(Key.OemPlus), Editing, InMenu: false),
            new("Zoom Out", Icons.ZoomOut, () => canvas!.ZoomTo(canvas.Zoom - DashboardCanvas.ZoomStep), Key_(Key.OemMinus), Editing, InMenu: false),
            new("Actual Size", Icons.Search, () => canvas!.ZoomTo(1), Key_(Key.D0), Editing, InMenu: false),
            new("Fit Canvas", Icons.Fit, () => canvas!.Fit(), null, Editing, InMenu: false),
            new("Auto-hide Toolbar", Icons.EyeOff, ToggleAutoHide, Key_(Key.T, alt), null, () => settings.AutoHideToolbar) { StartsGroup = true },
            new("Live Mode", Icons.PlaySquare, ToggleLive, Key_(Key.L), Open, () => Session.IsLive) { StartsGroup = true },
            new("Snap to Grid", Icons.Grid, () => Toggle(s => s.SnapToGrid = !s.SnapToGrid), Key_(Key.OemQuotes, shift), null, () => settings.SnapToGrid),
            new("Show Grid", Icons.Grid, () => Toggle(s => s.ShowGrid = !s.ShowGrid), Key_(Key.OemQuotes), null, () => settings.ShowGrid),
            new("Show Guides", Icons.GuideV, () => Toggle(s => s.ShowGuides = !s.ShowGuides), Key_(Key.OemSemicolon), null, () => settings.ShowGuides),
            new("Settings…", Icons.Gear, OpenSettings, Key_(Key.OemComma)) { StartsGroup = true },
        ];
    }

    private void Toggle(Action<AppSettings> change)
    {
        change(settings);
        settings.Save();
        canvas.Refresh();
    }

    private void OnShortcut(object? sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = Escape();
            return;
        }
        if (modal.IsOpen) return;
        bool typing = FocusManager?.GetFocusedElement() is TextBox;
        if (e.KeyModifiers == KeyModifiers.Control && !typing)
        {
            switch (e.Key)
            {
                case Key.C: Session.CopySelectedTile(); e.Handled = true; return;
                case Key.V: Session.PasteTile(); e.Handled = true; return;
                case Key.X: CutTile(); e.Handled = true; return;
            }
        }
        if (e.Key == Key.Delete && e.KeyModifiers == 0 && !typing)
        {
            Session.DeleteSelectedTile();
            e.Handled = true;
            return;
        }
        // Ctrl+Z in a text field undoes typing there first; Relay's own undo takes over outside it.
        if (typing && e.KeyModifiers == KeyModifiers.Control && e.Key is Key.Z or Key.Y) return;
        var match = commands.FirstOrDefault(c => c.Keys is { } keys && keys.Key == MainRow(e.Key) && keys.KeyModifiers == e.KeyModifiers);
        if (match is null && e.Key == Key.Z && e.KeyModifiers == (KeyModifiers.Control | KeyModifiers.Shift)) match = commands.First(c => c.Title == "Redo");
        if (match is null) return;
        e.Handled = true;
        if (match.CanRun) match.Run();
    }

    private static Key MainRow(Key key) => key switch { Key.Add => Key.OemPlus, Key.Subtract => Key.OemMinus, Key.NumPad0 => Key.D0, _ => key };

    private bool Escape()
    {
        if (modal.Dismiss()) return true;
        if (modal.IsOpen) return true;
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

    private void CutTile()
    {
        if (!Session.CanDuplicate) return;
        Session.CopySelectedTile();
        Session.DeleteSelectedTile();
    }

    private void AddTile()
    {
        addMenuOpen = false;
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
    }, () => modal.Dismiss()), () => { });

    private void TileMenu(Control over)
    {
        if (Session.SelectedTile is not { } tile) return;
        MenuItem Item(string title, Action action, bool enabled = true)
        {
            var item = new MenuItem { Header = title, IsEnabled = enabled };
            item.Click += (_, _) => action();
            return item;
        }
        bool edit = Session.CanEdit, copy = Session.CanDuplicate;
        new ContextMenu
        {
            Items =
            {
                Item("Edit Tile…", () => ShowInspector(true)),
                Item("Rename Tile…", RenameTile, edit),
                new Separator(),
                Item("Cut", CutTile, copy),
                Item("Copy", Session.CopySelectedTile, copy),
                Item("Copy Style", Session.CopyStyle),
                Item("Paste Style", Session.PasteStyle, edit && Session.HasCopiedStyle),
                Item("Reset Style", Session.ResetStyle, edit),
                Item("Set as Default Style", Session.SetDefaultStyle, edit),
                Item("Duplicate Tile", Session.DuplicateSelectedTile, copy),
                Item("Hide", () => Session.SetTileHidden(tile.Id, true), edit),
                new Separator(),
                Item("Bring Forward", () => Session.MoveSelectedTile(1), edit),
                Item("Send Backward", () => Session.MoveSelectedTile(-1), edit),
                new Separator(),
                Item("Delete Tile", Session.DeleteSelectedTile, edit),
            },
        }.Open(over);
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
        modal.Show(new TabSettings(Session, Modules.Planning, planningCenter, () => { modal.Close(); Closed(); }, OpenSettings), Closed);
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
    public void OpenSettings(string page) => modal.Show(new SettingsPanel(SettingsPages(), page, () => { modal.Close(); HomeIfEmpty(); }), HomeIfEmpty);

    /// <summary>In the Mac app's order. Each connected system has its own page.</summary>
    private IReadOnlyList<SettingsPage> SettingsPages() =>
    [
        new("General", SettingsPage.General, Icons.Gear, ["photos", "person images", "avatars", "folder"], () => new GeneralSettingsPage(settings, ChooseFolder, canvas.RedrawAll)),
        new("Planning Center", SettingsPage.Connections, Icons.Calendar,
            ["pco", "sign in", "account", "client id", "redirect", "credentials", "services", "plans"], () => new PlanningCenterSettings(Modules.Planning)),
        new("ProPresenter", SettingsPage.Connections, Icons.Slides, ["slides", "presentation", "host", "port", "profiles"], () => new ProPresenterSettingsPage(Modules.Gear)),
        new("Resolume", SettingsPage.Connections, Icons.Grid, ["resolume", "arena", "avenue", "clips", "layers", "vj"], () => new ResolumeSettingsPage(Modules.Gear)),
        new("External Devices", SettingsPage.Connections, Icons.Wireless,
            ["devices", "shure", "sennheiser", "klang", "mixer", "console", "x32", "m32", "wing", "digico", "wireless", "mic", "iem", "receiver"], () => new DeviceSettingsPage(Modules.Gear)),
    ];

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
        canvas.Covered = new(left, 84, right, 16);
        // The bar and buttons move out from under the inspector, as they do on the Mac.
        double bar = inspector.IsVisible ? inspector.Width + 14 : 0;
        toolbar.Margin = new(14, 12, 14 + bar, 12);
        zoomBar.Margin = new(0, 0, bar, 14);
        corner.Margin = new(0, 0, 36 + bar, 36);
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
        BuildCorner();
    }

    private void BuildCorner()
    {
        corner.Children.Clear();
        if (!Session.IsOpen || Session.IsLive) return;
        if (addMenuOpen)
        {
            Button MenuRow(string icon, string text, Action action, bool primary = false)
            {
                var tile = new Border { Width = 28, Height = 28, CornerRadius = new(8), Background = Ui.White(primary ? 0.2 : 0.1), Child = Ui.Icon(icon, 14, Brushes.White) };
                var row = Ui.Button(Ui.Row(10, tile, Ui.Text(text, 13, 600, Brushes.White)), action, null, 10, primary ? Ui.Accent : null);
                (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(8, 6));
                return row;
            }
            var panel = Ui.Glass(new Border
            {
                Padding = new(8), Child = Ui.Column(4, MenuRow(Icons.Grid, "Add Tile", AddTile, true), Ui.Divider(),
                    MenuRow(Icons.GuideV, "Vertical Guide", () => AddGuide(true)), MenuRow(Icons.GuideH, "Horizontal Guide", () => AddGuide(false))),
            }, 16);
            panel.Width = 240;
            corner.Children.Add(panel);
        }
        Button Round(string icon, string tip, Action action, IBrush background)
        {
            var button = Ui.Button(Ui.Icon(icon, 20, Brushes.White), action, tip, 26, background);
            (button.Width, button.Height, button.Padding, button.BorderBrush, button.BorderThickness, button.HorizontalAlignment) =
                (52, 52, default, Ui.White(0.3), new(1.2), HorizontalAlignment.Right);
            return button;
        }
        if (Session.SelectedTile is not null && Session.CanEdit && !addMenuOpen)
            corner.Children.Add(Round(Icons.Trash, "Delete selected tiles", Session.DeleteSelectedTile, new SolidColorBrush(Color.FromRgb(0xC7, 0x29, 0x29))));

        var bottom = Ui.Row(10);
        bottom.HorizontalAlignment = HorizontalAlignment.Right;
        int hidden = Session.Tab!.Tiles.Count(t => t.IsHidden);
        if (hidden > 0)
        {
            var show = Ui.Button(Ui.Row(6, Ui.Icon(Icons.EyeOff, 12, Brushes.White), Ui.Text($"{hidden} {(hidden == 1 ? "Tile" : "Tiles")} Hidden", 11.5, 600, Brushes.White)),
                Session.ShowAllTiles, "Show hidden tiles", 12, Ui.Panel);
            (show.BorderBrush, show.BorderThickness) = (Ui.Hairline, new(1));
            bottom.Children.Add(show);
        }
        var add = Round(addMenuOpen ? Icons.Close : Icons.Plus, addMenuOpen ? "Close add menu" : "Open add menu", () =>
        {
            addMenuOpen = !addMenuOpen;
            BuildCorner();
        }, new SolidColorBrush(Color.FromArgb(0xF0, 0x3A, 0x3A, 0x3D)));
        add.IsEnabled = Session.CanEdit;
        bottom.Children.Add(add);
        corner.Children.Add(bottom);
    }

    private StackPanel ZoomButtons()
    {
        var menu = new MenuFlyout { Placement = PlacementMode.Top };
        foreach (double level in new[] { 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3 })
        {
            var item = new MenuItem { Header = $"{level * 100:0}%" };
            item.Click += (_, _) => canvas.ZoomTo(level);
            menu.Items.Add(item);
        }
        var level_ = Ui.Button(Ui.Row(4, zoomLabel, Ui.Icon(Icons.ChevronDown, 11, Ui.Secondary)), () => { }, "Zoom presets");
        level_.Flyout = menu;
        zoomLabel.FontFeatures = FontFeatureCollection.Parse("tnum");
        var row = Ui.Row(4,
            Ui.Glyph(Icons.ZoomIn, "Zoom In (Ctrl+Plus)", () => canvas.ZoomTo(canvas.Zoom + DashboardCanvas.ZoomStep), Ui.Primary, 15),
            Ui.Glyph(Icons.ZoomOut, "Zoom Out (Ctrl+Minus)", () => canvas.ZoomTo(canvas.Zoom - DashboardCanvas.ZoomStep), Ui.Primary, 15),
            level_, Ui.Glyph(Icons.Fit, "Fit Canvas", () => canvas.Fit(), Ui.Primary, 15));
        row.Margin = new(8, 3);
        return row;
    }

    private void Say(string text, string? detail = null)
    {
        var title = Ui.Text(text, 13, 700);
        title.HorizontalAlignment = HorizontalAlignment.Center;
        var column = Ui.Column(3, title);
        if (detail is not null) column.Children.Add(Ui.Text(detail, 12, 400, Ui.Secondary));
        banner.Child = column;
        banner.IsVisible = true;
        bannerTimer.Stop();
        bannerTimer.Start();
    }

    // Live Mode

    public void ToggleLive()
    {
        if (!Session.IsOpen) return;
        bool live = !Session.IsLive;
        if (live)
        {
            stateBeforeLive = WindowState;
            addMenuOpen = false;
            Modules.StartLive(Session.File!);
        }
        hideTimer.Stop();
        Session.SetLive(live);
        // The canvas is refitted when the window has its new size, or now if that doesn't change.
        fitPending = true;
        WindowState = live ? WindowState.FullScreen : stateBeforeLive;
        canvas.Fit();
        if (live) Say("Live Mode", "Press Escape to leave");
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
            (w, h) => New(w, h), NewFromSizes, OpenDialog, path => OpenFile(path), Close, canClose ? Hide : null, DisplaySize)) { Focusable = true },
            canClose ? () => IsHomeShown = false : null);
    }

    /// <summary>Puts Home back after a question that replaced it, when there's no dashboard to go back to.</summary>
    private void HomeIfEmpty()
    {
        if (!Session.IsOpen) ShowHome();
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
        canvas.Fit();
        canvas.Focus();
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
        if (closing || !Session.HasUnsavedChanges) return;
        e.Cancel = true;
        ConfirmClose();
    }

    private async void ConfirmClose()
    {
        if (!await MayDiscard("quitting Relay")) return;
        closing = true;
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

    private async Task<string?> ChooseImage()
    {
        var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { Title = "Choose Image", FileTypeFilter = [FilePickerFileTypes.ImageAll] });
        return files.FirstOrDefault()?.TryGetLocalPath();
    }
}
