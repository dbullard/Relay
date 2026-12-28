using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using Relay.Core.SharedValues;

namespace Relay.Core.Gear;

/// <summary>A value Companion has: one of a device it controls, or, with no label, a custom variable.</summary>
public sealed record CompanionVariable(string? Label, string Name)
{
    /// <summary>As Companion shows it: "$(atem:pgm1_input)", or "$(custom:name)".</summary>
    public string Token => $"$({Label ?? "custom"}:{Name})";

    /// <summary>Reads the token's form, with or without the "$(…)". Null when it isn't one variable.</summary>
    public static CompanionVariable? Parse(string typed)
    {
        string text = typed.Trim();
        if (text.StartsWith("$(", StringComparison.Ordinal) && text.EndsWith(')')) text = text[2..^1];
        if (text.Contains("$(") || text.IndexOf(':') is not (>= 0 and var colon)) return null;
        string label = text[..colon].Trim(), name = text[(colon + 1)..].Trim();
        return label.Length == 0 || name.Length == 0 ? null : new(label == "custom" ? null : label, name);
    }

    public JsonObject ToJson() => Label is null ? new() { ["custom"] = new JsonObject { ["name"] = Name } } : new() { ["connection"] = new JsonObject { ["label"] = Label, ["name"] = Name } };

    public static CompanionVariable? From(JsonObject json) =>
        json.Obj("connection") is { } device && device.Str("label") is { } label && device.Str("name") is { } name ? new(label, name) : json.Obj("custom")?.Str("name") is { } custom ? new(null, custom) : null;

    public string ValueKey(string profile) => $"companion:{profile.ToUpperInvariant()}:{(Label is null ? "custom" : $"variable:{Label}")}:{Name}";
    public string ValueName => Label is null ? $"companion_{Name}" : $"companion_{Label}_{Name}";
    public string Path => Label is null ? $"/api/custom-variable/{Uri.EscapeDataString(Name)}/value" : $"/api/variable/{Uri.EscapeDataString(Label)}/{Uri.EscapeDataString(Name)}/value";
}

/// <summary>A saved Bitfocus Companion.</summary>
public sealed class CompanionProfile(JsonObject json) : JsonModel(json)
{
    public const string Kind = "companion";
    public const int UsualPort = 8000, MostValues = 40;

    public string Name { get => Json.Str("name") ?? ""; set => Json["name"] = value; }
    public string ShownName => Name.Trim() is { Length: > 0 } name ? name : "Companion";
    public bool IsEnabled { get => Json.Bool("isEnabled") ?? true; set => Json["isEnabled"] = value; }

    public Endpoint Endpoint
    {
        get => new(Json.Obj("endpoint")?.Str("host") ?? "", Json.Obj("endpoint")?.Int("port") ?? UsualPort);
        set => Json["endpoint"] = new JsonObject { ["host"] = value.Host, ["port"] = value.Port };
    }

    /// <summary>The values Relay reads from it and offers as variables.</summary>
    public IReadOnlyList<CompanionVariable> Watched
    {
        get => [.. (Json.Arr("watchedValues") ?? []).OfType<JsonObject>().Select(CompanionVariable.From).OfType<CompanionVariable>()];
        set => Json["watchedValues"] = new JsonArray([.. value.Select(v => (JsonNode)v.ToJson())]);
    }

