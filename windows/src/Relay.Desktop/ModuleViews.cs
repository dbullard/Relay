using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Relay.Core;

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

    /// <summary>Asks before a reset in Live Mode, where a stray click would lose the time.</summary>
    public Func<string, string, string, Task<bool>> Confirm { get; set; } = (_, _, _) => Task.FromResult(true);

    /// <summary>Tiles that were opened from their bar in Live Mode.</summary>
    public HashSet<string> OpenTiles { get; } = [];

    public ModuleContext()
    {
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
        if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
        var written = File.GetLastWriteTimeUtc(path);
        if (images.TryGetValue(path, out var known) && known.Written == written) return known.Image;
        Bitmap? image = null;
        try
        {
            using var stream = File.OpenRead(path);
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
        "text" => TextNote(module, tile),
        "person" => Person(PersonCard.From(module, tab), tile),
        "image" => Picture(module, context),
        "separator" => new SeparatorView(module, tile),
        "pcoRundown" => Rundown(tile, tab),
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
        var heading = Ui.Text(title, 14, 600, Brushes.White);
        var detail = Ui.Wrapped(message, 11.5, Ui.White(0.7));
        (heading.TextWrapping, heading.TextAlignment, detail.TextAlignment) = (TextWrapping.Wrap, TextAlignment.Center, TextAlignment.Center);
        var icon = Ui.Icon(Icons.Warning, 20, Ui.White(0.7));
        icon.HorizontalAlignment = HorizontalAlignment.Center;
        var column = Ui.Column(6, icon, heading, detail);
        (column.MaxWidth, column.HorizontalAlignment, column.VerticalAlignment) = (260, HorizontalAlignment.Center, VerticalAlignment.Center);
        return new Border
        {
            Padding = new(8),
            Child = new Viewbox { Child = column, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly },
        };
    }

    private static Control TextNote(ModuleModel module, TileModel tile)
    {
        var settings = module.Settings;
        double size = tile.TextFontSize ?? 16;
        var body = new TextBlock
        {
            Text = TextStyle.Capitalize(RichText.Read(settings["content"]).Text, tile.TextCapitalization),
            FontSize = size, FontWeight = (FontWeight)tile.TextWeight(400), Foreground = tile.TextColor.ToBrush(),
            TextWrapping = TextWrapping.Wrap, TextAlignment = Alignment(tile.TextJustification),
            VerticalAlignment = Vertical(tile),
        };
        var panel = new DockPanel { Margin = new(10, 6), LastChildFill = true };
        if (settings.Str("header")?.Trim() is { Length: > 0 } header)
        {
            var title = Ui.Text(TextStyle.Capitalize(header, tile.TextCapitalization), 12, 600, Brushes.White);
            title.TextTrimming = TextTrimming.CharacterEllipsis;
            var chip = new Border
            {
                Child = title, Padding = new(8, 4), CornerRadius = new(6), Margin = new(0, 0, 0, 6),
                HorizontalAlignment = Horizontal(tile.TextJustification),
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
            var line = Ui.Text(TextStyle.Capitalize(text, tile.TextCapitalization), fontSize, weight, color.Faded(opacity).ToBrush());
            line.TextTrimming = TextTrimming.CharacterEllipsis;
            return line;
        }

        var names = Ui.Column(2, Line(person.Name.Length > 0 ? person.Name : "Person", size, tile.TextWeight(600), 1));
        if (person.Role.Length > 0) names.Children.Add(Line(person.Role, Math.Max(12, size * 0.65), 400, 0.85));
        if (!string.IsNullOrEmpty(person.Team)) names.Children.Add(Line(person.Team, Math.Max(11, size * 0.5), 400, 0.6));
        names.VerticalAlignment = VerticalAlignment.Center;

        var initials = Ui.Text(person.Initials, 15, 600, Brushes.White);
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
                Child = Ui.Text("PCO", 10, 700, Brushes.White), Padding = new(7, 3), CornerRadius = new(9), Background = Ui.White(0.15),
                VerticalAlignment = VerticalAlignment.Top,
            };
            Grid.SetColumn(badge, 2);
            row.Children.Add(badge);
        }
        row.VerticalAlignment = person.HeaderAtBottom ? VerticalAlignment.Bottom : VerticalAlignment.Top;
        return new Border { Padding = new(16), Child = row };
    }

    private static Control Picture(ModuleModel module, ModuleContext context)
    {
        var settings = module.Settings;
        string? path = settings.Str("cachedFilePath");
        if (context.Image(path) is { } image)
            return new Border
            {
                Background = RelayColor.From(settings.Obj("backgroundColor"))?.ToBrush(),
                Child = new Image { Source = image, Stretch = settings.Str("contentMode") == "fill" ? Stretch.UniformToFill : Stretch.Uniform },
            };
        return string.IsNullOrEmpty(path)
            ? Unavailable("No image selected", "Choose an image in the tile's settings.")
            : Unavailable("Image isn't on this computer", "The dashboard points to a picture on the computer it was made on. Choose it again here to see it.");
    }

    private static Control Rundown(TileModel tile, TabModel tab)
    {
        var rows = RundownRow.From(tab);
        if (rows.Count == 0)
            return Unavailable("No rundown saved", "Relay for Windows shows the rundown last saved in this dashboard. Open it in Relay for Mac to load a plan.");
        double size = tile.TextFontSize ?? 13;
        var color = tile.TextColor;
        TextBlock Cell(string text, double opacity, int weight, TextAlignment alignment = TextAlignment.Left)
        {
            var cell = Ui.Text(text, size, weight, color.Faded(opacity).ToBrush());
            (cell.TextTrimming, cell.TextAlignment) = (TextTrimming.CharacterEllipsis, alignment);
            return cell;
        }
        Grid Line(Control time, Control title, Control key, Control length)
        {
            var grid = new Grid { ColumnDefinitions = new ColumnDefinitions($"{size * 5.4:0},*,{size * 2.8:0},{size * 3.6:0}"), ColumnSpacing = 8, Margin = new(8, 5) };
            Control[] cells = [time, title, key, length];
            for (int i = 0; i < cells.Length; i++)
            {
                Grid.SetColumn(cells[i], i);
                grid.Children.Add(cells[i]);
            }
            return grid;
        }

        var table = Ui.Column(0);
        foreach (var row in rows)
        {
            Control line = row.IsHeader
                ? new Border { Background = Ui.White(0.14), Child = Line(Cell("", 1, 600), Cell(row.Title, 1, 700), new Panel(), new Panel()) }
                : Line(Cell(row.Time, 0.75, 400), Cell(row.Title, 1, 500), Cell(row.Key, 0.75, 400), Cell(row.Length, 0.75, 400, TextAlignment.Right));
            table.Children.Add(line);
            table.Children.Add(new Border { Height = 1, Background = Ui.White(0.08) });
        }
        string subtitle = string.Join(" · ", new[] { tab.Json.Str("serviceTypeName"), tab.Json.Str("planTitle") }.Where(s => !string.IsNullOrWhiteSpace(s)));
        var heading = Ui.Column(1, Ui.Text("Planning Center", 14, 700, Brushes.White), Ui.Text(
            subtitle.Length > 0 ? $"{subtitle} · Saved copy" : "Saved copy", 11, 400, Ui.White(0.6)));
        var header = Line(Cell("Time", 0.6, 600), Cell("Item", 0.6, 600), Cell("Key", 0.6, 600), Cell("Length", 0.6, 600, TextAlignment.Right));
        var top = Ui.Column(4, new Border { Padding = new(8, 6, 8, 0), Child = heading }, header);
        DockPanel.SetDock(top, Dock.Top);
        return new DockPanel { Children = { top, new ScrollViewer { Content = table } } };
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
        (over.Text, over.Foreground) = ("OVER", Ui.Red);

        var stack = Ui.Column(4);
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
            start = Ui.Plain("Start", Toggle);
            var buttons = Ui.Row(8, start, Ui.Plain("Reset", Reset));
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
                time.Foreground = isOver ? Ui.Red : color;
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
