using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>A clip on a Resolume layer.</summary>
public sealed record ResolumeClip(
    long? Id, int Layer, int Index, string Name, bool IsEmpty, bool IsPlaying, long? PositionId, double? Position, double? Duration,
    double Speed, bool IsPaused, bool PlaysOnce, string? ThumbnailVersion, bool HasThumbnail)
{
    /// <summary>Where the clip should be this long after its position was read, in milliseconds.</summary>
    public double? PositionAfter(TimeSpan elapsed, double? from = null)
    {
        if ((from ?? Position) is not { } start) return null;
        double now = IsPaused ? start : start + elapsed.TotalMilliseconds * Speed;
        return Duration is > 0 and { } length ? Math.Clamp(now, 0, length) : Math.Max(0, now);
    }

    public string? ThumbnailPath => HasThumbnail && !IsEmpty && Id is { } id ? $"/api/v1/composition/clips/by-id/{id}/thumbnail" : null;
}

public sealed record ResolumeLayer(int Index, string Name, IReadOnlyList<ResolumeClip> Clips, long? Id, ResolumeClip? Active, double Opacity, bool IsBypassed, bool IsSolo)
{
    /// <summary>The clip playing from the open deck. One that's only previewing doesn't count.</summary>
    public ResolumeClip? Playing => Clips.LastOrDefault(c => c.IsPlaying);

    /// <summary>What's on this layer, whichever deck it came from.</summary>
    public ResolumeClip? Current => Playing ?? Active;
}

public sealed record ResolumeGroup(string Name, IReadOnlyList<long> LayerIds, double Opacity, bool IsBypassed, bool IsSolo);

/// <summary>Resolume's composition: its layers, the clips on them, and what keeps them off the output.</summary>
public sealed record ResolumeComposition(
    string? Name, double? Bpm, IReadOnlyList<ResolumeLayer> Layers, IReadOnlyList<ResolumeGroup> Groups, IReadOnlyList<string> Columns,
    string? Deck, double Master, bool IsBypassed)
{
    public static ResolumeComposition Parse(JsonObject json)
    {
        var decks = Objects(json, "decks").Select((d, i) => (Open: Flag(d["selected"]), Name: Named(Text(d["name"]), i + 1, "Deck")));
        return new(
            Text(json["name"]), Number(json.Obj("tempocontroller")?["tempo"]),
            [.. Objects(json, "layers").Select((l, i) => Layer(l, i + 1))],
            [.. Objects(json, "layergroups").Select((g, i) => new ResolumeGroup(
                Named(Text(g["name"]), i + 1, "Group"), [.. Objects(g, "layers").Select(l => Id(l["id"])).OfType<long>()],
                Opacity(g), Flag(g["bypassed"]), Flag(g["solo"])))],
            [.. Objects(json, "columns").Select((c, i) => Named(Text(c["name"]), i + 1, "Column"))],
            decks.Where(d => d.Open).Select(d => d.Name).FirstOrDefault(), Fader(json["master"]), Flag(json["bypassed"]));
    }

    private static IEnumerable<JsonObject> Objects(JsonObject json, string key) => (json.Arr(key) ?? []).OfType<JsonObject>();

    private static ResolumeLayer Layer(JsonObject json, int index)
    {
        // Resolume can name a clip as active that it says isn't connected. Its slot isn't known, so its number is 0.
        ResolumeClip? active = json.Obj("active_clip") is { } a && Clip(a, index, 0) is var clip && (clip.IsPlaying || Text(a["connected"]) is null) ? clip : null;
        return new(index, Named(Text(json["name"]), index, "Layer"), [.. Objects(json, "clips").Select((c, i) => Clip(c, index, i + 1))],
            Id(json["id"]), active, Opacity(json), Flag(json["bypassed"]), Flag(json["solo"]));
    }

    private static ResolumeClip Clip(JsonObject json, int layer, int index)
    {
        string connected = Text(json["connected"]) ?? "";
        var position = json.Obj("transport")?.Obj("position");
        var controls = json.Obj("transport")?.Obj("controls");
        return new(
            Id(json["id"]), layer, index, Text(json["name"]) ?? "", connected == "Empty", connected is "Connected" or "Connected & previewing",
            Id(position?["id"]), position?.Num("value"), position?.Num("max"), Number(controls?["speed"]) ?? 1, Text(controls?["playdirection"]) == "||",
            Text(controls?["playmode"])?.Contains("once", StringComparison.OrdinalIgnoreCase) ?? false,
            json.Obj("thumbnail")?.Str("last_update"), json.Obj("thumbnail")?.Bool("is_default") != true);
    }

    /// <summary>Resolume sends unnamed layers as "Layer #" and shows the number in place of "#".</summary>
    private static string Named(string? raw, int index, string kind) =>
        string.IsNullOrWhiteSpace(raw) ? $"{kind} {index}" : raw.Replace("#", index.ToString(CultureInfo.InvariantCulture));

    private static double Opacity(JsonObject json) => Fader(json.Obj("video")?["opacity"]) * Fader(json["master"]);

    /// <summary>A missing fader counts as fully up, so a tile never says a layer is faded when Resolume didn't.</summary>
    private static double Fader(JsonNode? node)
    {
        if (node is not JsonObject o || o.Num("value") is not { } level) return 1;
        double low = o.Num("min") ?? 0, high = o.Num("max") ?? 1;
        return high > low ? Math.Clamp((level - low) / (high - low), 0, 1) : 1;
    }

    // Resolume wraps values as {"value": …}.
    private static string? Text(JsonNode? node) => (node as JsonObject)?.Str("value");
    private static double? Number(JsonNode? node) => (node as JsonObject)?.Num("value");
    private static bool Flag(JsonNode? node) => (node as JsonObject)?.Bool("value") ?? false;
    private static long? Id(JsonNode? node) => Json.Num(node) is { } d ? (long)d : null;

    /// <summary>Why nothing at all reaches the output, or null.</summary>
    public string? OutputWarning => IsBypassed ? "Output is bypassed" : Master < 0.005 ? "Master is at 0%" : null;

    public static string Time(double milliseconds)
    {
        int total = (int)(Math.Max(0, milliseconds) / 1000);
        return total >= 3600 ? $"{total / 3600}:{total % 3600 / 60:00}:{total % 60:00}" : $"{total / 60}:{total % 60:00}";
    }
}

