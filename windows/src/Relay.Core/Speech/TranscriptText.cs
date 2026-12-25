using System.Collections.Concurrent;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Relay.Core.Speech;

/// <summary>What happens to profanity: "off", "mask" or "remove", with the built-in list, the person's own words, or both.</summary>
public sealed record ProfanitySettings(string Mode = "off", bool UsesList = true, string Words = "")
{
    public static ProfanitySettings From(JsonObject? o) => o is null ? new() : new(o.Str("mode") is "mask" or "remove" ? o.Str("mode")! : "off", o.Bool("includeDefaultList") ?? true,
        string.Join(", ", (o.Arr("customBlockedWords") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : null).OfType<string>()));

    public JsonObject ToJson() => new() { ["mode"] = Mode, ["includeDefaultList"] = UsesList, ["customBlockedWords"] = new JsonArray([.. Split(Words).Select(w => (JsonNode)w)]) };

    public static IEnumerable<string> Split(string words) => words.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
}

/// <summary>Finds words and phrases in a transcript. Filters, word triggers and underlines all use it, so they agree on what a whole word is.</summary>
public static class TranscriptPhrase
{
    private static readonly ConcurrentDictionary<string, Regex> known = new();

    /// <summary>Not \b, which never matches beside a phrase that starts or ends with punctuation.</summary>
    public static string WholeWord(string phrase) => $@"(?<![\p{{L}}\p{{N}}_]){Regex.Escape(phrase)}(?![\p{{L}}\p{{N}}_])";

    /// <summary>The patterns come from settings, so there are few unless someone is typing one.</summary>
    internal static Regex Pattern(string pattern)
    {
        if (known.Count > 256) known.Clear();
        return known.GetOrAdd(pattern, p => new(p, RegexOptions.IgnoreCase | RegexOptions.CultureInvariant));
    }

    /// <summary>Where the phrase is. Spaces around a phrase count when it may be part of a word.</summary>
    public static IReadOnlyList<(int Start, int Length)> Find(string text, string phrase, bool wholeWord) =>
        string.IsNullOrWhiteSpace(phrase) ? [] : [.. Pattern(wholeWord ? WholeWord(phrase) : Regex.Escape(phrase)).Matches(text).Select(m => (m.Index, m.Length))];
}

/// <summary>
/// Turns what was heard into what is shown: the word substitutions, then the profanity filter, so a
/// substitution can swap a blocked word for a clean one but can't bring one in.
/// </summary>
public sealed class TranscriptFilter
{
    // The same lists as Relay for Mac. The first match inside longer words; the second only whole words.
    private const string Stems = "fuck|shit|cunt|bitch|bastard|whore|slut|douche|asshole|asswipe|asshat|assclown|arsehole|jackass|dumbass|badass|smartass|fatass|kickass|dickhead|cocksuck|blowjob|faggot|goddam",
        Words = "damn|dammit|damnit|hell|hellish|hellhole|crap|crappy|crapped|crapping|crapper|bullcrap|piss|pisser|ass|arse|dick|tits|titty|titties|twat|pussy|pussies|wank|wanker|bollock|bugger|turd|skank|dildo|jizz|fag|retard|nigger|nigga|wtf|stfu|omfg";
    private const string List = $@"\b\p{{L}}*(?:{Stems})\p{{L}}*\b|\b(?:{Words})(?:s|es|ed|ing)?\b";
    private static readonly HashSet<string> allowed = new(StringComparer.OrdinalIgnoreCase) { "shittim", "shittah", "scunthorpe" };

    private readonly List<(Regex From, string To)> swaps;
    private readonly Regex? blocked;
    private readonly bool removes;

    public TranscriptFilter(IEnumerable<(string From, string To)> swaps, ProfanitySettings profanity)
    {
        this.swaps = [.. swaps.Where(s => s.From.Trim().Length > 0).Select(s => (TranscriptPhrase.Pattern(TranscriptPhrase.WholeWord(s.From.Trim())), s.To))];
        removes = profanity.Mode == "remove";
        if (profanity.Mode == "off") return;
        var patterns = ProfanitySettings.Split(profanity.Words).Select(TranscriptPhrase.WholeWord).ToList();
        if (profanity.UsesList) patterns.Insert(0, List);
        if (patterns.Count > 0) blocked = TranscriptPhrase.Pattern(string.Join('|', patterns));
    }

    public string Apply(string text)
    {
        foreach (var (from, to) in swaps) text = from.Replace(text, _ => to);
        if (blocked is null) return text;
        string shown = blocked.Replace(text, m => allowed.Contains(m.Value) ? m.Value : removes ? "" : new('•', m.Length));
        if (!removes || shown == text) return shown;
        // What a removed word leaves behind: two spaces, or one before a comma.
        return Regex.Replace(Regex.Replace(shown, " {2,}", " "), " +([,.!?;:])", "$1").Trim();
    }
}
