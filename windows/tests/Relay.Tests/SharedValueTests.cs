using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.SharedValues;
using Xunit;
using ValueType = Relay.Core.SharedValues.ValueType;

namespace Relay.Tests;

public class SharedValueTests
{
    private static readonly DateTime now = new(2026, 12, 27, 10, 0, 0);

    private static SharedValueStore With(params (string Name, ValuePayload Payload)[] values)
    {
        var store = new SharedValueStore();
        foreach (var (name, payload) in values) store.Create(name, new ValueBinding.Manual(), payload);
        return store;
    }

    [Fact]
    public void Tokens_become_values_in_every_form()
    {
        var store = With(("Pastor Battery", ValuePayload.Of(64)), ("song", ValuePayload.OfJson("""{"title":"Joy","keys":["D","E"]}""")));
        Assert.Equal("64 64 64 / ", store.Render("#pastor_battery #{pastor_battery} #{shared:pastor_battery} / #{missing}"));
        Assert.Equal("Joy in E", store.Render("#{song.title} in #{song.keys.1}"));
        Assert.Null(store.Text("#nobody"));
        store.Create("quote", new ValueBinding.Manual(), ValuePayload.Of("Sam \"Lead\""));
        Assert.Equal("Sam \"Lead\"", JsonNode.Parse(store.RenderJson("""{"name":"#{quote}"}"""))!["name"]!.GetValue<string>());
        Assert.NotNull(store.Problem("PASTOR battery"));
        Assert.Null(store.Create("pastor battery", new ValueBinding.Manual()));
    }

    [Theory]
    [InlineData("#{count} * 2 + 1", ValueType.Number, "7")]
    [InlineData("(#{count} - 1) / 4", ValueType.Number, "0.5")]
    [InlineData("#{count} > 2 && #{on}", ValueType.Boolean, "true")]
    [InlineData("#{count} / 0", ValueType.Number, null)]
    [InlineData("#{nobody} + 1", ValueType.Number, null)]
    public void Expressions_are_worked_out(string expression, ValueType type, string? expected)
    {
        var store = With(("count", ValuePayload.Of(3)), ("on", ValuePayload.Of(true)));
        Assert.Equal(expected, ValueExpression.Evaluate(expression, type, store.Resolve)?.Display);
    }

    [Fact]
    public void Computed_values_follow_and_are_as_fresh_as_their_parts()
    {
        var store = new SharedValueStore();
        store.Sync([new("integration:A:level", "part", ValuePayload.Of(2))], now);
        store.Create("double", new ValueBinding.Computed("#{part} * 2", ValueType.Number));
        store.Create("again", new ValueBinding.Computed("#{double} * 2", ValueType.Number));
        store.Sync([new("integration:A:level", "part", ValuePayload.Of(5))], now.AddSeconds(1));
        Assert.Equal("20", store.Text("again"));
        Assert.Equal(Freshness.Current, store.Reading("#{double}")!.Freshness);
        store.Sync([], now.AddSeconds(2));
        Assert.Equal(Freshness.OutOfDate, store.Reading("#{double}")!.Freshness);
        Assert.Equal(1, store.UsedBy("double"));
        // One that goes round in a circle has no value, and doesn't hang.
        store.Create("loop", new ValueBinding.Computed("#{loop} + 1", ValueType.Number));
        Assert.Null(store.Text("loop"));
    }

    [Fact]
    public void They_are_saved_in_the_macs_shape_and_what_isnt_understood_is_kept()
    {
        string folder = Directory.CreateTempSubdirectory().FullName, path = Path.Combine(folder, "SharedValues.json");
        try
        {
            var store = new SharedValueStore(path);
            store.Create("cue", new ValueBinding.Manual(), ValuePayload.Of(3));
            store.Create("level", new ValueBinding.Osc("/level", ValueType.Number));
            store.Create("rack", new ValueBinding.Wireless(true, "D1", 2, "batteryPercent"));
            store.Save();
            var again = new SharedValueStore(path);
            Assert.Equal(["cue", "level", "rack"], again.Values.Select(v => v.Name));
            Assert.Equal("3", again.Text("cue"));
            Assert.Equal(new ValueBinding.Wireless(true, "D1", 2, "batteryPercent"), again.Find("rack")!.Binding);
            File.WriteAllText(path, "not json");
            Assert.Empty(new SharedValueStore(path).Values);
        }
        finally { Directory.Delete(folder, true); }
    }

    [Fact]
    public void Osc_that_goes_quiet_still_counts()
    {
        var store = new SharedValueStore();
        store.Create("level", new ValueBinding.Osc("/level", ValueType.Number));
        store.HearOsc("/level", null, 7, null, now.AddSeconds(-60));
        store.HearOsc("/other", "x", null, null, now);
        store.Sync([], now);
        Assert.Equal("7", store.Text("level"));
        Assert.Equal(Freshness.Quiet, store.Reading("#{level}")!.Freshness);
        Assert.Contains(store.RecentOsc, o => o.Address == "/other");
    }

