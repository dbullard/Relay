using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Relay.Core.SharedValues;

/// <summary>Finds <c>#{name}</c> and <c>#name</c> in texts, and puts values in their place.</summary>
public static class ValueTokens
{
    private static readonly Regex tokens = new(@"#\{([^}]+)\}|#([A-Za-z0-9_]+)", RegexOptions.CultureInvariant);
    private static readonly JsonSerializerOptions compact = new() { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping };

    /// <summary>What's inside a token: "#{shared:clock}" gives "clock". A name on its own stays as it is.</summary>
    public static string Inside(string token)
    {
        string raw = token.Trim().TrimStart('#').TrimStart('{').TrimEnd('}').Trim();
        return raw.StartsWith("shared:", StringComparison.OrdinalIgnoreCase) ? raw["shared:".Length..] : raw;
    }

    /// <summary>The value's name, without the part of its JSON that's asked for.</summary>
    public static string Name(string token) => SharedValue.Normalize(Inside(token).Split('.')[0]);

    /// <summary>The token to put in a text for a value.</summary>
    public static string For(string name) => $"#{{shared:{SharedValue.Normalize(name)}}}";

    /// <summary>A token without a value becomes nothing, as on the Mac.</summary>
    public static string Render(string text, Func<string, string?> find) =>
        text.Contains('#') ? tokens.Replace(text, m => find(m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value) ?? "") : text;

    /// <summary>
    /// Fills in JSON without breaking it: only texts inside it are changed, so a value with a quote in it is safe.
    /// Anything that isn't JSON is filled in as text.
    /// </summary>
    public static string RenderJson(string text, Func<string, string?> find)
    {
        if (!text.Contains('#')) return text;
        JsonNode? node;
        try { node = JsonNode.Parse(text); }
        catch (JsonException) { return Render(text, find); }
        return Fill(node)?.ToJsonString(compact) ?? text;

        JsonNode? Fill(JsonNode? value) => value switch
        {
            JsonObject o => new JsonObject(o.OrderBy(e => e.Key, StringComparer.Ordinal).Select(e => KeyValuePair.Create(e.Key, Fill(e.Value)))),
            JsonArray a => new JsonArray([.. a.Select(Fill)]),
            JsonValue v when v.TryGetValue(out string? s) => JsonValue.Create(Render(s, find)),
            _ => value?.DeepClone(),
        };
    }

    /// <summary>Part of a payload, such as "leader.name" or "songs.0". Null when it isn't there.</summary>
    internal static ValuePayload? Part(ValuePayload payload, IEnumerable<string> path)
    {
        if (payload.Type != ValueType.Payload) return null;
        JsonNode? node;
        try { node = JsonNode.Parse(payload.Text); }
        catch (JsonException) { return null; }
        foreach (string step in path)
        {
            node = node switch
            {
                JsonObject o when o.ContainsKey(step) => o[step],
                JsonArray a when int.TryParse(step, out int i) && i >= 0 && i < a.Count => a[i],
                _ => null,
            };
            if (node is null) return null;
        }
        return node switch
        {
            JsonValue v when v.TryGetValue(out string? s) => ValuePayload.Of(s),
            JsonValue v when v.TryGetValue(out bool b) => ValuePayload.Of(b),
            JsonValue v when Json.Num(v) is { } n => ValuePayload.Of(n),
            _ => ValuePayload.OfJson(node!.ToJsonString(compact)),
        };
    }

    /// <summary>
    /// The names a text mentions: every word, and what's in braces. More than the values it really uses, never
    /// fewer. Used to leave alone what nothing asks for.
    /// </summary>
    public static HashSet<string> Mentioned(string text)
    {
        var names = new HashSet<string>(StringComparer.Ordinal);
        int start = -1, brace = -1;
        for (int i = 0; i <= text.Length; i++)
        {
            char c = i < text.Length ? text[i] : ' ';
            if (char.IsLetterOrDigit(c) || c == '_') { if (start < 0) start = i; }
            else if (start >= 0)
            {
                names.Add(text[start..i].ToLowerInvariant());
                start = -1;
            }
            if (c == '{') brace = i;
            else if (c == '}' && brace >= 0)
            {
                if (i - brace <= 200 && Name(text[(brace + 1)..i]) is { Length: > 0 } name) names.Add(name);
                brace = -1;
            }
        }
        return names;
    }
}
