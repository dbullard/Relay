using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>Someone scheduled on the plan, as the tab keeps them.</summary>
public sealed record TeamMember(string Id, string Position, string Person, string Team, string Status, IReadOnlyList<string> Times, string? PersonId, string? Photo)
{
    /// <summary>What a person's gear is saved under. The id from Planning Center survives a change of name.</summary>
    public string Key => PersonId?.Trim() is { Length: > 0 } id ? $"pid:{id}" : $"name:{TeamGear.Normal(Person)}";

    public static IReadOnlyList<TeamMember> From(TabModel tab)
    {
        // What's saved belongs to another plan until the new one has loaded.
        if (tab.Json.Str("pcoSnapshotKey") != PcoSnapshot.Key(tab.Json)) return [];
        return (tab.Json.Arr("pcoCachedTeamAssignments") ?? []).OfType<JsonObject>().Select(r => new TeamMember(
            r.Str("id") ?? "", (r.Str("positionName") ?? "").Trim(), (r.Str("personName") ?? "").Trim(), (r.Str("teamName") ?? "").Trim(),
            r.Str("status") ?? "unknown", Labels(r.Arr("serviceTimeLabels")), r.Str("personID"), r.Str("photoURL"))).ToList();
    }

    private static List<string> Labels(JsonArray? list) =>
        (list ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s.Trim() : "").Where(s => s.Length > 0).ToList();
}

/// <summary>The settings of a PCO Team Assignments tile.</summary>
public sealed class TeamAssignmentSettings(JsonObject? config)
{
    private readonly JsonObject json = config ?? [];

    public static readonly (string, string)[] Sorts = [("positionName", "Position"), ("personName", "Person"), ("scheduleTime", "Schedule time")];

    public bool ShowsTitle => json.Bool("showHeader") ?? false;
    public bool ShowsStatus => json.Bool("showTeamMemberStatus") ?? true;
    public bool IsSimple => json.Bool("useStatusStyledAssignmentCards") ?? false;
    public bool HidesDeclined => json.Bool("hideDeclinedAssignments") ?? false;
    public string Sort => json.Str("teamAssignmentSortMode") ?? "positionName";
    public int TwoColumnsAt => Math.Clamp(json.Int("assignmentTwoColumnThreshold") ?? 15, 1, 50);
    public JsonObject? Extras => json.Obj("teamExtras");
    /// <summary>The Mac shows no photos until gear or avatars were first set on the tile.</summary>
    public bool ShowsAvatars => Extras is { } e && (e.Bool("showPersonAvatars") ?? true);
    public string PhotoSource => Extras?.Str("personPhotoSource") ?? "localFolder";
    /// <summary>The teams this tile picks for itself. None means it follows the tab.</summary>
    public IReadOnlyList<string> OwnTeams => PcoText.Labels(json.Str("teamName"));

    public IReadOnlyList<string> Teams(TabModel tab) => OwnTeams.Count > 0 ? OwnTeams : PcoText.Labels(tab.Json.Str("teamName"));

    public IReadOnlyList<TeamMember> Members(TabModel tab)
    {
        var teams = Teams(tab);
        var shown = TeamMember.From(tab).Where(m => (teams.Count == 0 || teams.Any(t => PcoText.Same(t, m.Team))) && !(HidesDeclined && m.Status == "declined")).ToList();
        var order = StringComparer.CurrentCultureIgnoreCase;
        var times = RundownRow.SortLabels(shown.SelectMany(m => m.Times).Distinct().ToList()).ToList();
        int Time(TeamMember m) => m.Times.Count == 0 ? int.MaxValue : m.Times.Min(times.IndexOf);
        var teamed = shown.OrderBy(m => m.Team, order);
        return (Sort switch
        {
            "personName" => teamed.ThenBy(m => m.Person, order).ThenBy(m => m.Position, order).ThenBy(Time),
            "scheduleTime" => teamed.ThenBy(Time).ThenBy(m => m.Position, order).ThenBy(m => m.Person, order),
            _ => teamed.ThenBy(m => m.Position, order).ThenBy(Time).ThenBy(m => m.Person, order),
        }).ToList();
    }
}

