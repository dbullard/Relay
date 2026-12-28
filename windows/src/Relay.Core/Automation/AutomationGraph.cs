using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Relay.Core.Gear;

namespace Relay.Core.Automation;

/// <param name="FromTile">Made by the tab's tiles on the Mac, so it can't be deleted or copied here.</param>
public sealed record GraphNode(string Id, NodeKind Kind, bool FromTile = false);

public sealed class GraphLinkModel(JsonObject json) : JsonModel(json)
{
    public string FromPort => Json.Str("fromPortId") ?? "";
    public string ToPort => Json.Str("toPortId") ?? "";
    public bool IsEnabled => Json.Bool("isEnabled") ?? true;
    public string Kind => Json.Str("kind") ?? "patch";
}

/// <param name="Port">The output of the source node the link leaves from.</param>
public sealed record Connection(string SourceId, string Port, GraphNode Target);

/// <summary>Names of a node's outputs and inputs, as Relay for Mac writes them.</summary>
public static class Ports
{
    public static string Node(string id) => "node:" + id;
    public static string Repeater(string id, int index) => $"repeater:{id}:{index}";
    public static string Condition(string id, bool branch) => $"condition:{id}:{(branch ? "true" : "false")}";
    public static string Toggle(string id, bool on) => $"toggle:{id}:{(on ? "on" : "off")}";
    public static string Sequence(string id, int step) => $"sequence:{id}:{step}";
    public static string Button(string id, string buttonId) => $"button:{id}:{buttonId}";
    /// <summary>What a smart light did: "success", "failure" or "currentState".</summary>
    public static string Light(string id, string outcome) => $"smartlight:{id}:{outcome}";

    /// <summary>One of a Word Trigger's rules.</summary>
    public static string Rule(string id, string ruleId) => $"wordTrigger:{id}:rule:{ruleId}";

    /// <summary>The node a port belongs to, going by its name.</summary>
    public static string? Owner(string port)
    {
        var parts = port.Split(':');
        return parts.Length >= 2 && Guid.TryParse(parts[1], out _) ? parts[1] : null;
    }
}

/// <summary>
/// An automation board, read straight from the dashboard's JSON like the other models. Build a new one
/// after a change: the nodes and links are read once.
/// </summary>
public sealed class AutomationGraph(JsonObject json, IReadOnlyList<GraphNode>? tileNodes = null) : JsonModel(json)
{
    private Dictionary<string, GraphNode>? nodes;
    private List<GraphLinkModel>? links;

    public static JsonObject Create() => new()
    {
        ["id"] = Relay.Core.Json.NewId(),
        ["tileLayouts"] = new JsonArray(),
        ["moduleGroupNodeInstances"] = new JsonArray(),
        ["nodeIdByPortId"] = new JsonObject(),
        ["links"] = new JsonArray(),
    };

    public IReadOnlyDictionary<string, GraphNode> Nodes => nodes ??= ReadNodes();
    public IReadOnlyList<GraphLinkModel> Links => links ??= (Json.Arr("links") ?? []).OfType<JsonObject>().Select(l => new GraphLinkModel(l)).ToList();
    public bool HasContent => Nodes.Count > 0 || Links.Count > 0;

    private Dictionary<string, GraphNode> ReadNodes()
    {
        var found = new Dictionary<string, GraphNode>(StringComparer.OrdinalIgnoreCase);
        foreach (var node in (Json.Arr("moduleGroupNodeInstances") ?? []).OfType<JsonObject>())
            if (node.Str("id") is { Length: > 0 } id && node.Str("groupKey") is { } key)
                found.TryAdd(id, new(id, NodeCatalog.Info(key), key == NodeCatalog.Button));
        foreach (var node in tileNodes ?? []) found.TryAdd(node.Id, node);
        return found;
    }

    public void Reread() => (nodes, links) = (null, null);

    /// <summary>Tiles such as People and Planning Center give a tab one node per kind, whose id comes from the tab and the kind.</summary>
    public static string TileNodeId(string tabId, string groupKey) =>
        new Guid(SHA256.HashData(Encoding.UTF8.GetBytes(tabId.ToUpperInvariant() + "|" + groupKey))[..16], bigEndian: true).ToString("D").ToUpperInvariant();

