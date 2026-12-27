using System.Net;
using System.Net.Sockets;
using System.Text;
using Avalonia.Headless.XUnit;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Xunit;

namespace Relay.Tests;

/// <summary>Sharing a DiGiCo console with an iPad, against a pretend console and iPad.</summary>
public sealed class DigicoRelayTests
{
    private const string Desk = "10.0.0.70:9000", Ipad = "10.0.0.71:8001";
    private static readonly Endpoint Console = new("10.0.0.70", 9000);
    private static readonly IpadShare Share = new(true, "10.0.0.71");

    private readonly FakeGear gear = new();
    private readonly DigicoLines lines;

    public DigicoRelayTests() => lines = new(gear.Network);

    private static byte[] Osc(string address, params object?[] values) => new OscMessage(address, values).ToBytes();

    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 1000 && !done(); i++) await Task.Delay(5, TestContext.Current.CancellationToken);
        Assert.True(done());
    }

    private IReadOnlyList<string> Sent(string to) => [.. gear.Packets.Where(p => p.To == to).SelectMany(p => OscMessage.Parse(p.Data)).Select(m => $"{m.Address} {string.Join(' ', m.Arguments)}".Trim())];

    private async Task<DigicoRelay> Start(IpadShare? share = null)
    {
        var relay = new DigicoRelay(Console, 8000, share ?? Share, lines, gear.Network);
        await Until(() => relay.Status.Phase == RelayPhase.Running);
        await Until(() => gear.Deliver(9001, "10.0.0.99:5000", [1]) && gear.Deliver(8000, "10.0.0.99:9000", [1]));
        return relay;
    }

    [Fact]
    public async Task Passes_everything_through_unchanged_between_the_two()
    {
        using var relay = await Start();
        byte[] odd = [0x2F, 0x61, 0, 0, 0xFF, 0xFE, 1];
        gear.Deliver(9001, "10.0.0.71:51000", odd);
        gear.Deliver(8000, Desk, [.. odd, 2]);
        await Until(() => gear.Packets.Count == 2);
        Assert.Equal(odd, gear.Packets.Single(p => p.To == Desk).Data);
        Assert.Equal([.. odd, 2], gear.Packets.Single(p => p.To == Ipad).Data);
        // The stranger's message went nowhere.
        var status = relay.Status;
        Assert.Equal((1, 1, "10.0.0.99"), (status.FromConsole, status.FromIpad, status.Other));
        relay.Dispose();
        await Until(() => relay.Status.Phase == RelayPhase.Stopped && !gear.Deliver(9001, Ipad, odd) && !gear.Deliver(8000, Desk, odd));
    }

    [AvaloniaFact]
    public async Task Relays_own_meters_stay_out_of_the_ipads_way()
    {
        using var relay = await Start();
        using var meters = ConsoleMeterSource.Open(Console, "DiGiCo", 8000, gear.Network, lines);
        meters.Want(this, [1, 2], false);
        await Until(() => Sent(Desk).Count(s => s.StartsWith("/Meters/request/")) >= 2);
        // Relay never clears the table: the iPad's meters are in it.
        Assert.DoesNotContain("/Meters/clear", Sent(Desk));
        Assert.Equal(2, relay.Status.Meters);

        gear.Deliver(8000, Desk, Osc("/Meters/values", 0, 20, 32, 6, 33, 12));
        await Until(() => meters.Frame is { } f && f.Levels is [-6, -12]);
        await Until(() => Sent(Ipad).Contains("/Meters/values 0 20"));
        // Nothing for the iPad in this one, so it gets nothing.
        gear.Deliver(8000, Desk, Osc("/Meters/values", 32, 7));
        gear.Deliver(8000, Desk, Osc("/Meters/values", 1, 1.5f));
        await Until(() => Sent(Ipad).Count == 2);
        Assert.Equal("/Meters/values 1 1.5", Sent(Ipad)[1]);

        // The iPad clears the table a few times in a row, so Relay asks for its own again, once.
        gear.Packets.Clear();
        for (int i = 0; i < 3; i++) gear.Deliver(9001, "10.0.0.71:51000", Osc("/Meters/clear"));
        await Until(() => Sent(Desk).Count(s => s.StartsWith("/Meters/request/")) == 2);
        await Task.Delay(50, TestContext.Current.CancellationToken);
        Assert.Equal(["/Meters/clear", "/Meters/clear", "/Meters/clear"], Sent(Desk).Take(3));
        Assert.Equal(2, Sent(Desk).Count(s => s.StartsWith("/Meters/request/")));

        // Where both want the same place, the iPad gets it, also when Relay asks again.
        gear.Deliver(9001, "10.0.0.71:51000", Osc("/Meters/request/32", "/Aux/1/meter"));
        await Until(() => relay.Status is { Meters: 1, MetersGivenUp: 1 });
        gear.Now += TimeSpan.FromSeconds(6);
        await Until(() => Sent(Desk).Count(s => s.StartsWith("/Meters/request/33")) == 2);
        Assert.Single(Sent(Desk), s => s == "/Meters/request/32 /Aux/1/meter");
        Assert.Single(Sent(Desk), s => s.StartsWith("/Meters/request/32 /Input"));
        gear.Deliver(8000, Desk, Osc("/Meters/values", 32, 30, 33, 9));
        await Until(() => Sent(Ipad).Contains("/Meters/values 32 30"));
        await Until(() => meters.Frame!.Levels is [-7, -9]);
    }

    [AvaloniaFact]
    public async Task Meters_and_the_ipad_can_come_and_go_on_one_port()
    {
        var meters = ConsoleMeterSource.Open(Console, "DiGiCo", 8000, gear.Network, lines);
        meters.Want(this, [1], false);
        await Until(() => Sent(Desk).Any(s => s.StartsWith("/Meters/request/32")));
        using (await Start())
        {
            meters.Dispose();
            gear.Deliver(8000, Desk, Osc("/a"));
            await Until(() => Sent(Ipad).Contains("/a"));
        }
        await Until(() => !gear.Deliver(8000, Desk, [1]));
    }

    [Fact]
    public async Task Tells_only_the_ipad_that_this_pc_is_the_console()
    {
        using var relay = await Start();
        gear.Deliver(2029, "10.0.0.72:2029", [10, 0, 0, 70]);
        gear.Deliver(2029, "10.0.0.70:2029", [1, 2, 3, 4, 5]);
        await Until(() => gear.Deliver(2029, "10.0.0.70:2029", [9, 10, 0, 0, 70, 7, 10, 0, 0, 70]) && relay.Status.Announcements > 0);
        Assert.All(gear.Packets, sent =>
        {
            Assert.Equal("10.0.0.71:2029", sent.To);
            Assert.Equal([9, 10, 0, 0, 2, 7, 10, 0, 0, 2], sent.Data);
        });
    }

    [Fact]
    public async Task Says_when_a_port_is_taken_and_tries_again()
    {
        gear.TakenPorts.UnionWith([9001, 2029]);
        using var relay = new DigicoRelay(Console, 8000, Share, lines, gear.Network);
        await Until(() => relay.Status.Phase == RelayPhase.Failed);
        Assert.Equal("Port 9001 is already in use on this PC.", relay.Status.Failure);
        gear.TakenPorts.Remove(9001);
        await Until(() => relay.Status.AnnouncementProblem is not null);
        Assert.Equal(RelayPhase.Running, relay.Status.Phase);
    }

    [Fact]
    public void Checks_what_was_typed()
    {
        Assert.Null(Share.Problem(8000));
        Assert.Equal("Enter the iPad's IP address.", new IpadShare().Problem(8000));
        Assert.Contains("isn't an IPv4 address", (Share with { Host = "ipad.local" }).Problem(8000));
        Assert.Contains("isn't an IPv4 address", (Share with { Host = "10.1" }).Problem(8000));
        Assert.Contains("between 1 and 65535", (Share with { IpadPort = 0 }).Problem(8000));
        Assert.Contains("already the console's Receive Port", (Share with { ListenPort = 8000 }).Problem(8000));
        Assert.Contains("announcement port", (Share with { ListenPort = 2029 }).Problem(8000));
        Assert.Equal(Share with { Announces = false }, IpadShare.From((Share with { Announces = false }).ToJson()));
        Assert.Null(DigicoRelay.QuitWarning([]));
        Assert.StartsWith("Quit Relay while sharing A, B, and C with", DigicoRelay.QuitWarning(["A", "B", "C"])!.Value.Title);
    }

    /// <summary>The same with real sockets, all on this computer.</summary>
    [Fact]
    public async Task Works_over_the_loopback()
    {
        using var desk = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        using var pad = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0));
        static int Port(UdpClient c) => ((IPEndPoint)c.Client.LocalEndPoint!).Port;
        static int Free() { using var c = new UdpClient(new IPEndPoint(IPAddress.Loopback, 0)); return Port(c); }
        int reply = Free(), listen = Free();
        var network = new GearNetwork();
        using var relay = new DigicoRelay(new("127.0.0.1", Port(desk)), reply, new(true, "127.0.0.1", listen, Port(pad), false), new(network), network);
        await Until(() => relay.Status.Phase == RelayPhase.Running);
        var stop = TestContext.Current.CancellationToken;
        await pad.SendAsync(Encoding.ASCII.GetBytes("from the iPad"), new IPEndPoint(IPAddress.Loopback, listen), stop);
        Assert.Equal("from the iPad", Encoding.ASCII.GetString((await desk.ReceiveAsync(stop).AsTask().WaitAsync(TimeSpan.FromSeconds(5), stop)).Buffer));
        await desk.SendAsync(Encoding.ASCII.GetBytes("from the console"), new IPEndPoint(IPAddress.Loopback, reply), stop);
        Assert.Equal("from the console", Encoding.ASCII.GetString((await pad.ReceiveAsync(stop).AsTask().WaitAsync(TimeSpan.FromSeconds(5), stop)).Buffer));
        Assert.Equal(IPAddress.Loopback, network.OwnAddress(IPAddress.Loopback));
    }
}
