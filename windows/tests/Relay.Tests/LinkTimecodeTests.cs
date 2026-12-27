using System.Diagnostics;
using System.Net;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Timecode;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>Timecode between computers, with the numbers of the Mac's LinkTimecodeTests and MTCOutputTests.</summary>
public class LinkTimecodeTests
{
    private const long Second = 1_000_000_000, Ahead = 5 * Second, Start = 100 * Second;
    private static readonly byte[] Secret = Enumerable.Repeat((byte)3, 32).ToArray(), Key = Enumerable.Repeat((byte)7, 32).ToArray();
    private static readonly Stopwatch Watch = Stopwatch.StartNew();
    private static long Now() => Watch.Elapsed.Ticks * 100 + Start;

    [Fact]
    public void Every_message_survives_the_trip()
    {
        LinkTimecodeMessage[] messages =
        [
            new LinkTimecodeMessage.Anchor(new(true, TimecodeRate.Fps2997Df, 123_456.75, 987_654_321_000), 987_654_321_000),
            new LinkTimecodeMessage.Anchor(null, 1), new LinkTimecodeMessage.Ping(42), new LinkTimecodeMessage.Pong(1, ulong.MaxValue, 3), new LinkTimecodeMessage.Bye(),
        ];
        foreach (var (message, i) in messages.Select((m, i) => (m, (uint)i + 1)))
        {
            byte[] bytes = LinkTimecodePacket.Write(0xDEAD_BEEF_0000_0001, i, message, Key);
            Assert.Equal((0xDEAD_BEEF_0000_0001, i, message), LinkTimecodePacket.Read(bytes, Key));
            Assert.Null(LinkTimecodePacket.Read(bytes, Secret));
            bytes[^20] ^= 1;
            Assert.Null(LinkTimecodePacket.Read(bytes, Key));
        }
        Assert.Null(LinkTimecodePacket.Read("nonsense"u8, Key));
        Assert.NotEqual(LinkTimecodePacket.Key(Secret, [1, 2, 3]), LinkTimecodePacket.Key(Secret, [1, 2, 4]));
    }

    /// <summary>An answer that took these milliseconds each way.</summary>
    private static void Pong(LinkTimecodeClock clock, long at, double there, double back)
    {
        long heard = at + (long)(there * 1e6) + Ahead, answered = heard + 50_000;
        clock.Take(new LinkTimecodeMessage.Pong((ulong)at, (ulong)heard, (ulong)answered), answered - Ahead + (long)(back * 1e6));
    }

    private static void Hear(LinkTimecodeClock clock, bool running, TimecodeRate rate, double frames, long at) =>
        clock.Take(new LinkTimecodeMessage.Anchor(new(running, rate, frames, at + Ahead)), at);

    [Fact]
    public void Trusts_the_quickest_answer()
    {
        var clock = new LinkTimecodeClock();
        foreach (var (there, back, i) in new[] { (40.0, 2.0, 0), (3, 90, 1), (1, 1, 2), (25, 25, 3) }) Pong(clock, Start + i * Second, there, back);
        Assert.InRange(clock.Offset!.Value, Ahead - 100_000, Ahead + 100_000);
        clock.Take(new LinkTimecodeMessage.Pong(10, 0, 0), 5);
        Assert.InRange(clock.Offset!.Value, Ahead - 100_000, Ahead + 100_000);
    }

    [Fact]
    public void Small_corrections_never_step_back_and_big_ones_jump()
    {
        var clock = new LinkTimecodeClock();
        Pong(clock, Start, 1, 1);
        Hear(clock, true, TimecodeRate.Fps30, 1000, Start);
        Assert.Equal((TimecodeStatus.Locked, 1030), (clock.Read(Start + Second).Status, clock.Read(Start + Second).Frame));

        long t = Start + Second / 2;
        double before = clock.Read(t).Position, last = before;
        Hear(clock, true, TimecodeRate.Fps30, 1014, t);
        Assert.Equal(before, clock.Read(t).Position, 6);
        for (int i = 1; i <= 30; i++)
        {
            double now = clock.Read(t + i * 40_000_000L).Position;
            Assert.True(now > last);
            last = now;
        }
        Assert.Equal(1014 + 45, clock.Read(t + Second * 3 / 2).Position, 6);
        Hear(clock, true, TimecodeRate.Fps30, 50_000, t + 2 * Second);
        Assert.Equal(50_000, clock.Read(t + 2 * Second).Position, 6);
    }

