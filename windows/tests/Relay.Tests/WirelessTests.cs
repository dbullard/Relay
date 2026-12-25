using System.Text;
using System.Text.Json.Nodes;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>What Relay makes of the readings from receivers and consoles.</summary>
public sealed class WirelessTests
{
    private static readonly DateTimeOffset Noon = new(2026, 12, 6, 12, 0, 0, TimeSpan.Zero);
    private static OverviewSettings Settings(params (string Key, JsonNode Value)[] settings) => new(new([.. settings.Select(s => KeyValuePair.Create(s.Key, (JsonNode?)s.Value))]));

    private static WirelessReading Reading(int channel, int order = 0) =>
        new($"r{order}-{channel}", $"r{order}", $"Rack {order}", order, channel, false) { Name = $"Mic {channel}", IsConnected = true, WasConnected = true, IsOn = true, Battery = 80, RfBars = 5, HeardAt = Noon };

    [Fact]
    public void Shure_lines_become_readings()
    {
        var axient = new ShureState("AD4Q", 4);
        foreach (string line in new[] { "REP 1 CHAN_NAME {Pastor Mic}", "REP 1 FREQUENCY 0554125", "REP 1 TX_BATT_CHARGE_PERCENT 082", "REP 1 TX_BATT_MINS 00125", "REP 1 CHAN_QUALITY 5", "REP 1 RSSI 1 083", "REP 1 RSSI_LED_BITMAP 1 015", "REP 1 AUDIO_LEVEL_RMS 120", "nonsense", "REP 9 CHAN_NAME x" })
            axient.Take(line, Noon);
        var c = axient[1]!;
        Assert.Equal(("Pastor Mic", "554.125 MHz", 82, "2:05", 4, true), (c.Name, c.Frequency, c.BatteryPercent, c.Battery, c.RfBars, c.IsOn(Noon)));
        Assert.Equal(("A", -37), Assert.Single(c.Status.Antennas));
        Assert.Equal(20, c.Meter(Noon).Left);
        // A dip in link quality isn't a mic being switched off until it lasts.
        axient.Take("REP 1 CHAN_QUALITY 0", Noon.AddSeconds(1));
        Assert.True(c.IsOn(Noon.AddSeconds(1)));
        axient.Take("REP 1 CHAN_QUALITY 0", Noon.AddSeconds(4));
        Assert.False(c.IsOn(Noon.AddSeconds(4)));
        Assert.Null(axient[9]);

        var ulx = new ShureState("ULXD4D", 2);
        ulx.Take("REP 2 BATT_BARS 004", Noon);
        ulx.Take("REP 2 BATT_CHARGE 255", Noon);
        Assert.Equal("80% approx", ulx[2]!.Battery);
        ulx.Take("REP 2 RF_ANTENNA XX", Noon);
        Assert.Equal((false, null), (ulx[2]!.IsOn(Noon), ulx[2]!.Battery));
    }