    /// <summary>The devices whose problems aren't shown.</summary>
    public IReadOnlyList<string> IgnoredDevices => [.. (Json.Arr("ignoredDeviceIDs") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? id) ? id : "").Where(id => id.Length > 0)];

    public void Ignore(string device, bool ignore) =>
        Json["ignoredDeviceIDs"] = new JsonArray([.. IgnoredDevices.Where(d => d != device).Concat(ignore ? [device] : []).Select(d => (JsonNode)d)]);

    /// <summary>Adds a variable typed or pasted as Companion shows it. The answer is what's wrong, or null.</summary>
    public string? Watch(string typed)
    {
        if (CompanionVariable.Parse(typed) is not { } variable) return "Enter the variable as Companion shows it, for example $(atem:pgm1_input).";
        var now = Watched;
        if (now.Contains(variable)) return $"Relay already reads {variable.Token}.";
        if (now.Count >= MostValues) return $"Relay reads up to {MostValues} values from each Companion.";
        Watched = [.. now, variable];
        return null;
    }

    /// <summary>Takes "host", "host:port" or a pasted "http://host:port/…". A port in it wins over the one given.</summary>
    public static Endpoint? Address(string typed, int port)
    {
        string text = typed.Trim();
        if (text.Length == 0) return null;
        if (!Uri.TryCreate(text.Contains("://") ? text : $"http://{text}", UriKind.Absolute, out var url) || url.Host.Length == 0) return null;
        bool hasPort = Regex.IsMatch(text, @":\d+(/|$)");
        return new(url.Host, hasPort && url.Port is > 0 and not UsualPort ? url.Port : Math.Clamp(port, 1, 65535));
    }

    public static CompanionProfile Create(string name = "", string host = "", int port = UsualPort) => new(new()
    {
        ["id"] = Relay.Core.Json.NewId(), ["name"] = name, ["isEnabled"] = true, ["endpoint"] = new JsonObject { ["host"] = host, ["port"] = port },
        ["watchedValues"] = new JsonArray(), ["ignoredDeviceIDs"] = new JsonArray(),
    });

    /// <summary>The one to use, or why there's none. With none chosen, it's the only one that's on, and never a guess between several.</summary>
    public static (CompanionProfile? Profile, string? Problem) Choose(IReadOnlyList<CompanionProfile> all, string? id)
    {
        if (all.Count == 0) return (null, "Add Companion in Settings › Companion.");
        static string Off(CompanionProfile p) => $"“{p.ShownName}” is turned off in Settings › Companion.";
        if (id is not null)
            return all.FirstOrDefault(p => Relay.Core.Json.SameId(p.Id, id)) is not { } chosen ? (null, "The chosen Companion connection no longer exists. Pick another one.") : chosen.IsEnabled ? (chosen, null) : (null, Off(chosen));
        return all.Where(p => p.IsEnabled).ToList() is [var only] ? (only, null) : (null, all.Count == 1 ? Off(all[0]) : "Choose which Companion to use.");
    }
}

/// <summary>What a Companion node or Button command does.</summary>
public sealed record CompanionAction(string? ProfileId, string Kind, string Button, string Variable, string Value)
{
    public const string Key = "action.companion";

    public static readonly (string Value, string Name)[] Kinds =
        [("press", "Press"), ("holdDown", "Hold"), ("release", "Release"), ("rotateLeft", "Turn Left"), ("rotateRight", "Turn Right"), ("setVariable", "Set Variable")];

    /// <summary>No button to start with, so a new action never presses whatever is on Companion's first one.</summary>
    public static JsonObject Create(string? profile = null)
    {
        var made = new JsonObject { ["kind"] = "press", ["button"] = "", ["variableName"] = "", ["variableValue"] = "" };
        if (profile is not null) made["profileId"] = profile;
        return made;
    }

    public static CompanionAction From(JsonObject s) => new(s.Str("profileId"), s.Str("kind") is { } kind && Kinds.Any(k => k.Value == kind) ? kind : "press", (s.Str("button") ?? "").Trim(), (s.Str("variableName") ?? "").Trim(), s.Str("variableValue") ?? "");

    /// <summary>The button's place as Companion shows it, page/row/column. Pages start at 1.</summary>
    public (int Page, int Row, int Column)? Location =>
        Button.Split('/') is [var p, var r, var c] && int.TryParse(p.Trim(), out int page) && int.TryParse(r.Trim(), out int row) && int.TryParse(c.Trim(), out int column) && page >= 1 ? (page, row, column) : null;

    private string Place => Location is { } l ? $"{l.Page}/{l.Row}/{l.Column}" : Button.Length > 0 ? Button : "a button";

