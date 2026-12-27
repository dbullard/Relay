using System.Text.Json.Nodes;
using Relay.Core.Automation;

namespace Relay.Core;

public enum SessionChange
{
    /// <summary>A value changed; whoever is typing keeps their place.</summary>
    Content,
    /// <summary>The selection, the tab, the document or its tiles changed.</summary>
    Structure,
}

/// <summary>The open dashboard: what is selected, whether it's saved, and undo.</summary>
public sealed class DashboardSession
{
    private sealed record Step(DashboardFile File, long State, string Name);

    private const int UndoLimit = 100;
    private readonly List<Step> undo = [], redo = [];
    private long state, savedState, lastState;
    private string? lastEditKey;
    private DateTime lastEditAt;

    public DashboardFile? File { get; private set; }
    public string? Path { get; private set; }
    public int TabIndex { get; private set; }

    /// <summary>The selected tiles, in the order they were picked.</summary>
    public IReadOnlyList<string> SelectedTileIds { get; private set; } = [];

    /// <summary>The first selected tile, whose values the inspector shows.</summary>
    public string? SelectedTileId
    {
        get => SelectedTileIds.Count > 0 ? SelectedTileIds[0] : null;
        private set => SetSelection(value is null ? [] : [value]);
    }

    /// <summary>The tile group picked in the sidebar, until the selection changes.</summary>
    public string? SelectedGroupId { get; private set; }

    public bool IsLive { get; private set; }

    public event Action<SessionChange>? Changed;
    /// <summary>Another dashboard opened, or this one closed. Undo doesn't raise it.</summary>
    public event Action? Opened;

    public bool IsOpen => File is not null;
    public bool HasUnsavedChanges => File is not null && state != savedState;
    public string Title => Path is null ? "Untitled" : System.IO.Path.GetFileNameWithoutExtension(Path);
    public TabModel? Tab => File is null ? null : File.Tabs[TabIndex];
    public TileModel? SelectedTile => Tab?.Tile(SelectedTileId);
    public IReadOnlyList<TileModel> SelectedTiles => Tab?.Tiles.Where(t => IsSelected(t.Id)).ToList() ?? [];
    public bool IsSelected(string id) => SelectedTileIds.Any(s => Json.SameId(s, id));
    public bool CanEdit => Tab is { } tab && CanChange(tab) && !IsLive;
    private bool CanChange(TabModel tab) => !tab.IsMirror && !IsViewOnly(tab);

    /// <summary>Tabs the person chose to only watch on this computer. Other computers' changes still show.</summary>
    public Func<TabModel, bool> IsViewOnly { get; set; } = _ => false;

    /// <summary>Goes up when another dashboard is opened, so that isn't taken for removed tabs.</summary>
    public int Document { get; private set; }
    public string? UndoName => undo.Count > 0 ? undo[^1].Name : null;
    public string? RedoName => redo.Count > 0 ? redo[^1].Name : null;

    public void New(double width = 1920, double height = 1080) => Open(DashboardFile.CreateNew(width, height), null);
    public void Open(string path) => Open(DashboardFile.Load(path), path);

    public void Open(DashboardFile file, string? path)
    {
        (File, Path, TabIndex, SelectedTileId, IsLive) = (file, path, file.SelectedTabIndex, null, false);
        Document++;
        undo.Clear();
        redo.Clear();
        state = savedState = ++lastState;
        lastEditKey = null;
        Opened?.Invoke();
        Changed?.Invoke(SessionChange.Structure);
    }

    public void Close()
    {
        Document++;
        (File, Path, SelectedTileId, IsLive) = (null, null, null, false);
        Opened?.Invoke();
        Changed?.Invoke(SessionChange.Structure);
    }

    public void Save(string path)
    {
        if (File is null) return;
        // The tab in view is remembered, as on the Mac, but looking at another tab isn't an unsaved change.
        File.SelectedTabIndex = TabIndex;
        File.Save(path);
        Path = path;
        savedState = state;
        lastEditKey = null;
        Changed?.Invoke(SessionChange.Content);
    }

    public void SelectTab(int index)
    {
        if (File is null || index < 0 || index >= File.Tabs.Count || index == TabIndex) return;
        (TabIndex, SelectedTileId) = (index, null);
        Changed?.Invoke(SessionChange.Structure);
    }

