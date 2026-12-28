using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>
/// Keeps automation-made-on-windows.relay equal to what this app writes. WindowsAutomationContractTests in the
/// Mac's test suite opens it. To change it on purpose, run the tests with RELAY_UPDATE_FIXTURES=1.
/// </summary>
public sealed partial class AutomationFixtureTests
{
    /// <summary>Every node this app can add, with every setting it writes, and a Button tile linked to one.</summary>
    private static DashboardFile Create()
    {
        var session = new DashboardSession();
        session.New();
        session.AddTile();
        session.AddModule(ModuleModel.CreateButton());
        var tile = session.SelectedTile!.Modules.Single();
        session.Edit("x", () =>
        {
            var buttons = tile.Settings.Arr("buttons")!;
            var first = (JsonObject)buttons[0]!;
            first["title"] = "Walk-in";
            first.Obj("icon")!["source"] = "symbol";
            first.Obj("icon")!["systemName"] = "play.fill";
            foreach (string kind in new[] { "internalCommand", "osc", "midi" }) first.Arr("actions")!.Add(ButtonModel.CreateAction(kind));
            first.Arr("actions")![1]!["action"]!["osc"]!["argument"] = new JsonObject { ["type"] = "float", ["float"] = 0.5 };
            var second = ButtonModel.Create("Stop");
            second["actions"] = new JsonArray(ButtonModel.CreateAction("klang"), ButtonModel.CreateAction("music"), ButtonModel.CreateAction("companion"));
            buttons.Add(second);
            tile.Settings["layout"] = new JsonObject { ["columnsPerRow"] = 2 };
        }, SessionChange.Structure);

        var ids = new Dictionary<string, string>();
        session.EditBoard("Add Node", g =>
        {
            int i = 0;
            foreach (var kind in NodeCatalog.Addable) ids[kind.Key] = g.Add(kind.Key, 300 + 500 * (i % 5), 300 + 400 * (i++ / 5)).Id;
            JsonObject Settings(string kind) => g.SettingsToEdit(g.Nodes[ids[kind]]);
            var arguments = new JsonArray();
            foreach (var (type, value) in new (string, JsonNode?)[]
                { ("int32", 7), ("float32", 0.5), ("string", "go"), ("blobBase64", "AAE="), ("true", null), ("false", null), ("null", null), ("impulse", null), ("timetag", 1) })
            {
                var argument = new JsonObject { ["type"] = type };
                if (value is not null) argument[type] = value;
                arguments.Add(new JsonObject { ["id"] = Json.NewId(), ["value"] = argument });
            }
            Settings("action.oscSend")["arguments"] = arguments;
            Settings("action.setVariable")["targetVariableNodeId"] = ids["utility.variable"];
            Settings("utility.latch")["enableTriggerNodeId"] = ids["moduleGroup.manualTrigger"];
            Settings("moduleGroup.midiReceive")["channelFilter"] = 2;
            Settings("moduleGroup.oscReceive")["addressFilter"] = "/cue";
            Choices.SetAppCommand(Settings("action.appControl"), "holdAutomations");
            Sending(g, ids, Settings);
            GraphValues.Set(Settings("utility.variable"), Settings("action.setVariable"), new DateTime(2026, 12, 6, 15, 0, 0, DateTimeKind.Utc));
        });
        session.EditBoard("Link Nodes", g =>
        {
            void Link(string from, string port, string to) => g.Link(g.Nodes[from], port, g.Nodes[ids[to]]);
            Link(tile.Id, Ports.Button(tile.Id, new ButtonGroup(tile).Buttons[1].Id), "action.notify");
            Link(ids["moduleGroup.manualTrigger"], Ports.Node(ids["moduleGroup.manualTrigger"]), "utility.latch");
            foreach (string kind in new[] { "utility.repeater", "utility.toggle", "utility.sequence", "utility.condition" })
                Link(ids[kind], g.Outputs(g.Nodes[ids[kind]])[1].Port, "action.oscSend");
        });
        return session.File!;
    }