public enum ResolumeState { Empty, Bypassed, GroupBypassed, NotSoloed, Paused, Ended, Ending, Looping, On }

/// <summary>The one thing a row says about its layer. Why a layer is off the output comes before what its clip is doing.</summary>
public readonly record struct ResolumeStatus(ResolumeState State, string Text, double Progress = 0, bool IsSoon = false)
{
    public bool IsOff => State is ResolumeState.Bypassed or ResolumeState.GroupBypassed or ResolumeState.NotSoloed;
}

/// <summary>A layer in the All layers view.</summary>
public sealed record ResolumeRow(int Index, string Layer, ResolumeClip? Clip, double Opacity, ResolumeStatus? Off)
{
    public string? ClipName => Clip is null ? null : Clip.Name.Length > 0 ? Clip.Name : Clip.Index > 0 ? $"Clip {Clip.Index}" : "Unnamed clip";

    /// <summary>"60%", or null at full. A visible layer never reads 0%.</summary>
    public string? OpacityText
    {
        get
        {
            int percent = (int)Math.Round(Opacity * 100, MidpointRounding.AwayFromZero);
            if (Opacity > 0) percent = Math.Max(1, percent);
            return percent >= 100 ? null : $"{percent}%";
        }
    }

    public ResolumeStatus Status(double? position, int warning)
    {
        if (Off is { } off) return off;
        if (Clip is null) return new(ResolumeState.Empty, "Empty");
        ResolumeStatus paused = new(ResolumeState.Paused, "Paused");
        if (Clip.Duration is not > 0) return Clip.IsPaused ? paused : new(ResolumeState.On, "On");
        double length = Clip.Duration.Value;
        if (!Clip.PlaysOnce || position is null)
            return Clip.IsPaused ? paused : new(ResolumeState.Looping, Clip.PlaysOnce ? "Loop" : $"Loop {ResolumeComposition.Time(length)}");
        double left = length - Math.Clamp(position.Value, 0, length);
        // Less than a frame or two from the end.
        if (left <= 50) return new(ResolumeState.Ended, "Ended");
        if (Clip.IsPaused) return paused;
        // Rounded up, so it never reads 0:00 while the clip is still running.
        double seconds = Math.Ceiling(left / 1000);
        return new(ResolumeState.Ending, $"{ResolumeComposition.Time(seconds * 1000)} left", 1 - left / length, warning > 0 && seconds <= warning);
    }

