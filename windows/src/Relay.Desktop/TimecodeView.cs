using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>Running timecode, its frame rate, and why there's none.</summary>
public sealed class TimecodeView : GearView
{
    private const string Blank = "--:--:--:--";

    private readonly TimecodeSource source;
    private readonly TileText text;
    private readonly bool showsTitle;
    private readonly FrameTimer frames;
    private ITimecodeStream? stream;
    private TextBlock? digits;
    private string shown = Blank;

    public TimecodeView(ModuleModel module, TileModel tile, ModuleContext context) : base(context)
    {
        var config = module.Json.Obj("timecodeConfig");
        (source, text, showsTitle) = (TimecodeSource.From(config), new(tile), config?.Bool("showHeader") ?? true);
        frames = new(Count);
    }

    protected override IDisposable? Hold()
    {
        (var lease, stream) = Context.Timecodes.Hold(source);
        return lease;
    }

    /// <summary>What's wrong, or null while there's timecode, running or stopped.</summary>
    private string? Problem(TimecodeReading? reading)
    {
        string name = Context.Timecodes.NameOf(source);
        if (stream?.Failure is { } failure) return source.DeviceName is { } device ? $"{device}: {failure}" : failure;
        return reading?.Status switch
        {
            null or TimecodeStatus.Waiting => $"Waiting for {name}", TimecodeStatus.Lost => $"Link lost · {name}", TimecodeStatus.Ended => $"{name} stopped sharing",
            TimecodeStatus.Starting when source.Link is not null => $"Connecting to {name}", TimecodeStatus.NoSignal when source.Link is not null => $"No timecode at {name}",
            TimecodeStatus.Starting => $"Starting {name}", TimecodeStatus.NoSignal => source.Device is null ? $"No timecode on {name}" : $"No LTC on {name}", _ => null,
        };
    }

    protected override object Shown()
    {
        var reading = stream?.Read();
        Show(reading);
        return (Problem(reading), reading?.Rate, Note(reading));
    }

    private static string? Note(TimecodeReading? reading) => reading?.Status switch { TimecodeStatus.Stopped => "Stopped", TimecodeStatus.Freewheel => "Freewheel", _ => null };

    private void Count() => Show(stream?.Read());

    private void Show(TimecodeReading? reading)
    {
        if (reading?.Text is { } now) shown = now;
        else if (reading?.Status is TimecodeStatus.NoSignal or TimecodeStatus.Starting) shown = Blank;
        if (digits is not null) digits.Text = shown;
        frames.After(reading);
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        frames.Stop();
        base.OnDetachedFromVisualTree(e);
    }

    protected override Control Draw()
    {
        var reading = stream?.Read();
        string? problem = Problem(reading);
        var side = ModuleViews.Horizontal(text.Justify);
        var page = OnBlack.Column(8);
        var badge = problem is null ? null : StatusBadge(problem, null, true, text.Size * 0.7);
        // Smaller in a narrow tile, so all of it can be read.
        var fit = badge is null ? null : new Viewbox { Child = badge, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, HorizontalAlignment = HorizontalAlignment.Left };
        if (showsTitle)
        {
            var title = text.Line("Timecode", text.Size * 0.85, text.Weight, text.Secondary);
            if (badge is null || fit is null) page.Children.Add(title);
            else
            {
                title.Measure(Size.Infinity);
                badge.Measure(Size.Infinity);
                bool beside = title.DesiredSize.Width + badge.DesiredSize.Width + 8 <= Bounds.Width;
                page.Children.Add(beside ? OnBlack.Split(title, fit) : OnBlack.Column(4, title, fit));
            }
        }
        digits = Counter(text, 1.3, text.Weight, shown, text.Primary, "88:88:88:88", out var fitted);
        AutomationProperties.SetName(digits, "Timecode");
        fitted.HorizontalAlignment = side;
        // The last value stays, dimmed, so nobody takes it for a running one.
        fitted.Opacity = problem is null ? 1 : 0.5;
        page.Children.Add(showsTitle || fit is null ? fitted : new Panel { Children = { fitted, fit } });
        if (problem is null && TimecodeReading.Caption(reading?.Rate, Note(reading)) is { } words)
        {
            var caption = text.Line(words, text.Size * 0.7, 400, text.Secondary);
            caption.HorizontalAlignment = side;
            page.Children.Add(caption);
        }
        return page;
    }

    /// <summary>One line of digits that keeps its place while it counts, and gets smaller instead of wrapping.</summary>
    internal static TextBlock Counter(TileText text, double size, int weight, string words, IBrush color, string widest, out Viewbox fitted)
    {
        var line = text.Digits(words, text.Size * size, weight, color);
        var room = text.Digits(widest, text.Size * size, weight, color);
        room.Opacity = 0;
        AutomationProperties.SetAccessibilityView(room, AccessibilityView.Raw);
        line.HorizontalAlignment = ModuleViews.Horizontal(text.Justify);
        line.TextTrimming = TextTrimming.None;
        fitted = new() { Child = new Panel { Children = { room, line } }, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly };
        return line;
    }
}
