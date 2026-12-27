using System.Collections.Immutable;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>
/// One console's setup as linked computers swap it. What each input shows right now stays on the computer that
/// renamed it. The Mac's ConsoleBatteryNameShare reads the same.
/// </summary>
/// <param name="Settings">The options, the version and the computers it includes. Its pairs are in <paramref name="Mappings"/> instead.</param>
/// <param name="Removed">"input#receiver#channel", with the receiver's key.</param>
public sealed record BatteryNameShare(string ConsoleKey, BatteryNameSettings Settings, ImmutableList<SharedBatteryMapping> Mappings, ImmutableList<string> Removed)
{
    public const int Most = 200;

    private string Origin => Settings.Origin ?? "";

    public static BatteryNameShare? From(JsonNode? node)
    {
        if (node is not JsonObject o || o.Str("consoleKey") is not { } key || o.Num("updatedAt") is null || o.Int("revision") is null || o.Str("origin") is not { } origin
            || o.Bool("isEnabled") is null || o.Arr("mappings") is not { } mappings || BatteryNameSettings.From(o) is not { } settings) return null;
        // The pairs are named differently here than in the settings, which so have none.
        return new(key, settings with { Origin = origin, Mappings = [], Removed = [], Foreign = [] }, [.. mappings.Select(SharedBatteryMapping.From).OfType<SharedBatteryMapping>()], [.. BatteryNameSettings.Texts(o.Arr("removedPairs"))]);
    }

    public JsonObject ToJson()
    {
        var json = new JsonObject
        {
            ["consoleKey"] = ConsoleKey, ["updatedAt"] = SwiftDate.To(Settings.UpdatedAt ?? default), ["revision"] = Settings.Revision, ["origin"] = Origin,
            ["seenRevisions"] = new JsonObject(Settings.Seen.Select(s => KeyValuePair.Create(s.Key, (JsonNode?)s.Value))), ["isEnabled"] = Settings.IsEnabled,
            ["stepPercent"] = Settings.Step, ["minimumInterval"] = Settings.Interval, ["autoLinkByName"] = Settings.LinksByName, ["offerDismissed"] = Settings.OfferDismissed,
            ["mappings"] = new JsonArray([.. Mappings.Select(m => m.ToJson())]), ["removedPairs"] = new JsonArray([.. Removed.Select(r => (JsonNode)r)]),
        };
        if (Settings.Length is { } length) json["nameLengthOverride"] = length;
        return json;
    }

    /// <summary>Null before the console's settings were first dated.</summary>
    public static BatteryNameShare? Of(DeviceProfile console, IReadOnlyList<DeviceProfile> devices)
    {
        if (console.BatteryNames() is not { UpdatedAt: not null } settings) return null;
        string? Key(string id) => devices.FirstOrDefault(d => Json.SameId(d.Id, id))?.ShareKey();
        var mappings = from m in settings.Mappings let key = Key(m.ShureId) where key is not null select new SharedBatteryMapping(m.Input, key, m.ShureChannel, m.BaseName, m.ByName);
        var removed = from pair in settings.Removed let p = Parts(pair) where p is not null let key = Key(p.Value.Middle) where key is not null select $"{p.Value.Input}#{key}#{p.Value.Channel}";
        return new(console.ShareKey(), settings, [.. mappings, .. settings.Foreign], [.. removed]);
    }

    private static (string Input, string Middle, string Channel)? Parts(string pair) =>
        pair.IndexOf('#') is var first and >= 0 && pair.LastIndexOf('#') is var last && last > first ? (pair[..first], pair[(first + 1)..last], pair[(last + 1)..]) : null;

