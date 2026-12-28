using System.Collections.Concurrent;
using System.Globalization;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;

namespace Relay.Tests;

/// <summary>Pretend gear on a pretend network. An address nobody added refuses to connect, as a real one would.</summary>
public sealed class FakeGear : HttpMessageHandler
{
    /// <summary>Answers by address and path, such as "10.0.0.5:8080/api/v1/composition". A number is an error status, and a task holds the answer back.</summary>
    public ConcurrentDictionary<string, object> Web { get; } = [];

    /// <summary>Answers to the lines ProPresenter takes over TCP, by address and path.</summary>
    public ConcurrentDictionary<string, string> Lines { get; } = [];
    public ConcurrentQueue<(string Method, string Url, string? Password)> Asked { get; } = [];
    public ConcurrentDictionary<string, FakeSocket> Sockets { get; } = [];
    public DateTimeOffset Now { get; set; } = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero);

    /// <summary>Gear on TCP and UDP: what it answers to each thing sent to it.</summary>
    public ConcurrentDictionary<string, Func<byte[], IEnumerable<byte[]>>> Tcp { get; } = [];
    public ConcurrentDictionary<string, Func<byte[], IEnumerable<byte[]>>> Udp { get; } = [];
    public ConcurrentDictionary<string, string> Pinned { get; } = [];

    /// <summary>The ID of the Hue bridge at each address.</summary>
    public ConcurrentDictionary<string, string> Bridges { get; } = [];

    /// <summary>Everything sent over those, as text.</summary>
    public ConcurrentQueue<string> Heard { get; } = [];

    /// <summary>Every message sent over UDP: from which port here, to where.</summary>
    public ConcurrentQueue<(int Port, string To, byte[] Data)> Packets { get; } = [];
    private readonly ConcurrentDictionary<int, Action<byte[], IPEndPoint>> open = [];

    /// <summary>Has a message come in without being asked for. False while nothing listens on that port.</summary>
    public bool Deliver(int port, string from, byte[] data)
    {
        if (!open.TryGetValue(port, out var take)) return false;
        take(data, IPEndPoint.Parse(from));
        return true;
    }

    /// <summary>What a scan finds: the networks this computer is on, what's on offer over Bonjour, and ports other apps have taken.</summary>
    public List<Subnet> Networks { get; } = [];
    public List<FoundService> Services { get; } = [];
    public HashSet<int> TakenPorts { get; } = [];

    public GearNetwork Network { get; }

    public FakeGear() => Network = new(this)
    {
        Now = () => Now,
        Clock = () => (Now - DateTimeOffset.UnixEpoch).Ticks * 100,
        // Real waits, made short.
        Wait = async (_, stop) =>
        {
            try { await Task.Delay(5, stop); }
            catch (OperationCanceledException) { }
        },
        AskHue = async (method, host, path, key, body, bridge, stop) =>
        {
            if (Bridges.GetValueOrDefault(host) is { } id && HueWeb.Refuse(id, bridge) is { } refusal) throw new GearException(refusal, true);
            var (status, answer) = await Network!.AskWeb(method, new($"https://{host}{path}"), TimeSpan.FromSeconds(5), stop, body, h => h.Add("hue-application-key", key));
            return (status, answer, Bridges.GetValueOrDefault(host));
        },
        OpenSocket = (url, _) => Sockets.TryGetValue(url.Authority, out var socket) ? Task.FromResult<IGearSocket>(socket) : throw new GearException("Nothing is listening at that address."),
        OpenUdp = (endpoint, port, _) => Udp.TryGetValue($"{endpoint}", out var answer) ? Task.FromResult<IGearDatagrams>(new FakeDatagrams(this, endpoint, answer, port == 0 ? 50000 : port))
            : Task.FromResult<IGearDatagrams>(new FakeDatagrams(this, endpoint, _ => [], port == 0 ? 50000 : port)),
        OwnAddress = _ => IPAddress.Parse("10.0.0.2"),
        GetPinned = (endpoint, path, _, trusted, _) => Task.FromResult<(JsonNode?, string?)>(!Pinned.TryGetValue($"{endpoint}{path}", out string? answer)
            ? throw new GearException("Nothing is listening at that address.") : trusted is null ? (null, "AA:BB") : (JsonNode.Parse(answer), null)),
        OpenTls = (endpoint, trusted, _) => !Tcp.TryGetValue($"{endpoint}", out var talk) ? throw new GearException("Nothing is listening at that address.")
            : trusted is { Length: > 0 } and not "AABB" ? throw new GearException("Its certificate isn't the one Relay trusted before.") : Task.FromResult<(Stream, string)>((new TalkingStream(talk, Heard), "AABB")),
        OpenTcp = (endpoint, _) => Tcp.TryGetValue($"{endpoint}", out var talk) ? Task.FromResult<Stream>(new TalkingStream(talk, Heard)) : Lines.Keys.Any(k => k.StartsWith($"{endpoint}/", StringComparison.Ordinal))
            ? Task.FromResult<Stream>(new LineStream(path => Lines.GetValueOrDefault($"{endpoint}/{path}")))
            : throw new SocketException((int)SocketError.ConnectionRefused),
        Networks = () => [.. Networks],
        Browse = types => new FakeBrowser([.. Services.Where(s => types.Contains(s.Type))]),
        OpenPort = choice => TakenPorts.Contains(choice.Port) ? throw new GearException("taken") : new FakePort(this, choice.Port == 0 ? 50001 : choice.Port),
    };

    /// <summary>The bodies sent, in the order of the requests that had one.</summary>
    public ConcurrentQueue<(string Url, string Body)> Told { get; } = [];

    private sealed record FakeBrowser(IReadOnlyList<FoundService> Found) : IServiceBrowser
    {
        public event Action? Changed { add { } remove { } }
        public void Dispose() { }
    }

    /// <summary>A message to everyone, or to a group, reaches all the pretend gear that listens on that port.</summary>
    private sealed class FakePort(FakeGear gear, int port) : IOpenPort
    {
        private readonly Channel<(byte[], IPEndPoint)> incoming = gear.Listen(port, (data, from) => (data, from));
        public int LocalPort => port;

        public Task Send(ReadOnlyMemory<byte> data, IPEndPoint to, CancellationToken stop)
        {
            gear.Packets.Enqueue((port, $"{to}", data.ToArray()));
            gear.Heard.Enqueue(Encoding.Latin1.GetString(data.Span));
            bool everyone = to.Address.GetAddressBytes() is [_, _, _, 255] or [>= 224, ..];
            foreach (var (address, answer) in gear.Udp)
            {
                var listener = IPEndPoint.Parse(address);
                if (listener.Port != to.Port || (!everyone && !listener.Address.Equals(to.Address))) continue;
                foreach (byte[] reply in answer(data.ToArray())) incoming.Writer.TryWrite((reply, listener));
            }
            return Task.CompletedTask;
        }

        public async Task<(byte[] Data, IPEndPoint From)> Receive(CancellationToken stop) => await incoming.Reader.ReadAsync(stop);
        public void Dispose() => gear.open.TryRemove(port, out _);
    }

    /// <summary>What comes in on a port from now on, leaving out what <paramref name="read"/> has no answer for.</summary>
    private Channel<T> Listen<T>(int port, Func<byte[], IPEndPoint, T?> read)
    {
        var incoming = Channel.CreateUnbounded<T>();
        open[port] = (data, from) => { if (read(data, from) is { } message) incoming.Writer.TryWrite(message); };
        return incoming;
    }

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken stop)
    {
        string url = request.RequestUri!.Authority + request.RequestUri.PathAndQuery;
        Asked.Enqueue((request.Method.Method, url, request.Headers.TryGetValues("X-ProPresenter-Password", out var p) || request.Headers.TryGetValues("hue-application-key", out p) || request.Headers.TryGetValues("Govee-API-Key", out p) ? p.First() : null));
        if (request.Content is { } content) Told.Enqueue((url, await content.ReadAsStringAsync(stop)));
        if (Web.TryGetValue(url, out object? answer))
        {
            if (answer is Task<object> later) answer = await later.WaitAsync(stop);
            if (answer is Func<string, object> asked) answer = asked(Told.Last(t => t.Url == url).Body);
            return answer switch
            {
                int status => new HttpResponseMessage((HttpStatusCode)status) { Content = new ByteArrayContent([]) },
                byte[] data => new HttpResponseMessage { Content = new ByteArrayContent(data) },
                _ => new HttpResponseMessage { Content = new StringContent(answer.ToString()!, Encoding.UTF8, "application/json") },
            };
        }
        if (Web.Keys.Any(k => k.StartsWith(request.RequestUri.Authority + "/", StringComparison.Ordinal)))
            return new HttpResponseMessage(HttpStatusCode.NotFound) { Content = new ByteArrayContent([]) };
        throw new HttpRequestException("refused", new SocketException((int)SocketError.ConnectionRefused));
    }

    /// <summary>Takes one request line and gives one answer line.</summary>
    private sealed class LineStream(Func<string, string?> answer) : MemoryStream
    {
        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken stop = default)
        {
            string path = JsonNode.Parse(buffer.Span)!["url"]!.GetValue<string>();
            string reply = answer(path) is { } data ? $$"""{"url":"{{path}}","data":{{data}}}""" : $$"""{"url":"{{path}}","error":"Not found"}""";
            base.Write(Encoding.UTF8.GetBytes(reply + "\r\n"));
            Position = 0;
            return ValueTask.CompletedTask;
        }
    }

    private sealed class FakeDatagrams(FakeGear gear, Endpoint endpoint, Func<byte[], IEnumerable<byte[]>> answer, int port) : IGearDatagrams
    {
        private readonly Channel<byte[]> incoming = gear.Listen(port, (data, from) => from.Address.ToString() == endpoint.Host ? data : null);
        public int LocalPort => port;

        public Task Send(ReadOnlyMemory<byte> data, CancellationToken stop)
        {
            gear.Heard.Enqueue(Encoding.Latin1.GetString(data.Span));
            gear.Packets.Enqueue((port, $"{endpoint}", data.ToArray()));
            foreach (byte[] reply in answer(data.ToArray())) incoming.Writer.TryWrite(reply);
            return Task.CompletedTask;
        }

        public async Task<byte[]> Receive(CancellationToken stop) => await incoming.Reader.ReadAsync(stop);
        public void Dispose() => gear.open.TryRemove(port, out _);
    }

    private sealed class TalkingStream(Func<byte[], IEnumerable<byte[]>> answer, ConcurrentQueue<string> heard) : MemoryStream
    {
        private readonly Channel<byte[]> incoming = Channel.CreateUnbounded<byte[]>();

        public override ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken stop = default)
        {
            heard.Enqueue(Encoding.Latin1.GetString(buffer.Span));
            foreach (byte[] reply in answer(buffer.ToArray()).Where(r => r.Length > 0)) incoming.Writer.TryWrite(reply);
            return ValueTask.CompletedTask;
        }

        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken stop = default)
        {
            byte[] next = await incoming.Reader.ReadAsync(stop);
            next.CopyTo(buffer);
            return next.Length;
        }
    }

    // Wireless and consoles

    /// <summary>A four-channel receiver: one mic doing well, one nearly out of battery, one switched off, and one with interference.</summary>
    public void AddShure(string host = "10.0.0.20")
    {
        string[][] channels =
        [
            ["CHAN_NAME {Pastor}", "FREQUENCY 0554125", "TX_MODEL ADX2", "CHAN_QUALITY 5", "TX_BATT_CHARGE_PERCENT 82", "TX_BATT_MINS 330", "RSSI_LED_BITMAP 1 31", "RSSI 1 80", "RSSI 2 62", "AUDIO_LEVEL_RMS 100", "AUDIO_GAIN 030", "AUDIO_MUTE OFF"],
            ["CHAN_NAME {Host}", "FREQUENCY 0554300", "TX_MODEL ADX1", "CHAN_QUALITY 4", "TX_BATT_CHARGE_PERCENT 12", "TX_BATT_MINS 045", "RSSI_LED_BITMAP 1 15", "AUDIO_LEVEL_RMS 090", "AUDIO_MUTE ON"],
            ["CHAN_NAME {Spare}", "FREQUENCY 0560000", "TX_MODEL UNKNOWN", "CHAN_QUALITY 0"],
            ["CHAN_NAME {Vocal 1}", "FREQUENCY 0566500", "TX_MODEL ADX2FD", "CHAN_QUALITY 5", "TX_BATT_CHARGE_PERCENT 64", "TX_BATT_MINS 240", "RSSI_LED_BITMAP 1 31", "INTERFERENCE_STATUS DETECTED", "AUDIO_LEVEL_RMS 080", "AUDIO_LED_BITMAP 128"],
        ];
        var gain = new Dictionary<string, string>();
        Tcp[$"{host}:2202"] = data =>
        {
            var words = Encoding.ASCII.GetString(data).Trim('<', '>', ' ', '\r', '\n').Split(' ');
            if (words is ["SET", _, "AUDIO_GAIN" or "AUDIO_MUTE", _]) gain[$"{words[1]} {words[2]}"] = words[3];
            var answers = Enumerable.Range(1, 4).Where(n => words is ["GET", "0", ..] || words is ["GET", var c, _, ..] && c == $"{n}")
                .SelectMany(n => channels[n - 1].Where(l => words[2] == "ALL" || l.StartsWith(words[2] + " ", StringComparison.Ordinal))
                    .Select(l => gain.TryGetValue($"{n} {l.Split(' ')[0]}", out string? set) ? $"{l.Split(' ')[0]} {set}" : l).Select(l => $"< REP {n} {l} >"));
            return [Encoding.ASCII.GetBytes(string.Concat(answers))];
        };
    }

    /// <summary>An X32 whose first channels are at -12, -2 and -30 dB, with the second one's compressor working and the third one's gate shut.</summary>
    public void AddX32(string host = "10.0.0.30")
    {
        static byte[] Osc(string address, params object?[] values) => new Relay.Core.Automation.OscMessage(address, values).ToBytes();
        Udp[$"{host}:10023"] = data =>
        {
            string address = Encoding.ASCII.GetString(data).Split('\0')[0];
            if (address == "/xinfo") return [Osc(address, host, "FOH", "X32RACK", "4.06")];
            if (address == "/meters")
            {
                var blob = new byte[4 + 4 * 96];
                blob[0] = 96;
                for (int i = 0; i < 96; i++)
                {
                    double db = i switch { 0 => -12, 1 => -2, 2 => -30, < 32 => -45 - i % 5 * 3, 34 => -70, 65 => -6, _ => 0 };
                    System.Buffers.Binary.BinaryPrimitives.WriteSingleLittleEndian(blob.AsSpan(4 + 4 * i), (float)Math.Pow(10, db / 20));
                }
                return [Osc("/meters/1", blob)];
            }
            if (!address.StartsWith("/ch/", StringComparison.Ordinal)) return [];
            int channel = int.Parse(address.AsSpan(4, 2));
            return address[7..] switch
            {
                "config/name" => channel <= 4 ? [Osc(address, new[] { "Kick", "Snare", "Hat", "Pastor" }[channel - 1])] : [Osc(address, "")],
                "gate/on" => [Osc(address, channel == 3 ? 1 : 0)], "dyn/on" => [Osc(address, channel == 2 ? 1 : 0)], _ => [Osc(address, 1f)],
            };
        };
    }

    /// <summary>
    /// A KLANG processor with four mixes, two of them named, and ten inputs. It keeps what it's told to change, as a real one
    /// does, and answers nothing to it: only following a mix gives its settings.
    /// </summary>
    public FakeKlang AddKlang(string host = "10.0.0.40")
    {
        var klang = new FakeKlang();
        Udp[$"{host}:9110"] = klang.Answer;
        return klang;
    }

    // Resolume

    public const string Wall = "10.0.0.5:8080", WallRead = Wall + "/api/v1/composition";

    /// <summary>Four layers: a clip that plays once, a loop on a bypassed layer, a still at 60%, and an empty one.</summary>
    public static string Composition(double position = 60_000, double length = 100_000) => """
        {"name":{"value":"Sunday"},"master":{"value":1},"bypassed":{"value":false},"tempocontroller":{"tempo":{"value":124}},
         "decks":[{"name":{"value":"Deck #"},"selected":{"value":true}}],"columns":[],"layergroups":[],
         "layers":[
          {"id":1,"name":{"value":"Backgrounds"},"clips":[{"id":11,"name":{"value":"Blue Waves"},"connected":{"value":"Connected"},
            "transport":{"position":{"id":901,"value":1000,"max":20000},"controls":{"playmode":{"value":"Loop"},"speed":{"value":1}}}}],"bypassed":{"value":true}},
          {"id":2,"name":{"value":"Lower Thirds"},"video":{"opacity":{"value":0.6,"min":0,"max":1}},"clips":[{"id":21,"name":{"value":"Logo"},"connected":{"value":"Connected"}}]},
          {"id":3,"name":{"value":"Layer #"},"clips":[{"id":31,"name":{"value":""},"connected":{"value":"Empty"}}]},
          {"id":4,"name":{"value":"Videos"},"clips":[{"id":41,"name":{"value":"Welcome Video"},"connected":{"value":"Connected"},"thumbnail":{"last_update":"5","is_default":false},
            "transport":{"position":{"id":904,"value":POSITION,"max":LENGTH},"controls":{"playmode":{"value":"Play Once & Hold"},"speed":{"value":1}}}}]}]}
        """.Replace("POSITION", position.ToString(CultureInfo.InvariantCulture)).Replace("LENGTH", length.ToString(CultureInfo.InvariantCulture));

    // ProPresenter

    public const string Slides = "10.0.0.6:1025";
    public const string Presentation = """
        {"presentation":{"id":{"uuid":"P","name":"Amazing Grace"},"groups":[
          {"name":"Verse 1","color":{"red":0.1,"green":0.4,"blue":0.9},"slides":[{"enabled":true,"text":"Amazing grace"},{"enabled":false,"text":"Skipped"},{"enabled":true,"text":"I once was lost"}]},
          {"name":"Chorus","color":{"red":0.8,"green":0.2,"blue":0.2},"slides":[{"enabled":true,"text":"My chains are gone"}]}]}}
        """;

    public void AddProPresenter()
    {
        Web[Slides + "/v1/status/slide"] = """{"current":{"text":"Amazing grace\nhow sweet the sound","notes":"Softly","uuid":"a"},"next":{"text":"I once was lost","notes":"","uuid":"b"}}""";
        Web[Slides + "/v1/presentation/active?chunked=false"] = Presentation;
        Web[Slides + "/v1/presentation/slide_index"] = """{"presentation_index":{"index":0}}""";
        Web[Slides + "/v1/timers/current"] = """[{"id":{"uuid":"t1","name":"Preservice"},"time":"00:04:30","state":"running"},{"id":{"uuid":"t2","name":"Sermon"},"time":"00:30:00","state":"stopped"}]""";
        Web[Slides + "/v1/timer/video_countdown"] = "\"00:01:12\"";
        Web[Slides + "/v1/stage/message"] = "\"Wrap it up\"";
        Web[Slides + "/v1/messages"] = """[{"message":"Old one","is_active":false},{"message":"Parent of 214","is_active":true,"visible_on_network":true}]""";
    }
}

