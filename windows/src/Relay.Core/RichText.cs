using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>
/// The words in a Text module and how each part of them looks. Relay for Mac saves them in Swift's
/// AttributedString format: a plain string, a list that alternates text and its formatting, or (over ten
/// parts) that list beside a table of formats. Formatting this app doesn't know stays with its words.
/// </summary>
public sealed class RichText
{
    /// <summary>One part. <paramref name="Format"/> is the Mac's formatting as saved. It is shared, so it's replaced and never changed.</summary>
    public readonly record struct Part(string Text, JsonObject Format);

    private List<Part> parts = [];

    public IReadOnlyList<Part> Parts => parts;
    public string Text => string.Concat(parts.Select(p => p.Text));
    public int Length => parts.Sum(p => p.Text.Length);

    public static RichText Read(JsonNode? node)
    {
        var rich = new RichText();
        var table = (node as JsonObject)?["attributeTable"] as JsonArray;
        var runs = node as JsonArray ?? (node as JsonObject)?["runs"] as JsonArray;
        if (node is JsonValue only && only.TryGetValue(out string? plain)) rich.parts.Add(new(plain, []));
        for (int i = 0; runs is not null && i < runs.Count; i++)
        {
            if (runs[i] is not JsonValue v || !v.TryGetValue(out string? text)) continue;
            var next = i + 1 < runs.Count ? runs[i + 1] : null;
            var format = next as JsonObject ?? (Json.Num(next) is { } row && row >= 0 && row < table?.Count ? table[(int)row] as JsonObject : null);
            rich.parts.Add(new(text, format ?? []));
        }
        rich.Tidy();
        return rich;
    }

    public JsonNode ToJson()
    {
        if (parts.All(p => p.Format.Count == 0)) return JsonValue.Create(Text);
        var list = new JsonArray();
        foreach (var part in parts)
        {
            list.Add((JsonNode)part.Text);
            list.Add(part.Format.DeepClone());
        }
        return list;
    }

    public RichText Copy() => new() { parts = [.. parts] };

    /// <summary>Joins neighbors that look the same.</summary>
    private void Tidy()
    {
        var tidy = new List<Part>();
        foreach (var part in parts)
        {
            if (part.Text.Length == 0) continue;
            if (tidy.Count > 0 && (ReferenceEquals(tidy[^1].Format, part.Format) || JsonNode.DeepEquals(tidy[^1].Format, part.Format)))
                tidy[^1] = tidy[^1] with { Text = tidy[^1].Text + part.Text };
            else tidy.Add(part);
        }
        parts = tidy;
    }

    /// <summary>The formatting of the character at a place, or of the last one past the end.</summary>
    public JsonObject FormatAt(int index)
    {
        foreach (var part in parts)
        {
            if (index < part.Text.Length) return part.Format;
            index -= part.Text.Length;
        }
        return parts.Count > 0 ? parts[^1].Format : [];
    }

    /// <summary>What typing at a place looks like: the same as the character before it.</summary>
    public JsonObject TypingFormat(int caret) => FormatAt(Math.Max(0, caret - 1));

    /// <summary>The parts inside a stretch of the text, cut to it.</summary>
    public IEnumerable<Part> Within(int start, int length)
    {
        int at = 0;
        foreach (var part in parts)
        {
            int from = Math.Max(start, at), to = Math.Min(start + length, at + part.Text.Length);
            if (from < to) yield return part with { Text = part.Text[(from - at)..(to - at)] };
            at += part.Text.Length;
        }
    }

    public void Replace(int start, int length, string text, JsonObject format)
    {
        parts = [.. Within(0, start), new(text, format), .. Within(start + length, Length)];
        Tidy();
    }

    /// <summary>Changes the formatting of a stretch of the text.</summary>
    public void Restyle(int start, int length, Action<JsonObject> change)
    {
        parts = [.. Within(0, start), .. Within(start, length).Select(p => p with { Format = Changed(p.Format, change) }), .. Within(start + length, Length)];
        Tidy();
    }

    public static JsonObject Changed(JsonObject format, Action<JsonObject> change)
    {
        var copy = (JsonObject)format.DeepClone();
        change(copy);
        return copy;
    }

