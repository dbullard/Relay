using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Home: start a dashboard or reopen a recent one.</summary>
public sealed class HomeView : Border
{
    public sealed record Actions(
        Action<double, double> New, Action MoreSizes, Action Setup, Action OpenFile, Action<string> OpenRecent, Action Quit, Action? Close,
        Func<(double Width, double Height)> DisplaySize);

    private readonly AppSettings settings;
    private readonly Actions actions;
    private readonly WrapPanel recents = new();
    private readonly Border side = new() { Width = 200, Background = Ui.White(0.04) };
    private bool newestFirst = true;
    private string filter = "";

    public HomeView(AppSettings settings, Actions actions)
    {
        (this.settings, this.actions) = (settings, actions);
        (Width, Height, CornerRadius, Background, BorderBrush, BorderThickness, ClipToBounds) =
            (820, 520, new(14), Ui.Solid, Ui.Hairline, new(1), true);
        DockPanel.SetDock(side, Dock.Left);
        BuildSide();
        var layers = new Panel { Children = { new DockPanel { Children = { side, settings.Recents.Count == 0 ? Start() : Recent() } } } };
        if (actions.Close is { } close)
        {
            var x = Ui.Disc(Icons.Close, "Close Home", close, size: 24);
            (x.HorizontalAlignment, x.VerticalAlignment, x.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new(10));
            layers.Children.Add(x);
        }
        Child = layers;
    }

    private static Button SideButton(string icon, string text, Action action, IBrush? background, int weight = 400, IBrush? color = null)
    {
        var button = Ui.Button(Ui.Row(9, Ui.Icon(icon, 14, color), Ui.Text(text, 12.5, weight, color)), action, null, 8, background);
        (button.HorizontalAlignment, button.HorizontalContentAlignment, button.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(12, 7));
        AutomationProperties.SetName(button, text);
        return button;
    }

    private void BuildSide()
    {
        var logo = new Image { Source = new Bitmap(AssetLoader.Open(new Uri("avares://Relay/Assets/relay.png"))), Width = 34, Height = 34 };
        var top = Ui.Column(6,
            new Border { Child = Ui.Row(10, logo, Ui.Text("Relay", 16, 600)), Margin = new(4, 8, 0, 10) },
            SideButton(Icons.Plus, "New Dashboard…", actions.MoreSizes, Ui.Accent, 600, Brushes.White),
            SideButton(Icons.OpenFile, "Open File…", actions.OpenFile, Ui.Fill),
            new Border { Child = Ui.Divider(), Margin = new(0, 8) },
            SideButton(Icons.Home, "Home", () => { }, Ui.Fill));
        DockPanel.SetDock(top, Dock.Top);
        var bottom = Ui.Column(8);
        if (settings.StartupFile is { } startup)
        {
            var name = Ui.Text(Path.GetFileNameWithoutExtension(startup), 11);
            name.TextTrimming = TextTrimming.CharacterEllipsis;
            var chip = Ui.Split(Ui.Row(7, Ui.Icon(Icons.Pin, 11, Ui.Accent), Ui.Column(1, Ui.Text("Opens at launch", 10, 400, Ui.Secondary), name)),
                Ui.Glyph(Icons.Close, "Don’t open a dashboard at launch", () => Pin(null), size: 9));
            bottom.Children.Add(new Border { Child = chip, Background = Ui.Fill, CornerRadius = new(8), Padding = new(8, 4, 4, 4) });
        }
        bottom.Children.Add(SideButton(Icons.Power, "Quit Relay", actions.Quit, null, color: Ui.Secondary));
        bottom.VerticalAlignment = VerticalAlignment.Bottom;
        side.Child = new DockPanel { Margin = new(12), Children = { top, bottom } };
    }

    private void Pin(string? path)
    {
        settings.StartupFile = path;
        settings.Save();
        BuildSide();
        RefreshRecents();
    }

    // Nothing recent: offer a blank canvas

