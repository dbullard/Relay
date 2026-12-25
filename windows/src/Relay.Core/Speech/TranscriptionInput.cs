using System.Text.Json.Nodes;

namespace Relay.Core.Speech;

/// <summary>A microphone or interface channel this computer transcribes, with its gain and word filters. Tiles hold its id.</summary>
public sealed class TranscriptionInput(JsonObject json) : JsonModel(json)
{
    /// <summary>Where <see cref="Gear.Connections"/> keeps these.</summary>
    public const string Kind = "transcriptionInputs";

    public string Name { get => Json.Str("name") ?? "Input"; set => Json["name"] = value; }

    /// <summary>Null follows the computer's default input.</summary>
    public string? DeviceId
    {
        get => Json.Str("deviceUID");
        set { if (value is null) Json.Remove("deviceUID"); else Json["deviceUID"] = value; }
    }

    /// <summary>Counted from 0.</summary>
    public int Channel { get => Math.Clamp(Json.Int("channelIndex") ?? 0, 0, Audio.AudioInput.MostChannels - 1); set => Json["channelIndex"] = value; }
    public RelayColor Color { get => RelayColor.From(Json.Obj("color")) ?? RelayColor.White; set => Json["color"] = value.ToJson(); }
    public bool AutoGain { get => Json.Bool("autoGainEnabled") ?? true; set => Json["autoGainEnabled"] = value; }

    /// <summary>From 0 to 1. More picks up quieter speech.</summary>
    public double Sensitivity { get => Math.Clamp(Json.Num("sensitivity") ?? 0.4, 0, 1); set => Json["sensitivity"] = Math.Clamp(value, 0, 1); }

    public ProfanitySettings Profanity { get => ProfanitySettings.From(Json.Obj("profanitySettings")); set => Json["profanitySettings"] = value.ToJson(); }

    /// <summary>Words to show in place of others.</summary>
    public IReadOnlyList<(string Id, string From, string To)> Swaps
    {
        get => [.. (Json.Arr("wordFilters") ?? []).OfType<JsonObject>().Select(o => (o.Str("id") ?? "", o.Str("from") ?? "", o.Str("to") ?? ""))];
        set => Json["wordFilters"] = new JsonArray([.. value.Select(s => (JsonNode)new JsonObject { ["id"] = s.Id, ["from"] = s.From, ["to"] = s.To })]);
    }

    public static TranscriptionInput Create(string name) => new(new()
    {
        ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["channelIndex"] = 0, ["color"] = RelayColor.White.ToJson(), ["autoGainEnabled"] = true, ["sensitivity"] = 0.4,
        ["enginePreference"] = "auto", ["wordFilters"] = new JsonArray(), ["profanitySettings"] = new ProfanitySettings().ToJson(),
    });
}

/// <summary>One input of a Live Transcription tile, as the dashboard keeps it.</summary>
public sealed record TranscriptionSource(string Id, string DisplayName, string? ChannelName, string? DeviceId, int Channel, RelayColor Color, bool IsEnabled, string? InputId, bool LiveOnly)
{
    private static readonly RelayColor[] palette = [new(0.196, 0.678, 0.902), new(0.204, 0.780, 0.349), new(1, 0.584, 0), new(1, 0.8, 0)];

    public static TranscriptionSource From(JsonObject o) => new(o.Str("id") ?? "", o.Str("displayName") ?? "", o.Str("channelName"), o.Str("deviceUID"),
        Math.Clamp(o.Int("channelIndex") ?? 0, 0, Audio.AudioInput.MostChannels - 1), RelayColor.From(o.Obj("color")) ?? RelayColor.White, o.Bool("isEnabled") ?? true, o.Str("transInputID"), o.Bool("liveModeOnly") ?? false);

    /// <param name="index">Which one it is on the tile, counted from 0.</param>
    public static JsonObject Create(int index)
    {
        string name = index == 0 ? "Microphone" : $"Microphone {index + 1}";
        return new() { ["id"] = Json.NewId(), ["kind"] = "microphone", ["displayName"] = name, ["channelName"] = name, ["channelIndex"] = 0, ["color"] = palette[index % palette.Length].ToJson(), ["isEnabled"] = true };
    }

