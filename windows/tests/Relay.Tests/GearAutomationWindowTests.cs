using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>Automations that send to gear and other apps, and gear that sets them off, against pretend gear.</summary>
public sealed partial class WindowTests
{
    private (NodeRun Run, string Detail)? Status(string id) => Automations.Runtime.Status(id) is { } s ? (s.Run, s.Detail) : null;
    private int Fires(string id) => Automations.Runtime.Fires(id)?.Count ?? 0;

    [AvaloniaFact]
    public async Task Automations_send_to_gear_and_music()
    {
        OpenAutomation();
        AddSlides();
        AddWall();
        gear.AddKlang();
        var klang = AddDevice(DeviceProfile.Klang, "Monitors", "10.0.0.40");
        music.Now = Song();
        gear.Web[FakeGear.Slides + "/v1/macros"] = """[{"id":{"uuid":"M1","name":"Walk-in Lights","index":0}}]""";
        gear.Web[FakeGear.Slides + "/v1/macro/M1/trigger"] = "";
        gear.Web[FakeGear.Wall + "/api/v1/composition/layers/4/clips/1/connect"] = "";
        string go = AddNode("moduleGroup.manualTrigger", 300, 400);
        string slides = AddNode("action.proPresenterTrigger", 900, 300, ("triggerPath", "/v1/macro/M1/trigger"), ("targetName", "Walk-in Lights"));
        string wall = AddNode("action.resolumeTrigger", 900, 700, ("layerIndex", 4), ("clipIndex", 1), ("targetName", "Welcome Video"), ("layerName", "Videos"));
        string cue = AddNode("action.klang", 1500, 300, ("deviceId", klang.Id), ("mix", 1));
        string fade = AddNode("action.musicPlayer", 1500, 800, ("kind", "pause"));
        foreach (string to in new[] { slides, wall, cue, fade }) Link(go, to);
        Board.Fit();
        await Task.Delay(300);
        Settle();
        Snapshot("automation-gear-actions");
        Assert.True(ShowsPart("Control is off for Monitors."));
        Snapshot("automation-gear-actions");

        // Nothing is sent just by looking.
        Assert.DoesNotContain(gear.Asked, a => a.Url.EndsWith("/trigger") || a.Url.EndsWith("/connect"));
        Assert.Empty(music.Sent);

        Session.SetLive(true);
        AutomationSandbox.Shared.SetOn(true);
        await Automations.Runtime.Fire(go);
        Assert.Equal((NodeRun.NotSent, "Sandbox: Macro Walk-in Lights"), Status(slides));
        Assert.Contains("Would fail. Control is off for Monitors.", Status(cue)!.Value.Detail);
        Assert.Equal("Sandbox: Fire Clip ‘Welcome Video’", Status(wall)!.Value.Detail);
        Assert.Empty(music.Sent);
        AutomationSandbox.Shared.SetOn(false);

        Saved.EditSettings("klangControl", o => o[klang.Id] = new JsonObject { ["isEnabled"] = true });
        // Two presses closer together than this count as one.
        await Task.Delay(300);
        await Automations.Runtime.Fire(go);
        await Until(() => new[] { slides, wall, cue, fade }.All(n => Status(n)?.Run == NodeRun.Sent));
        Assert.Contains(gear.Asked, a => a is { Method: "GET", Url: FakeGear.Slides + "/v1/macro/M1/trigger" });
        Assert.Contains(gear.Asked, a => a is { Method: "POST", Url: FakeGear.Wall + "/api/v1/composition/layers/4/clips/1/connect" });
        Assert.Contains(gear.Heard, m => m.StartsWith("/KLANGfabrik/control/AssignCueOut"));
        Assert.Equal(1, window.Modules.Gear.CuedMixes[klang.Id]);
        Assert.Equal(MusicVerb.Pause, Assert.Single(music.Sent).Verb);

        // What it says when gear is gone.
        gear.Web.Clear();
        gear.Now += TimeSpan.FromSeconds(5);
        await Task.Delay(300);
        await Automations.Runtime.Fire(go);
        await Until(() => Status(slides)?.Run == NodeRun.Failed && Status(wall)?.Run == NodeRun.Failed);
        Assert.Equal("Can’t reach Resolume at 10.0.0.5:8080.", Status(wall)!.Value.Detail);
    }