    private Control Start()
    {
        var display = actions.DisplaySize();
        var sizes = Ui.Row(12,
            SizeTile("This Display", display, true),
            SizeTile("HD", (1920, 1080), false),
            SizeTile("4K", (3840, 2160), false),
            SizeTile("More Sizes…", null, false));
        var intro = Ui.Wrapped("A dashboard is a canvas of tiles sized for one display: rundowns, clocks, wireless mic status, captions.", 13);
        (intro.MaxWidth, intro.HorizontalAlignment) = (460, HorizontalAlignment.Left);
        return new Border
        {
            Padding = new(28, 30), Child = Ui.Column(22,
                Ui.Column(6, Ui.Text("Start a dashboard", 19, 700), intro),
                Ui.Column(8, Ui.Text("Blank canvas", 12, 600, Ui.Secondary), sizes),
                Ui.Column(8, Ui.Text("Guided", 12, 600, Ui.Secondary), Guided())),
        };
    }

    private Border Guided()
    {
        var words = Ui.Column(10, Ui.Wrapped("The Setup Wizard builds a dashboard from what you connect. Every step is optional.", 12.5), Ui.Split(SetupWizard.Chips(), Ui.Plain("Start Setup…", actions.Setup)));
        return new Border { Child = words, Padding = new(14), CornerRadius = new(12), Background = Ui.White(0.04), BorderBrush = Ui.White(0.08), BorderThickness = new(1) };
    }

    private Button SizeTile(string title, (double Width, double Height)? size, bool recommended)
    {
        var tile = SizeTile(title, size, recommended, () => { if (size is { } chosen) actions.New(chosen.Width, chosen.Height); else actions.MoreSizes(); });
        AutomationProperties.SetName(tile, $"New {title} dashboard");
        return tile;
    }

    /// <summary>A canvas size to click, drawn in its shape.</summary>
    internal static Button SizeTile(string title, (double Width, double Height)? size, bool recommended, Action pick)
    {
        Control picture;
        if (size is { } s)
        {
            double scale = Math.Min(72 / s.Width, 46 / s.Height);
            picture = new Border
            {
                Width = s.Width * scale, Height = s.Height * scale, CornerRadius = new(4), BorderThickness = new(1.5), Background = Ui.Fill,
                BorderBrush = recommended ? Ui.Accent : Ui.White(0.4),
            };
        }
        else picture = Ui.Icon(Icons.Grid, 24, Ui.Secondary);
        var name = Ui.Text(title, 12.5, 600);
        var detail = Ui.Text(size is { } d ? $"{d.Width:0} × {d.Height:0}" : "All presets", 11, 400, Ui.Secondary);
        foreach (var c in new Control[] { picture, name, detail }) c.HorizontalAlignment = HorizontalAlignment.Center;
        var button = Ui.Button(Ui.Column(4, new Panel { Height = 56, Children = { picture } }, name, detail),
            pick, null, 10,
            recommended ? new SolidColorBrush(Ui.AccentColor, 0.14) : Ui.White(0.05));
        (button.Width, button.Padding, button.BorderThickness, button.BorderBrush) =
            (126, new(8, 10), new(1), recommended ? new SolidColorBrush(Ui.AccentColor, 0.5) : Ui.Hairline);
        return button;
    }

    // Recent dashboards

    private DockPanel Recent()
    {
        var search = Ui.Field("Filter recent dashboards", "", v => { filter = v; RefreshRecents(); }, "Filter");
        search.Width = 168;
        search.InnerLeftContent = new Border { Child = Ui.Icon(Icons.Search, 11, Ui.Secondary), Padding = new(8, 0, 0, 0) };
        var sort = Ui.Choice("Sort order", [(true, "Recently Opened"), (false, "Least Recently Opened")], newestFirst, v => { newestFirst = v; RefreshRecents(); });
        var bar = Ui.Split(Ui.Row(8, Ui.Text("Recent", 16, 700), Ui.Text($"{settings.Recents.Count}", 12, 400, Ui.Tertiary)), Ui.Row(10, sort, search));
        bar.Margin = new(24, 16, actions.Close is null ? 20 : 48, 10);
        DockPanel.SetDock(bar, Dock.Top);
        var hint = Ui.Text("Right-click a file to set it as always-open on launch", 11, 400, Ui.Tertiary);
        hint.Margin = new(24, 0, 24, 16);
        RefreshRecents();
        return new DockPanel
        {
            Children = { bar, new ScrollViewer { Content = Ui.Column(8, new Border { Child = recents, Padding = new(16, 0) }, hint) } },
        };
    }

