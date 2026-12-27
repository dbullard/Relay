using System.Globalization;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>What a ProPresenter action does. It's saved as the request it makes, so a dashboard from any Relay reads back as the same command.</summary>
/// <param name="Kind">One of <see cref="Sections"/>, or "custom" for a request Relay has no name for.</param>
/// <param name="Index">Counted from 0, as ProPresenter does.</param>
/// <param name="Target">The id of the chosen macro, look, timer, message or clear group.</param>
public sealed record ProPresenterCommand(string Kind, int Index = 0, string Layer = "slide", string Target = "", string Operation = "start", string Text = "")
{
    public const string Custom = "custom", ClearAllPath = "relay:clear-all-layers";

    public static readonly IReadOnlyList<(string Title, (string Value, string Name)[] Kinds)> Sections =
    [
        ("Slides", [("slideNext", "Slide Next"), ("slidePrevious", "Slide Previous"), ("goToCue", "Go to Slide (active presentation)"), ("goToPlaylistItem", "Go to Playlist Item")]),
        ("Media & Audio", [("mediaNext", "Media Bin Next"), ("mediaPrevious", "Media Bin Previous"), ("audioNext", "Audio Next"), ("audioPrevious", "Audio Previous")]),
        ("Clear", [("clearAll", "Clear All"), ("clearLayer", "Clear Layer"), ("clearGroup", "Clear Group")]),
        ("Macros & Looks", [("macro", "Macro"), ("look", "Look")]),
        ("Timers", [("timer", "Timer"), ("allTimers", "All Timers")]),
        ("Messages", [("showMessage", "Show Message"), ("hideMessage", "Hide Message"), ("showStageMessage", "Show Stage Message"), ("hideStageMessage", "Hide Stage Message")]),
    ];

    public static readonly (string Value, string Name)[] Layers =
    [
        ("slide", "Slide"), ("media", "Media"), ("audio", "Audio"), ("props", "Props"), ("messages", "Messages"), ("announcements", "Announcements"), ("video_input", "Video Input"),
    ];

    public static readonly (string Value, string Name)[] Operations = [("start", "Start"), ("stop", "Stop"), ("reset", "Reset")];

    public string Title => Sections.SelectMany(s => s.Kinds).FirstOrDefault(k => k.Value == Kind).Name ?? "Custom request";

    /// <summary>Where ProPresenter lists what this picks from, or null.</summary>
    public string? List => Kind switch
    {
        "clearGroup" => "/v1/clear/groups", "macro" => "/v1/macros", "look" => "/v1/looks", "timer" => "/v1/timers", "showMessage" or "hideMessage" => "/v1/messages", _ => null,
    };

    /// <summary>What it picks, for a label.</summary>
    public string TargetName => Kind switch { "clearGroup" => "Group", "macro" => "Macro", "look" => "Look", "timer" => "Timer", _ => "Message" };

