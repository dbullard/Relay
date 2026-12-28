using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using Avalonia.Controls;
using Avalonia.Headless.XUnit;
using Relay.Core;
using Relay.Core.Midi;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>What a test says is on the network.</summary>
internal sealed class FakeServices : IServiceBrowser
{
    public IReadOnlyList<FoundService> Found { get; private set; } = [];
    public event Action? Changed;

    public void Show(params FakeMidiSession[] sessions) => ShowAt([.. sessions.Select(s => (s.Name, s.Address))]);

    public void ShowAt(params (string Name, IPEndPoint Address)[] sessions)
    {
        Found = [.. sessions.Select(s => new FoundService(NetworkMidi.Service, s.Name, s.Address, new Dictionary<string, string>()))];
        Changed?.Invoke();
    }

    public void Dispose() { }
}

/// <summary>Another computer's network MIDI session, on this computer's own loopback. Built from Apple's description, not from the app's code.</summary>
internal sealed class FakeMidiSession : IDisposable
{
    private const uint Id = 0x5151_0001;
    private readonly Socket control, data;
    private readonly CancellationTokenSource stopping = new();
    private EndPoint? caller, callerControl;
    private uint token;
    private ushort sequence = 65534;

    public string Name { get; }
    public bool Refuses { get; set; }
    public bool IsSilent { get; set; }
    public IPEndPoint Address => (IPEndPoint)control.LocalEndPoint!;
    public ConcurrentQueue<string> Heard { get; } = [];
    public ConcurrentQueue<byte[]> Midi { get; } = [];
    public string? CallerName { get; private set; }

    public FakeMidiSession(string name)
    {
        Name = name;
        while (true)
        {
            (control, data) = (Open(), Open());
            try
            {
                control.Bind(new IPEndPoint(IPAddress.Loopback, 0));
                data.Bind(new IPEndPoint(IPAddress.Loopback, Address.Port + 1));
                break;
            }
            catch (Exception e) when (e is SocketException or ArgumentOutOfRangeException)
            {
                control.Dispose();
                data.Dispose();
            }
        }
        _ = Listen(control, "control");
        _ = Listen(data, "data");
    }

    private static Socket Open() => new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp);

    private async Task Listen(Socket socket, string port)
    {
        var buffer = new byte[65536];
        try
        {
            while (true)
            {
                var got = await socket.ReceiveFromAsync(buffer, SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), stopping.Token);
                if (IsSilent) continue;
                byte[] packet = buffer[..got.ReceivedBytes];
                if (packet[0] != 0xFF)
                {
                    Midi.Enqueue(packet);
                    continue;
                }
                string command = Encoding.ASCII.GetString(packet, 2, 2);
                Heard.Enqueue($"{port} {command}{(command == "CK" ? packet[8] : "")}");
                if (command == "IN")
                {
                    token = BinaryPrimitives.ReadUInt32BigEndian(packet.AsSpan(8));
                    CallerName = Encoding.UTF8.GetString(packet[16..^1]);
                    if (port == "data") caller = got.RemoteEndPoint;
                    else callerControl = got.RemoteEndPoint;
                    socket.SendTo([0xFF, 0xFF, .. Encoding.ASCII.GetBytes(Refuses ? "NO" : "OK"), 0, 0, 0, 2, .. packet[8..12], .. Number(Id), .. Refuses ? [] : Encoding.UTF8.GetBytes(Name + "\0")], got.RemoteEndPoint);
                }
                if (command == "CK" && packet[8] == 0) socket.SendTo([0xFF, 0xFF, (byte)'C', (byte)'K', .. Number(Id), 1, 0, 0, 0, .. packet[12..20], .. new byte[16]], got.RemoteEndPoint);
            }
        }
        catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { }
    }

    private static byte[] Number(uint value)
    {
        var bytes = new byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(bytes, value);
        return bytes;
    }

    /// <param name="section">The MIDI part as it goes in the packet, its length first.</param>
    public void Send(params byte[] section)
    {
        sequence++;
        data.SendTo([0x80, 0x61, (byte)(sequence >> 8), (byte)sequence, 0, 0, 0, 1, .. Number(Id), .. section], caller!);
    }

    public void End() => control.SendTo([0xFF, 0xFF, (byte)'B', (byte)'Y', 0, 0, 0, 2, .. Number(token), .. Number(Id)], callerControl!);

    public void Dispose()
    {
        stopping.Cancel();
        control.Dispose();
        data.Dispose();
    }
}

