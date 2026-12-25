using System.Text.Json.Nodes;

namespace Relay.Core.Automation;

/// <summary>
/// A trigger that only the computer it happens on gets, such as an OSC message, passed to the one that runs the
/// automations. Relay for Mac calls it ForwardedTriggerFire, and ForwardedWordTrigger for a spoken word.
/// </summary>
/// <param name="RuleId">Which word of a Word Trigger was heard.</param>
public sealed record HeardTrigger(string NodeId, string Kind, string? Text = null, double? Number = null, bool? Boolean = null, string? RuleId = null)
{
    /// <summary>The word that was listened for, and the input that heard it.</summary>
    public string Phrase { get; init; } = "";
    public string SourceId { get; init; } = "";
    public string Source { get; init; } = "";

    /// <summary>Where linked computers take it.</summary>
    public string Path => RuleId is null ? "/automation/triggerFire/v1" : "/automation/wordTrigger/v1";

    /// <summary>Swift counts a date's seconds from here.</summary>
    private static readonly DateTimeOffset SwiftStart = new(2001, 1, 1, 0, 0, 0, TimeSpan.Zero);

    /// <summary>What a trigger from this source is called between computers. Null when every computer gets it itself, such as the time.</summary>
    internal static string? KindOf(string source) => source switch
    {
        "runtime.osc" => "osc", "runtime.midi" => "midi", "runtime.keystroke" => "keystroke",
        "runtime.dbReader" => "dbLevel", "runtime.timecode" => "timecode", "runtime.dawTransport" => "dawTransport", _ => null,
    };

    internal static bool CanBe(string nodeKind) => nodeKind is "moduleGroup.oscReceive" or "moduleGroup.midiReceive" or "moduleGroup.keystrokeTrigger"
        or "moduleGroup.dbThreshold" or "moduleGroup.timecodeTrigger" or "moduleGroup.dawTransportTrigger" or NodeCatalog.Words or NodeCatalog.Transcription;

    public JsonObject ToJson(string dashboardId)
    {
        var json = new JsonObject
        {
            ["dashboardID"] = dashboardId, ["nodeId"] = NodeId, ["timestamp"] = (DateTimeOffset.UtcNow - SwiftStart).TotalSeconds, ["fromDeviceName"] = "",
        };
        if (RuleId is not null)
        {
            (json["ruleId"], json["phrase"], json["sourceId"], json["sourceName"], json["matchedText"]) = (RuleId, Phrase, SourceId, Source, Text ?? "");
            return json;
        }
        json["kind"] = Kind;
        if (Text is not null) json["text"] = Text;
        if (Number is { } number && double.IsFinite(number)) json["number"] = number;
        if (Boolean is not null) json["boolean"] = Boolean;
        return json;
    }

    public static HeardTrigger? From(JsonObject json) =>
        json.Str("nodeId") is { } node && json.Str("kind") is { } kind ? new(node, kind, json.Str("text"), json.Num("number"), json.Bool("boolean")) : null;

    public static HeardTrigger? FromWord(JsonObject json) =>
        json.Str("nodeId") is { } node && json.Str("ruleId") is { } rule ? new(node, "word", json.Str("matchedText"), RuleId: rule) : null;
}