    [Fact]
    public void Only_old_unused_ones_relay_made_are_cleared_away()
    {
        string tab = Guid.NewGuid().ToString().ToUpperInvariant(), other = Guid.NewGuid().ToString().ToUpperInvariant();
        var store = new SharedValueStore();
        Observation Seen(string owner, string name) => new($"planningcenter:{owner}:x_{name}", name, ValuePayload.Of("x"));
        store.Sync([Seen(tab, "used"), Seen(tab, "unused"), Seen(other, "elsewhere")], now.AddDays(-20));
        store.Create("mine", new ValueBinding.Manual(), ValuePayload.Of("x"));
        store.Sync([], now);
        string document = $$"""{"id":"{{tab}}","text":"#{used}"}""";
        string[] Names(bool ignoringAge, DateTime at) => [.. store.Unused(document, ignoringAge, at).Select(id => store.Values.First(v => v.Id == id).Name)];
        // Another dashboard's values can't be judged from this one.
        Assert.Equal(["unused"], Names(false, now));
        Assert.Empty(Names(false, now.AddDays(-15)));
    }

    // Value trigger

    private readonly ValueTriggers triggers = new();
    private DateTime clock = now;

    private string Run(ValueRule rule, ValuePayload? payload, int seconds = 1, Freshness freshness = Freshness.Current)
    {
        var fired = new List<string>();
        for (int i = 0; i < seconds; i++)
        {
            clock = clock.AddSeconds(1);
            fired.AddRange(triggers.Check([("n", rule)], clock, _ => payload is null ? null : new(payload, freshness)).Select(f => f.Payload.Display));
        }
        return string.Join(' ', fired);
    }

    private static ValueRule Rule(string rule, string comparison = "", double hold = 0, double cooldown = 0) => new("#{x}", rule, comparison, hold, cooldown);
    private static ValuePayload Of(object value) => value switch { bool b => ValuePayload.Of(b), string s => ValuePayload.Of(s), _ => ValuePayload.Of(Convert.ToDouble(value)) };

    [Fact]
    public void It_fires_once_when_a_number_crosses()
    {
        var low = Rule("below", "120");
        Assert.Equal("", Run(low, Of(130), 5));
        Assert.Equal("119", Run(low, Of(119)));
        Assert.Equal("", Run(low, Of(90), 30));
        Assert.Equal("", Run(low, Of(120)));
        Assert.Equal("119", Run(low, Of(119)));
        Assert.Equal("", Run(low, Of("--"), 5));
    }

    [Theory]
    [InlineData("equals", "Doors", "Walk-in", " doors ")]
    [InlineData("equals", "5.0", "4", "5")]
    [InlineData("equals", "Off", true, false)]
    [InlineData("notEquals", "Live", "Live", "Break")]
    [InlineData("above", " 95.5 ", "95", "96")]
    [InlineData("changes", "", "a", "b")]
    public void It_compares_text_numbers_and_yes_or_no(string rule, string comparison, object from, object to)
    {
        // What the value already was isn't news.
        Assert.Equal("", Run(Rule(rule, comparison), Of(from), 60));
        Assert.Equal(Of(to).Display, Run(Rule(rule, comparison), Of(to), 5));
    }

    [Fact]
    public void It_can_wait_for_a_value_to_stay()
    {
        var offline = Rule("equals", "false", hold: 5);
        Run(offline, Of(true));
        Assert.Equal("", Run(offline, Of(false), 4));
        Assert.Equal("", Run(offline, Of(true), 4));
        Assert.Equal("", Run(offline, Of(false), 5));
        Assert.Equal("false", Run(offline, Of(false), 60));

        var settled = Rule("changes", hold: 3);
        Run(settled, Of(0));
        for (int i = 1; i <= 10; i++) Assert.Equal("", Run(settled, Of(i)));
        Assert.Equal("10", Run(settled, Of(10), 20));
    }

    [Fact]
    public void The_cooldown_stops_a_loop_but_keeps_the_last_change()
    {
        var any = Rule("changes", cooldown: 5);
        Run(any, Of(0));
        int fired = 0;
        for (int i = 1; i <= 60; i++) if (Run(any, Of(i)).Length > 0) fired++;
        Assert.Equal(12, fired);

        var slow = Rule("changes", cooldown: 10);
        Run(slow, Of("a"));
        Assert.Equal("b", Run(slow, Of("b")));
        Assert.Equal("", Run(slow, Of("c"), 9));
        Assert.Equal("c", Run(slow, Of("c"), 30));

        var low = Rule("below", "10", cooldown: 10);
        Run(low, Of(20));
        Assert.Equal("5", Run(low, Of(5)));
        Run(low, Of(20));
        Run(low, Of(5), 3);
        Assert.Equal("", Run(low, Of(20), 30));
    }

