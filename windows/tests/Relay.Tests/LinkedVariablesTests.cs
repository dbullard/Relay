using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Xunit;

namespace Relay.Tests;

public class LinkedVariablesTests
{
    private static SourceVariable Value(string name, string text, string? key = null, string? expression = null, string kind = "manual") =>
        new(new(Json.NewId(), name, LinkedVariable.Text(text), "live", 788_000_000.5, kind), key, expression);

    private static string Names(IEnumerable<LinkedVariableEntry> entries) => string.Join(' ', entries.Select(e => $"{e.Value.Name}={e.Value.Shown}"));

    private static async Task<(TestComputer Mac, TestComputer Pc)> Linked(TestNetwork network)
    {
        var (mac, pc) = (new TestComputer(network, "Booth Mac"), new TestComputer(network, "Stage PC"));
        await SharingPeerTests.LinkUp(pc, mac);
        return (mac, pc);
    }

    [AvaloniaFact]
    public async Task Linked_computers_have_each_others_variables_until_it_is_turned_off()
    {
        var (mac, pc) = await Linked(new());
        using var _ = mac;
        using var __ = pc;
        var values = new List<SourceVariable> { Value("song", "Amazing Grace"), Value("computer_stage_pc", "Connected", "computer:X"), Value("too_long", new string('x', 16_385)) };
        mac.Link.Variables.Here = () => values;
        await SharingPeerTests.Until(() => Names(pc.Link.Variables.Entries) == "song=Amazing Grace", "received");
        string token = $"linked_{mac.Id.ToLowerInvariant().Replace('-', '_')}_song";
        Assert.Equal(("Booth Mac", token, "live", "manual"), pc.Link.Variables.Find(token.ToUpperInvariant()) is { } found ? (found.DeviceName, found.Token, found.Status, found.Value.Kind!) : default);
        Assert.Empty(mac.Link.Variables.Entries);

        int changes = 0;
        pc.Link.Variables.Changed += () => changes++;
        await Task.Delay(200);
        Assert.Equal(0, changes);
        values[0] = Value("song", "Doxology");
        await SharingPeerTests.Until(() => Names(pc.Link.Variables.Entries) == "song=Doxology", "changed");

        mac.Link.SetSharesVariables(pc.Id, false);
        await SharingPeerTests.Until(() => pc.Link.Variables.Entries.Count == 0 && !pc.Link.SharesVariablesHere(mac.Id), "off");
        mac.Link.SetSharesVariables(pc.Id, true);
        await SharingPeerTests.Until(() => pc.Link.Variables.Entries.Count == 1 && pc.Link.SharesVariablesHere(mac.Id), "on again");
        pc.Link.SetSharesVariables(mac.Id, false);
        Assert.Empty(pc.Link.Variables.Entries);
        await Task.Delay(200);
        Assert.Empty(pc.Link.Variables.Entries);
        pc.Link.SetSharesVariables(mac.Id, true);
        await SharingPeerTests.Until(() => pc.Link.Variables.Entries.Count == 1, "on here");

        mac.Link.SetOn(false);
        await SharingPeerTests.Until(() => pc.Link.Variables.Entries.All(e => e.Status == "disconnected"), "gone");
        Assert.Equal("Doxology", pc.Link.Variables.Find(token)!.Value.Shown);
        mac.Link.SetOn(true);
        await SharingPeerTests.Until(() => pc.Link.Variables.Find(token)?.Status == "live", "back");
        pc.Link.Unlink(mac.Id);
        Assert.Empty(pc.Link.Variables.Entries);
    }

