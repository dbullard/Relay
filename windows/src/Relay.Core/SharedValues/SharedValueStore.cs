using System.Text.Json.Nodes;

namespace Relay.Core.SharedValues;

/// <summary>Something Relay knows right now. The key names its source and stays the same when a tab or device is renamed.</summary>
public sealed record Observation(string Key, string Name, ValuePayload Payload, ValueStatus Status = ValueStatus.Live);

public sealed record SeenOsc(string Address, ValuePayload Payload, DateTime At);
public sealed record SeenTrigger(string TriggerId, string Field, ValuePayload Payload, DateTime At);

/// <summary>A value as a trigger sees it.</summary>
/// <param name="Freshness">Whether it still counts.</param>
public sealed record ValueReading(ValuePayload Payload, Freshness Freshness = Freshness.Current);

public enum Freshness
{
    /// <summary>Left over from before, or its source isn't connected.</summary>
    OutOfDate,
    /// <summary>Nothing new lately, which is normal for OSC and automations.</summary>
    Quiet,
    Current,
}

/// <summary>
/// This computer's Shared Values, in the shape Relay for Mac saves them. They belong to the computer, not to a
/// dashboard. Everything happens on the UI thread.
/// </summary>
public sealed class SharedValueStore
{
    private const int RecentLimit = 100;
    private static readonly TimeSpan OscQuiet = TimeSpan.FromSeconds(30), SaveDelay = TimeSpan.FromSeconds(60);

    private readonly string? path;
    private readonly Dictionary<string, SharedValue> byName = new(StringComparer.Ordinal), bySystemKey = new(StringComparer.Ordinal);
    private readonly List<SeenOsc> osc = [];
    private readonly List<SeenTrigger> triggers = [];
    private IReadOnlyList<SharedValue>? sorted;
    private DateTime? unsavedSince;
    private bool changed;

