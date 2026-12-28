using System.Text.RegularExpressions;

namespace Relay.Core.Automation;

/// <summary>Makes names fit a console or receiver, with the same result as Relay for Mac: initials for long names, then fewer vowels.</summary>
public static partial class NameShortener
{
    private static readonly HashSet<string> small = new(StringComparer.OrdinalIgnoreCase) { "the", "a", "an", "and", "or", "of", "for", "to", "in", "on", "at", "with", "by" };

    [GeneratedRegex(@"\s+")]
    private static partial Regex Spaces();

    public static string Shorten(string name, int limit)
    {
        if (name.Length <= limit || limit <= 0) return name;
        string clean = Spaces().Replace(name, " ").Trim();
        var all = clean.Split(' ', StringSplitOptions.RemoveEmptyEntries);
        var words = all.Where(w => !small.Contains(w)).ToArray();
        // "Call To Worship Bridge" is "CW Bridge".
        if (words.Length >= 3 && string.Concat(words[..^1].Select(w => w[0])) + " " + words[^1] is { } initials && initials.Length <= limit) return initials;
        string made = "";
        foreach (string word in words.Length == 0 ? all : words)
        {
            string piece = (made.Length == 0 ? "" : " ") + Trim(word, Math.Max(3, limit));
            if (made.Length + piece.Length > limit) piece = Trim(word, Math.Max(3, limit - made.Length));
            if (made.Length + piece.Length > limit) break;
            made += piece;
        }
        return made.Length == 0 ? clean[..Math.Min(limit, clean.Length)] : made;
    }

    /// <summary>Several names, with a number after any that came out the same.</summary>
    public static IReadOnlyList<string> Unique(IEnumerable<string> names, int limit)
    {
        var made = new List<string>();
        var seen = new Dictionary<string, int>();
        foreach (string name in names)
        {
            string word = Shorten(name, limit);
            if (word.Length <= limit && seen.TryAdd(word, 1))
            {
                made.Add(word);
                continue;
            }
            for (int n = seen.GetValueOrDefault(word) + 1; ; n++)
            {
                string end = $"({n})", next = (word.Length + end.Length > limit ? word[..Math.Max(0, limit - end.Length)] : word) + end;
                if (!seen.TryAdd(next, 1)) continue;
                seen[word] = n;
                made.Add(next);
                break;
            }
        }
        return made;
    }

    private static string Trim(string word, int most)
    {
        if (word.Length <= most) return word;
        var letters = word.ToList();
        for (int i = 1; letters.Count > most && i < letters.Count - 1;)
            if ("aeiouAEIOU".Contains(letters[i])) letters.RemoveAt(i);
            else i++;
        return string.Concat(letters.Take(most));
    }
}
