using System.Globalization;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>A ProPresenter module's settings, with Relay for Mac's defaults for anything missing.</summary>
public sealed record ProPresenterSettings(
    string? ProfileId, double? Interval, string Mode, bool ShowsPresentation, bool ShowsNumbers, bool ShowsGroup, bool ShowsGroupColor,
    string Content, int Lines, string? Timer, bool Audience, bool Flashes, RelayColor FlashColor, int FlashCount, bool FlashesOn, bool ShowsAddress)
{
    public static readonly IReadOnlyList<(string Value, string Label)> Modes =
    [
        ("slideCurrentNext", "Current + Next Slide"), ("slideCurrentOnly", "Current Slide"), ("slideNextOnly", "Next Slide"),
        ("timersCurrent", "Timers"), ("timerVideoCountdown", "Video Countdown"), ("stageMessage", "Message"),
    ];

    public bool IsSlides => Mode is "slideCurrentNext" or "slideCurrentOnly" or "slideNextOnly";

    /// <summary>The label over the main value.</summary>
    public string Label => Mode switch
    {
        "slideNextOnly" => "Next", "timersCurrent" => "Timers", "timerVideoCountdown" => "Video Countdown", "stageMessage" => Audience ? "Audience" : "Stage", _ => "Current",
    };

    public ProPresenterFeed Feed => Mode switch
    {
        "timersCurrent" => ProPresenterFeed.Timers,
        "timerVideoCountdown" => ProPresenterFeed.Video,
        "stageMessage" => Audience ? ProPresenterFeed.Audience : ProPresenterFeed.Stage,
        _ => Content == "thumbnail" ? ProPresenterFeed.SlidesWithPictures : ProPresenterFeed.Slides,
    };

    public static ProPresenterSettings From(ModuleModel module)
    {
        var o = module.Json.Obj("proPresenterConfig") ?? [];
        bool audience = o.Str("messageTarget") == "audience";
        string target = audience ? "audienceMessageFlash" : "stageMessageFlash";
        bool? group = o.Bool("showGroupInfo");
        string? mode = o.Str("dataMode");
        return new(
            o.Str("connectionProfileID"), o.Num("pollIntervalOverride"), Modes.Any(m => m.Value == mode) ? mode! : "slideCurrentNext",
            o.Bool("showPresentationName") ?? true, o.Bool("showSlideNumbers") ?? false,
            o.Bool("showGroupName") ?? group ?? false, o.Bool("showGroupColor") ?? group ?? false,
            o.Str("slideContentMode") is "text" or "notes" or "thumbnail" ? o.Str("slideContentMode")! : o.Bool("showSlideThumbnails") == true ? "thumbnail" : "text",
            Math.Max(1, o.Int("maxPreviewLines") ?? 2), o.Str("selectedTimerUUID") is { Length: > 0 } timer ? timer : null, audience,
            o.Bool(target + "Enabled") ?? true, RelayColor.From(o.Obj(target + "Color")) ?? new(1, 0, 0), o.Int(target + "RepeatCount") ?? 5,
            o.Bool(target + "Indefinite") ?? false,
            // Tiles from before this choice existed always showed the address.
            o.Bool("showHostAndPort") ?? true);
    }
}

public enum ProPresenterFeed { Slides, SlidesWithPictures, Timers, Video, Stage, Audience }

/// <summary>A run of slides in the presentation, such as a verse. Disabled slides count too: ProPresenter numbers them.</summary>
public sealed record ProPresenterGroup(int First, string? Name, RelayColor? Color, IReadOnlyList<bool> Enabled, IReadOnlyList<string?> Ids, IReadOnlyList<string> Texts)
{
    public int End => First + Enabled.Count;
}

public sealed record ProPresenterTimer(string Id, string? Name, string? Time, string? State)
{
    public string Line => string.Join("  •  ", new[] { Name, Time, State }.Where(p => !string.IsNullOrEmpty(p))) is { Length: > 0 } line ? line : "Timer";
}

