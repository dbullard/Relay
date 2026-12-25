using System.Collections.Concurrent;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using Relay.Core.Gear;

namespace Relay.Tests;

/// <summary>Pretend gear on a pretend network. An address nobody added refuses to connect, as a real one would.</summary>
public sealed class FakeGear : HttpMessageHandler
{
    /// <summary>Answers by address and path, such as "10.0.0.5:8080/api/v1/composition". A number is an error status.</summary>
    public ConcurrentDictionary<string, object> Web { get; } = [];

    /// <summary>Answers to the lines ProPresenter takes over TCP, by address and path.</summary>
    public ConcurrentDictionary<string, string> Lines { get; } = [];
    public ConcurrentQueue<(string Method, string Url, string? Password)> Asked { get; } = [];
    public ConcurrentDictionary<string, FakeSocket> Sockets { get; } = [];
    public DateTimeOffset Now { get; set; } = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero);

    public GearNetwork Network { get; }

    public FakeGear() => Network = new(this)
    {
        Now = () => Now,
        // Real waits, made short.
        Wait = async (_, stop) =>
        {
            try { await Task.Delay(5, stop); }
            catch (OperationCanceledException) { }
        },
        OpenSocket = (url, _) => Sockets.TryGetValue(url.Authority, out var socket) ? Task.FromResult<IGearSocket>(socket) : throw new GearException("Nothing is listening at that address."),
        OpenTcp = (endpoint, _) => Lines.Keys.Any(k => k.StartsWith($"{endpoint}/", StringComparison.Ordinal))
            ? Task.FromResult<Stream>(new LineStream(path => Lines.GetValueOrDefault($"{endpoint}/{path}")))
            : throw new SocketException((int)SocketError.ConnectionRefused),
    };

    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken stop)
    {
        string url = request.RequestUri!.Authority + request.RequestUri.PathAndQuery;
        Asked.Enqueue((request.Method.Method, url, request.Headers.TryGetValues("X-ProPresenter-Password", out var p) ? p.First() : null));
        if (Web.TryGetValue(url, out object? answer))
            return Task.FromResult(answer switch
            {
                int status => new HttpResponseMessage((HttpStatusCode)status) { Content = new ByteArrayContent([]) },
                byte[] data => new HttpResponseMessage { Content = new ByteArrayContent(data) },
                _ => new HttpResponseMessage { Content = new StringContent(answer.ToString()!, Encoding.UTF8, "application/json") },
            });
        if (Web.Keys.Any(k => k.StartsWith(request.RequestUri.Authority + "/", StringComparison.Ordinal)))
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound) { Content = new ByteArrayContent([]) });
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
