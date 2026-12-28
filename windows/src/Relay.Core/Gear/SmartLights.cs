using System.Collections.Concurrent;
using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>A light's color, each part from 0 to 1.</summary>
public sealed record LightColor(double Red, double Green, double Blue)
{
    private static int Byte(double part) => (int)Math.Round(Math.Clamp(part, 0, 1) * 255, MidpointRounding.AwayFromZero);

    /// <summary>As one number, red first.</summary>
    public int Rgb => Byte(Red) << 16 | Byte(Green) << 8 | Byte(Blue);
    public string Hex => $"#{Rgb:X6}";

    public static LightColor From(int rgb) => new((rgb >> 16 & 255) / 255.0, (rgb >> 8 & 255) / 255.0, (rgb & 255) / 255.0);

    /// <summary>Reads "#RRGGBB", with or without the "#".</summary>
    public static LightColor? Parse(string typed)
    {
        string hex = typed.Trim();
        if (hex.StartsWith('#')) hex = hex[1..];
        return hex.Length == 6 && int.TryParse(hex, NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out int rgb) ? From(rgb) : null;
    }

    public JsonObject ToJson() => new() { ["red"] = Red, ["green"] = Green, ["blue"] = Blue };
    public static LightColor? From(JsonObject? json) => json?.Num("red") is { } r && json.Num("green") is { } g && json.Num("blue") is { } b ? new(r, g, b) : null;
}

public sealed record LightScene(string Id, string Name);

/// <summary>How a light is now, as far as it says.</summary>
public sealed record LightState(bool? IsOn = null, double? Brightness = null, LightColor? Color = null, int? Kelvin = null, string? Scene = null, bool? IsReachable = null)
{
    public JsonObject ToJson()
    {
        var json = new JsonObject();
        if (IsOn is { } on) json["isOn"] = on;
        if (Brightness is { } level) json["brightnessPercent"] = level;
        if (Color is { } color) json["color"] = color.ToJson();
        if (Kelvin is { } kelvin) json["colorTemperatureKelvin"] = kelvin;
        if (Scene is { } scene) json["activeSceneID"] = scene;
        if (IsReachable is { } reachable) json["isReachable"] = reachable;
        return json;
    }

    public static LightState From(JsonObject json) =>
        new(json.Bool("isOn"), json.Num("brightnessPercent"), LightColor.From(json.Obj("color")), json.Int("colorTemperatureKelvin"), json.Str("activeSceneID"), json.Bool("isReachable"));
}

/// <summary>A light, plug or group, and what it can do.</summary>
public sealed record LightDevice(string Id, string Name, string? Model, IReadOnlyList<string> Can, bool? IsOnline, bool IsGroup, IReadOnlyList<LightScene> Scenes, LightState? State)
{
    public const string Power = "power", Level = "brightness", Colors = "color", Warmth = "colorTemperature", Scened = "scene", Reads = "stateRead", Toggles = "toggle";
    public static readonly string[] Everything = [Power, Level, Colors, Warmth, Scened, Reads, Toggles];

    public JsonObject ToJson(string provider)
    {
        var json = new JsonObject
        {
            ["id"] = Id, ["providerType"] = provider, ["name"] = Name, ["capabilities"] = new JsonArray([.. Can.Select(c => (JsonNode)c)]), ["isGroup"] = IsGroup,
            ["scenes"] = new JsonArray([.. Scenes.Select(s => (JsonNode)new JsonObject { ["id"] = s.Id, ["name"] = s.Name })]),
        };
        if (Model is not null) json["model"] = Model;
        if (IsOnline is { } online) json["isOnline"] = online;
        if (State is not null) json["currentState"] = State.ToJson();
        return json;
    }

    public static LightDevice From(JsonObject json) => new(json.Str("id") ?? "", json.Str("name") ?? "", json.Str("model"),
        [.. (json.Arr("capabilities") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : "")], json.Bool("isOnline"), json.Bool("isGroup") ?? false,
        [.. (json.Arr("scenes") ?? []).OfType<JsonObject>().Select(s => new LightScene(s.Str("id") ?? "", s.Str("name") ?? ""))], json.Obj("currentState") is { } state ? LightState.From(state) : null);
}

/// <summary>A saved Hue bridge or Govee account, with the lights it had when last asked.</summary>
public sealed class LightProfile(JsonObject json) : JsonModel(json)
{
    public const string Kind = "smartLights", Hue = "philipsHue", Govee = "govee";
    public static readonly (string Value, string Name)[] Providers = [(Hue, "Philips Hue"), (Govee, "Govee")];

    public string Name { get => Json.Str("name") ?? ""; set => Json["name"] = value; }
    public string Provider { get => Json.Str("providerType") ?? Hue; set => Json["providerType"] = value; }
    public string ProviderName => Providers.FirstOrDefault(p => p.Value == Provider).Name ?? "Generic / Future";
    public bool IsEnabled { get => Json.Bool("isEnabled") ?? true; set => Json["isEnabled"] = value; }
    public string Host { get => (Json.Str("host") ?? "").Trim(); set => Json["host"] = value; }

    /// <summary>The bridge this belongs to. Another one at the same address is refused.</summary>
    public string? Bridge { get => HueWeb.BridgeId(Json.Str("bridgeIdentifier")); set { if (value is null) Json.Remove("bridgeIdentifier"); else Json["bridgeIdentifier"] = value.ToUpperInvariant(); } }

