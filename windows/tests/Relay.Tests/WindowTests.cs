using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Relay.Desktop;
using Relay.Tests;
using Xunit;

[assembly: AvaloniaTestApplication(typeof(TestApp))]

namespace Relay.Tests;

public static class TestApp
{
    public static AppBuilder BuildAvaloniaApp() => AppBuilder.Configure<App>().UseSkia().WithInterFont()
        .UseHeadless(new AvaloniaHeadlessPlatformOptions { UseHeadlessDrawing = false });
}

/// <summary>Keeps passwords as they are, in memory only.</summary>
public sealed class PlainBox : ISecretBox
{
    public string Seal(string secret) => secret;
    public string Open(string sealed_) => sealed_;
}

public sealed partial class WindowTests : IDisposable
{
    private readonly string folder = Directory.CreateTempSubdirectory("relay-tests").FullName;
    private readonly MainWindow window;
    private readonly FakePlanningCenter fake = new();
    private readonly FakeGear gear = new();
    private readonly MemoryPcoTokenStore signIn = new();
    private readonly TestNetwork network = new();
    // Nothing a test does may leave this computer.
    private readonly FakeMidi midi = new();
    private readonly FakeOutput output = new();
    private readonly FakeAudio audio;
    private readonly FakeWeb internet = new();
    private readonly FakePlayer music = new();
    private readonly FakeNdi ndi = new();
    private readonly Connections kept = new(box: new PlainBox());
    private readonly FakeSpeech speech = new();
    private int speechLoads;
    private bool awake;
    private readonly Online online;
    private readonly AppSettings settings;
    private Uri? opened;

    public WindowTests()
    {
        audio = new(gear);
        settings = AppSettings.Load(Path.Combine(folder, "settings.json"));
        // Learn Relay's cards come up by themselves, over what other tests look at.
        (settings.HasOfferedLessons, settings.HasOfferedAutomationLesson) = (true, true);
        online = new(kept, internet, gear.Network, _ => music) { OpenBrowser = uri => opened = uri };
        var link = new LinkStore(null) { DeviceName = "Booth PC" };
        window = new MainWindow(settings, new ModuleContext
        {
            ValuesPath = null, LinkStore = link, Link = new(link, network.Join(), "1.0", TestComputer.Fast, System.Net.IPAddress.Loopback),
            Now = () => new DateTime(2026, 12, 6, 9, 41, 0), Midi = midi, NetworkMidiSession = LocalNetworkMidi(), Output = output,
            Planning = new PlanningCenter(settings, signIn, fake, (_, _) => Task.CompletedTask)
            {
                Locale = FakePlanningCenter.Chicago, Now = () => FakePlanningCenter.First.AddMinutes(9.5), OpenBrowser = uri => opened = uri,
            },
            Web = new() { Create = NewPage },
            ShareOn = System.Net.IPAddress.Loopback, Gear = new(kept, gear.Network, audio, Path.Combine(folder, "SPL Logs"), ndi,
                new(kept, SpeechFolder, internet, (_, _) => { speechLoads++; return speech; }, FakeSpeech.Models), on => awake = on), Online = online,
        }) { Width = 1280, Height = 800 };
        if (Environment.GetEnvironmentVariable("RELAY_APPEARANCE") is { Length: > 0 } look) ((App)Application.Current!).Show(look);
        window.Show();
    }

    public void Dispose()
    {
        // Leaves the "save changes?" question out of the next test.
        window.Session.Close();
        AutomationSandbox.Shared.SetOn(false);
        window.Close();
        window.Modules.Link!.Dispose();
        Directory.Delete(folder, true);
    }

    private DashboardSession Session => window.Session;

    private static void Settle()
    {
        for (int i = 0; i < 5; i++)
        {
            Dispatcher.UIThread.RunJobs();
            AvaloniaHeadlessPlatform.ForceRenderTimerTick();
        }
    }

    private void Snapshot(string name)
    {
        Settle();
        using var frame = window.CaptureRenderedFrame();
        Assert.NotNull(frame);
        if (Environment.GetEnvironmentVariable("RELAY_SCREENSHOTS") is { Length: > 0 } target)
        {
            Directory.CreateDirectory(target);
            frame.Save(Path.Combine(target, name + ".png"), new PngBitmapEncoderOptions());
        }
    }

