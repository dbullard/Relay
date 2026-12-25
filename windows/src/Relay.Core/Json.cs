using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>
/// Reads values out of a dashboard's JSON without ever throwing on an unexpected type: a value this
/// app can't read counts as missing, and stays in the file as it was.
/// </summary>
public static class Json
{
    /// <summary>Keeps names and lyrics readable in the file, as Relay for Mac does.</summary>
    public static readonly JsonSerializerOptions Options = new()
    {
        WriteIndented = true,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
    };

    public static JsonObject? Obj(this JsonObject o, string key) => o[key] as JsonObject;
    public static JsonArray? Arr(this JsonObject o, string key) => o[key] as JsonArray;

    public static string? Str(this JsonObject o, string key) =>
        o[key] is JsonValue v && v.TryGetValue(out string? s) ? s : null;

    public static bool? Bool(this JsonObject o, string key) =>
        o[key] is JsonValue v && v.TryGetValue(out bool b) ? b : null;

    public static double? Num(this JsonObject o, string key) => Num(o[key]);

    public static double? Num(JsonNode? node)
    {
        if (node is not JsonValue v || v.GetValueKind() != JsonValueKind.Number) return null;
        double d = v.TryGetValue(out double x) ? x : v.TryGetValue(out int i) ? i : v.TryGetValue(out long l) ? l : double.NaN;
        return double.IsFinite(d) ? d : null;
    }

    public static int? Int(this JsonObject o, string key) =>
        o.Num(key) is { } d and > int.MinValue and < int.MaxValue ? (int)d : null;

    /// <summary>A whole number too large for an int, such as a time in milliseconds.</summary>
    public static long? Long(this JsonObject o, string key) =>
        o.Num(key) is { } d && Math.Abs(d) < 1L << 53 ? (long)d : null;

    /// <summary>Swift writes ids in upper case.</summary>
    public static string NewId() => Guid.NewGuid().ToString("D").ToUpperInvariant();

    public static bool SameId(string? a, string? b) =>
        a is not null && string.Equals(a, b, StringComparison.OrdinalIgnoreCase);

    /// <summary>Swift writes a size or point as [x, y].</summary>
    public static JsonArray Pair(double a, double b) => new(a, b);

    public static (double A, double B)? Pair(this JsonObject o, string key)
    {
        if (o[key] is JsonArray { Count: >= 2 } a && Num(a[0]) is { } x && Num(a[1]) is { } y) return (x, y);
        return null;
    }
}