    /// <summary>What the last test said.</summary>
    public string? Message { get => Json.Str("lastValidationMessage"); set => Json["lastValidationMessage"] = value; }
    public bool WasTested => Json.Num("lastValidatedAt") is not null;

    public IReadOnlyList<LightDevice> Lights
    {
        get => [.. (Json.Arr("lastDiscoveredDevices") ?? []).OfType<JsonObject>().Select(LightDevice.From)];
        set => Json["lastDiscoveredDevices"] = new JsonArray([.. value.Select(d => (JsonNode)d.ToJson(Provider))]);
    }

    /// <summary>Every scene of its lights once, by name.</summary>
    public IReadOnlyList<(LightScene Scene, string Light)> Scenes =>
        [.. Lights.SelectMany(l => l.Scenes.Select(s => (Scene: s, Light: l.Id))).DistinctBy(s => s.Scene.Id).OrderBy(s => s.Scene.Name, StringComparer.CurrentCultureIgnoreCase)];

    public string ShownName => Name.Trim() is { Length: > 0 } name ? name : Json.Str("bridgeName") is { Length: > 0 } bridge ? bridge : Host.Length > 0 ? Host : ProviderName;

    public void Tested(string message, DateTimeOffset now) => (Json["lastValidatedAt"], Message) = (Automation.GraphValues.SwiftDate(now.UtcDateTime), message);

    /// <summary>What its key is saved under. A Hue key and a Govee key are kept apart, as someone may switch back.</summary>
    public string SecretId => SecretOf(Id, Provider);
    public static string SecretOf(string id, string provider) => $"{id}.{(provider == Govee ? "goveeAPIKey" : "hueApplicationKey")}";

    public static LightProfile Create(string name = "New Smart Light", string provider = Hue, string host = "") => new(new()
    {
        ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["providerType"] = provider, ["isEnabled"] = true, ["host"] = host, ["lastDiscoveredDevices"] = new JsonArray(),
    });
}

/// <summary>What a Smart Light Control node does.</summary>
public sealed record LightAction(string? ProfileId, IReadOnlyList<string> Lights, string Kind, double? Brightness, LightColor? Color, int? Kelvin, string? Scene, int Flashes, string SceneName)
{
    public const string Key = "action.smartLightControl", Table = "smartLightActionConfigByNodeId";

    public static readonly (string Value, string Name)[] Kinds =
    [
        ("turnOn", "Turn On"), ("turnOff", "Turn Off"), ("toggle", "Toggle"), ("flash", "Flash"), ("setBrightness", "Set Brightness"), ("setColor", "Set Color"),
        ("setColorTemperature", "Set Color Temperature"), ("activateScene", "Activate Scene"), ("queryState", "Read Current State"),
    ];
    public string KindName => Kinds.First(k => k.Value == Kind).Name;

    public static JsonObject Create() => new()
    {
        ["id"] = Json.NewId(), ["providerType"] = LightProfile.Hue, ["deviceID"] = "", ["deviceIDs"] = new JsonArray(), ["action"] = new JsonObject { ["kind"] = "turnOn" },
        ["brightnessInputOverridesConfig"] = true, ["colorInputOverridesConfig"] = true, ["powerInputOverridesConfig"] = true, ["sceneName"] = "", ["showOutputPorts"] = false,
    };

    /// <summary>The chosen lights. Older boards have just one, in a field of its own.</summary>
    public static IReadOnlyList<string> LightsOf(JsonObject s) =>
        s.Arr("deviceIDs") is { Count: > 0 } several ? [.. several.OfType<JsonValue>().Select(v => v.TryGetValue(out string? id) ? id : null).OfType<string>()] : s.Str("deviceID") is { Length: > 0 } one ? [one] : [];

    public static LightAction From(JsonObject s)
    {
        var a = s.Obj("action") ?? [];
        return new(s.Str("profileID"), LightsOf(s), a.Str("kind") is { } kind && Kinds.Any(k => k.Value == kind) ? kind : "turnOn", a.Num("brightnessPercent"), LightColor.From(a.Obj("color")),
            a.Int("colorTemperatureKelvin"), a.Str("sceneID"), Math.Clamp(a.Int("flashCount") ?? 3, 1, 10), s.Str("sceneName") ?? "");
    }

    /// <summary>The settings with what's linked to the node put over them, where it lets that happen.</summary>
    public static JsonObject WithInput(JsonObject settings, string? linked)
    {
        if (linked?.Trim() is not { Length: > 0 } text) return settings;
        string kind = From(settings).Kind;
        (string Field, JsonNode? Value) change = kind switch
        {
            "setBrightness" when settings.Bool("brightnessInputOverridesConfig") != false && double.TryParse(text, CultureInfo.InvariantCulture, out double level) => ("brightnessPercent", level),
            "setColor" when settings.Bool("colorInputOverridesConfig") != false && LightColor.Parse(text) is { } color => ("color", color.ToJson()),
            "toggle" or "turnOn" or "turnOff" when settings.Bool("powerInputOverridesConfig") != false =>
                ("kind", text.ToLowerInvariant() switch { "true" or "on" or "1" => "turnOn", "false" or "off" or "0" => "turnOff", _ => kind }),
            _ => ("", null),
        };
        if (change.Value is null) return settings;
        settings = (JsonObject)settings.DeepClone();
        if (settings.Obj("action") is not { } action) settings["action"] = action = [];
        action[change.Field] = change.Value;
        return settings;
    }