    /// <summary>The id of a Console node from before one node could be pointed at another console.</summary>
    public static string DeviceNodeId(string deviceId) =>
        new Guid(SHA256.HashData(Encoding.UTF8.GetBytes(deviceId.ToUpperInvariant()))[..16], bigEndian: true).ToString("D").ToUpperInvariant();

    // Links

    public string? OwnerOf(string port, string? fallback)
    {
        if (Json.Obj("nodeIdByPortId")?.Str(port) is { Length: > 0 } id) return id;
        return Ports.Owner(port) ?? fallback;
    }

    public string? FromNode(GraphLinkModel link) => OwnerOf(link.FromPort, link.Json.Str("fromTileId"));
    public string? ToNode(GraphLinkModel link) => OwnerOf(link.ToPort, link.Json.Str("toTileId"));

    /// <summary>What a node sets off, in link order. With a port, only what's on that output.</summary>
    public IEnumerable<Connection> Downstream(string id, string? port = null) =>
        from link in Links
        where link.IsEnabled && link.Kind != "identity" && Relay.Core.Json.SameId(FromNode(link), id)
              && (port is null || string.Equals(link.FromPort, port, StringComparison.OrdinalIgnoreCase))
        let target = ToNode(link) is { } to ? Nodes.GetValueOrDefault(to) : null
        where target is not null
        select new Connection(id, link.FromPort, target);

    /// <summary>The first data link into a node, such as a Static Label into a Variable.</summary>
    public (GraphNode Node, string Port)? DataInput(string id)
    {
        foreach (var link in Links)
            if (link.IsEnabled && link.Kind == "patch" && Relay.Core.Json.SameId(ToNode(link), id))
                return FromNode(link) is { } from && Nodes.TryGetValue(from, out var node) ? (node, link.FromPort) : null;
        return null;
    }

    // Settings

    public JsonObject? Saved(GraphNode node) => node.Kind.Table is { } table ? Entry(Json.Obj(table), node.Id) : null;

    /// <summary>A node's settings, or the usual ones when it has none. For reading only.</summary>
    public JsonObject Settings(GraphNode node) => Saved(node) ?? node.Kind.Defaults?.Invoke() ?? [];

    private static JsonObject? Entry(JsonObject? table, string id) => table is null ? null
        : table.Obj(id) ?? table.FirstOrDefault(e => Relay.Core.Json.SameId(e.Key, id)).Value as JsonObject;

    /// <summary>A node's settings for changing, written out in full when it has none.</summary>
    public JsonObject SettingsToEdit(string table, string id, Func<JsonObject> defaults)
    {
        if (Json.Obj(table) is not { } entries) Json[table] = entries = [];
        if (Entry(entries, id) is { } saved) return saved;
        var created = defaults();
        entries[id.ToUpperInvariant()] = created;
        return created;
    }

    /// <summary>Something else a node keeps, such as a console's actions, in a table of its own.</summary>
    public JsonNode? Part(string table, string id) => Json.Obj(table) is not { } entries ? null
        : entries[id] ?? entries.FirstOrDefault(e => Relay.Core.Json.SameId(e.Key, id)).Value;

    public void SetPart(string table, string id, JsonNode? value)
    {
        if (Json.Obj(table) is not { } entries)
        {
            if (value is null) return;
            Json[table] = entries = [];
        }
        foreach (string key in entries.Select(e => e.Key).Where(k => Relay.Core.Json.SameId(k, id)).ToList()) entries.Remove(key);
        if (value is not null) entries[id.ToUpperInvariant()] = value;
    }

    public JsonObject SettingsToEdit(GraphNode node) => SettingsToEdit(node.Kind.Table!, node.Id, node.Kind.Defaults!);

    // Positions. Swift writes a dictionary with ids for keys as a flat list: id, value, id, value…

