using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Now, countdown, next and service clock from Planning Center LIVE. It follows LIVE and has nothing that moves it.</summary>
public sealed class LiveView : Decorator
{
    private readonly JsonObject settings;
    private readonly ModuleContext context;
    private readonly PlanningCenter planning;
    private readonly Freshness freshness;
    private readonly string? type, plan;
    private readonly int seconds;
    private IDisposable? following;
    private string? shown;

    public LiveView(ModuleModel module, TabModel tab, ModuleContext context)
    {
        (settings, this.context, planning) = (module.Settings, context, context.Planning);
        type = tab.Json.Str("serviceTypeID")?.Trim() is { Length: > 0 } t ? t : null;
        plan = tab.Json.Str("planID")?.Trim() is { Length: > 0 } p ? p : null;
        seconds = Math.Clamp(settings.Int("updateIntervalSeconds") ?? PcoLiveStatus.Usual, PcoLiveStatus.Fastest, 30);
        Child = freshness = new Freshness(context, 11);
        SizeChanged += (_, _) => { shown = null; Refresh(); };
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
        // A moment later, so a tile redrawn in place carries on with the same session.
        if (following is { } old) Dispatcher.UIThread.Post(old.Dispose);
        following = null;
        base.OnDetachedFromVisualTree(e);
    }

    private bool Flag(string key, bool usual) => settings.Bool(key) ?? usual;

    private void Refresh()
    {
        if (!planning.IsSignedIn)
        {
            Message(Icons.People, "Sign in to Planning Center", "Settings › Planning Center. LIVE uses the same sign-in as the rundown.");
            following?.Dispose();
            following = null;
            return;
        }
        if (type is null || plan is null)
        {
            Message(Icons.Warning, "No plan chosen", "Choose a service type and plan in Tab Settings.");
            return;
        }
        following ??= planning.Live.Follow(type, plan, seconds);
        var live = planning.Live.Get(type, plan);
        if (live?.State is not { } state)
        {
            if (live?.Error is { } error) Message(Icons.Warning, "Can't reach Planning Center LIVE", error);
            else Message(Icons.Wireless, "Checking LIVE…", null);
            return;
        }
        freshness.Set(live.Error is null, live.SucceededAt, TimeSpan.FromSeconds(Math.Max(seconds, PcoLiveStatus.Idle) * 3), live.Error);
        var readout = PcoLiveReadout.At(state, live.Outline, settings.Str("countdownMode") ?? "fullItemLength", planning.Now() + planning.Client.ClockOffset);
        var first = live.Outline?.Times.FirstOrDefault()?.Items.FirstOrDefault();
        string now = $"{readout}|{state.Controller}|{first}";
        if (now == shown) return;
        shown = now;
        freshness.Content = readout is null ? Stopped(live.Outline?.Find(first)) : Running(state, readout);
    }

    private void Message(string icon, string title, string? hint)
    {
        freshness.Set(true, null, null, null);
        if (shown == title + hint) return;
        shown = title + hint;
        var mark = OnBlack.Icon(icon, 20, OnBlack.White(0.3));
        mark.HorizontalAlignment = HorizontalAlignment.Center;
        var column = OnBlack.Column(6, mark, Centered(title, 11));
        if (hint is not null) column.Children.Add(Centered(hint, 10));
        (column.VerticalAlignment, column.Margin) = (VerticalAlignment.Center, new(8, 0));
        freshness.Content = column;

        static TextBlock Centered(string text, double size)
        {
            var line = OnBlack.Wrapped(text, size);
            line.TextAlignment = TextAlignment.Center;
            return line;
        }
    }

    private static StackPanel Badge(bool running)
    {
        var text = OnBlack.Text("LIVE", 10, 700, running ? OnBlack.Primary : OnBlack.Secondary);
        text.LetterSpacing = 0.8;
        var badge = OnBlack.Row(4, new Ellipse { Width = 7, Height = 7, Fill = running ? OnBlack.Red : OnBlack.Secondary, VerticalAlignment = VerticalAlignment.Center }, text);
        AutomationProperties.SetName(badge, running ? "LIVE running" : "LIVE not running");
        return badge;
    }

    private static TextBlock Digits(string text, double size, int weight, IBrush color)
    {
        var block = OnBlack.Text(text, size, weight, color);
        block.FontFeatures = FontFeatureCollection.Parse("tnum");
        return block;
    }

