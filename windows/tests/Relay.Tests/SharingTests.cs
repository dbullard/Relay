using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;
using Xunit;

namespace Relay.Tests;

/// <summary>The rules two computers follow to end up with the same tab. The Mac's own tests check the same ones.</summary>
public class SharingTests
{
    private static JsonObject Tile(string id, string name, double x = 0) =>
        new() { ["id"] = id, ["name"] = name, ["kind"] = new JsonObject { ["type"] = "empty" }, ["offset"] = Json.Pair(x, 0) };

    private static JsonObject Start()
    {
        var tab = new JsonObject
        {
            ["id"] = "TAB", ["name"] = "Stage", ["tiles"] = new JsonArray(Tile("CLOCK", "Clock"), Tile("TITLE", "Title"), Tile("NOTES", "Notes")),
            ["syncGroupID"] = "GROUP",
        };
        SharedTab.SetVersion(tab, new(5, 1000, "FOH"), "FOH");
        SharedTab.SetStamps(tab, new Dictionary<string, long> { ["FOH"] = 100, ["BOH"] = 100 });
        return tab;
    }

    private static JsonObject Edited(JsonObject tab, string by, long at, Action<JsonObject> change)
    {
        var copy = (JsonObject)tab.DeepClone();
        change(copy);
        var stamps = SharedTab.Stamps(copy);
        stamps[by] = at;
        SharedTab.SetStamps(copy, stamps);
        SharedTab.SetVersion(copy, new(6, at, by), by);
        return copy;
    }

    private static JsonObject Tile(JsonObject tab, string id) => TabMerge.Find(tab, id)!;
    private static string[] Names(JsonObject tab) => TabMerge.Tiles(tab).Select(t => t.Str("name")!).ToArray();

    [Fact]
    public void Changes_to_different_tiles_are_both_kept()
    {
        var mine = Edited(Start(), "BOH", 200, t => Tile(t, "CLOCK")["offset"] = Json.Pair(50, 0));
        var theirs = Edited(Start(), "FOH", 210, t => Tile(t, "TITLE")["name"] = "Welcome");
        Assert.True(TabMerge.HasOwnWork(mine, theirs, "BOH"));
        var result = TabMerge.Merge(Start(), mine, theirs);
        Assert.Equal(["Clock", "Welcome", "Notes"], Names(result.Tab));
        Assert.Equal((50, 0), Tile(result.Tab, "CLOCK").Pair("offset"));
        Assert.True(result.Replaced.IsEmpty);
        Assert.True(result.KeptLocalWork);
        Assert.Equal(new Dictionary<string, long> { ["FOH"] = 210, ["BOH"] = 200 }, SharedTab.Stamps(result.Tab));
    }

    [Fact]
    public void The_same_tile_changed_on_both_takes_theirs_and_undo_brings_mine_back()
    {
        var mine = Edited(Start(), "BOH", 200, t => { t["name"] = "Main"; Tile(t, "CLOCK")["name"] = "Mine"; });
        var theirs = Edited(Start(), "FOH", 210, t => { t["name"] = "Hall"; TabMerge.Tiles(t).First().Parent!.AsArray().RemoveAt(0); });
        var result = TabMerge.Merge(Start(), mine, theirs);
        Assert.Equal(["Title", "Notes"], Names(result.Tab));
        Assert.Equal("Hall", result.Tab.Str("name"));
        Assert.Equal(["CLOCK"], result.Replaced.TileIds);
        Assert.True(result.Replaced.TabSettings);
        Assert.False(result.KeptLocalWork);
        var back = TabMerge.Restoring(result.Replaced, mine, result.Tab);
        Assert.Equal(["Mine", "Title", "Notes"], Names(back));
        Assert.Equal("Main", back.Str("name"));
        Assert.Equal(210, SharedTab.Stamps(back)["FOH"]);
    }

    [Fact]
    public void Settings_the_mac_only_writes_out_do_not_count_as_a_change()
    {
        var mine = Edited(Start(), "BOH", 200, t => Tile(t, "CLOCK")["name"] = "Mine");
        var theirs = Edited(Start(), "FOH", 210, t =>
        {
            t["pcoAutoAdvanceEnabled"] = false;
            foreach (var tile in TabMerge.Tiles(t)) (tile["showsTitle"], tile["moduleSpacing"], tile["modules"]) = (false, 8.0, new JsonArray());
            Tile(t, "TITLE")["name"] = "Welcome";
        });
        var result = TabMerge.Merge(Start(), mine, theirs);
        Assert.True(result.Replaced.IsEmpty);
        Assert.Equal(["Mine", "Welcome", "Notes"], Names(result.Tab));
        Assert.Equal(8, Tile(result.Tab, "CLOCK").Num("moduleSpacing"));
        Assert.False(TabMerge.Waits(theirs, mine, Start(), "CLOCK"));
        Assert.True(TabMerge.Waits(theirs, mine, Start(), "TITLE"));
    }

