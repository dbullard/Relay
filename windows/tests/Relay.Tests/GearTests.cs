using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

public sealed class GearTests : IDisposable
{
    private readonly FakeGear fake = new();
    private readonly string folder = Directory.CreateTempSubdirectory("relay-gear").FullName;
    private static readonly Endpoint Wall = new("10.0.0.5", 8080), Slides = new("10.0.0.6", 1025);

    public void Dispose() => Directory.Delete(folder, true);

    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 600 && !done(); i++) await Task.Delay(5);
        Assert.True(done());
    }

    private sealed class Backwards : ISecretBox
    {
        public string Seal(string secret) => new([.. secret.Reverse()]);
        public string Open(string sealed_) => new([.. sealed_.Reverse()]);
    }

    private static ResolumeComposition Read(string json) => ResolumeComposition.Parse((JsonObject)JsonNode.Parse(json)!);

    [Fact]
    public void Connections_are_kept_with_their_passwords_sealed()
    {
        string path = Path.Combine(folder, "connections.json");
        var first = new Connections(path, new Backwards());
        Assert.Equal("127.0.0.1:8080", Assert.Single(first.Resolume).Endpoint.ToString());
        var main = ProPresenterProfile.Create("Main Room", "10.0.0.6");
        main.Json["fromANewerRelay"] = 7;
        first.Put("proPresenter", main);
        first.Put("proPresenter", ProPresenterProfile.Create("Youth", "10.0.0.7"));
        first.SetSecret(main.Id, "hunter2");
        Assert.DoesNotContain("hunter2", File.ReadAllText(path));

        var again = new Connections(path, new Backwards());
        Assert.Equal(["Main Room", "Youth"], again.ProPresenter.Select(p => p.Name));
        Assert.Equal(7, again.ProPresenter[0].Json.Int("fromANewerRelay"));
        Assert.Equal("hunter2", again.Secret(main.Id));

        // A tile made on another computer names a connection this one doesn't have, and reads the active one.
        Assert.Equal("Main Room", again.ProPresenterFor("not-here")?.Name);
        again.SetValue("proPresenterActive", again.ProPresenter[1].Id);
        Assert.Equal("Youth", again.ProPresenterFor(null)?.Name);
        Assert.Equal("Main Room", again.ProPresenterFor(main.Id)?.Name);
        again.Remove("proPresenter", main.Id);
        Assert.Equal("", again.Secret(main.Id));
        Assert.Equal("Youth", Assert.Single(again.ProPresenter).Name);
    }

    [Fact]
    public void Tiles_reading_the_same_thing_share_one_connection()
    {
        int made = 0;
        var shared = new Shared<string, FakeSocket>(_ => { made++; return new(); });
        var (a, b) = (shared.Hold("x"), shared.Hold("x"));
        Assert.Same(a.Value, b.Value);
        a.Dispose();
        a.Dispose();
        Assert.Single(shared.Running);
        b.Dispose();
        Assert.Empty(shared.Running);
        shared.Hold("x");
        Assert.Equal(2, made);
    }

    [Fact]
    public void Resolume_rows_say_why_a_layer_is_off_before_what_it_plays()
    {
        var rows = ResolumeRow.All(Read(FakeGear.Composition()), true);
        Assert.Equal(["Videos", "Layer 3", "Lower Thirds", "Backgrounds"], rows.Select(r => r.Layer));
        Assert.Equal("Videos, Welcome Video, 0:40 left", rows[0].Spoken(rows[0].Status(60_000, 30)));
        Assert.Equal(ResolumeState.Empty, rows[1].Status(null, 30).State);
        Assert.Equal(("On", "60%"), (rows[2].Status(null, 30).Text, rows[2].OpacityText));
        Assert.Equal("Bypassed", rows[3].Status(1000, 30).Text);
        Assert.Equal(3, ResolumeRow.All(Read(FakeGear.Composition()), false).Count);
        Assert.True(rows[0].Status(70_001, 30).IsSoon);
        Assert.False(rows[0].Status(69_000, 30).IsSoon);
        Assert.False(rows[0].Status(99_000, 0).IsSoon);
        Assert.Equal("Ended", rows[0].Status(99_960, 30).Text);
    }

    [Fact]
    public void A_soloed_layer_hides_its_neighbors()
    {
        var json = (JsonObject)JsonNode.Parse(FakeGear.Composition())!;
        json["layers"]![1]!["solo"] = new JsonObject { ["value"] = true };
        var rows = ResolumeRow.All(ResolumeComposition.Parse(json), true);
        Assert.Equal(["Not soloed", "Not soloed", "On", "Bypassed"], rows.Select(r => r.Status(null, 30).Text));
        json["master"] = new JsonObject { ["value"] = 0 };
        Assert.Equal("Master is at 0%", ResolumeComposition.Parse(json).OutputWarning);
    }

    [Fact]
    public async Task Resolume_positions_run_between_reads_and_failures_show()
    {
        var socket = fake.Sockets[FakeGear.Wall] = new();
        fake.Web[FakeGear.WallRead] = FakeGear.Composition();
        using var monitor = new ResolumeMonitor(Wall, 1.5, fake.Network);
        await Until(() => monitor.Health == GearHealth.Live && socket.Sent.Any(s => s.Contains("by-id/904")));
        Assert.All(socket.Sent, s => Assert.Contains("subscribe", s));
        socket.Say("""{"type":"parameter_update","id":904,"value":75000}""");
        await Until(() => monitor.Position(monitor.Composition!.Layers[3].Current!) == 75000);

        fake.Web.Clear();
        await Until(() => monitor.Health == GearHealth.Stale);
        fake.Now += TimeSpan.FromSeconds(31);
        Assert.Equal(GearHealth.Failed, monitor.Health);
        Assert.Equal("Nothing is listening at that address.", monitor.Error);
        fake.Web[FakeGear.WallRead] = FakeGear.Composition();
        await Until(() => monitor.Health == GearHealth.Live);
        Assert.All(fake.Asked, a => Assert.Equal("GET", a.Method));
    }

    private ProPresenterMonitor Watch(ProPresenterFeed feed, string transport = "auto", string password = "") => new(new(Slides, password, transport, feed, 0.5), fake.Network);

    [Fact]
    public async Task ProPresenter_slides_skip_disabled_ones_and_never_go_stale_unnoticed()
    {
        fake.AddProPresenter();
        using var monitor = Watch(ProPresenterFeed.Slides, password: "secret");
        await Until(() => monitor.SucceededAt is not null);
        var state = monitor.State;
        Assert.Equal(("Amazing Grace", 0, 4, 2), (state.Presentation, state.Slide, state.Total, state.NextSlide));
        Assert.Equal(("Verse 1", "Chorus"), (state.GroupOf(2)?.Name, state.GroupOf(3)?.Name));
        Assert.Equal("Softly", state.Notes);
        Assert.All(fake.Asked, a => Assert.Equal(("GET", "secret"), (a.Method, a.Password)));

        fake.Web.Clear();
        await Until(() => monitor.Error is not null);
        Assert.Null(monitor.State.Text);
    }

    [Fact]
    public async Task ProPresenter_answers_over_TCP_when_the_web_doesnt()
    {
        fake.Lines[FakeGear.Slides + "/v1/timers/current"] = """[{"id":{"uuid":"t1","name":"Preservice"},"time":"00:04:30","state":"running"}]""";
        using var monitor = Watch(ProPresenterFeed.Timers);
        await Until(() => monitor.SucceededAt is not null);
        Assert.Equal("Preservice  •  00:04:30  •  running", Assert.Single(monitor.State.Timers).Line);
        await Task.Delay(50, TestContext.Current.CancellationToken);
        // Once it's known, the web isn't tried again.
        Assert.Single(fake.Asked);
    }

    [Fact]
    public async Task ProPresenter_messages_come_from_the_chosen_target()
    {
        fake.AddProPresenter();
        using var stage = Watch(ProPresenterFeed.Stage);
        using var audience = Watch(ProPresenterFeed.Audience);
        await Until(() => stage.State.Message is not null && audience.State.Message is not null);
        Assert.Equal(("Wrap it up", "Parent of 214"), (stage.State.Message, audience.State.Message));
        Assert.Equal(fake.Now, stage.MessageAt);
        fake.Web[FakeGear.Slides + "/v1/stage/message"] = "\"\"";
        await Until(() => stage.State.Message is null);
        Assert.Null(stage.MessageAt);
    }

    [Fact]
    public void Repeated_slides_arent_guessed_between()
    {
        var groups = ProPresenterReply.Groups(JsonNode.Parse("""{"groups":[{"name":"A","color":"#336699","slides":[{"text":"Same"},{"text":"Only one","uuid":"X"},{"text":"same "}]}]}"""));
        Assert.Null(ProPresenterReply.Find(groups, null, "Same"));
        Assert.Equal(1, ProPresenterReply.Find(groups, null, " only  ONE"));
        Assert.Equal(1, ProPresenterReply.Find(groups, "x", null));
        Assert.Equal(0.4, groups[0].Color!.Value.Green, 3);
    }
}
