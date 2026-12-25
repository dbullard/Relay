using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>A model of wireless gear or console, by the name it's saved under.</summary>
public sealed record DeviceModel(string Id, string Name, int Channels = 0, int Port = 0, bool OnNetwork = true, bool IsPreview = false);

/// <summary>
/// A mixer or wireless receiver on this computer's list, in the shape Relay for Mac saves it. Anything only the Mac
/// uses, such as its console name settings, stays as it was.
/// </summary>
public sealed class DeviceProfile(JsonObject json) : JsonModel(json)
{
    public const string Shure = "shureWireless", Sennheiser = "sennheiserWireless", Klang = "klangProcessor", Console = "audioConsole", Vista = "vistaConsole";

    /// <summary>The order Settings lists them in.</summary>
    public static readonly IReadOnlyList<(string Kind, string Name)> Kinds =
        [(Console, "Audio Console"), (Vista, "Vista Console"), (Shure, "Shure Wireless"), (Sennheiser, "Sennheiser Wireless"), (Klang, "KLANG Processor")];

    public static readonly IReadOnlyList<DeviceModel> ShureModels =
    [
        new("AD4Q", "Axient Digital AD4Q (4-channel)", 4), new("AD4D", "Axient Digital AD4D (2-channel)", 2), new("AD4", "Axient Digital AD4 (1-channel)", 1),
        new("ANX4", "Axient Digital ANX4 (license-expandable)", 4, IsPreview: true), new("ADTD", "Axient Digital PSM ADT (license-expandable, IEM)", 2, IsPreview: true), new("ADTQ", "Axient Digital PSM ADTQ (license-expandable, IEM)", 4, IsPreview: true),
        new("ULXD4Q", "ULX-D ULXD4Q (4-channel)", 4), new("ULXD4D", "ULX-D ULXD4D (2-channel)", 2), new("ULXD4", "ULX-D ULXD4 (1-channel)", 1),
        new("QLXD4", "QLX-D QLXD4 (1-channel)", 1), new("SLXD4D", "SLX-D SLXD4D (2-channel)", 2), new("SLXD4", "SLX-D SLXD4 (1-channel)", 1),
        new("P10T", "PSM 1000 P10T (2-channel)", 2), new("PSM900", "PSM 900 P9T (1-channel)", 1, OnNetwork: false),
    ];

    public static readonly IReadOnlyList<DeviceModel> ConsoleModels =
    [
        new("DiGiCo", "DiGiCo", Port: 9000), new("Behringer_X32", "Behringer X32", Port: 10023), new("Midas_M32", "Midas M32", Port: 10023),
        new("Behringer_Wing", "Behringer Wing", Port: 2222, IsPreview: true),
        new("AH_dLive", "Allen & Heath dLive", Port: 51325, IsPreview: true), new("AH_Avantis", "Allen & Heath Avantis", Port: 51325, IsPreview: true),
        new("AH_SQ", "Allen & Heath SQ", Port: 51325, IsPreview: true), new("AH_Qu", "Allen & Heath Qu", Port: 51325, IsPreview: true),
        new("Yamaha_DM7", "Yamaha DM7", Port: 49280, IsPreview: true), new("Yamaha_Rivage", "Yamaha Rivage", Port: 49280, IsPreview: true),
        new("Yamaha_CL_QL", "Yamaha CL/QL", Port: 49280, IsPreview: true), new("Avid_VenueS6L", "Avid VENUE S6L", Port: 2223, IsPreview: true),
    ];

    public string Kind { get => Json.Str("kind") ?? Console; set => Json["kind"] = value; }
    public string KindName => Kinds.FirstOrDefault(k => k.Kind == Kind).Name ?? "Device";
    public string Name { get => Json.Str("name") ?? ""; set => Json["name"] = value; }
    public bool IsEnabled { get => Json.Bool("isEnabled") ?? true; set => Json["isEnabled"] = value; }

    public Endpoint Endpoint
    {
        get => new(Json.Str("host") ?? "", Json.Int("port") ?? 0);
        set => (Json["host"], Json["port"]) = (value.Host, value.Port);
    }