public sealed class FakeSocket : IGearSocket
{
    private readonly Channel<string?> incoming = Channel.CreateUnbounded<string?>();
    public ConcurrentQueue<string> Sent { get; } = [];
    public void Say(string text) => incoming.Writer.TryWrite(text);

    public Task Send(string text, CancellationToken stop)
    {
        Sent.Enqueue(text);
        return Task.CompletedTask;
    }

    public async Task<string?> Receive(CancellationToken stop) => await incoming.Reader.ReadAsync(stop);
    public void Dispose() { }
}

public sealed class FakeKlang
{
    private static readonly string[] names = ["KICK", "SNARE", "HAT", "BASS", "Vox", "Keys", "Gtr", "Click", "Talkback", ""];

    /// <summary>By mix, then input.</summary>
    public ConcurrentDictionary<(int Mix, int Input), (double Gain, bool Muted)> Inputs { get; } = [];
    public ConcurrentDictionary<int, double> Outputs { get; } = [];
    public ConcurrentQueue<OscMessage> Told { get; } = [];
    public bool Ignores { get; set; }

    public FakeKlang()
    {
        for (int mix = 1; mix <= 4; mix++)
        {
            Outputs[mix] = -3;
            for (int input = 1; input <= 10; input++) Inputs[(mix, input)] = (-input, input == 8);
        }
    }