    private IEnumerable<(string Id, JsonObject Layout)> Layouts()
    {
        if (Json["tileLayouts"] is JsonArray list)
        {
            for (int i = 0; i + 1 < list.Count; i += 2)
                if (list[i] is JsonValue v && v.TryGetValue(out string? id) && list[i + 1] is JsonObject layout) yield return (id, layout);
        }
        else if (Json["tileLayouts"] is JsonObject table)
        {
            foreach (var (id, value) in table)
                if (value is JsonObject layout) yield return (id, layout);
        }
    }

    public Dictionary<string, (double X, double Y)> Positions()
    {
        var found = new Dictionary<string, (double, double)>(StringComparer.OrdinalIgnoreCase);
        foreach (var (id, layout) in Layouts())
            if (layout.Obj("position") is { } p) found[id] = (p.Num("x") ?? 0, p.Num("y") ?? 0);
        return found;
    }

    /// <summary>A position is the middle of the node, as on the Mac.</summary>
    public void Move(string id, double x, double y)
    {
        var layout = Layouts().FirstOrDefault(l => Relay.Core.Json.SameId(l.Id, id)).Layout;
        if (layout is null)
        {
            layout = new JsonObject { ["pinned"] = false, ["collapsed"] = false };
            if (Json["tileLayouts"] is JsonObject table) table[id] = layout;
            else
            {
                if (Json["tileLayouts"] is not JsonArray list) Json["tileLayouts"] = list = [];
                list.Add(id);
                list.Add(layout);
            }
        }
        layout["position"] = new JsonObject { ["x"] = x, ["y"] = y };
    }

    // Changes

    public GraphNode Add(string key, double x, double y, string? id = null)
    {
        id ??= Relay.Core.Json.NewId();
        if (Json.Arr("moduleGroupNodeInstances") is not { } list) Json["moduleGroupNodeInstances"] = list = [];
        list.Add(new JsonObject { ["id"] = id, ["groupKey"] = key });
        Move(id, x, y);
        Reread();
        var node = Nodes[id];
        if (node.Kind is { Table: not null, Defaults: not null }) SettingsToEdit(node);
        NameOutputs(node);
        return node;
    }

    private JsonObject PortOwners
    {
        get
        {
            if (Json.Obj("nodeIdByPortId") is not { } owners) Json["nodeIdByPortId"] = owners = [];
            return owners;
        }
    }

    /// <summary>Lists the outputs as the Mac does, so either app can tell which node a link belongs to.</summary>
    private void NameOutputs(GraphNode node)
    {
        foreach (string port in Outputs(node).Select(o => o.Port).Append(Ports.Node(node.Id))) PortOwners[port] = node.Id;
    }

    /// <summary>The outputs down a node's right side, with the words beside them.</summary>
    public IReadOnlyList<(string Port, string Label)> Outputs(GraphNode node) => node.Kind.Key switch
    {
        "utility.repeater" => [.. Enumerable.Range(0, Math.Clamp(Settings(node).Int("outputCount") ?? 1, 1, 8)).Select(i => (Ports.Repeater(node.Id, i), $"{i + 1}"))],
        "utility.condition" => [(Ports.Condition(node.Id, true), "True"), (Ports.Condition(node.Id, false), "False")],
        "utility.toggle" => [(Ports.Toggle(node.Id, true), "On"), (Ports.Toggle(node.Id, false), "Off")],
        "utility.sequence" => [.. Enumerable.Range(0, Math.Clamp(Settings(node).Int("stepCount") ?? 3, 2, 8)).Select(i => (Ports.Sequence(node.Id, i), $"{i + 1}"))],
        _ when node.Kind.Role is NodeRole.Action or NodeRole.DestinationAction or NodeRole.ConsoleDestination or NodeRole.VistaDestination or NodeRole.Unknown => [],
        NodeCatalog.Transcription when (Settings(node).Arr("rules") ?? []) is { Count: > 0 } rules =>
            [.. rules.OfType<JsonObject>().Select(r => (Ports.Rule(node.Id, r.Str("id") ?? ""), r.Str("phrase")?.Trim() is { Length: > 0 } phrase ? phrase : "New rule"))],
        LightAction.Key => [.. new[] { ("success", "S"), ("failure", "F"), ("currentState", "T") }.Select(o => (Port: Ports.Light(node.Id, o.Item1), o.Item2))
            .Where(o => Settings(node).Bool("showOutputPorts") == true || Links.Any(l => l.IsEnabled && string.Equals(l.FromPort, o.Port, StringComparison.OrdinalIgnoreCase)))],
        // Outputs this app doesn't draw itself come from the links that use them.
        _ when !node.Kind.OnWindows || node.Kind.Key is NodeCatalog.Button or NodeCatalog.Transcription or NodeCatalog.Words => LinkedOutputs(node),
        _ => [(Ports.Node(node.Id), "")],
    };