    [Fact]
    public void A_plan_that_refreshed_itself_is_nobodys_edit()
    {
        var refreshed = (JsonObject)Start().DeepClone();
        refreshed["pcoSnapshotKey"] = "1|2";
        Assert.True(TabCompare.SameTab(Start(), refreshed, editsOnly: true));
        Assert.False(TabCompare.SameTab(Start(), refreshed));
    }

    [Fact]
    public void Numbers_and_empty_values_are_compared_by_what_they_mean()
    {
        Assert.True(TabCompare.Same(JsonNode.Parse("""{"a":1,"b":null,"c":[],"d":""}"""), JsonNode.Parse("""{"a":1.0}""")));
        Assert.False(TabCompare.Same(JsonNode.Parse("""{"a":1}"""), JsonNode.Parse("""{"a":1,"b":false}""")));
        Assert.False(TabCompare.Same(JsonNode.Parse("[1,2]"), JsonNode.Parse("[2,1]")));
    }

    [Fact]
    public void After_a_break_only_edits_on_both_sides_need_a_person()
    {
        var mine = Edited(Start(), "BOH", 200, t => t["name"] = "Mine");
        var theirs = Edited(Start(), "FOH", 210, t => t["name"] = "Theirs");
        Assert.Equal(ReconnectOutcome.TakeHost, TabReconnect.Outcome(Start(), theirs, "BOH", "FOH"));
        Assert.Equal(ReconnectOutcome.KeepLocal, TabReconnect.Outcome(mine, Start(), "BOH", "FOH"));
        Assert.Equal(ReconnectOutcome.Ask, TabReconnect.Outcome(mine, theirs, "BOH", "FOH"));
        Assert.Equal(ReconnectOutcome.TakeHost, TabReconnect.Outcome(Start(), theirs, "BOH", "FOH", isViewOnly: true));
        var old = Edited(Start(), "BOH", 200, t => t["name"] = "Mine");
        old.Remove("syncEditStamps");
        Assert.Equal(ReconnectOutcome.Ask, TabReconnect.Outcome(old, theirs, "BOH", "FOH"));
    }

    [Fact]
    public void An_edit_after_undo_still_counts_on_from_the_highest_number()
    {
        var ledger = new RevisionLedger();
        var tab = Start();
        ledger.Hold(tab);
        ledger.Note(9, "GROUP");
        ledger.StampEdit(tab, "BOH", "BOH", DateTimeOffset.FromUnixTimeSeconds(3000));
        Assert.Equal(new TabVersion(10, 3000, "BOH"), SharedTab.Version(tab));
        Assert.Equal(3_000_000, SharedTab.Stamps(tab)["BOH"]);
        ledger.StampEdit(tab, "BOH", "BOH", DateTimeOffset.FromUnixTimeSeconds(2000));
        Assert.Equal(3_000_001, SharedTab.Stamps(tab)["BOH"]);
        ledger.StampEdit(tab, "BOH", "BOH", DateTimeOffset.FromUnixTimeSeconds(4000), countsAsEdit: false);
        Assert.Equal((12, 3_000_001), (SharedTab.Version(tab).Revision, SharedTab.Stamps(tab)["BOH"]));
    }

    [Fact]
    public void The_starting_point_is_the_newest_version_both_had()
    {
        var history = new TabHistory();
        history.Record(Start(), isReceived: true);
        var sent = Edited(Start(), "BOH", 150, t => Tile(t, "NOTES")["name"] = "Notes 2");
        history.Record(sent);
        var mine = Edited(sent, "BOH", 200, t => Tile(t, "CLOCK")["name"] = "Mine");
        history.Record(mine);
        var theirs = Edited(sent, "FOH", 210, t => Tile(t, "TITLE")["name"] = "Welcome");
        Assert.Equal(150, SharedTab.Stamps(history.Base(mine, theirs)!)["BOH"]);
        for (int i = 0; i < 30; i++) history.Record(Edited(mine, "BOH", 300 + i, _ => { }));
        Assert.Equal(8, history.Count("GROUP"));
        Assert.Equal(100, SharedTab.Stamps(history.Base(mine, Edited(Start(), "FOH", 400, _ => { }))!)["BOH"]);
    }

