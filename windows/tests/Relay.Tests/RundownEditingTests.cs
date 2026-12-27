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

public sealed class RundownNoteTests
{
    private static readonly DateTimeOffset now = new(2026, 12, 27, 12, 0, 0, TimeSpan.Zero);

    [Fact]
    public void Notes_are_saved_like_the_Macs()
    {
        JsonObject tab = [];
        RundownRow.SetMyNote(tab, "100", "i1", "  Watch the key change\n", now.AddDays(-100));
        RundownRow.SetMyNote(tab, "101", "i2", "Capo 2", now.AddDays(-59));
        RundownRow.SetMyNote(tab, "102", "i3", "Slow", now);
        var store = tab.Obj("pcoItemNotes")!;
        // The plan nobody has written about for 60 days is gone.
        Assert.Equal("""{"101":{"i2":"Capo 2"},"102":{"i3":"Slow"}}""", store["notesByPlanID"]!.ToJsonString());
        Assert.Equal(PcoText.ToSaved(now), store.Obj("updatedAtByPlanID")!.Num("102"));
        RundownRow.SetMyNote(tab, "102", "i3", " ", now);
        Assert.Equal("""{"101":{"i2":"Capo 2"}}""", store["notesByPlanID"]!.ToJsonString());
        Assert.False(store.Obj("updatedAtByPlanID")!.ContainsKey("102"));
        RundownRow.SetMyNote(tab, "101", "i2", "", now);
        // The Mac needs both of these, even when they're empty.
        Assert.Equal("""{"notesByPlanID":{},"updatedAtByPlanID":{}}""", store.ToJsonString());
    }

    [Fact]
    public void Undo_keeps_a_note_written_since()
    {
        var session = new DashboardSession();
        session.New();
        session.AddTile();
        session.Tab!.Json["planID"] = "100";
        session.SetLive(true);
        session.StoreNote(session.Tab.Id, "100", "i1", "Capo 2", now);
        session.SetLive(false);
        Assert.True(session.HasUnsavedChanges);
        session.Undo();
        Assert.Empty(session.Tab.Tiles);
        Assert.Equal("Capo 2", session.Tab.Json.Obj("pcoItemNotes")!.Obj("notesByPlanID")!.Obj("100")!.Str("i1"));
        session.IsViewOnly = _ => true;
        session.StoreNote(session.Tab.Id, "100", "i1", "Mine", now);
        Assert.Equal("Capo 2", session.Tab.Json.Obj("pcoItemNotes")!.Obj("notesByPlanID")!.Obj("100")!.Str("i1"));
    }
}

public sealed partial class WindowTests
{
    private RundownTable Table
    {
        get
        {
            Settle();
            return window.GetVisualDescendants().OfType<RundownTable>().Single();
        }
    }

    private async Task<RundownConfig> RundownTile(double width, Action<JsonObject>? change = null)
    {
        SignInForTest();
        window.New(1600, 900);
        PlanTab();
        var rundown = ModuleModel.CreatePcoRundown();
        change?.Invoke(rundown.Obj("pcoConfig")!);
        AddTile("Rundown", 40, 90, width, 560, rundown);
        Session.SelectTile(Session.Tab!.Tiles.First().Id);
        await Until(() => RundownRow.From(Session.Tab!).Count == 10 && window.GetVisualDescendants().OfType<RundownTable>().Any());
        return SavedRundown;
    }

    private RundownConfig SavedRundown => Session.Tab!.Tiles.First().Modules[0].Rundown;

    [AvaloniaFact]
    public async Task Writes_My_Notes_in_Live_Mode()
    {
        await RundownTile(1000, c => c["showRundownMyNotesColumn"] = true);
        Click(WithTextBlock("Opening Song"));
        Assert.DoesNotContain(window.GetVisualDescendants().OfType<TextBox>(), t => AutomationProperties.GetName(t) == "Note");
        Session.SetLive(true);
        Settle();
        string? Note() => Session.Tab!.Json.Obj("pcoItemNotes")?.Obj("notesByPlanID")?.Obj("100")?.Str("i1");
        void Open()
        {
            Click(WithTextBlock("Opening Song"));
            Settle();
            Assert.True(Find<TextBox>("Note").IsFocused);
        }

        window.MouseMove(Middle(WithTextBlock("Opening Song")));
        Settle();
        Assert.Contains(Table.GetVisualDescendants().OfType<TextBlock>(), t => t.Text == "Add note" && t.Opacity > 0);
        Open();
        window.KeyTextInput("Capo 2");
        Press(Key.Enter, RawInputModifiers.Shift);
        window.KeyTextInput("Watch Robin");
        Snapshot("my-notes-editor");
        // New data from Planning Center draws the rundown again. What's being typed stays.
        await Planning.Refresh(Session.Tab!);
        Settle();
        Assert.Equal("Capo 2\nWatch Robin", Find<TextBox>("Note").Text!.ReplaceLineEndings("\n"));
        Press(Key.Enter);
        Assert.Equal("Capo 2\nWatch Robin", Note()!.ReplaceLineEndings("\n"));
        Assert.True(Shows("Capo 2 · Watch Robin"));
        Snapshot("my-notes");

        Open();
        window.KeyTextInput("!!");
        Press(Key.Escape);
        Assert.True(Session.IsLive);
        Assert.DoesNotContain("!!", Note());

        // Leaving Live Mode saves what was typed.
        Open();
        window.KeyTextInput("!");
        Session.SetLive(false);
        Settle();
        Assert.EndsWith("Robin!", Note());
        Assert.DoesNotContain(window.GetVisualDescendants().OfType<TextBox>(), t => AutomationProperties.GetName(t) == "Note");
    }