    public static byte[] Osc(string address, params object?[] values) => new OscMessage(address, values).ToBytes();

    public IEnumerable<byte[]> Answer(byte[] data)
    {
        var message = OscMessage.Parse(data).Single();
        var a = message.Arguments;
        switch (message.Address)
        {
            case "/KLANGfabrik/control/ConnectRequest":
                return [.. Enumerable.Range(1, 4).Select(mix => Osc("/KLANGapp/control/UserInfo", mix switch { 1 => "Drums", 2 => "Bass", _ => "" }, "", mix, "", "", "", "", "KLANG:vokal+", "6.2.0", "", "", "FOH KLANG", 32, 4))];
            case "/KLANGfabrik/control/SwitchUser":
                int followed = (int)a[0]!;
                return [Osc("/KLANGfabrik/user/OutputMeters", 8, 0x0A14_1E28, 0x5050_2832), State(followed, 1, 8), State(followed, 9, 10), Packed("<BinauralMonitorSettings><RemoteSettings/></BinauralMonitorSettings>")];
            case "/KLANGfabrik/user/DeviceWantsRelayedMessages": return [];
        }
        Told.Enqueue(message);
        if (Ignores) return [];
        switch (message.Address.Split('/', StringSplitOptions.RemoveEmptyEntries))
        {
            case ["Kf", "ui", var mix, "ch", var input, var what]:
                var key = (int.Parse(mix), int.Parse(input));
                Inputs[key] = what == "mute" ? (Inputs[key].Gain, (bool)a[0]!) : ((float)a[0]!, Inputs[key].Muted);
                break;
            case ["Kf", "ui", var mix, "gaindB"]: Outputs[int.Parse(mix)] = (float)a[0]!; break;
        }
        return [];
    }