    [Fact]
    public void Says_what_happened_when_the_messages_stop()
    {
        var clock = new LinkTimecodeClock();
        Assert.Equal(TimecodeStatus.Starting, clock.Read(Start).Status);
        Pong(clock, Start, 1, 1);
        Hear(clock, true, TimecodeRate.Fps25, 0, Start);
        Assert.Equal(TimecodeStatus.Locked, clock.Read(Start + Second).Status);
        Assert.Equal((TimecodeStatus.Freewheel, 75), (clock.Read(Start + 3 * Second).Status, clock.Read(Start + 3 * Second).Frame));
        Assert.Equal((TimecodeStatus.Lost, 162), (clock.Read(Start + 20 * Second).Status, clock.Read(Start + 20 * Second).Frame));
        long t = Start + 30 * Second;
        Hear(clock, false, TimecodeRate.Fps25, 400, t);
        Assert.Equal(new(TimecodeStatus.Stopped, TimecodeRate.Fps25, 400), clock.Read(t + Second));
        clock.Take(new LinkTimecodeMessage.Bye(), t + 2 * Second);
        Assert.Equal(TimecodeStatus.Ended, clock.Read(t + 3 * Second).Status);
    }

    private static LinkTimecodeFollower Follow(LinkTimecodeSession session, Func<long>? clock = null, byte[]? secret = null) =>
        new(new(IPAddress.Loopback, session.Port), session.Id, LinkTimecodePacket.Key(secret ?? Secret, session.Nonce), clock ?? Now);

    [Fact]
    public async Task Follows_another_computer_within_a_frame()
    {
        long began = Now();
        TimecodeAnchor? shared = new(true, TimecodeRate.Fps2997Df, 10_000, began);
        using var source = new LinkTimecodeSource(_ => shared, Now, IPAddress.Loopback);
        // This one's clock is an hour behind.
        const long behind = 3600 * Second;
        using var follower = Follow(source.Open("MAC", Secret)!, () => Now() - behind);
        await SharingPeerTests.Until(() => follower.Read().Status == TimecodeStatus.Locked, "locked");
        Assert.InRange(follower.Read().Position - shared.FramesAt(Now()), -1, 1);
        shared = new(false, TimecodeRate.Fps25, 77, Now());
        await SharingPeerTests.Until(() => follower.Read() == new TimecodeReading(TimecodeStatus.Stopped, TimecodeRate.Fps25, 77), "stopped");
        shared = null;
        await SharingPeerTests.Until(() => follower.Read().Status == TimecodeStatus.NoSignal, "no signal");
        source.Close("MAC");
        await SharingPeerTests.Until(() => follower.Read().Status == TimecodeStatus.Ended, "ended");
        Assert.Equal(0, source.Followers);
    }

    [Fact]
    public async Task Answers_nobody_with_the_wrong_key()
    {
        using var source = new LinkTimecodeSource(_ => null, Now, IPAddress.Loopback);
        var first = source.Open("MAC", Secret)!;
        using var stranger = Follow(first, secret: Key);
        await Task.Delay(300, TestContext.Current.CancellationToken);
        Assert.Equal(TimecodeStatus.Starting, stranger.Read().Status);
        Assert.NotEqual(first.Id, source.Open("MAC", Secret)!.Id);
        Assert.Equal(1, source.Followers);
        for (int i = 1; i < 32; i++) Assert.NotNull(source.Open($"MAC{i}", Secret));
        Assert.Null(source.Open("ONE MORE", Secret));
    }

    [AvaloniaFact]
    public async Task Only_linked_computers_get_timecode()
    {
        var network = new TestNetwork();
        using TestComputer booth = new(network, "Booth PC"), stage = new(network, "Stage Mac");
        using var source = new LinkTimecodeSource(_ => new(false, TimecodeRate.Fps24, 48, Now()), Now, IPAddress.Loopback);
        stage.Link.TimecodeAsked = source.Open;
        stage.Link.Unlinked += source.Close;
        stage.Link.ShareTimecode(true);
        Assert.Empty(booth.Link.TimecodeSources);
        Assert.Null(await booth.Link.FollowTimecode(stage.Id, Now));
        await SharingPeerTests.LinkUp(booth, stage);
        Assert.Equal("Stage Mac", booth.Link.TimecodeSources.Single().DeviceName);
        using (var follower = await booth.Link.FollowTimecode(stage.Id, Now))
        {
            await SharingPeerTests.Until(() => follower!.Read().Text == "00:00:02:00", "followed");
            stage.Link.Unlink(booth.Id);
            await SharingPeerTests.Until(() => follower!.Read().Status == TimecodeStatus.Ended, "unlinked");
        }
        stage.Link.ShareTimecode(false);
        await SharingPeerTests.Until(() => booth.Link.TimecodeSources.Count == 0, "gone");
    }