    /// <summary>Puts other letters in place of the same number of letters, as for capitals.</summary>
    public void Recase(int start, int length, Func<string, string> change)
    {
        string before = Text.Substring(start, length), after = change(before);
        if (after.Length != before.Length) return;
        int at = 0;
        parts = [.. Within(0, start), .. Within(start, length).Select(p => p with { Text = after.Substring((at += p.Text.Length) - p.Text.Length, p.Text.Length) }), .. Within(start + length, Length)];
        Tidy();
    }

    /// <summary>
    /// Follows an edit made elsewhere, such as typing or pasting: finds what changed between this text and
    /// <paramref name="text"/>, and gives what was added <paramref name="typing"/>, or else the look of what it
    /// replaces or follows. What was selected before, or the caret's place twice, tells which of several equal
    /// letters was typed or removed.
    /// </summary>
    public void Follow(string text, int from, int to, JsonObject? typing = null)
    {
        string old = Text;
        int most = Math.Min(old.Length, text.Length), start = 0;
        while (start < most && old[start] == text[start]) start++;
        if (start == old.Length && start == text.Length) return;
        int End(int begin)
        {
            int end = 0;
            while (end < most - begin && old[old.Length - 1 - end] == text[text.Length - 1 - end]) end++;
            return end;
        }
        int end = End(start);
        // Backspace takes what's before the caret.
        foreach (int place in (int[])[to - (old.Length - text.Length), from])
            if (place < start && place >= 0 && End(place) is var rest && rest + place == end + start)
            {
                (start, end) = (place, rest);
                break;
            }
        int removed = old.Length - start - end;
        Replace(start, removed, text[start..(text.Length - end)], typing ?? (removed > 0 ? FormatAt(start) : TypingFormat(start)));
    }
}

/// <summary>
/// A font as the Mac saves it: by the name of one face, such as Arial-BoldMT. The Mac's own system font has
/// names that begin with a dot, and is the font Relay uses for everything else.
/// </summary>
public sealed record MacFont(string Name, double Size)
{
    public const string SystemName = ".AppleSystemUIFont";
    /// <summary>What the Mac draws text in that has no font.</summary>
    public const double UsualSize = 16;

    public bool IsSystem => Name.StartsWith('.');
    private int Dash => Name.IndexOf('-');
    private string Style => IsSystem ? Name.StartsWith(SystemName, StringComparison.Ordinal) ? Name[SystemName.Length..] : Dash < 0 ? "" : Name[(Dash + 1)..] : Dash < 0 ? "" : Name[(Dash + 1)..];

    /// <summary>The family's name in small letters without spaces, for finding it among installed fonts. Empty for the system font.</summary>
    public string FamilyKey
    {
        get
        {
            if (IsSystem) return "";
            string family = Dash < 0 ? Name : Name[..Dash];
            foreach (string ending in new[] { "PSMT", "MT", "PS" })
                if (family.EndsWith(ending, StringComparison.Ordinal) && family.Length > ending.Length)
                {
                    family = family[..^ending.Length];
                    break;
                }
            return Key(family);
        }
    }

    public static string Key(string family) => string.Concat(family.Where(char.IsLetterOrDigit)).ToLowerInvariant();

    public bool IsItalic => Style.Contains("Italic", StringComparison.OrdinalIgnoreCase) || Style.Contains("Oblique", StringComparison.OrdinalIgnoreCase);
    public bool IsBold => Weight >= 600;

    public int Weight
    {
        get
        {
            foreach (var (word, weight) in Weights) if (Style.Contains(word, StringComparison.OrdinalIgnoreCase)) return weight;
            return 400;
        }
    }

    private static readonly (string, int)[] Weights =
    [
        ("UltraLight", 200), ("ExtraLight", 200), ("Thin", 100), ("Light", 300), ("Medium", 500), ("Demi", 600), ("Semi", 600),
        ("ExtraBold", 800), ("UltraBold", 800), ("Heavy", 800), ("Black", 900), ("Bold", 700),
    ];

    public static MacFont System(double size, int weight = 400, bool italic = false) => new(SystemName + weight switch
    {
        < 200 => "Thin", < 300 => "Ultralight", < 400 => "Light", < 500 => "", < 600 => "Medium", < 700 => "Demi", < 800 => "Bold", < 900 => "Heavy", _ => "Black",
    } + (italic ? "Italic" : ""), size);

