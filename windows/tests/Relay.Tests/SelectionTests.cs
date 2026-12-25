using Relay.Core;
using Xunit;

namespace Relay.Tests;

/// <summary>Selecting, moving, arranging and grouping several tiles.</summary>
public class SelectionTests
{
    /// <summary>A dashboard with a tile at each place, named A, B, C and so on.</summary>
    private static DashboardSession Open(params (double X, double Y, double Width, double Height)[] tiles)
    {
        var session = new DashboardSession();
        session.New(1920, 1080);
        foreach (var (x, y, w, h) in tiles)
            session.Tab!.TileArray.Add(TileModel.Create(((char)('A' + session.Tab.TileArray.Count)).ToString(), x, y, w, h, null));
        return session;
    }

    private static TileModel Tile(DashboardSession session, string name) => session.Tab!.Tiles.Single(t => t.Name == name);

    private static void Select(DashboardSession session, string names) => session.SelectTiles(names.Select(n => Tile(session, n.ToString()).Id));

    private static string Selected(DashboardSession session) => string.Concat(session.SelectedTiles.Select(t => t.Name));

    private static (double, double, double, double)[] Rects(DashboardSession session) =>
        session.Tab!.Tiles.Select(t => (t.X, t.Y, t.Width, t.Height)).ToArray();

    [Fact]
    public void Tiles_are_added_to_and_taken_out_of_the_selection()
    {
        var session = Open((0, 0, 100, 100), (200, 0, 100, 100), (400, 0, 100, 100));
        session.ToggleTile(Tile(session, "C").Id);
        session.ToggleTile(Tile(session, "A").Id);
        Assert.Equal(("AC", "C"), (Selected(session), session.SelectedTile!.Name));
        session.ToggleTile(Tile(session, "C").Id);
        Assert.Equal("A", Selected(session));
        Tile(session, "B").IsHidden = true;
        session.SelectAllTiles();
        Assert.Equal("AC", Selected(session));
        session.SelectTile(Tile(session, "C").Id);
        Assert.Equal("C", Selected(session));
    }

    [Fact]
    public void Undo_takes_tiles_that_are_gone_out_of_the_selection()
    {
        var session = Open((0, 0, 100, 100), (200, 0, 100, 100));
        Select(session, "AB");
        session.DuplicateSelectedTiles();
        session.ToggleTile(session.Tab!.Tiles.First().Id);
        Assert.Equal(3, session.SelectedTileIds.Count);
        session.Undo();
        Assert.Equal("A", Selected(session));
    }

    [Fact]
    public void Several_tiles_change_in_one_undo_step()
    {
        var session = Open((0, 0, 100, 100), (200, 50, 120, 140), (400, 0, 100, 100));
        var before = Rects(session);
        Select(session, "AB");
        session.NudgeSelectedTiles(1, 0);
        session.NudgeSelectedTiles(1, 0);
        Assert.Equal([(2, 0, 100, 100), (202, 50, 120, 140), (400, 0, 100, 100)], Rects(session));
        session.Undo();
        Assert.Equal(before, Rects(session));

        session.ResizeSelectedTiles(null, 90);
        Assert.Equal([(0, 0, 100, 90), (200, 50, 120, 90), (400, 0, 100, 100)], Rects(session));
        session.EditTiles("x", t => t.CornerRadius = 3);
        Assert.Equal([3, 3, 12], session.Tab!.Tiles.Select(t => t.CornerRadius));
        session.DeleteSelectedTiles();
        Assert.Equal("C", session.Tab!.Tiles.Single().Name);
        session.Undo();
        Assert.Equal(3, session.Tab!.Tiles.Count());
    }

    [Fact]
    public void Copies_of_several_tiles_keep_their_places_and_land_on_free_canvas()
    {
        var session = Open((100, 100, 100, 100), (250, 140, 100, 100));
        Select(session, "AB");
        session.CopySelectedTiles();
        session.PasteTiles();
        Assert.Equal(2, session.SelectedTileIds.Count);
        var copies = session.SelectedTiles;
        Assert.Equal((150, 40), (copies[1].X - copies[0].X, copies[1].Y - copies[0].Y));
        var all = session.Tab!.Tiles.Select(t => new TileRect(t.X, t.Y, t.Width, t.Height)).ToList();
        for (int i = 0; i < all.Count; i++) Assert.DoesNotContain(all.Skip(i + 1), other => Arrangement.Overlaps(all[i], other));

        session.PasteTiles((1000, 600));
        Assert.Equal((875, 530), (session.SelectedTiles[0].X, session.SelectedTiles[0].Y));
    }

