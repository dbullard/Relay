using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Timecode;
using Xunit;

namespace Relay.Tests;

/// <summary>What automations send to gear, and when gear sets them off.</summary>
public sealed class GearAutomationTests
{
    [Theory]
    [InlineData("/v1/trigger/next", null, "slideNext")]
    [InlineData("v1/trigger/audio/previous", null, "audioPrevious")]
    [InlineData("relay:clear-all-layers", null, "clearAll")]
    [InlineData("/v1/clear/layer/video_input", null, "clearLayer")]
    [InlineData("/v1/macro/M1/trigger", null, "macro")]
    [InlineData("/v1/timer/T1/reset", null, "timer")]
    [InlineData("/v1/timers/stop", null, "allTimers")]
    [InlineData("/v1/message/X/trigger", "POST", "showMessage")]
    [InlineData("/v1/stage/message", "PUT", "showStageMessage")]
    [InlineData("/v1/stage/message", "DELETE", "hideStageMessage")]
    [InlineData("/v1/presentation/active/4/trigger", null, "goToCue")]
    [InlineData("/v1/something/new", null, "custom")]
    public void ProPresenter_actions_read_back_from_their_request(string path, string? method, string kind)
    {
        var settings = new JsonObject { ["triggerPath"] = path };
        if (method is not null) settings["method"] = method;
        var command = ProPresenterCommand.From(settings);
        Assert.Equal(kind, command.Kind);
        if (kind == "custom") return;
        var saved = new JsonObject();
        command.Save(saved, "Name");
        Assert.Equal(command, ProPresenterCommand.From(saved));
        Assert.Equal(path.TrimStart('/'), saved.Str("triggerPath")!.TrimStart('/'));
        Assert.Equal(method, saved.Str("method"));
    }

    [Fact]
    public void An_action_that_picks_something_needs_it_picked()
    {
        var macro = ProPresenterCommand.From(new() { ["triggerPath"] = "/v1/trigger/next" }).As("macro");
        Assert.Equal("Choose a macro in the node’s settings.", macro.Problem([]));
        Assert.Null((macro with { Target = "M" }).Problem([]));
        Assert.Equal("Macro Lights", (macro with { Target = "M" }).Describe(new() { ["targetName"] = "Lights" }));
        Assert.Equal("K", new ProPresenterCommand("showMessage", Target: "K").As("hideMessage").Target);
        Assert.Equal("", new ProPresenterCommand("macro", Target: "K").As("look").Target);
    }

    private static ResolumeComposition Wall(params string[] videos) => ResolumeComposition.Parse(new()
    {
        ["columns"] = new JsonArray(new JsonObject { ["name"] = new JsonObject { ["value"] = "Walk-in" } }),
        ["layers"] = new JsonArray([.. videos.Select(name => new JsonObject { ["name"] = new JsonObject { ["value"] = "Videos" },
            ["clips"] = new JsonArray(new JsonObject { ["id"] = 1, ["name"] = new JsonObject { ["value"] = name }, ["connected"] = new JsonObject { ["value"] = "Disconnected" } }) })]),
    });

    [Fact]
    public void A_Resolume_clip_that_moved_is_found_by_its_name()
    {
        var logo = new ResolumeTarget(false, 1, 1, null, "Logo", "Videos");
        Assert.Equal("/api/v1/composition/layers/1/clips/1/connect", logo.Find(Wall("Logo", "Other")).Path);
        Assert.Equal("/api/v1/composition/layers/2/clips/1/connect", logo.Find(Wall("Other", "Logo")).Path);
        Assert.Contains("not found", logo.Find(Wall("Other")).Problem);
        Assert.Contains("more than one place", logo.Find(Wall("Other", "Logo", "Logo")).Problem);
        Assert.Equal("/api/v1/composition/columns/1/connect", new ResolumeTarget(true, null, null, 1, "Walk-in", "").Find(Wall()).Path);
        Assert.Equal("Choose a clip or column first.", new ResolumeTarget(false, null, null, null, "", "").Find(Wall()).Problem);
    }