    private byte[] State(int mix, int from, int to) => Packed(string.Create(CultureInfo.InvariantCulture, $"""
        <?xml version="1.0" encoding="UTF-8"?>
        <BinauralMonitorSettings>{(from == 1 ? $"<User Name=\"{(mix == 3 ? "Keys & Tracks".Replace("&", "&amp;") : "")}\" OutputLeveldB=\"{Outputs[mix].ToString(CultureInfo.InvariantCulture)}\"/>" : "")}
        <ChannelSettingsList TotalChannels="10" LastSeg="{(to == 10 ? 1 : 0)}">{string.Concat(Enumerable.Range(from, to - from + 1).Select(n =>
            $"<ChannelSettings InputChannel=\"{n}\" Name=\"{names[n - 1]}\" Color=\"FF{(n * 0x18F0A3 & 0xFFFFFF):X6}\" Visible=\"{(n == 9 ? 0 : 1)}\" ChannelGaindB=\"{Inputs[(mix, n)].Gain.ToString(CultureInfo.InvariantCulture)}\" Mute=\"{(Inputs[(mix, n)].Muted ? 1 : 0)}\" Solo=\"0\"/>"))}</ChannelSettingsList></BinauralMonitorSettings>
        """));

    private static byte[] Packed(string xml)
    {
        using var packed = new MemoryStream();
        using (var zlib = new ZLibStream(packed, CompressionLevel.Optimal, true)) zlib.Write(Osc("/KLANGapp/user/UserInfo", xml));
        return packed.ToArray();
    }
}
