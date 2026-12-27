using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>One button of a Button tile. Settings a file leaves out have the values Relay for Mac gives them.</summary>
public sealed class ButtonModel(JsonObject json) : JsonModel(json)
{
    public static readonly RelayColor UsualBackground = RelayColor.White.Faded(0.12), UsualBorder = RelayColor.White.Faded(0.18), UsualSubtitle = RelayColor.White.Faded(0.7);

    public string Title => Json.Str("title") ?? "Button";
    public string Subtitle => Json.Str("subtitle") ?? "";
    public IReadOnlyList<JsonObject> Actions => (Json.Arr("actions") ?? []).OfType<JsonObject>().ToList();
    public JsonObject Icon => Json.Obj("icon") ?? [];
    public JsonObject Behavior => Json.Obj("behavior") ?? [];
    public JsonObject Availability => Json.Obj("availability") ?? [];
    public JsonObject Feedback => Json.Obj("feedback") ?? [];
    public JsonObject State => Json.Obj("statePresentation") ?? [];
    public RelayColor Color(string key, RelayColor usual) => RelayColor.From(Json.Obj("color")?.Obj(key)) ?? usual;

    public string StateSource => State.Str("source") ?? "none";
    public int CommandDelay => Math.Max(0, Behavior.Int("commandDelayMilliseconds") ?? 0);
    public double Cooldown => Math.Clamp(Behavior.Num("cooldownSeconds") ?? 0, 0, 3600);
    public bool ShowsResultBadge => Feedback.Bool("showsResultBadge") ?? true;
    public bool ShowsRunning => Feedback.Bool("showsRunningIndicator") ?? true;

    /// <summary>Older files name a picture two other ways.</summary>
    public string? Symbol(bool isActive)
    {
        if (State.Str(isActive ? "activeIconToken" : "inactiveIconToken")?.Trim() is { Length: > 0 } own) return own;
        string? name = Icon.Str("systemName")?.Trim();
        return Icon.Str("source") is "none" || string.IsNullOrEmpty(name) ? null : name;
    }

    public string TitleFor(bool isActive) => State.Str(isActive ? "activeTitle" : "inactiveTitle")?.Trim() is { Length: > 0 } own ? own : Title.Trim();
    public string SubtitleFor(bool isActive) => State.Str(isActive ? "activeSubtitle" : "inactiveSubtitle")?.Trim() is { Length: > 0 } own ? own : Subtitle.Trim();

    /// <summary>liveOnly, editOnly or always. Older buttons said “always” with two settings.</summary>
    public string WorksIn => Availability.Str("liveModeRequirement") is { } set and not "liveOnly" ? set
        : Behavior.Bool("allowsTriggerWhileEditing") == true ? "always" : "liveOnly";

    /// <summary>Why it can't be pressed right now, or null when it can.</summary>
    public string? Unavailable(bool isLive, bool isActive, bool isRunning, bool isCoolingDown)
    {
        if (WorksIn == "liveOnly" && !isLive) return "Live Mode only";
        if (WorksIn == "editOnly" && isLive) return "Edit mode only";
        switch (Availability.Str("stateRequirement"))
        {
            case "active" when !isActive: return "Waiting for active state";
            case "inactive" when isActive: return "Unavailable while active";
        }
        if (isRunning && (Availability.Bool("disablesWhileRunning") ?? true)) return "Running";
        return isCoolingDown ? "Cooling down" : null;
    }

    /// <summary>The question asked before it runs. It names the button unless the owner wrote their own.</summary>
    public string Question
    {
        get
        {
            if (Behavior.Str("confirmationTitle")?.Trim() is { Length: > 0 } own) return own;
            string name = Title.Trim().ReplaceLineEndings(" ");
            return name.Length == 0 ? "Run this button?" : $"Run “{name}”?";
        }
    }

