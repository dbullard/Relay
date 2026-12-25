using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The panel on the right that edits the selected tile.</summary>
public sealed class Inspector : UserControl
{
    private readonly DashboardSession session;
    private readonly Action close, addModule;
    private readonly Func<Task<string?>> chooseImage;
    private readonly ScrollViewer scroll = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly PlanningCenterCards planningCards;
    private readonly ModuleCards moreCards;
    private readonly ModuleContext context;
    private readonly ButtonCards buttonCards;
    private bool formatting;
    private string? moduleId, shownTile;

    public Inspector(DashboardSession session, Action close, Action addModule, Func<Task<string?>> chooseImage,
        ModuleContext context, Action openTabSettings)
    {
        (this.session, this.close, this.addModule, this.chooseImage) = (session, close, addModule, chooseImage);
        planningCards = new(session, context.Planning, openTabSettings, () => context.OpenSettings("Planning Center"));
        this.context = context;
        moreCards = new(session, context, () => Refresh());
        buttonCards = new(session, context, () => Refresh());
        Width = 380;
        session.Changed += change => { if (change == SessionChange.Structure && IsVisible) Refresh(); };
    }

    public void Refresh()
    {
        var tile = session.SelectedTile;
        if (tile?.Id != shownTile)
        {
            (shownTile, moduleId) = (tile?.Id, null);
            scroll.Offset = default;
        }
        var offset = scroll.Offset;
        var body = Ui.Column(12);
        string title = "No tile selected";
        if (tile is null) body.Children.Add(Ui.Wrapped("Select a tile to change its modules and look."));
        else
        {
            int index = session.Tab!.TileArray.IndexOf(tile.Json);
            title = tile.Name.Trim().Length > 0 ? tile.Name.Trim() : $"Tile {index + 1}";
            if (session.Tab.IsMirror)
                body.Children.Add(Ui.Card("View only", Ui.Wrapped("This tab shows another computer's tab. To change it, open it with Other Computers in the tab bar and choose to edit it together.")));
            else if (session.IsViewOnly(session.Tab))
                body.Children.Add(Ui.Card("View only", Ui.Wrapped("You chose to only view this tab on this computer. Right-click it in the tab bar to edit it again.")));
            var editor = formatting ? Formatting(tile) : Modules(tile);
            editor.IsEnabled = session.CanEdit;
            body.Children.Add(editor);
        }
        scroll.Content = null;
        scroll.Content = new Border { Child = body, Padding = new(14, 2, 14, 16) };
        scroll.Offset = offset;

        var heading = Ui.Text(title, 17, 700);
        heading.TextTrimming = TextTrimming.CharacterEllipsis;
        var closeButton = Ui.Button(Ui.Text("Close", 13, 500, Ui.Secondary), close, null, 6);
        var tabs = Ui.Segments([(false, "Modules", ""), (true, "Formatting", "")], formatting, value =>
        {
            formatting = value;
            scroll.Offset = default;
            Refresh();
        });
        tabs.HorizontalAlignment = HorizontalAlignment.Left;
        var top = new Border { Padding = new(18, 14, 12, 12), Child = Ui.Column(10, Ui.Split(heading, closeButton), tabs) };
        DockPanel.SetDock(top, Dock.Top);
        if (scroll.Parent is Panel old) old.Children.Remove(scroll);
        Content = Ui.Glass(new DockPanel { Children = { top, scroll } });
    }

    // Modules

    private StackPanel Modules(TileModel tile)
    {
        var modules = tile.Modules;
        if (modules.All(m => !Json.SameId(m.Id, moduleId))) moduleId = modules.Count > 0 ? modules[^1].Id : null;
        var column = Ui.Column(12, Ui.Text("Modules in Tile", 11.5, 600, Ui.Secondary));
        if (modules.Count == 0) column.Children.Add(Ui.Text("No modules have been added to this tile yet.", 11.5, 400, Ui.Secondary));
        else
        {
            var list = Ui.Column(4);
            for (int i = 0; i < modules.Count; i++) list.Children.Add(ModuleRow(modules[i], i, modules.Count));
            column.Children.Add(list);
        }

        var add = Ui.Button(Ui.Split(Ui.Row(14, Ui.Icon(Icons.Grid, 16, Brushes.White), Ui.Text("Add Module", 14, 600, Brushes.White)),
            Ui.Icon(Icons.Plus, 15, Brushes.White)), addModule, null, 10, Ui.Accent);
        (add.HorizontalAlignment, add.HorizontalContentAlignment, add.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(16, 11));
        column.Children.Add(add);
        if (tile.Module(moduleId) is { } selected) column.Children.Add(ModuleSettings(selected));
        return column;
    }