    public void SelectTile(string? id)
    {
        if (IsLive || SelectedGroupId is null && SelectedTileIds.Count <= 1 && SelectedTileId == id) return;
        SelectedTileId = id;
        Changed?.Invoke(SessionChange.Structure);
    }

    public void SelectTiles(IEnumerable<string> ids)
    {
        if (IsLive) return;
        SetSelection([.. ids]);
        Changed?.Invoke(SessionChange.Structure);
    }

    /// <summary>Adds a tile to the selection, or takes it out.</summary>
    public void ToggleTile(string id) => SelectTiles(IsSelected(id) ? SelectedTileIds.Where(s => !Json.SameId(s, id)) : SelectedTileIds.Append(id));

    public void SelectAllTiles() => SelectTiles(Tab?.Tiles.Where(t => !t.IsHidden).Select(t => t.Id) ?? []);

    /// <summary>After an undo, or a change from another computer.</summary>
    private void ForgetMissingTiles()
    {
        if (SelectedTileIds.Any(id => Tab!.Tile(id) is null)) SetSelection([.. SelectedTileIds.Where(id => Tab!.Tile(id) is not null)]);
        if (SelectedGroupId is not null && Group(SelectedGroupId) is null) SelectedGroupId = null;
    }

    private void SetSelection(string[] ids) => (SelectedTileIds, SelectedGroupId) = (ids, null);

    public void SetLive(bool live)
    {
        if (File is null || live == IsLive) return;
        (IsLive, SelectedTileId) = (live, null);
        Changed?.Invoke(SessionChange.Structure);
    }

    /// <summary>
    /// Makes one change that Undo can take back. Changes with the same <paramref name="key"/> close
    /// together, such as typing in a field, count as one.
    /// </summary>
    public void Edit(string name, Action change, SessionChange kind = SessionChange.Structure, string? key = null)
    {
        if (!CanEdit) return;
        EditDocument(name, change, kind, key);
    }

    /// <summary>The same for the dashboard as a whole, whatever tab is in view.</summary>
    public void EditDocument(string name, Action change, SessionChange kind = SessionChange.Structure, string? key = null)
    {
        if (File is null || IsLive) return;
        bool continues = key is not null && key == lastEditKey && undo.Count > 0 && DateTime.UtcNow - lastEditAt < TimeSpan.FromSeconds(2);
        if (!continues)
        {
            undo.Add(new(File.Copy(), state, name));
            if (undo.Count > UndoLimit) undo.RemoveAt(0);
        }
        redo.Clear();
        (lastEditKey, lastEditAt) = (key, DateTime.UtcNow);
        change();
        AutomationBoards.MatchButtons(File);
        state = ++lastState;
        Changed?.Invoke(kind);
    }

    public void Undo() => Move(undo, redo);
    public void Redo() => Move(redo, undo);

    private void Move(List<Step> from, List<Step> to)
    {
        if (File is null || IsLive || from.Count == 0) return;
        var step = from[^1];
        from.RemoveAt(from.Count - 1);
        to.Add(new(File, state, step.Name));
        KeepShared(from: File, to: step.File);
        (File, state, lastEditKey) = (step.File, step.State, null);
        TabIndex = Math.Clamp(TabIndex, 0, File.Tabs.Count - 1);
        ForgetMissingTiles();
        Changed?.Invoke(SessionChange.Structure);
    }

    /// <summary>
    /// A shared tab's version says what the other computers have, which going back a step here doesn't change.
    /// A tab this computer only watches stays as it is altogether.
    /// </summary>
    private void KeepShared(DashboardFile from, DashboardFile to)
    {
        foreach (var now in from.Tabs.Where(t => t.SyncGroup is not null))
        {
            if (to.Tabs.FirstOrDefault(t => t.SyncGroup == now.SyncGroup) is not { } tab) continue;
            if (IsViewOnly(now)) TabPatch.Apply(tab.Json, now.Json);
            else
                foreach (string field in SharedTab.Fields)
                {
                    if (now.Json[field] is { } value) tab.Json[field] = value.DeepClone();
                    else tab.Json.Remove(field);
                }
        }
    }

