using System.Globalization;
using System.Text;
using System.Text.Json.Nodes;
using Relay.Core.Gear;

namespace Relay.Core.Automation;

/// <summary>What the Shure Wireless and Sennheiser Wireless destinations send, in the forms Relay for Mac uses.</summary>
public static class WirelessSend
{
    public const string Shure = "action.shureSend", Sennheiser = "action.sennheiserSend";

    /// <summary>What the sources linked to a node say now. The runtime puts it in the settings it hands over.</summary>
    public const string Linked = "linkedNames";
    public const int LongestName = 8;
    private static readonly TimeSpan limit = TimeSpan.FromSeconds(2);

    public static readonly (string Value, string Name)[] ShureKinds = [("setChannelName", "Set Channel Name"), ("rawCommand", "Raw Command")];
    public static readonly (string Value, string Name)[] SennheiserKinds =
        [("setChannelName", "Set Channel Name"), ("setMute", "Mute/Unmute"), ("setGain", "Set Gain"), ("setRfMute", "RF On/Off"), ("advanced", "Advanced (Raw)")];

    private static JsonObject Create() => new()
    {
        ["id"] = Json.NewId(), ["commandKind"] = "setChannelName", ["channelIndex"] = 1, ["additionalChannelIndices"] = new JsonArray(), ["channelAssignments"] = new JsonObject(), ["channelName"] = "",
        ["channelNameSource"] = "manual", ["nameFormat"] = "first", ["nameCasing"] = "upper",
    };

    public static JsonObject CreateShure()
    {
        var made = Create();
        made["rawCommand"] = "";
        return made;
    }

    public static JsonObject CreateSennheiser()
    {
        var made = Create();
        (made["muteEnabled"], made["gainDb"], made["rfMuteEnabled"], made["scheme"], made["method"], made["path"], made["jsonBody"]) = (false, 0.0, false, "http", "POST", "/", "");
        return made;
    }

    /// <summary>EW-DX receivers take names, mutes and gains. The others only take requests typed in full.</summary>
    public static bool HasCommands(DeviceProfile? device) => device?.Model?.Id.StartsWith("EW-DX EM", StringComparison.Ordinal) == true;

    public static string Kind(string key, JsonObject s) => s.Str("commandKind") ?? (key == Shure ? "setChannelName"
        : (s.Str("path") ?? "/") != "/" || (s.Str("jsonBody") ?? "") != "" || (s.Str("scheme") ?? "http") != "http" || (s.Str("method") ?? "POST") != "POST" ? "advanced" : "setChannelName");

    public static double Gain(double db) => Math.Round(Math.Clamp(db, -3, 42) / 3, MidpointRounding.AwayFromZero) * 3;

    /// <summary>A person's name as it goes to a receiver.</summary>
    public static string PersonName(string label, JsonObject s) => NameShortener.Shorten(new Member(label, null).Shown(s.Str("nameFormat"), s.Str("nameCasing") == "upper" ? "upper" : null), LongestName) is var name && name.Length <= LongestName
        ? name : name[..LongestName];