/// <summary>One thing a person carries: a wireless channel, something from an equipment roster, or a note.</summary>
public sealed class GearItem(JsonObject json, string? fromPosition = null)
{
    public const string Mic = "mic", Iem = "iem", Notes = "notes";

    public JsonObject Json { get; } = json;
    public string Type => Json.Str("assignmentTypeID") ?? "";
    /// <summary>The position whose usual gear this is, or null when it was chosen for the person.</summary>
    public string? FromPosition { get; } = fromPosition;
    private JsonObject Item => Json.Obj("itemRef") ?? [];
    public JsonObject? Wireless => Item.Str("kind") == "wireless" ? Item.Obj("wireless") : null;
    public bool IsRoster => Item.Str("kind") == "rosterColumn";
    public bool IsText => Item.Str("kind") == "text";
    public bool IsSet => Json.Obj("itemRef") is not null && !(IsText && string.IsNullOrWhiteSpace(Item.Str("text")));

    public string Title => Type switch
    {
        Mic => "Mic", Iem => "IEM", Notes => "Notes",
        _ => IsRoster && Item.Str("columnTitle")?.Trim() is { Length: > 0 } column ? column
            : System.Globalization.CultureInfo.CurrentCulture.TextInfo.ToTitleCase(Type.Replace('_', ' ')),
    };

    /// <summary>What names the thing itself, so two people holding it can be found. A note names nothing.</summary>
    public string? Key
    {
        get
        {
            if (Wireless is { } w) return $"w|{w.Str("vendor")}|{w.Str("deviceID")?.ToUpperInvariant()}|{w.Int("channelIndex")}";
            return IsRoster && Item.Str("text")?.Trim() is { Length: > 0 } value ? $"r|{Item.Str("columnID")?.ToUpperInvariant()}|{value.ToLowerInvariant()}" : null;
        }
    }

    /// <param name="live">The channel's name on the receiver now, or null when the receiver isn't answering.</param>
    public (string Text, bool IsOffline) Shown(Func<JsonObject, string?> live)
    {
        if (Wireless is { } w)
        {
            string? now = live(w);
            if (w.Str("channelName")?.Trim() is { Length: > 0 } channel) return (now is null ? $"{channel} (offline)" : channel, now is null);
            if (now is not null) return (now, false);
            return (w.Str("deviceName")?.Trim() is { Length: > 0 } device ? $"{device} CH {w.Int("channelIndex")} (offline)" : $"CH {w.Int("channelIndex")} (offline)", true);
        }
        if (IsRoster) return (Item.Str("text") ?? Item.Str("columnTitle") ?? "Roster value", false);
        return (IsText ? Item.Str("text") ?? "" : "Unassigned", false);
    }
}

