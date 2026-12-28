using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core.SharedValues;

/// <summary>What a value holds. The names are the ones in the file.</summary>
public enum ValueType { Text, Number, Boolean, Payload }

public enum ValueStatus { Live, Stale, Disconnected, NeverReceived }

/// <summary>What a value is now. A payload is a piece of JSON, such as a whole roster row.</summary>
public sealed record ValuePayload(ValueType Type, string Text = "", double Number = 0, bool Boolean = false)
{
    public static ValuePayload Of(string text) => new(ValueType.Text, text);
    public static ValuePayload Of(double number) => new(ValueType.Number, Number: number);
    public static ValuePayload Of(bool boolean) => new(ValueType.Boolean, Boolean: boolean);
    public static ValuePayload OfJson(string json) => new(ValueType.Payload, json);

    /// <summary>As it's shown and put into texts: whole numbers without decimals.</summary>
    public string Display => Type switch
    {
        ValueType.Number => Number == Math.Truncate(Number) && Math.Abs(Number) < 9e18 ? ((long)Number).ToString(CultureInfo.InvariantCulture) : Number.ToString("R", CultureInfo.InvariantCulture),
        ValueType.Boolean => Boolean ? "true" : "false",
        _ => Text,
    };

    /// <summary>Null for anything that doesn't read as a plain number, such as "--" or "2:05".</summary>
    public double? AsNumber => Type switch
    {
        ValueType.Number => double.IsFinite(Number) ? Number : null,
        ValueType.Text => ParseNumber(Text),
        _ => null,
    };

    public bool? AsBoolean => Type == ValueType.Boolean ? Boolean : null;

    public static double? ParseNumber(string text) =>
        double.TryParse(text.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out double d) && double.IsFinite(d) ? d : null;

    public JsonObject ToJson() => Type switch
    {
        ValueType.Number => new() { ["type"] = "number", ["number"] = Number },
        ValueType.Boolean => new() { ["type"] = "boolean", ["boolean"] = Boolean },
        ValueType.Payload => new() { ["type"] = "payload", ["payload"] = Text },
        _ => new() { ["type"] = "text", ["text"] = Text },
    };

    public static ValuePayload? From(JsonObject? json) => json?.Str("type") switch
    {
        "text" when json.Str("text") is { } text => Of(text),
        "number" when json.Num("number") is { } number => Of(number),
        "boolean" when json.Bool("boolean") is { } boolean => Of(boolean),
        "payload" when json.Str("payload") is { } payload => OfJson(payload),
        _ => null,
    };
}

/// <summary>Where a value comes from. Each is saved with the Mac's names.</summary>
public abstract record ValueBinding
{
    public sealed record Manual : ValueBinding;
    /// <summary>Something Relay already knows, such as "clock:time".</summary>
    public sealed record System(string Key) : ValueBinding;
    public sealed record Computed(string Expression, ValueType Type) : ValueBinding;
    /// <param name="Field">"batteryPercent", "rf", "audio" or "connected".</param>
    public sealed record Wireless(bool IsShure, string DeviceId, int Channel, string Field) : ValueBinding;
    public sealed record Osc(string Address, ValueType Type) : ValueBinding;
    /// <param name="Field">"text", "number", "boolean" or "data".</param>
    public sealed record Trigger(string TriggerId, string Field, ValueType Type) : ValueBinding;

    /// <summary>From a linked computer, or from the one that shares a tab. Never saved.</summary>
    /// <param name="Source">The computer's id, or the shared tab's.</param>
    /// <param name="Tab">The shared tab's name.</param>
    /// <param name="Name">What the value is called there.</param>
    /// <param name="Kind">What it comes from there, in the Mac's words.</param>
    public sealed record Linked(string Source, bool IsForTab, string Computer, string? Tab, string Name, string Kind) : ValueBinding;

    public static readonly string[] WirelessFields = ["batteryPercent", "rf", "audio", "connected"];

    public static string TypeName(ValueType type) => type.ToString().ToLowerInvariant();

    public static ValueType? TypeOf(string? name) => name switch
    {
        "text" => ValueType.Text, "number" => ValueType.Number, "boolean" => ValueType.Boolean, "payload" => ValueType.Payload, _ => null,
    };

    public JsonObject ToJson() => this switch
    {
        System s => new() { ["kind"] = "system", ["key"] = s.Key },
        Computed c => new() { ["kind"] = "computed", ["expression"] = c.Expression, ["payloadType"] = TypeName(c.Type) },
        Wireless w => new() { ["kind"] = w.IsShure ? "shure" : "sennheiser", ["deviceID"] = w.DeviceId, ["channel"] = w.Channel, ["field"] = w.Field },
        Osc o => new() { ["kind"] = "osc", ["address"] = o.Address, ["payloadType"] = TypeName(o.Type) },
        Trigger t => new() { ["kind"] = "triggerPayload", ["triggerID"] = t.TriggerId, ["field"] = t.Field, ["payloadType"] = TypeName(t.Type) },
        _ => new() { ["kind"] = "manual" },
    };

