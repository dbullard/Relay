using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>The Planning Center screens, driven with the mouse and keyboard.</summary>
public sealed partial class WindowTests
{
    private const string Nine = "9:00\u202FAM", TenThirty = "10:30\u202FAM";

    private PlanningCenter Planning => window.Modules.Planning;
    private void SignInForTest() => signIn.Save(new PcoTokens("good", "again", DateTimeOffset.UtcNow.AddYears(1)));
    private bool Shows(string text) => window.GetVisualDescendants().OfType<TextBlock>().Any(t => t.IsEffectivelyVisible && t.Text == text);
    private bool ShowsPart(string text) => window.GetVisualDescendants().OfType<TextBlock>().Any(t => t.IsEffectivelyVisible && t.Text?.Contains(text) == true);

    /// <summary>Lets answers from the pretend Planning Center arrive.</summary>
    private static async Task Until(Func<bool> done)
    {
        for (int i = 0; i < 400 && !done(); i++)
        {
            Settle();
            await Task.Delay(5);
        }
        Settle();
        Assert.True(done());
    }

    private void Pick(string menu, string choice)
    {
        var box = Find<ComboBox>(menu);
        box.SelectedItem = box.Items.First(i => (i as ComboBoxItem)?.Content as string == choice || i as string == choice);
        Settle();
    }