    public string Summary => Kind switch
    {
        "holdDown" => $"Hold {Place}", "release" => $"Release {Place}", "rotateLeft" => $"Turn {Place} left", "rotateRight" => $"Turn {Place} right",
        "setVariable" => $"Set {(Variable.Length > 0 ? Variable : "a variable")}", _ => $"Press {Place}",
    };

    /// <summary>For Sandbox Mode: a variable's new value too.</summary>
    public string Text => Kind == "setVariable" ? $"{Summary} to “{Value}”" : Summary;

    public string Done => Kind switch
    {
        "holdDown" => $"Holding {Place}", "release" => $"Released {Place}", "rotateLeft" => $"Turned {Place} left", "rotateRight" => $"Turned {Place} right", "setVariable" => $"Set {Variable}", _ => $"Pressed {Place}",
    };

    public string? Problem => Kind == "setVariable" ? Variable.Length == 0 ? "Enter the name of a Companion custom variable." : null
        : Button.Length == 0 ? "Enter the button's position, such as 1/0/3." : Location is null ? $"“{Button}” isn't a button position. Use page/row/column, such as 1/0/3." : null;
}

/// <summary>A device Companion controls, which it calls a connection.</summary>
public sealed record CompanionDevice(string Id, string Label, bool IsEnabled, string? Category, string? Message, string? Level = null);

/// <summary>Talks to Companion's HTTP remote control. Nothing here tries twice.</summary>
public static class CompanionClient
{
    private static readonly TimeSpan limit = TimeSpan.FromSeconds(2);

    private static async Task<(int Status, byte[] Body)> Ask(HttpMethod method, Endpoint endpoint, string path, GearNetwork network, CancellationToken stop, bool isCommand)
    {
        (int Status, byte[] Body) answer;
        try { answer = await network.Ask(method, endpoint, path, limit, stop); }
        catch (GearException e) when (e.TimedOut) { throw new GearException("Companion didn't answer within 2 seconds." + (isCommand ? " Check in Companion whether it went through." : ""), timedOut: true); }
        catch (GearException e) { throw new GearException($"Relay couldn't reach Companion: {e.Message}"); }
        return answer.Status == 403 ? throw new GearException("Companion's HTTP API is turned off. Turn it on in Companion under Settings › Protocols.", true) : answer;
    }

    private static GearException Unexpected(int status) => new($"Companion answered with an error ({status}).", true);
    private static GearException NoVariable(string name) => new($"Companion has no variable called “{name}”.", true);

    public static async Task Send(CompanionAction action, Endpoint endpoint, GearNetwork network, CancellationToken stop)
    {
        if (action.Problem is { } problem) throw new GearException(problem);
        if (action.Kind == "setVariable")
        {
            // In the address rather than the body: Companion refuses an empty body, so a variable could never be cleared.
            var (status, _) = await Ask(HttpMethod.Post, endpoint, $"/api/custom-variable/{Uri.EscapeDataString(action.Variable)}/value?value={Uri.EscapeDataString(action.Value)}", network, stop, true);
            if (status != 200) throw status == 404 ? NoVariable(action.Variable) : Unexpected(status);
            return;
        }
        var (page, row, column) = action.Location!.Value;
        string what = action.Kind switch { "holdDown" => "down", "release" => "up", "rotateLeft" => "rotate-left", "rotateRight" => "rotate-right", _ => "press" };
        var (answer, _) = await Ask(HttpMethod.Post, endpoint, $"/api/location/{page}/{row}/{column}/{what}", network, stop, true);
        if (answer == 200) return;
        // Companion answers an empty position with a success code and does nothing.
        throw answer switch
        {
            204 => new GearException($"There's no button at {page}/{row}/{column} in Companion. Check the page, row and column.", true),
            400 => new GearException("Companion didn't accept that button position.", true), _ => Unexpected(answer),
        };
    }

