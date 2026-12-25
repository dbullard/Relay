using System.Globalization;
using System.Net.Http.Headers;
using System.Text.Json;
using System.Text.Json.Nodes;
using Relay.Core.Gear;

namespace Relay.Core.Online;

public enum YouTubeLive { Offline, Starting, Live, Ended }
public enum YouTubeHealth { Unknown, Good, Warning, Issue }

/// <summary>A broadcast to choose from. <see cref="State"/> is "Live" or "Ready".</summary>
public sealed record YouTubeBroadcast(string Id, string Title, string State, DateTimeOffset? Starts, string? StreamId)
{
    public string Label(CultureInfo culture) =>
        $"{Title} • {State}" + (Starts is { } at ? $" • {at.LocalDateTime.ToString("d", culture)} {at.LocalDateTime.ToString("t", culture)}" : "");
}

/// <summary>How a broadcast is doing.</summary>
public sealed record YouTubeStatus(string Id, string Title, YouTubeLive Live, int? Viewers, YouTubeHealth Health, string? Summary, DateTimeOffset At)
{
    public string Url => $"https://www.youtube.com/watch?v={Id}";
}

/// <summary>Reads the signed-in person's own live broadcasts.</summary>
public sealed class YouTubeClient(HttpClient http, OnlineAccount account)
{
    private const string Api = "https://www.googleapis.com/youtube/v3/";

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;

    public async Task<string?> Channel() => Items(await Get("channels?part=snippet&mine=true&maxResults=1")).FirstOrDefault()?.Obj("snippet")?.Str("title");

    /// <summary>The broadcasts that aren't over: live ones first, then by start.</summary>
    public async Task<IReadOnlyList<YouTubeBroadcast>> Broadcasts() =>
    [
        .. from item in Items(await Get("liveBroadcasts?part=id%2Csnippet%2Cstatus%2CcontentDetails&mine=true&broadcastType=all&maxResults=50"))
           let state = item.Obj("status")?.Str("lifeCycleStatus")?.ToLowerInvariant() switch
           {
               "live" or "livestarting" or "teststarting" or "testing" => "Live", "ready" or "created" => "Ready", _ => null,
           }
           where state is not null && item.Str("id") is not null
           let broadcast = new YouTubeBroadcast(item.Str("id")!, item.Obj("snippet")?.Str("title") ?? "", state,
               DateTimeOffset.TryParse(item.Obj("snippet")?.Str("scheduledStartTime"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var at) ? at : null,
               item.Obj("contentDetails")?.Str("boundStreamId"))
           orderby state == "Live" ? 0 : 1, broadcast.Starts ?? DateTimeOffset.MaxValue, broadcast.Title
           select broadcast,
    ];

    public async Task<YouTubeStatus> Status(string id)
    {
        string escaped = Uri.EscapeDataString(id);
        var broadcast = Items(await Get($"liveBroadcasts?part=id%2Csnippet%2Cstatus%2CcontentDetails&id={escaped}")).FirstOrDefault()
            ?? throw new OnlineException("The selected YouTube broadcast could not be found.");
        var video = Items(await Get($"videos?part=liveStreamingDetails&id={escaped}")).FirstOrDefault();
        JsonObject? health = null;
        if (broadcast.Obj("contentDetails")?.Str("boundStreamId") is { Length: > 0 } stream)
            health = Items(await Get($"liveStreams?part=status&id={Uri.EscapeDataString(stream)}")).FirstOrDefault()?.Obj("status")?.Obj("healthStatus");
        return new(id, broadcast.Obj("snippet")?.Str("title") ?? "",
            broadcast.Obj("status")?.Str("lifeCycleStatus")?.ToLowerInvariant() switch
            {
                "live" or "testing" => YouTubeLive.Live, "livestarting" or "teststarting" => YouTubeLive.Starting, "complete" => YouTubeLive.Ended, _ => YouTubeLive.Offline,
            },
            int.TryParse(video?.Obj("liveStreamingDetails")?.Str("concurrentViewers"), CultureInfo.InvariantCulture, out int viewers) ? viewers : null,
            health?.Str("status")?.ToLowerInvariant() switch
            {
                "good" => YouTubeHealth.Good, "ok" => YouTubeHealth.Warning, "bad" or "no_data" or "nodata" => YouTubeHealth.Issue, _ => YouTubeHealth.Unknown,
            }, Summary(health), Now());
    }

    private static string? Summary(JsonObject? health)
    {
        if (health?.Arr("configurationIssues")?.OfType<JsonObject>().FirstOrDefault() is { } issue
            && string.Join(" • ", new[] { issue.Str("description"), issue.Str("reason") }.Select(s => s?.Trim()).Where(s => !string.IsNullOrEmpty(s))) is { Length: > 0 } words) return words;
        return health?.Str("status")?.Trim() is { Length: > 0 } status ? CultureInfo.InvariantCulture.TextInfo.ToTitleCase(status.Replace('_', ' ').ToLowerInvariant()) : null;
    }

    private static IEnumerable<JsonObject> Items(JsonObject answer) => answer.Arr("items")?.OfType<JsonObject>() ?? [];

    private async Task<JsonObject> Get(string path)
    {
        string? refused = null;
        while (true)
        {
            string token = await account.AccessToken(refused);
            using var request = new HttpRequestMessage(HttpMethod.Get, Api + path);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            try
            {
                using var response = await http.SendAsync(request);
                if ((int)response.StatusCode == 401)
                {
                    if (refused is not null) throw new OnlineException("The saved YouTube login is no longer valid. Reconnect the account.", 401);
                    refused = token;
                    continue;
                }
                JsonObject? json = null;
                try { json = JsonNode.Parse(await response.Content.ReadAsStringAsync()) as JsonObject; }
                catch (JsonException) { }
                if (!response.IsSuccessStatusCode)
                    throw new OnlineException(json?.Obj("error")?.Arr("errors")?.OfType<JsonObject>().FirstOrDefault()?.Str("message") ?? json?.Obj("error")?.Str("message")
                        ?? $"YouTube answered with error {(int)response.StatusCode}.", (int)response.StatusCode);
                return json ?? throw new OnlineException("YouTube returned an unexpected response.");
            }
            catch (Exception e) when (e is HttpRequestException or IOException or TaskCanceledException) { throw new OnlineException("Can't reach YouTube", 0); }
        }
    }
}

/// <summary>Follows one broadcast for every tile that shows it.</summary>
public sealed class YouTubeMonitor : IDisposable
{
    private readonly CancellationTokenSource stop = new();

    /// <summary>The last answer, kept while later ones fail.</summary>
    public YouTubeStatus? Status { get; private set; }
    public string? Error { get; private set; }

    public YouTubeMonitor(YouTubeClient client, string broadcast, double seconds, Func<TimeSpan, CancellationToken, Task> wait) => _ = Follow(client, broadcast, seconds, wait);

    private async Task Follow(YouTubeClient client, string broadcast, double seconds, Func<TimeSpan, CancellationToken, Task> wait)
    {
        while (!stop.IsCancellationRequested)
        {
            try { (Status, Error) = (await client.Status(broadcast), null); }
            catch (OnlineException e) { Error = e.Message; }
            await wait(TimeSpan.FromSeconds(seconds), stop.Token);
        }
    }

    public void Dispose() => stop.Cancel();
}