/// <summary>Another computer that connects to this one, on loopback. Built from Apple's description, not from the app's code.</summary>
internal sealed class FakeMidiCaller : IDisposable
{
    private readonly Socket control = Open(), data = Open();
    private readonly IPEndPoint controlTo, dataTo;
    private readonly byte[] token = [1, 2, 3, 4], id = [0x61, 0, 0, 7];

    public FakeMidiCaller(int port)
    {
        (controlTo, dataTo) = (new(IPAddress.Loopback, port), new(IPAddress.Loopback, port + 1));
        control.Bind(new IPEndPoint(IPAddress.Loopback, 0));
        data.Bind(new IPEndPoint(IPAddress.Loopback, 0));
    }

    private static Socket Open() => new(AddressFamily.InterNetwork, SocketType.Dgram, ProtocolType.Udp) { ReceiveTimeout = 10_000 };

    private static byte[] Next(Socket from)
    {
        var buffer = new byte[2000];
        return buffer[..from.Receive(buffer)];
    }

    /// <summary>The answer to an invitation: "OK" and the name it gave, or "NO".</summary>
    public string Invite(bool onData, string name = "Pro Tools Mac")
    {
        var (socket, to) = onData ? (data, dataTo) : (control, controlTo);
        socket.SendTo([0xFF, 0xFF, (byte)'I', (byte)'N', 0, 0, 0, 2, .. token, .. id, .. Encoding.UTF8.GetBytes(name), 0], to);
        byte[] answer = Next(socket);
        Assert.Equal(token, answer[8..12]);
        return Encoding.ASCII.GetString(answer, 2, 2) + (answer.Length > 16 ? " " + Encoding.UTF8.GetString(answer[16..^1]) : "");
    }

    public byte[] Clock(byte[] now)
    {
        data.SendTo([0xFF, 0xFF, (byte)'C', (byte)'K', .. id, 0, 0, 0, 0, .. now, .. new byte[16]], dataTo);
        return Next(data);
    }

    public void Send(ushort sequence, params byte[] section) => data.SendTo([0x80, 0x61, (byte)(sequence >> 8), (byte)sequence, 0, 0, 0, 1, .. id, .. section], dataTo);
    public byte[] NextMidi() => Next(data);
    public string NextCommand() => Encoding.ASCII.GetString(Next(control), 2, 2);
    public void End() => control.SendTo([0xFF, 0xFF, (byte)'B', (byte)'Y', 0, 0, 0, 2, .. token, .. id], controlTo);

    public void Dispose()
    {
        control.Dispose();
        data.Dispose();
    }
}

public sealed class NetworkMidiTests : IDisposable
{
    private static readonly NetworkMidi.Pace Fast = new(TimeSpan.FromMilliseconds(150), 2, TimeSpan.FromMilliseconds(100), TimeSpan.FromMilliseconds(50), TimeSpan.FromMilliseconds(100), TimeSpan.FromMilliseconds(600));

    private readonly FakeServices services = new();
    private readonly FakeMidiSession mac = new("Pro Tools Mac");
    private readonly NetworkMidi midi;
    private readonly ConcurrentQueue<string> received = [];

    public NetworkMidiTests()
    {
        midi = new("Stage PC", () => services, Fast);
        midi.Received += (message, _) => received.Enqueue(Convert.ToHexString(message));
    }

    public void Dispose()
    {
        midi.Dispose();
        mac.Dispose();
    }

    private NetworkMidiPeer Peer => midi.Peers.Single(p => p.Name == mac.Name);

    private static async Task Until(Func<bool> done)
    {
        for (var waited = Stopwatch.StartNew(); !done() && waited.Elapsed < TimeSpan.FromSeconds(10);) await Task.Delay(10, TestContext.Current.CancellationToken);
        Assert.True(done());
    }