    [AvaloniaFact]
    public async Task Gear_sets_automations_off_in_Live_Mode()
    {
        OpenAutomation();
        AddSlides();
        var rack = AddRack();
        music.Now = Song();
        string say = AddNode("action.notify", 1500, 300, ("message", "Now"));
        string Trigger(string kind, double x, double y, params (string, JsonNode)[] settings)
        {
            string id = AddNode(kind, x, y, settings);
            Link(id, say);
            return id;
        }
        string slide = Trigger("moduleGroup.proPresenterTrigger", 300, 300, ("cooldownSeconds", 0));
        string chorus = Trigger("moduleGroup.proPresenterTrigger", 300, 800, ("filter", "chorus"), ("cooldownSeconds", 0));
        string battery = Trigger("moduleGroup.shure", 900, 300, ("deviceID", rack.Id), ("anyChannel", true));
        string song = Trigger("moduleGroup.musicPlayer", 300, 1300, ("cooldownSeconds", 0));
        string time = Trigger("moduleGroup.timecodeTrigger", 900, 1100, ("timecode", "01:00:00:10"));
        Board.Fit();
        Settle();
        Snapshot("automation-gear-triggers");
        await Task.Delay(200);
        Assert.Empty(gear.Asked);
        Assert.Empty(gear.Heard);

        Session.SetLive(true);
        await Until(() => Fires(battery) == 1);
        await Until(() => window.Modules.Gear.ProPresenter.Running.Any(p => p.SucceededAt is not null));
        await Task.Delay(300);
        // The first look isn't a change.
        Assert.Equal((0, 0), (Fires(slide), Fires(song)));

        gear.Web[FakeGear.Slides + "/v1/presentation/slide_index"] = """{"presentation_index":{"index":3}}""";
        gear.Web[FakeGear.Slides + "/v1/status/slide"] = """{"current":{"text":"My chains are gone","notes":"","uuid":"c"},"next":{"text":"","notes":"","uuid":""}}""";
        gear.Now += TimeSpan.FromSeconds(1);
        await Until(() => Fires(slide) == 1 && Fires(chorus) == 1);
        music.Now = Song() with { Track = new("t2", "Evening Light", "The Example Band", "Test Album", 200) };
        await Until(() => Fires(song) == 1);

        var start = gear.Now;
        foreach (var (message, at) in TimecodeSignal.Midi(TimecodeValueAt(0, 59, 59, 20), 1, 25, 2))
        {
            gear.Now = start + TimeSpan.FromSeconds(at);
            midi.PlayFrom("Pro Tools", message);
            await Task.Delay(1);
            if (at * 25 % 5 < 0.3) await Task.Delay(50);
        }
        await Until(() => Fires(time) == 1);

        Session.SetLive(false);
        await Until(() => !window.Modules.Gear.ProPresenter.Running.Any() && !window.Modules.Gear.Shure.Running.Any());
    }

    [AvaloniaFact]
    public async Task A_DAWs_lights_set_off_its_trigger()
    {
        window.New(1920, 1080);
        AddTile("Pro Tools", 60, 80, 460, 320, Module(ModuleModel.CreateDawTransport(), "dawTransportConfig", ("midiInputSourceID", midi.Inputs[1].Id)));
        DrawTiles();
        Click(Find<Button>("Automation"));
        string plays = AddNode("moduleGroup.dawTransportTrigger", 300, 300), stops = AddNode("moduleGroup.dawTransportTrigger", 300, 700, ("event", "stopped"));
        string say = AddNode("action.notify", 900, 300, ("message", "Rolling"));
        Link(plays, say);
        Link(stops, say);
        Session.SetLive(true);
        void Light(byte light)
        {
            midi.PlayFrom("Pro Tools", 0xB0, 0x0C, 0x0E);
            midi.PlayFrom("Pro Tools", 0xB0, 0x2C, light);
        }
        // What it was doing already isn't news.
        Light(0x43);
        await Task.Delay(1300);
        Assert.Equal((0, 0), (Fires(plays), Fires(stops)));
        Light(0x03);
        Light(0x44);
        await Until(() => Fires(plays) == 1);
        Light(0x04);
        Light(0x43);
        await Until(() => Fires(stops) == 1);
    }

