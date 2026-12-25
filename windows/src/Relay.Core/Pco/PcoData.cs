using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>One thing in a Planning Center answer. An odd or missing field reads as nothing, so it can't spoil the rest.</summary>
public sealed class PcoResource(JsonObject json)
{
    private readonly JsonObject? attributes = json.Obj("attributes");

    public string Id { get; } = PcoText.Scalar(json["id"]) ?? "";
    public string Type { get; } = json.Str("type") ?? "";
    public JsonNode? this[string name] => attributes?[name];

    /// <summary>Text without the space around it, or null when there's none.</summary>
    public string? Text(string name) => attributes?.Str(name)?.Trim() is { Length: > 0 } text ? text : null;
    public string? Scalar(string name) => PcoText.Scalar(attributes?[name]);
    public int? Int(string name) => attributes?.Int(name) ?? (int.TryParse(attributes?.Str(name), out int typed) ? typed : null);
    public bool Flag(string name) => attributes?.Bool(name) ?? false;
    public DateTimeOffset? Date(string name) => PcoText.Date(attributes?.Str(name));

    public IReadOnlyList<(string Type, string Id)> Related(string name)
    {
        var data = json.Obj("relationships")?.Obj(name)?["data"];
        var refs = data switch { JsonArray many => many.OfType<JsonObject>(), JsonObject one => [one], _ => [] };
        return refs.Select(r => (r.Str("type") ?? "", PcoText.Scalar(r["id"]) ?? "")).Where(r => r.Item2.Length > 0).ToList();
    }

    public string? RelatedId(string name) => Related(name) is [var first, ..] ? first.Id : null;
}

public sealed class PcoPage(IReadOnlyList<PcoResource> data, IReadOnlyList<PcoResource> included, bool hasMore = false)
{
    private readonly Dictionary<(string, string), PcoResource> lookup = included.GroupBy(r => (r.Type, r.Id)).ToDictionary(g => g.Key, g => g.Last());

    public IReadOnlyList<PcoResource> Data { get; } = data;
    public IReadOnlyList<PcoResource> Included { get; } = included;
    public bool HasMore { get; } = hasMore;

    public PcoResource? Find(string type, string? id) => id is null ? null : lookup.GetValueOrDefault((type, id));

    public static PcoPage Parse(JsonNode? node)
    {
        static List<PcoResource> Read(JsonNode? n) => (n switch { JsonArray many => many.OfType<JsonObject>(), JsonObject one => [one], _ => [] })
            .Select(o => new PcoResource(o)).ToList();
        var root = node as JsonObject;
        return new(Read(root?["data"]), Read(root?["included"]), root?.Obj("links")?.Str("next") is not null);
    }

    public static PcoPage Parse(string json) => Parse(JsonNode.Parse(json));
}

/// <summary>A plan's items and service times.</summary>
public sealed record PcoPlan(PcoPage Items, PcoPage Times);

/// <summary>Someone scheduled on a plan.</summary>
public sealed record PcoMember(string? Status, string Position, string Person, string Team, IReadOnlyList<string> TimeIds, string? PersonId, string? Photo)
{
    /// <summary>People with no service time of their own count for every time.</summary>
    public bool IsIn(IReadOnlySet<string> times) => TimeIds.Count == 0 || TimeIds.Any(times.Contains);

    public static IReadOnlyList<PcoMember> From(PcoPage page) => page.Data.Select(m =>
    {
        string? personId = m.RelatedId("person");
        var person = page.Find("Person", personId);
        string? name = new[] { "name", "full_name", "display_name", "preferred_name" }.Select(k => person?.Text(k)).FirstOrDefault(n => n is not null);
        name ??= string.Join(' ', new[] { person?.Text("first_name"), person?.Text("last_name") }.Where(n => n is not null));
        if (name.Length == 0) name = m.Text("name") ?? "";
        var times = new[] { "plan_time", "plan_times", "service_time", "service_times", "time", "times" }.SelectMany(m.Related).Select(r => r.Id).Distinct().ToList();
        string? status = m.Text("status")?.ToLowerInvariant() switch
        {
            "confirmed" or "accepted" or "c" => "confirmed",
            "declined" or "d" => "declined",
            "pending" or "unconfirmed" or "needs_response" or "u" or "p" => "pending",
            _ => null,
        };
        return new PcoMember(status, m.Text("team_position_name") ?? "", name, page.Find("Team", m.RelatedId("team"))?.Text("name") ?? "",
            times, personId, m.Text("photo_thumbnail"));
    }).ToList();
}