    private async Task Connect()
    {
        services.Show(mac);
        midi.Connect(mac.Name);
        await Until(() => Peer.IsConnected);
    }

    [Fact]
    public async Task Joins_on_both_ports_then_keeps_the_time()
    {
        Assert.False(midi.Send([0x90, 60, 100]));
        await Connect();
        Assert.Equal(["control IN", "data IN"], mac.Heard.Take(2));
        Assert.Equal("Stage PC", mac.CallerName);
        await Until(() => mac.Heard.Count(h => h == "data CK2") > 2);
        midi.Disconnect(mac.Name);
        await Until(() => mac.Heard.Contains("control BY"));
        Assert.False(midi.Send([0x90, 60, 100]));
    }

    [Fact]
    public async Task Sends_short_and_long_messages()
    {
        await Connect();
        Assert.True(midi.Send([0x90, 60, 100]));
        await Until(() => mac.Midi.Count == 1);
        mac.Midi.TryDequeue(out var note);
        Assert.Equal((0x80, 0x61), (note![0], note[1]));
        Assert.Equal([3, 0x90, 60, 100], note[12..]);

        byte[] inside = [.. Enumerable.Range(0, 2500).Select(i => (byte)(i % 128))];
        midi.Send([0xF0, .. inside, 0xF7]);
        await Until(() => mac.Midi.Count == 3);
        var parts = mac.Midi.ToArray();
        // Bit 7 says the length has twelve bits.
        Assert.All(parts, p => Assert.Equal(p.Length - 14, (p[12] & 0x7F) << 8 | p[13]));
        Assert.Equal([(0xF0, 0xF0), (0xF7, 0xF0), (0xF7, 0xF7)], parts.Select(p => ((int)p[14], (int)p[^1])));
        Assert.Equal(inside, parts.SelectMany(p => p[15..^1]));
        Assert.Equal([1, 1], parts.Zip(parts.Skip(1), (a, b) => (ushort)((b[2] << 8 | b[3]) - (a[2] << 8 | a[3]))).Select(d => (int)d));

        // What it writes, it can read.
        var reader = new RtpMidi.Reader();
        Assert.Equal([0xF0, .. inside, 0xF7], parts.SelectMany(p => reader.Read(p)).Single());
    }

    [Fact]
    public async Task Reads_every_form_a_message_can_take()
    {
        await Connect();
        // A timecode quarter frame, with a journal behind it that isn't read.
        mac.Send(0x42, 0xF1, 0x23, 0xAA, 0xBB, 0xCC);
        // Three notes: a time before the second and third, which leave out the status.
        mac.Send(0x0A, 0x90, 60, 100, 0x00, 61, 101, 0x81, 0x10, 62, 102);
        // With a time before the first as well.
        mac.Send(0x23, 0x05, 0xC1, 7);
        // SysEx in three parts, with a clock inside it.
        mac.Send(0x04, 0xF0, 1, 2, 0xF0);
        mac.Send(0x05, 0xF7, 3, 0xF8, 4, 0xF0);
        mac.Send(0x03, 0xF7, 5, 0xF7);
        // One that's called off, and nothing at all.
        mac.Send(0x03, 0xF0, 1, 0xF0);
        mac.Send(0x02, 0xF7, 0xF4);
        mac.Send(0x00);
        mac.Send(0x80, 0x03, 0xB0, 7, 127);
        await Until(() => received.Contains("B0077F"));
        Assert.Equal(["F123", "903C64", "903D65", "903E66", "C107", "F8", "F00102030405F7", "B0077F"], received);
        // It hears how far its packets got.
        await Until(() => mac.Heard.Contains("control RS"));
    }