    private T Find<T>(string name) where T : Control
    {
        Settle();
        return window.GetVisualDescendants().OfType<T>().First(c => c.IsEffectivelyVisible && AutomationProperties.GetName(c) == name);
    }

    private Point Middle(Visual v) => v.TranslatePoint(new(v.Bounds.Width / 2, v.Bounds.Height / 2), window)!.Value;

    private void Click(Visual v) => Click(Middle(v));

    private void Click(Point p, MouseButton button = MouseButton.Left)
    {
        window.MouseMove(p);
        window.MouseDown(p, button);
        window.MouseUp(p, button);
        Settle();
    }

    private Button WithText(string text)
    {
        Settle();
        return window.GetVisualDescendants().OfType<TextBlock>().Where(t => t.IsEffectivelyVisible && t.Text == text)
            .Select(t => t.FindAncestorOfType<Button>()).First(b => b is not null)!;
    }

    private T ScrolledTo<T>(T control) where T : Control
    {
        control.BringIntoView();
        Settle();
        return control;
    }

    private void Press(Key key, RawInputModifiers modifiers = RawInputModifiers.None)
    {
        window.KeyPress(key, modifiers, PhysicalKey.None, null);
        window.KeyRelease(key, modifiers, PhysicalKey.None, null);
        Settle();
    }

    private void Drag(Point from, Point to)
    {
        window.MouseMove(from);
        window.MouseDown(from, MouseButton.Left);
        window.MouseMove(from + (to - from) / 2);
        window.MouseMove(to);
        window.MouseUp(to, MouseButton.Left);
        Settle();
    }

    [AvaloniaFact]
    public void Starts_on_Home_and_makes_a_dashboard()
    {
        Snapshot("home");
        Assert.True(window.IsHomeShown);
        Click(Find<Button>("New HD dashboard"));
        Assert.True(Session.IsOpen);
        Assert.False(window.IsHomeShown);
        Assert.Equal("Untitled — Relay", window.Title);
    }

    [AvaloniaFact]
    public void Add_a_tile_and_a_module_with_the_mouse()
    {
        window.New(1920, 1080);
        Click(Find<Button>("Open add menu"));
        Snapshot("add-menu");
        Click(WithText("Add Tile"));
        Assert.Equal("Tile 1", Session.SelectedTile!.Name);
        Assert.Equal("Untitled* — Relay", window.Title);
        Snapshot("empty-tile");
        Click(WithText("Add Module"));
        Snapshot("add-module");
        Click(ScrolledTo(WithText("Text")));
        Assert.Equal("text", Session.SelectedTile!.Modules.Single().Type);
        Snapshot("text-module");
    }

    [AvaloniaFact]
    public void Drag_and_resize_a_tile()
    {
        window.New(1920, 1080);
        Session.AddTile((600, 400));
        Settle();
        var before = Session.SelectedTile!;
        var (x, y, width) = (before.X, before.Y, before.Width);
        var tile = window.GetVisualDescendants().OfType<TileView>().Single();
        Drag(Middle(tile), Middle(tile) + new Vector(120, 60));
        Assert.True(Session.SelectedTile!.X > x + 100 && Session.SelectedTile.Y > y + 50);
        Assert.Equal(width, Session.SelectedTile.Width);
        x = Session.SelectedTile.X;

        var handle = window.GetVisualDescendants().OfType<Border>().Single(b => b.Tag is (int dx, int dy) && dx == -1 && dy == 0);
        Drag(Middle(handle), Middle(handle) - new Vector(50, 0));
        Assert.True(Session.SelectedTile!.X < x && Session.SelectedTile.Width > width);
        Press(Key.Z, RawInputModifiers.Control);
        Press(Key.Z, RawInputModifiers.Control);
        Assert.Equal((y, width), (Session.SelectedTile!.Y, Session.SelectedTile.Width));
    }