    [AvaloniaFact]
    public async Task Buttons_send_to_KLANG_and_music()
    {
        window.New(1920, 1080);
        gear.AddKlang();
        var klang = AddDevice(DeviceProfile.Klang, "Monitors", "10.0.0.40");
        Saved.EditSettings("klangControl", o => o[klang.Id] = new JsonObject { ["isEnabled"] = true });
        Session.AddTile(module: ModuleModel.CreateButton());
        OpenSidebar();
        foreach (string kind in new[] { "KLANG", "Music" })
        {
            ((MenuFlyout)WithText("Add command").Flyout!).Items.OfType<MenuItem>().Single(i => (string?)i.Header == kind).RaiseEvent(new(MenuItem.ClickEvent));
            Settle();
        }
        Choose("Processor", "Monitors");
        Choose("Player", "Apple Music app on this PC");
        ScrolledTo(Find<ComboBox>("Processor"));
        Snapshot("button-gear-commands");
        var actions = Session.SelectedTile!.Modules[0].Settings.Arr("buttons")![0]!["actions"]!.AsArray().Select(a => a!["action"]!.AsObject()).ToList();
        Assert.Equal(["klang", "music"], actions.Select(a => a.Str("type")));
        Assert.Equal((klang.Id, "cue"), (actions[0].Obj("klang")!.Str("deviceId"), actions[0].Obj("klang")!.Str("kind")));
        Assert.Null(await Automations.Runtime.RunButton(actions[0], false));
        Assert.Null(await Automations.Runtime.RunButton(actions[1], false));
        Assert.Contains(gear.Heard, m => m.StartsWith("/KLANGfabrik/control/AssignCueOut"));
        Assert.Equal(MusicVerb.Toggle, Assert.Single(music.Sent).Verb);
        Saved.EditSettings("klangControl", o => o[klang.Id] = new JsonObject { ["isEnabled"] = false });
        Assert.Equal("Control is off for Monitors. Turn it on in Settings › External Devices.", await Automations.Runtime.RunButton(actions[0], false));
    }

    [AvaloniaFact]
    public async Task A_loud_room_sets_off_its_trigger()
    {
        window.New(1920, 1080);
        var front = AddInput("Front of House", 110);
        AddTile("Meter", 40, 40, 560, 460, Kind(ModuleModel.CreateSplMeter(), ("inputID", front.Id)));
        DrawTiles();
        Click(Find<Button>("Automation"));
        string loud = AddNode("moduleGroup.dbThreshold", 300, 300, ("threshold", 85.0)), say = AddNode("action.notify", 900, 300, ("message", "Loud"));
        Link(loud, say);
        Session.SetLive(true);
        await Until(() => audio.Open.Count == 1);
        await Play(1000, 0.001, 0.6);
        await Task.Delay(200);
        Assert.Equal(0, Fires(loud));
        await Play(1000, 0.5, 1);
        await Until(() => Fires(loud) > 0);
    }

    [AvaloniaFact]
    public async Task Gear_nodes_have_the_Macs_settings()
    {
        OpenAutomation();
        AddSlides();
        AddWall();
        var rack = AddRack();
        gear.Web[FakeGear.Slides + "/v1/looks"] = """[{"id":{"uuid":"L1","name":"Lower Thirds","index":0}}]""";
        string slides = AddNode("action.proPresenterTrigger", 300, 300);
        Board.Fit();
        Settle();
        JsonObject Now(string id) => Graph.Settings(Graph.Nodes[id]);
        Choose("Action", "Look");
        await Until(() => Find<ComboBox>("Look").ItemCount == 2);
        Choose("Look", "Lower Thirds");
        Assert.Equal(("/v1/look/L1/trigger", "Lower Thirds"), (Now(slides).Str("triggerPath"), Now(slides).Str("targetName")));
        Choose("Action", "Go to Slide (active presentation)");
        Fill("Slide number", "5");
        Assert.Equal("/v1/presentation/active/4/trigger", Now(slides).Str("triggerPath"));

        Session.EditBoard("Remove", g => g.Remove([slides]));
        string wall = AddNode("action.resolumeTrigger", 300, 300);
        Settle();
        await Until(() => Find<ComboBox>("Clip").ItemCount == 4);
        Choose("Clip", "Lower Thirds › Logo");
        Assert.Equal((2, 1, "Logo", "Lower Thirds"), (Now(wall).Int("layerIndex"), Now(wall).Int("clipIndex"), Now(wall).Str("targetName"), Now(wall).Str("layerName")));

        Session.EditBoard("Remove", g => g.Remove([wall]));
        string mic = AddNode("moduleGroup.shure", 300, 300);
        Settle();
        Choose("Device", "Rack A");
        Choose("Channel", "Any Channel");
        Choose("Trigger", "RF below");
        Assert.Equal((rack.Id, true, "rfBelow", 2.0), (Now(mic).Str("deviceID"), Now(mic).Bool("anyChannel"), Now(mic).Str("triggerKind"), Now(mic).Num("threshold")));
        Assert.True(ShowsPart("Fires once for each channel when the problem starts"));
    }
}