    private IReadOnlyList<(string, string)> LinkedOutputs(GraphNode node)
    {
        var used = Links.Where(l => l.IsEnabled && Relay.Core.Json.SameId(FromNode(l), node.Id)).Select(l => l.FromPort).Distinct().Select(p => (p, "")).ToList();
        return used.Count > 0 ? used : [(Ports.Node(node.Id), "")];
    }

    public void Link(GraphNode from, string port, GraphNode to)
    {
        string toPort = Ports.Node(to.Id);
        PortOwners[port] = from.Id;
        PortOwners[toPort] = to.Id;
        if (Links.FirstOrDefault(l => l.FromPort == port && l.ToPort == toPort) is { } same)
        {
            same.Json["isEnabled"] = true;
            return;
        }
        // A Variable takes its value from one place.
        if (to.Kind.Role == NodeRole.Variable) Unlink(l => Relay.Core.Json.SameId(ToNode(l), to.Id));
        if (Json.Arr("links") is not { } list) Json["links"] = list = [];
        list.Add(new JsonObject
        {
            ["id"] = Relay.Core.Json.NewId(), ["fromTileId"] = from.Id, ["fromPortId"] = port, ["toTileId"] = to.Id, ["toPortId"] = toPort,
            ["kind"] = from.Kind.Role is NodeRole.Source or NodeRole.Variable or NodeRole.Unknown ? "patch" : "automation", ["isEnabled"] = true,
        });
        Reread();
    }

    /// <summary>A Repeater runs one action from each output, so a full one takes no more.</summary>
    public bool HasFreeOutput(GraphNode from, GraphNode to)
    {
        if (from.Kind.Key != "utility.repeater" || !to.Kind.Key.StartsWith("action.", StringComparison.Ordinal)) return true;
        var actions = Downstream(from.Id).Where(c => c.Target.Kind.Key.StartsWith("action.", StringComparison.Ordinal)).ToList();
        return actions.Count < Outputs(from).Count || actions.Any(c => Relay.Core.Json.SameId(c.Target.Id, to.Id));
    }

    public void Unlink(Func<GraphLinkModel, bool> which)
    {
        foreach (var link in Links.Where(which).ToList())
        {
            // A Variable goes back to its manual value when nothing feeds it.
            if (ToNode(link) is { } to && Nodes.GetValueOrDefault(to) is { Kind.Key: "utility.variable" } variable && Saved(variable) is { } value)
                foreach (string field in new[] { "currentTextValue", "currentNumberValue", "currentBooleanValue", "lastUpdatedAt", "sourceNodeId" }) value.Remove(field);
            Json.Arr("links")!.Remove(link.Json);
        }
        Reread();
    }

    /// <summary>Takes nodes away with their links. A node that belongs to a tile goes with its tile instead.</summary>
    public void Remove(IEnumerable<string> ids) => RemoveNodes(ids.Where(id => Nodes.TryGetValue(id, out var node) && !node.FromTile));
    public void RemoveTileNodes(IEnumerable<string> ids) => RemoveNodes(ids);

