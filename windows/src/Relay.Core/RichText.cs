using System.Text;
using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>
/// The words in a Text module. Relay for Mac saves rich text in Swift's AttributedString format: a plain
/// string, a list that alternates text and its formatting, or (over ten runs) that list beside a table of
/// formats. The formatting is archived Apple objects, so this app reads the words only.
/// </summary>
public static class RichText
{
    public static (string Text, bool HasFormatting) Read(JsonNode? node)
    {
        switch (node)
        {
            case JsonValue v when v.TryGetValue(out string? s):
                return (s, false);
            case JsonArray runs:
                return ReadRuns(runs);
            case JsonObject o when o["runs"] is JsonArray runs:
                return (ReadRuns(runs).Text, true);
            default:
                return ("", false);
        }
    }

    private static (string Text, bool HasFormatting) ReadRuns(JsonArray runs)
    {
        var text = new StringBuilder();
        bool formatted = false;
        foreach (var item in runs)
        {
            if (item is JsonValue v && v.TryGetValue(out string? s)) text.Append(s);
            else if (item is JsonObject { Count: > 0 } or JsonValue) formatted = true;
        }
        return (text.ToString(), formatted);
    }
}
