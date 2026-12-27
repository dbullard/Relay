using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Relay.Core.Gear;

namespace Relay.Core.SharedValues;

/// <summary>How the date or the time is written: a pattern such as "h:mm a", and a time zone. A null zone is this computer's own.</summary>
public sealed record ClockFormat(string Pattern, string? Zone = null)
{
    public static ClockFormat? From(JsonObject? json) => json?.Str("pattern") is { Length: > 0 } pattern ? new(pattern, json.Str("timeZoneIdentifier")) : null;

    public JsonObject ToJson()
    {
        var json = new JsonObject { ["pattern"] = Pattern };
        if (Zone is not null) json["timeZoneIdentifier"] = Zone;
        return json;
    }

    public static bool IsZone(string id) => TimeZoneInfo.TryFindSystemTimeZoneById(id, out _);

    /// <summary>Patterns are written as on the Mac, where "a" is AM or PM and "EEEE" the weekday.</summary>
    public string Write(DateTimeOffset now)
    {
        if (Zone is not null && TimeZoneInfo.TryFindSystemTimeZoneById(Zone, out var zone)) now = TimeZoneInfo.ConvertTime(now, zone);
        var text = new StringBuilder();
        string Part(string format) => now.ToString("%" + format, CultureInfo.CurrentCulture);
        for (int i = 0; i < Pattern.Length;)
        {
            char c = Pattern[i];
            int n = 1;
            if (c == '\'')
            {
                // Quoted words are kept; two quotes are one.
                int end = Pattern.IndexOf('\'', i + 1);
                if (end < 0) end = Pattern.Length;
                text.Append(end == i + 1 ? "'" : Pattern[(i + 1)..end]);
                i = end + 1;
                continue;
            }
            while (i + n < Pattern.Length && Pattern[i + n] == c) n++;
            text.Append(c switch
            {
                'y' or 'Y' or 'u' => n == 2 ? Part("yy") : now.Year.ToString(CultureInfo.InvariantCulture).PadLeft(n, '0'),
                'M' or 'L' => Part(new('M', Math.Min(n, 4))),
                'd' => Part(new('d', Math.Min(n, 2))),
                'E' or 'e' or 'c' => Part(n >= 4 ? "dddd" : "ddd"),
                'H' or 'h' or 'm' or 's' => Part(new(c, Math.Min(n, 2))),
                'k' => now.Hour == 0 ? "24" : Part(new('H', Math.Min(n, 2))),
                'S' => Part(new('f', Math.Min(n, 7))),
                'a' => now.ToString("tt", CultureInfo.CurrentCulture) is { Length: > 0 } half ? half : now.Hour < 12 ? "AM" : "PM",
                'D' => now.DayOfYear.ToString(CultureInfo.InvariantCulture).PadLeft(n, '0'),
                'Z' or 'z' or 'x' or 'X' or 'O' or 'v' => now.Offset == TimeSpan.Zero && c == 'X' ? "Z" : now.ToString("zzz", CultureInfo.InvariantCulture),
                _ when char.IsAsciiLetter(c) => "",
                _ => new string(c, n),
            });
            i += n;
        }
        return text.ToString();
    }
}

/// <summary>
/// Everything Relay can offer as a value without asking anything: the clock, rosters, the loaded plan and the
/// gear in Settings. The keys and names are the Mac app's, so a token means the same on both.
/// </summary>
public static class ValueCatalog
{
    public const string Formats = "clockVariableFormats";
    private static readonly JsonSerializerOptions compact = new() { Encoder = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    /// <summary>A module's or device's id in keys, which the Mac writes in capitals.</summary>
    public static string Key(string id) => id.ToUpperInvariant();

    public static IEnumerable<Observation> Clock(DateTimeOffset now, JsonObject? formats)
    {
        yield return new("clock:date", "clock_local_date", ValuePayload.Of(ClockFormat.From(formats?.Obj("clock:date"))?.Write(now) ?? now.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)));
        yield return new("clock:time", "clock_local_time", ValuePayload.Of(ClockFormat.From(formats?.Obj("clock:time"))?.Write(now) ?? now.ToString("HH:mm:ss", CultureInfo.InvariantCulture)));
        yield return new("clock:weekday", "clock_weekday", ValuePayload.Of(now.ToString("dddd", CultureInfo.InvariantCulture)));
        yield return new("clock:unix", "clock_unix_timestamp", ValuePayload.Of((double)now.ToUnixTimeSeconds()));
        string zone = TimeZoneInfo.Local.Id;
        yield return new("clock:timezone", "clock_timezone", ValuePayload.Of(TimeZoneInfo.TryConvertWindowsIdToIanaId(zone, out string? iana) ? iana : zone));
    }

