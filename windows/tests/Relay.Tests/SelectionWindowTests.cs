using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>Working with several tiles through the window.</summary>
public sealed partial class WindowTests
{
    private string[] Selected => Session.SelectedTiles.Select(t => t.Name).ToArray();

    private void OpenTiles(params (double X, double Y, double Width, double Height)[] tiles)
    {
        window.New(1920, 1080);
        foreach (var (x, y, w, h) in tiles)
            Session.Tab!.TileArray.Add(TileModel.Create(((char)('A' + Session.Tab.TileArray.Count)).ToString(), x, y, w, h, null));
        Session.SelectAllTiles();
        Session.SelectTile(null);
        Settle();
    }

    private void OpenThree() => OpenTiles((400, 300, 300, 200), (800, 340, 300, 200), (1200, 700, 300, 200));

    private TileView View(string name) => window.GetVisualDescendants().OfType<TileView>().Single(v => v.Tile.Name == name);
    private TileModel Tile(string name) => Session.Tab!.Tiles.Single(t => t.Name == name);
    private Point Corner(Visual v, double x, double y) => v.TranslatePoint(new(x, y), window)!.Value;

    private void ClickWith(Visual v, RawInputModifiers keys)
    {
        var p = Middle(v);
        window.MouseMove(p, keys);
        window.MouseDown(p, MouseButton.Left, keys);
        window.MouseUp(p, MouseButton.Left, keys);
        Settle();
    }

    [AvaloniaFact]
    public void Shift_click_and_a_dragged_box_select_several_tiles()
    {
        OpenThree();
        Click(View("A"));
        ClickWith(View("B"), RawInputModifiers.Shift);
        Assert.Equal(["A", "B"], Selected);
        Snapshot("several-tiles");
        ClickWith(View("A"), RawInputModifiers.Shift);
        Assert.Equal(["B"], Selected);

        // From empty canvas above A to the middle of B, so both are touched and C isn't.
        var from = Corner(View("A"), -20, -20);
        window.MouseMove(from);
        window.MouseDown(from, MouseButton.Left);
        window.MouseMove(Middle(View("B")));
        Snapshot("selection-box");
        window.MouseUp(Middle(View("B")), MouseButton.Left);
        Settle();
        Assert.Equal(["A", "B"], Selected);

        Click(View("A"));
        Assert.Equal(["A"], Selected);
        Press(Key.A, RawInputModifiers.Control);
        Assert.Equal(["A", "B", "C"], Selected);
        Click(from);
        Assert.Empty(Selected);
        Assert.False(Session.HasUnsavedChanges);
    }

    [AvaloniaFact]
    public void The_middle_button_still_pans()
    {
        OpenThree();
        Session.SelectTile(Tile("A").Id);
        Settle();
        var (from, before) = (Corner(View("A"), -30, -30), Middle(View("A")));
        window.MouseMove(from);
        window.MouseDown(from, MouseButton.Middle);
        window.MouseMove(from + new Vector(40, 25));
        window.MouseUp(from + new Vector(40, 25), MouseButton.Middle);
        Settle();
        Assert.Equal(before + new Vector(40, 25), Middle(View("A")));
        Assert.Equal(["A"], Selected);
    }

    [AvaloniaFact]
    public void Dragging_one_selected_tile_moves_them_all()
    {
        OpenThree();
        Session.SelectTiles([Tile("A").Id, Tile("B").Id]);
        Settle();
        Drag(Middle(View("A")), Middle(View("A")) + new Vector(60, 90));
        Assert.Equal(["A", "B"], Selected);
        Assert.True(Tile("A").X > 440 && Tile("A").Y > 360);
        Assert.Equal((400, 40), (Tile("B").X - Tile("A").X, Tile("B").Y - Tile("A").Y));
        Assert.Equal((1200, 700), (Tile("C").X, Tile("C").Y));
        Press(Key.Z, RawInputModifiers.Control);
        Assert.Equal((400, 300, 800, 340), (Tile("A").X, Tile("A").Y, Tile("B").X, Tile("B").Y));

        // A tile outside the selection moves alone.
        Drag(Middle(View("C")), Middle(View("C")) - new Vector(0, 60));
        Assert.Equal(["C"], Selected);
        Assert.Equal((400, 800), (Tile("A").X, Tile("B").X));
    }

    [AvaloniaFact]
    public void Several_tiles_resize_together_from_top_or_bottom()
    {
        OpenThree();
        Session.SelectTiles([Tile("A").Id, Tile("C").Id]);
        Settle();
        var handles = window.GetVisualDescendants().OfType<Border>().Where(b => b.Tag is (int, int)).ToList();
        Assert.Equal(4, handles.Count);
        Assert.All(handles, h => Assert.Equal(0, ((int, int))h.Tag! is var (x, _) ? x : 1));

        var top = handles.First(h => ((int, int))h.Tag! == (0, -1));
        Drag(Middle(top), Middle(top) - new Vector(0, 40));
        double grown = Tile("A").Height - 200;
        Assert.True(grown > 20);
        Assert.Equal((300 - grown, 700 - grown, 200 + grown), (Tile("A").Y, Tile("C").Y, Tile("C").Height));
        Assert.Equal((200, 300), (Tile("B").Height, Tile("A").Width));
    }