    public static MacFont? From(JsonObject format)
    {
        if (format.Str("NSFont") is not { } archive || AppleArchive.Read(archive) is not { } font) return null;
        // An iPad keeps a font under other names.
        string? name = font.GetValueOrDefault("NSName") as string ?? font.GetValueOrDefault("UIFontName") as string;
        double? size = font.GetValueOrDefault("NSSize") as double? ?? font.GetValueOrDefault("UIFontPointSize") as double?;
        return name is { Length: > 0 } ? new(name, size is > 0 and < 2000 ? size.Value : UsualSize) : null;
    }

    public void Save(JsonObject format) =>
        format["NSFont"] = AppleArchive.Write(new("NSFont", ("NSName", Name), ("NSSize", Size), ("NSfFlags", 16)));
}

/// <summary>The rest of the Mac's formatting for part of a text.</summary>
public static class MacFormat
{
    public static double Kerning(JsonObject format) => format.Num("NSKern") ?? 0;
    public static bool IsUnderlined(JsonObject format) => format.Num("NSUnderline") is { } u && u != 0;
    public static bool IsStruck(JsonObject format) => format.Num("NSStrikethrough") is { } s && s != 0;

    /// <summary>The Mac names some colors instead of storing them. These are what they look like on a dark tile.</summary>
    private static readonly Dictionary<string, (byte R, byte G, byte B)> Named = new()
    {
        ["systemRedColor"] = (0xFF, 0x45, 0x3A), ["systemOrangeColor"] = (0xFF, 0x9F, 0x0A), ["systemYellowColor"] = (0xFF, 0xD6, 0x0A),
        ["systemGreenColor"] = (0x30, 0xD1, 0x58), ["systemBlueColor"] = (0x0A, 0x84, 0xFF), ["systemPurpleColor"] = (0xBF, 0x5A, 0xF2),
        ["systemPinkColor"] = (0xFF, 0x37, 0x5F), ["systemGrayColor"] = (0x98, 0x98, 0x9D), ["systemBrownColor"] = (0xAC, 0x8E, 0x68),
        ["systemIndigoColor"] = (0x5E, 0x5C, 0xE6), ["systemTealColor"] = (0x40, 0xC8, 0xE0), ["systemMintColor"] = (0x63, 0xE6, 0xE2),
        ["systemCyanColor"] = (0x64, 0xD2, 0xFF), ["labelColor"] = (0xFF, 0xFF, 0xFF), ["textColor"] = (0xFF, 0xFF, 0xFF),
    };

    public static RelayColor? Color(JsonObject format, string key = "NSColor") =>
        format.Str(key) is { } archive && AppleArchive.Read(archive) is { } color ? Color(color) : null;

    private static RelayColor? Color(Dictionary<string, object?> color)
    {
        double[]? Numbers(string key)
        {
            if (color.GetValueOrDefault(key) is not byte[] bytes) return null;
            var numbers = new List<double>();
            foreach (string word in System.Text.Encoding.ASCII.GetString(bytes).Split([' ', '\0'], StringSplitOptions.RemoveEmptyEntries))
                if (double.TryParse(word, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out double n) && double.IsFinite(n)) numbers.Add(n);
                else return null;
            return [.. numbers];
        }
        static RelayColor Safe(double r, double g, double b, double a) => new(Math.Clamp(r, 0, 1), Math.Clamp(g, 0, 1), Math.Clamp(b, 0, 1), Math.Clamp(a, 0, 1));

        if (color.GetValueOrDefault("UIRed") is double red && color.GetValueOrDefault("UIGreen") is double green && color.GetValueOrDefault("UIBlue") is double blue)
            return Safe(red, green, blue, color.GetValueOrDefault("UIAlpha") as double? ?? 1);
        if (color.GetValueOrDefault("UIWhite") is double gray) return Safe(gray, gray, gray, color.GetValueOrDefault("UIAlpha") as double? ?? 1);

        var space = color.GetValueOrDefault("NSCustomColorSpace") as Dictionary<string, object?>;
        double[]? own = space is null ? null : Numbers("NSComponents");
        switch (color.GetValueOrDefault("NSColorSpace") as double?)
        {
            case 1 or 2:
                // Its own numbers are in its own color space: sRGB, or a wider one. The others are in the Mac's old standard one.
                if (own is { Length: >= 3 } && (space!.GetValueOrDefault("NSID") is 7.0 || space!.GetValueOrDefault("NSSpaceID") is 7.0 or 14.0))
                    return Safe(own[0], own[1], own[2], own.Length > 3 ? own[3] : 1);
                if (own is { Length: >= 3 } && space!.GetValueOrDefault("NSSpaceID") is 12.0) return Wide(own);
                if (Numbers("NSRGB") is not { Length: >= 3 } rgb) return null;
                double alpha = rgb.Length > 3 ? rgb[3] : own is { Length: > 3 } ? own[3] : 1;
                return color["NSColorSpace"] is 2.0 ? Safe(rgb[0], rgb[1], rgb[2], alpha)
                    : Safe(Encode(Math.Pow(Math.Max(0, rgb[0]), 1.8)), Encode(Math.Pow(Math.Max(0, rgb[1]), 1.8)), Encode(Math.Pow(Math.Max(0, rgb[2]), 1.8)), alpha);
            case 3 or 4:
                var white = own ?? Numbers("NSWhite");
                return white is { Length: > 0 } ? Safe(white[0], white[0], white[0], white.Length > 1 ? white[1] : 1) : null;
            case 5:
                return Numbers("NSCMYK") is { Length: >= 4 } ink
                    ? Safe((1 - ink[0]) * (1 - ink[3]), (1 - ink[1]) * (1 - ink[3]), (1 - ink[2]) * (1 - ink[3]), ink.Length > 4 ? ink[4] : 1) : null;
            case 6:
                if (color.GetValueOrDefault("NSColorName") is string name && Named.TryGetValue(name, out var known))
                    return new(known.R / 255.0, known.G / 255.0, known.B / 255.0);
                return color.GetValueOrDefault("NSColor") is Dictionary<string, object?> inner ? Color(inner) : null;
            default:
                return null;
        }

        static RelayColor Wide(double[] p3)
        {
            double r = Decode(p3[0]), g = Decode(p3[1]), b = Decode(p3[2]);
            return Safe(Encode(1.2249 * r - 0.2247 * g), Encode(-0.0420 * r + 1.0419 * g), Encode(-0.0197 * r - 0.0786 * g + 1.0979 * b), p3.Length > 3 ? p3[3] : 1);
        }
    }