    public string Notes { get => Json.Str("notes") ?? ""; set => Put("notes", value); }

    private void Put(string key, string? value)
    {
        if (string.IsNullOrEmpty(value)) Json.Remove(key);
        else Json[key] = value;
    }

    /// <summary>The key this kind of device keeps its model under.</summary>
    private string? ModelKey => Kind switch
    {
        Shure => "shureModelIdentifier", Sennheiser => "sennheiserModelIdentifier", Console => "consoleModelIdentifier", _ => null,
    };

    public IReadOnlyList<DeviceModel> Models => Kind switch { Shure => ShureModels, Sennheiser => SennheiserModels.All, Console => ConsoleModels, _ => [] };

    /// <summary>The model that was picked, or the one its name mentions. The longest name wins, since "AD4" is part of "AD4Q".</summary>
    public DeviceModel? Model
    {
        get
        {
            string code = ModelKey is { } key ? (Json.Str(key) ?? "").Trim() : "";
            if (Kind == Console)
                code = code switch
                {
                    "Behringer X32" or "X32" => "Behringer_X32", "Midas M32" or "M32" => "Midas_M32",
                    _ when code.StartsWith("DiGiCo_", StringComparison.Ordinal) => "DiGiCo", _ => code,
                };
            if (Models.FirstOrDefault(m => m.Id.Equals(code, StringComparison.OrdinalIgnoreCase)) is { } picked) return picked;
            if (Kind == Console) return null;
            string text = Squash(code + " " + Name);
            return Models.OrderByDescending(m => m.Id.Length).FirstOrDefault(m => text.Contains(Squash(m.Id)))
                ?? (Kind == Shure && text.Contains("PSM1000") ? ShureModels.First(m => m.Id == "P10T") : null);

            static string Squash(string s) => s.ToUpperInvariant().Replace(" ", "").Replace("-", "").Replace("_", "");
        }
    }

    public string? ModelId { get => Model?.Id; set { if (ModelKey is { } key) Put(key, value); } }

    /// <summary>The port on this computer that a DiGiCo console sends to: its Send port for Relay.</summary>
    public int DigicoReplyPort { get => Json.Int("digicoReceivePort") is > 0 and { } port ? port : 8000; set => Json["digicoReceivePort"] = value; }

    /// <summary>In-ear transmitters, rather than microphone receivers.</summary>
    public bool IsIem => Kind == Shure ? Model?.Id is "P10T" or "PSM900" or "ADTD" or "ADTQ" : Kind == Sennheiser && (Model?.Id.Contains("IEM") ?? false);

    /// <summary>How often a Sennheiser receiver is asked for readings, in seconds.</summary>
    public double PollSeconds { get => Math.Clamp(Json.Num("sennheiserPollInterval") ?? 2, 0.5, 10); set => Json["sennheiserPollInterval"] = value; }

    // Shure

    /// <summary>The models whose channel count depends on what was licensed.</summary>
    public bool HasLicensedChannels => Kind == Shure && Model?.Id is "ANX4" or "ADTD" or "ADTQ";
    public int? ChannelCountOverride
    {
        get => Json.Int("shureChannelCountOverride");
        set { if (value is { } n) Json["shureChannelCountOverride"] = n; else Json.Remove("shureChannelCountOverride"); }
    }

    public int Channels => Kind == Shure
        ? Math.Clamp(ChannelCountOverride is > 0 and { } set ? set : Json.Int("shureDetectedChannelCount") is > 0 and { } found ? found : Model?.Channels ?? 2, 1, 64)
        : Math.Max(1, Model?.Channels ?? 1);

    /// <summary>A name typed for an in-ear channel, which its transmitter can't report.</summary>
    public string? IemName(int channel) => channel switch { 1 => Clean(Json.Str("psmChannel1Name")), 2 => Clean(Json.Str("psmChannel2Name")), _ => null };
    public void SetIemName(int channel, string name) => Put($"psmChannel{channel}Name", name.Trim());

    /// <summary>The name last heard from the receiver itself.</summary>
    public string? HeardName(int channel) => Clean(Json.Obj("shureChannelNames")?.Str(channel.ToString()));