    /// <summary>
    /// Shows another computer's version of a shared tab. It isn't an edit made here, so there's nothing to
    /// undo; the undo steps get it too, and still take back only what was changed here.
    /// </summary>
    public void ApplyShared(string group, JsonObject next)
    {
        if (File?.Tabs.FirstOrDefault(t => t.SyncGroup == group) is not { } tab) return;
        var before = (JsonObject)tab.Json.DeepClone();
        foreach (var steps in new[] { undo, redo })
            for (int i = 0; i < steps.Count; i++)
            {
                if (steps[i].File.Tabs.FirstOrDefault(t => t.SyncGroup == group) is not { } old) continue;
                TabPatch.Apply(old.Json, TabMerge.Rebase(old.Json, before, next));
                steps[i] = steps[i] with { State = ++lastState };
            }
        string Selected() => string.Join('\n', SelectedTiles.Select(t => t.Json.ToJsonString()));
        string selected = Selected();
        TabPatch.Apply(tab.Json, next);
        state = ++lastState;
        lastEditKey = null;
        ForgetMissingTiles();
        Changed?.Invoke(selected == "" || Selected() != selected ? SessionChange.Structure : SessionChange.Content);
    }

    /// <summary>
    /// Keeps what Planning Center just sent, in Live Mode too. It isn't an edit: there's nothing to undo or
    /// save, since it loads again with the dashboard. Undo steps that show the same plan get it as well, so
    /// undoing a moved tile never brings an old rundown back.
    /// </summary>
    /// <param name="key">The selection the data belongs to. Tabs that have moved on to another plan keep theirs.</param>
    public bool StorePlan(string tabId, string key, IReadOnlyDictionary<string, JsonNode?> fields)
    {
        if (File is null) return false;
        bool stored = false;
        foreach (var file in undo.Concat(redo).Select(s => s.File).Prepend(File))
        {
            if (file.Tabs.FirstOrDefault(t => Json.SameId(t.Id, tabId)) is not { IsMirror: false } tab || PcoSnapshot.Key(tab.Json) != key) continue;
            foreach (var (name, value) in fields)
            {
                // The Mac writes the same plan a little differently; that's no reason to send it back and forth.
                if (TabCompare.Same(tab.Json[name], value)) continue;
                if (value is null) tab.Json.Remove(name);
                else tab.Json[name] = value.DeepClone();
            }
            stored |= file == File;
        }
        if (stored) Changed?.Invoke(SessionChange.Content);
        return stored;
    }

    /// <summary>
    /// Keeps the operator's own note on a rundown item, written in Live Mode. Undoing an earlier edit doesn't
    /// take it away.
    /// </summary>
    public void StoreNote(string tabId, string plan, string item, string text, DateTimeOffset now)
    {
        if (File?.Tabs.FirstOrDefault(t => Json.SameId(t.Id, tabId)) is not { } shown || !CanChange(shown)) return;
        if ((shown.Json.Obj("pcoItemNotes")?.Obj("notesByPlanID")?.Obj(plan)?.Str(item) ?? "") == text.Trim()) return;
        foreach (var file in undo.Concat(redo).Select(s => s.File).Prepend(File))
            if (file.Tabs.FirstOrDefault(t => Json.SameId(t.Id, tabId)) is { } tab) RundownRow.SetMyNote(tab.Json, plan, item, text, now);
        savedState = -1;
        Changed?.Invoke(SessionChange.Content);
    }

    /// <summary>Whether someone here may change this tab's own content.</summary>
    public bool Allows(TabModel tab) => CanChange(tab);

    // Automation

    /// <summary>The board Automation View shows for the tab in view. Null for another computer’s tab that is only watched.</summary>
    public AutomationGraph? Board => File is null || Tab is not { IsMirror: false } tab ? null : AutomationBoards.For(File, tab)?.Graph
        ?? new AutomationGraph(AutomationGraph.Create());

    public void EditBoard(string name, Action<AutomationGraph> change, SessionChange kind = SessionChange.Structure, string? key = null) =>
        Edit(name, () => change(AutomationBoards.ForEditing(File!, Tab!)), kind, key);

    /// <summary>
    /// Keeps what running automations changed, such as a Counter's count, in Live Mode too. It can't be
    /// undone, and undoing an edit doesn't bring an old count back.
    /// </summary>
    /// <param name="tabId">The tab whose own board it is, or null for the board every tab shares.</param>
    public void StoreAutomation(string? tabId, string nodeId, Action<JsonObject> change, bool isUnsavedChange = true)
    {
        if (File is null) return;
        foreach (var file in undo.Concat(redo).Select(s => s.File).Prepend(File))
        {
            if (AutomationBoards.Find(file, tabId) is not { } graph || !graph.Nodes.TryGetValue(nodeId, out var node) || node.Kind.Table is null) continue;
            change(graph.SettingsToEdit(node));
        }
        if (!isUnsavedChange) return;
        bool wasSaved = !HasUnsavedChanges;
        savedState = -1;
        if (wasSaved) Changed?.Invoke(SessionChange.Content);
    }