    /// <summary>
    /// The names a node sends now. Linked ones go to the channels picked for them, or else fill the channels from
    /// each starting one on.
    /// </summary>
    public static IReadOnlyList<(int Channel, string Name)> Names(JsonObject s, int channels)
    {
        var linked = (s.Arr(Linked) ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? text) ? text.Trim() : "").Where(t => t.Length > 0).ToList();
        int channel = Math.Clamp(s.Int("channelIndex") ?? 1, 1, channels);
        if (linked.Count == 0)
            return s.Str("channelName")?.Trim() is { Length: > 0 } typed ? [(channel, Fit(s.Str("channelNameSource") == "people" ? PersonName(typed, s) : typed))] : [];
        var picked = linked.Select(name => (Channel: s.Obj("channelAssignments")?.Int(name) ?? 0, Name: Fit(name))).Where(n => n.Channel >= 1 && n.Channel <= channels).ToList();
        if (picked.Count > 0) return picked;
        var starts = (s.Arr("additionalChannelIndices") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out int n) ? n : 0).Append(channel).Where(n => n >= 1 && n <= channels).Distinct().Order().ToList();
        return [.. Enumerable.Range(starts[0], channels - starts[0] + 1).Zip(linked, (n, name) => (n, Fit(name)))];
    }

    private static string Fit(string name) => name.Length <= LongestName ? name : name[..LongestName];

    /// <param name="settings">With the linked names in it, and its texts filled in.</param>
    public static (string? Problem, string Text) Plan(string key, JsonObject settings, DeviceProfile? device)
    {
        string brand = key == Shure ? "Shure" : "Sennheiser";
        if (settings.Str("deviceId") is null) return ($"Select a {brand} device.", "");
        if (device?.Kind != (key == Shure ? DeviceProfile.Shure : DeviceProfile.Sennheiser)) return ($"The selected {brand} device no longer exists.", "");
        if (device.Model is null or { OnNetwork: false }) return ($"{device.Name} doesn’t accept control commands.", "");
        if (!device.IsEnabled) return ($"{device.Name} is turned off in Settings › External Devices.", "");
        string kind = Kind(key, settings);
        if (key == Sennheiser && kind != "advanced" && (kind == "setRfMute" || !HasCommands(device))) return ($"{device.Name} doesn’t support this command.", "");
        int channel = Math.Clamp(settings.Int("channelIndex") ?? 1, 1, device.Channels);
        switch (kind)
        {
            case "setChannelName":
                var names = Names(settings, device.Channels);
                return (names.Count == 0 ? "There’s no channel name to send." : null, string.Join("\n", names.Select(n => $"Channel {n.Channel} name “{n.Name}”").Append($"on {device.Name}")));
            case "setMute": return (null, $"{(settings.Bool("muteEnabled") == true ? "Mute" : "Unmute")} channel {channel} on {device.Name}");
            case "setGain": return (null, $"Channel {channel} gain {Gain(settings.Num("gainDb") ?? 0).ToString(CultureInfo.CurrentCulture)} dB on {device.Name}");
            case "advanced": return (null, $"{settings.Str("method") ?? "POST"} {settings.Str("path")} to {device.Name}");
            default:
                string raw = settings.Str("rawCommand")?.Trim() ?? "";
                return (raw.Length == 0 ? "Enter a command to send." : null, $"{raw} to {device.Name}");
        }
    }

    /// <summary>Sends what <see cref="Plan"/> found nothing wrong with. The answer is what to say it did.</summary>
    /// <param name="http">Sends a request typed in full. It answers whether that worked, and with what.</param>
    public static async Task<string> Send(string key, JsonObject settings, DeviceProfile device, GearNetwork network, Func<HttpSend, Task<(bool Ok, string Text)>> http, CancellationToken stop)
    {
        string kind = Kind(key, settings);
        var names = kind == "setChannelName" ? Names(settings, device.Channels) : [];
        if (key == Shure)
        {
            await SendShure(device, names.Count > 0 ? [.. names.Select(n => $"SET {n.Channel} CHAN_NAME {{{n.Name.Replace('}', ')')}}}")] : [settings.Str("rawCommand")!.Trim()], network, stop);
            return names.Count > 0 ? $"Sent {names.Count} channel {(names.Count == 1 ? "name" : "names")} to {device.Name}" : $"Sent to {device.Name}";
        }
        if (kind == "advanced")
        {
            string path = settings.Str("path")?.Trim() ?? "", scheme = settings.Str("scheme") == "https" ? "https" : "http";
            if (new Endpoint(device.Endpoint.Host, device.Endpoint.Port).Url(path.StartsWith('/') ? path : "/" + path) is not { } url) throw new GearException($"{device.Endpoint} isn’t an address Relay can use.");
            string body = settings.Str("jsonBody")?.Trim() ?? "";
            var (ok, text) = await http(new(new UriBuilder(url) { Scheme = scheme, Port = url.Port }.Uri, settings.Str("method") ?? "POST", body.Length > 0 ? [("Content-Type", "application/json")] : [], body, 4));
            return ok ? $"Sent to {device.Name}" : throw new GearException(text);
        }
        int channel = Math.Clamp(settings.Int("channelIndex") ?? 1, 1, device.Channels);
        var message = new JsonObject();
        foreach (var (n, name) in names) message[$"rx{n}"] = new JsonObject { ["name"] = name };
        if (kind == "setMute") message[$"rx{channel}"] = new JsonObject { ["mute"] = settings.Bool("muteEnabled") == true };
        if (kind == "setGain") message[$"rx{channel}"] = new JsonObject { ["gain"] = (int)Gain(settings.Num("gainDb") ?? 0) };
        using var to = await Within(network.OpenUdp(device.Endpoint, 0, stop));
        await to.Send(Encoding.UTF8.GetBytes(message.ToJsonString()), stop);
        return names.Count > 0 ? $"Sent channel names to {device.Name}" : $"Sent to {device.Name}";
    }

    private static async Task SendShure(DeviceProfile device, IReadOnlyList<string> commands, GearNetwork network, CancellationToken stop)
    {
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(limit * 2);
        try
        {
            await using var to = await network.OpenTcp(device.Endpoint, limited.Token);
            foreach (string command in commands) await to.WriteAsync(Encoding.UTF8.GetBytes((command.StartsWith('<') ? command : $"< {command} >") + "\r\n"), limited.Token);
            await to.FlushAsync(limited.Token);
        }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new GearException("The request timed out."); }
        catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException) { throw new GearException(GearNetwork.Reason(e)); }
    }

    private static async Task<IGearDatagrams> Within(Task<IGearDatagrams> open)
    {
        try { return await open; }
        catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException) { throw new GearException(GearNetwork.Reason(e)); }
    }
}
