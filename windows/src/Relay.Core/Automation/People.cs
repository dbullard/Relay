using System.Globalization;
using System.Text.Json.Nodes;

namespace Relay.Core.Automation;

/// <param name="Label">"Position — Name", which is also what a console's channel is saved under.</param>
public sealed record Member(string Label, string? Team)
{
    public string Position => Label.Split(" — ") is { Length: >= 2 } parts ? parts[0].Trim() : "";
    public string Name => Label.Split(" — ") is { Length: >= 2 } parts ? parts[1].Trim() : Label.Trim();

    /// <summary>The name a console or receiver shows.</summary>
    public string Shown(string? format, string? casing)
    {
        string[] words = Name.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        string first = words.FirstOrDefault() ?? Name;
        string text = format switch { "last" => words.LastOrDefault() ?? Name, "position" when Position.Length > 0 => Position, _ => first };
        return casing switch { "upper" => text.ToUpper(CultureInfo.CurrentCulture), "lower" => text.ToLower(CultureInfo.CurrentCulture), _ => Capitalized(text) };
    }

    public static string Capitalized(string text) => CultureInfo.CurrentCulture.TextInfo.ToTitleCase(text.ToLower(CultureInfo.CurrentCulture));
}

/// <summary>Who a People node lists, and what a Planning Center node's plan has.</summary>
public static class People
{
    public const string Node = "moduleGroup.person", Plan = "moduleGroup.pco", Source = "peopleSourceByNodeId", Teams = "peopleTeamFiltersByNodeId", Custom = "customPeopleByNodeId";

    /// <summary>Everyone the tab's plan has scheduled, one for each position.</summary>
    public static IReadOnlyList<Member> Scheduled(TabModel? tab)
    {
        if (tab is null || tab.Json.Str("pcoSnapshotKey") != PcoSnapshot.Key(tab.Json)) return [];
        var people = tab.Json.Obj("pcoPositionAssignments") is { Count: > 0 } filtered ? filtered : tab.Json.Obj("pcoAllPositionAssignments") ?? [];
        var teams = tab.Json.Obj("pcoPositionToTeamName");
        return [.. people.Select(p => (Position: p.Key.Trim(), Key: p.Key, Name: people.Str(p.Key)?.Trim() ?? "")).Where(p => p.Position.Length > 0 && p.Name.Length > 0)
            .OrderBy(p => p.Key, StringComparer.Ordinal).Select(p => new Member($"{p.Position} — {p.Name}", teams?.Str(p.Position) ?? teams?.Str(p.Key)))];
    }

    public static IReadOnlyList<string> Positions(TabModel? tab) =>
        [.. (tab?.Json.Obj("pcoAllPositionAssignments") ?? tab?.Json.Obj("pcoPositionAssignments") ?? []).Select(p => p.Key.Trim()).Where(p => p.Length > 0).Order(StringComparer.CurrentCultureIgnoreCase)];

    public static IReadOnlyList<string> TeamsOf(TabModel? tab)
    {
        var teams = tab?.Json.Obj("pcoPositionToTeamName");
        return [.. (teams ?? []).Select(t => teams!.Str(t.Key)?.Trim() ?? "").Where(t => t.Length > 0).Distinct().Order(StringComparer.CurrentCultureIgnoreCase)];
    }

    public static bool IsCustom(AutomationGraph graph, GraphNode node) => graph.Part(Source, node.Id) is JsonValue v && v.TryGetValue(out string? s) && s == "custom";

    public static IReadOnlyList<string> TeamFilter(AutomationGraph graph, GraphNode node) =>
        [.. (graph.Part(Teams, node.Id) as JsonArray ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : "").Where(s => s.Length > 0)];

    /// <param name="tab">The tab whose plan it reads.</param>
    public static IReadOnlyList<Member> Of(AutomationGraph graph, GraphNode node, TabModel? tab)
    {
        var typed = (graph.Part(Custom, node.Id) as JsonArray ?? []).OfType<JsonObject>().Select(e => (Position: e.Str("position")?.Trim() ?? "", Name: e.Str("name")?.Trim() ?? "", Team: e.Str("teamName")))
            .Where(e => e.Position.Length > 0 && e.Name.Length > 0).Select(e => new Member($"{e.Position} — {e.Name}", e.Team));
        if (IsCustom(graph, node)) return Distinct(typed);
        // A tab's own People node lists its Person tiles.
        var tiles = tab is null || !Json.SameId(AutomationGraph.TileNodeId(tab.Id, Node), node.Id) ? [] : tab.Tiles.SelectMany(t => t.Modules).Where(m => m.Type == "person").Select(m => (Card: PersonCard.From(m, tab), m.Settings))
            .Select(p => (Position: p.Settings.Str("pcoPositionName")?.Trim() is { Length: > 0 } position ? position : p.Card.Role.Trim(), p.Card.Name, Team: p.Settings.Str("pcoTeamName")))
            .Where(p => p.Name.Length > 0).Select(p => new Member(p.Position.Length > 0 ? $"{p.Position} — {p.Name}" : p.Name, p.Team ?? tab.Json.Obj("pcoPositionToTeamName")?.Str(p.Position))).ToList();
        var all = (tiles.Count > 0 ? tiles : Scheduled(tab)).Concat(typed);
        var teams = TeamFilter(graph, node);
        if (teams.Count == 0) teams = PcoText.Labels(tab?.Json.Str("teamName"));
        return Distinct(teams.Count == 0 ? all : all.Where(m => m.Team?.Trim() is { Length: > 0 } team && teams.Contains(team)));
    }

    private static IReadOnlyList<Member> Distinct(IEnumerable<Member> members) => [.. members.DistinctBy(m => m.Label)];

    /// <summary>The plan's items in order, without headers, and without the same title twice in a row.</summary>
    public static IReadOnlyList<string> Titles(TabModel? tab) => [.. Items(tab).Select(i => i.Title)];

    /// <summary>The same, with the key each song is in.</summary>
    public static IReadOnlyList<(string Title, string Key)> Items(TabModel? tab)
    {
        if (tab is null || tab.Json.Str("pcoSnapshotKey") != PcoSnapshot.Key(tab.Json)) return [];
        var titles = new List<(string, string)>();
        string? last = null;
        foreach (string packed in (tab.Json.Arr("pcoRundownSnapshotTitles") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : ""))
        {
            string[] parts = packed.Split("\n__KEY__:");
            if (parts[0].Trim() is { Length: > 0 } title && packed != last) titles.Add((title, parts.Length > 1 ? parts[1].Trim() : ""));
            last = packed;
        }
        return titles;
    }
}