    public static JsonObject Create(string title = "Button") => new()
    {
        ["id"] = Relay.Core.Json.NewId(), ["title"] = title, ["subtitle"] = "", ["actions"] = new JsonArray(),
        ["icon"] = new JsonObject { ["source"] = "none", ["systemName"] = "", ["placement"] = "leading", ["size"] = 18.0 },
        ["behavior"] = new JsonObject
        {
            ["interactionMode"] = "momentary", ["requiresConfirmation"] = false, ["confirmationTitle"] = "", ["confirmationMessage"] = "",
            ["cooldownSeconds"] = 0.0, ["allowsTriggerWhileEditing"] = false, ["commandDelayMilliseconds"] = 0,
        },
        ["availability"] = new JsonObject
        {
            ["liveModeRequirement"] = "liveOnly", ["stateRequirement"] = "any", ["disablesWhileRunning"] = true, ["disablesDuringCooldown"] = true,
        },
        ["feedback"] = new JsonObject
        {
            ["animatePress"] = true, ["showsRunningIndicator"] = true, ["showsResultBadge"] = true, ["resultBadgeDurationSeconds"] = 1.5, ["emitsDetailedEvents"] = true,
        },
        ["statePresentation"] = new JsonObject
        {
            ["source"] = "none", ["showsBadge"] = true, ["selectedTabIndex"] = 1, ["activeTitle"] = "", ["inactiveTitle"] = "",
            ["activeSubtitle"] = "", ["inactiveSubtitle"] = "", ["activeIconToken"] = "", ["inactiveIconToken"] = "",
        },
        ["color"] = new JsonObject
        {
            ["backgroundColor"] = UsualBackground.ToJson(), ["borderColor"] = UsualBorder.ToJson(),
            ["titleColor"] = RelayColor.White.ToJson(), ["subtitleColor"] = UsualSubtitle.ToJson(),
        },
    };

    public static JsonObject CreateAction(string kind, string command = "selectNextTab") => new()
    {
        ["id"] = Relay.Core.Json.NewId(),
        ["action"] = kind switch
        {
            "osc" => new JsonObject
            {
                ["type"] = "osc", ["osc"] = new JsonObject
                {
                    ["endpoint"] = new JsonObject { ["host"] = "127.0.0.1", ["port"] = 8000 }, ["address"] = "/relay/button",
                },
            },
            "midi" => new JsonObject
            {
                ["type"] = "midi", ["midi"] = new JsonObject
                {
                    ["kind"] = "noteOn", ["channel"] = 1, ["note"] = 60, ["velocity"] = 100, ["control"] = 1, ["value"] = 127, ["program"] = 0,
                },
            },
            "klang" => new JsonObject { ["type"] = "klang", ["klang"] = Gear.KlangAction.Create() },
            "companion" => new JsonObject { ["type"] = "companion", ["companion"] = Gear.CompanionAction.Create() },
            "music" => new JsonObject { ["type"] = "music", ["music"] = Music.MusicAction.Create() },
            _ => new JsonObject { ["type"] = "internalCommand", ["internalCommand"] = command },
        },
        ["appControlRefreshDeviceOptions"] = Automation.NodeCatalog.RefreshOptions("allDevices"),
    };
}

/// <summary>A Button tile's settings: its buttons, and the look they share.</summary>
public sealed class ButtonGroup(ModuleModel module)
{
    private readonly JsonObject settings = module.Settings;

    /// <summary>A file from when a tile had just one button keeps that button's settings on the tile. Its id is the button's too.</summary>
    public IReadOnlyList<ButtonModel> Buttons
    {
        get
        {
            if (settings.Arr("buttons") is { } list) return list.OfType<JsonObject>().Select(b => new ButtonModel(Upgraded(b))).ToList();
            return [new ButtonModel(FromOneButton())];
        }
    }

    public int? Columns => settings.Obj("layout")?.Int("columnsPerRow") is > 0 and var c ? Math.Min(c, 64) : null;
    public double Style(string key, double usual) => Math.Clamp(settings.Obj("sharedStyle")?.Num(key) ?? settings.Obj("style")?.Num(key) ?? usual, 0, 200);