    private void RefreshRecents()
    {
        recents.Children.Clear();
        var paths = newestFirst ? settings.Recents.ToList() : settings.Recents.AsEnumerable().Reverse().ToList();
        foreach (string path in paths)
        {
            string name = Path.GetFileNameWithoutExtension(path);
            if (name.Contains(filter.Trim(), StringComparison.CurrentCultureIgnoreCase)) recents.Children.Add(FileCard(path, name));
        }
        if (recents.Children.Count == 0) recents.Children.Add(new Border { Padding = new(8), Child = Ui.Text($"No dashboards match “{filter.Trim()}”", 13, 400, Ui.Secondary) });
    }

    private Button FileCard(string path, string name)
    {
        var title = Ui.Text(name, 12.5, 600);
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var detail = Ui.Text("", 10.5, 400, Ui.Secondary);
        var picture = new Panel { Height = 104, Background = Ui.White(0.05), ClipToBounds = true };
        bool pinned = string.Equals(settings.StartupFile, path, StringComparison.OrdinalIgnoreCase);
        LoadPreview(path, picture, detail);
        if (pinned) picture.Children.Add(new Border
        {
            Child = Ui.Row(4, Ui.Icon(Icons.Pin, 9, Brushes.White), Ui.Text("Opens at Launch", 9.5, 600, Brushes.White)), Background = Ui.Accent,
            CornerRadius = new(9), Padding = new(6, 3), Margin = new(6), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top,
        });
        var card = Ui.Button(Ui.Column(8, new Border { Child = picture, CornerRadius = new(6), ClipToBounds = true }, Ui.Column(2, title, detail)),
            () => actions.OpenRecent(path), null, 12, Ui.White(0.045));
        (card.Width, card.Margin, card.Padding, card.BorderBrush, card.BorderThickness, card.HorizontalContentAlignment) =
            (178, new(8), new(6, 6, 6, 10), Ui.White(0.08), new(1), HorizontalAlignment.Stretch);
        AutomationProperties.SetName(card, name);
        MenuItem Item(string text, Action action)
        {
            var item = new MenuItem { Header = text };
            item.Click += (_, _) => action();
            return item;
        }
        card.ContextMenu = new ContextMenu
        {
            Items =
            {
                Item("Open", () => actions.OpenRecent(path)),
                new Separator(),
                Item(pinned ? "Don’t Open at Launch" : "Open at Launch", () => Pin(pinned ? null : path)),
                Item("Remove from Recent", () => { settings.Recents.Remove(path); settings.Save(); RefreshRecents(); }),
            },
        };
        return card;
    }

    /// <summary>A sketch of the first tab. Read off the main thread, because a recent file can be on a slow network drive.</summary>
    private static async void LoadPreview(string path, Panel picture, TextBlock detail)
    {
        var info = await Task.Run(() =>
        {
            try { return (File: (DashboardFile?)DashboardFile.Load(path), Edited: File.GetLastWriteTime(path)); }
            catch (DashboardFileException) { return (null, default); }
        });
        if (info.File is not { } file)
        {
            detail.Text = "File not found";
            return;
        }
        int tabs = file.Tabs.Count;
        detail.Text = $"Edited {info.Edited:d} · {tabs} tab{(tabs == 1 ? "" : "s")}";
        var tab = file.Tabs[file.SelectedTabIndex];
        var (width, height) = file.CanvasSize(tab);
        var sketch = new Canvas { Width = width, Height = height, Background = Brushes.Black };
        foreach (var tile in tab.Tiles.Where(t => !t.IsHidden))
        {
            var box = new Border { Width = tile.Width, Height = tile.Height, CornerRadius = new(tile.CornerRadius), Background = Ui.White(0.22) };
            Canvas.SetLeft(box, tile.X);
            Canvas.SetTop(box, tile.Y);
            sketch.Children.Add(box);
        }
        picture.Children.Insert(0, new Viewbox { Child = sketch, Margin = new(10) });
    }
}
