using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>Reading a KLANG processor's mixes and changing them, against a pretend one.</summary>
public sealed class KlangTests
{
    private readonly FakeGear gear = new();
    private static readonly DeviceProfile device = DeviceProfile.Create(DeviceProfile.Klang, "Monitors", "10.0.0.40");

    /// <summary>Lets time pass until something is so.</summary>
    private async Task Until(Func<bool> so)
    {
        for (int i = 0; i < 400 && !so(); i++)
        {
            gear.Now = gear.Now.AddSeconds(0.1);
            await Task.Delay(5, TestContext.Current.CancellationToken);
        }
        Assert.True(so());
    }

    private async Task<KlangProcessor> Read()
    {
        var klang = new KlangProcessor(new("10.0.0.40", 9110), "abcd", gear.Network);
        await Until(() => Enumerable.Range(1, 4).All(n => klang.Mix(n)?.ReadAt is not null));
        return klang;
    }

    private static KlangAction Do(string kind, params (string Key, JsonNode Value)[] settings)
    {
        var json = KlangAction.Create(kind);
        foreach (var (key, value) in settings) json[key] = value;
        return KlangAction.From(json);
    }

    [AvaloniaFact]
    public async Task Every_mix_is_read_in_turn()
    {
        var fake = gear.AddKlang();
        fake.Inputs[(3, 5)] = (-12.5, true);
        using var klang = await Read();
        Assert.Equal("Keys & Tracks", klang.MixName(3));
        Assert.Equal((-3, 2, 10), (klang.Mix(3)!.OutputDb!.Value, klang.Mix(3)!.Muted, klang.Mix(3)!.Channels.Count));
        Assert.Equal((5, "Vox", -12.5, true, true), klang.Mix(3)!.Channels[5] is var c ? (c.Input, c.Name, c.GainDb, c.IsMuted, c.IsVisible) : default);
        Assert.False(klang.Mix(1)!.Channels[5].IsMuted);
        Assert.False(klang.Mix(1)!.Channels[9].IsVisible);
        Assert.Equal(9, klang.InputNames.Count());
        // Only asking, never changing.
        Assert.Empty(fake.Told);
        // A change made on the processor shows once its mix comes around again.
        fake.Inputs[(2, 1)] = (-1, true);
        await Until(() => klang.Mix(2)!.Channels[1].IsMuted);
    }

    [AvaloniaFact]
    public async Task Changes_are_sent_and_read_back()
    {
        var fake = gear.AddKlang();
        using var klang = await Read();
        async Task<string> Change(KlangAction action, KlangChangeStatus expected)
        {
            var (write, problem) = klang.Plan(action, "Monitors");
            Assert.Null(problem);
            string said = klang.Describe(write!);
            var change = await klang.Send(write!);
            await Until(() => change.Settled.IsCompleted);
            Assert.Equal(expected, change.Status);
            return said;
        }

        Assert.Equal("Muted 5 Vox in Drums", await Change(Do("mute", ("input", 5)), KlangChangeStatus.Confirmed));
        Assert.True(fake.Inputs[(1, 5)].Muted);
        Assert.Equal("Unmuted 5 Vox in Drums", await Change(Do("mute", ("input", 5), ("muteMode", "toggle")), KlangChangeStatus.Confirmed));
        Assert.Equal("Set input 10 in Bass to −20.5 dB", await Change(Do("setLevel", ("mix", 2), ("input", 10), ("levelDB", -20.5)), KlangChangeStatus.Confirmed));
        Assert.Equal("Set 1 KICK in Drums to 1.5 dB", await Change(Do("nudgeLevel", ("nudgeDB", 2.5)), KlangChangeStatus.Confirmed));
        Assert.Equal("Set mix 4 output to −5.0 dB", await Change(Do("nudgeMix", ("mix", 4), ("nudgeDB", -2)), KlangChangeStatus.Confirmed));
        // Above 0 the master would raise every input instead.
        await Change(Do("setMixLevel", ("mix", 4), ("levelDB", 6)), KlangChangeStatus.Confirmed);
        Assert.Equal(0, fake.Outputs[4]);
        await Change(Do("setLevel", ("levelDB", 50)), KlangChangeStatus.Confirmed);
        Assert.Equal(10, fake.Inputs[(1, 1)].Gain);

        fake.Ignores = true;
        await Change(Do("mute", ("input", 2)), KlangChangeStatus.NotApplied);
        Assert.False(klang.Mix(1)!.Channels[2].IsMuted);
        gear.Udp["10.0.0.40:9110"] = _ => [];
    }

