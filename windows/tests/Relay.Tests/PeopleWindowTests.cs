using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>A browser that only remembers what it was asked.</summary>
public sealed class FakePage : IWebPage
{
    public List<string> Asked { get; } = [];
    public bool IsDisposed { get; private set; }
    public Control View { get; } = new Border { Background = Brushes.White };
    public bool CanGoBack { get; set; }
    public bool CanGoForward => false;
    public event Action? Started;
    public event Action<string?>? Finished;
    public void Go(Uri url) { Asked.Add(url.AbsoluteUri); Started?.Invoke(); }
    public void Back() => Asked.Add("back");
    public void Forward() => Asked.Add("forward");
    public void Reload() { Asked.Add("reload"); Started?.Invoke(); }
    public IDisposable? Hold() => null;
    public void Finish(string? error = null) => Finished?.Invoke(error);
    public void Dispose() => IsDisposed = true;
}

/// <summary>Rosters, team tiles, webpages and documents on screen.</summary>
public sealed partial class WindowTests
{
    private readonly Dictionary<PageKind, FakePage> pages = [];

    private FakePage NewPage(PageKind kind) => pages[kind] = new();

    private void Fill(string field, string text)
    {
        var box = Find<TextBox>(field);
        box.Focus();
        box.SelectAll();
        window.KeyTextInput(text);
        Settle();
    }

    [AvaloniaFact]
    public void A_roster_is_made_filled_in_and_shown()
    {
        window.New(1920, 1080);
        AddTile("Team", 40, 40, 700, 500, ModuleModel.CreateRosterTeam());
        AddTile("Pick", 800, 40, 400, 220, ModuleModel.CreatePicker());
        DrawTiles();
        Assert.True(Shows("No People roster"));
        Assert.True(Shows("No roster columns"));

        Press(Key.R, RawInputModifiers.Control | RawInputModifiers.Alt);
        Assert.True(Shows("No Roster Selected"));
        Assert.False(WithText("Done").IsEffectivelyEnabled);
        Click(WithText("Add"));
        Click(window.GetVisualDescendants().Concat(TopLevel.GetTopLevel(window)!.GetVisualDescendants()).OfType<MenuItem>().FirstOrDefault(m => m.Header as string == "New People Roster")
            is { } item ? item : throw new InvalidOperationException("no menu"));
        Assert.True(Shows("Attached to all 1 tabs"));
        Fill("Roster Name", "Sunday Team");
        Fill("Name, row 1", "Sam Lee");
        Fill("Position, row 1", "Drums");
        Click(WithText("Add Row"));
        Fill("Name, row 2", "Jo Park");
        Snapshot("rosters");
        Click(WithText("Done"));
        Assert.True(Shows("Sam Lee"));
        Assert.True(Shows("DRUMS"));
        Assert.Equal("Edit Rosters", Session.UndoName);

        Session.SelectTile(Session.Tab!.Tiles.Last().Id);
        OpenSidebar();
        Choose("Roster", "Sunday Team (People)");
        Assert.True(Shows("Sam Lee"));
        Choose("Column", "Position");
        Choose("Row", "Drums");
        Assert.True(Shows("Drums"));
        Snapshot("picker");
        Session.Undo();
        Session.Undo();
        Session.Undo();
        Assert.False(Shows("Drums"));
    }

    [AvaloniaFact]
    public void Roster_teams_follow_their_settings()
    {
        window.New(1920, 1080);
        Session.File!.Root.Arr("rosters")!.Add(PeopleTests.People());
        Rosters.Attach(Session.Tab!, PeopleTests.PeopleId, true);
        AddTile("Team", 40, 40, 700, 500, ModuleModel.CreateRosterTeam());
        DrawTiles();
        Assert.True(Shows("WORSHIP LEADER"));
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        OpenSidebar();
        Click(Find<Control>("Group by team"));
        Click(Find<Control>("Show person avatars"));
        Assert.True(Shows("PRODUCTION"));
        Assert.True(Shows("SL"));
        Snapshot("roster-team");
        Choose("Notes", "None");
        // With no column set, the one called Notes is used, as on the Mac.
        Assert.True(Shows("Capo 2"));
    }