    private static List<(long At, byte[] Bytes)> Generate(MidiTimecodeOut generator, TimecodeRate rate, double from, double seconds, Func<double, double>? jump = null)
    {
        var all = new List<(long, byte[])>();
        const long early = 3_000_000;
        for (long t = Start; t < Start + (long)(seconds * Second);)
        {
            double position = from + (t - Start) / 1e9 * rate.Speed;
            var (messages, next) = generator.Step(new(TimecodeStatus.Locked, rate, jump?.Invoke(position) ?? position), t, t + early);
            all.AddRange(messages);
            t = Math.Max(t + 1, Math.Min(t + 3_000_000, (next ?? long.MaxValue) - early));
        }
        return all;
    }

    [Fact]
    public void Writes_midi_timecode_as_the_mac_does()
    {
        int frame = new TimecodeValue(17, 42, 35, 19).Number(TimecodeRate.Fps25);
        Assert.Equal("F103F111F123F132F14AF152F161F173", string.Concat(Enumerable.Range(0, 8).Select(i => Convert.ToHexString(MidiTimecodeOut.Quarter(i, frame, TimecodeRate.Fps25)))));
        Assert.Equal("F07F7F0101312A2313F7", Convert.ToHexString(MidiTimecodeOut.Whole(frame, TimecodeRate.Fps25)));
        Assert.Equal((0x40, 0x60), (MidiTimecodeOut.Whole(0, TimecodeRate.Fps2997Df)[5], MidiTimecodeOut.Whole(0, TimecodeRate.Fps2997Ndf)[5]));

        var sent = Generate(new(), TimecodeRate.Fps30, 1000.3, 1);
        Assert.InRange(sent.Count, 116, 120);
        Assert.Equal(MidiTimecodeOut.Quarter(0, 1001, TimecodeRate.Fps30), sent[0].Bytes);
        Assert.InRange(sent[0].At - Start, 0.7 / 30 * 1e9 - 1000, 0.7 / 30 * 1e9 + 1000);
        Assert.All(sent.Zip(sent.Skip(1)), pair => Assert.InRange(pair.Second.At - pair.First.At, 1e9 / 120 - 1000, 1e9 / 120 + 1000));
        Assert.Equal([0, 1, 2, 3, 4, 5, 6, 7, 0, 1], sent.Take(10).Select(m => m.Bytes[1] >> 4));
    }

    [Fact]
    public void Its_midi_timecode_reads_back_at_every_rate()
    {
        foreach (var rate in new[] { TimecodeRate.Fps23976, TimecodeRate.Fps24, TimecodeRate.Fps25, TimecodeRate.Fps2997Df, TimecodeRate.Fps2997Ndf, TimecodeRate.Fps30 })
        {
            double from = new TimecodeValue(1, 59, 58, 3).Number(rate);
            var reader = new MidiTimecode();
            foreach (var (at, bytes) in Generate(new(), rate, from, 4)) reader.Hear(bytes, at);
            var anchor = reader.Anchor(Start + 4 * Second)!;
            Assert.Equal((true, rate), (anchor.Running, anchor.Rate));
            Assert.InRange(anchor.FramesAt(Start + 4 * Second) - from - 4 * rate.Speed, -0.05, 0.05);
        }
    }

    [Fact]
    public void Midi_timecode_stops_moves_and_goes_quiet()
    {
        var generator = new MidiTimecodeOut();
        Generate(generator, TimecodeRate.Fps25, 500, 0.2);
        TimecodeReading At(double position, TimecodeStatus status = TimecodeStatus.Stopped) => new(status, TimecodeRate.Fps25, position);
        Assert.Equal(MidiTimecodeOut.Whole(1000, TimecodeRate.Fps25), Assert.Single(generator.Step(At(1000.6), 1, 2).Messages).Bytes);
        Assert.Empty(generator.Step(At(1000.6), 3, 4).Messages);
        Assert.Equal(MidiTimecodeOut.Whole(2000, TimecodeRate.Fps25), Assert.Single(generator.Step(At(2000), 5, 6).Messages).Bytes);
        foreach (var status in new[] { TimecodeStatus.Lost, TimecodeStatus.NoSignal, TimecodeStatus.Waiting, TimecodeStatus.Ended })
            Assert.Equal((0, null), (generator.Step(At(20, status), 1, 2).Messages.Count, generator.Step(At(20, status), 1, 2).Next));
        Assert.NotEmpty(generator.Step(At(20, TimecodeStatus.Freewheel), 1, 100_000_000).Messages);

        var reader = new MidiTimecode();
        foreach (var (at, bytes) in Generate(new(), TimecodeRate.Fps25, 100, 1.5, p => p >= 112.5 ? p - 112.5 + 9000 : p)) reader.Hear(bytes, at);
        Assert.InRange(reader.Anchor(Start + Second * 3 / 2)!.FramesAt(Start + Second * 3 / 2), 9024.95, 9025.05);
    }

