using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Platform;
using Avalonia.Threading;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Desktop;
using SkiaSharp;
using Xunit;

namespace Relay.Tests;

public sealed partial class WindowTests
{
    private T? Shown<T>() where T : Control => window.GetVisualDescendants().OfType<T>().FirstOrDefault(c => c.IsEffectivelyVisible);

    /// <summary>Lets that much time pass, for an animation to end.</summary>
    private static async Task Wait(double seconds)
    {
        var until = DateTime.UtcNow.AddSeconds(seconds);
        while (DateTime.UtcNow < until)
        {
            Settle();
            await Task.Delay(20);
        }
    }

    [AvaloniaFact]
    public async Task The_first_dashboard_offers_Learn_Relay_once()
    {
        settings.HasOfferedLessons = false;
        window.New(1920, 1080);
        Assert.Null(Shown<LearnOffer>());
        await Until(() => Shown<LearnOffer>() is not null);
        await Wait(0.5);
        Assert.True(Shows("New to Relay?"));
        Snapshot("learn-offer");

        // It keeps clear of the sidebar, and goes away in Live Mode.
        double left = Middle(Shown<LearnOffer>()!).X;
        Click(Named("Show Sidebar"));
        Assert.True(Middle(Shown<LearnOffer>()!).X > left);
        Press(Key.L, RawInputModifiers.Control);
        Assert.Null(Shown<LearnOffer>());
        Press(Key.L, RawInputModifiers.Control);
        Assert.NotNull(Shown<LearnOffer>());

        Click(Named("Not now"));
        Assert.Null(Shown<LearnOffer>());
        Assert.True(AppSettings.Load(Path.Combine(folder, "settings.json")).HasOfferedLessons);
        window.Session.Close();
        window.New(1920, 1080);
        await Wait(0.9);
        Assert.Null(Shown<LearnOffer>());
    }

    [AvaloniaFact]
    public async Task The_first_look_at_Automation_offers_its_lesson()
    {
        settings.HasOfferedAutomationLesson = false;
        window.New(1920, 1080);
        Press(Key.D2, RawInputModifiers.Control);
        await Until(() => Shown<LearnOffer>() is not null);
        await Wait(0.5);
        Snapshot("learn-offer-automation");
        Press(Key.D1, RawInputModifiers.Control);
        Assert.Null(Shown<LearnOffer>());
        Press(Key.D2, RawInputModifiers.Control);
        Click(WithText("Watch the Lesson"));
        Assert.True(Shows("Automate · 1 of 3"));
        Assert.Null(Shown<LearnOffer>());
    }

    [AvaloniaFact]
    public async Task Lessons_play_and_are_remembered()
    {
        window.New(1920, 1080);
        window.OpenLearn(null);
        Settle();
        Assert.True(Shows("0 of 12 lessons watched"));
        Assert.True(Shows("Build a Dashboard · 1 of 4"));
        Assert.False(WithText("Previous").IsEnabled);
        var clip = Shown<LessonClip>()!;
        await Until(() => clip.GetVisualDescendants().OfType<Image>().First().Source is not null);
        Snapshot("learn-relay");

        // Enter is Next, from wherever the last click was.
        Press(Key.Enter);
        Assert.True(Shows("Build a Dashboard · 2 of 4"));
        Press(Key.Enter);
        Assert.True(Shows("2 of 12 lessons watched"));
        Click(Named("Find any setting"));
        Snapshot("learn-relay-last");
        Click(WithText("Done"));
        Assert.Null(Shown<LearnView>());
        Assert.Equal(["tiles-and-modules", "arrange-tiles", "settings"], AppSettings.Load(Path.Combine(folder, "settings.json")).WatchedLessons);

        // It opens where the person left off.
        window.OpenLearn(null);
        Settle();
        Assert.True(Shows("Edit with the Inspector"));
        Assert.True(Shows("Build a Dashboard · 3 of 4"));
        Press(Key.Escape);
        Assert.Null(Shown<LearnView>());
        Assert.True(Session.IsOpen);
    }