    [AvaloniaFact]
    public void Fill_buttons_and_the_arrange_menu()
    {
        OpenThree();
        Session.SelectAllTiles();
        Settle();
        Click(Find<Button>("Fill Horizontally"));
        Assert.Equal(["A", "B", "C"], Selected);
        Assert.All(Session.Tab!.Tiles, t => Assert.Equal((300, 600), (t.Y, t.Height)));
        Assert.Equal(1100, Tile("C").X + Tile("C").Width - Tile("A").X);

        Click(Middle(View("B")), MouseButton.Right);
        Assert.Equal(["A", "B", "C"], Selected);
        Settle();
        var menu = window.GetVisualDescendants().OfType<MenuItem>().Concat(OpenMenus()).Select(i => i.Header as string).ToList();
        foreach (string item in new[] { "Edit 3 Tiles…", "Duplicate 3 Tiles", "Group 3 Tiles…", "Arrange", "Delete 3 Tiles" }) Assert.Contains(item, menu);
        Assert.DoesNotContain("Rename Tile…", menu);
        Assert.DoesNotContain("Copy Style", menu);
        Snapshot("several-tiles-menu");
        Press(Key.Escape);
        Assert.Equal(["A", "B", "C"], Selected);
    }

    [AvaloniaFact]
    public void Paste_goes_to_the_pointer_over_empty_canvas()
    {
        OpenThree();
        Click(View("A"));
        ClickWith(View("B"), RawInputModifiers.Shift);
        Press(Key.C, RawInputModifiers.Control);
        // Below A and left of C: the middle of the pair of copies lands here.
        var spot = Corner(View("C"), -200, 50);
        window.MouseMove(spot);
        Press(Key.V, RawInputModifiers.Control);
        Assert.Equal(5, Session.Tab!.Tiles.Count());
        var copies = Session.SelectedTiles;
        Assert.Equal((400, 40), (copies[1].X - copies[0].X, copies[1].Y - copies[0].Y));
        Assert.True(copies[0].Y > 500);

        Click(Corner(View("C"), 20, -60), MouseButton.Right);
        Assert.Empty(Selected);
        var menu = window.GetVisualDescendants().OfType<MenuItem>().Concat(OpenMenus()).Select(i => i.Header as string).ToList();
        foreach (string item in new[] { "Add Tile", "Paste", "Select All", "Show Grid", "Canvas Size…" }) Assert.Contains(item, menu);
    }

    private IEnumerable<MenuItem> OpenMenus() => window.GetVisualDescendants().OfType<Control>().Select(c => c.ContextMenu)
        .Concat(window.GetVisualDescendants().OfType<OverlayLayer>().SelectMany(l => l.GetVisualDescendants()).OfType<ContextMenu>())
        .OfType<ContextMenu>().SelectMany(m => m.Items.OfType<MenuItem>());

    [AvaloniaFact]
    public void The_inspector_formats_several_tiles_and_says_what_is_mixed()
    {
        OpenThree();
        Tile("A").CornerRadius = 30;
        Tile("B").Json["textFontWeight"] = "bold";
        Tile("C").Json["border"] = new System.Text.Json.Nodes.JsonObject { ["color"] = RelayColor.White.ToJson(), ["width"] = 4.0 };
        // C is the tile on show, so its border color can be changed for all of them.
        Session.SelectTiles([Tile("C").Id, Tile("A").Id, Tile("B").Id]);
        Session.ResizeSelectedTiles(320, null);
        Session.PlaceTiles([new(Tile("A").Id, new(400, 300, 320, 260))], "x");
        Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);
        Assert.True(Shows("3 Tiles") && Shows("Mixed") && Shows("Reset Style of Tiles"));
        Assert.False(Shows("Modules in Tile") || Shows("Set as Default Style"));
        Snapshot("inspector-several");

        Assert.Equal("320", Find<TextBox>("Tile width").Text);
        Assert.Equal(-1, Find<ComboBox>("Font weight").SelectedIndex);
        var height = ScrolledTo(Find<TextBox>("Tile height"));
        Assert.Equal("", height.Text);
        // Leaving a mixed size empty changes nothing.
        height.Focus();
        Press(Key.Enter);
        Assert.Equal((260, 200), (Tile("A").Height, Tile("B").Height));
        height.Text = "180";
        Press(Key.Enter);
        Assert.All(Session.Tab!.Tiles, t => Assert.Equal((320, 180), (t.Width, t.Height)));

        // C already has the usual radius; Reset still gives it to A.
        Click(ScrolledTo(Find<Button>("Reset corner radius")));
        Assert.All(Session.Tab!.Tiles, t => Assert.Equal(12, t.CornerRadius));
        Assert.Equal("bold", Tile("B").Json.Str("textFontWeight"));
        Assert.Null(Tile("A").Json.Str("textFontWeight"));

