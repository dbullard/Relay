using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>A Person tile as it should read, with the Planning Center name the Mac last saved for its position.</summary>
public sealed record PersonCard(string Name, string Role, string Initials, string? Team, bool ShowsBadge, bool HeaderAtBottom)
{
    public static PersonCard From(ModuleModel module, TabModel tab)
    {
        var p = module.Settings;
        string name = p.Str("name") ?? "";
        string? team = p.Str("pcoTeamName");
        bool scheduled = p.Str("source") == "pcoTeam";
        if (scheduled && p.Str("pcoPositionName")?.Trim() is { Length: > 0 } position)
        {
            name = ScheduledName(tab.Json, p, team, position, name);
            if (string.IsNullOrEmpty(team)) team = tab.Json.Obj("pcoPositionToTeamName")?.Str(position)?.Trim();
        }
        else if (p.Str("firstName") is not null || p.Str("lastName") is not null)
        {
            name = $"{p.Str("firstName")} {p.Str("lastName")}".Trim();
        }
        name = Collapse(name);
        var (first, last) = Split(name);
        string typed = p.Str("initials")?.Trim() ?? "";
        string initials = $"{first.FirstOrDefault()}{last.FirstOrDefault()}".Replace("\0", "").ToUpperInvariant();
        if (initials.Length == 0) initials = typed;
        string shown = p.Str("nameStyle") switch
        {
            "firstName" => first.Length > 0 ? first : last,
            "lastName" => last.Length > 0 ? last : first,
            "initials" => !scheduled && typed.Length > 0 ? typed : initials,
            _ => name,
        };
        return new(
            shown, p.Str("role") ?? "", initials,
            p.Bool("showPCOTeam") == true ? team : null,
            scheduled && (p.Bool("showPCOBadge") ?? true),
            p.Str("headerPosition") == "bottom");
    }

    /// <summary>The first and last name to edit, split from the full name on tiles that saved only that.</summary>
    public static (string First, string Last) Names(JsonObject person) =>
        person.Str("firstName") is null && person.Str("lastName") is null
            ? Split(Collapse(person.Str("name") ?? ""))
            : (person.Str("firstName") ?? "", person.Str("lastName") ?? "");

    private static string ScheduledName(JsonObject tab, JsonObject person, string? team, string position, string saved)
    {
        var lists = tab.Obj("pcoPositionAssignmentCandidates");
        string? List(string key) => lists?.Arr(key) is { Count: > 0 } ? key : null;
        string? found = (team?.Trim() is { Length: > 0 } t ? List($"{t}||{position}") : null) ?? List(position);
        if (found is not null)
        {
            var names = lists!.Arr(found)!.Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : "").ToList();
            if (person.Int("pcoAssignmentSlot") is { } slot && slot >= 0 && slot < names.Count) return names[slot];
            int match = names.FindIndex(n => string.Equals(n, saved.Trim(), StringComparison.OrdinalIgnoreCase));
            return names[Math.Max(0, match)];
        }
        return (tab.Obj("pcoAllPositionAssignments") ?? tab.Obj("pcoPositionAssignments"))?.Str(position) ?? saved;
    }

    private static string Collapse(string s) => string.Join(' ', s.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    private static (string First, string Last) Split(string name)
    {
        int space = name.LastIndexOf(' ');
        return space < 0 ? (name, "") : (name[..space], name[(space + 1)..]);
    }
}

/// <summary>A line of the order of service, from the copy Relay for Mac saves in the dashboard.</summary>
public sealed record RundownRow(string Title, string Time, string Length, string Key, bool IsHeader)
{
    public static IReadOnlyList<RundownRow> From(TabModel tab)
    {
        string? chosen = tab.Json.Str("serviceTimeName")?.Split("||")[0];
        return (tab.Json.Arr("pcoCachedRundownRows") ?? []).OfType<JsonObject>().Select(r =>
        {
            var times = r.Obj("timeTextsByLabel");
            string time = (chosen is not null ? times?.Str(chosen) : null) ?? times?.Select(t => times.Str(t.Key)).FirstOrDefault() ?? "";
            return new RundownRow(
                r.Str("title") ?? "", time, r.Str("lengthText") ?? "", r.Str("keyText") ?? "", r.Bool("isHeader") ?? false);
        }).ToList();
    }
}