    public static ProPresenterCommand From(JsonObject settings)
    {
        string path = Slashed(settings.Str("triggerPath")), method = (settings.Str("method") ?? "GET").ToUpperInvariant();
        if (path == "/" + ClearAllPath) return new("clearAll");
        if (!path.StartsWith("/v1/", StringComparison.Ordinal)) return new(Custom);
        return path[4..].Split('/') switch
        {
            ["trigger", "next"] => new("slideNext"),
            ["trigger", "previous"] => new("slidePrevious"),
            ["trigger", var bin, "next"] when bin is "media" or "audio" => new(bin + "Next"),
            ["trigger", var bin, "previous"] when bin is "media" or "audio" => new(bin + "Previous"),
            ["stage", "message"] => method == "DELETE" ? new("hideStageMessage") : new("showStageMessage", Text: settings.Str("bodyText") ?? ""),
            ["timers", var does] when IsOperation(does) => new("allTimers", Operation: does),
            ["timer", var id, var does] when IsOperation(does) => new("timer", Target: id, Operation: does),
            ["clear", "layer", var layer] when Layers.Any(l => l.Value == layer) => new("clearLayer", Layer: layer),
            ["clear", "group", var id, "trigger"] => new("clearGroup", Target: id),
            ["macro", var id, "trigger"] => new("macro", Target: id),
            ["look", var id, "trigger"] => new("look", Target: id),
            ["message", var id, "trigger"] => new("showMessage", Target: id),
            ["message", var id, "clear"] => new("hideMessage", Target: id),
            ["presentation", "active", var at, "trigger"] when Position(at) is { } index => new("goToCue", index),
            ["playlist", "active", "presentation", var at, "trigger"] when Position(at) is { } index => new("goToPlaylistItem", index),
            _ => new(Custom),
        };

        static bool IsOperation(string word) => Operations.Any(o => o.Value == word);
        static int? Position(string text) => int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out int n) ? n : null;
    }

    /// <summary>Another action, keeping the chosen message when both pick one.</summary>
    public ProPresenterCommand As(string kind) => new(kind, Target: IsMessage(kind) && IsMessage(Kind) ? Target : "");

    private static bool IsMessage(string kind) => kind is "showMessage" or "hideMessage";

    /// <summary>Writes the command into a node's settings. Its connection stays as it was.</summary>
    public void Save(JsonObject settings, string? targetName = null)
    {
        settings["triggerPath"] = Kind == "clearAll" ? ClearAllPath : Path;
        Put("method", Method == "GET" ? null : Method);
        Put("bodyText", Kind == "showStageMessage" ? Text : null);
        Put("targetName", targetName);

        void Put(string key, string? value)
        {
            if (value is null) settings.Remove(key);
            else settings[key] = value;
        }
    }

    private string Method => Kind switch { "showMessage" => "POST", "showStageMessage" => "PUT", "hideStageMessage" => "DELETE", _ => "GET" };

    private string Path => Kind switch
    {
        "slideNext" => "/v1/trigger/next", "slidePrevious" => "/v1/trigger/previous",
        "mediaNext" => "/v1/trigger/media/next", "mediaPrevious" => "/v1/trigger/media/previous",
        "audioNext" => "/v1/trigger/audio/next", "audioPrevious" => "/v1/trigger/audio/previous",
        "goToCue" => string.Create(CultureInfo.InvariantCulture, $"/v1/presentation/active/{Index}/trigger"),
        "goToPlaylistItem" => string.Create(CultureInfo.InvariantCulture, $"/v1/playlist/active/presentation/{Index}/trigger"),
        "clearLayer" => $"/v1/clear/layer/{Layer}", "clearGroup" => $"/v1/clear/group/{Target}/trigger",
        "macro" => $"/v1/macro/{Target}/trigger", "look" => $"/v1/look/{Target}/trigger",
        "timer" => $"/v1/timer/{Target}/{Operation}", "allTimers" => $"/v1/timers/{Operation}",
        "showMessage" => $"/v1/message/{Target}/trigger", "hideMessage" => $"/v1/message/{Target}/clear",
        "showStageMessage" or "hideStageMessage" => "/v1/stage/message",
        _ => "",
    };

    private static string Slashed(string? path) => path?.Trim() is not { Length: > 0 } text ? "" : text.StartsWith('/') ? text : "/" + text;

    /// <summary>Why it can't be sent as it's set up, or null.</summary>
    public string? Problem(JsonObject settings) =>
        List is not null && Target.Trim().Length == 0 ? $"Choose a {(Kind == "clearGroup" ? "clear group" : TargetName.ToLowerInvariant())} in the node’s settings."
        : Kind == Custom && Slashed(settings.Str("triggerPath")).Length == 0 ? "Invalid ProPresenter trigger path." : null;

    /// <summary>In words, with the name of what was chosen.</summary>
    public string Describe(JsonObject settings) => Kind switch
    {
        Custom => $"{(settings.Str("method") ?? "GET").ToUpperInvariant()} {Slashed(settings.Str("triggerPath"))}",
        "goToCue" => $"Go to slide {Index + 1}", "goToPlaylistItem" => $"Go to playlist item {Index + 1}",
        "clearLayer" => $"Clear {Layers.First(l => l.Value == Layer).Name}",
        "allTimers" => $"All Timers: {Operations.First(o => o.Value == Operation).Name}",
        "timer" => $"Timer {settings.Str("targetName")}: {Operations.First(o => o.Value == Operation).Name}",
        "showStageMessage" => $"Show Stage Message “{Text}”",
        _ when List is not null => $"{Title} {settings.Str("targetName")}".Trim(),
        _ => Title,
    };

    /// <summary>Carries it out. Throws <see cref="GearException"/> when ProPresenter doesn't take it.</summary>
    public async Task Send(JsonObject settings, ProPresenterClient client, CancellationToken stop)
    {
        if (Kind == "clearAll")
        {
            // An older ProPresenter without one of the layers still clears the rest, so this only fails when none did.
            var failures = await Task.WhenAll(Layers.Select(async layer =>
            {
                try { await client.Do($"/v1/clear/layer/{layer.Value}", stop); }
                catch (GearException e) { return e; }
                return null;
            }));
            if (failures.All(f => f is not null)) throw failures[0]!;
            return;
        }
        if (Kind == Custom) await client.Do(Slashed(settings.Str("triggerPath")), stop);
        else await client.Do(Path, stop, Method, Kind switch { "showMessage" => new JsonArray(), "showStageMessage" => JsonValue.Create(Text), _ => null });
    }

    /// <summary>The entries of one of ProPresenter's lists.</summary>
    public static IReadOnlyList<(string Id, string Name)> Items(JsonNode? reply) =>
        [.. (reply as JsonArray ?? []).OfType<JsonObject>().Select(o => o.Obj("id")).Where(i => i?.Str("uuid") is not null).Select(i => (i!.Str("uuid")!, i!.Str("name") is { Length: > 0 } name ? name : i!.Str("uuid")!))];
}

