using System.Net;
using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Automation;
using Xunit;

namespace Relay.Tests;

/// <summary>A network of computers inside a test: whoever starts is found by everyone else.</summary>
internal sealed class TestNetwork
{
    private readonly List<Nearby> all = [];
    public IPEndPoint PortOf(string deviceId) => all.First(n => n.Me!.DeviceId == deviceId).Me!.Address;
    public Nearby Join(string kind = "windowsPC") => new(this, kind);

    internal sealed class Nearby(TestNetwork network, string kind) : INearbyComputers
    {
        public Peer? Me { get; private set; }
        public event Action<Peer>? Found;
        public event Action<string>? Left;

        public void Start(Advert advert)
        {
            Me = new(advert.DeviceId, advert.DeviceName, kind, new(IPAddress.Loopback, advert.Port), advert.Automation, advert.SharesTimecode);
            network.all.Add(this);
            foreach (var other in network.all.Where(o => o != this))
            {
                other.Found?.Invoke(Me);
                Found?.Invoke(other.Me!);
            }
        }

        public void Change(Advert advert)
        {
            Me = Me! with { Automation = advert.Automation, SharesTimecode = advert.SharesTimecode };
            foreach (var other in network.all.Where(n => n != this)) other.Found?.Invoke(Me);
        }

        public void Stop()
        {
            if (!network.all.Remove(this)) return;
            foreach (var other in network.all) other.Left?.Invoke(Me!.DeviceId);
        }

        public void Dispose() => Stop();
    }
}

internal sealed class TestLinkStore(string name) : ILinkStore
{
    private readonly Dictionary<string, LinkedComputer> computers = [];
    private readonly Dictionary<string, byte[]> secrets = [];
    public string DeviceId { get; } = Json.NewId();
    public string DeviceName => name;
    public bool IsOn { get; set; } = true;
    public int Port { get; set; }
    public IReadOnlyDictionary<string, LinkedComputer> Computers => computers;
    public void Save(LinkedComputer computer) => computers[computer.DeviceId] = computer;
    public void Forget(string deviceId) => computers.Remove(deviceId);
    public byte[]? Secret(string deviceId) => secrets.GetValueOrDefault(deviceId);

    public void SetSecret(string deviceId, byte[]? secret)
    {
        if (secret is null) secrets.Remove(deviceId);
        else secrets[deviceId] = secret;
    }
}

/// <summary>One computer with Relay open.</summary>
internal sealed class TestComputer : IDisposable
{
    public static readonly LinkTiming Fast = new() { Poll = TimeSpan.FromMilliseconds(40), Health = TimeSpan.FromMilliseconds(80), MissesUntilLost = 5, PairingAnswer = TimeSpan.FromSeconds(5), Settle = TimeSpan.FromMilliseconds(300) };
    public readonly TestLinkStore Store;
    public readonly LinkService Link;
    public readonly DashboardSession Session = new();
    public readonly TabSharing Sharing;
    public readonly SharedFiles Files;
    public readonly HashSet<string> ViewOnly = [];
    public readonly List<ReplacedNotice> Replaced = [];
    public readonly string Folder = Directory.CreateTempSubdirectory("relay-sharing").FullName;

    public TestComputer(TestNetwork network, string name)
    {
        Store = new(name);
        Link = new(Store, network.Join(), "1.0", Fast, IPAddress.Loopback);
        Files = new(Folder) { PhotoPause = TimeSpan.FromMilliseconds(100) };
        Session.New();
        Sharing = new(Session, Link, Files, ViewOnly, () => { });
        Sharing.Replaced += Replaced.Add;
        Link.Start();
    }

    public string Id => Store.DeviceId;
    public JsonObject? Shared => Session.File?.Tabs.FirstOrDefault(t => t.SyncGroup is not null)?.Json;
    public string[] Tiles => Shared is { } tab ? TabMerge.Tiles(tab).Select(t => t.Str("name")!).ToArray() : [];

    public void Rename(string from, string to)
    {
        Session.SelectTile(Session.Tab!.Tiles.First(t => t.Name == from).Id);
        Session.EditTile("Rename", t => t.Name = to);
        Session.SelectTile(null);
    }

