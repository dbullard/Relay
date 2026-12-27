using System.Collections.Immutable;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>
/// One console input and the Shure mic that feeds it. All of this follows ConsoleBatteryNames.swift of the Mac app:
/// linked computers swap these settings, so change both together.
/// </summary>
/// <param name="BaseName">The console's own name for the input, without Relay's level.</param>
/// <param name="LastSent">The last name Relay sent, or null while the input shows its own. Saved, so its own name can still be put back after a crash.</param>
/// <param name="ByName">Relay paired these because their names match.</param>
public sealed record BatteryMapping(string Id, int Input, string ShureId, int ShureChannel, string BaseName, string? LastSent = null, bool ByName = false)
{
    /// <summary>Names the pair, for pairs that were removed.</summary>
    public string PairKey => $"{Input}#{ShureId.ToUpperInvariant()}#{ShureChannel}";

    public static BatteryMapping? From(JsonNode? node) =>
        node is JsonObject o && o.Int("consoleChannel") is { } input && o.Str("shureDeviceID") is { } shure && o.Int("shureChannel") is { } channel
            ? new(o.Str("id") ?? Json.NewId(), input, shure, channel, o.Str("baseName") ?? "", o.Str("lastSentName"), o.Bool("linkedByName") ?? false) : null;

    public JsonObject ToJson()
    {
        var json = new JsonObject
        {
            ["id"] = Id, ["consoleChannel"] = Input, ["shureDeviceID"] = ShureId, ["shureChannel"] = ShureChannel, ["baseName"] = BaseName, ["linkedByName"] = ByName,
        };
        if (LastSent is not null) json["lastSentName"] = LastSent;
        return json;
    }
}

/// <summary>A pair as linked computers name it: each has its own id for the receiver.</summary>
public sealed record SharedBatteryMapping(int Input, string ShureKey, int ShureChannel, string BaseName, bool ByName)
{
    public static SharedBatteryMapping? From(JsonNode? node) =>
        node is JsonObject o && o.Int("consoleChannel") is { } input && o.Str("shureKey") is { } key && o.Int("shureChannel") is { } channel && o.Str("baseName") is { } name
            ? new(input, key, channel, name, o.Bool("linkedByName") ?? false) : null;

    public JsonObject ToJson() => new() { ["consoleChannel"] = Input, ["shureKey"] = ShureKey, ["shureChannel"] = ShureChannel, ["baseName"] = BaseName, ["linkedByName"] = ByName };
}

/// <summary>A console's "Battery in Channel Names" settings, saved with it as <c>batteryNames</c>.</summary>
public sealed record BatteryNameSettings
{
    public static readonly IReadOnlyList<int> Steps = [5, 10, 20, 25];
    public static readonly IReadOnlyList<double> Intervals = [10, 20, 30, 60, 120];

    public bool IsEnabled { get; init; }

    /// <summary>A new percentage is sent once it's this far from the one shown.</summary>
    public int Step { get; init; } = 10;

    /// <summary>The shortest time between two renames of one input, in seconds.</summary>
    public double Interval { get; init; } = 20;
    public int? Length { get; init; }
    public ImmutableList<BatteryMapping> Mappings { get; init; } = [];
    public bool LinksByName { get; init; } = true;

    /// <summary>Pairs that were removed by hand, so linking by name doesn't bring them back.</summary>
    public ImmutableList<string> Removed { get; init; } = [];
    public bool OfferDismissed { get; init; }

    /// <summary>When the part that's shared last changed. Null until this computer first looks.</summary>
    public DateTimeOffset? UpdatedAt { get; init; }

    /// <summary>One more than any version seen at each change, so computers agree which is newest whatever their clocks say.</summary>
    public int Revision { get; init; }
    public string? Origin { get; init; }

    /// <summary>The newest version from each computer that this one includes.</summary>
    public ImmutableSortedDictionary<string, int> Seen { get; init; } = ImmutableSortedDictionary.Create<string, int>(StringComparer.Ordinal);

    /// <summary>Pairs from a linked computer whose receiver isn't on this computer's list. Kept, so sharing back doesn't drop them.</summary>
    public ImmutableList<SharedBatteryMapping> Foreign { get; init; } = [];

