using System.Globalization;
using System.Text.Json.Nodes;

namespace Relay.Core.Automation;

/// <summary>What fired, and the values it brought along.</summary>
public sealed record Payload(string SourceId, string? Text = null, double? Number = null, bool? Boolean = null);

/// <param name="Problem">Set when the comparison doesn't fit the value, so the answer is always false.</param>
public sealed record ConditionResult(bool Result, string Value, Payload Payload, DateTime At, string? Problem = null);

/// <summary>Variables, sources and If / Else, worked out as Relay for Mac does.</summary>
public static class GraphValues
{
    private static readonly DateTime swiftEpoch = new(2001, 1, 1, 0, 0, 0, DateTimeKind.Utc);

    /// <summary>Swift writes a date as seconds since 2001.</summary>
    public static double SwiftDate(DateTime date) => (date.ToUniversalTime() - swiftEpoch).TotalSeconds;

    public static string Number(double value, bool whole)
    {
        if (whole) value = Math.Truncate(value);
        return value == Math.Truncate(value) && Math.Abs(value) < 1e18 ? ((long)value).ToString(CultureInfo.InvariantCulture) : value.ToString("R", CultureInfo.InvariantCulture);
    }

    public static string CurrentTime(string? format, DateTime now) => format switch
    {
        "timeOfDayShort" => now.ToString("HH:mm", CultureInfo.InvariantCulture),
        "secondsSinceMidnight" => ((int)now.TimeOfDay.TotalSeconds).ToString(CultureInfo.InvariantCulture),
        "unixTimestamp" => new DateTimeOffset(now).ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture),
        _ => now.ToString("HH:mm:ss", CultureInfo.InvariantCulture),
    };

    /// <summary>A variable's value now: what's linked into it, else what an automation last set, else its manual value.</summary>
    public static string Variable(AutomationGraph graph, GraphNode node, DateTime now, int depth = 0)
    {
        var settings = graph.Settings(node);
        string type = settings.Str("valueType") ?? "text";
        if (Linked(graph, node, now, depth) is { } linked)
        {
            string value = Coerce(linked, type);
            if (type == "text" || value.Length > 0) return value;
        }
        if (settings.Str("sharedValueToken") is not null) return "";
        return type switch
        {
            "number" or "float" => Number(settings.Num("currentNumberValue") ?? settings.Num("manualNumberValue") ?? 0, type == "number"),
            "boolean" => settings.Bool("currentBooleanValue") ?? settings.Bool("manualBooleanValue") ?? false ? "true" : "false",
            _ => settings.Str("currentTextValue") ?? settings.Str("manualTextValue") ?? "",
        };
    }

    private static string? Linked(AutomationGraph graph, GraphNode node, DateTime now, int depth)
    {
        if (depth > 16 || graph.DataInput(node.Id) is not { } input) return null;
        var settings = graph.Settings(input.Node);
        string? text = input.Node.Kind.Key switch
        {
            "source.staticLabel" when settings.Str("mode") == "labelList" =>
                (settings.Str("label") ?? "").Split('\n').Select(l => l.Trim()).FirstOrDefault(l => l.Length > 0),
            "source.staticLabel" => (settings.Str("label") ?? "").Trim(),
            "source.currentTime" => CurrentTime(settings.Str("format"), now),
            "utility.variable" => Variable(graph, input.Node, now, depth + 1),
            _ => null,
        };
        return string.IsNullOrEmpty(text) ? null : text;
    }

    private static string Coerce(string raw, string type) => type switch
    {
        "number" or "float" => double.TryParse(raw.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out double d) && double.IsFinite(d) ? Number(d, type == "number") : "",
        "boolean" => raw.Trim().ToLowerInvariant() switch { "true" or "1" or "yes" or "on" => "true", "false" or "0" or "no" or "off" => "false", _ => "" },
        _ => raw,
    };

    public static void Update(JsonObject variable, Payload payload, DateTime now)
    {
        void Set(string key, JsonNode? value)
        {
            if (value is null) variable.Remove(key);
            else variable[key] = value;
        }
        switch (variable.Str("valueType"))
        {
            case "number": Set("currentNumberValue", payload.Number is { } n ? Math.Truncate(n) : null); break;
            case "float": Set("currentNumberValue", payload.Number); break;
            case "boolean": Set("currentBooleanValue", payload.Boolean); break;
            default: Set("currentTextValue", payload.Text ?? ""); break;
        }
        variable["lastUpdatedAt"] = SwiftDate(now);
        variable["sourceNodeId"] = payload.SourceId;
    }

    public static void Set(JsonObject variable, JsonObject action, DateTime now)
    {
        switch (variable.Str("valueType"))
        {
            case "number": variable["currentNumberValue"] = Math.Truncate(action.Num("numberValue") ?? 0); break;
            case "float": variable["currentNumberValue"] = action.Num("numberValue") ?? 0; break;
            case "boolean": variable["currentBooleanValue"] = action.Bool("booleanValue") ?? false; break;
            default: variable["currentTextValue"] = action.Str("textValue") ?? ""; break;
        }
        variable["lastUpdatedAt"] = SwiftDate(now);
    }

    /// <summary>What a Set Variable action sets, in words.</summary>
    public static string SetText(JsonObject variable, JsonObject action) => variable.Str("valueType") switch
    {
        "number" => Number(action.Num("numberValue") ?? 0, true),
        "float" => Number(action.Num("numberValue") ?? 0, false),
        "boolean" => action.Bool("booleanValue") == true ? "true" : "false",
        _ => action.Str("textValue") ?? "",
    };

    public static ConditionResult Check(AutomationGraph graph, GraphNode condition, Payload payload, DateTime now)
    {
        var settings = graph.Settings(condition);
        string comparison = settings.Str("operator") ?? "isTrue";
        string wanted = settings.Str("comparisonText") ?? "";

        ConditionResult Answer(string value, string kind, bool? result) => new(result ?? false, value, payload, now,
            result is null ? $"'{Choices.Name(Choices.Operators, comparison)}' doesn't apply to {kind} values" : null);
        ConditionResult Text(string label, string value) => comparison is "equals" or "notEquals" or "contains" && SendText.SharedValue(wanted) is { } token
            ? new(false, $"{label}: {value}", payload, now, SendText.NeedsSharedValue(token)) : Answer($"{label}: {value}", "text", TextMatches(value, comparison, wanted));
        ConditionResult Num(string label, double value) =>
            Answer($"{label}: {Number(value, false)}", "number", NumberMatches(value, comparison, settings.Num("comparisonNumber") ?? 0));
        ConditionResult YesNo(string label, bool value) =>
            Answer($"{label}: {(value ? "true" : "false")}", "boolean", BooleanMatches(value, comparison, settings.Bool("comparisonBoolean") ?? true));
        ConditionResult Missing(string value) => new(false, value, payload, now);

        switch (settings.Str("sourceKind"))
        {
            case "payloadText": return payload.Text is { } text ? Text("Payload text", text) : Missing("Payload text: <missing>");
            case "payloadNumber": return payload.Number is { } number ? Num("Payload number", number) : Missing("Payload number: <missing>");
            case "variable":
                if (settings.Str("variableNodeId") is not { } id || graph.Nodes.GetValueOrDefault(id) is not { Kind.Key: "utility.variable" } node)
                    return Missing("Variable: <not selected>");
                string value = Variable(graph, node, now);
                var variable = graph.Settings(node);
                return variable.Str("valueType") switch
                {
                    "number" or "float" => Num("Variable number",
                        double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out double d) ? d : variable.Num("manualNumberValue") ?? 0),
                    "boolean" => YesNo("Variable boolean", value == "true"),
                    _ => Text("Variable text", value),
                };
            default: return payload.Boolean is { } boolean ? YesNo("Payload boolean", boolean) : Missing("Payload boolean: <missing>");
        }
    }

    private static string Plain(string text) => string.Concat(text.Trim().Where(c => !char.IsControl(c)));

    private static bool? TextMatches(string value, string comparison, string wanted)
    {
        (value, wanted) = (Plain(value), Plain(wanted));
        return comparison switch
        {
            "equals" => value == wanted, "notEquals" => value != wanted,
            // An empty text is in nothing, as in Relay for Mac.
            "contains" => wanted.Length > 0 && value.Contains(wanted, StringComparison.CurrentCultureIgnoreCase),
            "isEmpty" => value.Length == 0, "isNotEmpty" => value.Length > 0, _ => null,
        };
    }

    private static bool? NumberMatches(double value, string comparison, double wanted) => comparison switch
    {
        "equals" => value == wanted, "notEquals" => value != wanted, "greaterThan" => value > wanted, "lessThan" => value < wanted, _ => null,
    };

    private static bool? BooleanMatches(bool value, string comparison, bool wanted) => comparison switch
    {
        "equals" => value == wanted, "notEquals" => value != wanted, "isTrue" => value, "isFalse" => !value, _ => null,
    };
}