    public FakeOutput Gear { get; } = new();
    public AutomationSandbox Sandbox { get; } = new();
    public AutomationRuntime Runtime { get; private set; } = null!;
    public AutomationRunner Runner { get; private set; } = null!;

    /// <summary>Lets this computer run automations, and opens a copy of a dashboard on it.</summary>
    public void Automate(DashboardFile file)
    {
        Runtime ??= new(Session, Gear, Gear, Sandbox) { HoldsWhenNotLive = false };
        Runner ??= new(Session, Link, Runtime);
        Session.Open(DashboardFile.Parse(file.ToBytes()), null);
    }

    public void Dispose()
    {
        Sharing.Dispose();
        Link.Dispose();
        Directory.Delete(Folder, true);
    }
}

public class SharingPeerTests
{
    internal static async Task Until(Func<bool> done, string what)
    {
        for (int i = 0; i < 400; i++)
        {
            if (done()) return;
            await Task.Delay(20);
        }
        Assert.Fail($"Timed out: {what}");
    }

    internal static async Task LinkUp(TestComputer a, TestComputer b)
    {
        await Until(() => a.Link.Nearby.Any(p => p.DeviceId == b.Id), "found");
        var asking = a.Link.Link(b.Id, "connect");
        await Until(() => b.Link.Requests.Count == 1 && a.Link.Outgoing?.Code is not null, "asked");
        Assert.Equal(a.Link.Outgoing!.Code, b.Link.Requests[0].Code);
        b.Link.Approve(b.Link.Requests[0].RequestId);
        Assert.Null(await asking);
        Assert.True(a.Link.IsLinked(b.Id) && b.Link.IsLinked(a.Id));
    }

    /// <summary>Two linked computers with one tab open on both, shared by the first.</summary>
    private static async Task ShareOne(TestComputer host, TestComputer guest)
    {
        await LinkUp(guest, host);
        foreach (string name in new[] { "Clock", "Title" })
        {
            host.Session.AddTile();
            host.Session.EditTile("Rename", t => t.Name = name);
        }
        host.Session.SelectTile(null);
        host.Sharing.Share(0);
        await Until(() => guest.Link.SharedBy(host.Id).Count == 1, "listed");
        Assert.Equal(FetchProblem.None, await guest.Sharing.Open(guest.Link.SharedBy(host.Id)[0]));
        Assert.Equal(["Clock", "Title"], guest.Tiles);
        Assert.False(SharedTab.IsOwner(guest.Shared!));
        await Until(() => host.Link.OpenOn(SharedTab.Group(host.Shared!)!).Contains(guest.Id), "open there");
    }

    [AvaloniaFact]
    public async Task Linking_needs_the_other_computers_yes_and_can_be_ended_from_either_side()
    {
        var network = new TestNetwork();
        using var a = new TestComputer(network, "Booth");
        using var b = new TestComputer(network, "Stage");
        await Until(() => a.Link.Nearby.Count == 1, "found");

        var refused = a.Link.Link(b.Id, "connect");
        await Until(() => b.Link.Requests.Count == 1, "asked");
        Assert.Equal(("Booth", "connect"), (b.Link.Requests[0].DeviceName, b.Link.Requests[0].Reason));
        b.Link.Deny(b.Link.Requests[0].RequestId);
        Assert.Equal(LinkWording.Declined("Stage"), await refused);
        Assert.Single(b.Link.Blocked);
        Assert.Equal(LinkWording.Declined("Stage"), await a.Link.Link(b.Id, "connect"));
        Assert.Empty(b.Link.Requests);

        b.Link.Unblock(a.Id);
        await LinkUp(a, b);
        await Until(() => a.Link.Health(b.Id) == LinkHealth.Connected && b.Link.Health(a.Id) == LinkHealth.Connected, "healthy");
        b.Link.Unlink(a.Id);
        await Until(() => a.Link.Computers.Count == 0, "unlinked");
        Assert.Equal("Stage", a.Link.UnlinkedByName(b.Id));
    }