    [AvaloniaFact]
    public async Task A_joined_tab_brings_the_variables_it_uses_even_when_the_rest_are_off()
    {
        var (mac, pc) = await Linked(new());
        using var _ = mac;
        using var __ = pc;
        mac.Link.Variables.Here = () => [Value("song", "Doxology"), Value("title", "Now: Doxology", expression: "Now: #{shared:Song}"), Value("secret", "no")];
        mac.Link.SetSharesVariables(pc.Id, false);
        mac.Session.AddTile(null, ModuleModel.CreateText("#{title.upper} and #{missing}"));
        mac.Session.SelectTile(null);
        mac.Sharing.Share(0);
        await SharingPeerTests.Until(() => pc.Link.SharedBy(mac.Id).Count == 1, "listed");
        Assert.Equal(FetchProblem.None, await pc.Sharing.Open(pc.Link.SharedBy(mac.Id)[0]));
        string group = SharedTab.Group(pc.Shared!)!;
        await SharingPeerTests.Until(() => pc.Link.Variables.ForTab(group).Count == 2, "received");
        Assert.Equal("Now: Doxology", pc.Link.Variables.ForTab(group)["title"]);
        Assert.Equal("Doxology", pc.Link.Variables.Find($"synced_{group}_song")!.Value.Shown);
        Assert.DoesNotContain(pc.Link.Variables.Entries, e => e.Value.Name == "secret");
        mac.Link.SetOn(false);
        await SharingPeerTests.Until(() => pc.Link.Variables.Entries.All(e => e.IsDisconnected), "gone");
    }

    [Fact]
    public void Others_get_this_computers_people_and_nothing_from_tabs_shared_by_someone_else()
    {
        TabModel Tab(string id, string? group, bool owner, string person)
        {
            var module = ModuleModel.CreatePerson(person, "");
            var tab = new JsonObject { ["id"] = id, ["tiles"] = new JsonArray(TileModel.Create("T", 0, 0, 100, 100, module)) };
            if (group is not null) (tab["syncGroupID"], tab["syncIsOwner"]) = (group, owner);
            return new(tab);
        }
        string mine = Json.NewId(), shared = Json.NewId(), theirs = Json.NewId();
        var tabs = new[] { Tab(mine, null, false, "Ann Lee"), Tab(shared, "G", true, "Person"), Tab(theirs, "H", false, "Bob") };
        var variables = new LinkedVariables
        {
            Tabs = () => tabs,
            Here = () => [Value("a", "1", $"planningcenter:{mine.ToLowerInvariant()}:next"), Value("b", "2", $"roster:{theirs}:x"), Value("c", "3", "clock:time"), Value("d", "4", $"roster:{shared}:x"), Value("e", "5", "planningcenter")],
        };
        var sent = variables.ForComputers().Select(LinkedVariable.From).ToList();
        string id = tabs[0].Tiles.First().Modules[0].Id;
        Assert.Equal(["a", "c", "d", $"person_ann_lee_{id[..8].ToLowerInvariant()}"], sent.Select(v => v!.Name));
        Assert.Equal(("Ann Lee", "people", id), (sent[3]!.Shown, sent[3]!.Kind, sent[3]!.Id));
    }

    [Theory]
    [InlineData("""{"type":"number","number":12}""", "12")]
    [InlineData("""{"type":"number","number":1.5}""", "1.5")]
    [InlineData("""{"type":"boolean","boolean":true}""", "true")]
    [InlineData("""{"type":"payload","payload":"{}"}""", "{}")]
    [InlineData("""{"type":"text"}""", null)]
    public void Reads_values_as_the_mac_writes_them(string payload, string? shown)
    {
        var json = new JsonObject { ["id"] = Json.NewId(), ["name"] = "n", ["status"] = "live", ["payload"] = JsonNode.Parse(payload) };
        Assert.Equal(shown, LinkedVariable.From(json)?.Shown);
        if (shown is not null) Assert.True(JsonNode.DeepEquals(json, LinkedVariable.From(json)!.ToJson()));
    }

    [Theory]
    [InlineData("  Next Song: #2 ", "next_song_2")]
    [InlineData("__É ü__", "é_ü")]
    [InlineData("!", "")]
    public void Names_are_made_the_same_everywhere(string name, string made) => Assert.Equal(made, LinkedVariable.Normalize(name));
}
