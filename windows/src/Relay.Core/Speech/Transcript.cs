using System.Globalization;

namespace Relay.Core.Speech;

/// <summary>A line of a transcript.</summary>
/// <param name="Raw">As it was heard.</param>
/// <param name="Text">With the word filters applied.</param>
/// <param name="IsFinal">False while more words may still join it.</param>
public sealed record TranscriptLine(string Id, DateTimeOffset At, string SourceId, string Source, string Raw, string Text, bool IsFinal);

/// <summary>Everything one Live Transcription tile has heard. Used from the UI thread.</summary>
public sealed class Transcript
{
    private readonly List<TranscriptLine> lines = [];
    private List<TranscriptLine> cleared = [];

    public IReadOnlyList<TranscriptLine> Lines => lines;
    public bool CanUndoClear => cleared.Count > 0;

    /// <summary>Goes up with every change.</summary>
    public int Version { get; private set; }

    /// <summary>Takes a source's current line: what's in it so far, or all of it. The answer is the line as shown.</summary>
    public TranscriptLine? Hear(string sourceId, string source, string raw, bool isFinal, TranscriptFilter filter, DateTimeOffset at, TranscriptLimits limits)
    {
        int open = lines.FindLastIndex(l => !l.IsFinal && l.SourceId == sourceId);
        raw = raw.Trim();
        if (raw.Length == 0)
        {
            if (open >= 0 && isFinal) End(sourceId);
            return null;
        }
        var line = open >= 0 ? lines[open] with { Raw = raw, Text = filter.Apply(raw), Source = source, IsFinal = isFinal } : new(Json.NewId(), at, sourceId, source, raw, filter.Apply(raw), isFinal);
        if (open >= 0) lines[open] = line;
        else lines.Add(line);
        Trim(limits, at);
        Version++;
        return line;
    }

    /// <summary>The source stopped, so its line is as long as it'll get.</summary>
    public void End(string sourceId)
    {
        for (int i = 0; i < lines.Count; i++)
        {
            if (lines[i].IsFinal || lines[i].SourceId != sourceId) continue;
            lines[i] = lines[i] with { IsFinal = true };
            Version++;
        }
    }

    /// <summary>Shows every line with names and filters that were changed.</summary>
    public void Rewrite(Func<string, (string? Name, TranscriptFilter Filter)> source)
    {
        var known = lines.Select(l => l.SourceId).Distinct().ToDictionary(id => id, source);
        for (int i = 0; i < lines.Count; i++) lines[i] = lines[i] with { Source = known[lines[i].SourceId].Name ?? lines[i].Source, Text = known[lines[i].SourceId].Filter.Apply(lines[i].Raw) };
        Version++;
    }

    public void Trim(TranscriptLimits limits, DateTimeOffset now)
    {
        if (!limits.IsOn) return;
        int first = 0;
        if (limits.Minutes > 0) while (first < lines.Count && lines[first].At < now.AddMinutes(-limits.Minutes)) first++;
        if (limits.Lines > 0) first = Math.Max(first, lines.Count - limits.Lines);
        if (limits.Characters > 0)
        {
            int from = lines.Count;
            for (int total = 0; from > first && total + lines[from - 1].Raw.Length <= limits.Characters; from--) total += lines[from - 1].Raw.Length;
            first = from;
        }
        if (first == 0) return;
        lines.RemoveRange(0, first);
        Version++;
    }

    public void Clear()
    {
        if (lines.Count == 0) return;
        cleared = [.. lines.Select(l => l with { IsFinal = true })];
        lines.Clear();
        Version++;
    }

    /// <summary>Puts back what the last Clear took, before anything heard since.</summary>
    public void UndoClear()
    {
        lines.InsertRange(0, cleared);
        cleared = [];
        Version++;
    }

    public string Export(bool times, bool names) => string.Join('\n', lines.Select(l =>
        (times ? $"[{l.At.ToLocalTime().ToString("HH:mm:ss", CultureInfo.InvariantCulture)}] " : "") + (names ? $"{l.Source}: " : "") + l.Text));
}

/// <summary>
/// Cuts what a recognizer hears into lines. A recognizer's text only grows until a pause ends it, and someone
/// may not pause for minutes, so a line also ends after a sentence, or when it's long.
/// </summary>
public sealed class LineCutter
{
    private const int ShortestSentence = 24, Longest = 140;
    private int cut;

    /// <summary>The lines in the text that weren't there before. The last may not be final.</summary>
    /// <param name="text">Everything since the last pause.</param>
    /// <param name="paused">The recognizer starts over after this.</param>
    public IReadOnlyList<(string Text, bool IsFinal)> Take(string text, bool paused)
    {
        var lines = new List<(string, bool)>();
        while (Next(text) is { } end)
        {
            lines.Add((text[cut..end].Trim(), true));
            cut = end;
        }
        if (cut > text.Length) cut = text.Length;
        if (text[cut..].Trim() is { Length: > 0 } rest) lines.Add((rest, paused));
        if (paused) cut = 0;
        return lines;
    }

    private int? Next(string text)
    {
        // The last word may still be growing, so a line only ends at a space, or after a mark that has none after it in Chinese and Japanese.
        for (int i = cut + ShortestSentence; i < text.Length && i - cut <= Longest; i++)
            if (text[i - 1] is '。' or '？' or '！' || (text[i] == ' ' && text[i - 1] is '.' or '?' or '!' or '؟' or '।')) return i;
        if (text.Length - cut <= Longest) return null;
        int space = text.LastIndexOf(' ', cut + Longest, Longest);
        if (space > cut) return space;
        // Some languages have no spaces at all.
        return cut + (char.IsHighSurrogate(text[cut + Longest - 1]) ? Longest - 1 : Longest);
    }
}