    /// <param name="path">Null keeps everything in memory.</param>
    public SharedValueStore(string? path = null)
    {
        this.path = path;
        string? text = null;
        try { text = path is null ? null : File.ReadAllText(path); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        if (text is not null)
            foreach (var value in SharedValue.ReadAll(text)) if (!byName.ContainsKey(value.Name)) Add(value);
        changed = false;
    }

    /// <summary>A value, or the list of them, changed. Not raised for a value that only came in again.</summary>
    public event Action? Changed;

    public IReadOnlyList<SharedValue> Values => sorted ??= [.. byName.Values.OrderBy(v => v.Name, StringComparer.Ordinal)];
    public IReadOnlyList<SeenOsc> RecentOsc => osc;
    public IReadOnlyList<SeenTrigger> RecentTriggers => triggers;

    /// <summary>Goes up when a value is added or removed.</summary>
    public int Membership { get; private set; }

    /// <summary>Values from linked computers, by name. Asked when this computer has none of that name.</summary>
    public Func<string, SharedValue?> Linked { get; set; } = _ => null;

    /// <summary>All of those, for the Variables window.</summary>
    public Func<IEnumerable<SharedValue>> AllLinked { get; set; } = () => [];

    /// <summary>A value from a linked computer changed, came or went.</summary>
    public void LinkedChanged()
    {
        Compute();
        changed = true;
        Tell();
    }

    /// <summary>Whether a wireless receiver is being followed. Relay hangs up outside Live Mode, which isn't the receiver dropping.</summary>
    public Func<string, bool> IsFollowed { get; set; } = _ => true;

    // Reading

    public SharedValue? Find(string name) => byName.GetValueOrDefault(SharedValue.Normalize(name)) ?? Linked(SharedValue.Normalize(name));

    /// <param name="token">With or without #{…}, and with a path into its JSON or not.</param>
    public ValuePayload? Resolve(string token)
    {
        string inside = ValueTokens.Inside(token);
        string[] parts = inside.Split('.', StringSplitOptions.RemoveEmptyEntries);
        if (parts.Length == 0 || SharedValue.Normalize(parts[0]).Length == 0 || Find(parts[0])?.Payload is not { } payload) return null;
        return parts.Length == 1 ? payload : ValueTokens.Part(payload, parts.Skip(1));
    }

    public string? Text(string token) => Resolve(token)?.Display;
    public string Render(string text) => ValueTokens.Render(text, Text);
    public string RenderJson(string text) => ValueTokens.RenderJson(text, Text);

    public ValueReading? Reading(string token) => Resolve(token) is { } payload ? new(payload, FreshnessOf(ValueTokens.Name(token), [])) : null;

    private Freshness FreshnessOf(string name, HashSet<string> parents)
    {
        if (Find(name) is not { } value) return Freshness.OutOfDate;
        bool isLive = value.Status == ValueStatus.Live;
        switch (value.Binding)
        {
            case ValueBinding.Manual: return Freshness.Current;
            case ValueBinding.Osc or ValueBinding.Trigger: return isLive ? Freshness.Current : value.Status == ValueStatus.Stale ? Freshness.Quiet : Freshness.OutOfDate;
            case ValueBinding.Linked { Kind: "osc" or "automation" } when value.Status == ValueStatus.Stale: return Freshness.Quiet;
            case ValueBinding.Wireless { Field: "connected" } wireless when isLive && value.Payload?.AsBoolean == false:
                return IsFollowed(wireless.DeviceId) ? Freshness.Current : Freshness.OutOfDate;
            case ValueBinding.Computed computed when isLive:
                if (parents.Contains(name)) return Freshness.OutOfDate;
                var inputs = ValueExpression.Names(computed.Expression);
                return inputs.Count == 0 ? Freshness.Current : inputs.Min(i => FreshnessOf(i, [.. parents, name]));
            default: return isLive ? Freshness.Current : Freshness.OutOfDate;
        }
    }

    // Changing

    private void Add(SharedValue value)
    {
        byName[value.Name] = value;
        if (value.Binding is ValueBinding.System system) bySystemKey[system.Key] = value;
        Touch(value);
        sorted = null;
        Membership++;
    }

    private void Touch(SharedValue? value)
    {
        changed = true;
        if (value is not null) unsavedSince ??= DateTime.UtcNow;
    }

    /// <summary>Tells everyone once about everything that changed.</summary>
    private void Tell(bool saveNow = false)
    {
        if (saveNow) Save();
        if (!changed) return;
        changed = false;
        Changed?.Invoke();
    }

    /// <summary>Why a name can't be used, or null.</summary>
    public string? Problem(string name)
    {
        string normal = SharedValue.Normalize(name);
        return normal.Length == 0 ? "Enter a name." : byName.ContainsKey(normal) ? $"There’s already a variable called {normal}." : null;
    }

    /// <summary>Null when the name can't be used.</summary>
    public SharedValue? Create(string name, ValueBinding binding, ValuePayload? payload = null)
    {
        if (Problem(name) is not null) return null;
        var value = new SharedValue { Name = SharedValue.Normalize(name), Binding = binding };
        if (payload is not null) Apply(value, payload, DateTime.Now);
        Add(value);
        Compute();
        Tell(true);
        return value;
    }

    /// <summary>The value for this source, made now if there isn't one. A taken name gets a number.</summary>
    public SharedValue Suggest(string name, ValueBinding binding, ValuePayload? payload = null, DateTime? at = null)
    {
        var value = byName.Values.FirstOrDefault(v => v.Binding == binding) ?? Make(name, binding, false);
        if (payload is not null) Apply(value, payload, at ?? DateTime.Now);
        Tell(true);
        return value;
    }

    private SharedValue Make(string name, ValueBinding binding, bool isSuggested)
    {
        string normal = SharedValue.Normalize(name) is { Length: > 0 } n ? n : "value", free = normal;
        for (int i = 2; byName.ContainsKey(free); i++) free = $"{normal}_{i}";
        var value = new SharedValue { Name = free, Binding = binding, IsSuggested = isSuggested };
        Add(value);
        return value;
    }

    public void SetManual(string id, ValuePayload payload)
    {
        if (byName.Values.FirstOrDefault(v => v.Id == id) is not { Binding: ValueBinding.Manual } value) return;
        Apply(value, payload, DateTime.Now);
        Compute();
        Tell(true);
    }

    public void Delete(IEnumerable<string> ids)
    {
        var gone = ids.ToHashSet(StringComparer.OrdinalIgnoreCase);
        foreach (var value in byName.Values.Where(v => gone.Contains(v.Id)).ToList())
        {
            byName.Remove(value.Name);
            if (value.Binding is ValueBinding.System system) bySystemKey.Remove(system.Key);
            Touch(value);
            sorted = null;
            Membership++;
        }
        Compute();
        Tell(true);
    }

    private void Apply(SharedValue value, ValuePayload payload, DateTime at)
    {
        bool isSame = value.Payload == payload && value.Status == ValueStatus.Live;
        // Something that comes in many times a second only needs its time kept to the second.
        if (isSame && value.UpdatedAt is { } last && at >= last && at - last < TimeSpan.FromSeconds(1)) return;
        (value.Payload, value.UpdatedAt, value.Status) = (payload, at, ValueStatus.Live);
        if (!isSame) Touch(value);
    }

    private void SetStatus(SharedValue value, ValueStatus status)
    {
        if (value.Payload is null) status = ValueStatus.NeverReceived;
        if (value.Status == status) return;
        value.Status = status;
        Touch(value);
    }

    /// <summary>One look at everything Relay knows. A value whose source said nothing this time is out of date.</summary>
    public void Sync(IEnumerable<Observation> observations, DateTime now)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var one in observations)
        {
            if (!seen.Add(one.Key)) continue;
            var value = bySystemKey.GetValueOrDefault(one.Key) ?? Make(one.Name, new ValueBinding.System(one.Key), true);
            value.IsSuggested = true;
            if (one.Status == ValueStatus.Live)
            {
                Apply(value, one.Payload, now);
                continue;
            }
            if (value.Payload != one.Payload)
            {
                (value.Payload, value.UpdatedAt) = (one.Payload, now);
                Touch(value);
            }
            SetStatus(value, one.Status);
        }
        foreach (var (key, value) in bySystemKey)
            if (value.Status == ValueStatus.Live && !seen.Contains(key)) SetStatus(value, ValueStatus.Stale);
        foreach (var value in byName.Values)
            if (value is { Binding: ValueBinding.Osc, Status: ValueStatus.Live, UpdatedAt: { } at } && now - at >= OscQuiet) SetStatus(value, ValueStatus.Stale);
        Compute();
        Tell();
        if (unsavedSince is { } since && DateTime.UtcNow - since >= SaveDelay) Save();
    }

    /// <summary>Battery, RF, audio and connected for each channel of these receivers.</summary>
    public void SuggestWireless(IEnumerable<(string DeviceId, string Device, bool IsShure, int Channels, Func<int, string?> Name)> receivers)
    {
        var known = byName.Values.Select(v => v.Binding).OfType<ValueBinding.Wireless>().ToHashSet();
        bool added = false;
        foreach (var r in receivers)
            for (int channel = 1; channel <= Math.Max(1, r.Channels); channel++)
                foreach (string field in ValueBinding.WirelessFields)
                {
                    var binding = new ValueBinding.Wireless(r.IsShure, r.DeviceId.ToUpperInvariant(), channel, field);
                    if (!known.Add(binding)) continue;
                    Make($"{r.Device}_{(string.IsNullOrWhiteSpace(r.Name(channel)) ? $"ch_{channel}" : r.Name(channel))}_{(field == "batteryPercent" ? "battery" : field)}", binding, true);
                    added = true;
                }
        Tell(added);
    }

    /// <param name="read">A channel's battery, RF, audio and whether it's connected; null for a receiver that isn't followed.</param>
    public void SyncWireless(Func<string, int, (double? Battery, double? Rf, double? Audio, bool IsConnected)?> read, DateTime now)
    {
        var readings = new Dictionary<(string, int), (double? Battery, double? Rf, double? Audio, bool IsConnected)?>();
        foreach (var value in byName.Values)
        {
            if (value.Binding is not ValueBinding.Wireless wireless) continue;
            if (!readings.TryGetValue((wireless.DeviceId, wireless.Channel), out var found)) readings[(wireless.DeviceId, wireless.Channel)] = found = read(wireless.DeviceId, wireless.Channel);
            if (found is not { } reading || !reading.IsConnected && wireless.Field != "connected") SetStatus(value, ValueStatus.Disconnected);
            else if (wireless.Field == "connected") Apply(value, ValuePayload.Of(reading.IsConnected), now);
            else if ((wireless.Field switch { "batteryPercent" => reading.Battery, "rf" => reading.Rf, _ => reading.Audio }) is { } number) Apply(value, ValuePayload.Of(number), now);
            else if (value.Status == ValueStatus.Live) SetStatus(value, ValueStatus.Stale);
        }
        Compute();
        Tell();
    }

    /// <summary>An OSC message came in.</summary>
    public void HearOsc(string address, string? text, double? number, bool? boolean, DateTime now)
    {
        var seen = number is { } n ? ValuePayload.Of(n) : boolean is { } b ? ValuePayload.Of(b) : text is not null ? ValuePayload.Of(text) : ValuePayload.OfJson("");
        osc.RemoveAll(o => o.Address == address);
        osc.Insert(0, new(address, seen, now));
        if (osc.Count > RecentLimit) osc.RemoveAt(RecentLimit);
        bool used = false;
        foreach (var value in byName.Values)
        {
            if (value.Binding is not ValueBinding.Osc bound || bound.Address != address) continue;
            var payload = bound.Type switch
            {
                ValueType.Number => number is { } v ? ValuePayload.Of(v) : null, ValueType.Boolean => boolean is { } v ? ValuePayload.Of(v) : null,
                ValueType.Payload => text is null ? null : ValuePayload.OfJson(text), _ => text is null ? null : ValuePayload.Of(text),
            };
            if (payload is null) continue;
            Apply(value, payload, now);
            used = true;
        }
        if (!used) return;
        Compute();
        Tell();
    }

    /// <summary>A trigger fired with these.</summary>
    public void HearTrigger(string id, string? text, double? number, bool? boolean, DateTime now)
    {
        id = id.ToUpperInvariant();
        var all = new JsonObject();
        void See(string field, ValuePayload payload)
        {
            triggers.RemoveAll(t => t.TriggerId == id && t.Field == field);
            triggers.Insert(0, new(id, field, payload, now));
            if (triggers.Count > RecentLimit) triggers.RemoveAt(RecentLimit);
            var binding = new ValueBinding.Trigger(id, field, payload.Type);
            foreach (var value in byName.Values) if (value.Binding == binding) Apply(value, payload, now);
        }
        if (boolean is { } b) { all["boolean"] = b; See("boolean", ValuePayload.Of(b)); }
        if (number is { } n) { all["number"] = n; See("number", ValuePayload.Of(n)); }
        if (text is not null) { all["text"] = text; See("text", ValuePayload.Of(text)); }
        if (all.Count == 0) return;
        See("data", ValuePayload.OfJson(all.ToJsonString()));
        Compute();
        Tell();
    }

    private void Compute()
    {
        var done = new Dictionary<string, ValuePayload?>(StringComparer.Ordinal);
        var working = new HashSet<string>(StringComparer.Ordinal);
        ValuePayload? Work(string token)
        {
            string name = ValueTokens.Name(token);
            if (byName.GetValueOrDefault(name) is not { } value) return Resolve(token);
            if (value.Binding is not ValueBinding.Computed computed) return Resolve(token);
            if (done.TryGetValue(name, out var known)) return known;
            // One that's made from itself has no answer.
            if (!working.Add(name)) return null;
            var result = ValueExpression.Evaluate(computed.Expression, computed.Type, Work);
            working.Remove(name);
            if (result is not null) Apply(value, result, DateTime.Now);
            else if (value.Payload is not null)
            {
                value.Payload = null;
                SetStatus(value, ValueStatus.NeverReceived);
            }
            return done[name] = result;
        }
        foreach (var value in byName.Values) if (value.Binding is ValueBinding.Computed) Work(value.Name);
    }

    // Tidying up

    /// <summary>
    /// Values Relay made that aren't coming in and that nothing uses. By itself Relay only removes ones that
    /// belong to the open dashboard and are two weeks old: another dashboard's may still be wanted.
    /// </summary>
    public IReadOnlyList<string> Unused(string document, bool ignoringAge, DateTime now)
    {
        if (document.Length == 0) return [];
        var names = Mentioned(document);
        return [.. byName.Values.Where(v => v.IsSuggested && v.Status == ValueStatus.Stale && v.Binding is ValueBinding.System system && !names.Contains(v.Name)
            && (ignoringAge || v.UpdatedAt is { } at && now - at >= TimeSpan.FromDays(14)
                && system.Key.Split(':') is { Length: > 1 } key && Guid.TryParse(key[1], out _) && document.Contains(key[1], StringComparison.OrdinalIgnoreCase))).Select(v => v.Id)];
    }

    /// <summary>The names the document and the computed values mention.</summary>
    public HashSet<string> Mentioned(string document)
    {
        var names = ValueTokens.Mentioned(document);
        foreach (var value in byName.Values) if (value.Binding is ValueBinding.Computed computed) names.UnionWith(ValueExpression.Names(computed.Expression));
        return names;
    }

    /// <summary>How many computed values are made from this one.</summary>
    public int UsedBy(string name) => byName.Values.Count(v => v.Name != name && v.Binding is ValueBinding.Computed computed && ValueExpression.Names(computed.Expression).Contains(name));

    public void Save()
    {
        unsavedSince = null;
        if (path is null) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            File.WriteAllText(path + ".new", new JsonArray([.. Values.Select(v => (JsonNode)v.Json)]).ToJsonString(Json.Options));
            File.Move(path + ".new", path, true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }
}