    /// <summary>Null when Companion doesn't have it.</summary>
    public static async Task<string?> Value(CompanionVariable variable, Endpoint endpoint, GearNetwork network, CancellationToken stop)
    {
        var (status, body) = await Ask(HttpMethod.Get, endpoint, variable.Path, network, stop, false);
        return status switch { 200 => Encoding.UTF8.GetString(body), 404 => null, _ => throw Unexpected(status) };
    }

    /// <summary>Null when it's too old to list them, or something else is on this port.</summary>
    public static async Task<IReadOnlyList<CompanionDevice>?> Devices(Endpoint endpoint, GearNetwork network, CancellationToken stop)
    {
        var (status, body) = await Ask(HttpMethod.Get, endpoint, "/api/connections", network, stop, false);
        if (status == 404) return null;
        if (status != 200) throw Unexpected(status);
        try
        {
            return JsonNode.Parse(body) is JsonArray list ? [.. list.OfType<JsonObject>().Where(d => d.Str("id") is not null && d.Str("label") is not null)
                .Select(d => new CompanionDevice(d.Str("id")!, d.Str("label")!, d.Bool("enabled") ?? true, d.Obj("status")?.Str("category"), d.Obj("status")?.Str("message"), d.Obj("status")?.Str("level")))] : null;
        }
        catch (JsonException) { return null; }
    }

    /// <summary>Text becomes a number only when Relay would show that number exactly as Companion wrote it, so "007", "1.50" and "00:10" stay as they are.</summary>
    public static ValuePayload Payload(string text) => text is "true" or "false" ? ValuePayload.Of(text == "true")
        : text.Length <= 15 && Regex.IsMatch(text, @"^-?[0-9]+(\.[0-9]+)?$") && double.TryParse(text, System.Globalization.CultureInfo.InvariantCulture, out double number) && ValuePayload.Of(number).Display == text ? ValuePayload.Of(number)
        : ValuePayload.Of(text);
}

/// <summary>
/// Sends to each Companion one at a time, in the order they were asked for. One that waited too long is
/// dropped rather than pressed late.
/// </summary>
public sealed class CompanionQueue(GearNetwork network)
{
    public static readonly TimeSpan MostWait = TimeSpan.FromSeconds(2);
    /// <summary>Companion holds a pressed button for 20 ms, and says "ok" to anything else for it meanwhile but ignores it.</summary>
    private static readonly TimeSpan pressLasts = TimeSpan.FromMilliseconds(60);

    private readonly Dictionary<Endpoint, Task> last = [];
    /// <summary>Buttons Relay holds down, or may: the answer never came.</summary>
    private readonly HashSet<(Endpoint, (int, int, int))> held = [];
    private readonly Dictionary<Endpoint, ((int, int, int) Location, DateTimeOffset At)> pressed = [];

    /// <summary>The answer is what went wrong, or null.</summary>
    public Task<string?> Send(CompanionAction action, Endpoint endpoint)
    {
        var sending = Next(action, endpoint, last.GetValueOrDefault(endpoint) ?? Task.CompletedTask, network.Now());
        last[endpoint] = sending;
        return sending;
    }

    private async Task<string?> Next(CompanionAction action, Endpoint endpoint, Task before, DateTimeOffset askedAt)
    {
        await before;
        // A late release is still sent: without it the button would stay held.
        bool releases = action.Kind == "release" && action.Location is { } up && held.Contains((endpoint, up));
        if (network.Now() - askedAt >= MostWait && !releases) return "Not sent: Companion was still busy with an earlier command.";
        if (action.Location is { } spot && action.Kind != "setVariable" && pressed.TryGetValue(endpoint, out var press) && press.Location == spot && pressLasts - (network.Now() - press.At) is var left && left > TimeSpan.Zero)
            await network.Wait(left, default);
        GearException? problem = null;
        try { await CompanionClient.Send(action, endpoint, network, default); }
        catch (GearException e) { problem = e; }
        if (action.Location is { } at)
        {
            if (action.Kind == "press") pressed[endpoint] = (at, network.Now());
            if (action.Kind == "holdDown" && problem is null or { TimedOut: true }) held.Add((endpoint, at));
            if (action.Kind == "release" && problem is null) held.Remove((endpoint, at));
        }
        return problem?.Message;
    }
}