/// <summary>The clip or column a Resolume action fires, counted from 1 as Resolume does.</summary>
public sealed record ResolumeTarget(bool IsColumn, int? Layer, int? Clip, int? Column, string Name, string LayerName)
{
    public static ResolumeTarget From(JsonObject s) =>
        new(s.Str("target") == "column", s.Int("layerIndex"), s.Int("clipIndex"), s.Int("columnIndex"), s.Str("targetName") ?? "", s.Str("layerName") ?? "");

    public bool IsChosen => Name.Length > 0 || (IsColumn ? Column : Layer) is not null;

    public string Label => IsColumn ? Name.Length > 0 ? $"Column ‘{Name}’" : $"Column {Column?.ToString(CultureInfo.InvariantCulture) ?? "?"}"
        : Name.Length > 0 ? $"Clip ‘{Name}’" : $"Layer {Layer?.ToString(CultureInfo.InvariantCulture) ?? "?"}, clip {Clip?.ToString(CultureInfo.InvariantCulture) ?? "?"}";

    public void Save(JsonObject settings)
    {
        void Put(string key, int? value)
        {
            if (value is { } n) settings[key] = n;
            else settings.Remove(key);
        }
        Put("layerIndex", Layer);
        Put("clipIndex", Clip);
        Put("columnIndex", Column);
        (settings["target"], settings["targetName"], settings["layerName"]) = (IsColumn ? "column" : "clip", Name, LayerName);
    }

    public static IReadOnlyList<(ResolumeTarget Target, string Label)> Choices(ResolumeComposition composition, bool columns) => columns
        ? [.. composition.Columns.Select((name, i) => (new ResolumeTarget(true, null, null, i + 1, name, ""), $"{i + 1} · {name}"))]
        : [.. from layer in composition.Layers from clip in layer.Clips where !clip.IsEmpty
              select (new ResolumeTarget(false, layer.Index, clip.Index, null, clip.Name, layer.Name), $"{layer.Name} › {(clip.Name.Length > 0 ? clip.Name : $"Clip {clip.Index}")}")];

    /// <summary>
    /// What to ask Resolume for. The saved place is used while the saved name is still there; otherwise the
    /// name is looked up, and has to be in exactly one place.
    /// </summary>
    public (string? Path, string? Problem) Find(ResolumeComposition composition)
    {
        if (!IsChosen) return (null, "Choose a clip or column first.");
        var all = Choices(composition, IsColumn).Select(c => c.Target).ToList();
        bool isThere = IsColumn ? Column is { } column && column >= 1 && column <= composition.Columns.Count && (Name.Length == 0 || composition.Columns[column - 1] == Name)
            : composition.Layers.FirstOrDefault(l => l.Index == Layer)?.Clips.FirstOrDefault(c => c.Index == Clip) is { } slot && (Name.Length == 0 || slot.Name == Name);
        if (isThere) return (Path, null);
        var named = Name.Length == 0 ? [] : all.Where(t => t.Name == Name).ToList();
        return named.Count switch
        {
            1 => (named[0].Path, null),
            0 => (null, $"{Label} not found. Check the deck that's open in Resolume."),
            _ => (null, $"{Label} is in more than one place."),
        };
    }

