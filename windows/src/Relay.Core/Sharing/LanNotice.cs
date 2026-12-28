using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>A short message for people at other computers with Relay open. The Mac's LAN Notification action holds and sends the same.</summary>
/// <param name="Target">Which computers get it, by one of <see cref="Targets"/>.</param>
/// <param name="PeerId">The computer, when it's for one.</param>
public sealed record LanNotice(string Title, string Message, double Seconds = 3, string Target = LanNotice.All, string PeerId = "")
{
    public const string Key = "action.lanNotify", Table = "lanNotifyActionConfigByNodeId";
    public const string All = "allPeers", One = "specificPeer", Browsers = "allHTTPViewers", Everyone = "allPeersAndHTTPViewers";
    public const double Shortest = 0.5, Longest = 30;

    public static readonly (string Value, string Name)[] Targets = [(All, "All Peers"), (One, "Specific Peer"), (Browsers, "All HTTP Viewers"), (Everyone, "Peers + HTTP Viewers")];

    public static JsonObject Create() => new()
    {
        ["id"] = Json.NewId(), ["title"] = "Automation", ["message"] = "", ["durationSeconds"] = 3.0, ["targetMode"] = All, ["peerDeviceId"] = "",
    };

    /// <param name="fill">Puts values in place of the variables in a text.</param>
    public static LanNotice From(JsonObject settings, Func<string, string>? fill = null)
    {
        fill ??= text => text;
        return new(fill(settings.Str("title") ?? "Automation"), fill(settings.Str("message") ?? ""), Clamped(settings.Num("durationSeconds")),
            settings.Str("targetMode") is { } target && Targets.Any(t => t.Value == target) ? target : All, settings.Str("peerDeviceId")?.Trim() ?? "");
    }

    public static double Clamped(double? seconds) => seconds is { } s && double.IsFinite(s) ? Math.Clamp(s, Shortest, Longest) : 3;

    public string Describe() => $"{Title}: {Message} (to {Targets.First(t => t.Value == Target).Name})";

    public JsonObject ToJson(string deviceId, string deviceName) => new()
    {
        ["title"] = Title, ["message"] = Message, ["durationSeconds"] = Seconds, ["sourceDeviceId"] = deviceId, ["sourceDeviceName"] = deviceName,
    };
}
