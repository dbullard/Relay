using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Relay.Core;

namespace Relay.Tests;

/// <summary>Answers like Planning Center for one made-up church. Nothing in these tests reaches the network.</summary>
public sealed class FakePlanningCenter : HttpMessageHandler
{
    public static readonly PcoLocale Chicago = new(TimeZoneInfo.FindSystemTimeZoneById("America/Chicago"), CultureInfo.GetCultureInfo("en-US"));
    public static readonly DateTimeOffset First = new(2026, 12, 6, 15, 0, 0, TimeSpan.Zero), Second = First.AddMinutes(90);

    /// <summary>Path and query of every request, in order.</summary>
    public List<string> Requests { get; } = [];
    public List<string> Forms { get; } = [];
    public List<HttpMethod> Methods { get; } = [];

    /// <summary>Answers a request before the usual ones; null leaves it to them.</summary>
    public Func<HttpRequestMessage, HttpResponseMessage?> Before { get; set; } = _ => null;

    /// <summary>The LIVE item, or null while nobody runs it.</summary>
    public string? LiveItem { get; set; }
    public DateTimeOffset LiveStarted { get; set; } = First.AddMinutes(8);

    /// <summary>What a tab saves about plan 100.</summary>
    public static async Task<Dictionary<string, JsonNode?>> LoadPlan(string times, PcoClient? client = null)
    {
        if (client is null)
        {
            var http = new HttpClient(new FakePlanningCenter());
            client = new(http, new(http, new MemoryPcoTokenStore(new("a", "b", DateTimeOffset.MaxValue)), () => "app")) { Wait = (_, _) => Task.CompletedTask };
        }
        var plan = await client.PlanItems("10", "100");
        var members = await client.Members("10", "100");
        var ids = PcoTime.Ids(PcoTime.From(plan.Times, Chicago), times);
        return PcoSnapshot.Fields("10", "100", times, plan, members, await client.Leaders("10", plan, members, ids), await client.TeamPositions("10"), Chicago);
    }