    /// <summary>A source that follows an input from Settings, and takes its name.</summary>
    public static JsonObject Create(TranscriptionInput input)
    {
        var o = new JsonObject
        {
            ["id"] = Json.NewId(), ["kind"] = "microphone", ["displayName"] = input.Name, ["channelIndex"] = input.Channel, ["color"] = input.Color.ToJson(), ["isEnabled"] = true, ["transInputID"] = input.Id,
        };
        if (input.DeviceId is { } device) o["deviceUID"] = device;
        return o;
    }

    public TranscriptionInput? Linked(IReadOnlyList<TranscriptionInput> inputs) => InputId is null ? null : inputs.FirstOrDefault(i => Json.SameId(i.Id, InputId));

    /// <summary>The input whose gain and filters apply: the linked one, or else the one on the same device and channel.</summary>
    public TranscriptionInput? Effective(IReadOnlyList<TranscriptionInput> inputs) => Linked(inputs) ?? inputs.FirstOrDefault(i => i.DeviceId == DeviceId && i.Channel == Channel);

    /// <summary>The name its lines carry.</summary>
    public string Name(IReadOnlyList<TranscriptionInput> inputs) =>
        ChannelName?.Trim() is { Length: > 0 } chosen ? chosen : Linked(inputs)?.Name.Trim() is { Length: > 0 } linked ? linked : DisplayName.Trim();
}

/// <summary>A Live Transcription tile's settings.</summary>
public sealed record TranscriptionSettings(bool IsEnabled, string Label, bool ListensOutsideLive, bool ShowsDiagnostics, bool RelativeTimes, bool ExportsTimes, bool ExportsNames,
    IReadOnlyList<TranscriptionSource> Sources, TranscriptLimits Limits, ProfanitySettings Profanity)
{
    /// <summary>How many inputs a dashboard can have on at once.</summary>
    public const int MostSources = 4;

    public static TranscriptionSettings From(ModuleModel module)
    {
        var o = module.Settings;
        return new(o.Bool("isEnabled") ?? true, o.Str("label")?.Trim() is { Length: > 0 } label ? label : "Live Transcription", o.Bool("listensOutsideLiveMode") ?? true, o.Bool("showsDiagnostics") ?? false,
            o.Bool("usesRelativeTimestamps") ?? false, o.Bool("includeTimestampsInExport") ?? true, o.Bool("includeSourceNamesInExport") ?? true,
            [.. (o.Arr("sources") ?? []).OfType<JsonObject>().Select(TranscriptionSource.From)], TranscriptLimits.From(o.Obj("retention")), ProfanitySettings.From(o.Obj("profanity")));
    }

    /// <summary>The inputs this tile should be listening to now.</summary>
    public IEnumerable<TranscriptionSource> Wanted(bool isLive) => IsEnabled ? Sources.Where(s => s.IsEnabled && (isLive || ListensOutsideLive && !s.LiveOnly)) : [];

    public TranscriptFilter Filter(TranscriptionSource? source, IReadOnlyList<TranscriptionInput> inputs) => source?.Effective(inputs) is { } input
        ? new(input.Swaps.Select(s => (s.From, s.To)), input.Profanity) : new([], Profanity);

    public static IEnumerable<ModuleModel> Modules(DashboardFile file) => file.Tabs.SelectMany(t => t.Tiles).SelectMany(t => t.Modules).Where(m => m.Type == "liveTranscription");

    /// <summary>How many inputs are on across the dashboard.</summary>
    public static int Enabled(DashboardFile file) => Modules(file).Sum(m => From(m).Sources.Count(s => s.IsEnabled));
}

/// <summary>How much of a transcript is kept. Zero is no limit.</summary>
public sealed record TranscriptLimits(bool IsOn, int Minutes, int Lines, int Characters)
{
    public static TranscriptLimits From(JsonObject? o) => new(o?.Bool("limitsEnabled") ?? false, Math.Max(0, o?.Int("maxMinutes") ?? 10), Math.Max(0, o?.Int("maxEntries") ?? 400), Math.Max(0, o?.Int("maxCharacters") ?? 8000));
}