    public string? Problem => ProfileId is null ? "Select a Smart Light profile before running this node." : Lights.Count == 0 ? "Select a Smart Light device before running this node." : null;

    /// <summary>What it does, for Sandbox Mode.</summary>
    public string Text => $"{KindName}{(Kind == "setBrightness" && Brightness is { } level ? $" to {Math.Round(level, MidpointRounding.AwayFromZero)}%" : "")}{(Kind == "activateScene" && SceneName.Length > 0 ? $" {SceneName}" : "")} ({Lights.Count} {(Lights.Count == 1 ? "light" : "lights")})";

    public string Done(string profile) => $"{profile} {Kind switch
    {
        "turnOn" => "turned on", "turnOff" => "turned off", "toggle" => "toggled", "flash" => "flashed", "setBrightness" => "brightness updated", "setColor" => "color updated",
        "setColorTemperature" => "color temperature updated", "activateScene" => "scene activated", _ => "state refreshed",
    }}{(Lights.Count > 1 ? $" ({Lights.Count} devices)" : "")}.";
}

/// <summary>Controls Hue lights through their bridge, and Govee ones through Govee's cloud. The keys are the person's own.</summary>
public sealed class SmartLights(Connections connections, GearNetwork network)
{
    /// <summary>One maker's way of doing things.</summary>
    internal interface IProvider
    {
        Task<IReadOnlyList<LightDevice>> List(CancellationToken stop);
        Task<LightState> Read(string light, CancellationToken stop);
        Task<LightState> Power(string light, bool on, CancellationToken stop);
        Task<LightState> Level(string light, double percent, CancellationToken stop);
        Task<LightState> Paint(string light, LightColor color, CancellationToken stop);
        Task<LightState> Warm(string light, int kelvin, CancellationToken stop);
        Task<LightState> Play(string light, string scene, CancellationToken stop);
    }

    private readonly LightPace pace = new(network);
    private readonly ConcurrentDictionary<string, (DateTimeOffset At, HueBridge.Catalog Catalog)> catalogs = new(StringComparer.OrdinalIgnoreCase);
    /// <summary>Whether Relay last saw or set each light on, for Toggle when a light doesn't say.</summary>
    private readonly ConcurrentDictionary<(string, string), bool> lastPower = [];
    private readonly LatestOnly latest = new();

    public LightProfile? Profile(string? id) => connections.Lights.FirstOrDefault(p => Json.SameId(p.Id, id));

    private HueBridge Bridge(LightProfile profile, string key) => new(profile, key, network, pace, catalogs, id =>
    {
        // Learned from the bridge's own certificate the first time, and insisted on from then on.
        profile.Bridge = id;
        if (Profile(profile.Id) is not { Bridge: null } saved || saved.Host != profile.Host) return;
        saved.Bridge = id;
        connections.Put(LightProfile.Kind, saved);
    });

    private IProvider Provider(LightProfile profile, string? key = null)
    {
        key ??= connections.Secret(profile.SecretId);
        if (profile.Provider is not (LightProfile.Hue or LightProfile.Govee)) throw new GearException("The Generic smart-light provider is a placeholder in this build.");
        if (key.Trim().Length == 0)
            throw new GearException($"{(profile.Provider == LightProfile.Govee ? "Govee API key" : "Hue bridge application key")} is missing. Open Smart Lights settings and update the saved credentials.");
        return profile.Provider == LightProfile.Govee ? new GoveeCloud(key.Trim(), network, pace) : Bridge(profile, key.Trim());
    }

    /// <param name="key">One that was typed but not saved yet.</param>
    public Task<IReadOnlyList<LightDevice>> List(LightProfile profile, string? key = null, CancellationToken stop = default) => Provider(profile, key).List(stop);

    /// <summary>
    /// Asks the bridge for a key, which it gives for half a minute after its link button is pressed. Pressing it proves
    /// this is the bridge to use, so whichever one answers is taken, a replaced one too.
    /// </summary>
    public async Task<(string Key, string? Bridge)> Pair(LightProfile profile, CancellationToken stop = default)
    {
        var asking = new LightProfile((JsonObject)profile.Json.DeepClone()) { Bridge = null };
        string? seen = null;
        string key = await new HueBridge(asking, "", network, pace, catalogs, id => seen = id).Pair(stop);
        return (key, seen);
    }

    /// <summary>Does it on every chosen light at once. The answer is what went wrong, or null.</summary>
    public async Task<string?> Run(LightAction action, CancellationToken stop)
    {
        if (action.Problem is { } problem) return problem;
        if (Profile(action.ProfileId) is not { } profile) return "The selected smart light profile could not be found.";
        IProvider provider;
        try { provider = Provider(profile); }
        catch (GearException e) { return e.Message; }
        var failures = await Task.WhenAll(action.Lights.Select(async light =>
        {
            try
            {
                await One(provider, profile, light, action, stop);
                return null;
            }
            catch (GearException e) { return e.Message; }
        }));
        return failures.OfType<string>().ToList() is { Count: > 0 } wrong ? string.Join("\n", wrong) : null;
    }