    /// <summary>The settings of nodes that change gear, with everything their cards can write.</summary>
    private static void Sending(AutomationGraph g, IReadOnlyDictionary<string, string> ids, Func<string, JsonObject> settings)
    {
        static JsonObject With(JsonObject made, params (string Key, JsonNode? Value)[] values)
        {
            foreach (var (key, value) in values) made[key] = value;
            return made;
        }
        string trigger = ids["moduleGroup.manualTrigger"], console = ids[ConsoleNode.Key], people = ids[People.Node];
        With(settings("moduleGroup.valueTrigger"), ("token", "#{rack_a_pastor_battery}"), ("rule", "below"), ("comparison", "20"), ("holdSeconds", 2.0), ("cooldownSeconds", 30.0));
        With(settings(LanNotice.Key), ("title", "Doors"), ("message", "#{now_playing}"), ("targetMode", LanNotice.One), ("peerDeviceId", Json.NewId()), ("durationSeconds", 5.0));
        With(settings("action.sendAllConsoles"), ("includeSnapshots", false), ("staggerMs", 250));

        With(settings(ConsoleNode.Key), ("assignmentsTriggerNodeId", trigger), ("snapshotsTriggerNodeId", trigger));
        g.SetPart(ConsoleNode.Devices, console, Json.NewId());
        var desk = DeviceProfile.Create(DeviceProfile.Console, "FOH", "10.0.0.30", "Behringer_X32");
        g.SetPart(ConsoleNode.Standard, console, new JsonArray(ConsoleNode.NewStandard(desk), With(ConsoleNode.NewStandard(desk), ("kind", "level"), ("channelIndex", 5), ("levelDb", -6.5)),
            With(ConsoleNode.NewStandard(desk), ("kind", "mute"), ("muteMode", "toggle"), ("isEnabled", false)), With(ConsoleNode.NewStandard(desk), ("kind", "pan"), ("panValue", -25.0))));
        var scene = QuMidi.Create();
        QuMidi.SetScene(scene, 130);
        g.SetPart(ConsoleNode.Qu, console, new JsonArray(scene, With(QuMidi.Create(), ("sceneRecallMode", "next")), With(QuMidi.Create(), ("kind", "softKey"), ("softKey", 3)),
            With(QuMidi.Create(), ("kind", "channelLevel"), ("sourceKind", "fxReturn"), ("destinationKind", "mix"), ("destinationIndex", 2), ("value", QuMidi.FromDb(-10))),
            With(QuMidi.Create(), ("kind", "channelPan"), ("value", QuMidi.Centre)), With(QuMidi.Create(), ("kind", "channelMute"), ("sourceKind", "muteGroup"), ("muteMode", "toggle")),
            With(QuMidi.Create(), ("kind", "channelLevel"), ("useManualParameter", true), ("manualMSB", 64), ("manualLSB", 1))));
        g.SetPart(ConsoleNode.Digico, console, new JsonArray([.. ConsoleNode.DigicoKinds.Select(k => (JsonNode)With(ConsoleNode.NewDigico(), ("kind", k.Value), ("faderDb", -3.5))),
            .. ConsoleNode.DigicoChannels.Select(c => (JsonNode)With(ConsoleNode.NewDigico(), ("channelType", c.Value)))]));
        g.SetPart(ConsoleNode.DigicoMidi, console, new JsonArray([.. ConsoleNode.SnapshotMoves.Select(m => (JsonNode)With(ConsoleNode.NewSnapshotMove(12345), ("operation", m.Value), ("snapshotNumber", 7)))]));
        g.SetPart(People.Source, people, "custom");
        g.SetPart(People.Teams, people, new JsonArray("Band", "Production"));
        g.SetPart(People.Custom, people, new JsonArray(new JsonObject { ["id"] = Json.NewId(), ["position"] = "Host", ["name"] = "Sam Lee", ["teamName"] = "Production" }));

        With(settings(VistaCommand.Key), ("selectedDeviceID", Json.NewId()), ("commandKind", "gmFader"), ("gmFaderValue", 0.5), ("cuelistLabel", "Sunday"));
        With(settings(WirelessSend.Shure), ("deviceId", Json.NewId()), ("additionalChannelIndices", new JsonArray(2, 3)), ("channelNameSource", "people"), ("channelAssignments", new JsonObject { ["Host — Sam Lee"] = 2 }));
        With(settings(WirelessSend.Sennheiser), ("deviceId", Json.NewId()), ("commandKind", "setGain"), ("gainDb", 6.0));
        With(settings(LightAction.Key), ("profileID", Json.NewId()), ("deviceIDs", new JsonArray("l1", "l2")), ("deviceID", "l1"), ("showOutputPorts", true),
            ("action", new JsonObject { ["kind"] = "setColor", ["color"] = new LightColor(1, 0.5, 0).ToJson(), ["brightnessPercent"] = 80.0, ["colorTemperatureKelvin"] = 3500, ["flashCount"] = 3 }));
        With(settings(CompanionAction.Key), ("profileId", Json.NewId()), ("kind", "setVariable"), ("button", "1/0/3"), ("variableName", "song"), ("variableValue", "#{now_playing}"));
        With(settings("action.klang"), ("deviceId", Json.NewId()), ("kind", "nudgeLevel"), ("mix", 3), ("mixName", "Drums"), ("input", 5), ("channelName", "Vox"), ("muteMode", "toggle"), ("levelDB", -6.5), ("nudgeDB", -1.5), ("snapshotNumber", 4));
    }

    [GeneratedRegex("[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}")]
    private static partial Regex Id();

    /// <summary>Ids are new each time, so each becomes the order it first appears in.</summary>
    private static string Numbered(JsonNode file)
    {
        var seen = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        return Id().Replace(file.ToJsonString(), m => seen.TryGetValue(m.Value, out int n) ? $"#{n}" : $"#{seen[m.Value] = seen.Count}");
    }

    [Fact]
    public void The_automation_file_the_mac_tests_open_is_what_this_app_writes()
    {
        var written = Create();
        string path = Path.Combine(MadeOnWindows.RepositoryRoot(), "RelayTests", "Fixtures", "automation-made-on-windows.relay");
        if (Environment.GetEnvironmentVariable("RELAY_UPDATE_FIXTURES") == "1") File.WriteAllBytes(path, written.ToBytes());
        Assert.Equal(Numbered(JsonNode.Parse(File.ReadAllBytes(path))!), Numbered(JsonNode.Parse(written.ToBytes())!));
    }
}