    public static ValueBinding? From(JsonObject? json) => json?.Str("kind") switch
    {
        "manual" => new Manual(),
        "system" when json.Str("key") is { } key => new System(key),
        "computed" when json.Str("expression") is { } expression && TypeOf(json.Str("payloadType")) is { } type => new Computed(expression, type),
        "shure" or "sennheiser" when json.Str("deviceID") is { } id && json.Int("channel") is { } channel && json.Str("field") is { } field =>
            new Wireless(json.Str("kind") == "shure", id.ToUpperInvariant(), channel, field),
        "osc" when json.Str("address") is { } address && TypeOf(json.Str("payloadType")) is { } type => new Osc(address, type),
        "triggerPayload" when json.Str("triggerID") is { } id && json.Str("field") is { } field && TypeOf(json.Str("payloadType")) is { } type =>
            new Trigger(id.ToUpperInvariant(), field, type),
        _ => null,
    };
}

/// <summary>A live value with a name, for texts, automations and requests: <c>#{name}</c>.</summary>
public sealed class SharedValue
{
    public string Id { get; init; } = Relay.Core.Json.NewId();
    public required string Name { get; init; }
    public required ValueBinding Binding { get; init; }
    public ValuePayload? Payload { get; internal set; }
    public DateTime? UpdatedAt { get; internal set; }
    public ValueStatus Status { get; internal set; } = ValueStatus.NeverReceived;

    /// <summary>Relay made it by itself, rather than a person.</summary>
    public bool IsSuggested { get; internal set; }

    public string Token => $"#{{{Name}}}";
    public string Display => Payload?.Display ?? "";

    /// <summary>"Pastor's Mic" becomes "pastor_s_mic".</summary>
    public static string Normalize(string name)
    {
        var result = new global::System.Text.StringBuilder();
        bool gap = false;
        foreach (char c in name.Trim().ToLowerInvariant())
        {
            if (!char.IsLetterOrDigit(c)) gap = true;
            else
            {
                if (gap && result.Length > 0) result.Append('_');
                gap = false;
                result.Append(c);
            }
        }
        return result.ToString();
    }

    /// <summary>The value in the shape the Mac keeps its own in.</summary>
    public JsonObject Json
    {
        get
        {
            var json = new JsonObject { ["id"] = Id, ["name"] = Name, ["binding"] = Binding.ToJson(), ["status"] = StatusName(Status) };
            if (Payload is not null) json["payload"] = Payload.ToJson();
            if (UpdatedAt is { } at) json["lastUpdatedAt"] = Automation.GraphValues.SwiftDate(at);
            if (IsSuggested) json["origin"] = "suggested";
            return json;
        }
    }

    /// <summary>What linked computers get of a value: what it is now, and nothing about how it's read.</summary>
    public SourceVariable ForOthers() => new(
        new(Id, Name, Payload?.ToJson(), StatusName(Status), UpdatedAt is { } at ? Automation.GraphValues.SwiftDate(at) : null, ValueGroups.Kind(Binding)),
        (Binding as ValueBinding.System)?.Key, (Binding as ValueBinding.Computed)?.Expression);

    public static SharedValue From(LinkedVariableEntry entry)
    {
        var payload = ValuePayload.From(entry.Value.Payload);
        return new()
        {
            Id = $"{entry.From}:{entry.Value.Id}", Name = entry.Token, Payload = payload,
            Binding = new ValueBinding.Linked(entry.From, entry.IsForTab, entry.DeviceName, entry.TabName, entry.Value.Name, entry.Value.Kind ?? "other"),
            Status = payload is null ? ValueStatus.NeverReceived : StatusNamed(entry.Status), UpdatedAt = Date(entry.Value.UpdatedAt),
        };
    }

    private static DateTime? Date(double? seconds) => seconds is > -6e10 and < 2e11 ? new DateTime(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(seconds.Value).ToLocalTime() : null;
    private static ValueStatus StatusNamed(string? name) => name switch { "live" => ValueStatus.Live, "stale" => ValueStatus.Stale, "disconnected" => ValueStatus.Disconnected, _ => ValueStatus.NeverReceived };
    private static string StatusName(ValueStatus status) => status == ValueStatus.NeverReceived ? "neverReceived" : status.ToString().ToLowerInvariant();

    public static SharedValue? From(JsonObject json)
    {
        if (json.Str("id") is not { } id || json.Str("name") is not { Length: > 0 } name || ValueBinding.From(json.Obj("binding")) is not { } binding) return null;
        var payload = ValuePayload.From(json.Obj("payload"));
        var status = StatusNamed(json.Str("status"));
        return new()
        {
            Id = id, Name = name, Binding = binding, Payload = payload, IsSuggested = json.Str("origin") == "suggested",
            Status = payload is null ? ValueStatus.NeverReceived : status == ValueStatus.Live && binding is not ValueBinding.Manual ? ValueStatus.Stale : status,
            UpdatedAt = Date(json.Num("lastUpdatedAt")),
        };
    }

    /// <summary>A value that can't be read is left out, and the rest still load.</summary>
    internal static IEnumerable<SharedValue> ReadAll(string text)
    {
        JsonArray? list = null;
        try { list = JsonNode.Parse(text) as JsonArray; }
        catch (JsonException) { }
        return (list ?? []).OfType<JsonObject>().Select(From).OfType<SharedValue>();
    }
}
