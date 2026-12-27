using System.Globalization;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>Someone in Planning Center, found by name.</summary>
public sealed record PcoPerson(string Id, string Name, string First, string Last, string? Photo)
{
    public static PcoPerson? From(PcoResource person)
    {
        string first = person.Text("first_name") ?? "", last = person.Text("last_name") ?? "";
        string name = person.Text("name") ?? $"{first} {last}".Trim();
        return name.Length == 0 ? null : new(person.Id, name, first, last, RealPhoto(person.Text("avatar")));
    }

    /// <summary>Planning Center makes up a picture for people without one, which isn't a photo.</summary>
    public static string? RealPhoto(string? avatar) =>
        Uri.TryCreate(avatar, UriKind.Absolute, out var url) && url.AbsolutePath.ToLowerInvariant() is var path
        && !path.Contains("no_photo") && !path.Contains("/static/") && !path.Contains("/uploads/initials/") ? avatar : null;
}

/// <summary>
/// Links a Person tile with a typed name to someone in Planning Center. It's a port of the Mac's
/// PersonPCOLinkMatcher. Nobody is linked without being picked, even when there's one exact match.
/// </summary>
public static class PersonLink
{
    /// <param name="IsSuggestion">There's exactly one person with this name.</param>
    public sealed record Matches(IReadOnlyList<PcoPerson> People, bool IsSuggestion);

    public static Matches Match(string first, string last, IReadOnlyList<PcoPerson> found)
    {
        string typed = Normal($"{first} {last}");
        var exact = found.Where(p => typed.Length > 0 && (typed == Normal($"{p.First} {p.Last}") || typed == Normal(p.Name))).ToList();
        return exact.Count == 1 ? new(exact, true) : new([.. exact, .. found.Except(exact)], false);
    }

    /// <summary>Whether the linked person can still be who the tile names. A shorter first name is fine.</summary>
    public static bool StillFits(string linked, string first, string last)
    {
        string typed = Normal($"{first} {last}"), name = Normal(linked);
        if (typed.Length == 0 || name.Length == 0) return false;
        if (typed == name) return true;
        string theirLast = PcoName.Last(linked), theirFirst = Normal(PcoName.Given(linked)), mine = Normal(first);
        return Normal(last).Length > 0 && Normal(theirLast) == Normal(last) && mine.Length > 0 && theirFirst.Length > 0
            && (mine.StartsWith(theirFirst, StringComparison.Ordinal) || theirFirst.StartsWith(mine, StringComparison.Ordinal));
    }

    private static string Normal(string text)
    {
        var plain = text.Normalize(System.Text.NormalizationForm.FormD).Where(c => CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark);
        return string.Join(' ', string.Concat(plain).ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
    }

    public static bool IsLinked(JsonObject person) => person.Str("pcoPersonID") is { Length: > 0 };

    public static void Link(JsonObject person, PcoPerson to)
    {
        Unlink(person);
        (person["pcoPersonID"], person["pcoPersonName"]) = (to.Id, to.Name);
        if (to.Photo is not null) person["pcoPersonPhotoURL"] = to.Photo;
    }

    public static void Unlink(JsonObject person)
    {
        foreach (string key in new[] { "pcoPersonID", "pcoPersonName", "pcoPersonPhotoURL" }) person.Remove(key);
    }
}

/// <summary>Which position in Planning Center a Person tile follows.</summary>
public static class PersonPosition
{
    /// <summary>The service's teams with their positions, as last loaded.</summary>
    public static IReadOnlyDictionary<string, IReadOnlyList<string>> Teams(JsonObject tab) =>
        (tab.Obj("pcoTeamPositionsByTeamName") ?? []).ToDictionary(t => t.Key, t => (IReadOnlyList<string>)Names(t.Value as JsonArray));

    private static List<string> Names(JsonArray? list) => list is null ? [] : [.. list.Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : null).OfType<string>()];

    /// <summary>The positions to pick from: the team's, or all that are filled when the team has none. The saved one is always among them.</summary>
    public static IReadOnlyList<string> Choices(JsonObject tab, JsonObject person)
    {
        var teams = Teams(tab);
        var list = person.Str("pcoTeamName") is { } team && teams.GetValueOrDefault(team) is { Count: > 0 } own ? own
            : [.. ((tab.Obj("pcoAllPositionAssignments") ?? tab.Obj("pcoPositionAssignments")) ?? []).Select(p => p.Key).Order(StringComparer.CurrentCultureIgnoreCase)];
        var all = list.Distinct().ToList();
        if (person.Str("pcoPositionName")?.Trim() is { Length: > 0 } saved && !all.Contains(saved)) all.Add(saved);
        return all;
    }

    /// <summary>Everyone in the position, when more than one person has it.</summary>
    public static IReadOnlyList<string> People(JsonObject tab, JsonObject person)
    {
        if (person.Str("pcoPositionName")?.Trim() is not { Length: > 0 } position) return [];
        var lists = tab.Obj("pcoPositionAssignmentCandidates");
        return Names((person.Str("pcoTeamName")?.Trim() is { Length: > 0 } team ? lists?.Arr($"{team}||{position}") : null) ?? lists?.Arr(position));
    }

    /// <summary>Whoever filled the tile before is forgotten, so it never names them for another position.</summary>
    private static void Forget(JsonObject person)
    {
        (person["name"], person["role"], person["initials"]) = ("", "", "");
        person.Remove("pcoAssignmentSlot");
    }

    private static void Set(JsonObject person, string key, string value)
    {
        if (value.Trim() is { Length: > 0 } text) person[key] = text;
        else person.Remove(key);
    }

    public static void SetTeam(JsonObject tab, JsonObject person, string team)
    {
        Set(person, "pcoTeamName", team);
        Forget(person);
        if (person.Str("pcoPositionName") is { Length: > 0 } position && Teams(tab).GetValueOrDefault(team.Trim()) is { Count: > 0 } positions && !positions.Contains(position))
            person.Remove("pcoPositionName");
    }

    public static void SetPosition(JsonObject person, string position)
    {
        if (position.Trim() == (person.Str("pcoPositionName") ?? "").Trim()) return;
        Set(person, "pcoPositionName", position);
        Forget(person);
    }

    public static void SetPerson(JsonObject tab, JsonObject person, int slot)
    {
        var people = People(tab, person);
        if (slot < 0 || slot >= people.Count) return;
        (person["pcoAssignmentSlot"], person["name"], person["initials"]) = (slot, people[slot], "");
    }

    /// <summary>Switches between a typed name and a position in Planning Center.</summary>
    public static void SetSource(JsonObject tab, JsonObject person, bool planningCenter)
    {
        person["source"] = planningCenter ? "pcoTeam" : "custom";
        if (planningCenter && string.IsNullOrWhiteSpace(person.Str("pcoTeamName")) && Teams(tab).Keys.Order(StringComparer.CurrentCultureIgnoreCase).FirstOrDefault() is { } first)
            person["pcoTeamName"] = first;
    }
}