    private void OpenSidebar() => Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);

    private void PlanTab(string times = Nine + "||" + TenThirty)
    {
        var json = Session.Tab!.Json;
        (json["serviceTypeID"], json["serviceTypeName"], json["planID"], json["planTitle"], json["planDateLabel"], json["serviceTimeName"]) =
            ("10", "Sunday Morning", "100", "Advent Week 2", "Dec 6, 2026", times);
    }

    private JsonObject AddTile(string name, double x, double y, double w, double h, JsonObject module)
    {
        var tile = TileModel.Create(name, x, y, w, h, null);
        tile.Arr("modules")!.Add(module);
        Session.Tab!.TileArray.Add(tile);
        return tile;
    }

    [AvaloniaFact]
    public async Task Signs_in_from_Settings_and_out_again()
    {
        window.New(1920, 1080);
        Press(Key.OemComma, RawInputModifiers.Control);
        Assert.True(Shows("Not connected"));
        Assert.False(WithText("Connect to Planning Center…").IsEffectivelyEnabled);
        Snapshot("settings-signed-out");

        var field = Find<TextBox>("Client ID (Application ID)");
        field.Focus();
        window.KeyTextInput("my-app");
        Press(Key.Enter);
        Assert.Equal("my-app", settings.PlanningCenterClientId);
        Click(WithText("Connect to Planning Center…"));
        Assert.Contains("client_id=my-app", opened!.Query);
        Assert.True(Shows("Waiting for the browser…"));

        string state = System.Web.HttpUtility.ParseQueryString(opened.Query)["state"]!;
        Assert.True(await Task.Run(() => SignInCallback.Send($"{PcoAuth.RedirectUri}?code=abc&state={state}"), TestContext.Current.CancellationToken));
        await Until(() => Shows("Connected as Alex Kim"));
        Assert.True(Planning.IsSignedIn);
        Snapshot("settings-signed-in");
        Click(WithText("Disconnect from Planning Center"));
        Assert.Null(signIn.Load());
        Assert.True(Shows("Not connected"));
        Press(Key.Escape);
        Assert.False(Shows("App Registration"));
    }

    [AvaloniaFact]
    public async Task Closing_Settings_stops_waiting_for_the_browser()
    {
        settings.PlanningCenterClientId = "my-app";
        window.OpenSettings();
        Click(WithText("Connect to Planning Center…"));
        Assert.True(Planning.IsSigningIn);
        Press(Key.Escape);
        await Until(() => !Planning.IsSigningIn);
        Assert.False(Planning.IsSignedIn);
    }

    [AvaloniaFact]
    public async Task Tab_Settings_picks_a_service_and_loads_it()
    {
        SignInForTest();
        window.New(1920, 1080);
        Session.AddTile();
        Session.AddModule(ModuleModel.CreatePcoRundown());
        OpenSidebar();
        Click(WithText("Open Tab Settings"));
        await Until(() => Find<ComboBox>("Service type").Items.Count == 4);
        Assert.False(WithText("Save").IsEffectivelyEnabled);
        Pick("Service type", "Sunday Morning");
        await Until(() => Find<ComboBox>("Plan").Items.Count == 2);
        Pick("Plan", "Advent Week 2 – Dec 6, 2026");
        await Until(() => Shows("Production"));
        Click(Find<Button>(Nine));
        Click(Find<Button>(TenThirty));
        Click(Find<Button>("Band"));
        Snapshot("tab-settings");
        Click(WithText("Save"));

        var json = Session.Tab!.Json;
        Assert.Equal(("10", "Sunday Morning", "100", "Advent Week 2", "Dec 6, 2026", $"{Nine}||{TenThirty}", "Band"),
            (json.Str("serviceTypeID"), json.Str("serviceTypeName"), json.Str("planID"), json.Str("planTitle"), json.Str("planDateLabel"), json.Str("serviceTimeName"), json.Str("teamName")));
        await Until(() => RundownRow.From(Session.Tab).Count == 10);
        Assert.Equal("Tab Settings", Session.UndoName);
        Assert.False(Planning.Paused);

        // Another service type starts the rest over; Cancel leaves the tab alone.
        window.OpenTabSettings(true);
        await Until(() => Find<ComboBox>("Plan").Items.Count == 2);
        Pick("Service type", "Youth");
        await Until(() => Find<ComboBox>("Plan").Items.Count == 1);
        Assert.Equal(-1, Find<ComboBox>("Plan").SelectedIndex);
        Click(WithText("Cancel"));
        Assert.Equal("10", json.Str("serviceTypeID"));
    }

    [AvaloniaFact]
    public async Task A_failed_list_keeps_what_the_tab_has()
    {
        SignInForTest();
        window.New(1920, 1080);
        PlanTab(Nine);
        fake.Before = _ => throw new HttpRequestException("offline");
        window.OpenTabSettings(true);
        await Until(() => ShowsPart("Failed to load"));
        Click(WithText("Save"));
        Assert.Equal(("100", Nine), (Session.Tab!.Json.Str("planID"), Session.Tab.Json.Str("serviceTimeName")));
    }

    [AvaloniaFact]
    public void Canvas_size_is_in_Tab_Settings()
    {
        window.New(1920, 1080);
        window.OpenTabSettings(false);
        var width = Find<TextBox>("Canvas width");
        width.Focus();
        width.Text = "1600";
        Press(Key.Tab);
        Snapshot("tab-settings-general");
        Click(WithText("Save"));
        Assert.Equal((1600, 1080), Session.File!.CanvasSize(Session.Tab!));
    }

    [AvaloniaFact]
    public async Task A_service_on_screen()
    {
        SignInForTest();
        fake.LiveItem = "i1";
        window.New(1600, 900);
        PlanTab();
        var rundown = ModuleModel.CreatePcoRundown();
        var config = rundown.Obj("pcoConfig")!;
        (config["rundownNowMarkerSource"], config["showRundownNotesColumn"]) = ("pcoLive", true);
        AddTile("Rundown", 40, 90, 900, 620, rundown);
        AddTile("LIVE", 980, 90, 560, 380, ModuleModel.CreatePcoLive());
        AddTile("Clock", 980, 510, 560, 200, ModuleModel.CreateTime());
        Session.SetLive(true);
        await Until(() => Shows("Opening Song") && Planning.Live.Get("10", "100")?.CurrentItem == "i1" && RundownRow.From(Session.Tab!).Count == 10);
        // 5:12 long, started a minute and a half ago.
        await Until(() => ShowsPart("3:42"));
        Snapshot("planning-center-live");
        Assert.False(Session.HasUnsavedChanges && Session.UndoName is not null);

        fake.LiveItem = null;
        Session.SetLive(false);
        Session.SelectTile(Session.Tab!.Tiles.ElementAt(0).Id);
        OpenSidebar();
        await Until(() => Shows("Columns"));
        Snapshot("rundown-settings");
        ScrolledTo(Find<ComboBox>("Highlight"));
        Snapshot("rundown-settings-end");
        Click(ScrolledTo(Find<CheckBox>("Show Key")));
        Assert.False(Session.Tab.Tiles.ElementAt(0).Modules[0].Rundown.Shows(RundownColumn.Key));
        Session.SelectTile(Session.Tab.Tiles.ElementAt(1).Id);
        await Until(() => Shows("Countdown"));
        Snapshot("live-settings");
    }

    [AvaloniaTheory]
    [InlineData(900)]
    [InlineData(420)]
    [InlineData(260)]
    public async Task Rundowns_fit_tiles_of_any_width(double width)
    {
        SignInForTest();
        window.New(1600, 900);
        PlanTab();
        AddTile("Rundown", 40, 90, width, 560, ModuleModel.CreatePcoRundown());
        Session.SetLive(true);
        await Until(() => RundownRow.From(Session.Tab!).Count == 10 && window.GetVisualDescendants().OfType<RundownTable>().Any());
        Snapshot($"rundown-{width}");
        var table = window.GetVisualDescendants().OfType<RundownTable>().Single();
        foreach (var text in table.GetVisualDescendants().OfType<TextBlock>().Where(t => t.IsEffectivelyVisible && t.Bounds.Width > 0))
        {
            var right = text.TranslatePoint(new(text.Bounds.Width, 0), table)!.Value.X;
            Assert.True(right <= table.Bounds.Width + 1, $"“{text.Text}” ends at {right} of {table.Bounds.Width}");
        }
    }

    [AvaloniaFact]
    public async Task Losing_the_connection_keeps_the_rundown_and_says_so()
    {
        SignInForTest();
        window.New(1600, 900);
        PlanTab();
        AddTile("Rundown", 40, 90, 700, 560, ModuleModel.CreatePcoRundown());
        Session.SetLive(true);
        await Until(() => RundownRow.From(Session.Tab!).Count == 10);
        fake.Before = _ => throw new HttpRequestException("offline");
        Assert.False(await Planning.Refresh(Session.Tab!));
        Settle();
        Assert.True(Shows("Opening Song"));
        Assert.Contains(window.GetVisualDescendants().OfType<Freshness>(), f => !f.IsCurrent);
        Snapshot("rundown-offline");
    }

    [AvaloniaFact]
    public async Task Next_weeks_plan_comes_up_by_itself()
    {
        SignInForTest();
        window.New(1600, 900);
        PlanTab(Nine);
        var json = Session.Tab!.Json;
        // Due since Sunday 9:01, after the plan's own 9:00.
        (json["pcoAutoAdvanceEnabled"], json["pcoAutoAdvanceCheckWeekday"], json["pcoAutoAdvanceCheckTimeMinutes"]) = (true, 1, 541);
        await Planning.AutoAdvance();
        Assert.Equal(("101", "Advent Week 3", "Dec 13, 2026"), (json.Str("planID"), json.Str("planTitle"), json.Str("planDateLabel")));
        Assert.Equal(10, RundownRow.From(Session.Tab).Count);
    }
}
