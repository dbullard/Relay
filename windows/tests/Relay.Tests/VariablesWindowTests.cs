using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.SharedValues;
using Relay.Desktop;
using Xunit;
using Freshness = Relay.Core.SharedValues.Freshness;

namespace Relay.Tests;

/// <summary>The Variables window, and what uses Shared Values.</summary>
public sealed partial class WindowTests
{
    private SharedValueStore Values => window.Modules.Values.Store;

    [AvaloniaFact]
    public async Task Variables_are_listed_pinned_and_used_in_an_automation()
    {
        OpenAutomation();
        AddDevice(DeviceProfile.Shure, "Rack A", "10.0.0.20");
        window.Modules.Values.Update();
        Assert.Equal("09:41:00", Values.Text("clock_local_time"));
        Assert.Contains(Values.Values, v => v.Name == "integration_rack_a_enabled");
        Values.HearOsc("/lights/level", null, 40, null, DateTime.Now);
        Values.Create("service", new ValueBinding.Manual(), ValuePayload.Of("Sunday 9 AM"));

        window.Modules.OpenVariables(null);
        Settle();
        Snapshot("variables");
        Assert.True(ShowsPart("Sunday 9 AM"));
        Click(Find<Button>("Wireless"));
        Click(Find<Button>("Rack A"));
        Click(Find<Button>("CH 1"));
        Snapshot("variables-wireless");
        Click(Find<Button>("OSC"));
        Click(Find<Button>("/lights/level"));
        Assert.Equal("40", Values.Text("osc_lights_level"));
        Click(WithText("New Variable"));
        Snapshot("variables-new");
        Find<TextBox>("Variable name").Text = "Room";
        Find<TextBox>("Value").Text = "Main";
        Settle();
        Click(WithText("Add"));
        Assert.Equal("Main", Values.Text("room"));
        Click(WithText("Done"));

        string trigger = AddNode("moduleGroup.valueTrigger", 300, 300), variable = AddNode("utility.variable", 900, 300, ("name", "Now")), note = AddNode("action.notify", 1500, 300);
        Board.Fit();
        Settle();
        Assert.True(ShowsPart("Pick one with the # button"));
        Click(WithText("Use Universal Variable"));
        Click(Find<Button>("Manual"));
        Click(Find<Button>("Insert #{shared:service}"));
        Assert.Equal("#{shared:service}", Session.Board!.Settings(Session.Board.Nodes[variable]).Str("sharedValueToken"));
        Settle();
        Snapshot("variables-automation");
        Assert.True(ShowsPart("Source: #{shared:service}"));
        await Task.CompletedTask;
    }

    [AvaloniaFact]
    public void Text_tiles_show_live_values()
    {
        OpenAutomation();
        var value = Values.Create("speaker", new ValueBinding.Manual(), ValuePayload.Of("Sam"))!;
        Assert.Equal("Next: Sam", window.Modules.Fill("Next: #{shared:speaker}", null));
        var tile = new TextNoteView(() => new TextBlock { Text = window.Modules.Fill("#{speaker}", null) }, "#{speaker}", null, window.Modules);
        Assert.Equal("Sam", ((TextBlock)tile.Child!).Text);
        Values.SetManual(value.Id, ValuePayload.Of("Alex"));
        Assert.Equal("Alex", window.Modules.Fill("#speaker", null));
    }