    private TextBlock WithTextBlock(string text)
    {
        Settle();
        return window.GetVisualDescendants().OfType<TextBlock>().First(t => t.IsEffectivelyVisible && t.Text == text);
    }

    [AvaloniaFact]
    public async Task Drags_the_edge_of_a_column()
    {
        await RundownTile(1000, c => c["rundownColumnWidthModes"] = new JsonObject { ["type"] = "auto" });
        double x = Session.Tab!.Tiles.First().X;
        var edge = Find<Border>("Resize Key");
        var from = Middle(edge);
        double zoom = Table.TransformToVisual(window)!.Value.M11;
        window.MouseMove(from);
        Settle();
        Snapshot("column-edge-hover");
        window.MouseDown(from, MouseButton.Left);
        window.MouseMove(from + new Vector(15 * zoom, 0));
        window.MouseMove(from + new Vector(30 * zoom * Table.Scale, 0));
        Settle();
        Assert.True(Shows("Key 80 pt"));
        Snapshot("column-edge");
        Assert.Equal(50, SavedRundown.Width(RundownColumn.Key));
        window.MouseUp(from + new Vector(30 * zoom * Table.Scale, 0), MouseButton.Left);
        Settle();
        Assert.Equal(80, SavedRundown.Width(RundownColumn.Key));
        Assert.Equal("Resize Column", Session.UndoName);
        Assert.Equal(x, Session.Tab.Tiles.First().X);
        Session.Undo();
        Assert.Equal(50, SavedRundown.Width(RundownColumn.Key));

        // A column that fits its content keeps the width it was dragged to.
        Drag(Middle(Find<Border>("Resize Type")), Middle(Find<Border>("Resize Type")) + new Vector(20, 0));
        Assert.Equal("fixed", SavedRundown.WidthMode(RundownColumn.Type));

        var key = Middle(Find<Border>("Resize Key"));
        Click(key);
        Click(key);
        Assert.Equal("Fit Column", Session.UndoName);
        Click(Middle(Find<Border>("Resize Length")), MouseButton.Right);
        Snapshot("column-edge-menu");
        Click(WithTextBlock("Reset Column Widths"));
        Assert.False(SavedRundown.HasCustomWidths);

        Session.SetLive(true);
        Settle();
        Assert.DoesNotContain(window.GetVisualDescendants().OfType<Border>(), b => AutomationProperties.GetName(b) == "Resize Key");
    }

    [AvaloniaFact]
    public async Task Drags_columns_and_summary_fields_into_order()
    {
        await RundownTile(1000);
        OpenSidebar();
        await Until(() => Shows("Columns"));
        ScrolledTo(Find<CheckBox>("Show Length"));
        var from = Middle(Find<CheckBox>("Show Key"));
        var to = Middle(Find<CheckBox>("Show Length"));
        window.MouseMove(from);
        window.MouseDown(from, MouseButton.Left);
        window.MouseMove(from + (to - from) / 2);
        window.MouseMove(to);
        Settle();
        Snapshot("column-order");
        window.MouseUp(to, MouseButton.Left);
        Settle();
        Assert.Equal(["time", "item", "leader", "type", "length", "key"], SavedRundown.Order.Take(6).Select(c => c.Name));
        Assert.True(SavedRundown.Shows(RundownColumn.Key));
        Drag(Middle(Find<CheckBox>("Show Key")), Middle(Find<CheckBox>("Show Type")));
        Assert.Equal(["time", "item", "leader", "key", "type", "length"], SavedRundown.Order.Take(6).Select(c => c.Name));

        ScrolledTo(Find<Button>("Hide Date"));
        Drag(Middle(WithTextBlock("Date")), Middle(WithTextBlock("Plan")));
        Assert.Equal(["serviceType", "planDate", "planTitle", "serviceTime"], SavedRundown.SummaryOrder);
        Click(Find<Button>("Hide Date"));
        Assert.Contains("planDate", SavedRundown.SummaryHidden);
        Snapshot("summary-order");
    }

    [AvaloniaFact]
    public async Task Leader_photos_come_from_the_folder()
    {
        string photos = Directory.CreateDirectory(Path.Combine(folder, "photos")).FullName;
        File.WriteAllBytes(Path.Combine(photos, "robin cruz.png"), Documents.Snapshot(PeopleTests.TwoPages(), 0)!);
        settings.PersonImagesFolder = photos;
        await RundownTile(1000, c => (c["showRundownLeaderColumn"], c["rundownLeaderPhotoSource"]) = (true, "localFolder"));
        await Until(() => ShowsPart("Robin Cruz"));
        Assert.Contains(Table.GetVisualDescendants().OfType<Avatar>(), a => a.Children.OfType<Image>().Any());
        OpenSidebar();
        await Until(() => Shows("Leader column"));
        ScrolledTo(Find<ComboBox>("Photos from"));
        Snapshot("leader-photos");
        Choose("Photos from", "Planning Center");
        Assert.Equal("planningCenter", SavedRundown.PhotoSource);
    }
}