    // Tabs

    public void AddTab() => EditDocument("New Tab", () =>
    {
        File!.TabArray.Add(TabModel.Create($"Tab {File.Tabs.Count + 1}"));
        foreach (var roster in Rosters.In(File)) Rosters.Attach(File.Tabs[^1], roster.Id, true);
        (TabIndex, SelectedTileId) = (File.Tabs.Count - 1, null);
    }, SessionChange.Structure);

    /// <summary>For a change that adds or removes tabs: the one to show after it.</summary>
    public void KeepTabInView(int index) =>
        (TabIndex, SelectedTileId) = (Math.Clamp(index, 0, File!.Tabs.Count - 1), null);

    public void MoveTab(int by) => SelectTab(TabIndex + by);

    public void RenameTab(string name) =>
        Edit("Rename Tab", () => Tab!.Name = name, SessionChange.Content, $"tab-name-{Tab?.Id}");

    public void DeleteTab()
    {
        if (File is null || File.Tabs.Count < 2) return;
        Edit("Delete Tab", () =>
        {
            File.TabArray.Remove(Tab!.Json);
            (TabIndex, SelectedTileId) = (Math.Min(TabIndex, File.Tabs.Count - 1), null);
        });
    }

    /// <summary>Keeps the rosters from a copy that was being edited. Undo takes the whole visit back at once.</summary>
    public void EditRosters(DashboardFile edited)
    {
        if (File is not null && !Rosters.Same(File, edited)) EditDocument("Edit Rosters", () => Rosters.Take(File, edited), SessionChange.Structure);
    }

    // Tiles

    /// <summary>Adds a tile in the free spot nearest <paramref name="center"/>, the middle of what's in view.</summary>
    public void AddTile((double X, double Y)? center = null, JsonObject? module = null)
    {
        if (!CanEdit) return;
        Edit("Add Tile", () =>
        {
            const double width = TileModel.DefaultWidth, height = TileModel.DefaultHeight;
            var (x, y) = FreeSpot(width, height, center);
            var tile = TileModel.Create(NextTileName(), x, y, width, height, module);
            if (File!.Root.Obj("defaultTileStyle") is { } style) TileStyles.Apply(style, tile);
            Tab!.TileArray.Add(tile);
            SelectedTileId = tile.Str("id");
        });
    }

    private string NextTileName()
    {
        var used = Tab!.Tiles.Select(t => t.Name.Trim())
            .Where(n => n.StartsWith("Tile ", StringComparison.Ordinal) && n[5..].All(char.IsAsciiDigit))
            .Select(n => int.TryParse(n[5..], out int i) ? i : 0);
        return $"Tile {Math.Max(Tab.Tiles.Count(), used.DefaultIfEmpty().Max()) + 1}";
    }

    private (double, double) FreeSpot(double width, double height, (double X, double Y)? center)
    {
        const double gap = 20;
        var (cw, ch) = File!.CanvasSize(Tab!);
        double maxX = Math.Max(0, cw - width), maxY = Math.Max(0, ch - height);
        double startX = Math.Clamp((center?.X ?? cw / 2) - width / 2, 0, maxX);
        double startY = Math.Clamp((center?.Y ?? ch / 2) - height / 2, 0, maxY);
        startX = Math.Min(maxX, Math.Round(startX / gap) * gap);
        startY = Math.Min(maxY, Math.Round(startY / gap) * gap);
        var taken = Tab!.Tiles.Where(t => !t.IsHidden).Select(t => new TileRect(t.X, t.Y, t.Width, t.Height)).ToList();
        (double, double) best = (startX, startY);
        double distance = double.MaxValue;
        for (double y = startY % gap; y <= maxY; y += gap)
            for (double x = startX % gap; x <= maxX; x += gap)
            {
                double d = (x - startX) * (x - startX) + (y - startY) * (y - startY);
                if (d < distance && !taken.Any(t => x < t.Right + gap && t.X < x + width + gap && y < t.Bottom + gap && t.Y < y + height + gap))
                    (best, distance) = ((x, y), d);
            }
        return best;
    }