/// <summary>Reads the chosen values of one Companion, and how its devices are doing, again and again. The last ones stay while it isn't answering.</summary>
public sealed class CompanionReader : IDisposable
{
    private readonly Endpoint endpoint;
    private readonly GearNetwork network;
    private readonly IReadOnlyList<CompanionVariable> variables;
    private readonly CancellationTokenSource stop = new();
    private static readonly TimeSpan devicesEvery = TimeSpan.FromSeconds(5);
    private DateTimeOffset? devicesAt;

    /// <summary>The devices Companion controls. Null until it said.</summary>
    public IReadOnlyList<CompanionDevice>? Devices { get; private set; }
    /// <summary>False for a Companion that's too old to list them.</summary>
    public bool ListsDevices { get; private set; } = true;

    public Dictionary<CompanionVariable, ValuePayload> Values { get; } = [];
    /// <summary>Chosen values Companion says it doesn't have.</summary>
    public HashSet<CompanionVariable> Missing { get; } = [];
    /// <summary>Null until it has been asked.</summary>
    public bool? IsConnected { get; private set; }
    public string? Error { get; private set; }

    public CompanionReader(Endpoint endpoint, IReadOnlyList<CompanionVariable> variables, GearNetwork network)
    {
        (this.endpoint, this.variables, this.network) = (endpoint, variables, network);
        _ = Run();
    }

    private async Task Run()
    {
        while (!stop.IsCancellationRequested)
        {
            try
            {
                // Four at a time. The first sign that it isn't answering ends the round, so a dead one costs one wait rather than ten.
                foreach (var batch in variables.Chunk(4))
                {
                    var answers = await Task.WhenAll(batch.Select(async v => (Variable: v, Text: await CompanionClient.Value(v, endpoint, network, stop.Token))));
                    if (stop.IsCancellationRequested) return;
                    foreach (var (variable, text) in answers)
                    {
                        if (text is null)
                        {
                            Values.Remove(variable);
                            Missing.Add(variable);
                            continue;
                        }
                        Values[variable] = CompanionClient.Payload(text);
                        Missing.Remove(variable);
                    }
                }
                await ReadDevices();
                (IsConnected, Error) = (true, null);
            }
            catch (OperationCanceledException) when (stop.IsCancellationRequested) { return; }
            catch (GearException e) { (IsConnected, Error, devicesAt) = (false, e.Message, null); }
            await network.Wait(TimeSpan.FromSeconds(IsConnected == true ? 1 : 5), stop.Token);
        }
    }

    /// <summary>With values to read, those say whether Companion answers. Without any, this does.</summary>
    private async Task ReadDevices()
    {
        if (devicesAt is { } at && network.Now() - at < devicesEvery) return;
        devicesAt = network.Now();
        try
        {
            var found = await CompanionClient.Devices(endpoint, network, stop.Token);
            (Devices, ListsDevices) = (found, found is not null);
        }
        catch (GearException) when (variables.Count > 0) { }
    }

    /// <summary>What Relay offers as values.</summary>
    public IEnumerable<Observation> Observe(CompanionProfile profile)
    {
        if (IsConnected is not { } connected) yield break;
        string name = profile.Name.Trim();
        // Always live, so an automation can act on Companion going away.
        yield return new($"companion:{profile.Id.ToUpperInvariant()}:connected", name.Length == 0 || name.Equals("companion", StringComparison.OrdinalIgnoreCase) ? "companion_connected" : $"companion_{name}_connected", ValuePayload.Of(connected));
        foreach (var variable in profile.Watched)
            if (Values.TryGetValue(variable, out var value)) yield return new(variable.ValueKey(profile.Id), variable.ValueName, value, connected ? ValueStatus.Live : ValueStatus.Disconnected);
    }

    public void Dispose() => stop.Cancel();
}