    [AvaloniaFact]
    public void Team_assignments_show_status_gear_and_overflow()
    {
        window.New(1920, 1080);
        PlanTab();
        var tab = Session.Tab!;
        PeopleTests.Schedule(tab, PeopleTests.Member("Vocals", "Sam Lee", "Band", "confirmed", "7", Nine, TenThirty), PeopleTests.Member("Drums", "Jo Park", "Band", "pending", null, Nine),
            PeopleTests.Member("Bass", "Kit Ray", "Band", "declined", null, TenThirty), PeopleTests.Member("Audio", "Alex Kim", "Production", "unknown", null, Nine));
        var module = ModuleModel.CreatePcoTeam();
        static JsonObject Item(string type, JsonObject item) => new() { ["id"] = Json.NewId(), ["assignmentTypeID"] = type, ["itemRef"] = item };
        JsonObject Mic(int n) => Item("mic", new() { ["kind"] = "wireless", ["wireless"] = new JsonObject { ["vendor"] = "shure", ["deviceID"] = "D", ["channelIndex"] = n, ["channelName"] = "Lead" } });
        module.Obj("pcoConfig")!.Obj("teamExtras")!["byKey"] = new JsonObject
        {
            ["pid:7"] = new JsonObject { ["assignments"] = new JsonArray(Mic(1), Item("notes", new() { ["kind"] = "text", ["text"] = "Stand 2" })) },
            ["name:jo park"] = new JsonObject { ["assignments"] = new JsonArray(Mic(1)) },
        };
        AddTile("Team", 40, 40, 900, 560, module);
        var small = ModuleModel.CreatePcoTeam();
        small.Obj("pcoConfig")!["teamName"] = "Band";
        small.Obj("pcoConfig")!["useStatusStyledAssignmentCards"] = true;
        AddTile("Small", 980, 40, 500, 230, small);
        DrawTiles();
        Assert.True(Shows("Team: Band"));
        Assert.True(Shows("Lead (offline)"));
        Assert.True(Shows("Stand 2"));
        Assert.True(Shows("Confirmed"));
        Assert.Contains(window.GetVisualDescendants().OfType<FittedList>(), l => l.Hidden > 0);
        Snapshot("team-assignments");

        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        OpenSidebar();
        Click(Find<Control>("Hide declined positions"));
        Assert.True(Session.Tab!.Tiles.First().Modules[0].Json.Obj("pcoConfig")!.Bool("hideDeclinedAssignments"));
        Click(ScrolledTo(WithText("Production")));
        Snapshot("team-assignments-settings");
    }

    [AvaloniaFact]
    public void Webpages_stay_open_while_their_tile_is_edited()
    {
        window.New(1920, 1080);
        AddTile("Page", 40, 40, 700, 500, ModuleModel.CreateWebpage());
        DrawTiles();
        Assert.True(Shows("No webpage URL"));
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        OpenSidebar();
        Fill("Web address", "example.com");
        Press(Key.Enter);
        var page = Assert.Single(pages.Values);
        Assert.Equal(["https://example.com/"], page.Asked);
        Assert.True(Shows("Loading…"));
        page.Finish();
        Settle();
        Assert.False(Shows("Loading…"));

        Session.EditTile("Rename Tile", t => t.Name = "Renamed", SessionChange.Structure);
        Settle();
        Assert.Same(page, Assert.Single(pages.Values));
        Assert.Single(page.Asked);
        Assert.False(page.View.IsEffectivelyVisible && page.View.FindAncestorOfType<Panel>()!.IsHitTestVisible);
        page.Finish("The page didn't answer.");
        Settle();
        Assert.True(Shows("Couldn't load page: The page didn't answer."));
        Click(Find<Button>("Save URL as favorite"));
        Assert.Equal(["https://example.com/"], settings.FavoritePages);
        Snapshot("webpage");
        Click(Find<Button>("Webpage Gesture Mode"));
        Assert.True(page.View.FindAncestorOfType<Panel>()!.IsHitTestVisible);
        Choose("Session", "Private session");
        Assert.Equal(2, pages.Count);
        Assert.Contains(pages.Keys, k => k.IsPrivate);
    }