    /// <summary>"Delete Tile", or "Delete Tiles" for several.</summary>
    private static string Named(string verb, int count) => count == 1 ? $"{verb} Tile" : $"{verb} Tiles";

    public void DeleteSelectedTiles()
    {
        var chosen = SelectedTiles;
        if (chosen.Count == 0) return;
        Edit(Named("Delete", chosen.Count), () =>
        {
            foreach (var tile in chosen)
            {
                Tab!.TileArray.Remove(tile.Json);
                LeaveGroups(tile.Id);
            }
            SelectedTileId = null;
        });
    }

    /// <summary>
    /// Only tiles made of modules this app knows: others can hold ids that automations point at, and a
    /// copy with the same ids would make both tiles fire.
    /// </summary>
    public bool CanDuplicate => CanEdit && SelectedTiles is { Count: > 0 } tiles && tiles.All(t => t.Modules.All(m => m.Kind.OnWindows));

    public void DuplicateSelectedTiles()
    {
        if (!CanDuplicate) return;
        var sources = SelectedTiles.Select(t => t.Json).ToList();
        Edit(Named("Duplicate", sources.Count), () => InsertCopies(sources, null));
    }

    private static TileRect RectOf(TileModel t) => new(t.X, t.Y, t.Width, t.Height);

    /// <summary>Moves or resizes tiles as one step.</summary>
    public void PlaceTiles(IReadOnlyList<PlacedTile> tiles, string name, string? key = null)
    {
        if (tiles.Count == 0) return;
        Edit(name, () =>
        {
            foreach (var (id, r) in tiles) Tab!.Tile(id)?.Place(r.X, r.Y, r.Width, r.Height);
        }, SessionChange.Structure, key);
    }

    public void NudgeSelectedTiles(double dx, double dy) =>
        PlaceTiles(SelectedTiles.Select(t => new PlacedTile(t.Id, RectOf(t) with { X = t.X + dx, Y = t.Y + dy })).ToList(),
            Named("Move", SelectedTileIds.Count), "nudge-" + string.Join(',', SelectedTileIds));

    /// <summary>Sets the width or height of every selected tile. Null leaves each tile its own.</summary>
    public void ResizeSelectedTiles(double? width, double? height) =>
        PlaceTiles(SelectedTiles.Select(t => new PlacedTile(t.Id, RectOf(t) with { Width = width ?? t.Width, Height = height ?? t.Height })).ToList(),
            Named("Resize", SelectedTileIds.Count));

    // Arrange. Hidden tiles stay where they are, even when they're part of the selection.

    private List<PlacedTile> Arrangeable => SelectedTiles.Where(t => !t.IsHidden).Select(t => new PlacedTile(t.Id, RectOf(t))).ToList();
    public bool CanArrange => CanEdit && SelectedTileIds.Count >= 2;

    public void AlignTiles(TileAlignment alignment) => PlaceTiles(Arrangement.Align(Arrangeable, alignment), "Align Tiles");
    public void DistributeTiles(bool horizontal) => PlaceTiles(Arrangement.Distribute(Arrangeable, horizontal), "Distribute Tiles");
    public void FillTiles(bool horizontal) => PlaceTiles(Arrangement.Fill(Arrangeable, horizontal), "Fill Tiles");

    /// <summary>Where dropping <paramref name="id"/> in this part of the canvas puts it, and every tile selected with it. Empty when they don't fit.</summary>
    public IReadOnlyList<PlacedTile> TilesIn(CanvasRegion region, string id)
    {
        if (!CanEdit || Tab!.Tile(id) is null) return [];
        var (width, height) = File!.CanvasSize(Tab!);
        var area = region.In(width, height);
        var chosen = Arrangeable;
        return chosen.Count > 1 && chosen.Any(t => Json.SameId(t.Id, id)) ? Arrangement.FillArea(chosen, area) : [new(id, area)];
    }

    public void FillRegion(CanvasRegion region, string id)
    {
        var placed = TilesIn(region, id);
        PlaceTiles(placed, placed.Count > 1 ? "Fill Tiles" : "Resize Tile");
    }