/// <summary>
/// Which gear each person in a plan gets, where it comes from, and what two people share. The rules are
/// PCOGearResolver's in Relay for Mac.
/// </summary>
public static class TeamGear
{
    public static string Normal(string name) => string.Join(' ', name.ToLowerInvariant().Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));

    public static IReadOnlyList<GearItem> Saved(JsonObject? entry, string? position = null)
    {
        if (entry?.Arr("assignments") is { } list) return list.OfType<JsonObject>().Select(a => new GearItem(a, position)).Where(a => a.IsSet).ToList();
        // Older dashboards saved one mic and one in-ear channel by name.
        return new[] { GearItem.Mic, GearItem.Iem }.Where(t => entry?.Obj(t) is not null).Select(t => new GearItem(new JsonObject
        {
            ["id"] = Json.NewId(), ["assignmentTypeID"] = t,
            ["itemRef"] = new JsonObject { ["kind"] = "wireless", ["wireless"] = entry!.Obj(t)!.DeepClone() },
        }, position)).ToList();
    }

    /// <summary>The group gear and avatars are saved in, created whole when first changed: the Mac can't read it with a part missing.</summary>
    public static JsonObject Extras(JsonObject config)
    {
        if (config.Obj("teamExtras") is not { } extras) config["teamExtras"] = extras = [];
        extras["byKey"] ??= new JsonObject();
        extras["roleRulesByPosition"] ??= new JsonObject();
        extras["showPersonAvatars"] ??= true;
        extras["personPhotoSource"] ??= "localFolder";
        return extras;
    }

    public static JsonObject? PersonEntry(JsonObject? extras, TeamMember m) => extras?.Obj("byKey")?.Obj(m.Key);
    public static JsonObject? PositionEntry(JsonObject? extras, string position) => extras?.Obj("roleRulesByPosition")?.Obj(Normal(position));

    /// <summary>A person's own choice wins over their position's, and a type they've turned off stays off.</summary>
    public static IReadOnlyList<GearItem> For(JsonObject? extras, TeamMember m)
    {
        var entry = PersonEntry(extras, m);
        var own = Saved(entry);
        var off = (entry?.Arr("suppressedTypeIDs") ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : null).ToHashSet();
        var usual = Saved(PositionEntry(extras, m.Position), m.Position).Where(d => own.All(o => o.Type != d.Type) && !off.Contains(d.Type));
        return own.Concat(usual).OrderBy(g => g.Type switch { GearItem.Mic => 0, GearItem.Iem => 1, GearItem.Notes => 2, _ => 3 })
            .ThenBy(g => g.Title, StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    /// <summary>Everyone holding each thing, by name.</summary>
    public static IReadOnlyDictionary<string, IReadOnlyList<(string Person, string Name)>> Holders(IReadOnlyList<TeamMember> members, JsonObject? extras) =>
        members.SelectMany(m => For(extras, m).Where(g => g.Key is not null).Select(g => (Gear: g.Key!, m.Key, m.Person))).GroupBy(h => h.Gear)
            .ToDictionary(g => g.Key, g => (IReadOnlyList<(string, string)>)[.. g.DistinctBy(h => h.Key).OrderBy(h => h.Person, StringComparer.CurrentCultureIgnoreCase).Select(h => (h.Key, h.Person))]);

    /// <summary>
    /// Things two people hold at the same service time, and who they are. Someone with no service time counts as
    /// serving at all of them. Many in-ear packs can listen to one channel, so sharing a mix isn't a clash.
    /// </summary>
    public static IReadOnlyDictionary<string, IReadOnlyDictionary<string, string>> Clashes(IReadOnlyList<TeamMember> members, JsonObject? extras)
    {
        var holders = new Dictionary<string, Dictionary<string, (string Name, HashSet<string> Times, bool Always, bool Shares)>>();
        foreach (var m in members)
            foreach (var gear in For(extras, m))
            {
                if (gear.Key is not { } key) continue;
                if (!holders.TryGetValue(key, out var people)) holders[key] = people = [];
                var before = people.TryGetValue(m.Key, out var known) ? known : (Name: m.Person, Times: [], Always: false, Shares: true);
                before.Times.UnionWith(m.Times);
                people[m.Key] = (before.Name, before.Times, before.Times.Count == 0, gear.Type == GearItem.Iem);
            }
        var result = new Dictionary<string, IReadOnlyDictionary<string, string>>();
        foreach (var (key, people) in holders)
        {
            if (people.Count < 2 || people.Values.All(p => p.Shares)) continue;
            var both = people.Where(a => people.Any(b => b.Key != a.Key && (a.Value.Always || b.Value.Always || a.Value.Times.Overlaps(b.Value.Times))))
                .ToDictionary(p => p.Key, p => p.Value.Name);
            if (both.Count > 0) result[key] = both;
        }
        return result;
    }

    /// <summary>How many people there are, how many carry gear, and how many things are double-booked.</summary>
    public static (int People, int WithGear, int Clashes) Coverage(IReadOnlyList<TeamMember> members, JsonObject? extras) =>
        (members.Select(m => m.Key).Distinct().Count(),
            members.Where(m => For(extras, m).Any(g => g.Type != GearItem.Notes)).Select(m => m.Key).Distinct().Count(), Clashes(members, extras).Count);
}
