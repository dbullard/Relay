using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.SharedValues;
using Xunit;
using ValueType = Relay.Core.SharedValues.ValueType;

namespace Relay.Tests;

/// <summary>Pressing Companion's buttons and reading its values, on a pretend one.</summary>
public class CompanionTests
{
    private const string At = "10.0.0.6:8000/api/";
    private static readonly Endpoint endpoint = new("10.0.0.6", 8000);
    private readonly FakeGear gear = new();

    private static CompanionAction Action(string kind, string button = "1/0/3", string name = "", string value = "") => new(null, kind, button, name, value);
    private async Task<string?> Failure(CompanionAction action)
    {
        try { await CompanionClient.Send(action, endpoint, gear.Network, TestContext.Current.CancellationToken); }
        catch (GearException e) { return e.Message; }
        return null;
    }

    [Theory]
    [InlineData("press", "press")]
    [InlineData("holdDown", "down")]
    [InlineData("release", "up")]
    [InlineData("rotateLeft", "rotate-left")]
    [InlineData("rotateRight", "rotate-right")]
    public async Task Buttons(string kind, string word)
    {
        gear.Web[$"{At}location/1/0/3/{word}"] = "ok";
        Assert.Null(await Failure(Action(kind, " 1 / 0/3")));
        Assert.Equal(("POST", $"{At}location/1/0/3/{word}"), (gear.Asked.Single().Method, gear.Asked.Single().Url));
    }

    [Fact]
    public async Task Variables_are_set_in_the_address_so_they_can_be_cleared()
    {
        gear.Web[$"{At}custom-variable/my%20song/value?value=A%26B%2B%3F%2F"] = "ok";
        gear.Web[$"{At}custom-variable/song/value?value="] = "ok";
        Assert.Null(await Failure(Action("setVariable", name: "my song", value: "A&B+?/")));
        Assert.Null(await Failure(Action("setVariable", name: "song")));
        Assert.Equal("Companion has no variable called “gone”.", await Failure(Action("setVariable", name: "gone")));
    }

    [Fact]
    public async Task What_went_wrong_is_said_as_on_the_mac()
    {
        Assert.Equal("Relay couldn't reach Companion: Nothing is listening at that address.", await Failure(Action("press")));
        gear.Web[$"{At}location/1/0/3/press"] = 404;
        Assert.Equal("Companion answered with an error (404).", await Failure(Action("press")));
        foreach (var (status, text) in new[] { (204, "There's no button at 1/0/3 in Companion. Check the page, row and column."), (400, "Companion didn't accept that button position."),
            (403, "Companion's HTTP API is turned off. Turn it on in Companion under Settings › Protocols."), (500, "Companion answered with an error (500).") })
        {
            gear.Web[$"{At}location/1/0/3/press"] = status;
            Assert.Equal(text, await Failure(Action("press")));
        }
        Assert.Equal("Enter the button's position, such as 1/0/3.", Action("press", "").Problem);
        Assert.Equal("“1/3” isn't a button position. Use page/row/column, such as 1/0/3.", Action("press", "1/3").Problem);
        Assert.NotNull(Action("press", "0/0/0").Problem);
        Assert.Null(Action("press", "2/-1/-3").Problem);
        Assert.Equal("Enter the name of a Companion custom variable.", Action("setVariable").Problem);
    }

    [Fact]
    public async Task Commands_go_in_turn_and_late_ones_are_dropped_except_a_release()
    {
        var queue = new CompanionQueue(gear.Network);
        foreach (string word in new[] { "press", "down", "up" }) gear.Web[$"{At}location/1/0/3/{word}"] = "ok";
        Assert.Null(await queue.Send(Action("holdDown"), endpoint));
        var slow = new TaskCompletionSource<object>();
        gear.Web[$"{At}location/1/0/3/press"] = slow.Task;
        var first = queue.Send(Action("press"), endpoint);
        var late = queue.Send(Action("press"), endpoint);
        var release = queue.Send(Action("release"), endpoint);
        // Three seconds pass while the first is on its way.
        gear.Now += TimeSpan.FromSeconds(3);
        slow.SetResult("ok");
        await Task.WhenAll(first, late, release);
        Assert.Equal((null, "Not sent: Companion was still busy with an earlier command.", null), (await first, await late, await release));
        Assert.Equal(["down", "press", "up"], gear.Asked.Select(a => a.Url.Split('/')[^1]));
    }

