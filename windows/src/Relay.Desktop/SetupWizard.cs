using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.VisualTree;
using Relay.Core.Gear;

namespace Relay.Desktop;

public enum SetupStep { Services, Devices, Build }

/// <summary>
/// The Setup Wizard: sign in to services, find devices, and build a dashboard from them. What's set up is saved as it
/// happens, and no dashboard exists until Create, so closing it loses nothing.
/// </summary>
public sealed class SetupWizard : UserControl
{
    /// <param name="Page">Makes a page of Settings, by its name.</param>
    public sealed record Actions(Func<string, Control> Page, Func<(double Width, double Height)> DisplaySize, Action<SetupPlan, string> Create, Action Close);

    private const double PreviewWidth = 300, PreviewHeight = 230;

    private readonly Gear gear;
    private readonly IMidiPorts midi;
    private readonly PlanningCenter planning;
    private readonly Online online;
    private readonly Actions actions;

    private readonly ContentControl rail = new() { VerticalContentAlignment = VerticalAlignment.Stretch }, content = new() { VerticalContentAlignment = VerticalAlignment.Stretch }, footer = new();
    private readonly StackPanel heading = Ui.Column(6);

    // What Build made up its mind about. It stays when going back a step.
    private readonly HashSet<string> left = [], starters = [];
    private string name = "Tab 1", size = "This Display";
    private bool isSeeded;

    // A page that's open in place of the step
    private (string Back, Control Page)? open;
    private GearSearch? search;
    private Action refresh = () => { };

    public SetupStep Step { get; private set; }