    [Fact]
    public void Style_is_copied_from_one_tile_to_several()
    {
        var session = Open((0, 0, 100, 100), (200, 0, 100, 100), (400, 0, 100, 100));
        Tile(session, "A").CornerRadius = 30;
        Select(session, "A");
        session.CopyStyle();
        Select(session, "BC");
        session.CopyStyle();
        session.SetDefaultStyle();
        Assert.False(session.HasDefaultStyle);
        session.PasteStyle();
        Assert.Equal([30, 30, 30], session.Tab!.Tiles.Select(t => t.CornerRadius));
        session.ResetStyle();
        Assert.Equal([30, 12, 12], session.Tab!.Tiles.Select(t => t.CornerRadius));
    }

    [Fact]
    public void Hiding_several_tiles_takes_them_out_of_the_selection()
    {
        var session = Open((0, 0, 100, 100), (200, 0, 100, 100));
        Select(session, "AB");
        session.ToggleSelectedTilesHidden();
        Assert.All(session.Tab!.Tiles, t => Assert.True(t.IsHidden));
        Assert.Empty(session.SelectedTileIds);
        Select(session, "AB");
        session.ToggleSelectedTilesHidden();
        Assert.All(session.Tab!.Tiles, t => Assert.False(t.IsHidden));
    }

    [Theory]
    [InlineData(TileAlignment.Left, 100, 100, 100, 300)]
    [InlineData(TileAlignment.HorizontalCenters, 250, 100, 200, 300)]
    [InlineData(TileAlignment.Right, 400, 100, 300, 300)]
    [InlineData(TileAlignment.Top, 100, 100, 300, 100)]
    [InlineData(TileAlignment.VerticalCenters, 100, 150, 300, 100)]
    [InlineData(TileAlignment.Bottom, 100, 200, 300, 100)]
    public void Align(TileAlignment alignment, double ax, double ay, double bx, double by)
    {
        // Together they cover 100...500 across. B is lower, except in the vertical cases where it is the taller one.
        bool vertical = alignment >= TileAlignment.Top;
        var session = vertical ? Open((100, 150, 100, 100), (300, 100, 200, 200)) : Open((100, 100, 100, 100), (300, 300, 200, 200));
        Select(session, "AB");
        session.AlignTiles(alignment);
        Assert.Equal([(ax, ay), (bx, by)], session.Tab!.Tiles.Select(t => (t.X, t.Y)));
    }

    [Fact]
    public void Match_size_uses_the_largest_and_stays_on_the_canvas()
    {
        var session = Open((100, 100, 100, 200), (1800, 100, 100, 100), (400, 100, 300, 50));
        Select(session, "ABC");
        session.MatchTileSize(MatchDimension.Width);
        Assert.Equal([(100, 100, 300, 200), (1620, 100, 300, 100), (400, 100, 300, 50)], Rects(session));
        session.MatchTileSize(MatchDimension.Both);
        Assert.All(session.Tab!.Tiles, t => Assert.Equal((300, 200), (t.Width, t.Height)));
    }

    [Fact]
    public void Distribute_evens_out_the_gaps()
    {
        var session = Open((0, 0, 100, 100), (110, 0, 100, 100), (500, 0, 100, 100));
        Select(session, "ABC");
        session.DistributeTiles(true);
        Assert.Equal([0, 250, 500], session.Tab!.Tiles.Select(t => t.X));

        // Too close together to fit: the row grows, with the usual gap.
        var tight = Open((0, 0, 100, 100), (50, 0, 100, 100), (100, 0, 100, 100));
        Select(tight, "ABC");
        tight.DistributeTiles(true);
        Assert.Equal([0, 120, 240], tight.Tab!.Tiles.Select(t => t.X));
    }

    // The Mac's numbers, from DashboardTileArrangementTests.
    [Theory]
    [InlineData(3, 3, 1)]
    [InlineData(4, 4, 1)]
    [InlineData(5, 3, 2)]
    [InlineData(6, 3, 2)]
    [InlineData(7, 3, 3)]
    [InlineData(9, 3, 3)]
    [InlineData(10, 4, 3)]
    public void Fill_uses_one_line_up_to_four_tiles_and_then_a_grid(int count, int main, int cross)
    {
        Assert.Equal((main, cross), Arrangement.IdealShape(count, true));
        Assert.Equal((cross, main), Arrangement.IdealShape(count, false));
    }