    private void RemoveNodes(IEnumerable<string> ids)
    {
        var gone = ids.ToHashSet(StringComparer.OrdinalIgnoreCase);
        if (gone.Count == 0) return;
        Unlink(l => FromNode(l) is { } from && gone.Contains(from) || ToNode(l) is { } to && gone.Contains(to));
        foreach (string id in gone)
        {
            var node = Nodes[id];
            foreach (string table in node.Kind.Tables) SetPart(table, id, null);
            var instances = Json.Arr("moduleGroupNodeInstances")!;
            foreach (var instance in instances.OfType<JsonObject>().Where(i => Relay.Core.Json.SameId(i.Str("id"), id)).ToList()) instances.Remove(instance);
            if (Json["tileLayouts"] is JsonArray list)
            {
                for (int i = list.Count - 2; i >= 0; i -= 2)
                {
                    if (list[i] is not JsonValue v || !v.TryGetValue(out string? at) || !Relay.Core.Json.SameId(at, id)) continue;
                    list.RemoveAt(i + 1);
                    list.RemoveAt(i);
                }
            }
            else if (Json["tileLayouts"] is JsonObject positions) positions.Remove(id);
            var owners = PortOwners;
            foreach (string port in owners.Where(e => Relay.Core.Json.SameId(owners.Str(e.Key), id)).Select(e => e.Key).ToList()) owners.Remove(port);
        }
        Reread();
    }

    /// <summary>
    /// Copies nodes that can be made here, with the links among them. Ids inside the settings that name a
    /// copied node, such as the variable an If / Else reads, follow the copy.
    /// </summary>
    public IReadOnlyList<string> Copy(AutomationGraph from, IEnumerable<string> ids, double dx, double dy)
    {
        var positions = from.Positions();
        var fresh = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var sources = ids.Select(id => from.Nodes.GetValueOrDefault(id)).Where(n => n is { FromTile: false, Kind.OnWindows: true }).Select(n => n!).ToList();
        foreach (var node in sources) fresh[node.Id] = Relay.Core.Json.NewId();
        string Renamed(string text) => fresh.Aggregate(text, (t, pair) => t.Replace(pair.Key, pair.Value, StringComparison.OrdinalIgnoreCase));
        foreach (var node in sources)
        {
            var settings = from.Saved(node) is { } saved ? JsonNode.Parse(Renamed(saved.ToJsonString())) as JsonObject : null;
            var (x, y) = positions.GetValueOrDefault(node.Id);
            Add(node.Kind.Key, x + dx, y + dy, fresh[node.Id]);
            foreach (string part in node.Kind.Also ?? [])
            {
                if (from.Part(part, node.Id) is not { } kept) continue;
                var copy = JsonNode.Parse(Renamed(kept.ToJsonString()));
                foreach (var row in (copy as JsonArray ?? []).OfType<JsonObject>().Where(o => o.ContainsKey("id"))) row["id"] = Relay.Core.Json.NewId();
                SetPart(part, fresh[node.Id], copy);
            }
            if (settings is null || node.Kind.Table is not { } table) continue;
            if (settings.ContainsKey("id")) settings["id"] = Relay.Core.Json.NewId();
            if (node.Kind.Key == "utility.variable")
                settings["name"] = FreeVariableName(settings.Str("name") ?? "", fresh[node.Id]);
            Json.Obj(table)![fresh[node.Id]] = settings;
        }
        foreach (var link in from.Links.Where(l => l.IsEnabled).ToList())
        {
            if (from.FromNode(link) is not { } a || from.ToNode(link) is not { } b || !fresh.ContainsKey(a) || !fresh.ContainsKey(b)) continue;
            Link(Nodes[fresh[a]], Renamed(link.FromPort), Nodes[fresh[b]]);
        }
        foreach (string id in fresh.Values) NameOutputs(Nodes[id]);
        return [.. fresh.Values];
    }

    // Variables

    public IEnumerable<GraphNode> Variables => Nodes.Values.Where(n => n.Kind.Key == "utility.variable");
    public string VariableName(GraphNode node) => Settings(node).Str("name")?.Trim() is { Length: > 0 } name ? name : "Unnamed Variable";

    public bool IsVariableNameTaken(string name, string except) => Variables.Any(v =>
        !Relay.Core.Json.SameId(v.Id, except) && string.Equals(Settings(v).Str("name")?.Trim(), name.Trim(), StringComparison.OrdinalIgnoreCase));

    private string FreeVariableName(string name, string id)
    {
        if (name.Trim().Length == 0) return name;
        string free = name;
        for (int i = 2; IsVariableNameTaken(free, id); i++) free = $"{name} {i}";
        return free;
    }
}