    [AvaloniaFact]
    public async Task Shure_is_connected_read_and_changed()
    {
        var fake = new FakeGear();
        fake.AddShure();
        using var receiver = new ShureReceiver(new("10.0.0.20", 2202), "AD4Q", 4, fake.Network);
        await Until(() => receiver.State[1]!.Name == "Pastor" && receiver.State[1]!.Status.GainDb == 12);
        Assert.True(receiver.IsConnected);
        Assert.True(receiver.Change(1, "AUDIO_GAIN", "31"));
        await Until(() => receiver.State[1]!.Status.GainDb == 13);
        Assert.Contains(fake.Heard, l => l.StartsWith("< SET 1 AUDIO_GAIN 31 >"));

        using var gone = new ShureReceiver(new("10.0.0.99", 2202), "AD4Q", 4, fake.Network);
        await Until(() => gone.Error is not null);
        Assert.False(gone.Change(1, "AUDIO_MUTE", "ON"));
    }

    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 600 && !done(); i++) await Task.Delay(5);
        Assert.True(done());
    }

    [Fact]
    public void The_overview_judges_by_the_tiles_warning_levels()
    {
        var overview = new WirelessOverview();
        var settings = Settings();
        WirelessReading[] readings =
        [
            Reading(1), Reading(2) with { Battery = 25 }, Reading(3) with { Battery = 15 }, Reading(4) with { RfBars = 1 }, Reading(5) with { IsOn = false, Battery = 3 },
            Reading(6) with { Interference = true, EncryptionMismatch = true }, Reading(7) with { HeardAt = Noon.AddSeconds(-20) }, Reading(1, 1) with { IsConnected = false }, Reading(1, 2) with { IsConnected = false, WasConnected = false },
        ];
        string Words(DateTimeOffset now) => string.Join(' ', overview.Judge(Settings(("sortOrder", "deviceChannel")), readings, now).Select(c => c.Status));
        Assert.Equal("On Warning Critical On Off Critical Stale Reconnecting Offline", Words(Noon));
        // A weak signal counts once it has lasted, since switching a mic off looks the same at first.
        readings = [.. readings.Select(r => r.Channel == 7 || !r.IsConnected ? r : r with { HeardAt = Noon.AddSeconds(12) })];
        Assert.Equal("On Warning Critical Critical Off Critical Stale Reconnecting Offline", Words(Noon.AddSeconds(12)));

        var sorted = overview.Judge(settings, readings, Noon.AddSeconds(12));
        Assert.Equal(["Mic 1", "Mic 3", "Mic 4", "Mic 6", "Mic 2", "Mic 7", "Mic 1", "Mic 1", "Mic 5"], sorted.Select(c => c.Name));
        Assert.Equal("Encryption mismatch, Interference", sorted[3].Troubles);
        Assert.Equal((4, 1), (sorted.Count(c => c.CountsCritical), sorted.Count(c => c.CountsWarning && !c.IsStale)));

        var named = Settings(("channelPersonAssignments", new JsonObject { ["device:rack 0:channel:1"] = "Alex", ["device:rack 0:channel:2"] = "__custom__", ["device:rack 0:channel:3"] = "" }),
            ("customChannelNames", new JsonObject { ["device:rack 0:channel:2"] = "Lead" }), ("sortOrder", "deviceChannel"));
        Assert.Equal(["Alex", "Lead", "Mic 3"], overview.Judge(named, readings, Noon).Take(3).Select(c => c.Name));
    }

    [Fact]
    public void Batteries_are_checked_against_the_service()
    {
        var windows = new JsonArray(new JsonObject { ["id"] = "1", ["label"] = "9:00", ["startsAt"] = PcoText.ToSaved(Noon.AddHours(-1)), ["endsAt"] = PcoText.ToSaved(Noon.AddHours(1)) },
            new JsonObject { ["id"] = "2", ["label"] = "11:00", ["startsAt"] = PcoText.ToSaved(Noon.AddHours(1)), ["endsAt"] = PcoText.ToSaved(Noon.AddHours(3)) });
        var settings = Settings();
        var target = BatteryCheck.Target(settings, windows, Noon)!.Value;
        Assert.Equal((Noon.AddHours(1), "9:00"), target);
        Assert.Equal("11:00", BatteryCheck.Target(settings, windows, Noon.AddHours(2))?.Service);
        Assert.Null(BatteryCheck.Target(settings, windows, Noon.AddHours(4)));
        Assert.Null(BatteryCheck.Target(Settings(("serviceCheckSource", "off")), windows, Noon));

        var channels = new WirelessOverview().Judge(settings, [Reading(1) with { BatteryMinutes = 75 }, Reading(2) with { BatteryMinutes = 40 }, Reading(3) with { Battery = 20 }, Reading(4) with { IsOn = false }, Reading(5) with { IsIem = true }], Noon);
        var check = BatteryCheck.From(settings, target, channels, Noon);
        Assert.Equal([(BatteryVerdict.Short, 35), (BatteryVerdict.NoEstimateLow, 0), (BatteryVerdict.Lasts, 0)], check.Rows.Select(r => (r.Verdict, r.ShortBy)));
        Assert.Equal("2 to check", check.Summary);
    }

    [Fact]
    public void Frequencies_that_clash_are_found()
    {
        Assert.Equal(554125, FrequencyConflict.KHzFrom("554.125 MHz"));
        Assert.Null(FrequencyConflict.KHzFrom(null));
        var found = FrequencyConflict.Find([new("a", "Pastor", 554125), new("b", "Host", 554300), new("c", "Vocal", 560000), new("d", "Band", 565825)], 350, 100);
        Assert.Equal("Pastor and Host are 175 kHz apart", found[0].Title);
        Assert.Contains(found, c => c.IsIntermod && c.Detail == "2 × Vocal (560.000 MHz) − Band (565.825 MHz) = 554.175 MHz, next to Pastor at 554.125 MHz.");
        Assert.Empty(FrequencyConflict.Find([new("a", "A", 500000), new("b", "B", 501000)], 350, 100));
    }

    [Fact]
    public void A_problem_alerts_once_and_again_only_when_it_gets_worse()
    {
        var told = new List<string>();
        var alerts = new WirelessAlerts((fresh, sound) => told.AddRange(fresh.Select(a => a.Title + (sound ? "!" : ""))));
        var overview = new WirelessOverview();
        var settings = Settings(("alertsEnabled", true));
        void See(object tile, int battery, double seconds) => alerts.Report(tile, WirelessAlert.From(settings, overview.Judge(settings, [Reading(1) with { Battery = battery, HeardAt = Noon.AddSeconds(seconds) }], Noon.AddSeconds(seconds)), null), true, Noon.AddSeconds(seconds));
        See("a", 80, 0);
        Assert.Empty(told);
        See("a", 25, 1);
        See("b", 25, 2);
        Assert.Equal(["Mic 1: battery low!"], told);
        See("a", 10, 3);
        Assert.Equal("Mic 1: battery critical!", told[^1]);
        // It goes away and comes back within ten minutes.
        See("a", 80, 10);
        See("b", 80, 60);
        See("a", 10, 120);
        Assert.Equal(2, told.Count);
        See("a", 80, 130);
        See("a", 80, 900);
        See("a", 25, 901);
        Assert.Equal(3, told.Count);

        var lost = overview.Judge(settings, [Reading(1) with { IsConnected = false }, Reading(2) with { IsConnected = false }], Noon);
        Assert.Equal("Relay can't reach this receiver. Its channels: Mic 1, Mic 2.", Assert.Single(WirelessAlert.From(settings, lost, null)).Body);
    }

    [AvaloniaFact]
    public async Task Chargers_say_how_each_bay_is_doing()
    {
        var fake = new FakeGear();
        fake.Tcp["10.0.0.50:2202"] = _ => [Encoding.ASCII.GetBytes("< REP 0 MODEL {SBC220 } >< REP 1 BATT_DETECTED YES >< REP 1 BATT_CHARGE 080 >< REP 1 BATT_TIME_TO_FULL 00065 >< REP 1 BATT_HEALTH 098 >"),
            Encoding.ASCII.GetBytes("< REP 2 BATT_DETECTED YES >< REP 2 BATT_ERROR 004 >< REP 3 BATT_DETECTED NO >< REP 4 BATT_DETECTED YES >< REP 4 BATT_TIME_TO_FULL 65529 >")];
        using var charger = new ShureCharger(new("10.0.0.50", 2202), fake.Network);
        await Until(() => charger.Bays.Count == 4 && charger.Bays[3].IsFull);
        Assert.Equal("SBC220", charger.Model);
        Assert.Equal(["Charging · 80% · 1:05 to full", "Charge failed", "Empty", "Full"], charger.Bays.Select(b => b.Summary.Words));
        Assert.Equal(("1 battery to check", BayTone.Bad), ShureCharger.Summary([charger]));
        Assert.Equal(("Chargers", BayTone.Empty), ShureCharger.Summary([]));
    }

    [Fact]
    public void Sennheiser_receivers_are_read_by_their_own_protocols()
    {
        var ssc = new SennheiserState("EW-DX EM 2", 2);
        ssc.Take("""{"rx1":{"name":"Lead","frequency":550125},"mates":{"tx1":{"battery":{"gauge":70}}}}"""u8.ToArray(), Noon);
        ssc.Take("""{"m":{"rx1":{"rsqi":80}}}"""u8.ToArray(), Noon);
        Assert.Equal(("Lead", 550.125, 70, true), (ssc[1]!.Name, ssc[1]!.Megahertz, ssc[1]!.Battery, ssc[1]!.IsOn));
        ssc.Take("not json"u8.ToArray(), Noon);
        Assert.Equal("Lead", ssc[1]!.Name);

        var g4 = new SennheiserState("EW G4 300", 1);
        g4.Take("Name Host\rFrequency 554300 1 1 0\r"u8.ToArray(), Noon);
        Assert.Equal(("Host", 554.3), (g4[1]!.Name, g4[1]!.Megahertz));
    }

    [AvaloniaFact]
    public async Task Console_meters_arrive_with_names_and_dynamics()
    {
        var fake = new FakeGear();
        fake.AddX32();
        using var meters = ConsoleMeterSource.Open(new("10.0.0.30", 10023), "Behringer_X32", 0, fake.Network);
        meters.Want(this, [1, 2, 3], true);
        await Until(() => meters.Names.Count == 4 && meters.Frame is not null);
        // The switches come after the first levels, so another frame is needed to see them.
        fake.Now = fake.Now.AddSeconds(9);
        await Until(() => fake.Heard.Any(m => m.StartsWith("/ch/03/gate/range")));
        fake.Now = fake.Now.AddSeconds(9);
        await Until(() => meters.Frame!.Dynamics is { } d && d[1].Compressor is not null && d[2].Gate is not null);
        Assert.Equal([-12, -2, -30], meters.Frame!.Levels.Take(3).Select(l => MathF.Round(l)));
        Assert.Equal(6, meters.Frame.Dynamics![1].Compressor!.Value, 0.1);
        Assert.Equal(ChannelDynamics.Shut, meters.Frame.Dynamics[2].Gate);
        Assert.Null(meters.Frame.Dynamics[0].Gate);
        Assert.DoesNotContain(fake.Heard, m => m.Contains("/mix/"));
    }

    [Fact]
    public void Meter_settings_pick_the_channels()
    {
        ConsoleMetersSettings From(params (string Key, JsonNode Value)[] settings)
        {
            var module = new ModuleModel(ModuleModel.CreateConsoleMeters());
            foreach (var (key, value) in settings) module.Settings[key] = value;
            return ConsoleMetersSettings.From(module);
        }
        Assert.Equal("Ch 1–16", ConsoleMetersSettings.Summary(From().Channels(32), false));
        Assert.Equal([30, 31, 32], From(("firstChannel", 30)).Channels(32));
        Assert.Equal("3 channels", ConsoleMetersSettings.Summary(From(("pickedChannels", new JsonArray(9, 3, 5, 3, 99))).Channels(32), false));
        Assert.Equal(32, From(("channelCount", 200)).Channels(256).Count);
        Assert.Equal([0xDF, 0xD3, 0xDF, 0xDE, 0xD3, 0x01], WingMeters.Command([0xDF, 0xD3, 0x01]).Select(b => (int)b));
    }

    [AvaloniaFact]
    public async Task Klang_answers_and_takes_a_cue()
    {
        var fake = new FakeGear();
        fake.AddKlang();
        using var klang = new KlangProcessor(new("10.0.0.40", 9110), "abcd", fake.Network);
        Assert.False(await klang.Cue(1) && klang.Phase != KlangPhase.Online);
        await Until(() => klang.Phase == KlangPhase.Online && klang.Mixes.Count == 4 && klang.Frame is not null);
        Assert.Equal(("Drums", "Mix 3", 4), (klang.MixName(1), klang.MixName(3), klang.MixCount));
        Assert.Equal([-30, -10, -40, -90], klang.Frame!.Levels);
        fake.Heard.Clear();
        Assert.True(await klang.Cue(2));
        Assert.Contains(fake.Heard, m => m.StartsWith("/KLANGfabrik/control/AssignCueOut"));
        fake.Udp.Clear();
        fake.Now = fake.Now.AddSeconds(9);
        fake.Udp["10.0.0.40:9110"] = _ => [];

        Assert.Equal("Control is off for K. Turn it on in Settings › External Devices.", new KlangControl(false, true).Problem(DeviceProfile.Create(DeviceProfile.Klang, "K", "10.0.0.40")));
    }
}