    private async Task One(IProvider provider, LightProfile profile, string light, LightAction action, CancellationToken stop)
    {
        var memory = (profile.Id.ToUpperInvariant(), light);
        async Task Power(bool on) => lastPower[memory] = (await provider.Power(light, on, stop)).IsOn ?? on;
        Task Newest(string what, Func<Task> send) => latest.Send((profile.Id.ToUpperInvariant(), light, what), send);
        static GearException Missing(string text) => new(text);
        switch (action.Kind)
        {
            case "turnOn": await Power(true); break;
            case "turnOff": await Power(false); break;
            case "toggle":
                // A group doesn't say how it is. With nothing to go by the light goes on, as a dark stage is the worse surprise.
                bool? now = null;
                try { now = (await provider.Read(light, stop)).IsOn; }
                catch (GearException) { }
                await Power(!(now ?? lastPower.GetValueOrDefault(memory)));
                break;
            case "setBrightness":
                double level = action.Brightness ?? throw Missing("Enter a brightness value before running this node.");
                await Newest("level", () => provider.Level(light, level, stop));
                break;
            case "setColor":
                var color = action.Color ?? throw Missing("Choose a color before running this node.");
                await Newest("color", () => provider.Paint(light, color, stop));
                break;
            case "setColorTemperature":
                int kelvin = action.Kelvin ?? throw Missing("Enter a color temperature before running this node.");
                await Newest("color", () => provider.Warm(light, kelvin, stop));
                break;
            case "activateScene":
                if (action.Scene is not { Length: > 0 } scene) throw Missing("Choose a scene before running this node.");
                // A name that was typed stands for the scene that has it.
                if (!long.TryParse(scene, out _)) scene = profile.Scenes.FirstOrDefault(s => s.Scene.Name.Equals(scene, StringComparison.OrdinalIgnoreCase)).Scene?.Id ?? scene;
                await provider.Play(light, scene, stop);
                break;
            case "flash":
                var half = TimeSpan.FromMilliseconds(500);
                await Power(true);
                for (int i = 0; i < action.Flashes; i++)
                {
                    await network.Wait(half, stop);
                    if (stop.IsCancellationRequested) return;
                    await Power(false);
                    await network.Wait(half, default);
                    // Always ends with the light on, stopped or not.
                    await provider.Power(light, true, default);
                    lastPower[memory] = true;
                }
                break;
            default:
                if ((await provider.Read(light, stop)).IsOn is { } on) lastPower[memory] = on;
                break;
        }
    }
}

/// <summary>Keeps commands to one bridge or lamp apart, as both turn away what comes too fast.</summary>
internal sealed class LightPace(GearNetwork network)
{
    private readonly Dictionary<string, DateTimeOffset> next = [];

    public Task Turn(string key, TimeSpan apart, CancellationToken stop)
    {
        TimeSpan wait;
        lock (next)
        {
            var now = network.Now();
            var turn = next.GetValueOrDefault(key) is var at && at > now ? at : now;
            next[key] = turn + apart;
            wait = turn - now;
        }
        return wait > TimeSpan.Zero ? network.Wait(wait, stop) : Task.CompletedTask;
    }

    /// <summary>Tries once more when the connection was dropped. Every command sets something outright, so twice does no harm.</summary>
    public async Task<T> Twice<T>(Func<Task<T>> send, Func<T, bool> isBusy, CancellationToken stop)
    {
        try
        {
            var first = await send();
            if (!isBusy(first)) return first;
        }
        catch (GearException e) when (!e.TimedOut && !e.Answered) { }
        await network.Wait(TimeSpan.FromMilliseconds(400), stop);
        return await send();
    }
}

/// <summary>
/// For levels, which can change many times a second: one is on its way at a time, and of those that wait only
/// the newest is sent. The others share its result.
/// </summary>
internal sealed class LatestOnly
{
    private sealed class Waiting(Func<Task> send)
    {
        public Func<Task> Send { get; set; } = send;
        public TaskCompletionSource Done { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);
    }

    private readonly Dictionary<object, Waiting?> busy = [];

    public async Task Send(object key, Func<Task> send)
    {
        Waiting? turn = null;
        lock (busy)
        {
            if (busy.TryGetValue(key, out var waiting))
            {
                if (waiting is null) busy[key] = waiting = new(send);
                else waiting.Send = send;
                turn = waiting;
            }
            else busy[key] = null;
        }
        if (turn is not null)
        {
            await turn.Done.Task;
            return;
        }
        try { await send(); }
        finally { _ = Rest(key); }
    }

    private async Task Rest(object key)
    {
        while (true)
        {
            Waiting? next;
            lock (busy)
            {
                next = busy[key];
                if (next is null)
                {
                    busy.Remove(key);
                    return;
                }
                busy[key] = null;
            }
            try
            {
                await next.Send();
                next.Done.SetResult();
            }
            catch (Exception e) { next.Done.SetException(e); }
        }
    }
}