    /// <summary>Rewrites a one-button tile as a list of buttons, so it can be edited.</summary>
    public void PrepareToEdit()
    {
        if (settings.Arr("buttons") is null)
        {
            var button = FromOneButton();
            var style = new JsonObject();
            foreach (var (key, usual) in new[] { ("cornerRadius", 12.0), ("horizontalPadding", 12.0), ("verticalPadding", 10.0) }) style[key] = Style(key, usual);
            style["buttonSpacing"] = 8.0;
            foreach (string key in new[] { "title", "subtitle", "actions", "action", "appControlRefreshDeviceOptions", "icon", "behavior", "availability", "feedback", "statePresentation", "style" })
                settings.Remove(key);
            settings["buttons"] = new JsonArray(button);
            settings["sharedStyle"] = style;
        }
        foreach (var button in settings.Arr("buttons")!.OfType<JsonObject>())
        {
            var whole = Upgraded(button);
            foreach (var (key, usual) in ButtonModel.Create())
            {
                if (whole[key] is JsonObject had && usual is JsonObject parts)
                {
                    // The Mac needs every value inside behavior, availability and feedback.
                    foreach (var (part, value) in parts) if (!had.ContainsKey(part)) had[part] = value?.DeepClone();
                }
                else if (!whole.ContainsKey(key)) whole[key] = usual?.DeepClone();
            }
            if (whole == button) continue;
            foreach (string key in button.Select(e => e.Key).ToList()) button.Remove(key);
            foreach (string key in whole.Select(e => e.Key).ToList())
            {
                var value = whole[key];
                whole.Remove(key);
                button[key] = value;
            }
        }
    }

    private JsonObject FromOneButton()
    {
        var button = (JsonObject)settings.DeepClone();
        var style = button.Obj("style");
        button.Remove("style");
        button["color"] = new JsonObject();
        foreach (string key in new[] { "backgroundColor", "borderColor", "titleColor", "subtitleColor" })
            if (style?.Obj(key) is { } color) button.Obj("color")![key] = color.DeepClone();
        return Upgraded(button);
    }

    /// <summary>A button from when it had just one command, or one that names its picture the old way.</summary>
    private static JsonObject Upgraded(JsonObject button)
    {
        bool oneAction = button.Arr("actions") is null && button.Obj("action") is not null;
        bool oldIcon = button.Obj("icon")?.Str("source") is "preset" or "customSymbol";
        if (!oneAction && !oldIcon) return button;
        button = (JsonObject)button.DeepClone();
        if (oneAction)
        {
            button["actions"] = new JsonArray(new JsonObject
            {
                ["id"] = Json.NewId(), ["action"] = button["action"]!.DeepClone(),
                ["appControlRefreshDeviceOptions"] = button["appControlRefreshDeviceOptions"]?.DeepClone() ?? Automation.NodeCatalog.RefreshOptions("allDevices"),
            });
            button.Remove("action");
            button.Remove("appControlRefreshDeviceOptions");
        }
        if (oldIcon && button.Obj("icon") is { } icon)
        {
            if (icon.Str("source") == "preset") icon["systemName"] = Presets.GetValueOrDefault(icon.Str("preset") ?? "", "play.fill");
            icon["source"] = "symbol";
            icon.Remove("preset");
        }
        return button;
    }

    private static readonly Dictionary<string, string> Presets = new()
    {
        ["play"] = "play.fill", ["stop"] = "stop.fill", ["pause"] = "pause.fill", ["live"] = "dot.radiowaves.left.and.right", ["record"] = "record.circle.fill",
        ["microphone"] = "mic.fill", ["transcript"] = "text.bubble.fill", ["waveform"] = "waveform", ["refresh"] = "arrow.clockwise",
        ["save"] = "square.and.arrow.down.fill", ["next"] = "forward.fill", ["previous"] = "backward.fill", ["automation"] = "bolt.fill",
        ["light"] = "lightbulb.fill", ["power"] = "power", ["warning"] = "exclamationmark.triangle.fill",
    };
}