    /// <summary>This setup with this computer's ids. Pairs on a receiver it doesn't have are kept aside.</summary>
    public BatteryNameSettings Replacing(BatteryNameSettings? local, IReadOnlyList<DeviceProfile> devices)
    {
        string? Id(string key) => devices.FirstOrDefault(d => d.Kind == DeviceProfile.Shure && d.ShareKey() == key)?.Id;
        List<BatteryMapping> mappings = [];
        List<SharedBatteryMapping> foreign = [];
        foreach (var shared in Mappings)
        {
            if (Id(shared.ShureKey) is not { } shure)
            {
                foreign.Add(shared);
                continue;
            }
            var mapping = new BatteryMapping(Json.NewId(), shared.Input, shure, shared.ShureChannel, shared.BaseName, ByName: shared.ByName);
            if (local?.Mappings.Find(m => m.PairKey == mapping.PairKey) is { } same) mapping = mapping with { Id = same.Id, LastSent = same.LastSent };
            mappings.Add(mapping);
        }
        var removed = from pair in Removed let p = Parts(pair) where p is not null let id = Id(p.Value.Middle) where id is not null select $"{p.Value.Input}#{id.ToUpperInvariant()}#{p.Value.Channel}";
        return Settings with { Mappings = [.. mappings], Foreign = [.. foreign], Removed = [.. removed], Seen = Merge(local?.Seen, Settings.Seen, Origin, Settings.Revision) };
    }

    /// <summary>The higher version wins. For equal ones the same computer wins everywhere.</summary>
    public static bool IsNewer(int revision, string origin, int than, string thanOrigin) =>
        revision != than ? revision > than : string.CompareOrdinal(origin, thanOrigin) > 0;

    internal static ImmutableSortedDictionary<string, int> Merge(ImmutableSortedDictionary<string, int>? a, ImmutableSortedDictionary<string, int> b, string origin, int revision)
    {
        foreach (var (id, seen) in a ?? ImmutableSortedDictionary<string, int>.Empty) Include(id, seen);
        Include(origin, revision);
        return b;

        void Include(string id, int seen) => b = b.SetItem(id, Math.Max(seen, b.GetValueOrDefault(id)));
    }

    /// <summary>
    /// Two setups that were changed apart, so nobody's pairs are lost. Pairs on different inputs are all kept. For
    /// one input a pair made by hand beats one made by name, and otherwise the winner's counts.
    /// </summary>
    /// <param name="isFirst">These computers never swapped this setup, so it stays on if either had it on.</param>
    public BatteryNameSettings CombinedWith(BatteryNameSettings local, IReadOnlyList<DeviceProfile> devices, bool incomingWins, bool isFirst)
    {
        var incoming = Replacing(local, devices);
        var (winner, other) = incomingWins ? (incoming, local) : (local, incoming);
        var removed = local.Removed.Concat(incoming.Removed).Distinct().Order(StringComparer.Ordinal).ToImmutableList();

        var byInput = new Dictionary<int, BatteryMapping>();
        List<int> order = [];
        foreach (var mapping in winner.Mappings.Concat(other.Mappings))
        {
            if (byInput.TryAdd(mapping.Input, mapping)) order.Add(mapping.Input);
            else if (byInput[mapping.Input] is var kept && kept.PairKey == mapping.PairKey)
            {
                if (local.Mappings.Find(m => m.PairKey == mapping.PairKey) is { } mine) byInput[mapping.Input] = kept with { Id = mine.Id, LastSent = mine.LastSent };
            }
            else if (kept.ByName && !mapping.ByName) byInput[mapping.Input] = mapping;
        }
        var linkedMics = new HashSet<(string, int)>();
        var mappings = order.Select(i => byInput[i]).Where(m => !m.ByName || !removed.Contains(m.PairKey) && linkedMics.Add((m.ShureId.ToUpperInvariant(), m.ShureChannel))).ToImmutableList();
        var used = mappings.Select(m => m.Input).ToHashSet();
        var result = winner with { Seen = incoming.Seen, Removed = removed, Mappings = mappings, Foreign = [.. winner.Foreign.Concat(other.Foreign).Where(m => used.Add(m.Input))] };
        return !isFirst ? result : result with
        {
            IsEnabled = incoming.IsEnabled || local.IsEnabled, OfferDismissed = incoming.OfferDismissed || local.OfferDismissed, LinksByName = incoming.LinksByName && local.LinksByName,
        };
    }
}
