using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>The same as the Mac's WirelessHistoryTests, so both apps tell the same story.</summary>
public sealed class WirelessHistoryTests
{
    private static readonly DateTimeOffset Start = new(2026, 5, 10, 9, 0, 0, TimeSpan.Zero);
    private static DateTimeOffset At(double seconds) => Start.AddSeconds(seconds);

    private static WirelessReading Mic(string id = "rx1-1", string receiver = "rx1", string rack = "Rack A", int number = 1, string? name = "Pastor", bool connected = true, bool? on = true, int? battery = 80, int? minutes = 300, int? rf = 5) =>
        new(id, receiver, rack, 0, number, false) { Name = name, IsConnected = connected, IsOn = on, Battery = battery, BatteryMinutes = minutes, RfBars = rf };

    [Fact]
    public void Reads_a_channel_once_per_interval()
    {
        var log = new WirelessHistory();
        log.Record([Mic()], At(0));
        log.Record([Mic(battery: 79)], At(10));
        log.Record([Mic(battery: 78)], At(30));
        Assert.Equal([80, 78], log.Samples("rx1-1").Select(s => s.Battery));
        Assert.Equal((At(0), At(30)), log.Span);
    }

    [Fact]
    public void Reads_nothing_while_off_or_offline()
    {
        var log = new WirelessHistory();
        Assert.Null(log.Span);
        log.Record([Mic(on: false)], At(0));
        log.Record([Mic(connected: false)], At(40));
        log.Record([Mic(on: null)], At(80));
        log.Record([Mic(battery: null, minutes: null, rf: null)], At(120));
        Assert.Empty(log.Samples("rx1-1"));
        Assert.Equal("Pastor", log.Channels["rx1-1"].Name);
    }

    [Fact]
    public void Transmitters_that_go_on_and_off_are_events()
    {
        var log = new WirelessHistory();
        log.Record([Mic(on: false)], At(0));
        Assert.Empty(log.Events);
        log.Record([Mic(battery: 90, minutes: 420)], At(5));
        log.Record([Mic(on: false)], At(10));
        Assert.Equal([WirelessEventKind.TransmitterOn, WirelessEventKind.TransmitterOff], log.Events.Select(e => e.Kind));
        Assert.Equal(("Pastor: transmitter on", "Battery 90%, about 7:00 left. Rack A, channel 1.", "rx1-1"), (log.Events[0].Title, log.Events[0].Detail, log.Events[0].ChannelId));
    }

    [Fact]
    public void Not_knowing_isnt_off()
    {
        var log = new WirelessHistory();
        log.Record([Mic()], At(0));
        log.Record([Mic(on: null)], At(5));
        log.Record([Mic(connected: false, on: false)], At(10));
        log.Record([Mic()], At(15));
        Assert.Equal([WirelessEventKind.ReceiverLost, WirelessEventKind.ReceiverBack], log.Events.Select(e => e.Kind));
    }

    [Fact]
    public void A_receiver_is_lost_once_whatever_its_channels()
    {
        var log = new WirelessHistory();
        WirelessReading[] Both(bool connected) => [Mic(connected: connected), Mic("rx1-2", number: 2, name: "Vocal 2", connected: connected)];
        // One that never connected isn't lost, and its first connection isn't news.
        log.Record(Both(false), At(0));
        log.Record(Both(true), At(1));
        Assert.Empty(log.Events);
        log.Record(Both(false), At(5));
        log.Record(Both(true), At(20));
        Assert.Equal(["Rack A lost connection", "Rack A back online"], log.Events.Select(e => e.Title));
        Assert.Equal("rx1", log.Events[0].ReceiverId);
    }

    [Fact]
    public void Alerts_are_events_too()
    {
        var log = new WirelessHistory();
        log.Record([new WirelessAlert("battery|rx1-1", 2, "Pastor: battery critical", "5%."), new("connection|rx2", 1, "Rack B lost connection", "…"), new("wontLast|rx1-2|12345", 1, "Vocal 2: battery won't last", "…")], At(0));
        Assert.Equal([WirelessEventKind.CriticalAlert, WirelessEventKind.Alert, WirelessEventKind.Alert], log.Events.Select(e => e.Kind));
        Assert.Equal(["rx1-1", null, "rx1-2"], log.Events.Select(e => e.ChannelId));
        Assert.Equal("rx2", log.Events[1].ReceiverId);
    }

    [Fact]
    public void Forgets_what_is_too_old_or_too_much()
    {
        var log = new WirelessHistory { Kept = TimeSpan.FromHours(1) };
        log.Record([Mic(on: false)], At(0));
        log.Record([Mic()], At(1));
        log.Record([Mic()], At(3700));
        Assert.Single(log.Samples("rx1-1"));
        Assert.Empty(log.Events);

        log = new WirelessHistory { MostEvents = 3 };
        for (int i = 0; i < 6; i++) log.Record([Mic(on: i % 2 == 0)], At(i));
        Assert.Equal([At(3), At(4), At(5)], log.Events.Select(e => e.At));
    }

    [Fact]
    public void Exports_a_table()
    {
        var log = new WirelessHistory();
        log.Record([Mic(name: "Pastor, lapel", on: false)], At(0));
        log.Record([Mic(name: "Pastor, lapel", battery: 90, minutes: null, rf: 4), Mic("rx2-1", "rx2", "Rack B", name: "Choir")], At(1));
        Assert.Equal("""
            Time,Type,Receiver,Channel,Name,Battery %,Battery minutes,RF bars,Details
            1,Transmitter on,Rack A,1,"Pastor, lapel",,,,"Pastor, lapel: transmitter on. Battery 90%. Rack A, channel 1."
            1,Reading,Rack A,1,"Pastor, lapel",90,,4,

            """.ReplaceLineEndings("\n"), log.Csv(new HashSet<string> { "rx1-1" }, t => $"{(t - Start).TotalSeconds:0}"));
        string other = log.Csv(new HashSet<string> { "rx2-1" });
        Assert.True(other.Contains("Choir") && !other.Contains("Pastor"));
        Assert.Equal(["plain", "\"say \"\"hi\"\"\"", "\"a\nb\""], new[] { "plain", "say \"hi\"", "a\nb" }.Select(WirelessHistory.Field));
    }
}
