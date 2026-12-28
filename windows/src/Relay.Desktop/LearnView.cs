using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;

namespace Relay.Desktop;

/// <summary>Learn Relay: the lessons on the left, and on the right a clip of the app, a few steps, and a way to see it in place.</summary>
public sealed class LearnView : UserControl
{
    private readonly AppSettings settings;
    private readonly bool hasDashboard;
    private readonly Action<LearnLesson> showMe;
    private readonly Action close;
    private readonly StackPanel list = Ui.Column(14), heading = Ui.Column(8);
    private readonly ScrollViewer detail = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly Border footer = new() { Padding = new(20, 14), BorderBrush = Ui.Hairline, BorderThickness = new(0, 1, 0, 0) };
    private LearnLesson lesson;

    /// <param name="start">The lesson to open on, or null for the first one that wasn't watched.</param>
    /// <param name="hasDashboard">What some lessons point at is only there with a dashboard open.</param>
    public LearnView(AppSettings settings, string? start, bool hasDashboard, Action<LearnLesson> showMe, Action close)
    {
        (this.settings, this.hasDashboard, this.showMe, this.close, Width, Height, Focusable) = (settings, hasDashboard, showMe, close, 940, 640, true);
        lesson = LearnLessons.Find(start) ?? LearnLessons.All.FirstOrDefault(l => !IsWatched(l)) ?? LearnLessons.All[0];
        heading.Margin = new(16, 20, 16, 14);
        list.Margin = new(10, 0, 10, 16);
        DockPanel.SetDock(heading, Dock.Top);
        var side = new Border
        {
            Width = 230, BorderBrush = Ui.Hairline, BorderThickness = new(0, 0, 1, 0), Background = Ui.White(0.03),
            Child = new DockPanel { Children = { heading, new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled } } },
        };
        DockPanel.SetDock(side, Dock.Left);
        DockPanel.SetDock(footer, Dock.Bottom);
        var x = Ui.Disc(Icons.Close, "Close Learn Relay", close, size: 24);
        (x.HorizontalAlignment, x.VerticalAlignment, x.Margin) = (HorizontalAlignment.Right, VerticalAlignment.Top, new(12));
        Content = new Border
        {
            CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), ClipToBounds = true,
            Child = new Panel { Children = { new DockPanel { Children = { side, footer, detail } }, x } },
        };
        Show(lesson);
    }

    private bool IsWatched(LearnLesson l) => settings.WatchedLessons.Contains(l.Id);

    private void Watched(LearnLesson l)
    {
        if (IsWatched(l)) return;
        settings.WatchedLessons.Add(l.Id);
        settings.Save();
        // A clip can end while one of these is held down.
        Ui.DrawAfterPress(list, DrawSide);
    }

    private void Show(LearnLesson chosen)
    {
        lesson = chosen;
        DrawSide();
        detail.Content = Lesson();
        detail.Offset = default;
        DrawFooter();
        // The button that was pressed is gone, and Enter has to keep working.
        Focus();
    }

    private void DrawSide()
    {
        int watched = LearnLessons.All.Count(IsWatched), all = LearnLessons.All.Count;
        var bar = new ProgressBar { Maximum = all, Value = watched, Height = 4, MinHeight = 4, MinWidth = 0, CornerRadius = new(2), Foreground = Ui.Accent, Background = Ui.White(0.12) };
        AutomationProperties.SetName(bar, "Lessons watched");
        heading.Children.Clear();
        heading.Children.AddRange([Ui.Text("Learn Relay", 16, 600), Ui.Text($"{watched} of {all} lessons watched", 11, 400, Ui.Secondary), bar]);
        list.Children.Clear();
        foreach (var chapter in LearnLessons.Chapters)
        {
            var title = Ui.Row(6, Ui.Icon(chapter.Icon, 12, Ui.Secondary), Ui.Text(chapter.Title, 11, 600, Ui.Secondary));
            title.Margin = new(8, 0, 8, 4);
            var rows = Ui.Column(2, title);
            for (int i = 0; i < chapter.Lessons.Count; i++) rows.Children.Add(Row(chapter.Lessons[i], i + 1));
            list.Children.Add(rows);
        }
    }

    private Button Row(LearnLesson item, int number)
    {
        bool on = item == lesson, watched = IsWatched(item);
        Control mark = watched
            ? new Border { Width = 17, Height = 17, CornerRadius = new(8.5), Background = on ? Brushes.White : Ui.Accent, Child = Centered(Ui.Icon(Icons.Check, 10, on ? Ui.Accent : Brushes.White)) }
            : new Border
            {
                Width = 17, Height = 17, CornerRadius = new(8.5), BorderThickness = new(1), BorderBrush = on ? new SolidColorBrush(Colors.White, 0.7) : Ui.White(0.25),
                Child = Centered(Ui.Text($"{number}", 9.5, 600, on ? Brushes.White : Ui.Secondary)),
            };
        var name = Ui.Text(item.Title, 12, 400, on ? Brushes.White : null);
        (name.TextTrimming, name.MaxWidth) = (TextTrimming.CharacterEllipsis, 164);
        var row = Ui.Button(Ui.Row(10, mark, name), () => { if (item != lesson) Show(item); }, null, 7, on ? Ui.Accent : null);
        (row.Height, row.Padding, row.HorizontalAlignment, row.HorizontalContentAlignment) = (30, new(8, 0), HorizontalAlignment.Stretch, HorizontalAlignment.Left);
        AutomationProperties.SetName(row, item.Title);
        AutomationProperties.SetItemStatus(row, string.Join(", ", new[] { on ? "Selected" : null, watched ? "Watched" : null }.OfType<string>()));
        return row;
    }

    private static Control Centered(Control control)
    {
        (control.HorizontalAlignment, control.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
        return control;
    }

    private StackPanel Lesson()
    {
        var shown = lesson;
        var chapter = LearnLessons.Chapters.First(c => c.Lessons.Contains(shown));
        var steps = Ui.Column(10);
        foreach (var (number, step) in shown.Steps.Index())
        {
            var mark = new Border { Width = 20, Height = 20, CornerRadius = new(10), Background = Ui.Fill, VerticalAlignment = VerticalAlignment.Top, Child = Centered(Ui.Text($"{number + 1}", 11, 600, Ui.Secondary)) };
            var words = Ui.Wrapped(step, 13, Ui.Primary);
            words.Margin = new(0, 1, 0, 0);
            Grid.SetColumn(words, 1);
            steps.Children.Add(new Grid { ColumnDefinitions = new("Auto,*"), ColumnSpacing = 10, Children = { mark, words } });
        }
        var text = Ui.Column(16,
            Ui.Column(6,
                Ui.Text($"{chapter.Title} · {chapter.Lessons.Index().First(l => l.Item == shown).Index + 1} of {chapter.Lessons.Count}", 11, 400, Ui.Secondary),
                Ui.Text(shown.Title, 19, 600), Ui.Wrapped(shown.Summary, 13)),
            steps);
        if (shown.Shortcuts.Count > 0)
        {
            var keys = new WrapPanel();
            foreach (var (press, action) in shown.Shortcuts)
            {
                var cap = new Border { Child = Ui.Text(press, 12, 500), Padding = new(7, 2), Background = Ui.Fill, BorderBrush = Ui.Hairline, BorderThickness = new(1), CornerRadius = new(5) };
                var pair = Ui.Row(8, cap, Ui.Text(action, 12.5, 400, Ui.Secondary));
                pair.Margin = new(0, 0, 24, 8);
                keys.Children.Add(pair);
            }
            text.Children.Add(Ui.Column(8, Ui.Text("Shortcuts", 11, 600, Ui.Secondary), keys));
        }
        var all = Ui.Column(18, Ui.Column(6, new LessonClip(shown, () => Watched(shown)), Ui.Text("Recorded in Relay for Mac. Some buttons look different on Windows.", 11, 400, Ui.Secondary)), text);
        all.Margin = new(28, 48, 28, 20);
        return all;
    }

    private void DrawFooter()
    {
        int at = LearnLessons.All.Index().First(l => l.Item == lesson).Index;
        var buttons = Ui.Row(10);
        var back = Ui.Plain("Previous", () => Show(LearnLessons.All[at - 1]), enabled: at > 0);
        buttons.Children.Add(back);
        bool isLast = at == LearnLessons.All.Count - 1;
        var next = Ui.Prominent(isLast ? "Done" : "Next", () =>
        {
            Watched(lesson);
            if (isLast) close();
            else Show(LearnLessons.All[at + 1]);
        });
        next.IsDefault = true;
        if (!isLast) ToolTip.SetTip(next, $"Next: {LearnLessons.All[at + 1].Title}");
        buttons.Children.Add(next);
        Control left = new Panel();
        if (lesson.ShowMe is { } show)
        {
            var button = Ui.Button(Ui.Row(7, Ui.Icon(show.Icon, 13), Ui.Text(show.ButtonTitle, 13, 500)), () =>
            {
                Watched(lesson);
                showMe(lesson);
            }, null, 7, Ui.Fill);
            bool works = hasDashboard || show is ShowMe.Settings;
            (button.IsEnabled, button.HorizontalAlignment) = (works, HorizontalAlignment.Left);
            ToolTip.SetTip(button, works ? show.Tip : "Open a dashboard first");
            ToolTip.SetShowOnDisabled(button, true);
            AutomationProperties.SetName(button, show.ButtonTitle);
            left = button;
        }
        footer.Child = Ui.Split(left, buttons);
    }
}
