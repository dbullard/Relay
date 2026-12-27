using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>Battery levels in console channel names. The cases are those of the Mac's ConsoleBatteryNamesTests.</summary>
public class BatteryNamesTests
{
    private static BatteryLevel Percent(int p) => new(Percent: p);
    private static BatteryLevel Bars(int b) => new(Bars: b);

    [Theory]
    [InlineData("Wes", 80, null, 12, "Wes 80%")]
    [InlineData("Wes", null, 3, 12, "Wes 3/5")]
    [InlineData("Wes", null, null, 12, "Wes")]
    [InlineData("Pastor Michael", 100, null, 12, "Pastor 100%")]
    [InlineData("Pastor Michael", 5, null, 8, "Pasto 5%")]
    [InlineData("Wes 70%", 80, null, 12, "Wes 80%")]
    [InlineData("Wes 3/5", null, null, 12, "Wes")]
    [InlineData("Zoë Zoë Zoë", 80, null, 12, "Zoë Zo 80%")]
    [InlineData("👩‍👩‍👧 Choir", 80, null, 12, "80%")]
    [InlineData("Wes", 100, null, 4, "100%")]
    public void The_level_goes_after_the_name_and_only_the_name_is_cut(string name, int? percent, int? bars, int length, string expected)
    {
        string made = BatteryNameFormat.Compose(name, new(percent, bars), length);
        Assert.Equal(expected, made);
        Assert.True(System.Text.Encoding.UTF8.GetByteCount(made) <= length);
    }

    [Theory]
    [InlineData("Wes 80%", "Wes")]
    [InlineData(" Wes HH 0/5 ", "Wes HH")]
    [InlineData("80%", "")]
    [InlineData("Wes 101%", "Wes 101%")]
    [InlineData("Wes80%", "Wes80%")]
    [InlineData("Wes 6/5", "Wes 6/5")]
    [InlineData("Wes 13/5", "Wes 13/5")]
    [InlineData("Mic 2", "Mic 2")]
    public void Only_a_level_comes_off_a_name(string name, string expected) => Assert.Equal(expected, BatteryNameFormat.Strip(name));

    [Fact]
    public void A_name_read_back_is_the_base_name_or_a_new_one()
    {
        var mapping = new BatteryMapping("1", 1, "S", 1, "Pastor Mike", "Pastor M 80%");
        Assert.Equal(("Pastor Mike", false), BatteryNameFormat.Read("Pastor M 80%", mapping));
        // The console kept fewer characters.
        Assert.Equal(("Pastor Mike", false), BatteryNameFormat.Read("Pastor M 8", mapping));
        Assert.Equal(("Pastor Mike", false), BatteryNameFormat.Read("Pastor Mike 70%", mapping));
        Assert.Equal(("Jo", true), BatteryNameFormat.Read("Jo", mapping));
        Assert.Equal(("Jo", true), BatteryNameFormat.Read("Jo 80%", mapping));
        Assert.Equal(("", false), BatteryNameFormat.Read(" ", mapping));
    }

    [Fact]
    public void Readings_become_levels()
    {
        Assert.Equal(Percent(82), new BatteryReading(true, true, 82).Level);
        Assert.Equal(Bars(4), new BatteryReading(true, true, 80, true).Level);
        Assert.Equal(default, new BatteryReading(true, false, 82).Level);
        Assert.Equal(default, new BatteryReading(false, true, 82).Level);
        Assert.False(new BatteryReading(true).IsSettled);
    }