    [AvaloniaFact]
    public async Task A_notice_shows_on_the_linked_computers_it_is_for()
    {
        var network = new TestNetwork();
        using var pc = new TestComputer(network, "Booth");
        using var stage = new TestComputer(network, "Stage");
        using var lobby = new TestComputer(network, "Lobby");
        await Until(() => pc.Link.Nearby.Count == 2, "found");
        List<string> seen = [];
        foreach (var computer in new[] { stage, lobby }) computer.Link.NoticeCame += (n, from) => seen.Add($"{computer.Link.DeviceName}: {n.Title} | {n.Message} | {n.Seconds} from {from}");

        Assert.Equal("No linked computer is on the network.", (await pc.Link.Notify(new("Doors", "Open"))).Failure);
        await LinkUp(pc, stage);
        Assert.Equal((null, "Shown on Stage"), await pc.Link.Notify(new("Doors", "Two\nlines", 99)));
        Assert.Equal(["Stage: Doors | Two lines | 30 from Booth"], seen);
        await LinkUp(pc, lobby);
        seen.Clear();
        Assert.Equal((null, "Shown on 2 computers. This PC doesn’t share with web browsers."), await pc.Link.Notify(new("Doors", "Open", Target: LanNotice.Everyone)));
        Assert.Equal(2, seen.Count);
        // By its id, or by the name an older Mac saved.
        foreach (string peer in new[] { lobby.Id, "lobby" }) Assert.Equal((null, "Shown on Lobby"), await pc.Link.Notify(new("A", "", 5, LanNotice.One, peer)));
        Assert.Equal(2, seen.Count(s => s == "Lobby: A |  | 5 from Booth"));

        Assert.Equal("That computer isn’t on the network.", (await pc.Link.Notify(new("A", "", 5, LanNotice.One, "gone"))).Failure);
        Assert.Equal("Choose which computer to notify.", (await pc.Link.Notify(new("A", "", 5, LanNotice.One))).Failure);
        Assert.Equal("This PC doesn’t share with web browsers.", (await pc.Link.Notify(new("A", "", 5, LanNotice.Browsers))).Failure);
        stage.Link.Dispose();
        Assert.Contains("Stage", (await pc.Link.Notify(new("A", "", 5, LanNotice.One, stage.Id))).Failure);
        pc.Link.SetOn(false);
        Assert.Equal("Linked Computers is turned off in Settings.", (await pc.Link.Notify(new("A", ""))).Failure);
    }

    [AvaloniaFact]
    public async Task Edits_go_both_ways_and_edits_at_once_are_combined()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        await ShareOne(host, guest);

        guest.Rename("Clock", "From the PC");
        await Until(() => host.Tiles.Contains("From the PC"), "to the host");
        host.Rename("Title", "From the Mac");
        await Until(() => guest.Tiles.Contains("From the Mac"), "to the guest");
        host.Session.Undo();
        await Until(() => guest.Tiles.Contains("Title"), "undo travels");

        host.Rename("From the PC", "A");
        guest.Rename("Title", "B");
        await Until(() => host.Tiles.SequenceEqual(["A", "B"]) && guest.Tiles.SequenceEqual(["A", "B"]), "combined");
        Assert.Empty(host.Replaced.Concat(guest.Replaced));

