using System.Text;

namespace Relay.Core.Gear;

/// <param name="IsOn">A pack is on and talking to this channel now, as far as Relay can tell.</param>
public sealed record MicChannel(string DeviceId, int Channel, string Name, bool IsOn = false)
{
    public (string, int) Key => (DeviceId.ToUpperInvariant(), Channel);
}

/// <summary>What Match by Name found.</summary>
/// <param name="GuessedMics">Names several packs share, where Relay picked one to be checked.</param>
/// <param name="SharedMics">Names several packs share, left alone.</param>
/// <param name="SharedInputs">Names several inputs share, so the mic could go to either.</param>
public sealed record MicMatches(IReadOnlyList<BatteryMapping> Mappings, IReadOnlyList<string> GuessedMics, IReadOnlyList<string> SharedMics, IReadOnlyList<string> SharedInputs);

/// <summary>Pairs mics with console inputs by their names.</summary>
public static class BatteryNameMatcher
{
    private static readonly string[] ReceiverNames = ["ad4", "anx4", "adt", "ulxd", "qlxd", "slxd", "p10t", "psm"];
    private static readonly HashSet<string> InputNames = ["", "ch", "chan", "channel", "in", "input", "inp"];

    /// <summary>"Wes HH" and "wes-hh" are the same.</summary>
    public static string Normalized(string name)
    {
        var result = new StringBuilder();
        foreach (var rune in BatteryNameFormat.Strip(name).ToLowerInvariant().EnumerateRunes())
            if (Rune.IsLetter(rune) || Rune.IsNumber(rune)) result.Append(rune.ToString());
        return result.ToString();
    }

    /// <summary>A name the console or receiver made up, such as "CH 1" or "AD4Q-2". One somebody chose, such as "WL 3", isn't.</summary>
    public static bool IsGeneric(string name)
    {
        string n = Normalized(name);
        if (n.Length == 0) return true;
        if (char.IsNumber(n[^1]) && ReceiverNames.Any(r => n.StartsWith(r, StringComparison.Ordinal))) return true;
        string letters = new([.. n.TakeWhile(char.IsLetter)]), rest = n[letters.Length..];
        return rest.Length > 0 && rest.All(char.IsNumber) && InputNames.Contains(letters);
    }

    /// <summary>"WL 12" has 12 and "Wes" none.</summary>
    private static string Numbers(string name)
    {
        var parts = new string([.. BatteryNameFormat.Strip(name).Select(c => char.IsAsciiDigit(c) ? c : ' ')]).Split(' ', StringSplitOptions.RemoveEmptyEntries);
        return string.Join(' ', parts.Select(p => p.TrimStart('0').PadLeft(1, '0')));
    }

    /// <summary>Receivers keep 8 characters and consoles 8 to 16: "Pastor M" is "Pastor Michael".</summary>
    private static bool IsCutOff(string a, string b) => Math.Min(a.Length, b.Length) >= 4 && (a.StartsWith(b, StringComparison.Ordinal) || b.StartsWith(a, StringComparison.Ordinal));

    private static string FirstWord(string name) =>
        new([.. BatteryNameFormat.Strip(name).ToLowerInvariant().SkipWhile(c => !char.IsLetterOrDigit(c)).TakeWhile(char.IsLetterOrDigit)]);

    /// <summary>Whether two names could be the same person. Unless they're equal, both need the same numbers, so "WL 1" is never "WL 10".</summary>
    public static bool NamesMatch(string a, string b)
    {
        string x = Normalized(a), y = Normalized(b);
        if (x.Length == 0 || y.Length == 0) return false;
        if (x == y) return true;
        if (Numbers(a) != Numbers(b)) return false;
        return IsCutOff(x, y) || FirstWord(a) is { Length: >= 2 } word && word == FirstWord(b);
    }