    /// <param name="isLost">Whether the computer that shares a tab, by the tab's group, can't be reached.</param>
    public static IEnumerable<Observation> Tab(TabModel tab, Func<string, bool> isLost)
    {
        var status = ValueStatus.Live;
        if (tab.RunsElsewhere && tab.SyncGroup is { } group)
        {
            bool lost = isLost(group);
            string owner = tab.Json.Str("syncOwnerDeviceName") is { Length: > 0 } name ? name : tab.Name;
            yield return new($"computer:{group}:connected", $"computer_{owner}_connected", ValuePayload.Of(!lost));
            if (lost) status = ValueStatus.Disconnected;
        }
        string id = Key(tab.Id);
        var columns = RosterColumn.From(tab.Json.Arr("rosterColumns"));
        int number = 0;
        foreach (var row in RosterRow.From(tab.Json.Arr("rosterRows")))
        {
            number++;
            var all = new SortedDictionary<string, string>(StringComparer.Ordinal);
            foreach (var column in columns)
            {
                if (row.Value(column.Id) is not { Length: > 0 } text) continue;
                all[column.Title] = text;
                yield return new($"roster:{id}:{Key(row.Id)}:{Key(column.Id)}", $"roster_{tab.Name}_row_{number}_{column.Title}", ValuePayload.Of(text), status);
            }
            if (all.Count > 0)
                yield return new($"roster:{id}:{Key(row.Id)}:json", $"roster_{tab.Name}_row_{number}_data",
                    ValuePayload.OfJson(new JsonObject(all.Select(v => KeyValuePair.Create(v.Key, (JsonNode?)v.Value))).ToJsonString(compact)), status);
        }
        foreach (var one in Plan(tab)) yield return one;
    }

    private static IEnumerable<Observation> Plan(TabModel tab)
    {
        if (tab.Json.Str("serviceTypeID") is null && tab.Json.Str("planID") is null) return [];
        var found = new List<Observation>();
        string key = $"planningcenter:{Key(tab.Id)}:", prefix = $"planning_center_{tab.Name}_";
        void Add(string field, string label, string? text)
        {
            if (text?.Trim() is { Length: > 0 } value) found.Add(new(key + field, prefix + label, ValuePayload.Of(value)));
        }
        foreach (var (field, saved) in ((string, string)[])[("service_type_id", "serviceTypeID"), ("service_type_name", "serviceTypeName"), ("plan_id", "planID"),
            ("plan_title", "planTitle"), ("plan_date", "planDateLabel"), ("service_time", "serviceTimeName"), ("team_name", "teamName")]) Add(field, field, tab.Json.Str(saved));
        // A plan that was loaded for another choice isn't this one.
        if (tab.Json.Str("pcoSnapshotKey") != PcoSnapshot.Key(tab.Json)) return found;

        int index = 0;
        foreach (var row in (tab.Json.Arr("pcoCachedRundownRows") ?? []).OfType<JsonObject>())
        {
            index++;
            string of = $"rundown:{row.Str("id")}:", label = $"rundown_{row.Int("order") ?? index}_";
            foreach (var (field, saved) in ((string, string)[])[("title", "title"), ("key", "keyText"), ("type", "type"), ("length", "lengthText"), ("arrangement", "arrangementText"),
                ("leader", "leaderText"), ("bpm", "bpmText"), ("ccli", "ccliText"), ("sequence", "sequenceText"), ("notes", "notesText")]) Add(of + field, label + field, row.Str(saved));
            var times = row.Obj("timeTextsByLabel");
            Add(of + "time", label + "time", (tab.Json.Str("serviceTimeName") is { } time ? times?.Str(time) : null)
                ?? (times is null || times.Count == 0 ? null : times.Str(times.Select(t => t.Key).Order(StringComparer.Ordinal).First())));
            if (row.Int("order") is { } order) found.Add(new(key + of + "order", prefix + label + "order", ValuePayload.Of((double)order)));
            found.Add(new(key + of + "is_header", prefix + label + "is_header", ValuePayload.Of(row.Bool("isHeader") ?? false)));
        }

        var same = new Dictionary<string, int>();
        foreach (var row in (tab.Json.Arr("pcoCachedTeamAssignments") ?? []).OfType<JsonObject>())
        {
            string position = row.Str("positionName") ?? "", person = row.Str("personName") ?? "";
            string slug = SharedValue.Normalize(row.Str("personID") is { } who ? $"{who}|{position}" : $"{row.Str("teamName")}|{position}|{person}");
            int count = same[slug] = same.GetValueOrDefault(slug) + 1;
            string of = $"assignment:{slug}:{count}:", label = $"assignment_{position}_{person}_{count}_";
            Add(of + "person", label + "person", person);
            Add(of + "position", label + "position", position);
            Add(of + "team", label + "team", row.Str("teamName"));
            Add(of + "status", label + "status", row.Str("status"));
            Add(of + "service_times", label + "service_times", string.Join(", ", (row.Arr("serviceTimeLabels") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : null).OfType<string>()));
        }
        return found;
    }