    public void MatchTileSize(MatchDimension dimension)
    {
        if (!CanArrange) return;
        var (width, height) = File!.CanvasSize(Tab!);
        PlaceTiles(Arrangement.MatchSize(Arrangeable, dimension, width, height), "Match Tile Size");
    }

    public void AlignTilesToGrid(double grid) => PlaceTiles(SelectedTiles
        .Select(t => new PlacedTile(t.Id, RectOf(t) with { X = Snapping.Grid(t.X, grid), Y = Snapping.Grid(t.Y, grid) }))
        .Where(p => Tab!.Tile(p.Id) is { } t && RectOf(t) != p.Rect).ToList(), "Align to Grid");

    /// <summary>Acts on the selection, or on every visible tile when nothing is selected.</summary>
    public void ResolveOverlaps(double grid)
    {
        if (!CanEdit) return;
        var (width, height) = File!.CanvasSize(Tab!);
        var visible = Tab!.Tiles.Where(t => !t.IsHidden).ToList();
        bool Moves(TileModel t) => SelectedTileIds.Count == 0 || IsSelected(t.Id);
        PlaceTiles(Arrangement.ResolveOverlaps(visible.Where(Moves).Select(t => new PlacedTile(t.Id, RectOf(t))).ToList(),
            visible.Where(t => !Moves(t)).Select(RectOf), grid, width, height), "Resolve Overlaps");
    }

    /// <summary>Tiles are drawn in order, so a later one is in front.</summary>
    public void MoveSelectedTile(int by) => Edit(by > 0 ? "Bring Forward" : "Send Backward", () =>
    {
        if (SelectedTile is not { } tile) return;
        int from = Tab!.TileArray.IndexOf(tile.Json);
        int to = Math.Clamp(from + by, 0, Tab.TileArray.Count - 1);
        Tab.TileArray.RemoveAt(from);
        Tab.TileArray.Insert(to, tile.Json);
    });

    public void EditTile(string name, Action<TileModel> change, SessionChange kind = SessionChange.Content, string? key = null)
    {
        if (SelectedTile is { } tile) Edit(name, () => change(tile), kind, key is null ? null : $"{key}-{tile.Id}");
    }

    /// <summary>Makes the same change to every selected tile.</summary>
    public void EditTiles(string name, Action<TileModel> change, SessionChange kind = SessionChange.Content, string? key = null)
    {
        var chosen = SelectedTiles;
        if (chosen.Count == 0) return;
        Edit(name, () =>
        {
            foreach (var tile in chosen) change(tile);
        }, kind, key is null ? null : $"{key}-{string.Join(',', SelectedTileIds)}");
    }

    public void SetTilesHidden(IReadOnlyList<string> ids, bool hidden)
    {
        var changed = ids.Select(id => Tab?.Tile(id)).OfType<TileModel>().Where(t => t.IsHidden != hidden).ToList();
        if (changed.Count == 0) return;
        Edit(Named(hidden ? "Hide" : "Show", changed.Count), () =>
        {
            foreach (var tile in changed) tile.IsHidden = hidden;
            if (hidden) SetSelection([.. SelectedTileIds.Where(s => !ids.Any(id => Json.SameId(id, s)))]);
        });
    }

    /// <summary>Hides the selected tiles, or shows them when all of them are hidden.</summary>
    public void ToggleSelectedTilesHidden() => SetTilesHidden(SelectedTileIds, SelectedTiles.Any(t => !t.IsHidden));

    public void ShowAllTiles() => Edit("Show Tiles", () =>
    {
        foreach (var tile in Tab!.Tiles.Where(t => t.IsHidden)) tile.IsHidden = false;
    });

    // Copy and paste

    private List<JsonObject> copiedTiles = [];
    private JsonObject? copiedStyle;
    public bool HasCopiedTiles => copiedTiles.Count > 0;
    public bool HasCopiedStyle => copiedStyle is not null;

    public void CopySelectedTiles()
    {
        if (CanDuplicate) copiedTiles = SelectedTiles.Select(t => (JsonObject)t.Json.DeepClone()).ToList();
    }

    /// <param name="center">Where the middle of the copies goes, such as the pointer. Without it they go where they were copied from, or beside that.</param>
    public void PasteTiles((double X, double Y)? center = null)
    {
        if (copiedTiles.Count == 0 || !CanEdit) return;
        Edit(Named("Paste", copiedTiles.Count), () =>
        {
            InsertCopies(copiedTiles, center);
            foreach (var tile in SelectedTiles) tile.IsHidden = false;
        });
    }