    [AvaloniaFact]
    public void Escape_puts_a_dragged_tile_back()
    {
        window.New(1920, 1080);
        Session.AddTile((600, 400));
        Settle();
        double x = Session.SelectedTile!.X;
        var at = Middle(window.GetVisualDescendants().OfType<TileView>().Single());
        window.MouseDown(at, MouseButton.Left);
        window.MouseMove(at + new Vector(80, 0));
        Press(Key.Escape);
        window.MouseUp(at + new Vector(80, 0), MouseButton.Left);
        Assert.Equal(x, Session.SelectedTile!.X);
    }

    [AvaloniaFact]
    public void Typing_in_the_inspector_does_not_run_shortcuts()
    {
        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateText("Hello"));
        Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);
        var content = Find<TextBox>("Content");
        content.Focus();
        content.CaretIndex = 5;
        window.KeyTextInput("!");
        Press(Key.Delete);
        Settle();
        Assert.True(content.IsFocused);
        Assert.Equal("Hello!", RichText.Read(Session.SelectedTile!.Modules[0].Settings["content"]).Text);
    }

    [AvaloniaFact]
    public void Looking_at_every_setting_changes_nothing()
    {
        window.New(1920, 1080);
        Session.Open(MadeOnWindows.Create(), null);
        string before = Session.File!.Root.ToJsonString();
        Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);
        Session.SelectTab(0);
        foreach (var tile in Session.Tab!.Tiles.ToList())
        {
            Session.SelectTile(tile.Id);
            foreach (string page in new[] { "Modules", "Formatting", "Modules" })
            {
                Click(WithText(page));
                if (page == "Formatting") continue;
                foreach (var module in Session.SelectedTile!.Modules) Click(Find<Button>(Desktop.Inspector.ModuleTitle(module)));
            }
        }
        Assert.Equal(before, Session.File!.Root.ToJsonString());
        Assert.False(Session.HasUnsavedChanges);
    }

    [AvaloniaFact]
    public void Shows_a_service_dashboard_and_runs_it_live()
    {
        string path = Path.Combine(folder, "Sunday.relay");
        Sample().Save(path);
        window.OpenFile(path);
        for (int i = 0; i < 200 && !Session.IsOpen; i++) { Thread.Sleep(5); Settle(); }
        Assert.Equal("Sunday — Relay", window.Title);
        Snapshot("canvas");

        Session.SelectTile(Session.Tab!.Tiles.First(t => t.Name == "Stage Notes").Id);
        Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);
        Snapshot("inspector-modules");
        Click(WithText("Formatting"));
        Snapshot("inspector-formatting");
        Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);
        Press(Key.S, RawInputModifiers.Control | RawInputModifiers.Alt);
        Snapshot("sidebar");
        Press(Key.K, RawInputModifiers.Control);
        Snapshot("command-palette");
        Press(Key.Escape);
        Assert.False(Session.HasUnsavedChanges);

        Press(Key.L, RawInputModifiers.Control);
        Assert.True(Session.IsLive);
        Assert.Equal(WindowState.FullScreen, window.WindowState);
        Snapshot("live");
        Press(Key.Escape);
        Assert.False(Session.IsLive);
        Assert.False(Session.HasUnsavedChanges);
    }

    [AvaloniaFact]
    public void A_damaged_file_leaves_the_open_dashboard_alone()
    {
        window.New(1920, 1080);
        Session.AddTile();
        string path = Path.Combine(folder, "bad.relay");
        File.WriteAllText(path, "{");
        window.OpenFile(path);
        for (int i = 0; i < 100 && !window.GetVisualDescendants().OfType<TextBlock>().Any(t => t.Text == "Couldn't open the dashboard"); i++) { Thread.Sleep(5); Settle(); }
        Click(WithText("OK"));
        Assert.Single(Session.Tab!.Tiles);
    }

    [AvaloniaFact]
    public void Closing_with_unsaved_work_asks_first()
    {
        window.New(1920, 1080);
        Session.AddTile();
        window.Close();
        Settle();
        Assert.True(window.IsVisible);
        Click(WithText("Cancel"));
        Assert.True(window.IsVisible);
        Assert.Single(Session.Tab!.Tiles);
    }

    private static DashboardFile Sample()
    {
        var file = DashboardFile.CreateNew(1728, 1117);
        var tab = file.Tabs[0];
        tab.Name = "Sample Service";
        JsonObject Tile(string name, double x, double y, double w, double h, params JsonObject[] modules)
        {
            var tile = TileModel.Create(name, x, y, w, h, null);
            for (int i = 0; i < modules.Length; i++)
            {
                modules[i]["order"] = i;
                tile.Arr("modules")!.Add(modules[i]);
            }
            tab.TileArray.Add(tile);
            return tile;
        }
        JsonObject Row(string title, string time, string length, string key, bool header = false) => new()
        {
            ["id"] = Json.NewId(), ["title"] = title, ["lengthText"] = length, ["keyText"] = key, ["isHeader"] = header,
            ["timeTextsByLabel"] = new JsonObject { ["9:00"] = time },
        };
        tab.Json["serviceTypeName"] = "Sunday Morning";
        tab.Json["planTitle"] = "Sample plan";
        tab.Json["pcoCachedRundownRows"] = new JsonArray(
            Row("Pre-service", "", "", "", true), Row("Walk-in music", "8:50", "10:00", ""), Row("Service", "", "", "", true),
            Row("Welcome", "9:00", "3:00", ""), Row("Opening song", "9:03", "5:12", "G"), Row("Second song", "9:08", "4:40", "D"), Row("Message", "9:13", "32:00", ""));
        Tile("Run of Show", 60, 120, 560, 470, new JsonObject { ["id"] = Json.NewId(), ["kind"] = new JsonObject { ["type"] = "pcoRundown" } });
        var clock = Tile("Clock", 660, 120, 460, 220, ModuleModel.CreateTime());
        clock["backgroundGradient"] = new JsonObject { ["startColor"] = new RelayColor(0.08, 0.22, 0.45).ToJson(), ["endColor"] = RelayColor.Black.ToJson(), ["direction"] = "down" };
        var countdown = ModuleModel.CreateTime("countdown");
        Tile("Countdown", 1160, 120, 460, 220, countdown)["border"] = new JsonObject { ["color"] = RelayColor.White.Faded(0.35).ToJson(), ["width"] = 2.0 };
        var notes = Tile("Stage Notes", 660, 380, 460, 210, ModuleModel.CreateText("Drum riser moves stage left after the opening song."));
        notes["showsTitle"] = true;
        Tile("Host", 1160, 380, 460, 90, ModuleModel.CreatePerson("Sam", "Lee", "Host"));
        Tile("Spectrum", 1160, 500, 460, 180, new JsonObject { ["id"] = Json.NewId(), ["kind"] = new JsonObject { ["type"] = "rta", ["rta"] = new JsonObject() } });
        Tile("", 660, 630, 460, 180);
        return file;
    }

    [AvaloniaFact]
    public void Appearance_changes_panels_at_once_and_leaves_the_canvas_black()
    {
        window.New(1920, 1080);
        Session.AddTile((400, 300));
        window.OpenSettings("General");
        Click(WithText("Light"));
        Assert.Equal("light", AppSettings.Load(Path.Combine(folder, "settings.json")).Appearance);
        var title = window.GetVisualDescendants().OfType<TextBlock>().First(t => t.IsEffectivelyVisible && t.Text == "Choose how Relay looks.");
        Assert.True(Brightness(title.Foreground) < 60);
        var empty = window.GetVisualDescendants().OfType<TextBlock>().First(t => t.Text == "Double-click to add content and edit.");
        Assert.True(Brightness(empty.Foreground) > 200);
        Assert.Equal(Avalonia.Styling.ThemeVariant.Dark, empty.ActualThemeVariant);
        Snapshot("settings-light");
        Click(WithText("Dark"));
        title = window.GetVisualDescendants().OfType<TextBlock>().First(t => t.IsEffectivelyVisible && t.Text == "Choose how Relay looks.");
        Assert.True(Brightness(title.Foreground) > 200);

        static double Brightness(Avalonia.Media.IBrush? brush) => Assert.IsAssignableFrom<Avalonia.Media.ISolidColorBrush>(brush).Color is var c ? (c.R + c.G + c.B) / 3.0 : 0;
    }
}
