using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>When a connection counts as offline, and the list of sends that failed. The Mac's tests ask the same.</summary>
public class HealthTests
{
    private static readonly DateTimeOffset start = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero);
    private static ConnectionHealth One(HealthState state, string name = "Rack", string? detail = null) => new("shure." + name, name, ConnectionHealth.Shure, state, detail);

    [Fact]
    public void One_that_keeps_connecting_counts_as_offline_and_the_time_is_kept()
    {
        var center = new HealthCenter();
        int changes = 0;
        center.Changed += () => changes++;
        center.Update([One(HealthState.Connecting)], start);
        center.Update([One(HealthState.Connecting)], start.AddSeconds(10));
        Assert.Equal((HealthState.Connecting, start, null, 1), (center.All[0].State, center.All[0].Since, center.Summary, changes));
        center.Update([One(HealthState.Connecting)], start.AddSeconds(31));
        Assert.Equal((HealthState.Offline, "Still connecting", "1 offline"), (center.All[0].State, center.All[0].Detail, center.Summary));
        center.Update([One(HealthState.Connecting)], start.AddSeconds(33));
        Assert.Equal((start.AddSeconds(31), 2), (center.All[0].Since, changes));
        center.Update([One(HealthState.Online)], start.AddSeconds(40));
        Assert.Equal((start.AddSeconds(40), null, null), (center.All[0].Since, center.All[0].ConnectingSince, center.Summary));
    }

    [Fact]
    public void The_worst_come_first_and_failures_are_kept_up_to_fifty()
    {
        var center = new HealthCenter();
        center.Update([One(HealthState.Stale, "A"), One(HealthState.Offline, "C"), One(HealthState.Offline, "B"), One(HealthState.Online, "D")], start);
        Assert.Equal(["B", "C", "A"], center.Problems.Select(p => p.Name));
        for (int i = 0; i < 60; i++) center.Record(new(start, "Action", $"{i}", ""));
        Assert.Equal((50, "59", "3 offline · 50 failed"), (center.Failures.Count, center.Failures[0].Message, center.Summary));
        center.Update([], start);
        Assert.Equal("50 failed", center.Summary);
        center.ClearFailures();
        Assert.Null(center.Summary);
    }

    [Fact]
    public void Klang_goes_quiet()
    {
        var device = DeviceProfile.Create(DeviceProfile.Klang, "vokal", "10.0.0.40");
        (HealthState, string?) Of(KlangPhase phase, int seconds, string? error = null) => ConnectionHealth.Of(device, phase, error, start, start.AddSeconds(seconds)) is var h ? (h.State, h.Detail) : default;
        Assert.Equal((HealthState.Online, null), Of(KlangPhase.Online, 3));
        Assert.Equal((HealthState.Stale, "Last heard 15 s ago"), Of(KlangPhase.Online, 15));
        Assert.Equal((HealthState.Offline, "Not answering"), Of(KlangPhase.NotAnswering, 0));
        Assert.Equal((HealthState.Offline, "Bad port"), Of(KlangPhase.Failed, 0, "Bad port"));
    }

    [Theory]
    [InlineData("good", "ok", null, HealthState.Online, null)]
    [InlineData("error", "Connecting", null, HealthState.Connecting, null)]
    [InlineData("error", "Disconnected", "Connecting", HealthState.Connecting, null)]
    [InlineData("warning", "Warning", "Low battery", HealthState.Online, "Low battery")]
    [InlineData("warning", "Authentication Failure", null, HealthState.Offline, "Authentication Failure")]
    [InlineData("error", "Disconnected", "No route", HealthState.Offline, "No route")]
    public void Companions_word_for_a_device_decides(string category, string level, string? message, HealthState state, string? detail)
    {
        Assert.Equal((state, detail), ConnectionHealth.Of(new CompanionDevice("a", "atem", true, category, message, level)));
        Assert.Null(ConnectionHealth.Of(new CompanionDevice("a", "atem", false, category, message, level)));
        Assert.Null(ConnectionHealth.Of(new CompanionDevice("a", "atem", true, null, message, level)));
    }

    [Fact]
    public async Task Companions_devices_are_read_without_any_values_chosen()
    {
        const string list = "10.0.0.6:8000/api/connections";
        var gear = new FakeGear();
        gear.Web[list] = """[{"id":"a","label":"atem","enabled":true,"status":{"category":"error","level":"Disconnected","message":"No route"}},{"id":"b","label":"x32","enabled":true,"status":{"category":"good","level":"ok"}}]""";
        var profile = CompanionProfile.Create("Stage", "10.0.0.6");
        using var reader = new CompanionReader(profile.Endpoint, [], gear.Network);
        async Task Until(Func<bool> done)
        {
            for (int i = 0; i < 300 && !done(); i++) await Task.Delay(10, TestContext.Current.CancellationToken);
            Assert.True(done());
        }
        await Until(() => reader.IsConnected == true);
        string[] Names() => [.. ConnectionHealth.Of(profile, reader).Select(h => $"{h.Name} {h.State}")];
        Assert.Equal(["Stage Online", "atem Offline", "x32 Online"], Names());
        profile.Ignore("a", true);
        Assert.Equal(["Stage Online", "x32 Online"], Names());
        profile.Ignore("a", false);
        Assert.Empty(profile.IgnoredDevices);

        // An older Companion can't say, which isn't a problem.
        gear.Web[list] = 404;
        gear.Now += TimeSpan.FromSeconds(6);
        await Until(() => !reader.ListsDevices);
        Assert.Equal(["Stage Online"], Names());
        gear.Web.Clear();
        gear.Now += TimeSpan.FromSeconds(6);
        await Until(() => reader.IsConnected == false);
        Assert.Equal(["Stage Offline"], Names());
    }

    [Fact]
    public void A_failed_send_says_what_it_was()
    {
        var bench = new AutomationBench();
        List<string> failed = [];
        bench.Runtime.SendFailed += (_, source, message) => failed.Add($"{source}: {message}");
        foreach (string kind in new[] { "action.httpRequest", "action.proPresenterTrigger", "action.sendAllConsoles", "action.notify" }) _ = bench.Runtime.RunAction(bench.Add(kind));
        Assert.Equal(["Action: Enter a URL before sending.", "ProPresenter: There’s nothing to send this to.", "Console send: No console is linked on this board."], failed);
    }
}