    [Fact]
    public void Leaves_out_what_is_broken_repeated_or_late()
    {
        var reader = new RtpMidi.Reader();
        byte[] Packet(ushort number, params byte[] section) => [0x80, 0x61, (byte)(number >> 8), (byte)number, 0, 0, 0, 0, 0, 0, 0, 1, .. section];
        Assert.Single(reader.Read(Packet(10, 3, 0x90, 1, 1)));
        Assert.Empty(reader.Read(Packet(10, 3, 0x90, 1, 1)));
        Assert.Empty(reader.Read(Packet(9, 3, 0x90, 1, 1)));
        Assert.Empty(reader.Read(Packet(11, 9, 0x90, 1, 1)));
        Assert.Empty(reader.Read(Packet(12, 2, 0x90, 1)));
        Assert.Empty(reader.Read(Packet(13, 2, 5, 1)));
        Assert.Empty(reader.Read(Packet(14, 3, 0xF0, 1, 0xF0)));
        // The part between was lost.
        Assert.Empty(reader.Read(Packet(16, 3, 0xF7, 3, 0xF7)));
        Assert.Empty(reader.Read([0x80, 0x61]));
        Assert.Empty(reader.Read(Packet(17, 0x8F)));
    }

    [Fact]
    public async Task Connects_again_after_the_other_computer_leaves_or_goes_quiet()
    {
        await Connect();
        mac.Heard.Clear();
        mac.End();
        await Until(() => mac.Heard.Contains("control IN"));
        await Until(() => Peer.IsConnected);
        mac.IsSilent = true;
        await Until(() => !Peer.IsConnected);
        await Until(() => Peer.Problem == "It doesn’t answer");
        services.Show();
        await Until(() => midi.Peers.Single().Problem == "Not found on the network");
        mac.IsSilent = false;
        services.Show(mac);
        await Until(() => Peer.IsConnected && Peer.Problem is null);
    }

    [Fact]
    public async Task Says_when_it_is_turned_down()
    {
        mac.Refuses = true;
        services.Show(mac);
        midi.Connect(mac.Name);
        await Until(() => Peer.Problem?.Contains("Anyone", StringComparison.Ordinal) == true);
        Assert.False(Peer.IsConnected);
        Assert.DoesNotContain("data IN", mac.Heard);
    }

    /// <summary>What was told to the network: a name and a port, or that it's gone.</summary>
    private readonly ConcurrentQueue<(string Name, int Port)> told = [];

    private sealed class Goodbye(Action say) : IDisposable { public void Dispose() => say(); }

    private NetworkMidi Open(string name, IServiceBrowser? browser = null)
    {
        var open = new NetworkMidi(name, () => browser ?? new FakeServices(), Fast, (called, port) =>
        {
            told.Enqueue((called, port));
            return new Goodbye(() => told.Enqueue((called, 0)));
        }, IPAddress.Loopback);
        open.Open(true);
        Assert.Null(open.OpenProblem);
        return open;
    }