    public static BatteryNameSettings? From(JsonObject? o) => o is null ? null : new()
    {
        IsEnabled = o.Bool("isEnabled") ?? false, Step = o.Int("stepPercent") ?? 10, Interval = o.Num("minimumInterval") ?? 20, Length = o.Int("nameLengthOverride"),
        Mappings = [.. (o.Arr("mappings") ?? []).Select(BatteryMapping.From).OfType<BatteryMapping>()], LinksByName = o.Bool("autoLinkByName") ?? true,
        Removed = [.. Texts(o.Arr("removedPairs"))], OfferDismissed = o.Bool("offerDismissed") ?? false,
        UpdatedAt = o.Num("updatedAt") is { } at ? SwiftDate.From(at) : null, Revision = o.Int("revision") ?? 0, Origin = o.Str("revisionOrigin"), Seen = Counts(o.Obj("seenRevisions")),
        Foreign = [.. (o.Arr("foreignMappings") ?? []).Select(SharedBatteryMapping.From).OfType<SharedBatteryMapping>()],
    };

    public void WriteTo(JsonObject o)
    {
        (o["isEnabled"], o["stepPercent"], o["minimumInterval"], o["autoLinkByName"], o["offerDismissed"], o["revision"]) = (IsEnabled, Step, Interval, LinksByName, OfferDismissed, Revision);
        o["mappings"] = new JsonArray([.. Mappings.Select(m => m.ToJson())]);
        o["removedPairs"] = new JsonArray([.. Removed.Select(r => (JsonNode)r)]);
        o["seenRevisions"] = new JsonObject(Seen.Select(s => KeyValuePair.Create(s.Key, (JsonNode?)s.Value)));
        o["foreignMappings"] = new JsonArray([.. Foreign.Select(m => m.ToJson())]);
        Put("nameLengthOverride", Length);
        Put("updatedAt", UpdatedAt is { } at ? SwiftDate.To(at) : null);
        Put("revisionOrigin", Origin);

        void Put(string key, JsonNode? value)
        {
            if (value is null) o.Remove(key);
            else o[key] = value;
        }
    }

    internal static IEnumerable<string> Texts(JsonArray? list) => (list ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : null).OfType<string>();

    internal static ImmutableSortedDictionary<string, int> Counts(JsonObject? o) =>
        (o ?? []).Where(p => Json.Num(p.Value) is >= 0 and < int.MaxValue).ToImmutableSortedDictionary(p => p.Key, p => (int)Json.Num(p.Value)!.Value, StringComparer.Ordinal);

    /// <summary>Whether it holds anything someone, or linking by name, chose.</summary>
    public bool HasContent => IsEnabled || Mappings.Count > 0 || Removed.Count > 0 || Foreign.Count > 0;

    /// <summary>Relay paired some by name, and nobody has answered yet whether to turn it on.</summary>
    public bool ShouldOffer => !IsEnabled && !OfferDismissed && Mappings.Any(m => m.ByName);

    /// <summary>One pair for each input. The first wins.</summary>
    public IEnumerable<BatteryMapping> Effective => Mappings.DistinctBy(m => m.Input);

    /// <summary>Everything linked computers share, as text: the same text is the same setup.</summary>
    public string Fingerprint => string.Join('\n', [
        $"{IsEnabled} {Step} {Interval} {Length} {LinksByName} {OfferDismissed}", .. Mappings.Select(m => $"{m.PairKey} {m.ByName} {m.BaseName}"), "",
        .. Removed.Order(StringComparer.Ordinal), "", .. Foreign.Select(m => m.ToString()),
    ]);

    public BatteryNameSettings Without(string id) => Mappings.Find(m => m.Id == id) is not { } gone ? this : this with
    {
        Mappings = Mappings.Remove(gone), Removed = Removed.Contains(gone.PairKey) ? Removed : Removed.Add(gone.PairKey),
    };

    /// <summary>Undoes <see cref="Without"/>.</summary>
    public BatteryNameSettings Restoring(BatteryMapping mapping, int index, bool forgetRemoval) => Mappings.Any(m => m.Id == mapping.Id) ? this : this with
    {
        Removed = forgetRemoval ? Removed.RemoveAll(r => r == mapping.PairKey) : Removed,
        // Removing it may already have put the plain name back, so the level is sent again.
        Mappings = Mappings.Insert(Math.Clamp(index, 0, Mappings.Count), mapping with { LastSent = null }),
    };