/// <summary>The choices in a node's menus: what's saved, and what Relay for Mac calls it.</summary>
public static class Choices
{
    public static readonly (string Value, string Name)[] Operators =
    [
        ("equals", "Equals"), ("notEquals", "Does Not Equal"), ("contains", "Contains"), ("greaterThan", "Greater Than"), ("lessThan", "Less Than"),
        ("isTrue", "Is True"), ("isFalse", "Is False"), ("isEmpty", "Is Empty"), ("isNotEmpty", "Is Not Empty"),
    ];

    public static readonly (string Value, string Name)[] ConditionSources =
        [("payloadText", "Payload Text"), ("payloadNumber", "Payload Number"), ("payloadBoolean", "Payload Boolean"), ("variable", "Variable")];

    public static readonly (string Value, string Name)[] ValueTypes = [("text", "Text"), ("number", "Integer"), ("float", "Float"), ("boolean", "Boolean")];

    public static readonly (string Value, string Name)[] AppCommands =
    [
        ("selectFirstTab", "Select first tab"), ("selectPreviousTab", "Select previous tab"), ("selectNextTab", "Select next tab"), ("selectLastTab", "Select last tab"),
        ("refreshPCO", "Refresh Planning Center"), ("resyncDeviceNames", "Resync console and wireless names"), ("clearSplMeters", "Clear SPL meters"),
        ("clearLiveTranscript", "Clear live transcript"), ("switchToCanvasView", "Switch to Canvas View"), ("switchToAutomationView", "Switch to Automation View"),
        ("enterLiveMode", "Enter Live Mode"), ("exitLiveMode", "Exit Live Mode"), ("toggleLiveMode", "Toggle Live Mode"), ("holdAutomations", "Hold automations"),
        ("resumeAutomations", "Resume automations"), ("toggleHoldAutomations", "Toggle Hold Automations"), ("saveDashboard", "Save dashboard"),
        ("saveDashboardAs", "Save dashboard as"), ("startSplLogging", "Start SPL logging"), ("stopSplLogging", "Stop SPL logging"), ("toggleSplLogging", "Toggle SPL logging"),
    ];

