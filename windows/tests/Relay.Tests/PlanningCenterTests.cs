using System.Net;
using System.Net.Http.Headers;
using System.Text.Json.Nodes;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

public class PlanningCenterTests
{
    private static readonly DateTimeOffset Now = FakePlanningCenter.First;
    private static readonly PcoLocale Chicago = FakePlanningCenter.Chicago;
    private const string Nine = "9:00\u202FAM", TenThirty = "10:30\u202FAM";

    private readonly FakePlanningCenter fake = new();
    private readonly List<TimeSpan> waits = [];

    private PcoAuth Auth(MemoryPcoTokenStore store, string id = "my-app") => new(new HttpClient(fake), store, () => id) { Now = () => Now };
    private static MemoryPcoTokenStore SignedIn(double hours = 1) => new(new PcoTokens("good", "again", Now.AddHours(hours)));

    private PcoClient Client(MemoryPcoTokenStore? store = null) => new(new HttpClient(fake), Auth(store ?? SignedIn()))
    {
        Now = () => Now,
        Wait = (time, _) => { waits.Add(time); return Task.CompletedTask; },
    };

    // Signing in

    [Fact]
    public async Task Sign_in_uses_PKCE_and_no_secret()
    {
        var store = new MemoryPcoTokenStore();
        var auth = Auth(store);
        var query = System.Web.HttpUtility.ParseQueryString(auth.Begin().Query);
        Assert.Equal(("my-app", "S256", "app.relay.pco://oauth/callback"), (query["client_id"], query["code_challenge_method"], query["redirect_uri"]));

        Assert.False(await auth.Finish("app.relay.pco://oauth/callback?code=stolen&state=someone-else", TestContext.Current.CancellationToken));
        Assert.Empty(fake.Forms);
        Assert.True(await auth.Finish($"app.relay.pco://oauth/callback?code=abc&state={query["state"]}", TestContext.Current.CancellationToken));

        var sent = System.Web.HttpUtility.ParseQueryString(Assert.Single(fake.Forms));
        Assert.Equal("abc", sent["code"]);
        Assert.Null(sent["client_secret"]);
        string challenge = Convert.ToBase64String(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.ASCII.GetBytes(sent["code_verifier"]!)));
        Assert.Equal(challenge.TrimEnd('=').Replace('+', '-').Replace('/', '_'), query["code_challenge"]);
        Assert.Equal(new PcoTokens("fresh", "next", Now.AddHours(2)), store.Load());
        Assert.False(await auth.Finish($"app.relay.pco://oauth/callback?code=abc&state={query["state"]}", TestContext.Current.CancellationToken));
    }

    [Fact]
    public async Task Refused_or_unconfigured_sign_ins_say_why()
    {
        var store = new MemoryPcoTokenStore();
        Assert.Equal(PcoAuth.NotConfigured, Assert.Throws<PcoException>(() => Auth(store, " ").Begin()).Message);
        var auth = Auth(store);
        auth.Begin();
        var error = await Assert.ThrowsAsync<PcoException>(() => auth.Finish("app.relay.pco://oauth/callback?error=access_denied", TestContext.Current.CancellationToken));
        Assert.Equal("Sign-in canceled.", error.Message);
        Assert.Null(store.Load());
    }

    [Fact]
    public async Task Everyone_shares_one_token_refresh()
    {
        var store = SignedIn(0.05);
        var auth = Auth(store);
        var tokens = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => auth.AccessToken()));
        Assert.All(tokens, t => Assert.Equal("fresh", t));
        Assert.Contains("refresh_token=again", Assert.Single(fake.Forms));
        Assert.Equal("next", store.Load()!.Refresh);
    }

    [Fact]
    public async Task A_refused_refresh_asks_for_a_new_sign_in_and_an_offline_one_keeps_it()
    {
        var store = SignedIn(-1);
        fake.Before = _ => throw new HttpRequestException("offline");
        Assert.Equal(0, (await Assert.ThrowsAsync<PcoException>(() => Auth(store).AccessToken())).Status);
        Assert.NotNull(store.Load());
        fake.Before = _ => FakePlanningCenter.Json("""{"error":"invalid_grant"}""", HttpStatusCode.BadRequest);
        var error = await Assert.ThrowsAsync<PcoException>(() => Auth(store).AccessToken());
        Assert.Equal((401, PcoException.SignInExpired), (error.Status, error.Message));
    }

    [Fact]
    public async Task The_browser_comes_back_through_a_second_copy_of_Relay()
    {
        string pipe = "relay-test-" + Guid.NewGuid().ToString("N");
        var waiting = SignInCallback.Receive(TestContext.Current.CancellationToken, pipe);
        Assert.True(await Task.Run(() => SignInCallback.Send("app.relay.pco://oauth/callback?code=1&state=2", pipe), TestContext.Current.CancellationToken));
        Assert.Equal("app.relay.pco://oauth/callback?code=1&state=2", await waiting);
    }

    // Requests

    [Fact]
    public async Task A_refused_token_is_renewed_once()
    {
        fake.Before = r => r.Headers.Authorization?.Parameter == "good" ? new HttpResponseMessage(HttpStatusCode.Unauthorized) : null;
        Assert.Equal("Alex Kim", await Client().AccountName(TestContext.Current.CancellationToken));
        Assert.Equal(3, fake.Requests.Count);

        fake.Before = r => r.Method == HttpMethod.Get ? new HttpResponseMessage(HttpStatusCode.Unauthorized) : null;
        Assert.Equal(401, (await Assert.ThrowsAsync<PcoException>(() => Client().AccountName(TestContext.Current.CancellationToken))).Status);
    }

    [Fact]
    public async Task Waits_as_long_as_Planning_Center_asks()
    {
        int limited = 1;
        fake.Before = _ =>
        {
            if (limited-- <= 0) return null;
            var slow = new HttpResponseMessage(HttpStatusCode.TooManyRequests);
            slow.Headers.RetryAfter = new RetryConditionHeaderValue(TimeSpan.FromSeconds(7));
            return slow;
        };
        Assert.Equal("Alex Kim", await Client().AccountName(TestContext.Current.CancellationToken));
        Assert.Equal([TimeSpan.FromSeconds(7)], waits);
    }

    [Theory]
    [InlineData("100", "20", 0.5)]
    [InlineData("100", "90", 2)]
    [InlineData("100", "100", 20)]
    [InlineData(null, "100", 0.5)]
    public void Slows_down_near_the_limit(string? limit, string count, double seconds)
    {
        var response = new HttpResponseMessage();
        if (limit is not null) response.Headers.Add("X-PCO-API-Request-Rate-Limit", limit);
        response.Headers.Add("X-PCO-API-Request-Rate-Count", count);
        response.Headers.Add("X-PCO-API-Request-Rate-Period", "20 seconds");
        Assert.Equal(seconds, PcoClient.Gap(response).TotalSeconds, 3);
    }

    [Fact]
    public async Task Long_plans_are_read_to_the_end()
    {
        fake.Before = r =>
        {
            if (!r.RequestUri!.AbsolutePath.EndsWith("/items", StringComparison.Ordinal)) return null;
            int from = int.Parse(System.Web.HttpUtility.ParseQueryString(r.RequestUri.Query)["offset"]!);
            var data = Enumerable.Range(from, Math.Min(100, 230 - from)).Select(i => (JsonNode)new JsonObject { ["type"] = "Item", ["id"] = $"{i}" });
            return FakePlanningCenter.Json(new JsonObject { ["data"] = new JsonArray([.. data]) }.ToJsonString());
        };
        var plan = await Client().PlanItems("10", "100", TestContext.Current.CancellationToken);
        Assert.Equal(230, plan.Items.Data.Select(i => i.Id).Distinct().Count());
    }

    [Fact]
    public async Task Service_types_are_grouped_by_folder()
    {
        var types = await Client().ServiceTypes(TestContext.Current.CancellationToken);
        Assert.Equal([new("10", "Sunday Morning", "Main Campus"), new("11", "Youth", "Students")], types);
    }

    // What a tab saves

    private Task<Dictionary<string, JsonNode?>> Load(string times) => FakePlanningCenter.LoadPlan(times, Client());

    [Fact]
    public async Task A_plan_is_saved_the_way_the_Mac_saves_it()
    {
        var fields = await Load($"{Nine}||{TenThirty}");
        var rows = ((JsonArray)fields["pcoCachedRundownRows"]!).OfType<JsonObject>().ToList();
        Assert.Equal(10, rows.Count);
        Assert.Equal($"pco-rundown-v2|10|100|{Nine}||{TenThirty}", (string?)fields["pcoSnapshotKey"]);

        var song = rows.Single(r => r.Str("id") == "i1");
        Assert.Equal(("Opening Song", "G", "5:12", "128", "1234567", "V1 C V2 C", "4/4"),
            (song.Str("title"), song.Str("keyText"), song.Str("lengthText"), song.Str("bpmText"), song.Str("ccliText"), song.Str("sequenceText"), song.Str("meterText")));
        Assert.Equal(Nine, song.Obj("timeTextsByLabel")!.Str(Nine));
        Assert.Equal("Audio: Click in ears • Lighting: Slow fade up", song.Str("notesText"));
        // The position resolves to who's scheduled in it, without anyone who declined.
        Assert.Equal("Robin Cruz, Jo Park", song.Str("leaderText"));
        Assert.Equal("Sam Lee", rows.Single(r => r.Str("id") == "i2").Str("leaderText"));
        Assert.Equal((FakePlanningCenter.First - new DateTimeOffset(2001, 1, 1, 0, 0, 0, TimeSpan.Zero)).TotalSeconds, song.Obj("startDatesByLabel")!.Num(Nine));

        // Before the service, counted back from its start.
        Assert.Equal("8:55\u202FAM", rows.Single(r => r.Str("id") == "i0").Obj("timeTextsByLabel")!.Str(Nine));
        Assert.Equal(1, rows.Single(r => r.Str("id") == "i0").Int("order"));
        Assert.False(rows[0].ContainsKey("order"));
        Assert.Equal(["Vocals", "Drums"], ((JsonObject)fields["pcoTeamPositionsByTeamName"]!).Arr("Band")!.Select(n => (string)n!));
        Assert.Equal(2, ((JsonArray)fields["pcoServiceWindows"]!).Count);
    }

    [Fact]
    public async Task Only_the_chosen_service_is_shown()
    {
        // Typed with an ordinary space, as a file from an older Mac has it.
        var rows = ((JsonArray)(await Load("10:30 AM"))["pcoCachedRundownRows"]!).OfType<JsonObject>().ToList();
        Assert.DoesNotContain(rows, r => r.Str("title") == "Baptism");
        // Found by the label the tab has saved.
        Assert.Equal(TenThirty, rows.Single(r => r.Str("id") == "i1").Obj("timeTextsByLabel")!.Str("10:30 AM"));
    }

    [Fact]
    public async Task Loading_a_plan_is_not_an_edit()
    {
        var session = new DashboardSession();
        session.New();
        session.Tab!.Json["serviceTypeID"] = "10";
        session.Tab.Json["planID"] = "100";
        session.Tab.Json["serviceTimeName"] = Nine;
        session.AddTile();
        string key = PcoSnapshot.Key(session.Tab.Json);
        session.Undo();
        Assert.False(session.HasUnsavedChanges);
        Assert.True(session.StorePlan(session.Tab.Id, key, await Load(Nine)));
        Assert.False(session.HasUnsavedChanges);
        Assert.Null(session.UndoName);
        // Redoing an older step keeps the plan that's been loaded since.
        session.Redo();
        Assert.Equal(10, RundownRow.From(session.Tab).Count);

        // An answer for a plan the tab has moved on from is dropped.
        session.Edit("x", () => session.Tab.Json["planID"] = "101");
        Assert.False(session.StorePlan(session.Tab.Id, key, await Load(Nine)));
        Assert.Empty(RundownRow.From(session.Tab));
    }

    // Auto-advance

    [Theory]
    [InlineData(2, 900, "2026-12-09T12:00", "2026-12-07T15:00")]
    [InlineData(2, 900, "2026-12-07T14:59", "2026-11-30T15:00")]
    [InlineData(2, 900, "2026-12-07T15:00", "2026-12-07T15:00")]
    [InlineData(1, 0, "2026-12-12T23:00", "2026-12-06T00:00")]
    public void The_weekly_check_is_the_last_one_due(int weekday, int minutes, string now, string expected) =>
        Assert.Equal(DateTime.Parse(expected), PcoAutoAdvance.Checkpoint(weekday, minutes, DateTime.Parse(now)));

    [Fact]
    public async Task Moves_to_the_next_plan_only_once_this_one_is_past()
    {
        var plans = await Client().Plans("10", TestContext.Current.CancellationToken);
        Assert.Null(PcoAutoAdvance.Next(plans, "100", FakePlanningCenter.First.AddDays(-1)));
        Assert.Equal("101", PcoAutoAdvance.Next(plans, "100", FakePlanningCenter.First.AddDays(1))?.Id);
        Assert.Null(PcoAutoAdvance.Next(plans, "101", FakePlanningCenter.First.AddDays(1)));
        Assert.Null(PcoAutoAdvance.Next(plans, "101", FakePlanningCenter.First.AddDays(30)));
    }

    // LIVE, with the same plan and sums as PCOLiveSessionTests in the Mac app

    private static DateTimeOffset At(string time) => DateTimeOffset.Parse($"2026-12-13T{time}Z");

    private static PcoOutline Outline()
    {
        (string Id, string Title, string Type, int Length, string? Position, bool Excluded)[] items =
        [
            ("pre", "Countdown", "media", 300, "pre", false), ("h1", "Worship", "header", 0, null, false), ("welcome", "Welcome", "item", 120, null, false),
            ("song", "Great Are You", "song", 240, null, false), ("skip", "9:00 only", "item", 60, null, true), ("message", "Message", "item", 1800, null, false),
            ("post", "Walk-out", "media", 180, "post", false),
        ];
        static JsonObject To(string type, string id) => new() { ["data"] = new JsonObject { ["type"] = type, ["id"] = id } };
        var page = new JsonObject
        {
            ["data"] = new JsonArray([.. items.Select(i => new JsonObject
            {
                ["type"] = "Item", ["id"] = i.Id,
                ["attributes"] = new JsonObject { ["title"] = i.Title, ["item_type"] = i.Type, ["length"] = i.Length, ["service_position"] = i.Position },
            })]),
            ["included"] = new JsonArray([.. items.Where(i => i.Type != "header").Select(i => new JsonObject
            {
                ["type"] = "ItemTime", ["id"] = "x" + i.Id, ["attributes"] = new JsonObject { ["exclude"] = i.Excluded },
                ["relationships"] = new JsonObject { ["item"] = To("Item", i.Id), ["plan_time"] = To("PlanTime", "t1") },
            })]),
        };
        return new(new(PcoPage.Parse(page), PcoPage.Parse("""
            {"data":[
              {"type":"PlanTime","id":"t1","attributes":{"name":"10:30 AM","starts_at":"2026-12-13T16:30:00Z","time_type":"service"}},
              {"type":"PlanTime","id":"r1","attributes":{"name":"Rehearsal","starts_at":"2026-12-13T14:00:00Z","time_type":"rehearsal"}}]}
            """)), Chicago);
    }

    private static PcoLiveState Running(string item, string started, string? next = null) => new(item, At(started), "t1", null, next, null);

    [Fact]
    public void Outline_skips_rehearsals_headers_and_excluded_items()
    {
        var time = Assert.Single(Outline().Times);
        Assert.Equal(["pre", "welcome", "song", "message", "post"], time.Items);
        Assert.Equal([At("16:25:00"), At("16:30:00"), At("16:32:00"), At("16:36:00"), At("17:06:00")], time.Items.Select(i => time.Starts[i]));
    }

    [Theory]
    [InlineData("fullItemLength", "16:34:30", 150)]
    [InlineData("fullItemLength", "16:37:12", -12)]
    [InlineData("endItemOnTime", "16:34:00", 120)]
    [InlineData("endServiceOnTime", "16:40:00", -240)]
    public void Countdowns(string mode, string now, int remaining)
    {
        var readout = PcoLiveReadout.At(Running("song", "16:33:00"), Outline(), mode, At(now))!;
        Assert.Equal((remaining, "Great Are You", "Message"), (readout.Remaining, readout.Title, readout.Next?.Title));
    }

    [Fact]
    public void Service_clock_drift_and_odd_items()
    {
        var readout = PcoLiveReadout.At(Running("song", "16:33:00"), Outline(), "fullItemLength", At("16:34:00"))!;
        Assert.Equal(("10:30 AM", 240, 60), (readout.ServiceTime, readout.ServiceElapsed, readout.Drift));
        Assert.Equal("Walk-out", PcoLiveReadout.At(Running("welcome", "16:30:00", "post"), Outline(), "fullItemLength", At("16:31:00"))!.Next?.Title);

        var unknown = PcoLiveReadout.At(new("x", At("16:30:00"), null, 60, null, null), null, "endServiceOnTime", At("16:30:20"))!;
        Assert.Equal(("Item x", 40, null), (unknown.Title, unknown.Remaining, unknown.Drift));
        var header = PcoLiveReadout.At(Running("h1", "16:30:00"), Outline(), "fullItemLength", At("16:31:05"))!;
        Assert.Equal((null, 65), (header.Remaining, header.Elapsed));
        Assert.Null(PcoLiveReadout.At(new(null, null, null, null, null, "Sam"), Outline(), "fullItemLength", Now));
    }

    [Theory]
    [InlineData(245, "4:05")]
    [InlineData(0, "0:00")]
    [InlineData(3723, "1:02:03")]
    [InlineData(-12, "+0:12")]
    public void Countdown_text(int seconds, string text) => Assert.Equal(text, PcoLiveReadout.Format(seconds));

    [Fact]
    public void A_stopped_LIVE_is_not_running_whatever_is_left_over()
    {
        var state = PcoLiveState.From(PcoPage.Parse("""
            {"data":{"type":"Live","id":"77","relationships":{"current_item_time":{"data":null},"next_item_time":{"data":{"type":"ItemTime","id":"502"}}}},
             "included":[{"type":"ItemTime","id":"502","attributes":{},"relationships":{"item":{"data":{"type":"Item","id":"message"}}}}]}
            """));
        Assert.Equal((false, null), (state.IsRunning, state.NextId));
        Assert.False(PcoLiveState.From(PcoPage.Parse("{}")).IsRunning);
    }

    [Fact]
    public async Task Tiles_share_one_check_of_LIVE_at_the_fastest_rate_asked_for()
    {
        int states = 0, outlines = 0;
        PcoLiveState? answer = Running("song", "16:33:00");
        var live = new PcoLiveStatus((_, _, _) => { states++; return answer is null ? throw new PcoException(404, "x") : Task.FromResult(answer); },
            (_, _, _) => { outlines++; return Task.FromResult(Outline()); })
        { Now = () => Now, Wait = (_, stop) => Task.Delay(Timeout.Infinite, stop) };
        var slow = live.Follow("10", "100", 10);
        var fast = live.Follow("10", "100", 3);
        Assert.Equal((1, 1), (states, outlines));
        var follow = live.Get("10", "100")!;
        Assert.Equal(3, await live.Poll("10", "100", follow));
        Assert.Equal((2, 1, "song"), (states, outlines, follow.CurrentItem));

        answer = new(null, null, null, null, null, null);
        Assert.Equal(PcoLiveStatus.Idle, await live.Poll("10", "100", follow));
        // A mark that can't be trusted isn't shown.
        answer = null;
        Assert.Equal(PcoLiveStatus.AfterFailure, await live.Poll("10", "100", follow));
        Assert.Equal((null, "Planning Center has no LIVE for this plan."), (follow.CurrentItem, follow.Error));

        fast.Dispose();
        fast.Dispose();
        Assert.NotNull(live.Get("10", "100"));
        slow.Dispose();
        Assert.Null(live.Get("10", "100"));
    }

    [Fact]
    public async Task Relay_only_ever_reads()
    {
        fake.LiveItem = "i1";
        var client = Client();
        await client.Live("10", "100", TestContext.Current.CancellationToken);
        await Load(Nine);
        Assert.All(fake.Methods, m => Assert.Equal(HttpMethod.Get, m));
    }

    // Fitting a tile, with the widths PCORundownFitTests expects of the Mac app

    private static RundownColumns Columns(RundownColumn[]? trailing = null, int times = 2) => new(times,
        trailing ?? [RundownColumn.Leader, RundownColumn.Key, RundownColumn.Type, RundownColumn.Length], RundownColumn.All.ToDictionary(c => c, c => c.Min), 30, 25, false);

    [Theory]
    [InlineData(1200, RundownFitStep.Full)]
    [InlineData(606, RundownFitStep.Full)]
    [InlineData(605.6, RundownFitStep.Full)]
    [InlineData(600, RundownFitStep.HideType)]
    [InlineData(500, RundownFitStep.CompactLeader)]
    [InlineData(470, RundownFitStep.ExtraTimesAsDots)]
    [InlineData(400, RundownFitStep.StackKeyLength)]
    [InlineData(320, RundownFitStep.DropIndent)]
    [InlineData(280, RundownFitStep.DropExtraTimes)]
    [InlineData(250, RundownFitStep.StackStartTime)]
    [InlineData(50, RundownFitStep.StackStartTime)]
    [InlineData(0, RundownFitStep.Full)]
    public void Folds_up_step_by_step(double width, RundownFitStep step)
    {
        Assert.Equal(606, Columns().RequiredWidth(RundownFitStep.Full));
        Assert.Equal(step, Columns().Fit(width));
        Assert.Equal(RundownFitStep.Full, Columns([], 0).Fit(200));
    }

    [Theory]
    [InlineData("10:30 AM", "10:30")]
    [InlineData("9:00PM", "9:00")]
    [InlineData("11 am", "11")]
    [InlineData("Early AM", "Early AM")]
    [InlineData(Nine, "9:00")]
    public void Short_service_times(string label, string text) => Assert.Equal(text, RundownLayout.ShortTime(label));

    [Fact]
    public void Widths_fill_the_tile_and_never_run_past_it()
    {
        var drawn = new Dictionary<RundownColumn, int> { [RundownColumn.Time] = 2, [RundownColumn.Item] = 1, [RundownColumn.Notes] = 1 };
        double Total(double available, params RundownColumn[] fill)
        {
            var widths = RundownLayout.Widths(available, drawn, c => c.Width, c => c.Min, c => c.HardMin, fill.ToHashSet());
            return drawn.Sum(d => widths[d.Key] * d.Value);
        }
        Assert.Equal(660, Total(900));
        Assert.Equal(900, Total(900, RundownColumn.Notes), 3);
        Assert.Equal(500, Total(500), 3);
        Assert.Equal(330, Total(330), 3);
        Assert.Equal(200, Total(200), 3);
    }

    // Settings

    [Fact]
    public void Rundown_settings_read_like_the_Macs_and_save_only_changes()
    {
        var json = (JsonObject)JsonNode.Parse("""
            {"rundownColumnOrder":["key","nonsense","item"],"rundownColumnWidthModes":{"item":"stretchy","key":"auto"},"rundownRowDensity":"tiny",
             "rundownSectionHeaderStyle":"x","rundownOverflowBehavior":"y","rundownNowMarkerSource":"z","showRundownKeyColumn":false}
            """)!;
        var config = new RundownConfig(json);
        Assert.Equal([RundownColumn.Key, RundownColumn.Item], config.Order.Take(2));
        Assert.Equal(RundownColumn.All.Count, config.Order.Count);
        Assert.Equal(("fixed", "auto"), (config.WidthMode(RundownColumn.Item), config.WidthMode(RundownColumn.Key)));
        Assert.Equal((false, "fullRow", "shrink", "off", 0.55), (config.Compact, config.SectionHeaders, config.Overflow, config.Marker, config.MinimumScale));
        Assert.False(config.Shows(RundownColumn.Key));

        json = [];
        config = new(json);
        config.SetWidth(RundownColumn.Description, 300);
        config.SetWidth(RundownColumn.Description, 200);
        config.SetWidthMode(RundownColumn.Item, "fill");
        config.SetWidthMode(RundownColumn.Item, "fixed");
        config.Move(RundownColumn.Item, 0);
        Assert.Equal(RundownColumn.Item, config.Order[0]);
        config.Move(RundownColumn.Item, 1);
        Assert.False(json.ContainsKey("rundownColumnOrder"));
        Assert.False(config.HasCustomWidths);
        config.SetShown(RundownColumn.Author, true);
        Assert.True(config.Shows(RundownColumn.Author));
    }

    [Fact]
    public void The_sign_in_survives_being_saved()
    {
        var tokens = new PcoTokens("a", "b", Now);
        Assert.Equal(tokens, PcoTokens.FromJson(tokens.ToJson()));
        Assert.Null(PcoTokens.FromJson("not json"));
    }
}