    [Fact]
    public void Each_computer_keeps_its_own_gear()
    {
        static JsonObject With(string? input, string? profile) => new()
        {
            ["tiles"] = new JsonArray(new JsonObject
            {
                ["id"] = "T",
                ["modules"] = new JsonArray(
                    new JsonObject { ["id"] = "A", ["kind"] = new JsonObject { ["type"] = "rta", ["rta"] = new JsonObject { ["inputID"] = input, ["bands"] = 31 } } },
                    new JsonObject { ["id"] = "B", ["kind"] = new JsonObject { ["type"] = "proPresenter" }, ["proPresenterConfig"] = new JsonObject { ["connectionProfileID"] = profile } }),
            }),
        };
        var incoming = With("theirs", "theirs");
        LocalGear.Keep(incoming, With("mine", null));
        var modules = TabMerge.Find(incoming, "T")!.Arr("modules")!;
        Assert.Equal("mine", (string?)modules[0]!["kind"]!["rta"]!["inputID"]);
        Assert.Null(modules[1]!["proPresenterConfig"]!["connectionProfileID"]);
    }

    [Fact]
    public void Undo_takes_back_my_change_and_leaves_theirs()
    {
        var session = new DashboardSession();
        session.New();
        var tab = session.File!.Tabs[0].Json;
        TabPatch.Apply(tab, Start());
        session.SelectTile("CLOCK");
        session.EditTile("Rename", t => t.Name = "Mine");
        var held = session.SelectedTile!.Json;
        var theirs = Edited(tab, "FOH", 300, t => { Tile(t, "TITLE")["name"] = "Welcome"; t.Arr("tiles")!.Add(Tile("NEW", "New")); });
        session.ApplyShared("GROUP", theirs);
        Assert.Same(held, session.SelectedTile!.Json);
        Assert.Equal(["Mine", "Welcome", "Notes", "New"], Names(session.Tab!.Json));
        session.Undo();
        Assert.Equal(["Clock", "Welcome", "Notes", "New"], Names(session.Tab!.Json));
        Assert.Equal(300, SharedTab.Stamps(session.Tab.Json)["FOH"]);
        session.Redo();
        Assert.Equal(["Mine", "Welcome", "Notes", "New"], Names(session.Tab!.Json));
        Assert.True(session.HasUnsavedChanges);
    }

    [Fact]
    public void Both_sides_of_a_link_get_the_same_key_and_code()
    {
        var (joiner, host, other) = (new LinkKey(), new LinkKey(), new LinkKey());
        byte[] a = joiner.Secret(host.PublicKey, "R1")!, b = host.Secret(joiner.PublicKey, "R1")!;
        Assert.Equal(a, b);
        Assert.NotEqual(a, joiner.Secret(host.PublicKey, "R2"));
        string code = LinkSignature.Code(joiner.PublicKey, host.PublicKey, a);
        Assert.Matches(@"^\d{4} \d{4}$", code);
        Assert.NotEqual(code, LinkSignature.Code(joiner.PublicKey, other.PublicKey, joiner.Secret(other.PublicKey, "R1")!));
        Assert.Null(joiner.Secret("AAAA", "R1"));
        Assert.Null(joiner.Secret(Convert.ToBase64String(new byte[32]), "R1"));
    }

    [Fact]
    public void A_signature_only_fits_the_request_it_was_made_for()
    {
        byte[] secret = new byte[32], body = "{}"u8.ToArray();
        var now = DateTimeOffset.FromUnixTimeSeconds(1_800_000_000);
        long at = now.ToUnixTimeSeconds();
        string signature = LinkSignature.Sign(secret, "POST", "/a?b=1", at, "N", body);
        Assert.True(LinkSignature.Verify(secret, signature, "POST", "/a?b=1", at, "N", body, now));
        Assert.False(LinkSignature.Verify(secret, signature, "POST", "/a?b=2", at, "N", body, now));
        Assert.False(LinkSignature.Verify(secret, signature, "POST", "/a?b=1", at, "N", "[]"u8, now));
        Assert.False(LinkSignature.Verify(secret, signature, "POST", "/a?b=1", at, "N", body, now.AddSeconds(61)));
        Assert.False(LinkSignature.Verify(secret, "not base64", "POST", "/a?b=1", at, "N", body, now));
    }

    [Fact]
    public async Task Requests_that_are_too_large_or_broken_are_refused()
    {
        async Task<int> Status(string text)
        {
            using var limit = new CancellationTokenSource();
            var (request, refused) = await LinkServer.Read(new MemoryStream(Encoding.UTF8.GetBytes(text)), limit);
            return refused?.Status ?? (request is null ? 0 : 200);
        }
        Assert.Equal(200, await Status("GET /a HTTP/1.1\r\nHost: x\r\n\r\n"));
        Assert.Equal(431, await Status($"GET /a HTTP/1.1\r\nX: {new string('a', 20_000)}\r\n\r\n"));
        Assert.Equal(413, await Status("POST /a HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n"));
        Assert.Equal(400, await Status("POST /a HTTP/1.1\r\nContent-Length: -1\r\n\r\n"));
        Assert.Equal(400, await Status("POST /a HTTP/1.1\r\nContent-Length: 5\r\n\r\nab"));
        Assert.Equal(400, await Status("nonsense\r\n\r\n"));
    }