    [Fact]
    public void Names_pair_the_way_the_mac_pairs_them()
    {
        static string Pairs(MicMatches m) => string.Join(' ', m.Mappings.Select(p => $"{p.Input}={p.ShureId}{p.ShureChannel}"));
        static MicMatches Match(Dictionary<int, string> inputs, bool guesses, params MicChannel[] mics) => BatteryNameMatcher.Match(inputs, mics, [], guesses);
        Assert.Equal("1=A1 2=A2", Pairs(Match(new() { [1] = "Wes HH", [2] = "amy" }, false, new("A", 1, "wes-hh"), new("A", 2, "Amy"))));
        // Cut off, then the first word, which both need the same numbers.
        Assert.Equal("3=A1", Pairs(Match(new() { [3] = "Pastor Michael" }, false, new MicChannel("A", 1, "Pastor M"))));
        Assert.Equal("3=A1", Pairs(Match(new() { [3] = "Wes Vox" }, false, new MicChannel("A", 1, "Wes HH"))));
        Assert.Equal("", Pairs(Match(new() { [3] = "WL 10", [4] = "ACO 2" }, false, new("A", 1, "WL 1"), new("A", 2, "ACO 1"))));
        Assert.Equal("", Pairs(Match(new() { [1] = "CH 1", [2] = "AD4Q-2" }, false, new("A", 1, "CH 1"), new("A", 2, "AD4Q-2"))));
        // Two inputs of one name are never guessed.
        var twice = Match(new() { [1] = "Wes", [2] = "Wes" }, true, new MicChannel("A", 1, "Wes"));
        Assert.Equal(("", "Wes"), (Pairs(twice), string.Join(',', twice.SharedInputs)));
        // Two mics of one name: the one that's on, or a guess when it's asked for.
        Assert.Equal("1=B1", Pairs(Match(new() { [1] = "Wes" }, false, new("A", 1, "Wes"), new("B", 1, "Wes", true))));
        var shared = Match(new() { [1] = "Wes" }, false, new("A", 1, "Wes"), new("B", 1, "Wes"));
        Assert.Equal(("", "Wes"), (Pairs(shared), string.Join(',', shared.SharedMics)));
        var guess = Match(new() { [1] = "WL 1", [2] = "WL 2" }, true, new("A", 1, "WL 1"), new("B", 1, "WL 1"), new("B", 2, "WL 2"));
        Assert.Equal(("1=B1 2=B2", "WL 1"), (Pairs(guess), string.Join(',', guess.GuessedMics)));
        Assert.Equal(2, BatteryNameMatcher.BestInput(new("A", 1, "Amy"), new Dictionary<int, string> { [1] = "Wes", [2] = "Amy" }, []));
        Assert.Equal(5, BatteryNameMatcher.BestInput(new("A", 1, "Amy"), new Dictionary<int, string> { [4] = "CH 4", [5] = "Wes" }, []));
        Assert.Equal(1, BatteryNameMatcher.BestInput(new("A", 1, "Amy"), new Dictionary<int, string>(), []));
    }

    /// <summary>One computer with an X32 and two receivers.</summary>
    internal sealed class Rig
    {
        public readonly Connections Saved = new();
        public readonly BatteryNames Names;
        public readonly List<string> Sent = [];
        public readonly Dictionary<int, BatteryReading> Packs = [];
        public readonly List<string> Announced = [];
        public BatteryNameHold? Hold;
        public DateTimeOffset Now = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero);
        public IReadOnlyList<MicChannel> Mics = [];
        public int Asked;
        public string Failing = "";
        public readonly string Desk, Rack;

        public Rig(string computer = "PC", bool hasRack = true)
        {
            var desk = DeviceProfile.Create(DeviceProfile.Console, "FOH", "10.0.0.31", "Behringer_X32");
            var rack = DeviceProfile.Create(DeviceProfile.Shure, "Rack A", "10.0.0.20", "AD4Q");
            Saved.Put("devices", desk);
            if (hasRack) Saved.Put("devices", rack);
            (Desk, Rack) = (desk.Id, rack.Id);
            Names = new(Saved)
            {
                Send = (_, input, name) =>
                {
                    if (name == Failing) return Task.FromResult<string?>("No.");
                    Sent.Add($"{input}={name}");
                    return Task.FromResult<string?>(null);
                },
                Read = (_, channel) => Packs.GetValueOrDefault(channel), Hold = () => Hold, Mics = () => Mics, AskForMicNames = () => Asked++, Announce = (title, text) => Announced.Add($"{title}: {text}"),
                ComputerId = () => computer, Now = () => Now,
            };
        }