        // Tiles without a border get all of one, not just a width.
        var width = ScrolledTo(Find<TextBox>("Border width"));
        width.Focus();
        width.Text = "6";
        Press(Key.Enter);
        Assert.All(Session.Tab!.Tiles, t => Assert.Equal((RelayColor.White, 6.0), t.Border));
    }

    [AvaloniaFact]
    public void The_overview_selects_runs_of_tiles_and_groups()
    {
        OpenTiles((100, 200, 200, 150), (400, 200, 200, 150), (700, 200, 200, 150), (1000, 200, 200, 150));
        Press(Key.S, RawInputModifiers.Control | RawInputModifiers.Alt);
        Button RowOf(string name) => Find<Button>(name);
        Click(RowOf("A"));
        ClickWith(RowOf("C"), RawInputModifiers.Shift);
        Assert.Equal(["A", "B", "C"], Selected);
        ClickWith(RowOf("B"), RawInputModifiers.Control);
        Assert.Equal(["A", "C"], Selected);

        Press(Key.G, RawInputModifiers.Control);
        Assert.True(Shows("Create Tile Group") && Shows("Grouping 2 tiles"));
        Find<TextBox>("Group name").Text = "";
        Settle();
        Assert.False(WithText("Create").IsEnabled);
        Find<TextBox>("Group name").Text = "Band";
        Settle();
        Snapshot("create-group");
        Click(WithText("Create"));
        Assert.Equal("Band", Session.Groups.Single().Name);

        Session.SelectTile(null);
        Click(RowOf("Band"));
        Assert.Equal(["A", "C"], Selected);
        Assert.Equal(Session.Groups[0].Id, Session.SelectedGroupId);
        Snapshot("overview-groups");

        var row = Middle(RowOf("Band"));
        Click(row);
        Click(row);
        Assert.True(Shows("Edit Tile Group") && Shows("Group includes 2 tiles"));
        Click(window.GetVisualDescendants().OfType<Button>().Last(b => AutomationProperties.GetName(b) == "B"));
        Assert.True(Shows("Group includes 3 tiles"));
        Snapshot("edit-group");
        Click(WithText("Save"));
        Assert.Equal(3, Session.Groups[0].TileIds.Count);
    }

    [AvaloniaFact]
    public void The_size_button_fills_a_part_of_the_canvas()
    {
        OpenThree();
        Click(Middle(View("A")));
        Click(Find<Button>("Size"));
        Snapshot("size-picker");
        Assert.Equal(Application.Current!.ActualThemeVariant, window.GetVisualDescendants().OfType<TextBlock>().Single(t => t.Text == "Quarters").ActualThemeVariant);
        Click(Find<Button>("Center Third"));
        Assert.Equal((640, 0, 640, 1080), (Tile("A").X, Tile("A").Y, Tile("A").Width, Tile("A").Height));
        Press(Key.Z, RawInputModifiers.Control);
        Assert.Equal((400, 300), (Tile("A").X, Tile("A").Y));
    }

    [AvaloniaFact]
    public void Alt_dragging_to_an_edge_fills_that_part_of_the_canvas()
    {
        OpenThree();
        var start = Middle(View("A"));
        double zoom = View("A").TransformToVisual(window)!.Value.M11;
        Point At(double x, double y) => start + new Vector(x - Tile("A").X - Tile("A").Width / 2, y - Tile("A").Y - Tile("A").Height / 2) * zoom;
        var (corner, right) = (At(1910, 1070), At(1910, 500));
        window.MouseMove(start);
        window.MouseDown(start, MouseButton.Left, RawInputModifiers.Alt);
        window.MouseMove(corner, RawInputModifiers.Alt | RawInputModifiers.LeftMouseButton);
        Snapshot("region-corner");
        window.MouseUp(corner, MouseButton.Left, RawInputModifiers.Alt);
        Settle();
        Assert.Equal((960, 540, 960, 540), (Tile("A").X, Tile("A").Y, Tile("A").Width, Tile("A").Height));
        Press(Key.Z, RawInputModifiers.Control);

        Session.SelectTiles([Tile("A").Id, Tile("B").Id]);
        Settle();
        // Elsewhere on the tile, or it would be a double-click.
        start += new Vector(40, 30);
        window.MouseMove(start);
        window.MouseDown(start, MouseButton.Left, RawInputModifiers.Alt);
        window.MouseMove(right, RawInputModifiers.Alt | RawInputModifiers.LeftMouseButton);
        Snapshot("region-several");
        window.MouseUp(right, MouseButton.Left, RawInputModifiers.Alt);
        Settle();
        Assert.Equal((960, 0, 960, 530), (Tile("A").X, Tile("A").Y, Tile("A").Width, Tile("A").Height));
        Assert.Equal((960, 550, 960, 530), (Tile("B").X, Tile("B").Y, Tile("B").Width, Tile("B").Height));
        Assert.Equal("Fill Tiles", Session.UndoName);
    }
}