    /// <summary>The whole row as one sentence for screen readers.</summary>
    public string Spoken(ResolumeStatus status) => string.Join(", ", (ClipName is { } clip
        ? new[] { Layer, clip, status.Text, OpacityText is { } o ? $"{o} opacity" : null }
        : [Layer, "nothing playing", status.State == ResolumeState.Empty ? null : status.Text]).Where(p => p is not null));

    /// <summary>Every layer, top layer first as Resolume lists them.</summary>
    public static IReadOnlyList<ResolumeRow> All(ResolumeComposition composition, bool showsEmpty)
    {
        // Solo works between neighbors: among the layers of one group, and among the groups and ungrouped layers.
        // Soloing a layer inside a group hides nothing outside it. A bypassed layer's solo still counts.
        var grouped = composition.Groups.SelectMany(g => g.LayerIds).ToHashSet();
        bool top = composition.Groups.Any(g => g.IsSolo) || composition.Layers.Any(l => l.IsSolo && !(l.Id is { } id && grouped.Contains(id)));
        var rows = new List<ResolumeRow>();
        foreach (var layer in composition.Layers.OrderByDescending(l => l.Index))
        {
            if (!showsEmpty && layer.Current is null) continue;
            var group = layer.Id is { } id ? composition.Groups.FirstOrDefault(g => g.LayerIds.Contains(id)) : null;
            bool hidden = group is null ? top && !layer.IsSolo
                : top && !group.IsSolo || !layer.IsSolo && composition.Layers.Any(l => l.IsSolo && l.Id is { } other && group.LayerIds.Contains(other));
            ResolumeStatus? off = layer.IsBypassed ? new(ResolumeState.Bypassed, "Bypassed")
                : group?.IsBypassed == true ? new(ResolumeState.GroupBypassed, "Group bypassed")
                : hidden ? new(ResolumeState.NotSoloed, "Not soloed") : null;
            rows.Add(new(layer.Index, layer.Name, layer.Current, layer.Opacity * (group?.Opacity ?? 1), off));
        }
        return rows;
    }
}

/// <summary>A Resolume module's settings, with Relay for Mac's defaults for anything missing.</summary>
public sealed record ResolumeSettings(
    string? ProfileId, Endpoint Endpoint, double Interval, bool ShowsTitle, bool ShowsThumbnails, double ThumbnailSize,
    int? Layer, string? LayerName, bool AllLayers, bool ShowsEmpty, int Warning)
{
    public static ResolumeSettings From(ModuleModel module)
    {
        var o = module.Json.Obj("resolumeConfig") ?? [];
        var chosen = o.Obj("layerSelection");
        var layer = chosen?.Obj("layer");
        double interval = o.Num("pollIntervalSeconds") ?? 1.5;
        return new(
            o.Str("profileID"), new(o.Obj("endpoint")?.Str("host") ?? "127.0.0.1", o.Obj("endpoint")?.Int("port") ?? 8080), Math.Clamp(interval, 1, 10),
            o.Bool("showTitle") ?? true, o.Bool("showThumbnails") ?? true, o.Num("thumbnailSize") ?? 44,
            // Older files keep the layer in the kind.
            chosen is null ? module.Settings.Int("layerID") : layer?.Int("index"), layer?.Str("name"),
            o.Str("view") == "allLayers", o.Bool("showsEmptyLayers") ?? true, o.Int("endWarningSeconds") ?? 30);
    }
}

public enum GearHealth { Connecting, Live, Stale, Failed }

/// <summary>
/// Follows one Resolume: reads the composition every few seconds, and the playing clips' positions over its
/// WebSocket in between. It only ever reads. Made and used on one thread.
/// </summary>
public sealed class ResolumeMonitor : IDisposable
{
    public static readonly TimeSpan FailsAfter = TimeSpan.FromSeconds(30);
    private readonly Endpoint endpoint;
    private readonly TimeSpan interval;
    private readonly GearNetwork network;
    private readonly CancellationTokenSource stop = new();
    private readonly Dictionary<long, (double Value, DateTimeOffset At)> samples = [];
    private readonly HashSet<long> followed = [];
    private readonly DateTimeOffset startedAt;
    private TaskCompletionSource again = new();
    private IGearSocket? socket;
    private int failures;