    [Theory]
    [InlineData("7", ValueType.Number)]
    [InlineData("-1.5", ValueType.Number)]
    [InlineData("007", ValueType.Text)]
    [InlineData("1.50", ValueType.Text)]
    [InlineData("00:10", ValueType.Text)]
    [InlineData("true", ValueType.Boolean)]
    [InlineData("", ValueType.Text)]
    public void Values_stay_as_Companion_wrote_them(string text, ValueType type) => Assert.Equal((type, text), (CompanionClient.Payload(text).Type, CompanionClient.Payload(text).Display));

    [Theory]
    [InlineData("$(atem:pgm1_input)", "$(atem:pgm1_input)")]
    [InlineData(" custom:song ", "$(custom:song)")]
    [InlineData("song", null)]
    [InlineData("$(a:b) and $(c:d)", null)]
    public void Variables_are_read_as_Companion_shows_them(string typed, string? token) => Assert.Equal(token, CompanionVariable.Parse(typed)?.Token);

    [Theory]
    [InlineData("10.0.0.6", 8000, "10.0.0.6:8000")]
    [InlineData("10.0.0.6:8888", 8000, "10.0.0.6:8888")]
    [InlineData("http://stage.local:8001/tablet", 8000, "stage.local:8001")]
    [InlineData("http://stage.local/", 9000, "stage.local:9000")]
    [InlineData(" ", 8000, null)]
    public void Addresses_can_be_pasted(string typed, int port, string? expected) => Assert.Equal(expected, CompanionProfile.Address(typed, port)?.ToString());

    [Fact]
    public async Task Chosen_values_are_read_and_kept_when_Companion_goes_away()
    {
        var profile = CompanionProfile.Create("Stage", "10.0.0.6");
        Assert.Null(profile.Watch("$(atem:pgm1_input)"));
        Assert.Null(profile.Watch("$(custom:song)"));
        Assert.Null(profile.Watch("$(custom:gone)"));
        Assert.Equal("Relay already reads $(custom:song).", profile.Watch("custom:song"));
        Assert.Equal("""[{"connection":{"label":"atem","name":"pgm1_input"}},{"custom":{"name":"song"}},{"custom":{"name":"gone"}}]""", profile.Json["watchedValues"]!.ToJsonString());
        gear.Web[$"{At}variable/atem/pgm1_input/value"] = "3";
        gear.Web[$"{At}custom-variable/song/value"] = "Way Maker";
        using var reader = new CompanionReader(profile.Endpoint, profile.Watched, gear.Network);
        for (int i = 0; i < 100 && reader.Values.Count < 2; i++) await Task.Delay(10, TestContext.Current.CancellationToken);
        for (int i = 0; i < 100 && reader.IsConnected is null; i++) await Task.Delay(10, TestContext.Current.CancellationToken);
        Assert.Equal([("companion_Stage_connected", "true", ValueStatus.Live), ("companion_atem_pgm1_input", "3", ValueStatus.Live), ("companion_song", "Way Maker", ValueStatus.Live)],
            reader.Observe(profile).Select(o => (o.Name, o.Payload.Display, o.Status)));
        Assert.Equal($"companion:{profile.Id.ToUpperInvariant()}:variable:atem:pgm1_input", reader.Observe(profile).ElementAt(1).Key);
        Assert.Equal("gone", Assert.Single(reader.Missing).Name);
        gear.Web.Clear();
        gear.Web[$"{At}variable/atem/pgm1_input/value"] = 500;
        for (int i = 0; i < 100 && reader.IsConnected == true; i++) await Task.Delay(10, TestContext.Current.CancellationToken);
        Assert.Equal(("false", ValueStatus.Disconnected), (reader.Observe(profile).First().Payload.Display, reader.Observe(profile).ElementAt(1).Status));
    }

    [Fact]
    public void Which_Companion_is_never_a_guess()
    {
        var one = CompanionProfile.Create("One", "a");
        var two = CompanionProfile.Create("Two", "b");
        Assert.Equal("Add Companion in Settings › Companion.", CompanionProfile.Choose([], null).Problem);
        Assert.Same(one, CompanionProfile.Choose([one], null).Profile);
        Assert.Equal("Choose which Companion to use.", CompanionProfile.Choose([one, two], null).Problem);
        two.IsEnabled = false;
        Assert.Same(one, CompanionProfile.Choose([one, two], null).Profile);
        Assert.Equal("“Two” is turned off in Settings › Companion.", CompanionProfile.Choose([one, two], two.Id).Problem);
        Assert.Equal("The chosen Companion connection no longer exists. Pick another one.", CompanionProfile.Choose([one, two], "x").Problem);
    }
}