    /// <summary>False when it was already saved.</summary>
    public bool Hear(int channel, string name)
    {
        if (name.Trim() is not { Length: > 0 } heard || HeardName(channel) == heard) return false;
        if (Json.Obj("shureChannelNames") is not { } names) Json["shureChannelNames"] = names = [];
        names[channel.ToString()] = heard;
        return true;
    }

    public string? ChannelName(int channel) => (Model?.Id is "P10T" or "PSM900" ? IemName(channel)?.Replace('_', ' ') : null) ?? HeardName(channel);

    /// <summary>"Pastor — Rack A — CH 1"</summary>
    public string ChannelLabel(int channel) => (ChannelName(channel) is { } name ? $"{name} — " : "") + $"{Name} — CH {channel}";

    private static string? Clean(string? text) => string.IsNullOrWhiteSpace(text) ? null : text.Trim();

    /// <summary>Whether two copies of a device lead to the same connection.</summary>
    public (string Kind, Endpoint Endpoint, string? Model, int Channels) Route => (Kind, Endpoint, Model?.Id, Channels);

    public static int UsualPort(string kind, string? model) => kind switch
    {
        Shure => 2202, Klang => 9110, Vista => 8000,
        Sennheiser => SennheiserModels.All.FirstOrDefault(m => m.Id == model)?.Port ?? 45,
        _ => ConsoleModels.FirstOrDefault(m => m.Id == model)?.Port ?? 8000,
    };

    public static DeviceProfile Create(string kind, string name = "", string host = "", string? model = null)
    {
        var device = new DeviceProfile(new()
        {
            ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["kind"] = kind, ["isEnabled"] = true, ["host"] = host, ["port"] = UsualPort(kind, model),
        });
        device.ModelId = model;
        return device;
    }
}

public static class SennheiserModels
{
    private const int Ssc = 45, Digital6000 = 6970, Mcp = 53212;

    public static readonly IReadOnlyList<DeviceModel> All =
    [
        new("EW-DX EM 2", "EW-DX EM 2 (2-channel)", 2, Ssc, IsPreview: true), new("EW-DX EM 2 Dante", "EW-DX EM 2 Dante (2-channel)", 2, Ssc, IsPreview: true),
        new("EW-DX EM 4 Dante", "EW-DX EM 4 Dante (4-channel)", 4, Ssc, IsPreview: true), new("EM 6000", "Digital 6000 EM 6000 (2-channel)", 2, Digital6000, IsPreview: true),
        new(Spectera, "Spectera Base Station", 0, 443, IsPreview: true),
        new("EW G4 300", "Evolution Wireless G4 300 Series", 1, Mcp, IsPreview: true), new("EW G4 500", "Evolution Wireless G4 500 Series", 1, Mcp, IsPreview: true),
        new("EW G3", "Evolution Wireless G3", 1, Mcp, IsPreview: true), new("EW IEM G4", "EW IEM G4 (stereo IEM)", 1, Mcp, IsPreview: true),
        new("SR IEM G4", "SR IEM G4 (stereo transmitter)", 1, Mcp, IsPreview: true),
        // Relay can't read these over the network, but a dashboard from a Mac may have them saved.
        new("EW G4 100", "Evolution Wireless G4 100 Series", 1, Mcp, false), new("2000 IEM", "2000 IEM Series (SR/EK 2000)", 1, Mcp, false),
        new("EK 300 IEM G3", "EK 300 IEM G3", 1, Mcp, false), new("XSW IEM", "XS Wireless IEM (XSW IEM)", 1, Mcp, false),
    ];

    public const string Spectera = "Spectera Base Station";
}

/// <summary>A channel a tile shows: which receiver, and which of its channels.</summary>
public readonly record struct ChannelRef(string DeviceId, int Channel)
{
    public static ChannelRef? From(JsonObject? json) => json?.Str("deviceID") is { } id ? new(id, json.Int("channelIndex") ?? 1) : null;
    public JsonObject ToJson() => new() { ["deviceID"] = DeviceId, ["channelIndex"] = Channel };
}