    /// <summary>Commands for parts of Relay that aren't on Windows yet.</summary>
    public static readonly IReadOnlySet<string> CommandsNotOnWindows = new HashSet<string>
        { "resyncDeviceNames", "clearSplMeters", "clearLiveTranscript", "startSplLogging", "stopSplLogging", "toggleSplLogging" };

    public static readonly (string Value, string Name)[] MidiKinds =
        [("noteOn", "Note On"), ("noteOff", "Note Off"), ("programChange", "Program Change"), ("controlChange", "Control Change"), ("sysex", "SysEx")];

    public static readonly (string Value, string Name)[] TimeFormats =
        [("timeOfDay", "HH:mm:ss"), ("timeOfDayShort", "HH:mm"), ("secondsSinceMidnight", "Seconds since midnight"), ("unixTimestamp", "Unix timestamp")];

    public static readonly (string Value, string Name)[] AppStates =
        [("enterLiveMode", "Enter Live Mode"), ("exitLiveMode", "Exit Live Mode"), ("tabSwitch", "Tab switch"), ("appLaunch", "App launch")];

    public static readonly (string Value, string Name)[] PlanEvents =
        [("planUpdated", "Plan updated"), ("liveItemChanged", "LIVE item changed"), ("liveItemOverran", "LIVE item ran over")];

    public static string Name((string Value, string Name)[] choices, string? value) => choices.FirstOrDefault(c => c.Value == value).Name ?? value ?? "";

    /// <summary>
    /// The command an In-App Action runs. The Hold commands are saved beside an older one, so that versions of
    /// Relay for Mac without them can still open the file.
    /// </summary>
    public static string AppCommand(JsonObject settings) => settings.Str("holdCommand") ?? settings.Str("actionKind") ?? "selectNextTab";

    public static void SetAppCommand(JsonObject settings, string command)
    {
        if (command is "holdAutomations" or "resumeAutomations" or "toggleHoldAutomations")
        {
            settings["actionKind"] = "resyncDeviceNames";
            settings["refreshDeviceOptions"] = NodeCatalog.RefreshOptions("selectedDevices");
            settings["holdCommand"] = command;
            return;
        }
        if (settings.Remove("holdCommand")) settings["refreshDeviceOptions"] = NodeCatalog.RefreshOptions("allDevices");
        settings["actionKind"] = command;
    }
}