    [AvaloniaTheory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task A_clip_that_played_to_its_end_counts_as_watched_and_can_be_paused(bool withoutMovement)
    {
        Motion.Reduced = withoutMovement;
        try
        {
            window.New(1920, 1080);
            window.OpenLearn("inspector");
            Settle();
            // With Windows' animation effects off, it shows its first picture and waits for Play.
            if (withoutMovement)
            {
                await Until(() => Shown<LessonClip>()!.GetVisualDescendants().OfType<Image>().First().Source is not null);
                Click(Named("Play clip"));
            }
            Assert.NotNull(Named("Pause clip"));
            // It lasts about seven seconds, and longer where pictures are slow to come. Nothing has to be drawn meanwhile.
            for (int i = 0; i < 6000 && settings.WatchedLessons.Count == 0; i++)
            {
                Dispatcher.UIThread.RunJobs();
                await Task.Delay(10);
            }
            Settle();
            Assert.True(Shows("1 of 12 lessons watched"));
            Click(Named("Pause clip"));
            Assert.NotNull(Named("Play clip"));
            Click(Named("Play clip"));
            Assert.NotNull(Named("Pause clip"));
        }
        finally { Motion.Reduced = null; }
    }

    [AvaloniaTheory]
    [InlineData("tiles-and-modules", "Open add menu")]
    [InlineData("inspector", "Show Inspector")]
    [InlineData("live-mode", null)]
    [InlineData("tabs-overview", null)]
    [InlineData("automation-basics", null)]
    public async Task Show_Me_points_out_the_control(string lesson, string? control)
    {
        window.New(1920, 1080);
        window.OpenLearn(lesson);
        Click(Named("Show Me"));
        Assert.Null(Shown<LearnView>());
        var spotlight = Shown<Spotlight>()!;
        Assert.Contains(lesson, settings.WatchedLessons);
        await Wait(0.3);
        Snapshot($"learn-show-{lesson}");
        var ring = spotlight.GetVisualDescendants().OfType<Border>().First(b => !b.IsHitTestVisible && b.Bounds.Width > 0);
        if (control is not null) Assert.True((Middle(ring) - Middle(Named(control))) is { X: > -1 and < 1, Y: > -1 and < 1 });

        // It takes the click, and nothing happens to the control.
        Click(Middle(ring));
        Assert.Null(Shown<Spotlight>());
        Assert.False(Session.IsLive);
        Assert.False(Shows("Vertical Guide"));

        window.OpenLearn(lesson);
        Click(Named("Show Me"));
        Click(WithText("Back to Lesson"));
        Assert.True(Shows(LearnLessons.Find(lesson)!.Title));
        Click(Named("Show Me"));
        Press(Key.Enter);
        Assert.Null(Shown<Spotlight>());
        window.OpenLearn(lesson);
        Click(Named("Show Me"));
        Press(Key.Escape);
        Assert.Null(Shown<Spotlight>());
    }

    [AvaloniaFact]
    public void Lessons_open_Settings_and_Variables_and_Home_comes_back()
    {
        // From the palette, by another word, with nothing open yet.
        Press(Key.K, RawInputModifiers.Control);
        window.OpenLearn("variables");
        Settle();
        Assert.False(Named("Open Variables").IsEnabled);
        Click(Named("Add consoles and wireless"));
        Assert.Equal("External Devices", ((ShowMe.Settings)LearnLessons.Find("external-devices")!.ShowMe!).Page);
        Click(Named("Find any setting"));
        Click(Named("Open Settings"));
        Assert.NotNull(Shown<SettingsPanel>());
        Press(Key.Escape);
        Assert.NotNull(Shown<HomeView>());
        window.OpenLearn(null);
        Click(Named("Close Learn Relay"));
        Assert.NotNull(Shown<HomeView>());

        window.New(1920, 1080);
        window.OpenLearn("variables");
        Click(Named("Open Variables"));
        Assert.NotNull(Shown<VariablesPanel>());
        Press(Key.Escape);
        Press(Key.K, RawInputModifiers.Control);
        Type("Command Palette", "tutorial");
        Press(Key.Enter);
        Assert.NotNull(Shown<LearnView>());
    }

    [AvaloniaFact]
    public void Lessons_only_name_what_this_app_has()
    {
        window.New(1920, 1080);
        var keys = window.Commands.Select(c => c.Keys).OfType<KeyGesture>().ToList();
        foreach (var lesson in LearnLessons.All)
        {
            foreach (var (press, _) in lesson.Shortcuts.Where(s => s.Keys != "Delete"))
            {
                string spelled = press[^1] switch { '[' => "OemOpenBrackets", ']' => "OemCloseBrackets", '\'' => "OemQuotes", ';' => "OemSemicolon", ',' => "OemComma", >= '0' and <= '9' => "D" + press[^1], var c => $"{c}" };
                var gesture = KeyGesture.Parse(press[..^1] + spelled);
                Assert.True(keys.Any(k => k.Key == gesture.Key && k.KeyModifiers == gesture.KeyModifiers), $"{lesson.Id}: {press}");
            }
            if (lesson.ShowMe is ShowMe.Settings page)
            {
                window.OpenSettings(page.Page);
                Assert.True(Find<Control>(page.Page).IsEffectivelyVisible);
                Press(Key.Escape);
            }

            // Every clip is there, moves, and has the shape of its box.
            using var stream = AssetLoader.Open(new Uri($"avares://Relay/Assets/Learn/{lesson.Id}.webp"));
            using var codec = SKCodec.Create(stream);
            Assert.True(codec.FrameCount > 10, lesson.Id);
            Assert.Equal((1280, 800), (codec.Info.Width, codec.Info.Height));
        }
        Assert.Equal(LearnLessons.All.Count, LearnLessons.All.Select(l => l.Id).Distinct().Count());
    }

    [AvaloniaFact]
    public void The_spotlight_words_stay_in_the_window()
    {
        var size = new Size(1280, 800);
        Assert.Equal(new Point(490, 350), Spotlight.CardAt(null, size, 100));
        Assert.Equal(new Point(16, 74), Spotlight.CardAt(new(10, 20, 40, 40), size, 100));
        Assert.Equal(new Point(964, 586), Spotlight.CardAt(new(1200, 700, 60, 60), size, 100));
        // Something as tall as the window has it beside it.
        Assert.Equal(new Point(586, 350), Spotlight.CardAt(new(900, 0, 380, 800), size, 100));
    }
}
