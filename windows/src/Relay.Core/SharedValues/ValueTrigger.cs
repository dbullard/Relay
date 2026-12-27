using System.Text.Json.Nodes;

namespace Relay.Core.SharedValues;

/// <summary>What a Value trigger waits for.</summary>
public sealed record ValueRule(string Token, string Rule, string Comparison, double Hold, double Cooldown)
{
    public static readonly (string Value, string Name)[] Rules =
        [("changes", "Changes"), ("equals", "Is"), ("notEquals", "Is not"), ("above", "Goes above"), ("below", "Goes below")];

    public static JsonObject Create() => new()
    {
        ["id"] = Json.NewId(), ["token"] = "", ["rule"] = "changes", ["comparison"] = "", ["holdSeconds"] = 0.0, ["cooldownSeconds"] = 5.0,
    };

    public static ValueRule From(JsonObject s) =>
        new(s.Str("token") ?? "", s.Str("rule") ?? "changes", s.Str("comparison") ?? "", Math.Max(0, s.Num("holdSeconds") ?? 0), Math.Max(0, s.Num("cooldownSeconds") ?? 5));

    public bool HasValue => ValueTokens.Name(Token).Length > 0;

    public bool IsComplete => HasValue && Rule switch
    {
        "changes" => true, "above" or "below" => ValuePayload.ParseNumber(Comparison) is not null, _ => Comparison.Trim().Length > 0,
    };

    /// <summary>Whether a value fits, or null when that can't be said: it isn't a number, or the rule is about changing.</summary>
    public bool? Matches(ValuePayload payload) => Rule switch
    {
        "equals" => IsEqual(payload), "notEquals" => !IsEqual(payload),
        "above" => payload.AsNumber is { } n && ValuePayload.ParseNumber(Comparison) is { } limit ? n > limit : null,
        "below" => payload.AsNumber is { } n && ValuePayload.ParseNumber(Comparison) is { } limit ? n < limit : null,
        _ => null,
    };

    private bool IsEqual(ValuePayload payload)
    {
        string wanted = Comparison.Trim();
        if (payload.AsBoolean is { } boolean) return YesNo(wanted) == boolean;
        if (payload.AsNumber is { } number && ValuePayload.ParseNumber(wanted) is { } other) return number == other;
        return string.Equals(payload.Display.Trim(), wanted, StringComparison.CurrentCultureIgnoreCase);
    }

    public static bool? YesNo(string text) => text.Trim().ToLowerInvariant() switch
    {
        "true" or "yes" or "on" or "1" => true, "false" or "no" or "off" or "0" => false, _ => null,
    };
}

/// <summary>Decides when each Value trigger fires. A port of the Mac's ValueTriggerEvaluator: change both together.</summary>
public sealed class ValueTriggers
{
    /// <summary>A value missing longer than this starts over without firing: Live Mode was off, or the computer slept.</summary>
    private static readonly TimeSpan LongestGap = TimeSpan.FromSeconds(60);
    /// <summary>A late check can't count for more than this toward the hold time.</summary>
    private const double LongestStep = 2;

    private sealed class State(ValueRule rule)
    {
        public ValueRule Rule => rule;
        public bool HasBeenCurrent, IsArmed;
        public DateTime? UsableAt, CheckedAt, FiredAt;
        public ValuePayload? Reference, Candidate;
        public double Held;
    }

    private Dictionary<string, State> states = new(StringComparer.OrdinalIgnoreCase);

    public void Clear() => states.Clear();

    public IReadOnlyList<(string Node, ValuePayload Payload)> Check(IEnumerable<(string Node, ValueRule Rule)> watched, DateTime now, Func<string, ValueReading?> read)
    {
        var next = new Dictionary<string, State>(StringComparer.OrdinalIgnoreCase);
        var fires = new List<(string, ValuePayload)>();
        foreach (var (node, rule) in watched)
        {
            if (!rule.IsComplete || next.ContainsKey(node)) continue;
            var state = states.GetValueOrDefault(node) is { } old && old.Rule == rule ? old : new(rule);
            if (Check(state, read(rule.Token), now) is { } payload) fires.Add((node, payload));
            next[node] = state;
        }
        states = next;
        return fires;
    }

    private static ValuePayload? Check(State state, ValueReading? reading, DateTime now)
    {
        double step = state.CheckedAt is { } before ? Math.Clamp((now - before).TotalSeconds, 0, LongestStep) : 0;
        state.CheckedAt = now;
        if (reading is null || reading.Freshness == Freshness.OutOfDate) return null;
        if (reading.Freshness == Freshness.Current) state.HasBeenCurrent = true;
        if (!state.HasBeenCurrent) return null;
        var payload = reading.Payload;
        bool? matches = state.Rule.Matches(payload);
        bool isChange = state.Rule.Rule == "changes";
        if (!isChange && matches is null) return null;

        bool isFirst = state.UsableAt is not { } usable || now - usable > LongestGap;
        state.UsableAt = now;
        if (isFirst)
        {
            // What it already was isn't news.
            (state.Reference, state.Candidate, state.IsArmed) = (payload, null, matches == false);
            return null;
        }
        if (matches is { } fits)
        {
            if (!fits) state.IsArmed = true;
            if (!fits || !state.IsArmed)
            {
                state.Candidate = null;
                return null;
            }
        }
        else if (payload == state.Reference)
        {
            state.Candidate = null;
            return null;
        }
        // A match lasts while it keeps matching; a change lasts while the new value stays put.
        state.Held = state.Candidate is { } candidate && (matches is not null || candidate == payload) ? state.Held + step : 0;
        state.Candidate = payload;
        if (state.Held < state.Rule.Hold) return null;
        if (state.FiredAt is { } fired && now >= fired && (now - fired).TotalSeconds < state.Rule.Cooldown) return null;
        (state.FiredAt, state.Reference, state.Candidate, state.IsArmed) = (now, payload, null, false);
        return payload;
    }
}
