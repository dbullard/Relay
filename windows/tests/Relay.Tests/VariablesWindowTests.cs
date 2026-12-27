using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.SharedValues;
using Relay.Desktop;
using Xunit;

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
        Assert.Equal("Next: Sam", window.Modules.Fill("Next: #{shared:speaker}"));
        var tile = new TextNoteView(() => new TextBlock { Text = window.Modules.Fill("#{speaker}") }, "#{speaker}", window.Modules);
        Assert.Equal("Sam", ((TextBlock)tile.Child!).Text);
        Values.SetManual(value.Id, ValuePayload.Of("Alex"));
        Assert.Equal("Alex", window.Modules.Fill("#speaker"));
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
        Assert.Equal("Kick", window.Modules.Fill("{FOH:3}"));
        Assert.Equal("Pastor", window.Modules.Fill("{console:1}"));
    }
}
