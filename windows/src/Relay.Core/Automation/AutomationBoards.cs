using System.Text.Json.Nodes;

namespace Relay.Core.Automation;

/// <param name="TabId">The tab whose own board this is, or null for the board every tab shares.</param>
public sealed record Board(string? TabId, AutomationGraph Graph);

/// <summary>
/// Which automations a dashboard has. Tabs share one board. Dashboards from before that kept a board per tab,
/// and those tabs keep theirs here.
/// </summary>
public static class AutomationBoards
{
    private const string Shared = "universalGraph";

    /// <summary>A tab set to its own board that never put anything on it uses the shared one.</summary>
    public static bool HasOwnBoard(TabModel tab) => tab.Json.Str("automationMode") != "universal"
        && tab.Json.Obj("graph") is { } graph && new AutomationGraph(graph).HasContent;

    private static AutomationGraph SharedGraph(DashboardFile file, JsonObject json) => new(json, TileNodes(file, json));

    /// <summary>People, Planning Center and similar tiles show on the shared board as one node per tab.</summary>
    private static List<GraphNode> TileNodes(DashboardFile file, JsonObject json)
    {
        var keys = (json.Arr("enabledModuleGroupKeys") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : null).OfType<string>().ToList();
        var nodes = new List<GraphNode>();
        foreach (var tab in file.Tabs.Where(t => !t.IsMirror && !HasOwnBoard(t)))
        {
            nodes.AddRange(keys.Select(key => new GraphNode(AutomationGraph.TileNodeId(tab.Id, key), NodeCatalog.Info(key), true)));
            nodes.AddRange(Own(tab, json));
        }
        return [.. nodes.DistinctBy(n => n.Id, StringComparer.OrdinalIgnoreCase)];
    }

    /// <summary>The nodes that come with a tab's tiles: one for each Button module, and one for its Live Transcription.</summary>
    /// <param name="graph">
    /// The board. An SPL Meter's or a wireless tile's node, which can also be added by hand, only shows when the
    /// board has settings for it or a link from it.
    /// </param>
    private static IEnumerable<GraphNode> Own(TabModel tab, JsonObject graph)
    {
        foreach (var (key, types) in triggerTiles)
        {
            if (!tab.Tiles.SelectMany(t => t.Modules).Any(m => types.Contains(m.Type))) continue;
            string node = AutomationGraph.TileNodeId(tab.Id, key);
            var kind = NodeCatalog.Info(key);
            if (graph.Obj(kind.Table!)?.Any(s => Json.SameId(s.Key, node)) == true
                || (graph.Arr("links") ?? []).OfType<JsonObject>().Any(l => Json.SameId(Ports.Owner(l.Str("fromPortId") ?? ""), node))) yield return new(node, kind, true);
        }
        if (Hears(tab)) yield return new(AutomationGraph.TileNodeId(tab.Id, NodeCatalog.Transcription), NodeCatalog.Info(NodeCatalog.Transcription), true);
        foreach (string id in Buttons(tab)) yield return new(id, NodeCatalog.Info(NodeCatalog.Button), true);
    }

    private static readonly (string Key, string[] Types)[] triggerTiles =
        [("moduleGroup.dbThreshold", ["dbReader"]), ("moduleGroup.shure", ["shureWireless", "shureOverview"]), ("moduleGroup.sennheiser", ["sennheiserWireless"])];

    private static bool Hears(TabModel tab) => tab.Tiles.SelectMany(t => t.Modules).Any(m => m.Type == "liveTranscription");

    private static IEnumerable<string> Buttons(TabModel tab) => tab.Tiles.SelectMany(t => t.Modules).Where(m => m.Type == "button").Select(m => m.Id);

    public static Board? For(DashboardFile file, TabModel tab) =>
        HasOwnBoard(tab) ? new(tab.Id, OwnGraph(tab)) : file.Root.Obj(Shared) is { } json ? new(null, SharedGraph(file, json))
        : Own(tab, []).Any() ? new(null, SharedGraph(file, AutomationGraph.Create())) : null;

    private static AutomationGraph OwnGraph(TabModel tab) =>
        new(tab.Json.Obj("graph")!, Own(tab, tab.Json.Obj("graph")!).ToList());

    public static AutomationGraph? Find(DashboardFile file, string? tabId)
    {
        if (tabId is null) return file.Root.Obj(Shared) is { } json ? SharedGraph(file, json) : null;
        return file.Tabs.FirstOrDefault(t => Json.SameId(t.Id, tabId)) is { IsMirror: false } tab && HasOwnBoard(tab) ? OwnGraph(tab) : null;
    }

    /// <summary>The tab's board in the file, made if there was none.</summary>
    public static AutomationGraph ForEditing(DashboardFile file, TabModel tab)
    {
        if (HasOwnBoard(tab)) return OwnGraph(tab);
        tab.Json["automationMode"] = "universal";
        if (file.Root.Obj(Shared) is not { } json) file.Root[Shared] = json = AutomationGraph.Create();
        return SharedGraph(file, json);
    }

    /// <summary>Every board that runs here. A tab joined from another computer brings its own board along, which runs there.</summary>
    public static IReadOnlyList<Board> Running(DashboardFile file)
    {
        var boards = new List<Board>();
        if (Find(file, null) is { } shared) boards.Add(new(null, shared));
        boards.AddRange(file.Tabs.Where(t => !t.IsMirror && !t.RunsElsewhere && HasOwnBoard(t)).Select(t => new Board(t.Id, OwnGraph(t))));
        return boards;
    }

    /// <summary>Gives each Button tile its node, and takes away the nodes of tiles that are gone.</summary>
    public static void MatchButtons(DashboardFile file)
    {
        var everywhere = file.Tabs.SelectMany(Buttons).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var shared = file.Tabs.Where(t => !t.IsMirror && !HasOwnBoard(t)).ToList();
        if (file.Root.Obj(Shared) is null && shared.SelectMany(Buttons).Any()) file.Root[Shared] = AutomationGraph.Create();
        if (file.Root.Obj(Shared) is { } json) Match(json, shared.SelectMany(Buttons), everywhere);
        foreach (var tab in file.Tabs.Where(t => !t.IsMirror && !t.RunsElsewhere && HasOwnBoard(t))) Match(tab.Json.Obj("graph")!, Buttons(tab), everywhere);
    }

    private static void Match(JsonObject json, IEnumerable<string> buttons, HashSet<string> everywhere)
    {
        var graph = new AutomationGraph(json);
        graph.RemoveTileNodes(graph.Nodes.Values.Where(n => n.Kind.Key == NodeCatalog.Button && !everywhere.Contains(n.Id)).Select(n => n.Id).ToList());
        foreach (string id in buttons.Where(id => !graph.Nodes.ContainsKey(id)).ToList())
        {
            double y = graph.Positions().Where(p => graph.Nodes.GetValueOrDefault(p.Key)?.Kind.Key == NodeCatalog.Button).Select(p => p.Value.Y + 260).DefaultIfEmpty(200).Max();
            graph.Add(NodeCatalog.Button, -200, y, id);
        }
    }
}