    public SetupWizard(Gear gear, IMidiPorts midi, PlanningCenter planning, Online online, Actions actions)
    {
        (this.gear, this.midi, this.planning, this.online, this.actions, Width, Height, Focusable) = (gear, midi, planning, online, actions, 860, 620, true);
        AutomationProperties.SetName(this, "Setup");
        heading.Margin = new(24, 26, 24, 18);
        var side = new Border { Width = 200, Padding = new(12, 20, 12, 16), Background = Ui.White(0.04), Child = rail };
        DockPanel.SetDock(side, Dock.Left);
        DockPanel.SetDock(heading, Dock.Top);
        var bottom = new Border { Child = footer, Padding = new(20, 12), BorderBrush = Ui.Hairline, BorderThickness = new(0, 1, 0, 0) };
        DockPanel.SetDock(bottom, Dock.Bottom);
        Content = new Border
        {
            CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), ClipToBounds = true,
            Child = new DockPanel { Children = { side, new DockPanel { Children = { heading, bottom, content } } } },
        };
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        gear.Connections.Changed += Changed;
        planning.Changed += Changed;
        online.Changed += Changed;
        if (open is null) Go(Step);
        else Changed();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        gear.Connections.Changed -= Changed;
        planning.Changed -= Changed;
        online.Changed -= Changed;
        EndSearch();
        base.OnDetachedFromVisualTree(e);
    }

    private void Changed() => Ui.DrawAfterPress(this, Draw);

    private void Draw()
    {
        DrawRail();
        DrawFooter();
        if (open is null) refresh();
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Handled) return;
        if (e is { Key: Key.OemOpenBrackets, KeyModifiers: KeyModifiers.Control })
        {
            if (open is not null) CloseOpen();
            else if (Step > 0) Go(Step - 1);
            else return;
        }
        // On an open page, Return belongs to what's being typed there.
        else if (e is { Key: Key.Enter, KeyModifiers: KeyModifiers.None } && open is null) Continue();
        else return;
        e.Handled = true;
    }

    // Steps

    public void Go(SetupStep step)
    {
        EndSearch();
        (Step, open) = (step, null);
        heading.Children.Clear();
        heading.Children.Add(Ui.Text(step switch { SetupStep.Services => "Connect your services", SetupStep.Devices => "Find your devices", _ => "Build your dashboard" }, 19, 700));
        heading.Children.Add(Ui.Wrapped(step switch
        {
            SetupStep.Services => "Sign in to the apps this PC should talk to. Skip any you don't use; they're in Settings later.",
            SetupStep.Devices => "Mixers and wireless receivers on this network. Devices you add are saved right away.",
            _ => "Pick what goes on it. You can move tiles and add more afterwards.",
        }, 13));
        switch (step)
        {
            case SetupStep.Services: ShowServices(); break;
            case SetupStep.Devices:
                search = new(gear);
                search.Updated += Changed;
                ShowDevices();
                search.Start();
                break;
            default: ShowBuild(); break;
        }
        Changed();
        // The button that was pressed may be gone, and keys go to what has the focus.
        if (!IsKeyboardFocusWithin) Focus();
    }

    private void Continue()
    {
        if (Step != SetupStep.Build) Go(Step + 1);
        else if (Plan is { Fits: true } plan) actions.Create(plan, name);
    }

    private void EndSearch()
    {
        if (search is not { } ending) return;
        search = null;
        ending.Updated -= Changed;
        ending.Dispose();
    }

    /// <summary>Shows a page of Settings in place, so the steps and buttons around it stay put.</summary>
    private void Open(string back, Control page)
    {
        search?.Stop();
        open = (back, page);
        var button = Ui.Button(Ui.Row(5, Ui.Icon(Icons.ChevronLeft, 12, Ui.Accent), Ui.Text(back, 12.5, 500, Ui.Accent)), CloseOpen, $"Back to {back.ToLowerInvariant()} (Ctrl+[)", 6);
        (button.HorizontalAlignment, button.Margin) = (HorizontalAlignment.Left, new(16, 0, 0, 6));
        AutomationProperties.SetName(button, $"Back to {back.ToLowerInvariant()}");
        var top = Ui.Column(0, button, Ui.Divider());
        DockPanel.SetDock(top, Dock.Top);
        content.Content = new DockPanel { Children = { top, page } };
        Changed();
        if (!IsKeyboardFocusWithin) Focus();
    }

    private void CloseOpen()
    {
        open = null;
        // A scan that was on goes no further, as on the Mac. What it found is still there.
        if (Step == SetupStep.Services) ShowServices();
        else if (Step == SetupStep.Devices) ShowDevices();
        else ShowBuild();
        Changed();
        if (!IsKeyboardFocusWithin) Focus();
    }

    // Around the step

    private string Summary(SetupStep step)
    {
        switch (step)
        {
            case SetupStep.Services: return $"{Services.Count(s => s.IsDone)} of {Services.Length} connected";
            case SetupStep.Devices:
                int devices = gear.Connections.Devices.Count;
                return devices switch { 0 => "Mixers and wireless receivers", 1 => "1 device added", _ => $"{devices} devices added" };
            default:
                int tiles = Plan.Picked.Count;
                return tiles == 0 ? "Tiles and canvas size" : $"{(tiles == 1 ? "1 tile" : $"{tiles} tiles")} · {size}";
        }
    }

    private void DrawRail()
    {
        var logo = new Image { Source = new Bitmap(AssetLoader.Open(new Uri("avares://Relay/Assets/relay.png"))), Width = 32, Height = 32 };
        var steps = Ui.Column(0, new Border { Child = Ui.Row(10, logo, Ui.Text("Setup", 16, 600)), Margin = new(4, 0, 0, 20) });
        foreach (var step in Enum.GetValues<SetupStep>())
        {
            bool isDone = step < Step, isOn = step == Step, isLast = step == SetupStep.Build;
            var number = new Border
            {
                Width = 24, Height = 24, CornerRadius = new(12), Background = step > Step ? Ui.Fill : Ui.Accent,
                Child = Centered(isDone ? Ui.Icon(Icons.Check, 13, Brushes.White) : Ui.Text($"{(int)step + 1}", 11, 600, isOn ? Brushes.White : Ui.Secondary)),
            };
            var marker = new Panel { Width = 32, Height = 32, Children = { number } };
            if (isOn) marker.Children.Add(new Border { CornerRadius = new(16), BorderBrush = new SolidColorBrush(Ui.AccentColor, 0.35), BorderThickness = new(3) });
            var line = new Border { Width = 2, Background = isDone ? new SolidColorBrush(Ui.AccentColor, 0.5) : Ui.Hairline, Margin = new(0, -1, 0, -1), HorizontalAlignment = HorizontalAlignment.Center, IsVisible = !isLast };
            DockPanel.SetDock(marker, Dock.Top);
            string summary = Summary(step);
            var words = Ui.Column(2, Ui.Text(step.ToString(), 12.5, isOn ? 600 : 500, step > Step ? Ui.Secondary : Ui.Primary), Ui.Wrapped(summary, 11));
            words.Margin = new(0, 7, 0, isLast ? 7 : 12);
            var row = new Grid { ColumnDefinitions = new("32,*"), ColumnSpacing = 6, Children = { new DockPanel { Children = { marker, line } }, words } };
            Grid.SetColumn(words, 1);
            var button = Ui.Button(row, () => Go(step), $"Go to {step}", 8);
            (button.Padding, button.HorizontalAlignment, button.HorizontalContentAlignment) = (default, HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
            AutomationProperties.SetName(button, $"Step {(int)step + 1}, {step}, {summary}");
            AutomationProperties.SetItemStatus(button, isOn ? "Selected" : "");
            steps.Children.Add(button);
        }
        Keep(rail, steps);
    }

    private void DrawFooter()
    {
        var close = Ui.Plain("Close", actions.Close);
        ToolTip.SetTip(close, "Close setup. Services and devices you set up are kept.");
        var end = Ui.Row(8);
        if (Step > 0)
        {
            var back = Ui.Plain("Back", () => Go(Step - 1));
            ToolTip.SetTip(back, "Back (Ctrl+[)");
            end.Children.Add(back);
        }
        var next = Ui.Prominent(Step == SetupStep.Build ? "Create Dashboard" : "Continue", Continue);
        if (Step == SetupStep.Build)
        {
            next.IsEnabled = Plan.Fits;
            ToolTip.SetTip(next, next.IsEnabled ? "Create the dashboard and close setup" : "Too many tiles for this canvas size");
            ToolTip.SetShowOnDisabled(next, true);
        }
        end.Children.Add(next);
        Keep(footer, Ui.Split(Ui.Row(0, close), end));
    }

    /// <summary>Draws something again and gives the keyboard back to the same button, so it can be used without a mouse.</summary>
    private static void Keep(ContentControl place, Control drawn)
    {
        var focused = place.IsKeyboardFocusWithin ? TopLevel.GetTopLevel(place)?.FocusManager?.GetFocusedElement() as Button : null;
        string? named = focused is null ? null : Name(focused);
        bool byKeyboard = focused?.Classes.Contains(":focus-visible") == true;
        place.Content = drawn;
        if (named is null) return;
        place.UpdateLayout();
        place.GetVisualDescendants().OfType<Button>().FirstOrDefault(b => Name(b) == named)?.Focus(byKeyboard ? NavigationMethod.Tab : NavigationMethod.Unspecified);

        static string? Name(Button b) => AutomationProperties.GetName(b) ?? (b.Content as TextBlock)?.Text;
    }

    // Services

    private readonly record struct Service(string Name, string Subtitle, string Icon, Color Tint, string Action, string Done, bool IsDone);

    /// <summary>From what's saved here. Nothing is asked over the network for this.</summary>
    private Service[] Services =>
    [
        new("Planning Center", "Service plans, rundowns and team schedules", Icons.Calendar, SetupColors.PlanningCenter, "Sign in", "Signed in", planning.IsSignedIn),
        new("ProPresenter", "Slides and media playback", Icons.Slides, SetupColors.ProPresenter, "Set up", "Host set", gear.Connections.ProPresenter.Any(p => p.Endpoint.Host.Trim().Length > 0)),
        new("Live Stream", "Stream status and controls", Icons.Broadcast, SetupColors.LiveStream, "Sign in", "Signed in", online.YouTube.IsSignedIn),
    ];

    private void ShowServices()
    {
        var place = new ContentControl();
        content.Content = Scrolling(place, 24);
        refresh = () =>
        {
            var cards = Ui.Column(10);
            foreach (var service in Services)
            {
                var words = Ui.Column(2, Ui.Text(service.Name, 14, 600), Ui.Text(service.Subtitle, 12.5, 400, Ui.Secondary));
                Control state = service.IsDone ? Pill(service.Done) : new Border
                {
                    CornerRadius = new(99), Padding = new(10, 5), Background = new SolidColorBrush(Ui.AccentColor, 0.12), VerticalAlignment = VerticalAlignment.Center,
                    Child = Ui.Row(3, Ui.Text(service.Action, 11, 600, Ui.Accent), Ui.Icon(Icons.ChevronRight, 11, Ui.Accent)),
                };
                var card = CardButton(Ui.Split(Ui.Row(14, Tile(service.Icon, service.Tint, 40), words), state), () => Open("Services", actions.Page(service.Name)), 12);
                card.Padding = new(14);
                AutomationProperties.SetName(card, service.Name);
                AutomationProperties.SetItemStatus(card, service.IsDone ? service.Done : "Not set up");
                AutomationProperties.SetHelpText(card, $"Opens {service.Name} settings");
                cards.Children.Add(card);
            }
            Keep(place, cards);
        };
    }

    // Devices

    private void ShowDevices()
    {
        var place = new ContentControl();
        // The buttons above the list stay while it scrolls.
        var status = new ContentControl { Margin = new(24, 0, 24, 12) };
        var note = Ui.Wrapped(GearSearch.CannotFind + " Add these by IP.", 11);
        note.Margin = new(24, 0, 24, 16);
        DockPanel.SetDock(status, Dock.Top);
        DockPanel.SetDock(note, Dock.Bottom);
        content.Content = new DockPanel { Children = { status, note, Scrolling(place, 24) } };
        refresh = () =>
        {
            if (search is not { } scan) return;
            var found = scan.Found;
            var added = found.Where(f => f.Match.IsNew).Select(f => f.Device).ToList();
            var top = Ui.Column(12, Ui.Split(Ui.Text(
                scan.IsRunning ? found.Count == 0 ? "Scanning this network…" : $"Scanning… found {found.Count} so far" : found.Count switch { 0 => "", 1 => "Found 1 device", _ => $"Found {found.Count} devices" }, 13, 400, Ui.Secondary), Buttons()));
            top.MinHeight = 28;
            if (scan.Problem is { } problem) top.Children.Add(Ui.Row(6, Ui.Icon(Icons.Warning, 13, Orange), Ui.Text(problem, 11, 400, Orange)));
            Keep(status, top);

            if (found.Count == 0)
            {
                Keep(place, scan.IsRunning ? Waiting() : Nothing());
                return;
            }
            var list = Ui.Column(14);
            foreach (var (title, group) in new[] { ("Consoles", found.Where(f => !SetupColors.IsWireless(f.Device.Kind)).ToList()), ("Wireless", found.Where(f => SetupColors.IsWireless(f.Device.Kind)).ToList()) })
            {
                if (group.Count == 0) continue;
                var count = new Border { Child = Ui.Text($"{group.Count}", 11, 600, Ui.Secondary), Background = Ui.Fill, CornerRadius = new(99), Padding = new(6, 1), VerticalAlignment = VerticalAlignment.Center };
                list.Children.Add(Ui.Column(6, Ui.Row(6, Ui.Text(title, 12.5, 600, Ui.Secondary), count), Grouped(group.Select(f => Device(f.Device, f.Match)))));
            }
            Keep(place, list);

            StackPanel Buttons()
            {
                var row = Ui.Row(8);
                if (!scan.IsRunning && added.Count > 1) row.Children.Add(Ui.Plain("Add All", () => scan.Save(added)));
                if (found.Count == 0 && !scan.IsRunning) return row;
                row.Children.Add(Ui.Plain("Scan Again", scan.Start, enabled: !scan.IsRunning));
                row.Children.Add(Ui.Plain("Add by IP…", AddByAddress));
                return row;
            }
        };
    }

    private Control Device(FoundDevice device, ScanMatch match)
    {
        Control end;
        if (match.IsAdded) end = Pill("Added");
        else
        {
            var add = Ui.Plain(match.HasMoved ? "Update IP" : "Add", () => search?.Save([device]));
            AutomationProperties.SetName(add, match.HasMoved ? $"Update {device.Name} to its new IP address" : $"Add {device.Name}");
            end = add;
        }
        return Row(GearIcon(device.Kind), SetupColors.Device(device.Kind), device.Name, $"{GearSearch.KindName(device)} · {device.Endpoint.Host}{(match.HasMoved ? $" · was {match.OldHost}" : "")}", end);
    }

    private static string GearIcon(string kind) => SetupColors.IsWireless(kind) ? Icons.Wireless : kind == DeviceProfile.Klang ? Icons.Headphones : Icons.Sliders;

    private void AddByAddress() => Open("Devices", new DeviceSettingsPage(gear, midi, CloseOpen));

    private StackPanel Nothing()
    {
        var words = Ui.Wrapped("Check that this PC is on the same network as your mixers and receivers, then scan again.", 13);
        (words.TextAlignment, words.MaxWidth) = (TextAlignment.Center, 380);
        var all = Ui.Column(10, Ui.Icon(Icons.CloudOff, 34, Ui.Secondary), Ui.Text("No devices found", 16, 700), words, Ui.Row(8, Ui.Plain("Scan Again", () => search?.Start()), Ui.Plain("Add by IP…", AddByAddress)));
        foreach (var part in all.Children) part.HorizontalAlignment = HorizontalAlignment.Center;
        all.Margin = new(0, 60, 0, 0);
        return all;
    }

    /// <summary>Rows shaped like results, until the first one comes in.</summary>
    private static Border Waiting()
    {
        static Border Bar(double width, double height, double radius) => new() { Width = width, Height = height, CornerRadius = new(radius), Background = Ui.White(0.07), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center };
        var rows = Grouped(new[] { (150, 210), (120, 180), (170, 160) }.Select(w => (Control)new Border
        {
            Padding = new(12, 10), Child = Ui.Split(Ui.Row(12, Bar(32, 32, 9), Ui.Column(6, Bar(w.Item1, 9, 4.5), Bar(w.Item2, 7, 3.5))), Bar(44, 20, 10)),
        }));
        AutomationProperties.SetName(rows, "Scanning");
        return rows;
    }

    // Build

    private (double Width, double Height) Canvas => size switch { "HD" => (1920, 1080), "4K" => (3840, 2160), _ => actions.DisplaySize() };
    private SetupPlan Plan => new(gear.Connections, left, starters, Canvas);

    private void ShowBuild()
    {
        if (!isSeeded && planning.IsSignedIn) starters.Add("pcoRundown");
        isSeeded = true;

        ContentControl tiles = new(), preview = new() { HorizontalAlignment = HorizontalAlignment.Center }, sizes = new();
        var title = Ui.Field("Tab name", name, text => name = text, "Tab 1");
        var right = Ui.Column(14, Ui.Column(4, Ui.Text("Tab name", 11, 400, Ui.Secondary), title), preview, sizes);
        var both = new Grid { ColumnDefinitions = new("290,*"), ColumnSpacing = 20, Margin = new(24, 0, 24, 0), Children = { Scrolling(tiles, 0), right } };
        Grid.SetColumn(right, 1);
        content.Content = both;
        refresh = () =>
        {
            var plan = Plan;
            Keep(tiles, TileList(plan));
            preview.Content = Preview(plan);
            Keep(sizes, Sizes());
        };
    }

    private void Toggle(HashSet<string> set, string key)
    {
        if (!set.Remove(key)) set.Add(key);
        Changed();
    }

    private StackPanel TileList(SetupPlan plan)
    {
        var list = Ui.Column(8, Ui.Text("From your setup", 12.5, 600, Ui.Secondary));
        // Room for the scroll bar.
        list.Margin = new(0, 0, 10, 0);
        if (plan.FromSetup.Count == 0) list.Children.Add(Ui.Wrapped("Wireless receivers and audio inputs you set up get a tile here.", 11));
        else
            list.Children.Add(Grouped(plan.FromSetup.Select(tile =>
            {
                bool on = plan.Picked.Contains(tile);
                var row = Ui.Button(Row(tile.Icon, tile.Tint, tile.Title, tile.Subtitle, Ui.Icon(on ? Icons.SquareCheck : Icons.Square, 16, on ? Ui.Accent : Ui.Secondary)), () => Toggle(left, tile.Key), null, 0);
                (row.Padding, row.HorizontalAlignment, row.HorizontalContentAlignment) = (default, HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
                Checked(row, tile.Title, on);
                return (Control)row;
            })));
        if (plan.WithoutTile > 0)
            list.Children.Add(Ui.Wrapped($"{(plan.WithoutTile == 1 ? "1 console is" : $"{plan.WithoutTile} consoles are")} saved for Automation. Consoles don't get a tile.", 11));
        var mic = Ui.Button(Ui.Text("Add a Measurement Mic…", 11, 500, Ui.Accent), () => Open("Build", actions.Page("Audio Inputs")), "Set up an audio input for a real-time analyzer tile", 6);
        AutomationProperties.SetName(mic, "Add a Measurement Mic…");
        (mic.Padding, mic.HorizontalAlignment) = (new(0, 3), HorizontalAlignment.Left);
        list.Children.Add(mic);

        var heading = Ui.Text("Starter tiles", 12.5, 600, Ui.Secondary);
        heading.Margin = new(0, 10, 0, 0);
        list.Children.Add(heading);
        var grid = new UniformGrid { Columns = 2, ColumnSpacing = 8, RowSpacing = 8, Margin = new(0, 0, 0, 16) };
        foreach (var tile in plan.Starters)
        {
            bool on = plan.Picked.Contains(tile);
            var detail = Ui.Text(tile.Subtitle, 11, 400, Ui.Secondary);
            detail.TextTrimming = TextTrimming.CharacterEllipsis;
            var words = Ui.Wrapped(tile.Title, 13, Ui.Primary);
            words.FontWeight = FontWeight.SemiBold;
            var check = Ui.Icon(on ? Icons.CheckCircle : Icons.Record, 16, on ? Ui.Accent : Ui.Tertiary);
            check.VerticalAlignment = VerticalAlignment.Top;
            var card = CardButton(Ui.Column(8, Ui.Split(Tile(tile.Icon, tile.Tint, 28), check), Ui.Column(1, words, detail)), () => Toggle(starters, tile.Key["starter:".Length..]), 10, on);
            (card.VerticalAlignment, card.VerticalContentAlignment) = (VerticalAlignment.Stretch, VerticalAlignment.Top);
            ToolTip.SetTip(card, tile.Subtitle);
            Checked(card, tile.Title, on);
            grid.Children.Add(card);
        }
        list.Children.Add(grid);
        return list;
    }

    private static void Checked(Button button, string title, bool on)
    {
        AutomationProperties.SetName(button, title);
        AutomationProperties.SetItemStatus(button, on ? "Checked" : "Unchecked");
    }

    /// <summary>The canvas in small, with each tile where Create puts it.</summary>
    private static Border Preview(SetupPlan plan)
    {
        double scale = Math.Min(PreviewWidth / plan.Width, PreviewHeight / plan.Height);
        var canvas = new Canvas();
        foreach (var (tile, place) in plan.Fits ? plan.Picked.Zip(plan.Places) : [])
        {
            var color = new SolidColorBrush(tile.Tint);
            var words = Ui.Wrapped(tile.Title, 10, color);
            (words.TextAlignment, words.MaxLines, words.TextTrimming, words.FontWeight) = (TextAlignment.Center, 2, TextTrimming.CharacterEllipsis, FontWeight.Medium);
            var icon = Ui.Icon(tile.Icon, 13, color);
            icon.HorizontalAlignment = HorizontalAlignment.Center;
            double width = Math.Max(8, place.Width * scale - 4), height = Math.Max(8, place.Height * scale - 4);
            var ghost = new Border
            {
                Width = width, Height = height, CornerRadius = new(6), ClipToBounds = true, Background = new SolidColorBrush(tile.Tint, 0.16), BorderBrush = new SolidColorBrush(tile.Tint, 0.5), BorderThickness = new(1),
                // A small one has room for its icon only.
                Child = Centered(height >= 44 && width >= 40 ? Ui.Column(3, icon, words) : icon),
            };
            Avalonia.Controls.Canvas.SetLeft(ghost, place.X * scale + 1);
            Avalonia.Controls.Canvas.SetTop(ghost, place.Y * scale + 1);
            canvas.Children.Add(ghost);
        }
        var layers = new Panel { Children = { new Paper(), canvas } };
        if (plan.Picked.Count == 0)
        {
            var hint = Ui.Column(6, Ui.Icon(Icons.Grid, 22, Ui.Tertiary), Ui.Text("Pick tiles to see them here.", 13, 400, Ui.Secondary));
            hint.Children[0].HorizontalAlignment = HorizontalAlignment.Center;
            layers.Children.Add(Centered(hint));
        }
        else if (!plan.Fits)
        {
            var words = Ui.Wrapped("Too many tiles for this canvas. Pick fewer, or a larger size.", 13, Orange);
            words.TextAlignment = TextAlignment.Center;
            layers.Children.Add(Centered(new Border { Child = words, Padding = new(10), Margin = new(12), CornerRadius = new(8), Background = Ui.Panel }));
        }
        var box = new Border
        {
            Width = plan.Width * scale, Height = plan.Height * scale, CornerRadius = new(10), BorderBrush = Ui.Hairline, BorderThickness = new(1), ClipToBounds = true, Child = layers,
        };
        AutomationProperties.SetName(box, plan.Picked.Count == 0 ? "Preview: no tiles picked" : plan.Fits ? "Preview: " + string.Join(", ", plan.Picked.Select(t => t.Title)) : "Preview: too many tiles for this canvas size");
        return box;
    }

    private sealed class Paper : Control
    {
        public override void Render(DrawingContext to)
        {
            to.FillRectangle(Ui.White(0.03), new(Bounds.Size));
            var pen = new Pen(Ui.White(0.05));
            for (double x = 14.5; x < Bounds.Width; x += 14) to.DrawLine(pen, new(x, 0), new(x, Bounds.Height));
            for (double y = 14.5; y < Bounds.Height; y += 14) to.DrawLine(pen, new(0, y), new(Bounds.Width, y));
        }
    }

    private StackPanel Sizes()
    {
        var row = new UniformGrid { Rows = 1, ColumnSpacing = 10 };
        foreach (var (title, canvas) in new[] { ("This Display", actions.DisplaySize()), ("HD", (1920, 1080)), ("4K", (3840, 2160)) })
        {
            var tile = HomeView.SizeTile(title, canvas, size == title, () => { size = title; Changed(); });
            (tile.Width, tile.HorizontalAlignment, tile.Padding) = (double.NaN, HorizontalAlignment.Stretch, new(4, 8));
            AutomationProperties.SetName(tile, $"{title}, {canvas.Item1:0} by {canvas.Item2:0}");
            AutomationProperties.SetItemStatus(tile, size == title ? "Selected" : "");
            row.Children.Add(tile);
        }
        return Ui.Column(6, Ui.Text("Canvas size", 11, 400, Ui.Secondary), row, Ui.Text("Change it later with Canvas Size…", 11, 400, Ui.Secondary));
    }

    // Pieces

    private static IBrush Orange => Ui.Orange;

    private static T Centered<T>(T control) where T : Control
    {
        (control.HorizontalAlignment, control.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        return control;
    }

    /// <summary>A list that stays where it's scrolled to when what's in it is drawn again.</summary>
    private static ScrollViewer Scrolling(ContentControl place, double sides)
    {
        place.Margin = new(sides, 0, sides, sides > 0 ? 16 : 0);
        return new() { Content = place, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    }

    internal static Border Tile(string icon, Color tint, double size) => new()
    {
        Width = size, Height = size, CornerRadius = new(size * 0.28), Background = new SolidColorBrush(tint, 0.16), BorderBrush = new SolidColorBrush(tint, 0.22), BorderThickness = new(1),
        VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Left, Child = Centered(Ui.Icon(icon, size * 0.5, new SolidColorBrush(tint))),
    };

    private static Border Pill(string text) => new()
    {
        CornerRadius = new(99), Padding = new(8, 3), Background = new SolidColorBrush(((ISolidColorBrush)Ui.Green).Color, 0.14), VerticalAlignment = VerticalAlignment.Center,
        Child = Ui.Row(4, Ui.Icon(Icons.Check, 11, Ui.Green), Ui.Text(text, 11, 500, Ui.Green)),
    };

    private static Border Row(string icon, Color tint, string title, string subtitle, Control end)
    {
        var name = Ui.Text(title, 13, 600);
        var detail = Ui.Wrapped(subtitle, 11);
        (name.TextTrimming, detail.MaxLines) = (TextTrimming.CharacterEllipsis, 2);
        var row = new Grid { ColumnDefinitions = new("Auto,*,Auto"), ColumnSpacing = 12, Children = { Tile(icon, tint, 30), Ui.Column(1, name, detail), end } };
        end.VerticalAlignment = VerticalAlignment.Center;
        row.Children[1].VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(row.Children[1], 1);
        Grid.SetColumn(end, 2);
        return new Border { Child = row, Padding = new(12, 9), MinHeight = 48 };
    }

    /// <summary>Rows that share one card, with lines between them.</summary>
    private static Border Grouped(IEnumerable<Control> rows)
    {
        var all = Ui.Column(0);
        foreach (var row in rows)
        {
            if (all.Children.Count > 0)
            {
                var line = Ui.Divider();
                line.Margin = new(54, 0, 0, 0);
                all.Children.Add(line);
            }
            all.Children.Add(row);
        }
        return new Border { Child = all, CornerRadius = new(12), Background = Ui.White(0.04), BorderBrush = Ui.Hairline, BorderThickness = new(1), ClipToBounds = true };
    }

    private static Button CardButton(Control content, Action action, double radius, bool isSelected = false)
    {
        var card = Ui.Button(content, action, null, radius, isSelected ? new SolidColorBrush(Ui.AccentColor, 0.10) : Ui.White(0.04));
        (card.Padding, card.BorderBrush, card.BorderThickness) = (new(10), isSelected ? Ui.Accent : Ui.Hairline, new(isSelected ? 2 : 1));
        (card.HorizontalAlignment, card.HorizontalContentAlignment) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch);
        return card;
    }

    /// <summary>The steps in a row, for Home: "1 Services  2 Devices  3 Build".</summary>
    public static StackPanel Chips()
    {
        var row = Ui.Row(12);
        foreach (var step in Enum.GetValues<SetupStep>())
            row.Children.Add(Ui.Row(5, new Border { Width = 16, Height = 16, CornerRadius = new(8), Background = Ui.White(0.1), Child = Centered(Ui.Text($"{(int)step + 1}", 10, 600)) }, Ui.Text(step.ToString(), 11)));
        AutomationProperties.SetName(row, "Steps: Services, Devices, Build");
        return row;
    }
}