    [AvaloniaFact]
    public async Task Snapshots_and_cues_cant_be_checked()
    {
        var fake = gear.AddKlang();
        using var klang = await Read();
        fake.Told.Clear();
        foreach (var (action, said) in new[]
        {
            (Do("recallSnapshot", ("snapshotNumber", 3)), "Recalled snapshot 3"), (Do("nextSnapshot"), "Recalled the next snapshot"), (Do("previousSnapshot"), "Recalled the previous snapshot"),
            (Do("cue", ("mix", 2)), "Cued Bass"), (Do("cueOff"), "Turned Engineer Cue off"),
        })
        {
            var write = klang.Plan(action, "Monitors").Write!;
            Assert.Equal(said, klang.Describe(write));
            Assert.Equal(KlangChangeStatus.Delivered, (await klang.Send(write)).Status);
        }
        Assert.Equal(["/KLANGfabrik/control/RecallSnapshotByIndex 2 abcd", "/KLANGfabrik/control/RecallNextSnapshot abcd", "/KLANGfabrik/control/RecallPreviousSnapshot abcd",
            "/KLANGfabrik/control/AssignCueOut 2 abcd", "/KLANGfabrik/control/AssignCueOut 0 abcd"], fake.Told.Select(m => $"{m.Address} {string.Join(' ', m.Arguments)}"));
        // Every mix may be different now, so all of them are read again before any can be changed.
        Assert.Equal("Relay hasn’t read mix 1 yet. Try again in a few seconds.", klang.Plan(Do("mute"), "Monitors").Problem);
        await Until(() => Enumerable.Range(1, 4).All(n => klang.Mix(n)!.ReadAt is not null));
    }

    [AvaloniaFact]
    public async Task Changes_made_elsewhere_show_at_once()
    {
        var fake = gear.AddKlang();
        gear.Udp["10.0.0.40:9110"] = data => OscMessage.Parse(data).Single() is { Address: "/Kf/ui/1/ch/1/mute" }
            ? [FakeKlang.Osc("/Kf/ui/1/ch/2/mute/Relayed", true, "ffff"), FakeKlang.Osc("/Kf/ui/1/ch/2/gaindB/Relayed", -7f, "ffff"), FakeKlang.Osc("/Kf/ui/1/name/Relayed", "Sticks", "ffff"), [0x78, 1, 2, 3], FakeKlang.Osc("/Kf/ui/1/ch/99/mute/Relayed", true, "ffff")]
            : fake.Answer(data);
        using var klang = await Read();
        await klang.Send(KlangWrite.Mute(1, 1, true));
        for (int i = 0; i < 100 && klang.MixName(1) != "Sticks"; i++) await Task.Delay(5, TestContext.Current.CancellationToken);
        Assert.Equal("Sticks", klang.MixName(1));
        Assert.Equal((true, -7), (klang.Mix(1)!.Channels[2].IsMuted, klang.Mix(1)!.Channels[2].GainDb));
        Assert.False(klang.Mix(1)!.Channels.ContainsKey(99));
    }

    [AvaloniaFact]
    public async Task Nothing_goes_out_that_cant_be_right()
    {
        gear.AddKlang();
        using (var starting = new KlangProcessor(new("10.0.0.99", 9110), "abcd", gear.Network)) Assert.Equal("Monitors isn’t connected.", starting.Plan(Do("mute"), "Monitors").Problem);
        using var klang = await Read();
        string? Problem(KlangAction action) => klang.Plan(action, "Monitors").Problem;
        Assert.Equal("Mix 1 has no input 11.", Problem(Do("mute", ("input", 11))));
        Assert.Equal("The processor has no mix 5.", Problem(Do("nudgeMix", ("mix", 5))));
        Assert.Equal("The processor has no mix 5.", Problem(Do("cue", ("mix", 5))));
        Assert.Equal("Snapshot 0 isn’t a snapshot number. Snapshots start at 1.", Problem(Do("recallSnapshot", ("snapshotNumber", 0))));
        Assert.NotNull(Problem(Do("somethingNew")));
    }

    [Fact]
    public void Settings_say_what_is_allowed()
    {
        KlangControl On(string json) => KlangControl.From(JsonNode.Parse(json)!.AsObject());
        var plain = On("""{"isEnabled":true}""");
        Assert.Null(plain.Problem(device));
        Assert.Null(plain.Problem(device, Do("cue", ("mix", 9))));
        Assert.Equal("Relay isn’t allowed to change mix 1 on Monitors. Allow it in Settings › External Devices.", plain.Problem(device, Do("mute")));
        Assert.Equal("Levels isn’t allowed on Monitors. Allow it in Settings › External Devices.", plain.Problem(device, Do("setLevel")));
        Assert.Equal("Snapshot Recall isn’t allowed on Monitors. Allow it in Settings › External Devices.", plain.Problem(device, Do("nextSnapshot")));
        Assert.Equal("Control is off for Monitors. Turn it on in Settings › External Devices.", new KlangControl(false).Problem(device, Do("mute")));
        Assert.Null(On("""{"isEnabled":true,"allowedMixes":[1,4],"allowsLevels":true}""").Problem(device, Do("nudgeMix", ("mix", 4))));
    }

    [Fact]
    public void Sandbox_says_what_it_would_do()
    {
        Assert.Equal("Toggle, mix 2, input 5", Do("mute", ("mix", 2), ("input", 5), ("muteMode", "toggle")).Text);
        Assert.Equal("Nudge Mix Level, mix 1, by -1.5 dB", Do("nudgeMix", ("nudgeDB", -1.5)).Text);
        Assert.Equal("Recall Snapshot, 4", Do("recallSnapshot", ("snapshotNumber", 4)).Text);
        Assert.Equal("Cue Off", Do("cueOff").Text);
    }

    [Fact]
    public void A_loop_cant_flood_a_processor()
    {
        var limiter = new KlangLimiter();
        var now = DateTimeOffset.UnixEpoch;
        Assert.Equal(16, Enumerable.Range(0, 40).Count(_ => limiter.Allows(now)));
        Assert.Equal(4, Enumerable.Range(0, 40).Count(_ => limiter.Allows(now.AddSeconds(1))));
    }
}