/// <summary>What ProPresenter is showing. Slide positions count from 0.</summary>
public sealed record ProPresenterState(
    string? Presentation = null, string? Text = null, string? Notes = null, string? NextText = null, string? NextNotes = null,
    int? Slide = null, int? Total = null)
{
    public IReadOnlyList<ProPresenterGroup> Groups { get; init; } = [];
    public IReadOnlyList<ProPresenterTimer> Timers { get; init; } = [];
    public string? Message { get; init; }

    /// <summary>The name of an audience message in ProPresenter's list.</summary>
    public string? MessageName { get; init; }
    public byte[]? Picture { get; init; }
    public byte[]? NextPicture { get; init; }

    public ProPresenterGroup? GroupOf(int? slide) => slide is { } s ? Groups.FirstOrDefault(g => s >= g.First && s < g.End) : null;

    /// <summary>Where ProPresenter goes next: the next slide that isn't disabled. Null after the last one, which leads into another presentation.</summary>
    public int? NextSlide
    {
        get
        {
            if (Slide is not { } slide) return null;
            int? count = Groups.Count > 0 ? Groups[^1].End : Total;
            for (int next = slide + 1; count is null || next < count; next++)
                if (GroupOf(next) is not { } group || group.Enabled[next - group.First]) return next;
            return null;
        }
    }
}

/// <summary>Reads what ProPresenter answers. Its shapes differ between versions, so each value is looked for in every place it's been seen.</summary>
public static class ProPresenterReply
{
    private static JsonNode? At(JsonNode? node, string path)
    {
        foreach (string key in path.Split('.')) node = (node as JsonObject)?[key];
        return node;
    }

    private static string? Text(JsonNode? node) => node is not JsonValue value ? null
        : value.TryGetValue(out string? s) ? s : value.GetValueKind() == JsonValueKind.Number ? value.ToJsonString() : null;

    private static string? First(JsonNode? node, params string[] paths) =>
        paths.Select(p => Text(At(node, p))?.Trim()).FirstOrDefault(t => !string.IsNullOrEmpty(t) && t != "null");

    public static ProPresenterState Slides(JsonNode? status) => new(
        Text: First(status, "current.text", "current.content", "text", "current.notes", "notes"), Notes: First(status, "current.notes", "notes"),
        NextText: status is null || At(status, "next") is null ? null : First(status, "next.text", "next.content", "next.notes") ?? "",
        NextNotes: status is null || At(status, "next") is null ? null : First(status, "next.notes") ?? "");

    public static string? SlideId(JsonNode? slide) => First(slide, "uuid.uuid", "uuid", "id.uuid", "id")?.ToLowerInvariant();

    /// <summary>The slide's position, from the only place ProPresenter gives it exactly.</summary>
    public static int? SlideIndex(JsonNode? reply) => Json.Num(At(reply, "presentation_index.index")) is >= 0 and { } index ? (int)index : null;

    public static string? PresentationName(JsonNode? reply) =>
        First(reply, "presentation.id.name", "presentation.name", "presentation.title", "name", "title", "data.name", "data.title");

    public static IReadOnlyList<ProPresenterGroup> Groups(JsonNode? reply)
    {
        var groups = new List<ProPresenterGroup>();
        int first = 0;
        foreach (var group in ((At(reply, "presentation.groups") ?? At(reply, "groups")) as JsonArray ?? []).OfType<JsonObject>())
        {
            var slides = (group["slides"] as JsonArray ?? []).ToList();
            if (slides.Count == 0) continue;
            groups.Add(new(first, First(group, "name", "label", "title"), Color(group["color"] ?? group["groupColor"]),
                [.. slides.Select(s => (s as JsonObject)?.Bool("enabled") ?? true)], [.. slides.Select(SlideId)],
                [.. slides.Select(s => First(s, "text", "content", "label", "notes") ?? "")]));
            first += slides.Count;
        }
        return groups;
    }