    private static TimecodeReading At(string text, TimecodeStatus status = TimecodeStatus.Locked) => new(status, TimecodeRate.Fps25, TimecodeTrigger.Parse(text)!.Value.Number(TimecodeRate.Fps25));

    [Fact]
    public void Timecode_fires_when_it_plays_past_the_cue_and_not_when_it_jumps()
    {
        var cue = new JsonObject { ["event"] = "atTimecode", ["timecode"] = "01:00:10:00" };
        Assert.True(TimecodeTrigger.Fires(cue, At("01:00:09:24"), At("01:00:10:00")));
        Assert.True(TimecodeTrigger.Fires(cue, At("01:00:09:10"), At("01:00:10:12")));
        Assert.False(TimecodeTrigger.Fires(cue, At("01:00:10:00"), At("01:00:10:01")));
        Assert.False(TimecodeTrigger.Fires(cue, At("01:00:05:00"), At("01:00:20:00")));
        Assert.False(TimecodeTrigger.Fires(cue, At("01:00:10:01"), At("01:00:09:00")));
        Assert.False(TimecodeTrigger.Fires(cue, null, At("01:00:10:00")));
        // Parked on the cue, then Play.
        Assert.True(TimecodeTrigger.Fires(cue, At("01:00:10:00", TimecodeStatus.Stopped), At("01:00:10:01")));

        var started = new JsonObject { ["event"] = "started" };
        Assert.False(TimecodeTrigger.Fires(started, null, At("01:00:00:00")));
        Assert.True(TimecodeTrigger.Fires(started, new(TimecodeStatus.Starting), At("01:00:00:00")));
        Assert.True(TimecodeTrigger.Fires(new() { ["event"] = "stopped" }, At("01:00:00:00"), At("01:00:00:00", TimecodeStatus.Stopped)));
        Assert.Null(TimecodeTrigger.Parse("25:00:00:00"));
        Assert.Null(TimecodeTrigger.Parse("1:2:3"));
    }

    [Fact]
    public void ProPresenter_changes_name_what_changed()
    {
        var before = new ProPresenterState { Timers = [new("1", "Sermon", "00:30:00", "stopped"), new("2", "Preservice", "00:04:30", "running")] };
        var now = before with { Timers = [new("1", "Sermon", "00:30:00", "running"), new("2", "Preservice", "00:04:29", "running")] };
        Assert.Equal("Sermon", Assert.Single(ProPresenterChanges.Between(before, now, "timerChanged")).Name);
        Assert.Empty(ProPresenterChanges.Between(before, now, "messageChanged"));
        Assert.True(ProPresenterChanges.Passes(" sermon ", "Sermon"));
        Assert.False(ProPresenterChanges.Passes("Sermon", null));
    }

    // Wireless