/// <summary>Someone leading an item, or a leader position nobody is scheduled for.</summary>
public sealed record PcoLeader(string Name, string? Photo = null, bool IsUnfilled = false, string? Role = null)
{
    public string NameWithRole => IsUnfilled || string.IsNullOrEmpty(Role) || PcoText.Same(Role, Name) ? Name : $"{Name} ({Role})";

    public JsonObject ToJson()
    {
        var json = new JsonObject { ["name"] = Name, ["isUnfilledPosition"] = IsUnfilled };
        if (Photo is not null) json["photoURL"] = Photo;
        if (Role is not null) json["role"] = Role;
        return json;
    }

    public static PcoLeader From(JsonObject o) => new(o.Str("name") ?? "", o.Str("photoURL"), o.Bool("isUnfilledPosition") ?? false, o.Str("role"));
}

/// <summary>
/// Words the Mac app and this one both save, and look each other's up by. A service time is known by
/// its label, so "9:00 AM" has to come out exactly as macOS writes it, down to the narrow space.
/// </summary>
public sealed record PcoLocale(TimeZoneInfo Zone, CultureInfo Culture)
{
    public static PcoLocale Current => new(TimeZoneInfo.Local, CultureInfo.CurrentCulture);

    public string Time(DateTimeOffset date)
    {
        string text = TimeZoneInfo.ConvertTime(date, Zone).ToString(Culture.DateTimeFormat.ShortTimePattern, Culture);
        return Culture.DateTimeFormat.ShortTimePattern.Contains("tt") ? text.Replace(' ', '\u202F').Replace('\u00A0', '\u202F') : text;
    }

    /// <summary>"Dec 27, 2026", in the order the person's region uses.</summary>
    public string Day(DateTimeOffset date)
    {
        bool monthFirst = Culture.DateTimeFormat.ShortDatePattern.StartsWith('M');
        return TimeZoneInfo.ConvertTime(date, Zone).ToString(monthFirst ? "MMM d, yyyy" : "d MMM yyyy", Culture);
    }
}

public static class PcoText
{
    public const string Separator = "||";

    public static bool Same(string? a, string? b) => string.Equals(a, b, StringComparison.CurrentCultureIgnoreCase);

    /// <summary>Two service-time labels that read the same. Older files have an ordinary space before AM and PM.</summary>
    public static bool SameLabel(string a, string b) => Plain(a) == Plain(b);
    private static string Plain(string s) => s.Replace('\u202F', ' ').Replace('\u00A0', ' ').Trim();

    /// <summary>The labels in a saved selection such as "9:00 AM||10:30 AM".</summary>
    public static IReadOnlyList<string> Labels(string? raw) =>
        (raw ?? "").Split(Separator).Select(l => l.Trim()).Where(l => l.Length > 0).ToList();

    public static DateTimeOffset? Date(string? iso) =>
        DateTimeOffset.TryParse(iso, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date) ? date : null;

    /// <summary>Any simple value as text, and a list of them with spaces between.</summary>
    public static string? Scalar(JsonNode? node)
    {
        if (node is JsonArray list) return string.Join(' ', list.Select(Scalar).Where(s => s is not null)) is { Length: > 0 } joined ? joined : null;
        if (node is not JsonValue value) return null;
        switch (value.GetValueKind())
        {
            case JsonValueKind.String: return value.GetValue<string>().Trim() is { Length: > 0 } text ? text : null;
            case JsonValueKind.True: return "True";
            case JsonValueKind.False: return "False";
            case JsonValueKind.Number:
                return Json.Num(value) is { } n ? n.ToString(Math.Round(n) == n ? "0" : "0.0", CultureInfo.InvariantCulture) : null;
            default: return null;
        }
    }

    /// <summary>"4:05", or nothing for an item with no length.</summary>
    public static string Length(int? seconds) => seconds is > 0 and { } s ? $"{s / 60}:{s % 60:00}" : "";

    /// <summary>Dates are saved as the Mac app saves them: seconds since 2001.</summary>
    private static readonly DateTimeOffset Epoch = new(2001, 1, 1, 0, 0, 0, TimeSpan.Zero);
    public static double ToSaved(DateTimeOffset date) => (date - Epoch).TotalSeconds;
    public static DateTimeOffset? FromSaved(double? seconds) =>
        seconds is { } s && Math.Abs(s) < 1e11 ? Epoch.AddSeconds(s) : null;
}