    [Fact]
    public void Old_values_dont_fire()
    {
        var offline = Rule("equals", "false");
        Run(offline, Of(true));
        Assert.Equal("", Run(offline, Of(false), 30, Freshness.OutOfDate));
        triggers.Clear();
        var low = Rule("below", "120");
        Run(low, Of(130));
        Run(low, Of(130), 20, Freshness.OutOfDate);
        Assert.Equal("100", Run(low, Of(100)));
        // A long gap, or a computer that slept, starts again.
        Run(offline, Of(true));
        Run(offline, Of(true), 120, Freshness.OutOfDate);
        Assert.Equal("", Run(offline, Of(false), 30));
        var any = Rule("changes");
        Run(any, Of("a"));
        clock = clock.AddHours(8);
        Assert.Equal("", Run(any, Of("b"), 5));
    }

    [Fact]
    public void A_quiet_source_still_counts()
    {
        var any = Rule("changes");
        Assert.Equal("", Run(any, Of(0), 5, Freshness.Quiet));
        Assert.Equal("", Run(any, Of(1), 5));
        Run(any, Of(1), 300, Freshness.Quiet);
        Assert.Equal("2", Run(any, Of(2)));
        // New settings start again.
        Run(Rule("below", "10"), Of(20));
        Assert.Equal("", Run(Rule("below", "30"), Of(20), 5));
    }

    // In automations

    [Fact]
    public async Task A_value_starts_an_automation_that_uses_it()
    {
        var bench = new AutomationBench();
        var values = bench.Runtime.Sources.Values;
        var battery = values.Create("battery", new ValueBinding.Manual(), ValuePayload.Of(50))!;
        string trigger = bench.Add("moduleGroup.valueTrigger", ("token", "#{shared:battery}"), ("rule", "below"), ("comparison", "20"));
        string note = bench.Note("Battery is #{shared:battery}%"), web = bench.Add("action.httpRequest", ("urlString", "http://x/#{battery}"), ("method", "POST"), ("body", """{"b":"#{battery}"}"""));
        bench.Link(trigger, note);
        bench.Link(trigger, web);
        bench.Session.SetLive(true);
        void Second()
        {
            bench.Advance(1000);
            bench.Runtime.Tick();
        }
        for (int i = 0; i < 3; i++) Second();
        Assert.Empty(bench.Gear.Sent);
        values.SetManual(battery.Id, ValuePayload.Of(12));
        Second();
        await Task.Yield();
        Assert.Equal(["""http POST http://x/12 {"b":"12"}""", "notify Battery is 12%"], bench.Gear.Sent.Order());

        // Only in Live Mode.
        bench.Session.SetLive(false);
        values.SetManual(battery.Id, ValuePayload.Of(90));
        for (int i = 0; i < 9; i++) Second();
        values.SetManual(battery.Id, ValuePayload.Of(5));
        for (int i = 0; i < 9; i++) Second();
        Assert.Equal(2, bench.Gear.Sent.Count);
    }

    [Fact]
    public void A_variable_can_follow_one_and_then_isnt_set_by_automations()
    {
        var bench = new AutomationBench();
        bench.Runtime.Sources.Values.Create("unix", new ValueBinding.Manual(), ValuePayload.Of("123.8"));
        string variable = bench.Add("utility.variable", ("name", "clock"), ("valueType", "number"), ("manualNumberValue", 9), ("sharedValueToken", "#{unix}"));
        string Value() => GraphValues.Variable(bench.Session.Board!, bench.Session.Board!.Nodes[variable], bench.Clock, bench.Runtime.Sources);
        Assert.Equal("123", Value());
        string set = bench.Add("action.setVariable", ("targetVariableNodeId", variable), ("numberValue", 4));
        _ = bench.Runtime.RunAction(set);
        Assert.Equal(NodeRun.Failed, bench.Runtime.Status(set)!.Run);
        Assert.Equal("123", Value());
        Assert.Equal("Now 123, {nobody:1} and #hashtag", bench.Runtime.Sources.RenderTile("Now #{clock}, {nobody:1} and #hashtag", bench.Session.Board, bench.Clock));
        // In a Text tile, a value looks the way its token did, wherever the token falls.
        var rich = RichText.Read("");
        rich.Replace(0, 0, "Now #{clock}", new JsonObject { ["NSUnderline"] = 1 });
        rich.Replace(rich.Length, 0, " #{clock}!", []);
        bench.Runtime.Sources.RenderTile(rich, bench.Session.Board, bench.Clock);
        Assert.Equal([("Now 123", true), (" 123!", false)], rich.Parts.Select(p => (p.Text, MacFormat.IsUnderlined(p.Format))));
    }
}