    /// <summary>Windows' browser closes and starts over whenever it leaves the window, and doing that in the middle of a drag closed Relay.</summary>
    [AvaloniaFact]
    public void Webpages_never_leave_the_window_while_they_are_in_use()
    {
        window.New(1920, 1080);
        AddTile("Page", 200, 200, 700, 500, ModuleModel.CreateWebpage());
        AddTile("Other", 1000, 200, 300, 200, ModuleModel.CreateText());
        var tile = Session.Tab!.Tiles.First();
        Session.SelectTile(tile.Id);
        Session.EditTile("Set Address", t => t.Modules[0].Settings["urlString"] = "example.com", SessionChange.Structure);
        DrawTiles();
        var page = Assert.Single(pages.Values);
        page.Finish();
        int left = 0;
        page.View.DetachedFromVisualTree += (_, _) => left++;

        Session.SelectTile(tile.Id);
        Settle();
        var corner = View("Page").TranslatePoint(new(700, 500), window)!.Value;
        window.MouseMove(corner);
        window.MouseDown(corner, MouseButton.Left);
        for (int step = 1; step <= 12; step++)
        {
            window.MouseMove(corner + new Point(step * 9, step * 6));
            Settle();
        }
        double during = page.View.Bounds.Width;
        window.MouseUp(corner + new Point(108, 72), MouseButton.Left);
        Settle();
        Assert.True(Session.Tab.Tiles.First().Width > 700);
        Assert.Equal(Session.Tab.Tiles.First().Width, during, 40.0);

        Session.EditTile("Rename Tile", t => t.Name = "Renamed", SessionChange.Structure);
        Session.AddTile(module: ModuleModel.CreateText());
        Settle();
        Assert.NotNull(Find<Button>("Webpage Gesture Mode"));
        Session.SetLive(true);
        Settle();
        Assert.False(page.View.FindAncestorOfType<Panel>()!.IsHitTestVisible);
        Session.SetLive(false);
        Session.SelectTile(tile.Id);
        Session.EditTile("Set Address", t => t.Modules[0].Settings["urlString"] = "example.org", SessionChange.Structure);
        Settle();
        Assert.Equal(["https://example.com/", "https://example.org/"], page.Asked);
        Assert.Same(page, Assert.Single(pages.Values));

        // Behind the others and back in front of them.
        foreach (int by in (int[])[1, -1, 1, 1, -1])
        {
            Session.MoveSelectedTile(by);
            Settle();
            var stacked = window.GetVisualDescendants().OfType<TileView>().OrderBy(v => v.ZIndex).Select(v => v.Tile.Id);
            Assert.Equal(Session.Tab.Tiles.Select(t => t.Id), stacked);
        }
        Assert.Equal(0, left);
    }

    private static class WebView2Adapter
    {
        public static void Fail() => throw new System.Runtime.InteropServices.COMException("Not in the correct state", unchecked((int)0x8007139F));
    }

    [AvaloniaFact]
    public void Only_the_browsers_own_failures_are_survived()
    {
        Assert.True(WebPages.IsFromBrowser(Record.Exception(WebView2Adapter.Fail)!));
        Assert.False(WebPages.IsFromBrowser(new System.Runtime.InteropServices.COMException()));
        Assert.False(WebPages.IsFromBrowser(new InvalidOperationException()));
    }

    [AvaloniaFact]
    public async Task Documents_show_the_chosen_page()
    {
        window.New(1920, 1080);
        string source = Path.Combine(folder, "Stage plot.pdf");
        await File.WriteAllBytesAsync(source, PeopleTests.TwoPages(), TestContext.Current.CancellationToken);
        var got = await Documents.Import(source, Path.Combine(folder, "kept"));
        Assert.Equal(("Stage plot.pdf", 2), (got.Name, got.Pages));
        Assert.NotNull(got.Picture);
        File.WriteAllText(source, "hello");
        await Assert.ThrowsAsync<IOException>(() => Documents.Import(source, folder));

        var module = ModuleModel.CreateDocument();
        var s = module.Obj("kind")!.Obj("document")!;
        (s["cachedFilePath"], s["displayName"], s["pdfPageCount"]) = (got.Path, got.Name, got.Pages);
        AddTile("Plot", 40, 40, 600, 400, module);
        AddTile("None", 700, 40, 400, 300, ModuleModel.CreateDocument());
        DrawTiles();
        Image Shown() => window.GetVisualDescendants().OfType<DocumentView>().First().GetVisualDescendants().OfType<Image>().First();
        await Until(() => Shown().Source is not null);
        Assert.Equal(2, Shown().Source!.Size.AspectRatio, 2);
        Assert.True(Shows("No document chosen"));
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        OpenSidebar();
        Choose("Page", "Page 2");
        await Until(() => Session.Tab!.Tiles.First().Modules[0].Settings.Int("selectedPageIndex") == 1 && Shown().Source is not null);
        Assert.Equal(0.5, Shown().Source!.Size.AspectRatio, 2);
        Snapshot("document");
    }

    [AvaloniaFact]
    public void General_settings_choose_the_photo_folder()
    {
        window.New(1920, 1080);
        string photos = Directory.CreateDirectory(Path.Combine(folder, "photos")).FullName;
        File.WriteAllBytes(Path.Combine(photos, "sam  lee.png"), Documents.Snapshot(PeopleTests.TwoPages(), 0)!);
        settings.PersonImagesFolder = photos;
        Assert.NotNull(window.Modules.People.Find("Sam Lee"));
        Assert.Null(window.Modules.People.Find("Jo Park"));
        window.OpenSettings("General");
        Snapshot("settings-general");
        Assert.True(Shows(photos));
        Click(WithText("Clear"));
        Assert.Null(settings.PersonImagesFolder);
        Assert.True(Shows("No folder selected"));
    }
}