    private static RelayColor? Color(JsonNode? node)
    {
        if (node is JsonArray { Count: >= 3 } parts && parts.Select(Json.Num).ToList() is var p && p.Take(3).All(c => c is not null))
            return new(Part(p[0]!.Value), Part(p[1]!.Value), Part(p[2]!.Value), p.Count > 3 && p[3] is { } a ? Part(a) : 1);
        if ((Text(node) ?? First(node, "hex")) is { } hex && hex.TrimStart('#') is { Length: 6 or 8 } digits
            && uint.TryParse(digits, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out uint n))
        {
            if (digits.Length == 6) n = n << 8 | 0xFF;
            return new((n >> 24) / 255.0, (n >> 16 & 255) / 255.0, (n >> 8 & 255) / 255.0, (n & 255) / 255.0);
        }
        if (node is not JsonObject o || (o.Num("red") ?? o.Num("r")) is not { } red || (o.Num("green") ?? o.Num("g")) is not { } green || (o.Num("blue") ?? o.Num("b")) is not { } blue) return null;
        return new(Part(red), Part(green), Part(blue), Part(o.Num("alpha") ?? o.Num("a") ?? 1));

        static double Part(double value) => Math.Clamp(value > 1 ? value / 255 : value, 0, 1);
    }

    public static IReadOnlyList<ProPresenterTimer> Timers(JsonNode? reply)
    {
        var root = At(reply, "timers") ?? At(reply, "data") ?? reply;
        var items = root is JsonArray list ? list.OfType<JsonObject>() : root is JsonObject keyed ? keyed.OrderBy(k => k.Key, StringComparer.Ordinal).Select(k => k.Value).OfType<JsonObject>() : [];
        return [.. items.Select(t => (Id: First(t, "id.uuid", "uuid", "id"), Name: First(t, "id.name", "name", "label"),
                Time: First(t, "time", "current_time", "currentTime", "remaining"), State: First(t, "state", "status")))
            .Where(t => t.Id is not null || t.Name is not null || t.Time is not null)
            .Select(t => new ProPresenterTimer(t.Id ?? t.Name ?? "", t.Name, t.Time, t.State))];
    }

    /// <summary>The text itself, or null when nothing is up.</summary>
    public static string? Message(JsonNode? reply) =>
        (Text(reply) is { } plain ? plain.Trim() is { Length: > 0 } t && t != "null" ? t : null : null)
        ?? First(reply, [.. from place in new[] { "", "data.", "message.", "stage.", "stageMessage.", "current." } from key in new[] { "message", "text", "value", "content" } select place + key]);

    /// <summary>The message the audience can see now, from the list of every saved one.</summary>
    public static string? ActiveMessage(JsonNode? reply) => Active(reply).Text;

    public static (string? Name, string? Text) Active(JsonNode? reply) => (reply as JsonArray ?? At(reply, "messages") as JsonArray ?? []).OfType<JsonObject>()
        .Where(m => m.Bool("is_active") == true && m.Bool("visible_on_network") != false).Select(m => (First(m, "id.name", "name"), First(m, "message"))).FirstOrDefault(m => m.Item2 is not null);

    public static int? PlaylistItem(JsonNode? reply) =>
        new[] { "presentation.playlist_item.id.index", "presentation.playlist_item.index", "playlist_item.id.index", "playlist_item.index", "presentation.item.index", "item.index", "presentation.index" }
            .Select(p => Json.Num(At(reply, p))).FirstOrDefault(n => n is not null) is { } index ? (int)index : null;

    /// <summary>The slide with this id, or the only one with this text, for versions that don't give a position.</summary>
    public static int? Find(IReadOnlyList<ProPresenterGroup> groups, string? id, string? text)
    {
        foreach (var group in groups)
            for (int i = 0; i < group.Ids.Count; i++)
                if (id is not null && group.Ids[i] == id) return group.First + i;
        string wanted = Plain(text);
        if (wanted.Length == 0) return null;
        // Repeated choruses match more than once, and guessing between them would name the wrong slide.
        var matches = groups.SelectMany(g => g.Texts.Select((t, i) => (t, At: g.First + i))).Where(s => Plain(s.t) == wanted).Take(2).ToList();
        return matches.Count == 1 ? matches[0].At : null;

        static string Plain(string? s) => string.Join(' ', (s ?? "").ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
    }
}

/// <summary>Talks to one ProPresenter: over the web, or as lines over TCP for the versions and setups that only offer that.</summary>
public sealed class ProPresenterClient(Endpoint endpoint, string password, string transport, GearNetwork network)
{
    private static readonly TimeSpan Limit = TimeSpan.FromSeconds(2);
    private bool usesLines = transport == "tcp";