/// <summary>A Hue bridge's own API, version 2, over the local network.</summary>
internal sealed class HueBridge(LightProfile profile, string key, GearNetwork network, LightPace pace, ConcurrentDictionary<string, (DateTimeOffset At, HueBridge.Catalog Catalog)> catalogs, Action<string> learned) : SmartLights.IProvider
{
    /// <summary>What a bridge has. A scene belongs to a room or zone: a room lists its devices, and a zone its lights.</summary>
    internal sealed record Catalog(IReadOnlyList<JsonObject> Devices, IReadOnlyDictionary<string, JsonObject> Lights, IReadOnlyList<JsonObject> Scenes, IReadOnlyList<JsonObject> Groups)
    {
        private static IEnumerable<string> LightIds(JsonObject device) =>
            (device.Arr("services") ?? []).OfType<JsonObject>().Where(s => s.Str("rtype") == "light").Select(s => s.Str("rid")).OfType<string>();

        public IEnumerable<LightDevice> All => Devices.Select(d => LightIds(d).FirstOrDefault(Lights.ContainsKey) is { } light ? Light(d, light) : null).OfType<LightDevice>();

        /// <summary>By the light's id, or by its device's, as older dashboards have it.</summary>
        public LightDevice? Find(string id) =>
            Devices.FirstOrDefault(d => LightIds(d).Contains(id)) is { } own && Lights.ContainsKey(id) ? Light(own, id)
            : Devices.FirstOrDefault(d => d.Str("id") == id) is { } device && LightIds(device).FirstOrDefault(Lights.ContainsKey) is { } first ? Light(device, first) : null;

        private LightDevice Light(JsonObject device, string id)
        {
            var light = Lights[id];
            var groups = Groups.Where(g => (g.Arr("children") ?? []).OfType<JsonObject>().Any(c => c.Str("rid") is { } child && (child == id || child == device.Str("id")))).Select(g => g.Str("id")).ToHashSet();
            LightScene[] scenes = [.. Scenes.Where(s => s.Obj("group")?.Str("rid") is { } group && groups.Contains(group)).Select(s => new LightScene(s.Str("id") ?? "", s.Obj("metadata")?.Str("name") ?? ""))
                .DistinctBy(s => s.Id).OrderBy(s => s.Name, StringComparer.CurrentCultureIgnoreCase)];
            List<string> can = [LightDevice.Power, LightDevice.Reads, LightDevice.Toggles];
            if (light.Obj("dimming") is not null) can.Add(LightDevice.Level);
            if (light.Obj("color") is not null) can.Add(LightDevice.Colors);
            if (light.Obj("color_temperature") is not null) can.Add(LightDevice.Warmth);
            if (scenes.Length > 0) can.Add(LightDevice.Scened);
            return new(id, device.Obj("metadata")?.Str("name") ?? "", device.Obj("product_data")?.Str("model_id"), can, true, false, scenes, State(light));
        }
    }

    private static readonly TimeSpan catalogLasts = TimeSpan.FromSeconds(30), apart = TimeSpan.FromMilliseconds(100);

    internal static LightState State(JsonObject light) => new(light.Obj("on")?.Bool("on"), light.Obj("dimming")?.Num("brightness"),
        light.Obj("color")?.Obj("xy") is { } xy && xy.Num("x") is { } x && xy.Num("y") is { } y ? HueColor.From(x, y) : null,
        light.Obj("color_temperature")?.Int("mirek") is { } mirek ? (int)Math.Round(1e6 / Math.Max(1, mirek)) : null, IsReachable: true);

    private async Task<(int Status, byte[] Body)> Ask(HttpMethod method, string path, JsonNode? body, CancellationToken stop)
    {
        string host = profile.Host;
        if (host.Length == 0) throw new GearException("Enter a Hue bridge IP address or host name in Smart Lights settings.");
        var answer = await pace.Twice(async () =>
        {
            if (method != HttpMethod.Get) await pace.Turn($"hue|{host.ToLowerInvariant()}", apart, stop);
            try { return await network.AskHue(method, host, path, key, body?.DeepClone(), profile.Bridge, stop); }
            catch (GearException e) when (e.TimedOut) { throw new GearException("The request timed out before the light responded.", timedOut: true); }
        }, a => a.Status is 429 or 503, stop);
        if (profile.Bridge is null && answer.Bridge is { } bridge) learned(bridge);
        return (answer.Status, answer.Body);
    }

    private async Task<byte[]> Use(HttpMethod method, string path, CancellationToken stop, JsonNode? body = null)
    {
        var (status, answer) = await Ask(method, path, body, stop);
        if (status == 404) catalogs.TryRemove(profile.Id, out _);
        return status switch
        {
            >= 200 and < 300 => answer,
            401 or 403 => throw new GearException("Hue bridge pairing is required. Press the bridge link button and try again.", true),
            404 => throw new GearException("That Hue light or scene no longer exists on the bridge. Refresh devices and choose it again.", true),
            429 => throw new GearException("The provider asked Relay to slow down. Please try again in a moment.", true),
            503 => throw new GearException("The Hue bridge is busy. Try again in a moment.", true),
            _ => throw new GearException($"Hue bridge request failed with status {status}.", true),
        };
    }