    /// <summary>Adds pairs someone asked for, forgetting that they were ever removed.</summary>
    public BatteryNameSettings Adding(IReadOnlyList<BatteryMapping> added)
    {
        var keys = added.Select(m => m.PairKey).ToHashSet();
        return this with { Removed = Removed.RemoveAll(keys.Contains), Mappings = Mappings.AddRange(added) };
    }

    public BatteryNameSettings Changing(string id, Func<BatteryMapping, BatteryMapping> change) =>
        this with { Mappings = [.. Mappings.Select(m => m.Id == id ? change(m) : m)] };
}

/// <summary>Swift writes a date as seconds since 2001.</summary>
public static class SwiftDate
{
    private static readonly DateTimeOffset Start = new(2001, 1, 1, 0, 0, 0, TimeSpan.Zero);

    public static double To(DateTimeOffset at) => (at - Start).TotalSeconds;
    public static DateTimeOffset From(double seconds) => Start.AddSeconds(Math.Clamp(seconds, -6e10, 2e11));
}

public static class BatteryNameDevices
{
    /// <summary>The longest name Relay sends each console, in bytes, and where that comes from.</summary>
    private static readonly Dictionary<string, (int Length, string Source)> Limits = new()
    {
        ["DiGiCo"] = (12, "DiGiCo publishes no name length. 12 is a guess; check a renamed input on the console and change it if the end is cut off."),
        ["Behringer_X32"] = (12, "X32/M32 channel names hold 12 characters (X32 OSC protocol)."),
        ["Midas_M32"] = (12, "X32/M32 channel names hold 12 characters (X32 OSC protocol)."),
        ["AH_dLive"] = (16, "The dLive MIDI protocol states no limit; Relay sends up to 16 characters."),
        ["AH_Avantis"] = (8, "Avantis channel names hold 8 characters (Avantis MIDI TCP protocol)."),
        ["Yamaha_DM7"] = (8, "Yamaha input labels hold 8 characters (DM7 and RIVAGE PM OSC specifications)."),
        ["Yamaha_Rivage"] = (8, "Yamaha input labels hold 8 characters (DM7 and RIVAGE PM OSC specifications)."),
        ["Behringer_Wing"] = (16, "WING channel names hold 16 characters (unofficial WING OSC documentation)."),
    };

    /// <summary>Null for anything whose channels Relay can't rename.</summary>
    public static (int Length, string Source)? NameLimit(this DeviceProfile device) =>
        device.Kind == DeviceProfile.Console && device.Model is { } model && Limits.TryGetValue(model.Id, out var limit) ? limit : null;

    public static bool CanRename(string consoleModel) => Limits.ContainsKey(consoleModel);

    public static int? NameLength(this DeviceProfile device) =>
        device.NameLimit() is not { } limit ? null : device.BatteryNames()?.Length is >= 4 and { } set ? set : limit.Length;

    public static BatteryNameSettings? BatteryNames(this DeviceProfile device) => BatteryNameSettings.From(device.Json.Obj("batteryNames"));

    public static void SetBatteryNames(this DeviceProfile device, BatteryNameSettings settings)
    {
        if (device.Json.Obj("batteryNames") is not { } json) device.Json["batteryNames"] = json = [];
        settings.WriteTo(json);
    }

    /// <summary>A receiver whose channels are mics with a battery to show. In-ear transmitters report none.</summary>
    public static bool IsMicReceiver(this DeviceProfile device) =>
        device.Kind == DeviceProfile.Shure && !device.IsIem && !new[] { device.Name, device.Model?.Id ?? "" }.Any(t => t.Contains("P10T", StringComparison.OrdinalIgnoreCase) || t.Contains("PSM", StringComparison.OrdinalIgnoreCase));

    /// <summary>Names a device the same way on every linked computer, since each has its own id for it.</summary>
    public static string ShareKey(this DeviceProfile device)
    {
        string host = device.Endpoint.Host.Trim().ToLowerInvariant();
        string model = device.Json.Str("consoleModelIdentifier") ?? device.Json.Str("shureModelIdentifier") ?? "";
        return host.Length > 0 ? $"{device.Kind}|{host}|{device.Endpoint.Port}" : $"{device.Kind}|name:{device.Name.Trim().ToLowerInvariant()}|model:{model.ToLowerInvariant()}";
    }
}