    private DateTimeOffset clock = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero);

    /// <summary>Asks once a second, as the app does.</summary>
    private List<string> Watch(WirelessTriggers wireless, WirelessTrigger trigger, WirelessReceiver? receiver, int seconds)
    {
        var fires = new List<string>();
        for (int i = 0; i < seconds; i++)
        {
            fires.AddRange(wireless.Check([("n", trigger)], clock, _ => receiver).Select(f => f.Text));
            clock += TimeSpan.FromSeconds(1);
        }
        return fires;
    }

    private static WirelessTrigger Trigger(string kind, bool any = false, double cooldown = 0, bool isShure = true)
    {
        var settings = WirelessTrigger.Create();
        (settings["deviceID"], settings["cooldownSeconds"]) = ("d", cooldown);
        WirelessTrigger.SetKind(settings, kind, isShure);
        settings[any ? "anyChannel" : "channelIndex"] = any ? true : 1;
        return WirelessTrigger.From(settings, isShure);
    }

    private static WirelessReceiver Rack(bool connected = true, params TriggerReading[] channels) => new("Rack A", connected, channels);

    [Fact]
    public void A_dropped_receiver_fires_once_and_again_when_it_is_back()
    {
        var (gone, back) = (new WirelessTriggers(), new WirelessTriggers());
        Assert.Empty(Watch(gone, Trigger("disconnected"), Rack(false), 20));
        Assert.Empty(Watch(gone, Trigger("disconnected"), Rack(), 5));
        Assert.Empty(Watch(gone, Trigger("disconnected"), Rack(false), 3));
        Assert.Equal(["Rack A disconnected"], Watch(gone, Trigger("disconnected"), Rack(false), 60));

        Watch(back, Trigger("reconnected"), Rack(), 5);
        Assert.Empty(Watch(back, Trigger("reconnected"), Rack(false), 20));
        Assert.Equal(["Rack A reconnected"], Watch(back, Trigger("reconnected"), Rack(), 20));
        // Leaving Live Mode lets go of the receiver, which isn't a drop.
        Assert.Empty(Watch(back, Trigger("reconnected"), null, 20));
        Assert.Empty(Watch(back, Trigger("reconnected"), Rack(), 20));
    }

    [Fact]
    public void A_low_battery_repeats_on_one_channel_and_fires_once_on_any()
    {
        TriggerReading low = new(1, "Pastor", Battery: 12, IsOn: true), fine = new(2, "Host", Battery: 80, IsOn: true), off = new(3, "Spare", Battery: 5);
        Assert.Equal(["Pastor, 12%", "Pastor, 12%"], Watch(new(), Trigger("batteryBelow", cooldown: 30), Rack(true, low, fine), 60));
        var any = new WirelessTriggers();
        Assert.Equal(["Pastor, 12%"], Watch(any, Trigger("batteryBelow", true), Rack(true, low, fine, off), 60));
        // A reading that flickers is still the same problem.
        Assert.Empty(Watch(any, Trigger("batteryBelow", true), Rack(true, low with { Battery = 30 }, fine), 10));
        Assert.Empty(Watch(any, Trigger("batteryBelow", true), Rack(true, low), 5));
        Watch(any, Trigger("batteryBelow", true), Rack(true, low with { Battery = 90 }), 40);
        Assert.Equal(["Pastor, 12%; Host, 9%"], Watch(any, Trigger("batteryBelow", true), Rack(true, low, fine with { Battery = 9 }), 5));
    }

    [Fact]
    public void Low_signal_waits_in_case_the_mic_was_switched_off()
    {
        var weak = new TriggerReading(1, "Pastor", Rf: 1, IsOn: true);
        var triggers = new WirelessTriggers();
        Assert.Empty(Watch(triggers, Trigger("rfBelow", true), Rack(true, weak), 10));
        Assert.Empty(Watch(triggers, Trigger("rfBelow", true), Rack(true, weak with { IsOn = false }), 10));
        Assert.Equal(["Pastor, RF 1 of 5"], Watch(triggers, Trigger("rfBelow", true), Rack(true, weak), 30));
    }

    [Fact]
    public void Kinds_an_older_Relay_does_not_know_are_saved_so_it_stays_quiet()
    {
        var settings = WirelessTrigger.Create();
        WirelessTrigger.SetKind(settings, "interference", true);
        Assert.Equal(("batteryBelow", -1.0, "interference"), (settings.Str("triggerKind"), settings.Num("threshold"), settings.Str("warningKind")));
        Assert.Equal("interference", WirelessTrigger.From(settings, true).Kind);
        WirelessTrigger.SetKind(settings, "rfBelow", false);
        Assert.False(settings.ContainsKey("warningKind"));
        settings["threshold"] = 25;
        Assert.Equal(0.3, WirelessTrigger.From(settings, false).Threshold);
    }
}