    /// <summary>An answer as a Mac's Bonjour sends it: names shortened to pointers, and dots in the computer's name.</summary>
    [Fact]
    public void Reads_bonjour_messages_and_survives_broken_ones()
    {
        var bytes = new List<byte> { 0, 0, 0x84, 0, 0, 0, 0, 3, 0, 0, 0, 0 };
        void Text(string s) => bytes.AddRange([(byte)s.Length, .. System.Text.Encoding.ASCII.GetBytes(s)]);
        void Head(int type, int length) => bytes.AddRange([0, (byte)type, 0x80, 1, 0, 0, 0, 120, 0, (byte)length]);
        Text("_relay");
        Text("_tcp");
        Text("local");
        bytes.Add(0);
        Head(12, 14);
        int name = bytes.Count;
        Text("Mac 2.0 pro");
        bytes.AddRange([0xC0, 12]);
        bytes.AddRange([0xC0, (byte)name]);
        Head(33, 8);
        bytes.AddRange([0, 0, 0, 0, 0x96, 0x4B, 0xC0, 12]);
        bytes.AddRange([0xC0, (byte)name]);
        Head(16, 15);
        Text("deviceId=MAC-1");

        var packet = Bonjour.Packet.Read(bytes.ToArray())!;
        Assert.True(packet.IsResponse);
        Assert.Equal("Mac 2.0 pro._relay._tcp.local", packet.Records[0].Target);
        Assert.Equal(("Mac 2.0 pro._relay._tcp.local", 38475), (packet.Records[1].Name, packet.Records[1].Port));
        Assert.Equal("MAC-1", packet.Records[2].Texts["deviceId"]);

        for (int length = 0; length < bytes.Count; length++) Assert.Null(Bonjour.Packet.Read(bytes.Take(length).ToArray()));
        // A name that points at itself.
        Assert.Null(Bonjour.Packet.Read([0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0xC0, 12, 0, 1, 0, 1]));
    }

    /// <summary>A question written by Relay reads back with the service's own name in one piece, and answers in parts add up.</summary>
    [Fact]
    public void Finds_services_by_type()
    {
        const string service = "_apple-midi._udp.local", name = "Stage 2.0 rig." + service;
        var asked = Bonjour.Packet.Read(Bonjour.Questions([(service, 12), (name, 33)]))!;
        Assert.Equal([service, name], asked.Questions.Select(q => q.Name));

        using var browser = new ServiceBrowser(["_apple-midi._udp"], listens: false);
        int changes = 0;
        browser.Changed += () => changes++;
        var from = System.Net.IPAddress.Parse("10.0.0.9");
        var now = new DateTime(2026, 12, 6);
        // Only the name so far, so its address has to be asked for.
        Assert.Equal([(name, 33), (name, 16)], browser.Take(Answer(service, 12, 120, Named(name)), from, now));
        Assert.Empty(browser.Take(Answer("Other._http._tcp.local", 33, 120, [0, 0, 0, 0, 0, 80, .. Named("x.local")]), from, now));
        Assert.Empty(browser.Found);
        Assert.Empty(browser.Take(Answer(name, 33, 120, [0, 0, 0, 0, 0x13, 0x8C, .. Named("rig.local")]), from, now));
        browser.Take(Answer(name, 16, 120, [3, (byte)'a', (byte)'=', (byte)'1']), from, now);
        var found = Assert.Single(browser.Found);
        Assert.Equal(("_apple-midi._udp", "Stage 2.0 rig", "10.0.0.9:5004", "1"), (found.Type, found.Name, $"{found.Address}", found.Texts["a"]));
        Assert.Equal(2, changes);

        browser.Take(Answer(service, 12, 0, Named(name)), from, now);
        Assert.Empty(browser.Found);
        browser.Take(Answer(name, 33, 120, [0, 0, 0, 0, 0x13, 0x8C, .. Named("rig.local")]), from, now);
        browser.Forget(now.AddSeconds(30));
        Assert.Single(browser.Found);
        browser.Forget(now.AddSeconds(40));
        Assert.Empty(browser.Found);

        // A name as it goes over the network: the part before the service is one label.
        static byte[] Named(string text)
        {
            int at = text.IndexOf("._", StringComparison.Ordinal);
            string[] labels = at > 0 ? [text[..at], .. text[(at + 1)..].Split('.')] : text.Split('.');
            return [.. labels.SelectMany(l => (byte[])[(byte)l.Length, .. System.Text.Encoding.UTF8.GetBytes(l)]), 0];
        }

        static byte[] Answer(string name, int type, byte ttl, byte[] data) =>
            [0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, .. Named(name), 0, (byte)type, 0, 1, 0, 0, 0, ttl, 0, (byte)data.Length, .. data];
    }
}