    private async Task<IReadOnlyList<JsonObject>> Get(string what, CancellationToken stop)
    {
        byte[] answer = await Use(HttpMethod.Get, $"/clip/v2/resource/{what}", stop);
        try { if ((JsonNode.Parse(answer) as JsonObject)?.Arr("data") is { } data) return [.. data.OfType<JsonObject>()]; }
        catch (JsonException) { }
        throw new GearException("Relay could not read the Hue bridge's reply. The bridge may need a firmware update.", true);
    }

    /// <summary>Rooms and zones only say which scenes go with which light, so the lights do without them.</summary>
    private async Task<IReadOnlyList<JsonObject>> Try(string what, CancellationToken stop)
    {
        try { return await Get(what, stop); }
        catch (GearException) { return []; }
    }

    private async Task<Catalog> Look(bool again, CancellationToken stop)
    {
        if (!again && catalogs.TryGetValue(profile.Id, out var known) && network.Now() - known.At < catalogLasts) return known.Catalog;
        // The first alone, so a bridge that isn't known yet is before the rest go out.
        var devices = await Get("device", stop);
        var all = await Task.WhenAll(Get("light", stop), Get("scene", stop), Try("room", stop), Try("zone", stop));
        var catalog = new Catalog(devices, all[0].Where(l => l.Str("id") is not null).DistinctBy(l => l.Str("id")).ToDictionary(l => l.Str("id")!), all[1], [.. all[2], .. all[3]]);
        catalogs[profile.Id] = (network.Now(), catalog);
        return catalog;
    }

    private async Task<LightDevice> Find(string id, string? need, string word, CancellationToken stop)
    {
        // What was read before may be from before the light was added.
        var light = (await Look(false, stop)).Find(id) ?? (await Look(true, stop)).Find(id) ?? throw new GearException("The saved Hue light could not be found. Refresh devices and choose the light again.", true);
        return need is null || light.Can.Contains(need) ? light : throw new GearException($"{light.Name} does not support {word} in Hue.", true);
    }

    private async Task<LightState> StateOf(string light, CancellationToken stop) =>
        await Get($"light/{light}", stop) is [var found, ..] ? State(found) : throw new GearException("Relay could not read the Hue light state.", true);

    private async Task<LightState> Set(string id, string need, string word, JsonObject change, CancellationToken stop)
    {
        var light = await Find(id, need, word, stop);
        await Use(HttpMethod.Put, $"/clip/v2/resource/light/{light.Id}", stop, change);
        return await StateOf(light.Id, stop);
    }

    public async Task<IReadOnlyList<LightDevice>> List(CancellationToken stop) => [.. (await Look(true, stop)).All];
    public async Task<LightState> Read(string light, CancellationToken stop) => await StateOf((await Find(light, null, "", stop)).Id, stop);
    public Task<LightState> Power(string light, bool on, CancellationToken stop) => Set(light, LightDevice.Power, "power control", new() { ["on"] = new JsonObject { ["on"] = on } }, stop);
    public Task<LightState> Level(string light, double percent, CancellationToken stop) =>
        Set(light, LightDevice.Level, "brightness changes", new() { ["dimming"] = new JsonObject { ["brightness"] = Math.Clamp(percent, 0, 100) } }, stop);
    public Task<LightState> Paint(string light, LightColor color, CancellationToken stop) =>
        Set(light, LightDevice.Colors, "color changes", new() { ["color"] = new JsonObject { ["xy"] = HueColor.Of(color) is var (x, y) ? new JsonObject { ["x"] = x, ["y"] = y } : null } }, stop);
    public Task<LightState> Warm(string light, int kelvin, CancellationToken stop) =>
        Set(light, LightDevice.Warmth, "color temperature changes", new() { ["color_temperature"] = new JsonObject { ["mirek"] = Math.Clamp((int)Math.Round(1e6 / Math.Max(1500, kelvin)), 153, 500) } }, stop);

    public async Task<LightState> Play(string light, string scene, CancellationToken stop)
    {
        var found = await Find(light, LightDevice.Scened, "scene activation", stop);
        if (!found.Scenes.Any(s => s.Id == scene)) throw new GearException("The selected Hue scene is no longer available. Refresh devices and choose a scene again.", true);
        await Use(HttpMethod.Put, $"/clip/v2/resource/scene/{scene}", stop, new JsonObject { ["recall"] = new JsonObject { ["action"] = "active" } });
        return await StateOf(found.Id, stop);
    }

    public async Task<string> Pair(CancellationToken stop)
    {
        var (status, body) = await Ask(HttpMethod.Post, "/api", new JsonObject { ["devicetype"] = "relay#smart-light-control" }, stop);
        JsonNode? answer = null;
        try { if (status is >= 200 and < 300) answer = JsonNode.Parse(body); }
        catch (JsonException) { }
        if (status is >= 200 and < 300 && answer is not JsonArray { Count: > 0 }) throw new GearException("Relay received an unreadable pairing response from the Hue bridge.", true);
        return ((answer as JsonArray)?[0] as JsonObject)?.Obj("success")?.Str("username") ?? throw new GearException("Hue bridge pairing is required. Press the bridge link button and try again.", true);
    }
}

/// <summary>Hue names a color by its place on the CIE chart.</summary>
internal static class HueColor
{
    private static double Linear(double v) => v > 0.04045 ? Math.Pow((v + 0.055) / 1.055, 2.4) : v / 12.92;
    private static double Curved(double v) => v <= 0.0031308 ? v * 12.92 : 1.055 * Math.Pow(v, 1 / 2.4) - 0.055;