    private string Path => IsColumn ? string.Create(CultureInfo.InvariantCulture, $"/api/v1/composition/columns/{Column}/connect")
        : string.Create(CultureInfo.InvariantCulture, $"/api/v1/composition/layers/{Layer}/clips/{Clip}/connect");
}

/// <summary>A KLANG command as an automation node or a Button tile saves it. Only Engineer Cue is on Windows so far.</summary>
public sealed record KlangAction(string? DeviceId, string Kind, int Mix, string MixName)
{
    public static readonly (string Value, string Name)[] Kinds =
    [
        ("cue", "Cue Mix"), ("cueOff", "Cue Off"), ("mute", "Mute Input"), ("setLevel", "Set Input Level"), ("nudgeLevel", "Nudge Input Level"), ("setMixLevel", "Set Mix Level"),
        ("nudgeMix", "Nudge Mix Level"), ("recallSnapshot", "Recall Snapshot"), ("nextSnapshot", "Next Snapshot"), ("previousSnapshot", "Previous Snapshot"),
    ];

    public static JsonObject Create(string kind = "cue") => new()
    {
        ["id"] = Json.NewId(), ["kind"] = kind, ["mix"] = 1, ["input"] = 1, ["muteMode"] = "on", ["levelDB"] = 0.0, ["nudgeDB"] = 1.0, ["snapshotNumber"] = 1, ["mixName"] = "", ["channelName"] = "",
    };

    public static readonly (string Value, string Name)[] MuteModes = [("on", "Mute"), ("off", "Unmute"), ("toggle", "Toggle")];

    public int Input { get; init; } = 1;
    public string ChannelName { get; init; } = "";
    public string MuteMode { get; init; } = "on";
    public double LevelDb { get; init; }
    /// <summary>Less than 0 lowers.</summary>
    public double NudgeDb { get; init; } = 1;
    /// <summary>Counted from 1.</summary>
    public int Snapshot { get; init; } = 1;

    public static KlangAction From(JsonObject? s) => new(s?.Str("deviceId"), s?.Str("kind") ?? "mute", Math.Max(1, s?.Int("mix") ?? 1), s?.Str("mixName") ?? "")
    {
        Input = s?.Int("input") ?? 1, ChannelName = s?.Str("channelName") ?? "", MuteMode = s?.Str("muteMode") ?? "on",
        LevelDb = s?.Num("levelDB") ?? 0, NudgeDb = s?.Num("nudgeDB") ?? 1, Snapshot = s?.Int("snapshotNumber") ?? 1,
    };

    /// <summary>What a KLANG Cue tile asks for. 0 is off.</summary>
    public static KlangAction Cue(string deviceId, int mix) => new(deviceId, mix == 0 ? "cueOff" : "cue", Math.Max(1, mix), "");

    public bool NeedsInput => Kind is "mute" or "setLevel" or "nudgeLevel";
    public bool ChangesMix => NeedsInput || Kind is "setMixLevel" or "nudgeMix";
    public bool NeedsMix => ChangesMix || Kind == "cue";

    /// <summary>Which of <see cref="KlangControl.Permissions"/> it needs.</summary>
    public string Permission => Kind switch { "cue" or "cueOff" => "allowsCue", "mute" => "allowsMutes", "recallSnapshot" or "nextSnapshot" or "previousSnapshot" => "allowsSnapshots", _ => "allowsLevels" };

    /// <summary>What Sandbox Mode says: "Mute, mix 1, input 3".</summary>
    public string Text => string.Join(", ", new[]
    {
        Kind == "mute" ? MuteModes.FirstOrDefault(m => m.Value == MuteMode).Name ?? "Mute" : Title, NeedsMix ? $"mix {Mix}" : null, NeedsInput ? $"input {Input}" : null,
        Kind switch { "setLevel" or "setMixLevel" => $"{LevelDb:0.###} dB", "nudgeLevel" or "nudgeMix" => $"by {NudgeDb:0.###} dB", "recallSnapshot" => $"{Snapshot}", _ => null },
    }.OfType<string>());

    public string Title => Kinds.FirstOrDefault(k => k.Value == Kind).Name ?? Kind;
    public string Summary => NeedsMix ? $"{Title} · {(MixName.Length > 0 ? MixName : $"Mix {Mix}")}" : Title;
}
