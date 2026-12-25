using System.Reflection;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>ProPresenter and Resolume tiles and their settings, against pretend gear.</summary>
public sealed partial class WindowTests
{
    private Connections Saved => window.Modules.Gear.Connections;

    private JsonObject Module(JsonObject module, string config, params (string Key, JsonNode Value)[] settings)
    {
        foreach (var (key, value) in settings) module.Obj(config)![key] = value;
        return module;
    }

    private void AddWall()
    {
        gear.Web[FakeGear.WallRead] = FakeGear.Composition();
        gear.Sockets[FakeGear.Wall] = new();
        foreach (var profile in Saved.Resolume) Saved.Remove("resolume", profile.Id);
        Saved.Put("resolume", ResolumeProfile.Create("Front Wall", "10.0.0.5"));
    }

    private void AddSlides()
    {
        gear.AddProPresenter();
        Saved.Put("proPresenter", ProPresenterProfile.Create("Main Room", "10.0.0.6"));
    }

    /// <summary>Shows tiles that were put straight into the file.</summary>
    private void DrawTiles()
    {
        Session.SetLive(true);
        Session.SetLive(false);
        Settle();
    }

    [AvaloniaFact]
    public void Every_icon_draws()
    {
        foreach (var field in typeof(Icons).GetFields(BindingFlags.Public | BindingFlags.Static).Where(f => f.FieldType == typeof(string)))
        {
            string path = (string)field.GetValue(null)!;
            Assert.StartsWith("M", path);
            var bounds = Geometry.Parse(path).Bounds;
            Assert.True(bounds.Width > 0 || bounds.Height > 0, field.Name);
            Assert.True(new Rect(-0.5, -0.5, 25, 25).Contains(bounds), $"{field.Name} {bounds}");
        }
    }

    [AvaloniaFact]
    public async Task Resolume_tiles_show_the_layers()
    {
        window.New(1920, 1080);
        AddWall();
        AddTile("Wall", 40, 40, 800, 420, ModuleModel.CreateResolume());
        AddTile("Playing", 880, 40, 800, 420, Module(ModuleModel.CreateResolume(), "resolumeConfig", ("view", "nowPlaying")));
        AddTile("One", 40, 500, 800, 300, Module(ModuleModel.CreateResolume(), "resolumeConfig", ("view", "nowPlaying"),
            ("layerSelection", new JsonObject { ["layer"] = new JsonObject { ["index"] = 4, ["name"] = "Videos" } })));
        DrawTiles();
        await Until(() => Shows("0:40 left") && Shows("Videos · Welcome Video"));
        Assert.True(Shows("Bypassed"));
        Assert.True(Shows("Lower Thirds · 60% opacity"));
        Assert.True(Shows("Deck: Deck 1 · 124 BPM"));
        Snapshot("resolume");

        gear.Web.Clear();
        gear.Now += TimeSpan.FromSeconds(31);
        await Until(() => Shows("Can't reach Resolume") && Shows("Nothing is listening at that address."));
        Snapshot("resolume-offline");
    }

    [AvaloniaFact]
    public async Task ProPresenter_tiles_follow_the_slides_in_Live_Mode()
    {
        window.New(1920, 1080);
        AddSlides();
        (string, JsonNode)[] all = [("showSlideNumbers", true), ("showGroupName", true), ("showGroupColor", true)];
        AddTile("Slides", 40, 40, 600, 420, Module(ModuleModel.CreateProPresenter(), "proPresenterConfig", all));
        AddTile("Timers", 680, 40, 560, 260, Module(ModuleModel.CreateProPresenter(), "proPresenterConfig", ("dataMode", "timersCurrent")));
        AddTile("Message", 680, 340, 560, 260, Module(ModuleModel.CreateProPresenter(), "proPresenterConfig", ("dataMode", "stageMessage")));
        AddTile("Video", 1280, 40, 560, 260, Module(ModuleModel.CreateProPresenter(), "proPresenterConfig", ("dataMode", "timerVideoCountdown"), ("showHostAndPort", true)));
        DrawTiles();
        window.Modules.Gear.Paused.Clear();
        await Until(() => Shows("Connected"));
        Assert.False(Shows("1/4"));

        Session.SetLive(true);
        await Until(() => Shows("1/4") && Shows("3/4") && Shows("Wrap it up") && Shows("00:01:12"));
        Assert.True(Shows("Amazing grace\nhow sweet the sound"));
        Assert.True(Shows("Verse 1"));
        Assert.True(Shows("10.0.0.6:1025"));
        Snapshot("propresenter");

        gear.Web.Clear();
        await Until(() => Shows("Offline") && !Shows("1/4"));
        Snapshot("propresenter-offline");
    }