    private void InsertCopies(IReadOnlyList<JsonObject> sources, (double X, double Y)? center)
    {
        var (width, height) = File!.CanvasSize(Tab!);
        var rects = sources.Select(s => RectOf(new TileModel(s))).ToList();
        var box = Arrangement.Bounds(rects);
        (double X, double Y) by;
        if (center is { } middle)
        {
            var spot = Arrangement.Inside(box with { X = Math.Round(middle.X - box.Width / 2), Y = Math.Round(middle.Y - box.Height / 2) }, width, height);
            by = (spot.X - box.X, spot.Y - box.Y);
        }
        else by = Arrangement.FreeGroupMove(rects, Tab!.Tiles.Where(t => !t.IsHidden).Select(RectOf).ToList(), width, height) ?? (30, 30);
        var added = new List<string>();
        foreach (var source in sources)
        {
            var copy = (JsonObject)source.DeepClone();
            var tile = new TileModel(copy);
            copy["id"] = Json.NewId();
            copy["offset"] = Json.Pair(tile.X + by.X, tile.Y + by.Y);
            foreach (var module in tile.Modules) GiveNewId(module);
            Tab!.TileArray.Add(copy);
            added.Add(tile.Id);
        }
        SetSelection([.. added]);
    }

    private static void GiveNewId(ModuleModel module)
    {
        module.Json["id"] = Json.NewId();
        if (module.Settings.ContainsKey("id")) module.Settings["id"] = Json.NewId();
        // Automations are linked to a button by its id, so a copy starts with none.
        foreach (var button in (module.Settings.Arr("buttons") ?? []).OfType<JsonObject>())
        {
            button["id"] = Json.NewId();
            foreach (var action in (button.Arr("actions") ?? []).OfType<JsonObject>()) action["id"] = Json.NewId();
        }
    }

    public void CopyStyle()
    {
        if (SelectedTileIds.Count == 1 && SelectedTile is { } tile) copiedStyle = TileStyles.Read(tile.Json);
    }

    public void PasteStyle()
    {
        if (copiedStyle is { } style) EditTiles("Paste Style", t => TileStyles.Apply(style, t.Json), SessionChange.Structure);
    }

    public bool HasDefaultStyle => File?.Root.Obj("defaultTileStyle") is not null;

    public void ResetStyle() => EditTiles("Reset Style", t => TileStyles.Apply(
        File!.Root.Obj("defaultTileStyle") ?? TileStyles.Read(TileModel.Create("", 0, 0, 1, 1, null)), t.Json), SessionChange.Structure);

    public void SetDefaultStyle()
    {
        if (SelectedTileIds.Count == 1 && SelectedTile is { } tile)
            EditDocument("Set as Default Style", () => File!.Root["defaultTileStyle"] = TileStyles.Read(tile.Json), SessionChange.Structure);
    }

    public void ClearDefaultStyle() =>
        EditDocument("Clear Default Style", () => File!.Root.Remove("defaultTileStyle"), SessionChange.Structure);

    // Tile groups

    public IReadOnlyList<TileGroupModel> Groups =>
        (Tab?.Json.Arr("tileGroups") ?? []).OfType<JsonObject>().Select(g => new TileGroupModel(g)).ToList();

    private TileGroupModel? Group(string id) => Groups.FirstOrDefault(g => Json.SameId(g.Id, id));

    /// <summary>"Group", then "Group 2" and so on.</summary>
    public string NextGroupName()
    {
        var used = Groups.Select(g => g.Name).ToHashSet();
        string name = "Group";
        for (int i = 2; used.Contains(name); i++) name = $"Group {i}";
        return name;
    }

    /// <summary>The group's tiles that are still in the tab, in drawing order.</summary>
    public IReadOnlyList<string> TilesIn(TileGroupModel group)
    {
        var ids = group.TileIds;
        return Tab?.Tiles.Select(t => t.Id).Where(id => ids.Any(g => Json.SameId(g, id))).ToList() ?? [];
    }

    public void SelectGroup(TileGroupModel group)
    {
        var ids = TilesIn(group);
        if (IsLive || ids.Count == 0) return;
        SetSelection([.. ids]);
        SelectedGroupId = group.Id;
        Changed?.Invoke(SessionChange.Structure);
    }