    [Fact]
    public async Task Another_computer_connects_to_this_one()
    {
        using var open = Open("Stage PC");
        open.Received += (message, _) => received.Enqueue(Convert.ToHexString(message));
        Assert.True(told.TryPeek(out var here));
        using var caller = new FakeMidiCaller(here.Port);
        // MIDI's port is only for those that asked on the first.
        Assert.Equal("NO", caller.Invite(onData: true));
        Assert.Equal("OK Stage PC", caller.Invite(onData: false));
        Assert.False(open.Send([0x90, 60, 100]));
        Assert.Equal("OK Stage PC", caller.Invite(onData: true));
        // An answer can get lost, and then it asks again.
        Assert.Equal("OK Stage PC", caller.Invite(onData: true));
        Assert.Equal([new NetworkMidiPeer("Pro Tools Mac", false, true, null, true)], open.Peers);

        byte[] now = [0, 0, 0, 0, 0, 1, 2, 3], clock = caller.Clock(now);
        Assert.Equal(((byte)1, (36, "CK")), (clock[8], (clock.Length, Encoding.ASCII.GetString(clock, 2, 2))));
        Assert.Equal(now, clock[12..20]);

        caller.Send(65535, 0x03, 0x90, 60, 100);
        caller.Send(65535, 0x03, 0x90, 60, 100);
        caller.Send(0, 0x03, 0x80, 60, 0);
        await Until(() => received.Count == 2);
        Assert.Equal(["903C64", "803C00"], received);
        Assert.Equal("RS", caller.NextCommand());
        Assert.True(open.Send([0xB0, 7, 127]));
        Assert.Equal([3, 0xB0, 7, 127], caller.NextMidi()[12..]);

        caller.End();
        await Until(() => open.Peers.Count == 0);
        Assert.False(open.Send([0x90, 60, 100]));

        // One that goes quiet is let go of, and so is everyone when it's turned off.
        caller.Invite(onData: false);
        caller.Invite(onData: true);
        await Until(() => open.Peers.Count == 0);
        Assert.Equal("BY", caller.NextCommand());
        caller.Invite(onData: false);
        caller.Invite(onData: true);
        open.Open(false);
        Assert.Equal("BY", caller.NextCommand());
        Assert.Equal((false, 0), (open.IsOpen, told.Last().Port));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task Two_that_connect_to_each_other_hear_everything_once(bool atOnce)
    {
        FakeServices forBooth = new(), forStage = new();
        using NetworkMidi booth = Open("Booth PC", forBooth), stage = Open("Stage PC", forStage);
        ConcurrentQueue<string> heardInBooth = [], heardOnStage = [];
        booth.Received += (message, _) => heardInBooth.Enqueue(Convert.ToHexString(message));
        stage.Received += (message, _) => heardOnStage.Enqueue(Convert.ToHexString(message));
        int Port(string name) => told.First(t => t.Name == name).Port;
        forBooth.ShowAt(("Stage PC", new(IPAddress.Loopback, Port("Stage PC"))), ("Booth PC", new(IPAddress.Loopback, Port("Booth PC"))));
        forStage.ShowAt(("Booth PC", new(IPAddress.Loopback, Port("Booth PC"))));
        bool Has(NetworkMidi midi, string other) => midi.Peers.Any(p => p.Name == other && p is { IsWanted: true, IsConnected: true });
        booth.Connect("Stage PC");
        if (!atOnce)
        {
            await Until(() => Has(booth, "Stage PC") && stage.Peers.Any(p => p is { Name: "Booth PC", IsGuest: true }));
            // It isn't in its own list.
            using (booth.Watch()) Assert.Single(booth.Peers);
        }
        stage.Connect("Booth PC");
        // Whoever was first, one connection stays, and both show it as connected.
        for (int calm = 0; calm < 40;)
        {
            await Task.Delay(20, TestContext.Current.CancellationToken);
            calm = Has(booth, "Stage PC") && Has(stage, "Booth PC") ? calm + 1 : 0;
        }
        Assert.Equal((1, 1), (booth.Peers.Count, stage.Peers.Count));
        Assert.True(booth.Send([0x90, 1, 1]) && stage.Send([0x90, 2, 2]));
        await Until(() => !heardInBooth.IsEmpty && !heardOnStage.IsEmpty);
        await Task.Delay(100, TestContext.Current.CancellationToken);
        Assert.Equal(["900202", "900101"], heardInBooth.Concat(heardOnStage));
        stage.Disconnect("Booth PC");
        booth.Disconnect("Stage PC");
        await Until(() => !booth.Send([0x90, 1, 1]) && !stage.Send([0x90, 2, 2]));
    }

    [Fact]
    public void Announces_a_session_that_a_search_finds()
    {
        using var announcer = new ServiceAnnouncer(NetworkMidi.Service, "Stage. PC", 5004, false);
        using var browser = new ServiceBrowser([NetworkMidi.Service], false);
        var mac = new IPEndPoint(IPAddress.Parse("10.0.0.5"), 5353);
        byte[] question = Bonjour.Questions([("_apple-midi._udp.local", 12)]);
        var (answer, toAll) = Assert.Single(announcer.Answer(question, mac, false));
        Assert.True(toAll);
        Assert.Empty(browser.Take(answer, IPAddress.Parse("10.0.0.6"), DateTime.UtcNow));
        var found = Assert.Single(browser.Found);
        Assert.Equal(("_apple-midi._udp", "Stage. PC", "10.0.0.6:5004"), (found.Type, found.Name, found.Address.ToString()));
        Assert.False(Assert.Single(announcer.Answer(question, new(mac.Address, 61000), false)).ToAll);
        Assert.Empty(announcer.Answer(Bonjour.Questions([("_http._tcp.local", 12)]), mac, false));
        // It hears itself, and that isn't another computer with its name.
        Assert.Empty(announcer.Answer(answer, mac, true));
        Assert.Equal("Stage. PC", announcer.Instance);
        Assert.Single(announcer.Answer(answer, mac, false));
        Assert.Equal("Stage. PC (2)", announcer.Instance);
    }

    [Fact]
    public void Searches_only_while_it_has_to()
    {
        int searches = 0;
        using var idle = new NetworkMidi("PC", () => { searches++; return services; }, Fast);
        idle.TurnOn();
        Assert.Equal(0, searches);
        using (idle.Watch()) Assert.Equal(1, searches);
        services.Show(mac);
        Assert.Empty(idle.Peers);
    }
}

public sealed partial class WindowTests
{
    private readonly FakeServices networkMidi = new();
    private int midiPort;