    /// <param name="names">The console's input names.</param>
    public static IEnumerable<Observation> Device(DeviceProfile device, IReadOnlyDictionary<int, string> names)
    {
        string id = Key(device.Id);
        yield return new($"integration:{id}:enabled", $"integration_{device.Name}_enabled", ValuePayload.Of(device.IsEnabled));
        if (device.Kind != DeviceProfile.Console) yield break;
        foreach (var (channel, name) in names.OrderBy(n => n.Key))
            yield return new($"console:{id}:input:{channel}:name", $"console_{device.Name}_input_{channel}_name", ValuePayload.Of(name));
        foreach (var channel in (device.Json.Arr("digicoDiscoveredChannels") ?? []).OfType<JsonObject>())
            if (channel.Str("name")?.Trim() is { Length: > 0 } name && channel.Str("channelType") is { } type && channel.Int("index") is { } index)
                yield return new($"console:{id}:{type}:{index}:name", $"console_{device.Name}_{type}_{index}_name", ValuePayload.Of(name));
    }

    /// <param name="now">On Planning Center's clock.</param>
    public static IEnumerable<Observation> Live(TabModel tab, PcoLiveState state, PcoOutline? outline, bool isFresh, DateTimeOffset now)
    {
        string key = $"planningcenter:{Key(tab.Id)}:live:", name = $"planning_center_{tab.Name}_live_";
        var found = new List<Observation>();
        void Add(string field, ValuePayload? payload)
        {
            if (payload is not null && payload is not { Type: ValueType.Text, Text: "" }) found.Add(new(key + field, name + field, payload, isFresh ? ValueStatus.Live : ValueStatus.Stale));
        }
        static ValuePayload? Text(string? text) => text is null ? null : ValuePayload.Of(text);
        Add("running", ValuePayload.Of(state.IsRunning));
        if (PcoLiveReadout.At(state, outline, "fullItemLength", now) is not { } at) return found;
        Add("current_title", Text(at.Title));
        Add("current_type", outline?.Find(state.ItemId) is { } item ? Text(item.IsHeader ? "header" : item.Type) : null);
        Add("next_title", Text(at.Next?.Title));
        Add("controller", Text(state.Controller));
        Add("service_time", Text(at.ServiceTime));
        if (at.Remaining is { } left)
        {
            Add("remaining_seconds", ValuePayload.Of((double)left));
            Add("remaining", ValuePayload.Of(PcoLiveReadout.Format(left)));
            Add("overrun", ValuePayload.Of(left < 0));
        }
        if (at.Elapsed is { } elapsed) Add("elapsed_seconds", ValuePayload.Of((double)Math.Max(0, elapsed)));
        if (at.Drift is { } drift) Add("drift_seconds", ValuePayload.Of((double)drift));
        return found;
    }
}