    public static HttpResponseMessage Json(string body, HttpStatusCode status = HttpStatusCode.OK) =>
        new(status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };

    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken stop)
    {
        string path = request.RequestUri!.AbsolutePath;
        string? form = request.Content is null ? null : await request.Content.ReadAsStringAsync(stop);
        lock (Requests)
        {
            Requests.Add(request.RequestUri.PathAndQuery);
            Methods.Add(request.Method);
            if (form is not null) Forms.Add(form);
        }
        if (Before(request) is { } own) return own;
        const string plan = "/services/v2/service_types/10/plans/";
        string? body = path switch
        {
            "/oauth/token" => """{"access_token":"fresh","refresh_token":"next","expires_in":7200}""",
            "/people/v2/me" => """{"data":{"type":"Person","id":"1","attributes":{"name":"Alex Kim"}}}""",
            "/people/v2/people" => People(Uri.UnescapeDataString(request.RequestUri.Query)),
            "/services/v2/service_types" => List(
                [Resource("ServiceType", "10", new() { ["name"] = "Sunday Morning" }, ("parent", "Folder", "1")),
                 Resource("ServiceType", "11", new() { ["name"] = "Youth" }, ("parent", "Folder", "2"))],
                [Resource("Folder", "1", new() { ["name"] = "Main Campus" }), Resource("Folder", "2", new() { ["name"] = "Students" })]),
            "/services/v2/service_types/10/plans" => List(
                [Resource("Plan", "100", new() { ["title"] = "Advent Week 2", ["sort_date"] = "2026-12-06T15:00:00Z" }),
                 Resource("Plan", "101", new() { ["title"] = "Advent Week 3", ["sort_date"] = "2026-12-13T15:00:00Z" })]),
            "/services/v2/service_types/11/plans" => List([Resource("Plan", "200", new() { ["title"] = null, ["sort_date"] = "2026-12-09T00:00:00Z" })]),
            "/services/v2/service_types/10/teams" => List([Resource("Team", "5", new() { ["name"] = "Band" }), Resource("Team", "6", new() { ["name"] = "Production" })]),
            "/services/v2/service_types/10/team_positions" => List(
                [Resource("TeamPosition", "50", new() { ["name"] = "Drums", ["sequence"] = 2 }, ("team", "Team", "5")),
                 Resource("TeamPosition", "51", new() { ["name"] = "Vocals", ["sequence"] = 1 }, ("team", "Team", "5"))],
                [Resource("Team", "5", new() { ["name"] = "Band" })]),
            "/services/v2/service_types/10/team_positions/51" => One(Resource("TeamPosition", "51", new() { ["name"] = "Vocals" }, ("team", "Team", "5")),
                [Resource("Team", "5", new() { ["name"] = "Band" })]),
            _ when path is plan + "100/items" or plan + "101/items" => Items(),
            _ when path is plan + "100/plan_times" or plan + "101/plan_times" => Times(path.Contains("101") ? 7 : 0),
            _ when path is plan + "100/team_members" or plan + "101/team_members" => Members(),
            _ when path is plan + "100/live" or plan + "101/live" => Live(),
            _ => null,
        };
        return body is null ? Json("""{"errors":[]}""", HttpStatusCode.NotFound) : Json(body);
    }

    private static JsonObject Resource(string type, string id, JsonObject attributes, params (string Name, string Type, string? Id)[] related) => new()
    {
        ["type"] = type, ["id"] = id, ["attributes"] = attributes,
        ["relationships"] = new JsonObject(related.Select(r => KeyValuePair.Create(r.Name,
            (JsonNode?)new JsonObject { ["data"] = r.Id is null ? null : new JsonObject { ["type"] = r.Type, ["id"] = r.Id } }))),
    };

    private static string List(JsonNode[] data, JsonNode[]? included = null) =>
        new JsonObject { ["data"] = new JsonArray(data), ["included"] = new JsonArray(included ?? []) }.ToJsonString();

    private static string One(JsonNode data, JsonNode[] included) => new JsonObject { ["data"] = data, ["included"] = new JsonArray(included) }.ToJsonString();

    // Id, title, type, seconds, key, description, whether it's only in the first service.
    private static readonly (string Id, string Title, string Type, int Length, string? Key, string? Note, bool FirstOnly)[] Plan =
    [
        ("h0", "Pre-Service", "header", 0, null, null, false), ("i0", "Countdown Video", "media", 300, null, null, false),
        ("h1", "Worship", "header", 0, null, null, false), ("i1", "Opening Song", "song", 312, "G", null, false),
        ("i2", "Welcome", "item", 180, null, "Host greets the room and online guests", false), ("i3", "Second Song", "song", 280, "D", null, false),
        ("i4", "Baptism", "item", 240, null, null, true), ("h2", "Message", "header", 0, null, null, false),
        ("i5", "Message", "item", 1920, null, "Slides on the side screens", false), ("i6", "Closing Song", "song", 265, "A", null, false),
    ];

    private static string Items()
    {
        var included = new List<JsonNode>
        {
            Resource("Song", "s1", new() { ["title"] = "Opening Song", ["ccli_number"] = 1234567, ["author"] = "J. Writer" }),
            Resource("Arrangement", "a1", new() { ["name"] = "Default", ["bpm"] = 128.0, ["meter"] = "4/4", ["sequence_short"] = new JsonArray("V1", "C", "V2", "C") }),
            Resource("ItemNote", "n1", new() { ["category_name"] = "Lighting", ["content"] = "Slow fade up" }, ("item", "Item", "i1")),
            Resource("ItemNote", "n2", new() { ["category_name"] = "Audio", ["content"] = "Click in ears" }, ("item", "Item", "i1")),
            Resource("ItemAssignment", "x1", new() { ["assignable_type"] = "Person" }, ("assignable", "Person", "p1"), ("item", "Item", "i2")),
            Resource("ItemAssignment", "x2", new() { ["assignable_type"] = "TeamPosition" }, ("assignable", "TeamPosition", "51"), ("item", "Item", "i1")),
        };
        foreach (var i in Plan.Where(i => i.Type != "header"))
            foreach (string time in i.FirstOnly ? new[] { "t1" } : ["t1", "t2"])
                included.Add(Resource("ItemTime", $"{i.Id}-{time}", new() { ["exclude"] = false }, ("item", "Item", i.Id), ("plan_time", "PlanTime", time)));
        return List([.. Plan.Select(i => Resource("Item", i.Id, new()
        {
            ["title"] = i.Title, ["item_type"] = i.Type, ["length"] = i.Length, ["key_name"] = i.Key, ["description"] = i.Note, ["service_position"] = i.Id == "i0" ? "pre" : "during",
        }, ("song", "Song", i.Id == "i1" ? "s1" : null), ("arrangement", "Arrangement", i.Id == "i1" ? "a1" : null)))], [.. included]);
    }

    private static string Times(int days)
    {
        JsonNode Time(string id, DateTimeOffset at, string type) =>
            Resource("PlanTime", id, new() { ["name"] = null, ["starts_at"] = at.AddDays(days).ToString("yyyy-MM-ddTHH:mm:ssZ"), ["time_type"] = type });
        return List([Time("t1", First, "service"), Time("t2", Second, "service")]);
    }

    private static string People(string query)
    {
        JsonNode Someone(string id, string first, string last, string avatar) =>
            Resource("Person", id, new() { ["name"] = $"{first} {last}", ["first_name"] = first, ["last_name"] = last, ["avatar"] = avatar });
        const string none = "https://avatars.planningcenteronline.com/uploads/initials/";
        return List(
        [
            .. new[]
            {
                Someone("p2", "Robin", "Cruz", "https://avatars.planningcenteronline.com/uploads/person/2/photo.jpg"),
                Someone("p7", "Alex", "Smith", none + "AS.png"), Someone("p8", "Alex", "Smith", none + "AS.png"), Someone("p9", "Alexander", "Smith", none + "AS.png"),
            }.Where(p => query.Contains("search_name]=" + ((JsonObject)p).Obj("attributes")!.Str("first_name")![..4], StringComparison.OrdinalIgnoreCase)),
        ]);
    }

    private static string Members()
    {
        JsonNode Member(string id, string name, string position, string person, string team, string status) => Resource("PlanPerson", id,
            new() { ["name"] = name, ["team_position_name"] = position, ["status"] = status }, ("person", "Person", person), ("team", "Team", team));
        return List(
            [Member("m1", "Sam Lee", "Host", "p1", "6", "C"), Member("m2", "Robin Cruz", "Vocals", "p2", "5", "C"), Member("m3", "Jo Park", "Vocals", "p3", "5", "U"),
             Member("m4", "Kit Moss", "Vocals", "p4", "5", "D")],
            [Resource("Team", "5", new() { ["name"] = "Band" }), Resource("Team", "6", new() { ["name"] = "Production" })]);
    }

    private string Live()
    {
        if (LiveItem is not { } item) return """{"data":{"type":"Live","id":"100","relationships":{"current_item_time":{"data":null}}}}""";
        return One(Resource("Live", "100", [], ("current_item_time", "ItemTime", "now"), ("controller", "Person", "p9")),
        [
            Resource("ItemTime", "now", new() { ["live_start_at"] = LiveStarted.ToString("yyyy-MM-ddTHH:mm:ssZ") }, ("item", "Item", item), ("plan_time", "PlanTime", "t1")),
            Resource("Person", "p9", new() { ["full_name"] = "Robin Cruz" }),
        ]);
    }
}