    /// <summary>Network MIDI that only this computer can reach, and that tells no one about itself.</summary>
    private Relay.Core.Midi.NetworkMidi LocalNetworkMidi() => new("Booth PC", () => networkMidi, NetworkMidi.Pace.Usual, (_, port) =>
    {
        midiPort = port;
        return new MemoryStream();
    }, IPAddress.Loopback);

    [AvaloniaFact]
    public async Task Daw_transport_connects_over_network_midi()
    {
        using var mac = new FakeMidiSession("Pro Tools Mac");
        window.New(1920, 1080);
        Session.AddTile(module: Module(ModuleModel.CreateDawTransport(), "dawTransportConfig"));
        OpenSidebar();
        ScrolledTo(WithText("Turn on network MIDI"));
        await Until(() => Shows("No network MIDI sessions found on other computers."));
        Snapshot("network-midi-off");
        Click(WithText("Turn on network MIDI"));
        networkMidi.Show(mac);
        await Until(() => Shows("DAW computer"));
        Choose("DAW computer", mac.Name);
        Click(ScrolledTo(WithText("Connect")));
        await Until(() => Shows("Connected"));
        ScrolledTo(Find<ComboBox>("Counter source"));
        Snapshot("network-midi-connected");
        Click(ScrolledTo(WithText("Use network MIDI for this tile")));
        Settle();
        var settings = Relay.Core.Daw.DawTransportSettings.From(Session.SelectedTile!.Modules[0]);
        Assert.Equal((NetworkMidiPorts.Port.Id, NetworkMidiPorts.Port.Id), (settings.Input!.Value, settings.Output!.Value));
        Assert.Equal(["Pro Tools Mac"], this.settings.NetworkMidiComputers);

        // Pro Tools asks whether anyone's there, and the answer goes back the same way.
        mac.Send(0x03, 0x90, 0x00, 0x00);
        await Until(() => output.Sent.Contains("midi 90007F"));
        Assert.True(window.Modules.NetworkMidi.Send([0x90, 0, 0x7F], NetworkMidiPorts.Port.Id));
        await Until(() => mac.Midi.Any(p => p[12..].SequenceEqual(new byte[] { 3, 0x90, 0, 0x7F })));
        // It can also be the other computer that connects.
        Assert.False(this.settings.NetworkMidiIsOpen);
        Click(ScrolledTo(Named("Let others connect")));
        await Until(() => ShowsPart("Any computer on this network can connect to “Booth PC”"));
        Assert.True(this.settings.NetworkMidiIsOpen);
        using var caller = new FakeMidiCaller(midiPort);
        Assert.Equal("OK Booth PC", caller.Invite(onData: false, "Ableton Mac"));
        Assert.Equal("OK Booth PC", caller.Invite(onData: true, "Ableton Mac"));
        await Until(() => Shows("Connected to this PC"));
        ScrolledTo(Find<ComboBox>("Counter source"));
        Snapshot("network-midi-open");
        // As when the app closes.
        window.Modules.NetworkMidi.Dispose();
        Assert.Equal("BY", caller.NextCommand());
        await Until(() => mac.Heard.Contains("control BY"));
    }
}