    [Theory]
    [InlineData("auto")]
    [InlineData("midi:-12345")]
    [InlineData("ltc:2:USB:1:2")]
    [InlineData("link:ABC-123")]
    public void Keeps_a_source_in_the_macs_words(string stored) => Assert.Equal(stored, TimecodeSource.Stored(stored)!.ToStored());

    [Theory]
    [InlineData(null)]
    [InlineData("off")]
    [InlineData("link:")]
    [InlineData("ltc:x:y")]
    public void Anything_else_is_off(string? stored) => Assert.Null(TimecodeSource.Stored(stored));
}

public sealed partial class WindowTests
{
    [AvaloniaFact]
    public async Task Follows_and_shares_timecode_with_a_linked_mac()
    {
        using var mac = new TestComputer(network, "FOH Mac");
        Sharing.Start();
        await SharingPeerTests.Until(() => Sharing.Nearby.Count == 1, "found");
        var asking = Sharing.Link(mac.Id, "connect");
        await Until(() => mac.Link.Requests.Count == 1);
        mac.Link.Approve(mac.Link.Requests[0].RequestId);
        Assert.Null(await asking);

        long Clock() => gear.Network.Clock();
        TimecodeAnchor? playing = new(true, TimecodeRate.Fps30, 108_000, Clock());
        var source = new LinkTimecodeSource(_ => playing, Clock, IPAddress.Loopback);
        mac.Link.TimecodeAsked = source.Open;
        mac.Link.ShareTimecode(true);

        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateTimecode());
        OpenSidebar();
        Choose("Source", "FOH Mac (Relay link)");
        var config = Session.SelectedTile!.Modules[0].Config("timecodeConfig");
        Assert.Equal((mac.Id, "FOH Mac"), (config.Str("linkSourceDeviceID"), config.Str("linkSourceName")));
        await Until(() => Shows("30 fps"));
        gear.Now += TimeSpan.FromSeconds(1);
        await Until(() => ShowsPart("01:00:01:0"));
        Snapshot("timecode-followed");

        // The same timecode, sent on as MIDI.
        window.OpenSettings("MIDI, OSC & Timecode");
        Choose("Send MIDI timecode", "FOH Mac (Relay link)");
        Assert.True(Shows("Choose a MIDI output to send timecode"));
        Choose("MIDI output", "Test Desk");
        await Until(() => Shows("Sending MTC at 30 fps"));
        playing = new(false, TimecodeRate.Fps30, 108_300, Clock());
        await Until(() => Shows("Stopped (sent the stop position)"));
        await Until(() => output.Sent.Contains("midi F07F7F010161000A00F7"));
        Snapshot("timecode-out");
        source.Dispose();
        await Until(() => Shows("FOH Mac stopped sharing"));
        Choose("Send MIDI timecode", "Off");
        Assert.Null(settings.TimecodeSent);

        // The other way: what this computer hears, for the Mac.
        Click(WithText("Done"));
        window.OpenSettings("Linked Computers");
        Snapshot("timecode-share");
        Assert.True(ShowsPart("Linked computers can follow this computer's MIDI or LTC timecode"));
        Choose("Timecode", "Test Keys");
        Assert.True(ShowsPart("Sharing with linked computers."));
        Snapshot("timecode-share");
        await Until(() => mac.Link.TimecodeSources.Count == 1);
        using (var follower = await mac.Link.FollowTimecode(Sharing.DeviceId, Clock))
        {
            Roll("Test Keys", TimecodeValueAt(1, 0, 0, 0), 1, 1);
            await Until(() => follower!.Read().Text?.StartsWith("01:00:01:0", StringComparison.Ordinal) == true);
            Choose("Timecode", "Off");
            await Until(() => follower!.Read().Status == TimecodeStatus.Ended);
        }
        await Until(() => mac.Link.TimecodeSources.Count == 0);
    }
}