    private static Grid NextRow(string label, string title, int length)
    {
        var name = OnBlack.Text(title, 12);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 6 };
        Control[] cells = [OnBlack.Text(label, 10, 600, OnBlack.Secondary), name, Digits(length > 0 ? PcoLiveReadout.Format(length) : "", 11, 400, OnBlack.Secondary)];
        for (int i = 0; i < cells.Length; i++)
        {
            Grid.SetColumn(cells[i], i);
            row.Children.Add(cells[i]);
        }
        return row;
    }

    private Control Stopped(PcoOutline.Item? first)
    {
        var column = OnBlack.Column(6, Badge(false), OnBlack.Text("LIVE isn't running", 13, 600),
            OnBlack.Wrapped("Shows here when someone runs this plan in Planning Center LIVE.", 11));
        column.Margin = new(10);
        if (first is not null && Flag("showsNext", true))
        {
            column.Children.Add(OnBlack.Divider());
            column.Children.Add(NextRow("FIRST", first.Title, first.Length));
        }
        return column;
    }

    private Control Running(PcoLiveState state, PcoLiveReadout now)
    {
        double width = Bounds.Width, height = Bounds.Height;
        // Short tiles leave out the extras first.
        bool detail = Flag("showsItemDetail", false) && height >= 220 && now.Detail.Length > 0;
        bool clock = Flag("showsServiceClock", true) && height >= 170;
        bool next = Flag("showsNext", true) && height >= 120 && now.Next is not null;
        double size = Math.Max(18, Math.Min(Math.Min(height * (next || clock ? 0.30 : 0.45), width * 0.24), 160));

        var top = OnBlack.Column(6);
        if (height >= 90) top.Children.Add(Header(state, now));
        var title = OnBlack.Text(now.Title, Math.Max(13, Math.Min(size * 0.38, 34)), 600);
        (title.TextWrapping, title.MaxLines, title.TextTrimming) = (TextWrapping.Wrap, 2, TextTrimming.CharacterEllipsis);
        top.Children.Add(title);

        int warning = settings.Int("warningSeconds") ?? 30;
        TextBlock? count = null;
        if (now.Remaining is { } left)
        {
            count = Digits(PcoLiveReadout.Format(left), size, 700, left < 0 ? OnBlack.Red : warning > 0 && left <= warning ? Brushes.Orange : OnBlack.Primary);
            AutomationProperties.SetName(count, left < 0 ? $"Over by {PcoLiveReadout.Format(-left)}" : $"{PcoLiveReadout.Format(left)} left");
        }
        // With no planned length, it counts up.
        else if (now.Elapsed is { } elapsed) count = Digits(PcoLiveReadout.Format(Math.Max(0, elapsed)), size * 0.8, 600, OnBlack.Secondary);
        if (count is not null)
            top.Children.Add(new Viewbox { Child = count, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly, HorizontalAlignment = HorizontalAlignment.Left });
        if (detail)
        {
            var text = OnBlack.Wrapped(now.Detail, 11);
            (text.MaxLines, text.TextTrimming) = (3, TextTrimming.CharacterEllipsis);
            top.Children.Add(text);
        }

        var bottom = OnBlack.Column(6);
        if (next)
        {
            bottom.Children.Add(OnBlack.Divider());
            bottom.Children.Add(NextRow("NEXT", now.Next!.Value.Title, now.Next.Value.Length));
        }
        if (clock) bottom.Children.Add(ServiceClock(now));
        DockPanel.SetDock(bottom, Dock.Bottom);
        return new DockPanel { Margin = new(10), Children = { bottom, top } };
    }

    private Grid Header(PcoLiveState state, PcoLiveReadout now)
    {
        var left = OnBlack.Row(6, Badge(true));
        if (now.ServiceTime is { } name) left.Children.Add(OnBlack.Text(name, 11, 400, OnBlack.Secondary));
        var right = OnBlack.Row(4);
        if (Flag("showsController", true) && state.Controller is { Length: > 0 } person)
        {
            right.Children.Add(new Avatar(new(person), 16, new(1, 1, 1, 0.6), null));
            right.Children.Add(OnBlack.Text(person, 11, 400, OnBlack.Secondary));
            AutomationProperties.SetName(right, $"Run by {person}");
        }
        left.ClipToBounds = true;
        return OnBlack.Split(left, right);
    }

    private static StackPanel ServiceClock(PcoLiveReadout now)
    {
        var row = OnBlack.Row(10);
        void Cell(string label, int seconds, IBrush? color = null) => row.Children.Add(OnBlack.Row(3,
            OnBlack.Text(label, 10, 400, OnBlack.Secondary), Digits(PcoLiveReadout.Format(Math.Abs(seconds)), 11, 500, color ?? OnBlack.Primary)));
        if (now.ServiceElapsed is >= 0 and { } elapsed) Cell("In", elapsed);
        if (now.ServiceRemaining is { } left) Cell(left >= 0 ? "Ends in" : "Past end", left);
        if (now.Drift is { } drift && Math.Abs(drift) >= 30) Cell(drift > 0 ? "Long" : "Short", drift, drift > 0 ? Brushes.Orange : Brushes.LimeGreen);
        return row;
    }
}