    [Fact]
    public void Fill_covers_the_same_area_in_reading_order()
    {
        // Seven tiles, a little out of line, covering 0...940 by 0...640.
        PlacedTile At(int i, double x, double y, double w = 200, double h = 150) => new(i.ToString(), new(x, y, w, h));
        PlacedTile[] tiles = [At(0, 0, 8), At(1, 300, 0), At(2, 600, 4), At(3, 0, 212), At(4, 300, 200), At(5, 740, 205), At(6, 20, 490)];
        var filled = Arrangement.Fill(tiles.Reverse().ToArray(), true).OrderBy(t => t.Id).Select(t => t.Rect).ToList();
        Assert.Equal(
        [
            new(0, 0, 300, 200), new(320, 0, 300, 200), new(640, 0, 300, 200),
            new(0, 220, 300, 200), new(320, 220, 300, 200), new(640, 220, 300, 200),
            new(0, 440, 940, 200),
        ], filled);

        var icon = Arrangement.PreviewPanes(7, true, 940, 640);
        for (int i = 0; i < 7; i++)
        {
            Assert.Equal(filled[i].X / 940, icon[i].X, 6);
            Assert.Equal(filled[i].Bottom / 640, icon[i].Bottom, 6);
        }
        Assert.False(Arrangement.CanFill(5, true, 10, 10));
        Assert.False(Arrangement.CanFill(1, true, 1200, 800));
        Assert.True(Arrangement.CanFill(20, true, 800, 600));
    }

    [Fact]
    public void Align_to_grid_and_resolve_overlaps()
    {
        var session = Open((103, 98, 100, 100), (109, 101, 100, 100), (600, 600, 100, 100));
        Select(session, "A");
        session.AlignTilesToGrid(20);
        Assert.Equal((100, 100), (Tile(session, "A").X, Tile(session, "A").Y));
        session.SelectTile(null);
        session.ResolveOverlaps(20);
        var rects = session.Tab!.Tiles.Select(t => new TileRect(t.X, t.Y, t.Width, t.Height)).ToList();
        Assert.Equal((new(100, 100, 100, 100), new(600, 600, 100, 100)), (rects[0], rects[2]));
        Assert.False(Arrangement.Overlaps(rects[0], rects[1]));
    }

    [Fact]
    public void Groups()
    {
        var session = Open((0, 0, 100, 100), (200, 0, 100, 100), (400, 0, 100, 100));
        Select(session, "AB");
        Assert.Equal("Group", session.NextGroupName());
        session.GroupSelectedTiles("Group", TileGroupModel.Blue);
        Assert.Equal("Group 2", session.NextGroupName());

        // A tile is in one group at a time.
        Select(session, "BC");
        session.GroupSelectedTiles(" Band ", TileGroupModel.Blue);
        Assert.Equal([("Group", 1), ("Band", 2)], session.Groups.Select(g => (g.Name, g.TileIds.Count)));
        session.SelectGroup(session.Groups[0]);
        Assert.Equal(("A", session.Groups[0].Id), (Selected(session), session.SelectedGroupId));

        session.EditGroup(session.Groups[0].Id, "Front", TileGroupModel.Blue, [Tile(session, "A").Id]);
        Assert.Equal("Front", session.Groups[0].Name);
        // A group goes with its last tile.
        session.DeleteSelectedTiles();
        Assert.Equal("Band", session.Groups.Single().Name);
        session.DeleteGroup(session.Groups[0].Id);
        Assert.Empty(session.Groups);
        Assert.Equal(2, session.Tab!.Tiles.Count());
    }

    [Fact]
    public void Moving_a_tile_without_a_saved_size_does_not_give_it_one()
    {
        var session = Open((0, 0, 100, 100), (200, 0, 100, 100));
        Tile(session, "A").Json.Remove("size");
        Select(session, "AB");
        session.NudgeSelectedTiles(5, 5);
        Assert.False(Tile(session, "A").Json.ContainsKey("size"));
        Assert.Equal(5, Tile(session, "A").X);
    }
}