    /// <summary>A tile is in one group at a time, so grouping takes it out of any other.</summary>
    public void GroupSelectedTiles(string name, RelayColor color)
    {
        var ids = SelectedTiles.Select(t => t.Id).ToList();
        if (ids.Count == 0 || string.IsNullOrWhiteSpace(name)) return;
        Edit("Create Tile Group", () =>
        {
            foreach (string id in ids) LeaveGroups(id);
            if (Tab!.Json.Arr("tileGroups") is not { } groups) Tab.Json["tileGroups"] = groups = [];
            groups.Add(TileGroupModel.Create(name.Trim(), color, ids));
        });
    }

    public void EditGroup(string id, string name, RelayColor color, IReadOnlyList<string> tileIds)
    {
        if (tileIds.Count == 0 || string.IsNullOrWhiteSpace(name)) return;
        Edit("Edit Tile Group", () => Group(id)?.Set(name.Trim(), color, tileIds));
    }

    public void DeleteGroup(string id) => Edit("Delete Tile Group", () =>
    {
        if (Group(id) is { } group) Tab!.Json.Arr("tileGroups")!.Remove(group.Json);
        if (Json.SameId(SelectedGroupId, id)) SelectedGroupId = null;
    });

    private void LeaveGroups(string tileId)
    {
        foreach (var group in Groups)
        {
            if (group.Json.Arr("tileIds") is not { } ids) continue;
            foreach (var entry in ids.Where(n => n is JsonValue v && v.TryGetValue(out string? s) && Json.SameId(s, tileId)).ToList()) ids.Remove(entry);
            if (ids.Count == 0) Tab!.Json.Arr("tileGroups")!.Remove(group.Json);
        }
    }

    // Modules

    public void AddModule(JsonObject module) => EditModules("Add Module", list => list.Add(new ModuleModel(module)));

    public void DeleteModule(string id) => EditModules("Delete Module", list => list.RemoveAll(m => Json.SameId(m.Id, id)));

    public void DuplicateModule(string id) => EditModules("Duplicate Module", list =>
    {
        int i = list.FindIndex(m => Json.SameId(m.Id, id));
        if (i < 0 || !list[i].Kind.OnWindows) return;
        var copy = new ModuleModel((JsonObject)list[i].Json.DeepClone());
        GiveNewId(copy);
        list.Insert(i + 1, copy);
    });

    public void MoveModule(string id, int to) => EditModules("Move Module", list =>
    {
        int from = list.FindIndex(m => Json.SameId(m.Id, id));
        if (from < 0) return;
        var module = list[from];
        list.RemoveAt(from);
        list.Insert(Math.Clamp(to, 0, list.Count), module);
    });

    private void EditModules(string name, Action<List<ModuleModel>> change) => EditTile(name, tile =>
    {
        var list = tile.Modules.ToList();
        change(list);
        var modules = new JsonArray();
        for (int i = 0; i < list.Count; i++)
        {
            list[i].Json.Parent?.AsArray().Remove(list[i].Json);
            list[i].Json["order"] = i;
            modules.Add(list[i].Json);
        }
        tile.Json["modules"] = modules;
    }, SessionChange.Structure);

    // Canvas

    public void SetCanvasSize(double width, double height) =>
        Edit("Canvas Size", () => Tab!.Json["canvasSize"] = Json.Pair(width, height));

    /// <summary>Guides belong to the dashboard, not to a tab.</summary>
    public IEnumerable<GuideModel> Guides => (File?.Root.Arr("canvasGuides") ?? []).OfType<JsonObject>().Select(g => new GuideModel(g));

    public void AddGuide(bool vertical, double position) => EditDocument("Add Guide", () =>
    {
        if (File!.Root.Arr("canvasGuides") is not { } guides) File.Root["canvasGuides"] = guides = [];
        guides.Add(new JsonObject
        {
            ["id"] = Json.NewId(), ["orientation"] = vertical ? "vertical" : "horizontal", ["position"] = position,
        });
    }, SessionChange.Structure);

    public void MoveGuide(GuideModel guide, double position) =>
        EditDocument("Move Guide", () => guide.Json["position"] = position, SessionChange.Structure);

    public void DeleteGuide(GuideModel guide) =>
        EditDocument("Delete Guide", () => File!.Root.Arr("canvasGuides")!.Remove(guide.Json), SessionChange.Structure);
}