    /// <summary>Between the numbers of sRGB and amounts of light.</summary>
    private static double Encode(double light) => light <= 0.0031308 ? Math.Max(0, light) * 12.92 : 1.055 * Math.Pow(light, 1 / 2.4) - 0.055;
    private static double Decode(double value) => value <= 0.04045 ? value / 12.92 : Math.Pow((value + 0.055) / 1.055, 2.4);

    public static void SetColor(JsonObject format, RelayColor color)
    {
        static byte[] Numbers(params double[] numbers) => System.Text.Encoding.ASCII.GetBytes(string.Join(' ', numbers.Select(n => Math.Round(n, 6).ToString(System.Globalization.CultureInfo.InvariantCulture))));
        static double Old(double value) => Math.Pow(Decode(value), 1 / 1.8);
        double[] old = [Old(color.Red), Old(color.Green), Old(color.Blue)];
        format["NSColor"] = AppleArchive.Write(new("NSColor",
            ("NSColorSpace", 1), ("NSRGB", Numbers(color.Alpha < 1 ? [.. old, color.Alpha] : old)), ("NSComponents", Numbers(color.Red, color.Green, color.Blue, color.Alpha)),
            ("NSCustomColorSpace", new AppleArchive.Item("NSColorSpace", ("NSID", 7)))));
    }

    /// <summary>Sets the paragraph's alignment or the space between its lines, and keeps its other numbers.</summary>
    public static void SetParagraph(JsonObject format, Justify? justify, double? lineSpacing)
    {
        var fields = new Dictionary<string, object>();
        if (format.Str("NSParagraphStyle") is { } archive && AppleArchive.Read(archive) is { } old)
            foreach (var (key, value) in old)
                if (value is double n) fields[key] = n == Math.Floor(n) && Math.Abs(n) < 1e9 && Whole.Contains(key) ? (int)n : n;
                else if (value is bool b) fields[key] = b;
        if (justify is { } j) fields["NSAlignment"] = j switch { Justify.Center => 2, Justify.Trailing => 1, _ => 0 };
        if (lineSpacing is { } spacing) fields["NSLineSpacing"] = spacing;
        format["NSParagraphStyle"] = AppleArchive.Write(new("NSParagraphStyle", [.. fields.Select(f => (f.Key, f.Value))]));
    }

    private static readonly HashSet<string> Whole = ["NSAlignment", "NSLineBreakMode", "NSWritingDirection", "NSAllowsTighteningForTruncation", "NSHeaderLevel", "NSLineBreakStrategy"];
}
