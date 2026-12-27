using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Automation;
using Xunit;

namespace Relay.Tests;

/// <summary>
/// What a PC and a Mac send each other, kept in two files that the Mac's WindowsSharingContractTests read too:
/// <c>sharing-from-windows.json</c> is written here and read there, <c>sharing-from-mac.json</c> the other way
/// around. To change the first on purpose, run the tests with RELAY_UPDATE_FIXTURES=1.
/// </summary>
public class SharingContractTests
{
    private static string Fixture(string name) => Path.Combine(MadeOnWindows.RepositoryRoot(), "RelayTests", "Fixtures", name);
    private static JsonObject Body(string json) => JsonNode.Parse(json)!.AsObject();

    /// <summary>Names and kinds of values, because ids and times differ each time.</summary>
    private static string Shape(JsonNode? node) => node switch
    {
        null => "null",
        JsonArray list => $"[{string.Join(",", list.Select(Shape))}]",
        JsonObject o => $"{{{string.Join(",", o.OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => $"{System.Text.RegularExpressions.Regex.Replace(p.Key, "[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}", "id")}:{Shape(p.Value)}"))}}}",
        _ => node.GetValueKind() is JsonValueKind.True or JsonValueKind.False ? "bool" : node.GetValueKind().ToString(),
    };

    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 400 && !done(); i++) await Task.Delay(20);
        Assert.True(done());
    }

    [AvaloniaFact]
    public async Task What_the_mac_tests_read_is_what_this_app_sends()
    {
        var network = new TestNetwork();
        using var pc = new TestComputer(network, "Booth PC");
        JsonObject? pairRequest = null;
        using var recorder = LinkServer.Start(0, r =>
        {
            if (r.Path == "/pair/request") pairRequest = Body(Encoding.UTF8.GetString(r.Body));
            return Task.FromResult(LinkResponse.Json("""{"status":"denied"}""", 202));
        }, IPAddress.Loopback);
        using var asked = network.Join("mac");
        asked.Start(new("RECORDER", "Old Mac", recorder.Port));
        await Until(() => pc.Link.Nearby.Count == 1);
        Assert.NotNull(await pc.Link.Link("RECORDER", "connect"));

        // A computer the PC trusts asks for everything there is.
        const string mac = "MAC-1";
        byte[] secret = Enumerable.Repeat((byte)9, 32).ToArray();
        pc.Store.SetSecret(mac, secret);
        pc.Store.Save(new(mac, "Stage Mac", "mac", false, DateTimeOffset.UtcNow));
        pc.Session.AddTile(null, ModuleModel.CreateText("Doors at 9:00"));
        pc.Session.EditTile("Rename", t => t.Name = "Notes");
        pc.Session.RenameTab("Stage");
        string shareId = pc.Session.Tab!.Id, tile = pc.Session.SelectedTile!.Id;
        pc.Sharing.Share(0);
        pc.Link.Variables.Here = () => [new(new("6F0B0C0E-0000-4000-8000-000000000001", "song", LinkedVariable.Text("Doxology"), "live", 788_000_000.5, "manual"))];
        var rig = new BatteryNamesTests.Rig(pc.Id);
        rig.Set(rig.Pair(5, 2, "Wes", byName: true), rig.Pair(6, 3, "Amy"));
        rig.Names.Edit(rig.Desk, s => s.Without(s.Mappings[1].Id) with { Length = 10 });
        pc.Link.Batteries = rig.Names;
        string group = SharedTab.Group(pc.Shared!)!;
        pc.Link.ShowSelection(group, tile);

        using var http = new HttpClient();
        async Task<JsonNode> Get(string target)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, $"http://{network.PortOf(pc.Id)}{target}");
            long at = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            string nonce = Json.NewId();
            request.Headers.Add("X-Relay-Device-Id", mac);
            request.Headers.Add("X-Relay-Timestamp", at.ToString(System.Globalization.CultureInfo.InvariantCulture));
            request.Headers.Add("X-Relay-Nonce", nonce);
            request.Headers.Add("X-Relay-Signature", LinkSignature.Sign(secret, "GET", target, at, nonce, []));
            using var response = await http.SendAsync(request);
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
            return JsonNode.Parse(await response.Content.ReadAsStringAsync())!;
        }

        var (joiner, host) = (new LinkKey(Enumerable.Repeat((byte)1, 32).ToArray()), new LinkKey(Enumerable.Repeat((byte)2, 32).ToArray()));
        byte[] shared = joiner.Secret(host.PublicKey, "R1")!;
        const string signedBody = """{"groupID":"G1","name":"Café"}""";
        pairRequest!["requestId"] = "R1";
        pairRequest["publicKey"] = joiner.PublicKey;
        var written = new JsonObject
        {
            ["keys"] = new JsonObject
            {
                ["joinerPrivateKey"] = Convert.ToBase64String(Enumerable.Repeat((byte)1, 32).ToArray()),
                ["joinerPublicKey"] = joiner.PublicKey,
                ["hostPrivateKey"] = Convert.ToBase64String(Enumerable.Repeat((byte)2, 32).ToArray()),
                ["hostPublicKey"] = host.PublicKey,
                ["requestId"] = "R1",
                ["secret"] = Convert.ToBase64String(shared),
                ["code"] = LinkSignature.Code(joiner.PublicKey, host.PublicKey, shared),
                ["signedBody"] = signedBody,
                ["signature"] = LinkSignature.Sign(shared, "POST", "/syncedTab/push?a=1%2C2", 1_700_000_000, "nonce-1", Encoding.UTF8.GetBytes(signedBody)),
            },
            ["pairRequest"] = pairRequest,
            ["health"] = await Get("/peer/v1"),
            ["syncedTabs"] = await Get($"/syncedTabs?joined={group}"),
            ["syncedTab"] = await Get($"/syncedTab/{group}"),
            ["syncedPresence"] = await Get("/syncedPresence"),
            ["sharedTabs"] = await Get("/sharedTabs"),
            ["sharedTab"] = await Get($"/sharedTab/{shareId}"),
            ["sharedTabBundle"] = await Get($"/sharedTabBundle/{shareId}"),
            ["linkedVariables"] = await Get("/linkedVariables/v1"),
            ["batteryNames"] = await Get("/batteryNames/v1"),
            ["automation"] = await Automation(network),
        };
        if (Environment.GetEnvironmentVariable("RELAY_UPDATE_FIXTURES") == "1")
            await File.WriteAllTextAsync(Fixture("sharing-from-windows.json"), written.ToJsonString(new() { WriteIndented = true }) + "\n");
        var saved = Body(await File.ReadAllTextAsync(Fixture("sharing-from-windows.json")));
        Assert.True(JsonNode.DeepEquals(saved["keys"], written["keys"]));
        Assert.Equal(Shape(saved), Shape(written));
        Assert.Equal(Shape(TabSnapshot.From(saved["syncedTab"])!.Tab()), Shape(TabSnapshot.From(written["syncedTab"])!.Tab()));
    }

    /// <summary>A dashboard, what this app calls it on the network, and what it passes to the computer that runs its automations.</summary>
    private static async Task<JsonObject> Automation(TestNetwork network)
    {
        var got = new Dictionary<string, JsonNode?>();
        using var runner = LinkServer.Start(0, r =>
        {
            if (r.Path.StartsWith("/automation/", StringComparison.Ordinal)) got[r.Path] = Body(Encoding.UTF8.GetString(r.Body));
            return Task.FromResult(LinkResponse.Json("""{"ok":true}""", 202));
        }, IPAddress.Loopback);
        var bench = new AutomationBench();
        string trigger = bench.Add("moduleGroup.oscReceive");
        bench.Link(trigger, bench.Osc("/sent"));
        bench.Session.AddTile(module: ModuleModel.CreateTranscription());
        string transcript = bench.Session.SelectedTile!.Modules[^1].Id, words = AutomationGraph.TileNodeId(bench.Session.Tab!.Id, NodeCatalog.Transcription), rule = Json.NewId();
        bench.Session.EditBoard("x", g => g.SettingsToEdit(g.Nodes[words])["rules"] = new JsonArray(new JsonObject
        {
            ["id"] = rule, ["phrase"] = "amen", ["matchMode"] = "wholeWord", ["sourceIds"] = new JsonArray(), ["finalOnly"] = true, ["cooldownSeconds"] = 2.0, ["debounceSeconds"] = 0.0,
        }));
        string dashboard = AutomationRunner.IdOf(bench.Session.File!)!;
        var claim = new RunnerClaim(3, 1766635200.125);

        using var pc = new TestComputer(network, "Holding PC");
        pc.Store.SetSecret("RUNNER", new byte[32]);
        pc.Store.Save(new("RUNNER", "Booth Mac", "mac", false, DateTimeOffset.UtcNow));
        using var mac = network.Join("mac");
        mac.Start(new("RUNNER", "Booth Mac", runner.Port, new(dashboard, claim, false)));
        await Until(() => pc.Link.AutomationPeers.Count == 1);
        pc.Automate(bench.Session.File!);
        Assert.Equal(RunnerState.HeldBy, pc.Runner.State);
        _ = pc.Runtime.Osc(new("/go", [0.5f]), 8000, true);
        _ = pc.Runtime.Said(transcript, new("1", DateTimeOffset.UtcNow, "MIC", "Pastor", "Amen", "Amen", true));
        pc.Runtime.SetHeld(true);
        Assert.Null(await pc.Link.PassPress("RUNNER", "Booth Mac", "G1", trigger, trigger));
        await Until(() => got.Count == 4);
        return new()
        {
            ["dashboard"] = JsonNode.Parse(bench.Session.File!.ToBytes()), ["dashboardID"] = dashboard, ["fingerprint"] = AutomationRunner.ShapeOf(bench.Session.File!), ["claim"] = claim.ToString(),
            ["hold"] = got["/automation/hold/v1"]!.DeepClone(), ["triggerFire"] = got["/automation/triggerFire/v1"]!.DeepClone(),
            ["wordTrigger"] = got["/automation/wordTrigger/v1"]!.DeepClone(), ["buttonPress"] = got["/automation/buttonPress/v1"]!.DeepClone(),
        };
    }

    [Fact]
    public void Reads_what_a_mac_sends()
    {
        var sent = Body(File.ReadAllText(Fixture("sharing-from-mac.json")));
        var manifest = TabManifest.From(sent.Obj("syncedTabs")!.Arr("manifests")![0])!;
        Assert.Equal(("G1", "Stage", "MAC-1", "Stage Mac", 2), (manifest.GroupId, manifest.TabName, manifest.DeviceId, manifest.DeviceName, manifest.TileCount));
        Assert.Equal(new TabVersion(7, 1_766_635_200.123456, "MAC-1"), manifest.Version);

        var snapshot = TabSnapshot.From(sent["syncedTab"])!;
        Assert.Equal(manifest.Version, snapshot.Version);
        Assert.Equal("Stage Mac", snapshot.EditedByName);
        Assert.Equal("Stage", snapshot.Tab()!.Str("name"));

        var offered = OfferedTab.From(sent.Arr("sharedTabs")![0])!;
        Assert.Equal(("Lyrics", 1280, 720, "MAC-1"), (offered.TabName, offered.Width, offered.Height, offered.DeviceId));
    }
}