    /// <summary>
    /// The same name comes first, then a cut-off one, then the same first word. Inputs and mics that are already
    /// paired stay as they are. When several packs share a name, the one that's on wins.
    /// </summary>
    /// <param name="guesses">With none or several on, takes the one whose receiver matched the most mics, for the person to check.</param>
    public static MicMatches Match(IReadOnlyDictionary<int, string> consoleNames, IEnumerable<MicChannel> mics, IReadOnlyCollection<BatteryMapping> existing, bool guesses = false)
    {
        var takenInputs = existing.Select(m => m.Input).ToHashSet();
        var takenMics = existing.Select(m => (m.ShureId.ToUpperInvariant(), m.ShureChannel)).ToHashSet();
        var inputs = consoleNames.Where(n => !takenInputs.Contains(n.Key) && !IsGeneric(n.Value)).OrderBy(n => n.Key).ToList();
        var claims = new SortedDictionary<int, List<MicChannel>>();
        var sharedInputs = new SortedSet<string>(StringComparer.Ordinal);
        foreach (var mic in mics.Where(m => !takenMics.Contains(m.Key) && !IsGeneric(m.Name)))
        {
            if (InputFor(mic) is not { } input) continue;
            if (!claims.TryGetValue(input, out var list)) claims[input] = list = [];
            list.Add(mic);
        }

        // With packs off, a shared name goes to the receiver whose other channels line up with the console too.
        var perReceiver = claims.Values.SelectMany(c => c).CountBy(m => m.Key.Item1).ToDictionary();
        List<BatteryMapping> found = [];
        List<string> guessed = [], shared = [];
        foreach (var (input, claimants) in claims)
        {
            var on = claimants.Where(m => m.IsOn).ToList();
            var chosen = claimants.Count == 1 ? claimants[0] : on.Count == 1 ? on[0] : null;
            if (chosen is null)
            {
                (guesses ? guessed : shared).Add(BatteryNameFormat.Strip(claimants[0].Name));
                if (!guesses) continue;
                chosen = (on.Count == 0 ? claimants : on).MaxBy(m => perReceiver[m.Key.Item1])!;
            }
            found.Add(new(Json.NewId(), input, chosen.DeviceId, chosen.Channel, BatteryNameFormat.Strip(consoleNames[input]), ByName: true));
        }
        return new(found, guessed, shared, [.. sharedInputs]);

        int? InputFor(MicChannel mic)
        {
            string key = Normalized(mic.Name);
            var exact = inputs.Where(i => Normalized(i.Value) == key).ToList();
            if (exact.Count > 1) sharedInputs.Add(BatteryNameFormat.Strip(exact[0].Value));
            if (exact.Count > 0) return exact.Count == 1 ? exact[0].Key : null;
            var likely = inputs.Where(i => Numbers(i.Value) == Numbers(mic.Name)).ToList();
            var cut = likely.Where(i => IsCutOff(Normalized(i.Value), key)).ToList();
            if (cut.Count > 0) return cut.Count == 1 ? cut[0].Key : null;
            if (FirstWord(mic.Name) is not { Length: >= 2 } word) return null;
            var partial = likely.Where(i => FirstWord(i.Value) == word).ToList();
            return partial.Count == 1 ? partial[0].Key : null;
        }
    }

    /// <summary>The input for a mic added by hand: one with its name, or the first that's free.</summary>
    public static int BestInput(MicChannel mic, IReadOnlyDictionary<int, string> consoleNames, IReadOnlyCollection<BatteryMapping> existing)
    {
        if (Match(consoleNames, [mic], existing).Mappings is [var named, ..]) return named.Input;
        var used = existing.Select(m => m.Input).ToHashSet();
        var free = consoleNames.Keys.Where(k => !used.Contains(k)).Order().ToList();
        return free.Where(k => !IsGeneric(consoleNames[k])).Concat(free).Cast<int?>().FirstOrDefault() ?? used.DefaultIfEmpty(0).Max() + 1;
    }
}