    private Control ModuleRow(ModuleModel module, int index, int count)
    {
        bool on = Json.SameId(module.Id, moduleId);
        var name = Ui.Text(ModuleTitle(module), 13, on ? 600 : 500);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var row = Ui.Button(Ui.Row(10, Ui.Icon(ModuleCatalog.Icon(module.Type), 14, on ? Ui.Primary : Ui.Secondary), name), () =>
        {
            moduleId = module.Id;
            Refresh();
        }, null, 8, on ? Ui.Selected : Ui.Fill);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(10, 8));
        AutomationProperties.SetName(row, ModuleTitle(module));

        var more = Ui.Glyph(Icons.More, "Module actions", () => { });
        MenuItem Item(string title, bool enabled, Action action)
        {
            var item = new MenuItem { Header = title, IsEnabled = enabled };
            item.Click += (_, _) => action();
            return item;
        }
        more.Flyout = new MenuFlyout
        {
            Items =
            {
                Item("Move Up", index > 0, () => session.MoveModule(module.Id, index - 1)),
                Item("Move Down", index < count - 1, () => session.MoveModule(module.Id, index + 1)),
                new Separator(),
                Item("Duplicate", module.Kind.OnWindows, () => session.DuplicateModule(module.Id)),
                Item("Delete", true, () => session.DeleteModule(module.Id)),
            },
        };
        return Ui.Split(row, more);
    }

    public static string ModuleTitle(ModuleModel module)
    {
        string? detail = module.Type switch
        {
            "person" => module.Settings.Str("name"),
            "image" => module.Settings.Str("displayName"),
            _ => null,
        };
        return string.IsNullOrWhiteSpace(detail) ? module.Kind.Title : $"{module.Kind.Title}: {detail.Trim()}";
    }

    private StackPanel ModuleSettings(ModuleModel module)
    {
        var cards = module.Type switch
        {
            "time" => TimeCards(module),
            "text" => TextCards(module),
            "person" => PersonCards(module),
            "image" => ImageCards(module),
            "separator" => SeparatorCards(module),
            "pcoRundown" => planningCards.Rundown(module),
            "pcoLive" => planningCards.Live(module),
            "proPresenter" => moreCards.ProPresenter(module),
            "resolume" => moreCards.Resolume(module),
            "pcoTeamAssignments" => planningCards.Team(module, moreCards.PhotosNote, () => context.OpenGear(module)),
            "rosterTeamAssignments" => moreCards.RosterTeam(module),
            "rosterPicker" => moreCards.Picker(module),
            "shureWireless" => moreCards.Shure(module),
            "shureOverview" => moreCards.Overview(module),
            "sennheiserWireless" => moreCards.Sennheiser(module),
            "consoleMeters" => moreCards.Meters(module),
            "klangCue" => moreCards.Klang(module),
            "dbReader" => moreCards.SplMeter(module),
            "timecode" => moreCards.Timecode(module),
            "dawTransport" or "proToolsTransport" => moreCards.DawTransport(module),
            "rta" => moreCards.Rta(module),
            "spectrograph" => moreCards.Spectrograph(module),
            "musicPlayer" => moreCards.MusicPlayer(module),
            "youtubeStreamMonitor" => moreCards.YouTube(module),
            "ndi" => moreCards.Ndi(module),
            "liveTranscription" => moreCards.Transcription(module),
            "webpage" => moreCards.Webpage(module),
            "document" => moreCards.Document(module),
            "button" => buttonCards.Create(module),
            _ => (Control[])[Ui.Card(module.Kind.Title, Ui.Wrapped("This module isn't on Windows yet. Its settings are kept as they are for Relay for Mac."))],
        };
        var column = Ui.Column(12, cards);
        var delete = Ui.Button(Ui.Text("Delete", 13, 600, Ui.Red), () => session.DeleteModule(module.Id), null, 7, Ui.Fill);
        var actions = Ui.Row(8, Ui.Plain("Duplicate", () => session.DuplicateModule(module.Id), enabled: module.Kind.OnWindows), delete);
        column.Children.Add(actions);
        return column;
    }

    private void Set(JsonObject target, string key, JsonNode? value, string name, SessionChange kind = SessionChange.Content)
    {
        session.Edit(name, () =>
        {
            if (value is null) target.Remove(key);
            else target[key] = value;
        }, kind, $"{key}-{target.GetHashCode()}");
    }

    private Control[] TimeCards(ModuleModel module)
    {
        var time = TimeSettings.From(module);
        // Made only when something changes, so just looking at a module never edits the file.
        void Change(string key, JsonNode? value, SessionChange kind = SessionChange.Content) =>
            session.Edit("Change Time Settings", () =>
            {
                if (value is null) module.TimeConfig.Remove(key);
                else module.TimeConfig[key] = value;
            }, kind, $"{key}-{module.Id}");
        const SessionChange all = SessionChange.Structure;

        var general = Ui.Card("General",
            Ui.Setting("Mode", Ui.Segments([("clock", "Clock", ""), ("countdown", "Countdown", ""), ("timer", "Timer", "")], time.Mode, m => Change("modeRaw", m, all))),
            time.Mode == "clock" ? null : Ui.Setting("Show title", Ui.Switch("Show title", time.ShowsHeader, on => Change("showHeader", on))));
        if (time.Mode == "clock")
        {
            var times = Choices(time.TimeFormat, [("HH:mm", "14:30"), ("HH:mm:ss", "14:30:05"), ("h:mm a", "2:30 PM"), ("h:mm:ss a", "2:30:05 PM")]);
            var dates = Choices(time.DateFormat, new[] { "EEE, MMM d", "EEEE, MMM d", "MMM d, yyyy", "MM/dd/yyyy", "yyyy-MM-dd" }
                .Select(f => (f, SwiftDateFormat.Format(DateTime.Now, f))).ToArray());
            return
            [
                general,
                Ui.Card("Clock",
                    Ui.Setting("Time format", Ui.Choice("Time format", times, time.TimeFormat, f => Change("clockTimeFormat", f))),
                    Ui.Setting("Fill the tile", Ui.Switch("Fill the tile", time.FillsTile, on => Change("clockFillsTile", on))),
                    Ui.Setting("Show date", Ui.Switch("Show date", time.ShowsDate, on => Change("clockShowsDate", on, all))),
                    time.ShowsDate ? Ui.Setting("Date format", Ui.Choice("Date format", dates, time.DateFormat, f => Change("clockDateFormat", f))) : null),
            ];
        }
        if (time.Mode == "countdown")
        {
            var start = Ui.Field("Start time", TimeSettings.Format(time.CountdownSeconds), _ => { });
            (start.Width, start.TextAlignment) = (76, TextAlignment.Right);
            start.LostFocus += (_, _) =>
            {
                if (TimeSettings.Parse(start.Text) is { } seconds && seconds != TimeSettings.From(module).CountdownSeconds) Change("countdownSeconds", seconds, all);
                else start.Text = TimeSettings.Format(TimeSettings.From(module).CountdownSeconds);
            };
            var presets = Ui.Row(6);
            foreach (int minutes in new[] { 1, 2, 5, 10, 15 })
                presets.Children.Add(Ui.Plain($"{minutes}m", () => Change("countdownSeconds", minutes * 60, all)));
            return
            [
                general,
                Ui.Card("Countdown", Ui.Setting("Start time", start), presets,
                    Ui.Setting("Auto start in Live Mode", Ui.Switch("Auto start in Live Mode", time.AutoStartCountdown, on => Change("autoStartCountdownInLiveMode", on)))),
            ];
        }
        bool alerts = time.AlertSeconds is not null;
        return
        [
            general,
            Ui.Card("Timer",
                Ui.Setting("Auto start in Live Mode", Ui.Switch("Auto start in Live Mode", time.AutoStartTimer, on => Change("autoStartTimerInLiveMode", on))),
                Ui.Setting("Change color after elapsed time", Ui.Switch("Change color after elapsed time", alerts,
                    on => Change("timerElapsedAlertThresholdSeconds", on ? 300 : null, all))),
                alerts ? Ui.Setting("Alert after", Ui.Row(6, Ui.Number("Alert after, in minutes", time.AlertSeconds!.Value / 60.0, 0, 1440,
                    m => Change("timerElapsedAlertThresholdSeconds", (int)Math.Round(m * 60))), Ui.Text("min", 11, 400, Ui.Secondary))) : null,
                alerts ? Ui.Setting("Alert color", Ui.ColorWell("Alert color", time.AlertColor, false, c => Change("timerElapsedAlertColor", c.ToJson()))) : null),
        ];
    }

    /// <summary>Adds the saved value when it isn't one of the usual ones, so the menu never shows blank.</summary>
    private static IReadOnlyList<(string, string)> Choices(string saved, (string Value, string Label)[] usual) =>
        usual.Any(c => c.Value == saved) ? usual : [.. usual, (saved, SwiftDateFormat.Format(DateTime.Now, saved))];

    private Control[] TextCards(ModuleModel module)
    {
        var settings = module.Settings;
        var (text, formatted) = RichText.Read(settings["content"]);
        var content = Ui.Field("Content", text, value => Set(settings, "content", value, "Edit Text"), multiline: true);
        return
        [
            Ui.Card("Title",
                Ui.Field("Title", settings.Str("header") ?? "", value => Set(settings, "header", value.Length > 0 ? value : null, "Edit Text"), "Optional title (e.g. Notes)"),
                Ui.Setting("Title background", Ui.Switch("Title background", settings.Bool("showsHeaderBackground") ?? true,
                    on => Set(settings, "showsHeaderBackground", on, "Change Text Settings")))),
            Ui.Card("Content", content, formatted
                ? Ui.Wrapped("Editing this text here removes colors or styles given to single words on the Mac.", 11) : null),
        ];
    }

    private Control[] PersonCards(ModuleModel module)
    {
        var p = module.Settings;
        void Change(string key, JsonNode? value, SessionChange kind = SessionChange.Content) => Set(p, key, value, "Change Person Settings", kind);
        bool scheduled = p.Str("source") == "pcoTeam";
        var rows = new List<Control?>();
        if (scheduled)
            rows.Add(Ui.Wrapped($"Filled from Planning Center: {string.Join(", ", new[] { p.Str("pcoTeamName"), p.Str("pcoPositionName") }.Where(s => !string.IsNullOrWhiteSpace(s)))}. Changing this isn't on Windows yet."));
        else
        {
            var (first, last) = PersonCard.Names(p);
            void Rename(string newFirst, string newLast) => session.Edit("Change Person Settings", () =>
            {
                (first, last) = (newFirst, newLast);
                p["firstName"] = first;
                p["lastName"] = last;
                p["name"] = $"{first} {last}".Trim();
            }, SessionChange.Content, $"name-{module.Id}");
            rows.Add(Wide("First name", Ui.Field("First name", first, v => Rename(v, last))));
            rows.Add(Wide("Last name", Ui.Field("Last name", last, v => Rename(first, v))));
            rows.Add(Wide("Role", Ui.Field("Role", p.Str("role") ?? "", v => Change("role", v), "Role or position")));
            rows.Add(Wide("Initials", Ui.Field("Initials", p.Str("initials") ?? "", v => Change("initials", v), "From the name")));
        }
        return
        [
            Ui.Card("Person", [.. rows]),
            Ui.Card("Display",
                Ui.Setting("Header position", Ui.Segments([("top", "Top", ""), ("bottom", "Bottom", "")], p.Str("headerPosition") == "bottom" ? "bottom" : "top",
                    v => Change("headerPosition", v, SessionChange.Structure))),
                Ui.Setting("Show name as", Ui.Choice("Show name as",
                    [("fullName", "Full name"), ("firstName", "First name"), ("lastName", "Last name"), ("initials", "Initials")],
                    p.Str("nameStyle") ?? "fullName", v => Change("nameStyle", v))),
                scheduled ? Ui.Setting("Show PCO badge", Ui.Switch("Show PCO badge", p.Bool("showPCOBadge") ?? true, on => Change("showPCOBadge", on))) : null,
                scheduled ? Ui.Setting("Show PCO team", Ui.Switch("Show PCO team", p.Bool("showPCOTeam") ?? false, on => Change("showPCOTeam", on))) : null),
        ];
    }

    private static Grid Wide(string label, Control field)
    {
        var grid = Ui.Setting(label, field);
        grid.ColumnDefinitions = new ColumnDefinitions("110,*");
        return grid;
    }

    private Control[] ImageCards(ModuleModel module)
    {
        var settings = module.Settings;
        string? name = settings.Str("displayName") ?? Path.GetFileName(settings.Str("cachedFilePath"));
        var label = Ui.Text(string.IsNullOrEmpty(name) ? "No image selected" : name, 13, 400, string.IsNullOrEmpty(name) ? Ui.Secondary : Ui.Primary);
        label.TextTrimming = TextTrimming.CharacterEllipsis;
        async void Choose()
        {
            if (await chooseImage() is not { } source) return;
            string saved;
            try { saved = ImageImport.Import(source); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or InvalidOperationException)
            {
                (label.Text, label.Foreground) = ("That image couldn't be opened.", Ui.Red);
                return;
            }
            session.Edit("Choose Image", () =>
            {
                settings["cachedFilePath"] = saved;
                settings["displayName"] = Path.GetFileName(source);
                // Names the Mac's shared copy of the old picture.
                settings.Remove("relayFileHash");
            });
        }
        var buttons = Ui.Row(8, Ui.Plain("Choose image…", Choose));
        if (settings.Str("cachedFilePath") is not null)
            buttons.Children.Add(Ui.Plain("Clear", () => session.Edit("Clear Image", () =>
            {
                foreach (string key in new[] { "cachedFilePath", "displayName", "relayFileHash" }) settings.Remove(key);
            })));
        return
        [
            Ui.Card("Image", Ui.Row(8, Ui.Icon(Icons.Image, 14, Ui.Secondary), label), buttons,
                Ui.Wrapped("Imported images are resized to a maximum 1600 px edge to keep dashboard rendering lightweight.", 11)),
            Ui.Card("Appearance",
                Ui.Setting("Scale", Ui.Segments([("fit", "Fit", ""), ("fill", "Fill", "")], settings.Str("contentMode") ?? "fit",
                    v => Set(settings, "contentMode", v, "Change Image Settings", SessionChange.Structure))),
                Ui.Setting("Background", Ui.ColorWell("Background", RelayColor.From(settings.Obj("backgroundColor")) ?? RelayColor.Black.Faded(0), true,
                    c => Set(settings, "backgroundColor", c.ToJson(), "Change Image Settings")))),
        ];
    }

    private Control[] SeparatorCards(ModuleModel module)
    {
        var settings = module.Settings;
        double thickness = settings.Num("thickness") ?? 2;
        return
        [
            Ui.Card("Separator",
                SliderRow("Thickness", thickness, 1, 12, 2, "pt", v => Set(settings, "thickness", Math.Round(v), "Change Separator Settings")),
                Ui.Setting("Style", Ui.Segments([("solid", "Solid", ""), ("dashed", "Dashed", ""), ("dotted", "Dotted", "")], settings.Str("style") ?? "solid",
                    v => Set(settings, "style", v, "Change Separator Settings", SessionChange.Structure))),
                Ui.Setting("Color", Ui.ColorWell("Color", RelayColor.From(settings.Obj("color")) ?? RelayColor.White.Faded(0.85), true,
                    c => Set(settings, "color", c.ToJson(), "Change Separator Settings")))),
        ];
    }

    // Formatting

    private const SessionChange All = SessionChange.Structure;

    private StackPanel Formatting(TileModel tile)
    {
        void Change(string name, Action<TileModel> change, SessionChange kind = SessionChange.Content) => session.EditTile(name, change, kind, name);
        var title = tile.TitleStyle;
        void Title(string key, JsonNode value, SessionChange kind = SessionChange.Content) =>
            Change("Change Tile Name", t => t.SetTitleStyle(key, value), kind);
        bool named = tile.ShowsTitle || tile.Collapse is not null;

        var name = Ui.Card("Tile Name",
            Ui.Field("Tile name", tile.Name, v => Change("Rename Tile", t => t.Name = v), "Name"),
            Ui.Setting("Show on tile", Ui.Switch("Show tile name", tile.ShowsTitle, on => Change("Show Tile Name", t => t.ShowsTitle = on, All))),
            !named ? null : Ui.Setting("Style", Ui.Segments([("text", "Text", "The name on the tile's background"), ("bar", "Bar", "The name on a colored strip")],
                title.IsBar ? "bar" : "text", v => Title("style", v, All))),
            !named ? null : SliderRow("Size", title.FontSize, 10, 32, 16, "pt", v => Title("fontSize", Math.Round(v))),
            !named ? null : Ui.Setting("Weight", Ui.Choice("Name weight", Weights, tile.Json.Obj("titleStyle")?.Str("fontWeight") ?? "bold", v => Title("fontWeight", v))),
            !named ? null : Ui.Setting("Color", Ui.ColorWell("Name color", title.Color, true, c => Title("color", c.ToJson()))),
            !named ? null : Ui.Setting("Alignment", AlignmentPicker(title.Alignment, v => Title("alignment", v, All))),
            !named ? null : Ui.Setting("Capitalization", Ui.Choice("Name capitalization", Capitals, title.Capitalization ?? "normal", v => Title("capitalization", v))),
            !named ? null : title.IsBar
                ? Ui.Setting("Bar color", Ui.ColorWell("Bar color", title.BarColor, true, c => Title("barColor", c.ToJson())))
                : Ui.Setting("Divider", Ui.Switch("Line under the name", title.ShowsDivider, on => Title("showsDivider", on))),
            Ui.Setting("Collapse in Live Mode", Ui.Switch("Collapse in Live Mode", tile.Collapse is not null, on => Change("Collapse in Live Mode", t =>
            {
                if (on) t.Json["collapse"] = "down";
                else t.Json.Remove("collapse");
            }, All))),
            tile.Collapse is null ? null : Ui.Setting("Opens", Ui.Segments([("down", "Down", ""), ("up", "Up", "")], tile.Collapse,
                v => Change("Collapse in Live Mode", t => t.Json["collapse"] = v, All))));

        return Ui.Column(12, name, Appearance(tile, Change), SizeCard(tile), Spacing(tile, Change), TextFormatting(tile, Change), StyleButtons());
    }

    private delegate void ChangeTile(string name, Action<TileModel> change, SessionChange kind = SessionChange.Content);

    private static Border Appearance(TileModel tile, ChangeTile change)
    {
        var gradient = tile.Gradient;
        var border = tile.Border;
        string glow = tile.Json.Obj("glow")?.Str("strength") ?? "off";
        var ends = gradient?.Direction switch
        {
            "right" => ("Left", "Right"),
            "downRight" => ("Top Left", "Bottom Right"),
            "downLeft" => ("Top Right", "Bottom Left"),
            _ => ("Top", "Bottom"),
        };
        void Gradient(Action<JsonObject> edit, SessionChange kind = SessionChange.Content) =>
            change("Change Gradient", t => edit(t.Group("backgroundGradient")), kind);

        return Ui.Card("Tile Appearance",
            gradient is not null ? null : Ui.Setting("Background color", Ui.ColorWell("Background color", tile.BackgroundColor, false, c => change("Change Background Color", t => t.SetBackground(c)))),
            Ui.Setting("Gradient", Ui.Switch("Gradient background", gradient is not null, on => change("Change Gradient", t =>
            {
                if (!on)
                {
                    t.Json.Remove("backgroundGradient");
                    return;
                }
                var g = t.Group("backgroundGradient");
                g["startColor"] = RelayColor.Black.ToJson();
                g["endColor"] = new RelayColor(0.04, 0.52, 1, 0.28).ToJson();
                g["direction"] = "down";
            }, All))),
            gradient is not { } shown ? null : Ui.Setting("Direction", Ui.Row(6,
                Ui.Choice("Gradient direction", [("down", "Top to bottom"), ("right", "Left to right"), ("downRight", "Top left to bottom right"), ("downLeft", "Top right to bottom left")],
                    shown.Direction, v => Gradient(g => g["direction"] = v, All)),
                Ui.Glyph(Icons.Swap, "Swap gradient colors", () => Gradient(g =>
                {
                    g["startColor"] = shown.End.ToJson();
                    g["endColor"] = shown.Start.ToJson();
                }, All)))),
            gradient is not { } from ? null : Ui.Setting(ends.Item1, Ui.ColorWell($"Gradient {ends.Item1.ToLower()} color", from.Start, true, c => Gradient(g => g["startColor"] = c.ToJson()))),
            gradient is not { } to ? null : Ui.Setting(ends.Item2, Ui.ColorWell($"Gradient {ends.Item2.ToLower()} color", to.End, true, c => Gradient(g => g["endColor"] = c.ToJson()))),
            SliderRow("Opacity", tile.BackgroundOpacity * 100, 20, 100, 100, "%", v => change("Change Opacity", t => t.Json["backgroundOpacity"] = Math.Round(v) / 100)),
            SliderRow("Corner radius", tile.CornerRadius, 0, 40, 12, "pt", v => change("Change Corner Radius", t => t.CornerRadius = Math.Round(v))),
            Ui.Setting("Border", Ui.Switch("Tile border", border is not null, on => change("Change Border", t =>
            {
                if (on) t.Json["border"] = new JsonObject { ["color"] = RelayColor.White.Faded(0.35).ToJson(), ["width"] = 2.0 };
                else t.Json.Remove("border");
            }, All))),
            border is not { } line ? null : Ui.Setting("Border color", Ui.ColorWell("Border color", line.Color, true, c => change("Change Border", t => t.Group("border")["color"] = c.ToJson()))),
            border is not { } edge ? null : SliderRow("Border width", edge.Width, 1, 8, 2, "pt", v => change("Change Border", t => t.Group("border")["width"] = Math.Round(v))),
            Ui.Setting("Glow", Ui.Choice("Glow", [("off", "Off"), ("soft", "Soft"), ("medium", "Medium"), ("strong", "Strong")], glow, v => change("Change Glow", t =>
            {
                if (v == "off")
                {
                    t.Json.Remove("glow");
                    return;
                }
                var g = t.Group("glow");
                g["color"] ??= new RelayColor(0.04, 0.52, 1).ToJson();
                g["strength"] = v;
            }, All))),
            glow == "off" ? null : Ui.Setting("Glow color", Ui.ColorWell("Glow color",
                RelayColor.From(tile.Json.Obj("glow")?.Obj("color")) ?? RelayColor.White, true, c => change("Change Glow", t => t.Group("glow")["color"] = c.ToJson()))));
    }

    private Border SizeCard(TileModel tile)
    {
        void Resize(double width, double height) => session.PlaceSelectedTile(new(tile.X, tile.Y, width, height), "Resize Tile");
        return Ui.Card("Tile Size", Ui.Row(8,
            Ui.Text("Width"), Ui.Number("Tile width", tile.Width, TileModel.MinimumSize, 20000, v => Resize(v, tile.Height), 64),
            Ui.Text("Height"), Ui.Number("Tile height", tile.Height, TileModel.MinimumSize, 20000, v => Resize(tile.Width, v), 64),
            Ui.Text("pt", 11, 400, Ui.Secondary)));
    }

    private static readonly (string Name, double Edges, double Between)[] Presets = [("Compact", 0, 8), ("Regular", 12, 8), ("Roomy", 20, 16)];

    private static Border Spacing(TileModel tile, ChangeTile change)
    {
        double edges = tile.ContentPadding, between = tile.ModuleSpacing;
        string preset = Presets.FirstOrDefault(p => p.Edges == edges && p.Between == between).Name ?? "Custom";
        return Ui.Card("Module Appearance",
            Ui.Setting("Module layout", Ui.Segments([("vertical", "Vertical", ""), ("horizontal", "Horizontal", "")], tile.IsHorizontal ? "horizontal" : "vertical",
                v => change("Change Module Layout", t => t.Json["moduleLayout"] = v, All))),
            Ui.Setting("Spacing", Ui.Choice("Spacing", [("Compact", "Compact"), ("Regular", "Regular"), ("Roomy", "Roomy"), ("Custom", "Custom")], preset, v =>
            {
                if (Presets.FirstOrDefault(p => p.Name == v) is { Name: not null } chosen) change("Change Spacing", t =>
                {
                    t.Json["contentPadding"] = chosen.Edges;
                    t.Json["moduleSpacing"] = chosen.Between;
                }, All);
            })),
            SliderRow("Edges", edges, 0, 60, 0, "pt", v => change("Change Spacing", t => t.Json["contentPadding"] = Math.Round(v))),
            SliderRow("Between", between, 0, 60, 8, "pt", v => change("Change Spacing", t => t.Json["moduleSpacing"] = Math.Round(v))));
    }

    private static readonly (string, string)[] Weights =
        [("thin", "Thin"), ("light", "Light"), ("regular", "Regular"), ("medium", "Medium"), ("semibold", "Semibold"), ("bold", "Bold"), ("heavy", "Heavy"), ("black", "Black")];
    private static readonly (string, string)[] Capitals =
        [("normal", "Normal"), ("uppercase", "UPPERCASE"), ("lowercase", "lowercase"), ("titlecase", "Title Case")];

    private static Border AlignmentPicker(Justify value, Action<string> pick) => Ui.Segments(
        [("leading", Icons.AlignStart, "Left"), ("center", Icons.AlignCenter, "Center"), ("trailing", Icons.AlignEnd, "Right")],
        value switch { Justify.Center => "center", Justify.Trailing => "trailing", _ => "leading" }, pick);

    private static Border TextFormatting(TileModel tile, ChangeTile change)
    {
        void Text(string key, JsonNode value, SessionChange kind = SessionChange.Content) => change("Change Text Formatting", t => t.Json[key] = value, kind);
        return Ui.Card("Text Formatting",
            SliderRow("Font size", tile.TextFontSize ?? 24, 12, 120, 24, "pt", v => Text("textFontSize", Math.Round(v))),
            Ui.Setting("Font weight", Ui.Choice("Font weight", Weights, tile.Json.Str("textFontWeight") ?? "semibold", v => Text("textFontWeight", v))),
            Ui.Setting("Text color", Ui.ColorWell("Text color", tile.TextColor, true, c => Text("textColor", c.ToJson()))),
            Ui.Setting("Capitalization", Ui.Choice("Capitalization", Capitals, tile.TextCapitalization ?? "normal", v => Text("textCapitalization", v))),
            Ui.Setting("Alignment", AlignmentPicker(tile.TextJustification, v => Text("textJustification", v, All))),
            Ui.Setting("Vertical align", Ui.Segments(
                [("top", Icons.AlignTop, "Top"), ("center", Icons.AlignMiddle, "Middle"), ("bottom", Icons.AlignBottom, "Bottom")],
                tile.Json.Str("textVerticalAlignment") ?? "top", v => Text("textVerticalAlignment", v, All))),
            Ui.Wrapped("These settings apply to all text inside this tile's modules.", 11));
    }

    private Control StyleButtons()
    {
        var row = Ui.Row(8, Ui.Plain("Reset Style", session.ResetStyle), Ui.Plain("Set as Default Style", session.SetDefaultStyle));
        var column = Ui.Column(8, row);
        if (session.HasDefaultStyle) column.Children.Add(Ui.Plain("Clear Default Style", session.ClearDefaultStyle));
        column.Children.Add(Ui.Wrapped("Size, module layout and modules stay. Undo puts the style back.", 11));
        return column;
    }

    /// <summary>A slider with the number beside it and a button that puts the usual value back.</summary>
    internal static Grid SliderRow(string label, double value, double min, double max, double usual, string unit, Action<double> changed)
    {
        // A saved value past the slider's end stays as it is until the person moves the slider.
        (min, max) = (Math.Min(min, value), Math.Max(max, value));
        var slider = new Slider { Minimum = min, Maximum = max, Value = value, MinWidth = 60, VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetName(slider, label);
        bool typing = false;
        TextBox? number = null;
        number = Ui.Number(label, value, min, max, v =>
        {
            typing = true;
            slider.Value = v;
            typing = false;
            changed(v);
        }, 46);
        slider.PropertyChanged += (_, e) =>
        {
            if (e.Property != RangeBase.ValueProperty || typing) return;
            number.Text = Ui.Format(Math.Round(slider.Value));
            changed(slider.Value);
        };
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("104,*,46,16,24"), ColumnSpacing = 5 };
        Control[] cells = [Ui.Text(label), slider, number, Ui.Text(unit, 11, 400, Ui.Secondary), Ui.Glyph(Icons.Reset, $"Reset {label.ToLower()}", () => slider.Value = usual, size: 12)];
        for (int i = 0; i < cells.Length; i++)
        {
            Grid.SetColumn(cells[i], i);
            grid.Children.Add(cells[i]);
        }
        return grid;
    }
}

/// <summary>Copies a chosen picture into Relay's folder, no larger than it needs to be.</summary>
public static class ImageImport
{
    public const int MaxEdge = 1600;

    public static string Import(string source, string? folder = null)
    {
        folder ??= Path.Combine(AppSettings.Folder, "Images");
        using var stream = File.OpenRead(source);
        using var full = new Bitmap(stream);
        Directory.CreateDirectory(folder);
        string target = Path.Combine(folder, $"{Json.NewId()}.png");
        var size = full.PixelSize;
        double scale = Math.Min(1, (double)MaxEdge / Math.Max(size.Width, size.Height));
        if (scale < 1)
        {
            using var small = full.CreateScaledBitmap(new((int)(size.Width * scale), (int)(size.Height * scale)));
            small.Save(target, new PngBitmapEncoderOptions());
        }
        else full.Save(target, new PngBitmapEncoderOptions());
        return target;
    }
}