    [AvaloniaFact]
    public void ProPresenter_without_a_connection_says_what_to_do()
    {
        window.New(1920, 1080);
        AddTile("Slides", 40, 40, 600, 420, ModuleModel.CreateProPresenter());
        DrawTiles();
        Assert.True(Shows("Not set up"));
    }

    [AvaloniaFact]
    public async Task Settings_adds_tests_and_turns_off_a_Resolume()
    {
        window.New(1920, 1080);
        gear.Web[FakeGear.WallRead] = FakeGear.Composition();
        window.OpenSettings("Resolume");
        await Until(() => Shows("Connection failed"));
        Click(WithText("Add Profile"));
        Type("Name", "Front Wall");
        Type("Host / IP", "");
        Assert.False(WithText("Save").IsEffectivelyEnabled);
        Type("Host / IP", "10.0.0.5");
        Click(WithText("Save"));
        await Until(() => ShowsPart("Connected · "));
        Snapshot("settings-resolume");
        Assert.Equal(["Localhost", "Front Wall"], Saved.Resolume.Select(p => p.Name));
        Click(Find<ToggleButton>("Localhost enabled"));
        Assert.True(Shows("Disabled"));
        Assert.Equal("Front Wall", Saved.ResolumeFor(null)?.Name);

        Type("Search settings", "slides");
        Assert.False(Shows("Network"));
        Press(Key.Enter);
        Assert.True(Shows("No saved connections yet. Click Add Profile."));
        Type("Search settings", "zzz");
        Assert.True(Shows("No settings match “zzz”."));
    }

    private void Choose(string menu, string choice)
    {
        Find<ComboBox>(menu).SelectedItem = choice;
        Settle();
    }

    private void Type(string field, string text)
    {
        var box = Find<TextBox>(field);
        box.Focus();
        box.SelectAll();
        if (text.Length == 0) Press(Key.Back);
        else window.KeyTextInput(text);
        Settle();
    }

    [AvaloniaFact]
    public async Task Settings_adds_a_ProPresenter_and_picks_the_active_one()
    {
        window.New(1920, 1080);
        gear.AddProPresenter();
        window.OpenSettings("ProPresenter");
        Click(WithText("Add Profile"));
        Type("Name", "Main Room");
        Type("Host / IP", "10.0.0.6");
        Type("Password / Token (optional)", "secret");
        Snapshot("settings-propresenter-edit");
        Click(WithText("Save"));
        await Until(() => ShowsPart("Connected · "));
        Assert.Equal("secret", gear.Asked.Last().Password);
        Saved.Put("proPresenter", ProPresenterProfile.Create("Youth", "10.0.0.7"));
        Settle();
        Click(Find<Button>("Use this connection"));
        Assert.Equal("Youth", Saved.ProPresenterFor(null)?.Name);
        Snapshot("settings-propresenter");

        // Cancel leaves the connection as it was.
        Click(WithText("Main Room"));
        Type("Name", "Changed");
        Click(WithText("Cancel"));
        Assert.True(Shows("Main Room"));
    }

    [AvaloniaFact]
    public async Task The_sidebar_changes_ProPresenter_and_Resolume_modules()
    {
        window.New(1920, 1080);
        AddWall();
        AddSlides();
        Session.AddTile();
        Session.AddModule(ModuleModel.CreateProPresenter());
        OpenSidebar();
        JsonObject Config(string key) => Session.SelectedTile!.Modules[^1].Json.Obj(key)!;
        Choose("Type", "Message");
        Assert.Equal("stageMessage", Config("proPresenterConfig").Str("dataMode"));
        Click(ScrolledTo(WithText("Audience")));
        Click(ScrolledTo(Find<ToggleButton>("Repeat indefinitely")));
        Assert.True(Config("proPresenterConfig").Bool("audienceMessageFlashIndefinite"));
        Assert.Null(Config("proPresenterConfig").Bool("stageMessageFlashIndefinite"));
        Snapshot("sidebar-propresenter");

        Session.AddModule(ModuleModel.CreateResolume());
        Click(WithText("Resolume"));
        Click(ScrolledTo(WithText("Now playing")));
        await Until(() => Find<ComboBox>("Layer").Items.Count == 5);
        Choose("Layer", "4 · Videos");
        Assert.Equal("""{"layer":{"index":4,"name":"Videos"}}""", Config("resolumeConfig")["layerSelection"]!.ToJsonString());
        Snapshot("sidebar-resolume");
        Choose("Layer", "All playing layers");
        Assert.Equal("""{"all":{}}""", Config("resolumeConfig")["layerSelection"]!.ToJsonString());
    }
}