    public Endpoint Endpoint => endpoint;

    public async Task<JsonNode?> Get(string path, CancellationToken stop)
    {
        if (usesLines) return await Lines("GET", path, stop);
        try { return await Web(path, stop); }
        catch (GearException e) when (!e.Answered && transport == "auto")
        {
            JsonNode? reply;
            // When neither works, the first reason is the useful one.
            try { reply = await Lines("GET", path, stop); }
            catch (GearException) { throw e; }
            usesLines = true;
            return reply;
        }
    }

    /// <summary>Asks ProPresenter to do something, such as go to the next slide.</summary>
    public async Task Do(string path, CancellationToken stop, string method = "GET", JsonNode? body = null)
    {
        if (usesLines) await Lines(method, path, stop, body);
        else await network.Send(new HttpMethod(method), endpoint, path, Limit, stop, body, Password);
    }

    public Task<byte[]> Picture(string path, CancellationToken stop) => network.Send(HttpMethod.Get, endpoint, path, Limit, stop, null, Password);

    private Task<JsonNode?> Web(string path, CancellationToken stop) => network.GetJson(endpoint, path, Limit, stop, Password);

    private void Password(System.Net.Http.Headers.HttpRequestHeaders headers)
    {
        if (password.Length > 0) headers.TryAddWithoutValidation("X-ProPresenter-Password", password);
    }

    private async Task<JsonNode?> Lines(string method, string path, CancellationToken stop, JsonNode? body = null)
    {
        var request = new JsonObject { ["url"] = path.TrimStart('/'), ["method"] = method, ["chunked"] = false };
        if (body is not null) request["body"] = body.DeepClone();
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(Limit);
        try
        {
            using var stream = await network.OpenTcp(endpoint, limited.Token);
            await stream.WriteAsync(Encoding.UTF8.GetBytes(request.ToJsonString() + "\r\n"), limited.Token);
            using var reader = new StreamReader(stream, Encoding.UTF8);
            string? line = await reader.ReadLineAsync(limited.Token);
            while (line is { Length: 0 }) line = await reader.ReadLineAsync(limited.Token);
            var reply = line is null ? null : JsonNode.Parse(line);
            if (reply is JsonObject o && o.Str("error") is { } error) throw new GearException(error, true);
            // The answer comes wrapped with the address it's for.
            return reply is JsonObject wrapped && wrapped["url"] is not null && wrapped.ContainsKey("data") ? wrapped["data"] : reply;
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new GearException("The request timed out."); }
        catch (Exception e) when (e is IOException or SocketException) { throw new GearException(GearNetwork.Reason(e)); }
        catch (JsonException) { throw new GearException("It answered with something Relay can't read."); }
    }
}

/// <summary>Follows one ProPresenter for the tiles showing the same thing from it. Made and used on one thread.</summary>
public sealed class ProPresenterMonitor : IDisposable
{
    public readonly record struct Key(Endpoint Endpoint, string Password, string Transport, ProPresenterFeed Feed, double Interval);

    private static readonly int[] Backoff = [2, 5, 10, 20, 30];
    private readonly Key key;
    private readonly GearNetwork network;
    private readonly ProPresenterClient client;
    private readonly CancellationTokenSource stop = new();
    private (int? Item, int? Slide, int? Next, string? Name) pictured;
    private int failures;

    public ProPresenterState State { get; private set; } = new();
    public DateTimeOffset? SucceededAt { get; private set; }

    /// <summary>Why the last try failed, or null.</summary>
    public string? Error { get; private set; }

    /// <summary>When the message on screen arrived. Null when there's none.</summary>
    public DateTimeOffset? MessageAt { get; private set; }

    public ProPresenterMonitor(Key key, GearNetwork network)
    {
        (this.key, this.network) = (key, network);
        client = new(key.Endpoint, key.Password, key.Transport, network);
        _ = Poll();
    }