        host.Rename("A", "Host's");
        guest.Rename("A", "Guest's");
        await Until(() => host.Tiles[0] == guest.Tiles[0] && host.Replaced.Count + guest.Replaced.Count == 1, "one wins");
        var (loser, notice) = host.Replaced.Count == 1 ? (host, host.Replaced[0]) : (guest, guest.Replaced[0]);
        loser.Sharing.PutBack(notice);
        string mine = loser == host ? "Host's" : "Guest's";
        await Until(() => host.Tiles[0] == mine && guest.Tiles[0] == mine, "put back");
        await Task.Delay(400);
        Assert.Equal(SharedTab.Version(host.Shared!), SharedTab.Version(guest.Shared!));
    }

    [AvaloniaFact]
    public async Task Several_selected_tiles_and_groups_are_shared_too()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        await ShareOne(host, guest);
        string group = SharedTab.Group(guest.Shared!)!;

        guest.Session.SelectAllTiles();
        await Until(() => host.Link.Working(group).Count == 2, "both are shown as being worked on");
        // A tile that's part of the selection here doesn't change under the person's hands.
        host.Rename("Title", "Later");
        await Task.Delay(400);
        Assert.Equal(["Clock", "Title"], guest.Tiles);
        guest.Session.SelectTile(null);
        await Until(() => guest.Tiles.Contains("Later"), "once nothing is selected");

        guest.Session.SelectAllTiles();
        guest.Session.GroupSelectedTiles("Front", TileGroupModel.Blue);
        await Until(() => host.Session.Groups is [{ Name: "Front" } made] && host.Session.TilesIn(made).Count == 2, "the group");
        host.Session.SelectAllTiles();
        guest.Session.SelectTile(guest.Session.Tab!.Tiles.First().Id);
        guest.Session.DeleteSelectedTiles();
        host.Session.SelectTile(null);
        await Until(() => host.Tiles is ["Later"] && host.Session.TilesIn(host.Session.Groups[0]).Count == 1, "a deleted tile leaves the group");
    }

    [AvaloniaFact]
    public async Task A_tab_that_only_watches_never_sends()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        await ShareOne(host, guest);
        guest.Sharing.SetViewOnly(SharedTab.Group(guest.Shared!)!, true);
        Assert.False(guest.Session.CanEdit);
        host.Rename("Clock", "Still arrives");
        await Until(() => guest.Tiles.Contains("Still arrives"), "watching");
    }

    [AvaloniaFact]
    public async Task Stopping_tells_the_others_and_undo_shares_it_again()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        await ShareOne(host, guest);
        string id = SharedTab.Group(host.Shared!)!;
        host.Sharing.Leave(id);
        await Until(() => guest.Link.Group(id) is { HostStopped: true, IsOrphaned: true }, "told");
        Assert.Equal(2, guest.Tiles.Length);
        host.Session.Undo();
        await Until(() => guest.Link.Group(id) is { HostStopped: false, IsUncompared: false }, "back");
        guest.Rename("Clock", "Connected");
        await Until(() => host.Tiles.Contains("Connected"), "sends again");
    }

    [AvaloniaFact]
    public async Task After_a_lost_connection_edits_on_both_sides_are_a_persons_choice()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        await ShareOne(host, guest);
        string id = SharedTab.Group(host.Shared!)!;

        // Only one side changed: nobody is asked.
        host.Link.SetOn(false);
        await Until(() => guest.Link.Group(id)!.IsOrphaned, "lost");
        guest.Rename("Clock", "Alone");
        host.Link.SetOn(true);
        await Until(() => host.Tiles.Contains("Alone"), "sent after the break");
        Assert.Empty(guest.Sharing.Conflicts);

        host.Link.SetOn(false);
        await Until(() => guest.Link.Group(id)!.IsOrphaned, "lost again");
        guest.Rename("Alone", "Guest's");
        host.Rename("Alone", "Host's");
        host.Link.SetOn(true);
        await Until(() => guest.Sharing.Conflicts.Count == 1, "asked");
        Assert.Equal(("Guest's", "Host's"), (guest.Tiles[0], host.Tiles[0]));
        Assert.True(await guest.Sharing.Settle(id, useHost: false));
        await Until(() => host.Tiles[0] == "Guest's", "mine kept");
        Assert.Empty(guest.Sharing.Conflicts);
    }

    [AvaloniaFact]
    public async Task Opening_another_dashboard_does_not_stop_sharing_and_opening_it_again_reconnects()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        await ShareOne(host, guest);
        string id = SharedTab.Group(host.Shared!)!;
        var saved = guest.Session.File!.Copy();
        guest.Session.New();
        await Until(() => guest.Link.Groups.Count == 0, "put away");
        host.Rename("Clock", "Meanwhile");
        guest.Session.Open(saved, null);
        await Until(() => guest.Tiles.Contains("Meanwhile"), "caught up");
        Assert.False(guest.Link.Group(id)!.IsUncompared);
    }

    [AvaloniaFact]
    public async Task Pictures_travel_with_the_tab()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        string picture = Path.Combine(host.Folder, "logo.png");
        await File.WriteAllBytesAsync(picture, [1, 2, 3], TestContext.Current.CancellationToken);
        var image = ModuleModel.CreateImage();
        image["kind"]!["image"]!["cachedFilePath"] = picture;
        host.Session.AddTile(null, image);
        await LinkUp(guest, host);
        host.Sharing.Share(0);
        await Until(() => guest.Link.SharedBy(host.Id).Count == 1, "listed");
        Assert.Equal(FetchProblem.None, await guest.Sharing.Open(guest.Link.SharedBy(host.Id)[0]));
        await Until(() => guest.Files.Copy(SharedFiles.IdOf([1, 2, 3])) is not null, "copied");
        Assert.Equal([1, 2, 3], await File.ReadAllBytesAsync(guest.Files.Copy(SharedFiles.IdOf([1, 2, 3]))!, TestContext.Current.CancellationToken));
    }

    [AvaloniaFact]
    public async Task A_photo_from_the_sharing_computers_folder_stays_up_to_date()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        using var guest = new TestComputer(network, "PC");
        await ShareOne(host, guest);
        string group = SharedTab.Group(guest.Shared!)!, folder = Directory.CreateDirectory(Path.Combine(host.Folder, "Photos")).FullName;
        var settings = new Relay.Desktop.AppSettings { PersonImagesFolder = folder };
        List<(string, string?)> asked = [];
        host.Link.PersonPhoto = new Relay.Desktop.PeoplePhotos(settings).Named;
        File.WriteAllBytes(Path.Combine(folder, "Ann Lee.jpg"), [1, 2, 3]);
        File.WriteAllText(Path.Combine(host.Folder, "secret.jpg"), "no");
        foreach (string name in new[] { "../secret.jpg", "..\\secret.jpg", "Nobody.jpg", "Ann Lee.txt" }) Assert.Equal(404, (await guest.Link.FetchPersonPhoto(group, name, null)).Status);

        string[] names = ["Ann Lee.png", "Ann Lee.jpg"];
        using var stop = new CancellationTokenSource();
        var following = guest.Files.FollowPersonPhoto(group, names, (name, have) =>
        {
            asked.Add((name, have));
            return guest.Link.FetchPersonPhoto(group, name, have);
        }, stop.Token);
        byte[]? Kept() => guest.Files.PersonPhoto(group, names) is { } path ? File.ReadAllBytes(path) : null;
        await Until(() => Kept() is [1, 2, 3], "copied");
        Assert.Null(guest.Files.PersonPhoto("ANOTHER", names));
        await Until(() => asked.Count(a => a == ("Ann Lee.jpg", SharedFiles.IdOf([1, 2, 3]))) >= 2, "asked again");

        // A newer one, under another ending.
        File.WriteAllBytes(Path.Combine(folder, "Ann Lee.png"), [4, 5]);
        File.Delete(Path.Combine(folder, "Ann Lee.jpg"));
        await Until(() => Kept() is [4, 5], "replaced");
        Assert.EndsWith(".png", guest.Files.PersonPhoto(group, names));
        File.Delete(Path.Combine(folder, "Ann Lee.png"));
        asked.Clear();
        await Until(() => asked.Count > 2, "asked while it's gone");
        Assert.Equal([4, 5], Kept());
        stop.Cancel();
        await following;
    }

    [Fact]
    public async Task An_older_relay_is_asked_for_a_photo_only_twice()
    {
        string folder = Directory.CreateTempSubdirectory("relay-photos").FullName;
        var files = new SharedFiles(folder) { PhotoPause = TimeSpan.FromMilliseconds(10) };
        int asked = 0;
        await files.FollowPersonPhoto("A/../B", ["Ann.jpg"], (_, _) => Task.FromResult((asked++ >= 0 ? 200 : 0, new byte[] { 1 })), TestContext.Current.CancellationToken);
        Assert.Equal(2, asked);
        Assert.StartsWith(Path.Combine(folder, "People") + Path.DirectorySeparatorChar, Path.GetFullPath(files.PersonPhoto("A/../B", ["Ann.jpg"])!));
        Directory.Delete(folder, true);
    }

    [Fact]
    public void A_person_tile_knows_which_photo_to_show()
    {
        var tab = new TabModel(new() { ["id"] = "T" });
        PersonPhoto? Photo(params (string, System.Text.Json.Nodes.JsonNode?)[] changes)
        {
            var json = ModuleModel.CreatePerson("ann", "LEE");
            foreach (var (key, value) in changes) json["kind"]!["person"]![key] = value;
            return PersonPhoto.From(new(json), tab);
        }
        Assert.Equal(["ann LEE.png", "ann LEE.jpg", "ann LEE.jpeg", "ann LEE.heic", "Ann Lee.png", "Ann Lee.jpg", "Ann Lee.jpeg", "Ann Lee.heic"], Photo()!.NamesOnHost());
        Assert.Equal(["Ann.jpg"], Photo(("backgroundImageName", "/Users/x/Ann.jpg"))!.NamesOnHost());
        Assert.Equal(["Ann.jpg"], Photo(("backgroundImageName", @"C:\x\Ann.jpg"))!.NamesOnHost());
        Assert.Empty(Photo(("backgroundImageName", "/Users/x/Ann.jpg"), ("relayBackgroundImageHash", "abc"))!.NamesOnHost());
        Assert.Null(Photo(("showPhotoBackground", false)));
        Assert.Null(Photo(("pcoPersonPhotoURL", "https://a/b"))!.PlanningCenterUrl);
        var linked = Photo(("photoSource", "planningCenter"), ("pcoPersonPhotoURL", "https://avatars.planningcenteronline.com/uploads/person/1.jpg?g=224x224#"))!;
        Assert.Empty(linked.NamesOnHost());
        Assert.Equal("https://avatars.planningcenteronline.com/uploads/person/1.jpg?g=512x512%23", PcoPhoto.Sized(new(linked.PlanningCenterUrl!), 512).AbsoluteUri);
        Assert.Equal("https://a/b?g=1x1", PcoPhoto.Sized(new("https://a/b?g=1x1"), 512).AbsoluteUri);
        Assert.Null(Photo(("photoSource", "planningCenter"), ("pcoPersonPhotoURL", "https://avatars.planningcenteronline.com/uploads/initials/AL.png"))!.PlanningCenterUrl);
    }

    [AvaloniaFact]
    public async Task Strangers_see_names_only_and_signatures_work_once()
    {
        var network = new TestNetwork();
        using var host = new TestComputer(network, "Mac");
        host.Sharing.Share(0);
        string id = SharedTab.Group(host.Shared!)!;
        await Until(() => host.Link.Group(id)?.Snapshot is not null, "shared");
        using var http = new HttpClient { BaseAddress = new($"http://127.0.0.1:{host.Link.ListeningPort}") };
        async Task<int> Get(string path, string? device = null, byte[]? secret = null, string nonce = "N")
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, path);
            if (device is not null) request.Headers.Add("X-Relay-Device-Id", device);
            long at = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            if (secret is not null)
            {
                request.Headers.Add("X-Relay-Timestamp", at.ToString());
                request.Headers.Add("X-Relay-Nonce", nonce);
                request.Headers.Add("X-Relay-Signature", LinkSignature.Sign(secret, "GET", path, at, nonce, []));
            }
            return (int)(await http.SendAsync(request, TestContext.Current.CancellationToken)).StatusCode;
        }
        Assert.Equal(200, await Get("/syncedTabs"));
        Assert.Equal(401, await Get($"/syncedTab/{id}"));
        Assert.Equal(404, await Get("/elsewhere"));

        byte[] secret = [.. Enumerable.Repeat((byte)7, 32)];
        host.Store.Save(new("KNOWN", "Known", "mac", false, DateTimeOffset.UtcNow));
        host.Store.SetSecret("KNOWN", secret);
        Assert.Equal(401, await Get($"/syncedTab/{id}", "KNOWN"));
        Assert.Equal(200, await Get($"/syncedTab/{id}", "KNOWN", secret));
        Assert.Equal(401, await Get($"/syncedTab/{id}", "KNOWN", secret));
        Assert.Equal(401, await Get($"/syncedTab/{id}", "KNOWN", new byte[32], "N2"));
        host.Link.SetOn(false);
        await Assert.ThrowsAsync<HttpRequestException>(() => Get("/syncedTabs"));
    }
}