    public static (double X, double Y) Of(LightColor color)
    {
        double r = Linear(color.Red), g = Linear(color.Green), b = Linear(color.Blue);
        double x = r * 0.664511 + g * 0.154324 + b * 0.162028, y = r * 0.283881 + g * 0.668433 + b * 0.047685, z = r * 0.000088 + g * 0.072310 + b * 0.986039;
        return x + y + z is > 0 and var total ? (x / total, y / total) : (0, 0);
    }

    public static LightColor From(double x, double y)
    {
        if (y <= 0) return new(0, 0, 0);
        double bigX = x / y, bigZ = (1 - x - y) / y;
        double r = Math.Max(0, bigX * 1.656492 - 0.354851 - bigZ * 0.255038), g = Math.Max(0, -bigX * 0.707196 + 1.655397 + bigZ * 0.036152), b = Math.Max(0, bigX * 0.051713 - 0.121364 + bigZ * 1.011530);
        double most = Math.Max(Math.Max(r, g), Math.Max(b, 1));
        return new(Curved(r / most), Curved(g / most), Curved(b / most));
    }
}

/// <summary>Govee's cloud, with the person's own developer key.</summary>
internal sealed class GoveeCloud(string key, GearNetwork network, LightPace pace) : SmartLights.IProvider
{
    public const string Address = "https://openapi.api.govee.com";
    private const string Start = "devices.capabilities.";
    private static readonly string[] sceneTypes = [Start + "dynamic_scene", Start + "work_mode", Start + "music_setting", Start + "segment_color_setting"];
    private static readonly TimeSpan apart = TimeSpan.FromSeconds(1), limit = TimeSpan.FromSeconds(8);

    private async Task<JsonObject> Ask(HttpMethod method, string path, JsonObject? body, CancellationToken stop)
    {
        (int Status, byte[] Body) answer;
        try
        {
            answer = await pace.Twice(async () =>
            {
                try { return await network.AskWeb(method, new Uri(Address + path), limit, stop, body?.DeepClone(), h => h.TryAddWithoutValidation("Govee-API-Key", key)); }
                catch (GearException e) when (e.TimedOut) { throw new GearException("The request timed out before the light responded.", timedOut: true); }
            }, _ => false, stop);
        }
        catch (GearException e) when (!e.TimedOut && !e.Answered) { throw new GearException($"Relay could not reach Govee's cloud: {e.Message}"); }
        JsonObject? json = null;
        try { json = JsonNode.Parse(answer.Body) as JsonObject; }
        catch (JsonException) { }
        int? code = json?.Int("code");
        string text = (json?.Str("message") ?? json?.Str("msg") ?? "").Trim();
        bool Says(string words) => text.Contains(words, StringComparison.OrdinalIgnoreCase);
        // It answers 200 for most problems too, with its own code inside.
        bool failed = code is { } c && c != 200;
        if (answer.Status is 401 or 403 || failed && (code is 401 or 403 || Says("api key") || Says("api-key"))) throw new GearException("The Govee API key is invalid or has expired.", true);
        if (answer.Status == 429 || failed && (code == 429 || Says("too many request"))) throw new GearException("The provider asked Relay to slow down. Please try again in a moment.", true);
        if (answer.Status is < 200 or >= 300) throw new GearException($"Govee request failed with status {answer.Status}{(code is null ? "" : $" (code {code})")}{(text.Length > 0 ? $": {text}" : ".")}", true);
        if (failed) throw new GearException($"Govee error {code}: {(text.Length > 0 ? text : "Unknown error")}", true);
        return json ?? throw new GearException("Relay could not read Govee's reply.", true);
    }

    private static JsonObject Device(string id) => id.Split('|', 2) is [{ Length: > 0 } device, { Length: > 0 } sku] ? new() { ["sku"] = sku, ["device"] = device } : throw new GearException("The saved Govee device identifier is invalid.", true);
    private static JsonObject Request(JsonObject payload) => new() { ["requestId"] = Guid.NewGuid().ToString().ToUpperInvariant(), ["payload"] = payload };

    private async Task Control(string light, string type, string instance, JsonNode value, CancellationToken stop)
    {
        var payload = Device(light);
        payload["capability"] = new JsonObject { ["type"] = Start + type, ["instance"] = instance, ["value"] = value };
        await pace.Turn($"govee|{light}", apart, stop);
        await Ask(HttpMethod.Post, "/router/api/v1/device/control", Request(payload), stop);
    }

    private static bool IsGroup(JsonObject d) => d.Str("type")?.Contains("group", StringComparison.OrdinalIgnoreCase) == true || (d.Str("sku") ?? "").Contains("group", StringComparison.OrdinalIgnoreCase);

    /// <summary>An account also has sensors and appliances, which aren't Relay's to run.</summary>
    private static bool IsLightOrPlug(JsonObject d)
    {
        if (IsGroup(d)) return true;
        if (d.Str("type")?.ToLowerInvariant() is { } type) return type.Contains("light") || type.Contains("plug") || type.Contains("strip");
        string sku = (d.Str("sku") ?? "").ToLowerInvariant();
        return sku.StartsWith("h6") || sku.StartsWith("h8") || sku.StartsWith("h9")
            || !(new[] { "humidif", "purif", "fan", "thermo", "sensor", "monitor", "hub" }.Any(sku.Contains) || !sku.Contains("socket") && sku.Contains("meter"));
    }