        public BatteryNameSettings Settings => Saved.Device(Desk)!.BatteryNames()!;
        public BatteryMapping Pair(int input, int channel, string name, bool byName = false) => new(Json.NewId(), input, Rack, channel, name, ByName: byName);
        public void Set(params BatteryMapping[] pairs) => Names.Edit(Desk, s => s with { IsEnabled = true, Mappings = [.. pairs] });
        public string Pairs => string.Join(' ', Settings.Mappings.Select(m => $"{m.Input}={m.BaseName}"));

        public async Task<string> Tick(double seconds = 2)
        {
            Now = Now.AddSeconds(seconds);
            Sent.Clear();
            await Names.Tick();
            return string.Join(' ', Sent);
        }
    }

    private static readonly BatteryReading Eighty = new(true, true, 80);

    [Fact]
    public async Task Renames_when_the_level_moves_a_step_and_puts_the_name_back()
    {
        var rig = new Rig();
        rig.Set(rig.Pair(5, 1, "Wes"));
        rig.Packs[1] = Eighty;
        Assert.Equal("5=Wes 80%", await rig.Tick());
        Assert.Equal("Wes 80%", rig.Settings.Mappings[0].LastSent);
        rig.Packs[1] = new(true, true, 74);
        Assert.Equal("", await rig.Tick(30));
        rig.Packs[1] = new(true, true, 70);
        Assert.Equal("5=Wes 70%", await rig.Tick());
        rig.Packs[1] = new(true, true, 50);
        Assert.Equal("", await rig.Tick());
        Assert.Equal("5=Wes 50%", await rig.Tick(20));
        rig.Packs[1] = new(true, false, 50);
        Assert.Equal("5=Wes", await rig.Tick(20));
        rig.Packs[1] = Eighty;
        Assert.Equal("5=Wes 80%", await rig.Tick(20));

        // Turned off, it goes back at once, whatever the time since the last rename.
        rig.Names.Edit(rig.Desk, s => s with { IsEnabled = false });
        Assert.Equal("5=Wes", await rig.Tick());
        Assert.Null(rig.Settings.Mappings[0].LastSent);
        Assert.Equal("", await rig.Tick(60));
    }

    [Fact]
    public async Task Removing_or_moving_a_pair_puts_its_name_back()
    {
        var rig = new Rig();
        var (one, two) = (rig.Pair(1, 1, "Wes"), rig.Pair(2, 2, "Amy"));
        rig.Set(one, two);
        rig.Packs[1] = rig.Packs[2] = Eighty;
        await rig.Tick();
        rig.Names.Edit(rig.Desk, s => s.Without(one.Id).Changing(two.Id, m => m with { Input = 3, BaseName = "Jo", LastSent = null }));
        Assert.Equal("1=Wes 2=Amy 3=Jo 80%", await rig.Tick());
        Assert.Equal([one.PairKey], rig.Settings.Removed);
        var back = rig.Settings.Restoring(one, 0, true);
        Assert.Equal(["Wes", "Jo"], back.Mappings.Select(m => m.BaseName));
        Assert.Empty(back.Removed);
    }

    [Fact]
    public async Task Only_renames_live_and_where_the_automations_run()
    {
        var rig = new Rig();
        rig.Set(rig.Pair(1, 1, "Wes"));
        rig.Packs[1] = Eighty;
        rig.Hold = BatteryNames.NotLive;
        Assert.Equal("", await rig.Tick());
        Assert.Equal("Waiting for Live mode", rig.Names.HoldReason(rig.Desk));
        rig.Hold = null;
        Assert.Equal("1=Wes 80%", await rig.Tick());
        Assert.Null(rig.Names.HoldReason(rig.Desk));

        // Another computer goes on from the same names.
        rig.Hold = new("FOH's Mac runs them", IsElsewhere: true);
        Assert.Equal("", await rig.Tick());
        rig.Hold = BatteryNames.NotLive;
        Assert.Equal("", await rig.Tick());
        rig.Hold = null;
        Assert.Equal("1=Wes 80%", await rig.Tick());

        // Sandbox Mode and Hold send nothing, not even to put names back, until they end.
        rig.Hold = new("Paused in Sandbox Mode");
        rig.Names.Edit(rig.Desk, s => s with { IsEnabled = false });
        Assert.Equal("", await rig.Tick());
        Assert.False(rig.Names.HasNamesToRestore);
        rig.Hold = null;
        Assert.Equal("1=Wes", await rig.Tick());
        rig.Names.Edit(rig.Desk, s => s with { IsEnabled = true });
        Assert.Equal("1=Wes 80%", await rig.Tick());
        rig.Hold = new("Paused in Sandbox Mode");
        await rig.Tick();
        rig.Hold = BatteryNames.NotLive;
        Assert.Equal("1=Wes", await rig.Tick());
        Assert.Equal("", await rig.Tick());
    }

    [Fact]
    public async Task Sandbox_mode_in_the_middle_stops_the_rest()
    {
        var rig = new Rig();
        rig.Set(rig.Pair(1, 1, "Wes"), rig.Pair(2, 2, "Amy"));
        rig.Packs[1] = rig.Packs[2] = Eighty;
        var names = new BatteryNames(rig.Saved)
        {
            Send = (_, input, name) =>
            {
                rig.Sent.Add($"{input}={name}");
                rig.Hold = new("Paused in Sandbox Mode");
                return Task.FromResult<string?>(null);
            },
            Read = (_, channel) => rig.Packs[channel], Hold = () => rig.Hold,
        };
        await names.Tick();
        Assert.Equal(["1=Wes 80%"], rig.Sent);
    }

    [Fact]
    public async Task Waits_for_the_receiver_after_starting_and_tries_again_after_a_failure()
    {
        var rig = new Rig();
        rig.Set(rig.Pair(1, 1, "Wes") with { LastSent = "Wes 60%" }, rig.Pair(2, 2, ""), rig.Pair(3, 3, "Amy"));
        Assert.Equal("", await rig.Tick());
        Assert.Equal("", await rig.Tick(10));
        // Nothing heard for a while: an old level must not stay. Amy was never changed.
        Assert.Equal("1=Wes", await rig.Tick(6));
        rig.Failing = "Wes 80%";
        rig.Packs[1] = Eighty;
        Assert.Equal("", await rig.Tick(20));
        Assert.Null(rig.Settings.Mappings[0].LastSent);
        rig.Failing = "";
        Assert.Equal("1=Wes 80%", await rig.Tick());
        Assert.True(rig.Names.HasNamesToRestore);
        rig.Sent.Clear();
        await rig.Names.Finish();
        Assert.Equal(["1=Wes"], rig.Sent);
    }

    [Fact]
    public async Task A_name_changed_on_the_console_or_by_an_automation_is_the_new_base()
    {
        var rig = new Rig();
        rig.Set(rig.Pair(1, 1, "Wes"));
        rig.Packs[1] = Eighty;
        await rig.Tick();
        rig.Names.NameRead(rig.Desk, 1, "Wes 80%");
        Assert.Equal("1=Wes", rig.Pairs);
        Assert.Equal("", await rig.Tick());
        rig.Names.NameRead(rig.Desk, 1, "Amy");
        Assert.Equal("1=Amy 80%", await rig.Tick());

        Assert.Equal("John 80%", rig.Names.NameToSend(rig.Desk, 1, "John"));
        Assert.Equal("", await rig.Tick());
        rig.Packs[1] = new(true, true, 60);
        Assert.Equal("1=John 60%", await rig.Tick(20));
        Assert.Equal("Pat", rig.Names.NameToSend(rig.Desk, 9, "Pat"));
        Assert.Equal("", rig.Names.NameToSend(rig.Desk, 1, ""));
        Assert.Equal("1=John", rig.Pairs);
        rig.Hold = BatteryNames.NotLive;
        Assert.Equal("Jo 80%", rig.Names.NameToSend(rig.Desk, 1, "Jo 80%"));
        Assert.Equal("1=Jo", rig.Pairs);
        Assert.Equal("Jo", rig.Names.ConsoleNames(rig.Saved.Device(rig.Desk)!)[1]);
    }

    [Fact]
    public async Task Links_by_name_and_says_so_once()
    {
        var rig = new Rig();
        rig.Hold = BatteryNames.NotLive;
        rig.Mics = [new(rig.Rack, 1, "Wes"), new(rig.Rack, 2, "Amy"), new(rig.Rack, 3, "Jo")];
        rig.Names.NameRead(rig.Desk, 1, "Wes");
        rig.Names.NameRead(rig.Desk, 4, "Amy");
        await rig.Tick();
        Assert.Equal("1=Wes 4=Amy", rig.Pairs);
        Assert.True(rig.Settings is { IsEnabled: false, ShouldOffer: true });
        Assert.Equal(["Mics linked to FOH: Wes and Amy now pair with Shure channels. Turn on battery levels in Settings › External Devices › FOH."], rig.Announced);

        // One that was removed by hand stays away, and one whose names go on disagreeing is undone after a minute.
        rig.Names.Edit(rig.Desk, s => s.Without(s.Mappings[1].Id));
        rig.Names.NameRead(rig.Desk, 2, "Jo");
        await rig.Tick();
        Assert.Equal("1=Wes 2=Jo", rig.Pairs);
        Assert.Single(rig.Announced);
        rig.Names.NameToSend(rig.Desk, 1, "Pat");
        await rig.Tick();
        Assert.Equal("1=Pat 2=Jo", rig.Pairs);
        await rig.Tick(61);
        Assert.Equal("2=Jo", rig.Pairs);
        Assert.True(rig.Asked > 0);
        rig.Names.MicNamed(rig.Rack, 1, "Pat");
        await rig.Tick();
        Assert.Equal("2=Jo 1=Pat", rig.Pairs);

        // Only the computer that runs automations links.
        rig.Hold = new("Elsewhere", IsElsewhere: true);
        rig.Names.Edit(rig.Desk, s => s with { Mappings = [], Removed = [] });
        await rig.Tick(20);
        Assert.Equal("", rig.Pairs);
    }

    [Fact]
    public void In_ear_transmitters_and_other_consoles_have_none()
    {
        Assert.False(DeviceProfile.Create(DeviceProfile.Shure, "Ears", model: "P10T").IsMicReceiver());
        Assert.False(DeviceProfile.Create(DeviceProfile.Shure, "PSM rack", model: "AD4Q").IsMicReceiver());
        Assert.True(DeviceProfile.Create(DeviceProfile.Shure, "Rack", model: "AD4Q").IsMicReceiver());
        Assert.Null(DeviceProfile.Create(DeviceProfile.Console, "SQ", model: "AH_SQ").NameLimit());
        var desk = DeviceProfile.Create(DeviceProfile.Console, "Desk", model: "AH_Avantis");
        Assert.Equal(8, desk.NameLength());
        desk.SetBatteryNames(new() { Length = 6 });
        Assert.Equal(6, desk.NameLength());
    }

    // Linked computers

    private static void Swap(Rig from, Rig to) =>
        to.Names.Receive(JsonNode.Parse(new JsonArray([.. from.Names.Shared().Select(s => s.ToJson())]).ToJsonString())!.AsArray().Select(BatteryNameShare.From).OfType<BatteryNameShare>());

    [Fact]
    public void Linked_computers_end_up_with_the_same_setup()
    {
        var (a, b) = (new Rig("A"), new Rig("B"));
        a.Set(a.Pair(1, 1, "Wes") with { LastSent = "Wes 80%" });
        Swap(a, b);
        Assert.Equal("1=Wes", b.Pairs);
        Assert.True(b.Settings.IsEnabled);
        Assert.Equal((b.Rack, null), (b.Settings.Mappings[0].ShureId, b.Settings.Mappings[0].LastSent));
        // Nothing bounces.
        int revision = a.Settings.Revision;
        Swap(b, a);
        Swap(a, b);
        Assert.Equal((revision, revision), (a.Settings.Revision, b.Settings.Revision));
        Assert.Equal("Wes 80%", a.Settings.Mappings[0].LastSent);

        // The newest wins though its clock is behind.
        b.Now = b.Now.AddDays(-3);
        b.Names.Edit(b.Desk, s => s with { Step = 25, Mappings = s.Mappings.Add(b.Pair(2, 2, "Amy")) });
        Swap(b, a);
        Assert.Equal(("1=Wes 2=Amy", 25), (a.Pairs, a.Settings.Step));

        // Changed on both at once: both changes stay, and both computers agree.
        a.Names.Edit(a.Desk, s => s with { Mappings = s.Mappings.Add(a.Pair(3, 3, "Jo")) });
        b.Names.Edit(b.Desk, s => s with { Mappings = s.Mappings.Add(b.Pair(4, 4, "Pat")) });
        Swap(b, a);
        Swap(a, b);
        Swap(b, a);
        Assert.Equal(["Amy", "Jo", "Pat", "Wes"], a.Settings.Mappings.Select(m => m.BaseName).Order());
        Assert.Equal(["Amy", "Jo", "Pat", "Wes"], b.Settings.Mappings.Select(m => m.BaseName).Order());
        Assert.Equal(a.Settings.Revision, b.Settings.Revision);
    }

    [Fact]
    public void Two_setups_that_never_met_are_combined()
    {
        var (a, b) = (new Rig("A"), new Rig("B"));
        a.Set(a.Pair(1, 1, "Wes", byName: true));
        b.Names.Edit(b.Desk, s => s with { LinksByName = false, Mappings = [b.Pair(1, 2, "Amy"), b.Pair(2, 3, "Jo")] });
        Swap(a, b);
        // Made by hand beats made by name.
        Assert.Equal("1=Amy 2=Jo", string.Join(' ', b.Settings.Mappings.OrderBy(m => m.Input).Select(m => $"{m.Input}={m.BaseName}")));
        Assert.True(b.Settings is { IsEnabled: true, LinksByName: false });
        Swap(b, a);
        Assert.Equal(b.Pairs, a.Pairs);
    }

    [Fact]
    public void Pairs_on_a_receiver_only_one_computer_has_survive()
    {
        var (a, b) = (new Rig("A"), new Rig("B", hasRack: false));
        a.Set(a.Pair(1, 1, "Wes"));
        a.Names.Edit(a.Desk, s => s.Without(s.Mappings[0].Id).Adding([a.Pair(2, 2, "Amy")]));
        Swap(a, b);
        Assert.Empty(b.Settings.Mappings);
        Assert.Equal("Amy", Assert.Single(b.Settings.Foreign).BaseName);
        b.Names.Edit(b.Desk, s => s with { Step = 5 });
        Swap(b, a);
        Assert.Equal(("2=Amy", 5), (a.Pairs, a.Settings.Step));
    }

    [AvaloniaFact]
    public async Task Computers_share_the_setup_over_the_network()
    {
        var network = new TestNetwork();
        using var mac = new TestComputer(network, "Booth Mac");
        using var pc = new TestComputer(network, "Stage PC");
        var (theirs, mine) = (new Rig(mac.Id), new Rig(pc.Id));
        theirs.Set(theirs.Pair(1, 1, "Wes"));
        (mac.Link.Batteries, pc.Link.Batteries) = (theirs.Names, mine.Names);
        await SharingPeerTests.LinkUp(pc, mac);
        await SharingPeerTests.Until(() => mine.Saved.Device(mine.Desk)!.BatteryNames()?.Mappings.Count == 1, "shared");
        Assert.Null(pc.Link.Batteries.WhyNotSharing(mac.Id));
        mine.Names.NoteComputer(mac.Id, "Booth Mac", "runs an older Relay; update it there");
        await SharingPeerTests.Until(() => mine.Names.NotSharing.Count == 0, "shares after all");
    }
}