    /// <summary>Four missed polls, and never under 5 seconds.</summary>
    public TimeSpan StaleAfter => TimeSpan.FromSeconds(Math.Max(5, 4 * key.Interval));

    private async Task Poll()
    {
        while (!stop.IsCancellationRequested)
        {
            var wait = TimeSpan.FromSeconds(Math.Max(0.1, key.Interval));
            try
            {
                var read = await Read();
                if (key.Feed is ProPresenterFeed.Stage or ProPresenterFeed.Audience)
                {
                    if (read.Message is null) MessageAt = null;
                    else if (read.Message != State.Message) MessageAt = network.Now();
                }
                (State, SucceededAt, Error, failures) = (read, network.Now(), null, 0);
            }
            catch (OperationCanceledException) { return; }
            catch (GearException e)
            {
                Error = e.Message;
                if (!e.Answered)
                {
                    // An old slide must never pass as the current one.
                    (State, pictured) = (new(), default);
                    wait = TimeSpan.FromSeconds(Backoff[Math.Min(failures++, Backoff.Length - 1)]);
                }
            }
            await network.Wait(wait, stop.Token);
        }
    }

    private Task<JsonNode?> Get(string path) => client.Get(path, stop.Token);

    /// <summary>Nothing when this version of ProPresenter doesn't have it.</summary>
    private async Task<JsonNode?> Try(string path)
    {
        try { return await Get(path); }
        catch (GearException e) when (e.Answered) { return null; }
    }

    private async Task<ProPresenterState> Read()
    {
        switch (key.Feed)
        {
            case ProPresenterFeed.Timers:
                return new() { Timers = ProPresenterReply.Timers(await Get("/v1/timers/current")) };
            case ProPresenterFeed.Video:
                return new(Text: ProPresenterReply.Message(await Get("/v1/timer/video_countdown")));
            case ProPresenterFeed.Stage:
                return new() { Message = ProPresenterReply.Message(await Get("/v1/stage/message")) };
            case ProPresenterFeed.Audience:
                var (name, text) = ProPresenterReply.Active(await Get("/v1/messages"));
                return new() { Message = text, MessageName = name };
        }

        // With nothing live, some versions answer these with an error and no words.
        var status = await Try("/v1/status/slide");
        var active = await Try("/v1/presentation/active?chunked=false");
        int? index = ProPresenterReply.SlideIndex(await Try("/v1/presentation/slide_index"));
        var groups = ProPresenterReply.Groups(active);
        int? total = groups.Count > 0 ? groups[^1].End : null;
        // With an arrangement, some versions count through the whole song while listing only the arrangement's slides.
        if (index is { } at && total is { } count && at >= count) index = at % count;
        var slides = ProPresenterReply.Slides(status);
        index ??= ProPresenterReply.Find(groups, ProPresenterReply.SlideId((status as JsonObject)?["current"]), slides.Text);
        var state = slides with { Presentation = ProPresenterReply.PresentationName(active), Slide = index, Total = total, Groups = groups };
        return key.Feed == ProPresenterFeed.SlidesWithPictures ? await WithPictures(state) : state;
    }

    private async Task<ProPresenterState> WithPictures(ProPresenterState state)
    {
        int? item = ProPresenterReply.PlaylistItem(await Try("/v1/playlist/active"));
        var wanted = (item, state.Slide, state.NextSlide, state.Presentation);
        if (wanted == pictured) return state with { Picture = State.Picture, NextPicture = State.NextPicture };
        async Task<byte[]?> Load(int? slide)
        {
            if (item is null || slide is null) return null;
            try { return await client.Picture($"/v1/playlist/active/presentation/{item}/thumbnail/{slide}?quality=400", stop.Token); }
            catch (GearException) { return null; }
        }
        state = state with { Picture = await Load(state.Slide), NextPicture = await Load(state.NextSlide) };
        // One that didn't load is tried again on the next pass.
        if ((state.Picture is not null || state.Slide is null) && (state.NextPicture is not null || state.NextSlide is null)) pictured = wanted;
        return state;
    }

    public void Dispose() => stop.Cancel();
}