    private static LightDevice Light(JsonObject d)
    {
        List<string> can = [LightDevice.Power, LightDevice.Reads, LightDevice.Toggles];
        LightScene[] scenes = [];
        foreach (var capability in (d.Arr("capabilities") ?? []).OfType<JsonObject>())
        {
            string? type = capability.Str("type"), instance = capability.Str("instance");
            string? add = type switch
            {
                Start + "range" when instance == "brightness" => LightDevice.Level, Start + "color_setting" when instance == "colorRgb" => LightDevice.Colors,
                Start + "color_setting" when instance is "colorTemInK" or "colorTemperatureK" => LightDevice.Warmth, _ => sceneTypes.Contains(type) ? LightDevice.Scened : null,
            };
            if (add is not null && !can.Contains(add)) can.Add(add);
            if (add == LightDevice.Scened && scenes.Length == 0) scenes = [.. Options(capability["parameters"])];
        }
        return new($"{d.Str("device")}|{d.Str("sku")}", d.Str("deviceName") ?? "", d.Str("sku"), can, true, IsGroup(d), scenes, null);
    }

    /// <summary>Named choices anywhere in a capability's parameters. A scene's value is a number, or holds one as its id.</summary>
    private static IEnumerable<LightScene> Options(JsonNode? node) => node switch
    {
        JsonObject o when o.Str("name") is { } name && Number(o["value"] ?? o["id"]) is { } id => [new(id, name)],
        JsonObject o => o.SelectMany(p => Options(p.Value)).DistinctBy(s => s.Id), JsonArray a => a.SelectMany(Options).DistinctBy(s => s.Id), _ => [],
    };
    private static string? Number(JsonNode? value) => value is JsonObject inside ? Number(inside["id"]) : value is JsonValue v ? v.TryGetValue(out string? s) ? s : Json.Num(v)?.ToString("0") : null;

    public async Task<IReadOnlyList<LightDevice>> List(CancellationToken stop) =>
        [.. ((await Ask(HttpMethod.Get, "/router/api/v1/user/devices", null, stop)).Arr("data") ?? []).OfType<JsonObject>().Where(IsLightOrPlug).Select(Light)];

    public async Task<LightState> Read(string light, CancellationToken stop)
    {
        var answer = await Ask(HttpMethod.Post, "/router/api/v1/device/state", Request(Device(light)), stop);
        var found = answer.Obj("payload") ?? answer.Obj("data") ?? throw new GearException("Govee did not return a state for this device.", true);
        var state = new LightState(IsReachable: true);
        foreach (var capability in (found.Arr("capabilities") ?? []).OfType<JsonObject>())
        {
            var value = capability.Obj("state")?["value"];
            double? number = value is JsonValue v ? v.TryGetValue(out bool b) ? b ? 1 : 0 : Json.Num(v) ?? (v.TryGetValue(out string? s) && double.TryParse(s, CultureInfo.InvariantCulture, out double n) ? n : null) : null;
            state = capability.Str("instance") switch
            {
                "online" => state with { IsReachable = number != 0 }, "powerSwitch" => number is null ? state : state with { IsOn = number == 1 }, "brightness" => state with { Brightness = number },
                "colorTemInK" or "colorTemperatureK" => state with { Kelvin = (int?)number }, "colorRgb" when number > 0 => state with { Color = LightColor.From((int)number) }, _ => state,
            };
        }
        return state;
    }

    public async Task<LightState> Power(string light, bool on, CancellationToken stop)
    {
        await Control(light, "on_off", "powerSwitch", on ? 1 : 0, stop);
        return new(on, IsReachable: true);
    }

    public async Task<LightState> Level(string light, double percent, CancellationToken stop)
    {
        await Control(light, "range", "brightness", (int)Math.Clamp(Math.Round(percent, MidpointRounding.AwayFromZero), 1, 100), stop);
        return new(Brightness: percent, IsReachable: true);
    }

    public async Task<LightState> Paint(string light, LightColor color, CancellationToken stop)
    {
        await Control(light, "color_setting", "colorRgb", color.Rgb, stop);
        return new(Color: color, IsReachable: true);
    }

    public async Task<LightState> Warm(string light, int kelvin, CancellationToken stop)
    {
        await Control(light, "color_setting", "colorTemperatureK", kelvin, stop);
        return new(Kelvin: kelvin, IsReachable: true);
    }

    public async Task<LightState> Play(string light, string scene, CancellationToken stop)
    {
        if (!int.TryParse(scene, out int id))
            throw new GearException($"'{scene}' is a scene name, but Govee requires a numeric ID (e.g. 1, 2, 3). Refresh Devices in Settings — if your device reports scenes, they'll appear as a picker. Otherwise find the numeric ID in the Govee app under the device's Effects tab.");
        await Control(light, "dynamic_scene", "lightScene", new JsonObject { ["id"] = id, ["paramId"] = 0 }, stop);
        return new(Scene: scene, IsReachable: true);
    }
}
