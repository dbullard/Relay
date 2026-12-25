using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Relay.Core;
using Relay.Core.Automation;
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
            second["actions"] = new JsonArray(ButtonModel.CreateAction("klang"), ButtonModel.CreateAction("music"));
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
