using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>What Relay says about tabs shared between computers, in the words of SharedTabWording.swift.</summary>
public static class SharingWording
{
    public static string Computer(string name) => string.IsNullOrWhiteSpace(name) ? "the other computer" : name.Trim();

    public static string Problem(FetchProblem problem, string name)
    {
        string host = Computer(name), start = char.ToUpper(host[0]) + host[1..];
        return problem switch
        {
            FetchProblem.NotOnNetwork => $"{start} isn’t on the network, or Relay isn’t open on it.",
            FetchProblem.TurnedOffHere => "Turn on Work with other Relay computers in Settings › Linked Computers first.",
            FetchProblem.NotLinked => $"This computer isn’t linked with {host}. Link them in Settings › Linked Computers.",
            FetchProblem.NotShared => $"{start} isn’t sharing it any more.",
            FetchProblem.Unreadable => "Relay couldn’t read it. Check that both computers have the same version of Relay.",
            _ => $"{start} didn’t answer. Try again in a moment.",
        };
    }

    public static string ReplacedTitle(string by) => $"{(string.IsNullOrWhiteSpace(by) ? "Another computer" : by.Trim())}’s change replaced yours";

    /// <summary>What was replaced, named from this computer's version of the tab.</summary>
    public static string ReplacedDetail(ReplacedWork replaced, JsonObject mine)
    {
        string tab = (mine.Str("name") ?? "").Trim();
        if (replaced.IsWholeTab) return tab == "" ? "This tab" : $"The {tab} tab";
        if (replaced.TileIds.Count == 0) return tab == "" ? "This tab’s settings" : $"The {tab} tab’s settings";
        string name = (TabMerge.Find(mine, replaced.TileIds[0])?.Str("name") ?? "").Trim();
        string tiles = replaced.TileIds.Count > 1 ? $"{replaced.TileIds.Count} tiles" : name == "" ? "A tile" : $"“{name}”";
        return $"{tiles}{(replaced.TabSettings ? " and the settings" : "")} on {(tab == "" ? "this tab" : $"the {tab} tab")}";
    }

    /// <summary>"BOH", "BOH and Lobby", "BOH, Kids and Lobby".</summary>
    public static string Names(IReadOnlyList<string> names) =>
        names.Count < 2 ? string.Concat(names) : $"{string.Join(", ", names.Take(names.Count - 1))} and {names[^1]}";

    public static (string Title, string Message) StopSharing(string tab, IReadOnlyList<string> openOn) => ($"Stop sharing “{tab}”?", OthersKeep(openOn));
    public static (string Title, string Message) DeleteShared(string tab, IReadOnlyList<string> openOn) => ($"Delete “{tab}”?", $"{OthersKeep(openOn)} You can undo this.");

    public static (string Title, string Message) Leave(string tab, string host) => ($"Leave “{tab}”?",
        $"It’s {Computer(host)}’s tab. Keep a copy that no longer updates, or remove it from this computer. Nothing changes on {Computer(host)}.");

    /// <summary>Null when nobody has a tab of this computer open, so there's nothing to ask.</summary>
    public static (string Title, string Message)? TurnOff(IReadOnlyList<(string Tab, IReadOnlyList<string> OpenOn)> tabs)
    {
        var open = tabs.Where(t => t.OpenOn.Count > 0).ToList();
        if (open.Count == 0) return null;
        var computers = open.SelectMany(t => t.OpenOn).Distinct().Order(StringComparer.CurrentCulture).ToList();
        var (have, keep) = computers.Count == 1 ? ("has", "It keeps") : ("have", "They keep");
        return ("Stop working with other computers?",
            $"{Names(computers)} {have} {Names(open.Select(t => $"“{t.Tab}”").ToList())} open from this computer. {keep} a copy but won’t get changes until you turn this on again.");
    }

    public static string? TabCounts(int toEdit, int toView)
    {
        static string? Count(int n, string use) => n > 0 ? $"{n} {(n == 1 ? "tab" : "tabs")} {use}" : null;
        string counts = string.Join(" · ", new[] { Count(toEdit, "to edit together"), Count(toView, "to view") }.OfType<string>());
        return counts == "" ? null : counts;
    }

    private static string OthersKeep(IReadOnlyList<string> openOn) => openOn.Count switch
    {
        0 => "No other computer has it open now. One that joined it keeps a copy but won’t get changes.",
        1 => $"{openOn[0]} has it open. It keeps a copy but won’t get changes.",
        _ => $"{Names(openOn)} have it open. They keep a copy but won’t get changes.",
    };
}