    [AvaloniaFact]
    public async Task Variables_go_between_linked_computers()
    {
        using var mac = new TestComputer(network, "Stage Mac");
        mac.Session.AddTile(null, ModuleModel.CreateText("Now: #{song}, #{info.key}"));
        mac.Session.SelectTile(null);
        mac.Session.RenameTab("Stage");
        mac.Sharing.Share(0);
        string song = "Doxology";
        LinkedVariable Has(string name, JsonObject payload, string kind, string status = "live") => new(Relay.Core.Json.NewId(), name, payload, status, 788_000_000, kind);
        mac.Link.Variables.Here = () =>
        [
            new(Has("song", ValuePayload.Of(song).ToJson(), "manual"), null, null), new(Has("cue", ValuePayload.Of(4).ToJson(), "osc", "stale"), null, null),
            new(Has("info", ValuePayload.OfJson("""{"key":"G"}""").ToJson(), "integrations"), null, null), new(Has("battery", ValuePayload.Of(80).ToJson(), "wireless", "stale"), null, null),
        ];
        Sharing.Start();
        window.New(1920, 1080);
        Values.Create("song", new ValueBinding.Manual(), ValuePayload.Of("Mine"));
        Values.Create("only_here", new ValueBinding.Manual(), ValuePayload.Of("Yes"));
        await Until(() => Sharing.Nearby.Count == 1);
        _ = Sharing.Link(mac.Id, "connect");
        await Until(() => mac.Link.Requests.Count == 1);
        mac.Link.Approve(mac.Link.Requests[0].RequestId);
        string token = $"linked_{mac.Id.ToLowerInvariant().Replace('-', '_')}_";
        await Until(() => Values.Text(token + "song") == "Doxology" && Sharing.SharedBy(mac.Id).Count == 1 && Shows("Other Computers"));
        Assert.Equal((Freshness.Current, Freshness.Quiet, Freshness.OutOfDate),
            (Values.Reading(token + "song")!.Freshness, Values.Reading(token + "cue")!.Freshness, Values.Reading(token + "battery")!.Freshness));
        Assert.DoesNotContain(Values.Values, v => v.Name.StartsWith("linked_", StringComparison.Ordinal));
        await Until(() => mac.Link.Variables.Entries.Any(e => e.Value.Name == "only_here" && e.Value.Shown == "Yes"));

        // A joined tab says what it says on the computer that shares it.
        Choose(OthersMenu(), "Edit “Stage” Together");
        bool Says(string text) => window.GetVisualDescendants().OfType<TextBlock>().Any(t => t.IsEffectivelyVisible && (t.Inlines?.Text ?? t.Text) == text);
        await Until(() => Says("Now: Doxology, G"));
        Assert.Equal("Mine", window.Modules.Fill("#{song}", null));
        Assert.Equal("Yes", window.Modules.Fill("#{only_here}", Session.Tab));
        song = "Amazing Grace";
        await Until(() => Says("Now: Amazing Grace, G"));

        window.Modules.OpenVariables(null);
        Settle();
        Click(Find<Button>("From Linked Computers"));
        Click(Find<Button>("Stage Mac"));
        Click(window.GetVisualDescendants().OfType<Button>().Last(b => b.IsEffectivelyVisible && Avalonia.Automation.AutomationProperties.GetName(b) == "Manual"));
        Snapshot("variables-linked");
        Assert.True(ShowsPart("Amazing Grace"));
        Click(Find<Button>("From Shared Tabs"));
        Click(Find<Button>("Stage Mac"));
        Click(window.GetVisualDescendants().OfType<Button>().Last(b => b.IsEffectivelyVisible && Avalonia.Automation.AutomationProperties.GetName(b) == "Manual"));
        Snapshot("variables-shared-tab");
        mac.Link.SetOn(false);
        await Until(() => Values.Reading(token + "song")?.Freshness == Freshness.OutOfDate);
    }

    [AvaloniaFact]
    public void Sources_show_what_they_give()
    {
        OpenAutomation();
        var desk = AddDevice(DeviceProfile.Console, "FOH", "10.0.0.9");
        Automations.Runtime.Sources.KeepConsoleNames(desk, [(3, "Kick"), (1, "Pastor")]);
        AddNode("source.consoleImport", 300, 300, ("deviceId", desk.Id));
        AddNode("source.wirelessImport", 900, 300);
        AddNode("source.roster", 1500, 300);
        Board.Fit();
        Snapshot("automation-sources");
        Assert.True(ShowsPart("Pastor\nKick"));
        Assert.True(ShowsPart("Add roster columns and rows in Rosters"));
        Assert.Equal("Kick", window.Modules.Fill("{FOH:3}", null));
        Assert.Equal("Pastor", window.Modules.Fill("{console:1}", null));
    }
}