    public Endpoint Endpoint => endpoint;
    public ResolumeComposition? Composition { get; private set; }
    public DateTimeOffset? SucceededAt { get; private set; }
    public string Error { get; private set; } = "No answer from Resolume.";

    public ResolumeMonitor(Endpoint endpoint, double seconds, GearNetwork network)
    {
        (this.endpoint, interval, this.network) = (endpoint, TimeSpan.FromSeconds(seconds), network);
        startedAt = network.Now();
        _ = Poll();
        _ = Listen();
    }

    public GearHealth Health
    {
        get
        {
            if (network.Now() - (SucceededAt ?? startedAt) > FailsAfter) return GearHealth.Failed;
            return failures >= 3 ? GearHealth.Stale : SucceededAt is null ? GearHealth.Connecting : GearHealth.Live;
        }
    }

    public void Retry() => again.TrySetResult();

    public double? Position(ResolumeClip clip)
    {
        var now = network.Now();
        if (clip.PositionId is { } id && samples.TryGetValue(id, out var sample) && sample.At >= (SucceededAt ?? default)) return clip.PositionAfter(now - sample.At, sample.Value);
        return SucceededAt is { } at ? clip.PositionAfter(now - at) : clip.Position;
    }

    public static async Task<ResolumeComposition> Read(Endpoint endpoint, GearNetwork network, CancellationToken stop) =>
        ResolumeComposition.Parse(await network.GetJson(endpoint, "/api/v1/composition", TimeSpan.FromSeconds(3), stop) as JsonObject ?? []);

    private async Task Poll()
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                var read = await Read(endpoint, network, stop.Token);
                (Composition, SucceededAt, failures) = (read, network.Now(), 0);
                await Follow(read);
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { return; }
            catch (GearException e)
            {
                failures++;
                Error = e.Message;
            }
            again = new();
            await Task.WhenAny(network.Wait(interval, stop.Token), again.Task);
        }
    }

    private async Task Listen()
    {
        var delay = TimeSpan.FromSeconds(1);
        while (!stop.IsCancellationRequested)
        {
            try
            {
                if (endpoint.Url("/api/v1", "ws") is not { } url) return;
                socket = await network.OpenSocket(url, stop.Token);
                if (Composition is { } known) await Follow(known);
                while (await socket.Receive(stop.Token) is { } text)
                {
                    delay = TimeSpan.FromSeconds(1);
                    Hear(text);
                }
            }
            catch (Exception e) when (e is GearException or OperationCanceledException) { }
            socket?.Dispose();
            socket = null;
            samples.Clear();
            followed.Clear();
            await network.Wait(delay, stop.Token);
            delay = TimeSpan.FromSeconds(Math.Min(30, delay.TotalSeconds * 2));
        }
    }

    /// <summary>Resolume also pushes the whole composition when it changes. That's left to the poll, so long messages are passed over.</summary>
    private void Hear(string text)
    {
        if (text.Length > 4096 || !text.Contains("parameter_")) return;
        JsonObject? message;
        try { message = JsonNode.Parse(text) as JsonObject; }
        catch (JsonException) { return; }
        if (message?.Str("type") is "parameter_update" or "parameter_subscribed" && message.Num("id") is { } id && message.Num("value") is { } value && followed.Contains((long)id))
            samples[(long)id] = (value, network.Now());
    }

    private async Task Follow(ResolumeComposition composition)
    {
        if (socket is not { } open) return;
        var wanted = composition.Layers.Select(l => l.Current?.PositionId).OfType<long>().ToHashSet();
        var (gone, added) = (followed.Except(wanted).ToList(), wanted.Except(followed).ToList());
        followed.ExceptWith(gone);
        followed.UnionWith(added);
        try
        {
            foreach (long id in gone)
            {
                samples.Remove(id);
                await open.Send(Message("unsubscribe", id), stop.Token);
            }
            foreach (long id in added) await open.Send(Message("subscribe", id), stop.Token);
        }
        catch (Exception e) when (e is GearException or OperationCanceledException) { }

        static string Message(string action, long id) => $$"""{"action":"{{action}}","parameter":"/parameter/by-id/{{id}}"}""";
    }

    public void Dispose()
    {
        stop.Cancel();
        socket?.Dispose();
    }
}
