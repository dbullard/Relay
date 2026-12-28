using System.Buffers.Binary;
using System.Globalization;
using System.Text;

namespace Relay.Core;

/// <summary>
/// Reads the Word files made by Word 97 to 2003 (.doc) into the same pages a .docx gives: text and its formatting,
/// lists, tables and pictures. The layout of the file is Microsoft's published [MS-DOC].
/// </summary>
internal sealed class OldWordReader
{
    private const int Deepest = 24, MostText = 20_000_000;
    private const char Cell = '\a', Picture = '\u0001', Drawing = '\b', FieldStart = '\u0013', FieldMiddle = '\u0014', FieldEnd = '\u0015';

    private readonly byte[] main, table, data;
    private readonly List<string> fonts = [];
    private readonly HashSet<int> symbolFonts = [];
    private readonly List<Style?> styles = [];
    private readonly Dictionary<int, (WordStyle Text, WordParagraphStyle Paragraph)> looks = [];
    private readonly List<(int Lsid, bool Simple, List<ListLevel> Levels)> lists = [];
    private readonly List<(int Lsid, Dictionary<int, (int? Start, ListLevel? Level)> Changes)> listUses = [];
    private readonly Dictionary<(int, int), int> counts = [];
    private readonly List<PieceOfText> pieces = [];
    private readonly List<byte[]> changes = [];
    private readonly Dictionary<int, WordPicture> floating = [];
    private Properties characters = new([]), paragraphs = new([]);
    private WordStyle plain = new("Times New Roman", 10);

    private sealed record Style(int Kind, int BasedOn, byte[] Paragraph, byte[] Text);
    private sealed record ListLevel(int Start, int Kind, string Text, int Follow, byte[] Paragraph, byte[] Look);
    private readonly record struct PieceOfText(int Start, int End, long At, bool IsNarrow, byte[] Changes);
    private readonly record struct Line(int Start, int End, int StyleId, byte[] Changes, bool InTable, int Depth, bool EndsCell, bool EndsRow);

    /// <summary>Which formatting goes with which bytes of the file, in order.</summary>
    private sealed class Properties(List<(long Start, long End, byte[] Changes, int StyleId)> all)
    {
        private readonly List<(long Start, long End, byte[] Changes, int StyleId)> all = [.. all.OrderBy(p => p.Start)];

        public (long Start, long End, byte[] Changes, int StyleId) At(long place)
        {
            int low = 0, high = all.Count - 1;
            while (low <= high)
            {
                int middle = (low + high) / 2;
                if (place < all[middle].Start) high = middle - 1;
                else if (place >= all[middle].End) low = middle + 1;
                else return all[middle];
            }
            return (place, low < all.Count ? all[low].Start : long.MaxValue, [], 0);
        }
    }

    /// <exception cref="InvalidDataException">It isn't a Word document, it has a password, or it's damaged.</exception>
    public OldWordReader(byte[] file)
    {
        var parts = new CompoundFile(file);
        main = parts.Part("WordDocument") ?? throw new InvalidDataException("Not a Word document.");
        if (main.Length >= 2 && Short(main, 0) == 0xA5DC) throw new NotSupportedException("Made before Word 97.");
        if (main.Length < 0x2F2 || Short(main, 0) != 0xA5EC) throw new InvalidDataException("Not a Word document.");
        int flags = Short(main, 0x0A);
        if ((flags & 0x8100) != 0) throw new InvalidDataException("It has a password.");
        if (Short(main, 2) < 0xC1) throw new NotSupportedException("Made before Word 97.");
        table = parts.Part((flags & 0x0200) != 0 ? "1Table" : "0Table") ?? throw new InvalidDataException("Damaged.");
        data = parts.Part("Data") ?? [];
    }

    // Reading numbers

    private static int Short(ReadOnlySpan<byte> from, int at) => BinaryPrimitives.ReadUInt16LittleEndian(from[at..]);
    private static int Signed(ReadOnlySpan<byte> from, int at) => BinaryPrimitives.ReadInt16LittleEndian(from[at..]);
    private static int Long(ReadOnlySpan<byte> from, int at) => BinaryPrimitives.ReadInt32LittleEndian(from[at..]);

    /// <summary>One of the tables listed at the start of the file. Empty when the file has none.</summary>
    private ReadOnlySpan<byte> Table(int number)
    {
        int at = 0x9A + number * 8;
        if (at + 8 > main.Length) return [];
        long from = (uint)Long(main, at), size = (uint)Long(main, at + 4);
        return size == 0 || from + size > table.Length ? [] : table.AsSpan((int)from, (int)size);
    }

    public WordDocument Read()
    {
        int length = Long(main, 0x4C);
        if (length is < 0 or > MostText) throw new InvalidDataException("Damaged.");
        ReadPieces();
        ReadFonts();
        characters = new(ReadFormatting(12, false));
        paragraphs = new(ReadFormatting(13, true));
        ReadStyles();
        ReadLists();
        ReadDrawings();
        var (sections, page) = ReadSections();
        string text = Text(0, length);
        var blocks = Blocks(Lines(text, sections), text, 0);
        double width = Math.Clamp(page.Width, 72, 3000), height = Math.Clamp(page.Height, 72, 3000);
        double Margin(double size, double most) => Math.Clamp(Math.Abs(size), 0, most * 0.4);
        return new(width, height, Margin(page.Left, width), Margin(page.Top, height), Margin(page.Right, width), Margin(page.Bottom, height), blocks);
    }

    // Text

    private void ReadPieces()
    {
        var all = Table(33);
        int at = 0;
        while (at < all.Length && all[at] == 1)
        {
            int size = Short(all, at + 1);
            changes.Add(all.Slice(at + 3, size).ToArray());
            at += 3 + size;
        }
        if (at + 5 > all.Length || all[at] != 2) throw new InvalidDataException("Damaged.");
        var list = all.Slice(at + 5, Long(all, at + 1));
        int count = (list.Length - 4) / 12;
        for (int i = 0; i < count; i++)
        {
            int piece = (count + 1) * 4 + i * 8, how = Short(list, piece + 6);
            uint from = (uint)Long(list, piece + 2);
            bool narrow = (from & 0x40000000) != 0;
            pieces.Add(new(Long(list, i * 4), Long(list, i * 4 + 4), narrow ? (from & 0x3FFFFFFF) / 2 : from & 0x3FFFFFFF, narrow, (how & 1) != 0 && how >> 1 < changes.Count ? changes[how >> 1] : []));
        }
    }

    // What Windows puts between 0x80 and 0x9F. Everything else is the same as in Unicode.
    private const string Windows = "€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008DŽ\u008F\u0090‘’“”•–—˜™š›œ\u009DžŸ";

    private string Text(int from, int to)
    {
        var text = new StringBuilder(to - from);
        foreach (var piece in pieces)
        {
            int start = Math.Max(from, piece.Start), end = Math.Min(to, piece.End);
            if (start >= end) continue;
            if (start != from + text.Length) throw new InvalidDataException("Damaged.");
            if (piece.IsNarrow)
                foreach (byte b in main.AsSpan(Place(piece, start, end), end - start)) text.Append(b is >= 0x80 and <= 0x9F ? Windows[b - 0x80] : (char)b);
            else text.Append(Encoding.Unicode.GetString(main, Place(piece, start, end), (end - start) * 2));
        }
        return text.Length == to - from ? text.ToString() : throw new InvalidDataException("Damaged.");
    }

    private int Place(PieceOfText piece, int start, int end)
    {
        long at = Where(piece, start);
        return at + (end - start) * (piece.IsNarrow ? 1L : 2) <= main.Length ? (int)at : throw new InvalidDataException("Damaged.");
    }

    private static long Where(PieceOfText piece, int character) => piece.At + (character - piece.Start) * (piece.IsNarrow ? 1L : 2);

    private PieceOfText PieceAt(int character)
    {
        int low = 0, high = pieces.Count - 1;
        while (low <= high)
        {
            int middle = (low + high) / 2;
            if (character < pieces[middle].Start) high = middle - 1;
            else if (character >= pieces[middle].End) low = middle + 1;
            else return pieces[middle];
        }
        throw new InvalidDataException("Damaged.");
    }

    /// <summary>The formatting in the 512-byte pages that one of the tables lists.</summary>
    private List<(long, long, byte[], int)> ReadFormatting(int number, bool isParagraphs)
    {
        var list = Table(number);
        var found = new List<(long, long, byte[], int)>();
        int count = (list.Length - 4) / 8;
        for (int i = 0; i < count; i++)
        {
            long at = (Long(list, (count + 1) * 4 + i * 4) & 0x3FFFFF) * 512L;
            if (at + 512 > main.Length) throw new InvalidDataException("Damaged.");
            var page = main.AsSpan((int)at, 512);
            int runs = page[511], step = isParagraphs ? 13 : 1;
            if ((runs + 1) * 4 + runs * step > 511) throw new InvalidDataException("Damaged.");
            for (int r = 0; r < runs; r++)
            {
                long start = (uint)Long(page, r * 4), end = (uint)Long(page, r * 4 + 4);
                int offset = page[(runs + 1) * 4 + r * step] * 2, style = 0;
                byte[] changes = [];
                if (offset > 0 && !isParagraphs) changes = page.Slice(offset + 1, page[offset]).ToArray();
                else if (offset > 0)
                {
                    int size = page[offset] * 2 - 1;
                    offset++;
                    if (size < 0) size = page[offset++] * 2;
                    if (size >= 2) (style, changes) = (Short(page, offset), page.Slice(offset + 2, size - 2).ToArray());
                }
                found.Add((start, end, changes, style));
            }
        }
        return found;
    }

    /// <summary>One change to the formatting, such as "bold: on".</summary>
    private readonly ref struct Change(int code, ReadOnlySpan<byte> value)
    {
        public int Code { get; } = code;
        public ReadOnlySpan<byte> Value { get; } = value;
        public int Number => Value.Length switch { 0 => 0, 1 => Value[0], 2 or 3 => Signed(Value, 0), _ => Long(Value, 0) };
        public double Points => Number / 20.0;
        /// <summary>The value after the byte that says how long it is.</summary>
        public ReadOnlySpan<byte> Held => Value.Length > 0 ? Value[1..] : [];
    }

    private delegate void Each(Change change);

    private static void Changes(ReadOnlySpan<byte> from, Each each)
    {
        while (from.Length >= 2)
        {
            int code = Short(from, 0);
            from = from[2..];
            int size = (code >> 13) switch { 0 or 1 => 1, 2 or 4 or 5 => 2, 3 => 4, 7 => 3, _ => -1 };
            if (size < 0)
            {
                if (from.Length == 0) return;
                size = code == 0xD608 && from.Length >= 2 ? Short(from, 0) + 1
                    // The one change to tabs that can be too long for its length says how many it removes and adds instead.
                    : code == 0xC615 && from[0] == 255 && from.Length > 2 && from[1] * 4 + 2 < from.Length ? 3 + from[1] * 4 + from[2 + from[1] * 4] * 3
                    : from[0] + 1;
            }
            if (size > from.Length) return;
            each(new(code, from[..size]));
            from = from[size..];
        }
    }

    // How things look

    private static readonly string?[] palette =
        [null, "000000", "0000FF", "00FFFF", "00FF00", "FF00FF", "FF0000", "FFFF00", "FFFFFF", "000080", "008080", "008000", "800080", "800000", "808000", "808080", "C0C0C0"];

    private static string? Listed(int color) => color > 0 && color < palette.Length ? palette[color] : null;
    private static string? Color(ReadOnlySpan<byte> color) => color.Length < 4 || color[3] == 0xFF ? null : $"{color[0]:X2}{color[1]:X2}{color[2]:X2}";

    /// <summary>What a background comes down to: a pattern that's all ink is its front color, and any other its back.</summary>
    private static string? Fill(ReadOnlySpan<byte> shade) => shade.Length < 10 ? null : Short(shade, 8) == 1 ? Color(shade) ?? "000000" : Color(shade[4..]);
    private static string? OldFill(int shade) => shade == 0xFFFF ? null : (shade >> 10 & 63) == 1 ? Listed(shade & 31) ?? "000000" : Listed(shade >> 5 & 31);

    private void ReadFonts()
    {
        var all = Table(15);
        if (all.Length < 4) return;
        for (int at = 4; at < all.Length && fonts.Count < Short(all, 0); at += all[at] + 1)
        {
            var font = all.Slice(at + 1, Math.Min(all[at], all.Length - at - 1));
            if (font.Length < 41) { fonts.Add(""); continue; }
            if (font[3] == 2) symbolFonts.Add(fonts.Count);
            string name = Encoding.Unicode.GetString(font[39..^(font.Length - 39 & 1)]);
            fonts.Add(name.IndexOf('\0') is >= 0 and var end ? name[..end] : name);
        }
    }

    private void ReadStyles()
    {
        var all = Table(1);
        if (all.Length < 20) return;
        int head = Short(all, 0), count = Short(all, 2), fixedPart = Short(all, 4);
        if (head >= 14 && fonts.ElementAtOrDefault(Short(all, 14)) is { Length: > 0 } font) plain = plain with { Font = font };
        for (int i = 0, at = 2 + head; i < count && at + 2 <= all.Length; i++)
        {
            int size = Short(all, at);
            at += 2;
            if (size == 0 || at + size > all.Length)
            {
                styles.Add(null);
                continue;
            }
            var style = all.Slice(at, size);
            at += size + (size & 1);
            if (style.Length < fixedPart + 2) { styles.Add(null); continue; }
            int kind = Short(style, 2) & 15, basedOn = Short(style, 2) >> 4, parts = Short(style, 4) & 15;
            var changes = new List<byte[]>();
            for (int part = 0, p = fixedPart + 2 + (Short(style, fixedPart) + 1) * 2; part < parts && p + 2 <= style.Length; part++)
            {
                int long_ = Math.Min(Short(style, p), style.Length - p - 2);
                changes.Add(style.Slice(p + 2, long_).ToArray());
                p += 2 + long_ + (long_ & 1);
            }
            byte[] Part(int n) => changes.ElementAtOrDefault(n) ?? [];
            // A paragraph's changes start with the style's own number.
            styles.Add(kind switch { 1 => new(1, basedOn, Part(0) is { Length: > 2 } own ? own[2..] : [], Part(1)), 2 => new(2, basedOn, [], Part(0)), _ => new(kind, basedOn, [], []) });
        }
    }

    private (WordStyle Text, WordParagraphStyle Paragraph) Look(int id, int depth = 0)
    {
        if (looks.TryGetValue(id, out var known)) return known;
        if (depth > Deepest || styles.ElementAtOrDefault(id) is not { } style) return (plain, new());
        var (text, paragraph) = style.BasedOn == 0xFFF || style.BasedOn == id ? (plain, new()) : Look(style.BasedOn, depth + 1);
        return looks[id] = (Apply(text, style.Text, text), Apply(paragraph, style.Paragraph));
    }

    /// <summary>A character style on top of the paragraph's.</summary>
    private WordStyle OfStyle(WordStyle text, int id, int depth = 0)
    {
        if (depth > Deepest || styles.ElementAtOrDefault(id) is not { Kind: 2 } style) return text;
        if (style.BasedOn != 0xFFF && style.BasedOn != id) text = OfStyle(text, style.BasedOn, depth + 1);
        return Apply(text, style.Text, text);
    }

    /// <param name="usual">What the style says, which a setting can ask to follow or to turn around.</param>
    private WordStyle Apply(WordStyle s, byte[] changes, WordStyle usual)
    {
        Changes(changes, change =>
        {
            int n = change.Number;
            bool On(bool before) => n switch { 0 => false, 0x80 => before, 0x81 => !before, _ => true };
            s = change.Code switch
            {
                0x4A30 => usual = OfStyle(s, n),
                0x2A33 => usual,
                0x0835 => s with { Bold = On(usual.Bold) },
                0x0836 => s with { Italic = On(usual.Italic) },
                0x0837 or 0x2A53 => s with { Strike = On(usual.Strike) },
                0x083A or 0x083B => s with { Caps = On(usual.Caps) },
                0x083C => s with { Hidden = On(usual.Hidden) },
                0x2A3E => s with { Underline = n != 0 },
                0x4A43 => n > 0 ? s with { Size = Math.Clamp(n / 2.0, 1, 400) } : s,
                0x4A4F => fonts.ElementAtOrDefault(n) is { Length: > 0 } font && !symbolFonts.Contains(n) ? s with { Font = font } : s,
                0x2A42 => s with { Color = Listed(n) },
                0x6870 => s with { Color = Color(change.Value) },
                0x2A0C => s with { Highlight = Listed(n) },
                0x4866 => s with { Highlight = OldFill(n & 0xFFFF) ?? s.Highlight },
                0xCA71 => s with { Highlight = Fill(change.Held) ?? s.Highlight },
                0x2A48 => s with { Raised = n switch { 1 => "superscript", 2 => "subscript", _ => null } },
                _ => s,
            };
        });
        return s;
    }

    private static WordParagraphStyle Apply(WordParagraphStyle s, byte[] changes)
    {
        Changes(changes, change =>
        {
            int n = change.Number;
            s = change.Code switch
            {
                0x2403 or 0x2461 => s with { Align = n switch { 1 => "center", 2 => "right", 3 or 4 => "justify", _ => "left" } },
                0x2407 => s with { PageBreakBefore = n != 0 },
                0x246D => s with { Contextual = n != 0 },
                0x260A => s with { Level = Math.Clamp(n, 0, 8) },
                0x460B => s with { List = n > 0 ? $"{n}" : null },
                0x840F or 0x845E => s with { Left = change.Points },
                0x840E or 0x845D => s with { Right = change.Points },
                0x8411 or 0x8460 => s with { First = change.Points },
                0xA413 => s with { Before = (n & 0xFFFF) / 20.0 },
                0xA414 => s with { After = (n & 0xFFFF) / 20.0 },
                // A height below zero is exact, and otherwise the least. One that counts lines is in 240ths.
                0x6412 when Signed(change.Value, 0) is var line and not 0 => Signed(change.Value, 2) == 1 ? s with { LineRule = "auto", Line = Math.Abs(line) / 240.0 }
                    : s with { LineRule = line < 0 ? "exact" : "atLeast", Line = Math.Abs(line) / 20.0 },
                0x442D => s with { Fill = OldFill(n & 0xFFFF) },
                0xC64D => s with { Fill = Fill(change.Held) },
                0xC60D or 0xC615 => s with { Tabs = Tabs(s.Tabs, change.Held, change.Code == 0xC615) },
                _ => s,
            };
        });
        return s;
    }

    private static List<WordTabStop> Tabs(IReadOnlyList<WordTabStop> before, ReadOnlySpan<byte> change, bool hasReach)
    {
        var stops = before.ToList();
        if (change.Length == 0) return stops;
        int removed = change[0], at = 1 + removed * (hasReach ? 4 : 2);
        if (at >= change.Length) return stops;
        for (int i = 0; i < removed; i++)
        {
            double place = Signed(change, 1 + i * 2) / 20.0;
            stops.RemoveAll(t => Math.Abs(t.At - place) < 1.3);
        }
        int added = change[at++];
        if (at + added * 3 > change.Length) return stops;
        for (int i = 0; i < added; i++)
        {
            double place = Signed(change, at + i * 2) / 20.0;
            int kind = change[at + added * 2 + i] & 7;
            stops.RemoveAll(t => Math.Abs(t.At - place) < 0.5);
            if (kind != 4) stops.Add(new(place, kind switch { 1 => "center", 2 or 3 => "right", _ => "left" }));
        }
        return [.. stops.OrderBy(t => t.At)];
    }

    // Sections

    private sealed record PageSize(double Width = 612, double Height = 792, double Left = 90, double Top = 72, double Right = 90, double Bottom = 72);

    /// <summary>Where each section ends, and whether the one after it starts a page. The last one's page is used for all, as with a .docx.</summary>
    private (Dictionary<int, bool> Ends, PageSize Page) ReadSections()
    {
        var list = Table(6);
        var ends = new Dictionary<int, bool>();
        var page = new PageSize();
        int count = (list.Length - 4) / 16;
        for (int i = 0; i < count; i++)
        {
            int at = Long(list, (count + 1) * 4 + i * 12 + 2);
            bool starts = true;
            page = new();
            if (at > 0 && at + 2 <= main.Length && Short(main, at) is var size && at + 2 + size <= main.Length)
                Changes(main.AsSpan(at + 2, size), change =>
                {
                    double points = (change.Number & 0xFFFF) / 20.0;
                    switch (change.Code)
                    {
                        case 0x3009: starts = change.Number > 1; break;
                        case 0xB01F: page = page with { Width = points }; break;
                        case 0xB020: page = page with { Height = points }; break;
                        case 0xB021: page = page with { Left = points }; break;
                        case 0xB022: page = page with { Right = points }; break;
                        case 0x9023: page = page with { Top = change.Points }; break;
                        case 0x9024: page = page with { Bottom = change.Points }; break;
                    }
                });
            if (i > 0) ends[Long(list, i * 4) - 1] = starts;
        }
        return (ends, page);
    }

    // Lists

    private void ReadLists()
    {
        int entry = 0x9A + 73 * 8;
        var all = Table(73);
        if (all.Length < 2) return;
        // The levels come right after the lists, outside the size the file gives.
        int at = Long(main, entry) + all.Length;
        for (int i = 0; i < Short(all, 0) && 2 + (i + 1) * 28 <= all.Length; i++)
        {
            var list = all.Slice(2 + i * 28, 28);
            bool simple = (list[26] & 1) != 0;
            var levels = new List<ListLevel>();
            for (int l = 0; l < (simple ? 1 : 9); l++) levels.Add(Level(ref at));
            lists.Add((Long(list, 0), simple, levels));
        }
        var uses = Table(74);
        if (uses.Length < 4) return;
        int count = Math.Clamp(Long(uses, 0), 0, (uses.Length - 4) / 16);
        at = Long(main, entry + 8) + 4 + count * 16;
        for (int i = 0; i < count; i++)
        {
            var use = uses.Slice(4 + i * 16, 16);
            var own = new Dictionary<int, (int?, ListLevel?)>();
            at += 4;
            for (int c = 0; c < use[12] && at + 8 <= table.Length; c++)
            {
                int start = Long(table, at), how = Long(table, at + 4);
                at += 8;
                own[how & 15] = ((how & 16) != 0 ? start : null, (how & 32) != 0 ? Level(ref at) : null);
            }
            listUses.Add((Long(use, 0), own));
        }
    }

    private ListLevel Level(ref int at)
    {
        var level = table.AsSpan(at, 28);
        int look = level[24], paragraph = level[25], from = at + 28;
        int length = Short(table, from + paragraph + look), text = from + paragraph + look + 2;
        at = text + length * 2;
        return new(Long(level, 0), level[4], Encoding.Unicode.GetString(table, text, length * 2), level[15], table[from..(from + paragraph)], table[(from + paragraph)..(from + paragraph + look)]);
    }

    private ListLevel? LevelOf(int use, int level)
    {
        if (listUses.ElementAtOrDefault(use - 1) is not { Changes: { } own } found) return null;
        return own.GetValueOrDefault(level).Level ?? lists.FirstOrDefault(l => l.Lsid == found.Lsid).Levels?.ElementAtOrDefault(level);
    }

    /// <summary>The bullet or number of the next item, counting it.</summary>
    private string Marker(int use, int level, ListLevel look)
    {
        // Uses of the same list carry on from each other, unless one starts over.
        var (lsid, own) = listUses[use - 1];
        int key = own.Values.Any(o => o.Start is not null) ? -use : lsid;
        int Start(int at) => own.GetValueOrDefault(at).Start ?? LevelOf(use, at)?.Start ?? 1;
        counts[(key, level)] = counts.TryGetValue((key, level), out int now) ? now + 1 : Start(level);
        foreach (var deeper in counts.Keys.Where(k => k.Item1 == key && k.Item2 > level).ToList()) counts.Remove(deeper);
        return string.Concat(look.Text.Select(c => c > 8 ? c.ToString() : WordReader.Count(counts.TryGetValue((key, c), out int n) ? n : Start(c), LevelOf(use, c)?.Kind switch
        {
            1 => "upperRoman", 2 => "lowerRoman", 3 => "upperLetter", 4 => "lowerLetter", 22 => "decimalZero", 255 => "none", _ => "decimal",
        })));
    }

    // Paragraphs and tables

    private List<Line> Lines(string text, Dictionary<int, bool> sections)
    {
        var lines = new List<Line>();
        for (int start = 0, i = 0; i < text.Length; i++)
        {
            if (text[i] is not ('\r' or Cell) && !(text[i] == '\f' && sections.ContainsKey(i)) && i != text.Length - 1) continue;
            var piece = PieceAt(i);
            var (_, _, own, style) = paragraphs.At(Where(piece, i));
            if (piece.Changes.Length > 0) own = [.. own, .. piece.Changes];
            bool inTable = false, endsRow = false, endsCell = false, endsInnerRow = false;
            int depth = 0;
            byte[]? elsewhere = null;
            Each read = change =>
            {
                switch (change.Code)
                {
                    case 0x4600: style = change.Number; break;
                    case 0x2416: inTable = change.Number != 0; break;
                    case 0x2417: endsRow = change.Number != 0; break;
                    case 0x6649: depth = change.Number; break;
                    case 0x244B: endsCell = change.Number != 0; break;
                    case 0x244C: endsInnerRow = change.Number != 0; break;
                    // Changes too long for their page are kept with the pictures.
                    case 0x6646 or 0x6645 when change.Number is >= 0 and var at && at + 2 <= data.Length && at + 2 + Short(data, at) <= data.Length: elsewhere = data[(at + 2)..(at + 2 + Short(data, at))]; break;
                }
            };
            Changes(own, read);
            if (elsewhere is not null)
            {
                Changes(elsewhere, read);
                own = [.. own, .. elsewhere];
            }
            depth = inTable ? Math.Clamp(depth, 1, Deepest) : 0;
            lines.Add(new(start, i + 1, style, own, inTable, depth, depth > 1 ? endsCell && !endsInnerRow : text[i] == Cell && !endsRow, depth > 1 ? endsInnerRow : endsRow));
            start = i + 1;
        }
        return [.. lines.Select(l => l with { End = text[l.End - 1] == '\f' && sections.GetValueOrDefault(l.End - 1) ? l.End : text[l.End - 1] is '\r' or Cell or '\f' ? l.End - 1 : l.End })];
    }

    private List<WordBlock> Blocks(IReadOnlyList<Line> lines, string text, int depth)
    {
        var blocks = new List<WordBlock>();
        for (int i = 0; i < lines.Count; i++)
        {
            if (lines[i].Depth <= depth)
            {
                blocks.Add(Paragraph(lines[i], text));
                continue;
            }
            int end = i;
            while (end < lines.Count && lines[end].Depth > depth) end++;
            blocks.AddRange(Tables([.. lines.Skip(i).Take(end - i)], text, depth + 1));
            i = end - 1;
        }
        return blocks;
    }

    private sealed class Row
    {
        public List<int> Edges = [];
        public List<(int How, string? Fill, bool?[] Sides)> Cells = [];
        public bool[] Sides = new bool[6];
        public List<List<WordBlock>> Texts = [];
    }

    private IEnumerable<WordBlock> Tables(IReadOnlyList<Line> lines, string text, int depth)
    {
        var rows = new List<Row>();
        var texts = new List<List<WordBlock>>();
        int start = 0;
        for (int i = 0; i < lines.Count; i++)
        {
            if (lines[i].Depth != depth) continue;
            if (lines[i].EndsRow)
            {
                rows.Add(RowOf(lines[i].Changes, texts));
                (texts, start) = ([], i + 1);
            }
            else if (lines[i].EndsCell)
            {
                texts.Add(Blocks([.. lines.Skip(start).Take(i - start + 1)], text, depth));
                start = i + 1;
            }
        }
        if (rows.Count > 0) yield return Together(rows);
        // Text that no row ends is still shown.
        foreach (var block in texts.SelectMany(t => t)) yield return block;
        foreach (var line in lines.Skip(start)) yield return Paragraph(line, text);
    }

    private static Row RowOf(byte[] changes, List<List<WordBlock>> texts)
    {
        var row = new Row { Texts = texts };
        // Whether a side has a line. Null follows the table's own.
        static bool? Old(ReadOnlySpan<byte> side) => Long(side, 0) == -1 ? false : side[1] switch { 0 => null, 0xFF => false, _ => true };
        static bool? New(ReadOnlySpan<byte> side) => side[5] switch { 0 => null, 0xFF => false, _ => true };
        void Fills(ReadOnlySpan<byte> shades, int from, int step)
        {
            for (int i = 0; (i + 1) * step <= shades.Length && from + i < row.Cells.Count; i++)
                row.Cells[from + i] = row.Cells[from + i] with { Fill = step == 2 ? OldFill(Short(shades, i * 2)) : Fill(shades.Slice(i * step, step)) };
        }
        Changes(changes, change =>
        {
            switch (change.Code)
            {
                case 0xD608 when change.Value.Length > 3:
                    var made = change.Value[2..];
                    int count = made[0];
                    if (1 + (count + 1) * 2 > made.Length) break;
                    row.Edges = [];
                    for (int i = 0; i <= count; i++) row.Edges.Add(Signed(made, 1 + i * 2));
                    row.Cells = [];
                    for (int i = 0; i < count; i++)
                    {
                        int at = 1 + (count + 1) * 2 + i * 20;
                        // The last ones may be left out when there's nothing to say about them.
                        row.Cells.Add(at + 20 <= made.Length ? (Short(made, at), null, [Old(made[(at + 4)..]), Old(made[(at + 8)..]), Old(made[(at + 12)..]), Old(made[(at + 16)..])]) : (0, null, new bool?[4]));
                    }
                    break;
                case 0xD605 when change.Held.Length >= 24:
                    for (int i = 0; i < 6; i++) row.Sides[i] = Old(change.Held[(i * 4)..]) == true;
                    break;
                case 0xD613 when change.Held.Length >= 48:
                    for (int i = 0; i < 6; i++) row.Sides[i] = New(change.Held[(i * 8)..]) == true;
                    break;
                case 0xD62F when change.Held.Length >= 11:
                    for (int i = change.Held[0]; i < change.Held[1] && i < row.Cells.Count; i++)
                        for (int side = 0; side < 4; side++)
                            if ((change.Held[2] & 1 << side) != 0) row.Cells[i].Sides[side] = New(change.Held[3..]);
                    break;
                case 0xD62B when change.Held.Length >= 2 && change.Held[0] < row.Cells.Count:
                    row.Cells[change.Held[0]] = row.Cells[change.Held[0]] with { How = row.Cells[change.Held[0]].How & ~0x60 | (change.Held[1] & 3) << 5 };
                    break;
                case 0xD609: Fills(change.Held, 0, 2); break;
                case 0xD612: Fills(change.Held, 0, 10); break;
                case 0xD616: Fills(change.Held, 22, 10); break;
                case 0xD60C: Fills(change.Held, 44, 10); break;
                case 0x7623 when change.Value[1] <= row.Cells.Count:
                    for (int i = change.Value[0]; i < change.Value[1]; i++)
                    {
                        int more = Signed(change.Value, 2) - (row.Edges[i + 1] - row.Edges[i]);
                        for (int e = i + 1; e < row.Edges.Count; e++) row.Edges[e] += more;
                    }
                    break;
            }
        });
        return row;
    }

    /// <summary>One table of the rows. A cell counts as many columns as it has other rows' edges inside it.</summary>
    private static WordTable Together(List<Row> rows)
    {
        foreach (var row in rows)
            while (row.Cells.Count < row.Texts.Count)
            {
                if (row.Edges.Count == 0) row.Edges.Add(0);
                row.Edges.Add(row.Edges[^1] + 1440);
                row.Cells.Add((0, null, new bool?[4]));
            }
        var edges = new List<int>();
        foreach (int edge in rows.SelectMany(r => r.Edges).Order())
            if (edges.Count == 0 || edge > edges[^1] + 15) edges.Add(edge);
        int Column(int edge) => edges.FindLastIndex(e => e <= edge) is >= 0 and var i ? i : 0;

        var made = new List<IReadOnlyList<WordCell>>();
        for (int r = 0; r < rows.Count; r++)
        {
            var row = rows[r];
            var line = new List<WordCell>();
            for (int c = 0; c < row.Cells.Count; c++)
            {
                var (how, fill, sides) = row.Cells[c];
                int from = line.Count == 0 ? 0 : Column(row.Edges[c]), span = Math.Clamp(Column(row.Edges[c + 1]) - from, 1, 63);
                // This cell went into the one before it.
                if ((how & 3) == 1 && line.Count > 0)
                {
                    line[^1] = line[^1] with { Span = line[^1].Span + span };
                    continue;
                }
                bool continues = (how >> 5 & 3) == 1, last = c == row.Cells.Count - 1;
                line.Add(new(continues ? [] : row.Texts.ElementAtOrDefault(c) ?? [], span, fill, continues,
                    !continues && (sides[0] ?? row.Sides[r == 0 ? 0 : 4]), sides[1] ?? row.Sides[c == 0 ? 1 : 5],
                    r == rows.Count - 1 && (sides[2] ?? row.Sides[2]) || r < rows.Count - 1 && sides[2] == true && row.Sides[4], last && (sides[3] ?? row.Sides[3])));
            }
            made.Add(line);
        }
        return new([.. edges.Zip(edges.Skip(1), (a, b) => (b - a) / 20.0)], made);
    }

    private WordParagraph Paragraph(Line line, string text)
    {
        var (words, style) = Look(line.StyleId);
        var direct = Apply(style, line.Changes);
        int use = int.TryParse(direct.List, out int number) ? number : 0;
        var level = use > 0 ? LevelOf(use, direct.Level) : null;
        // A list's own indents come after the style's, and what the paragraph says itself comes last.
        style = level is null ? direct with { List = null } : Apply(Apply(style, level.Paragraph), line.Changes);

        var end = Apply(words, FormattingAt(Math.Min(line.End, text.Length - 1)).Changes, words);
        var runs = new List<WordRun>();
        if (level is not null && Marker(use, direct.Level, level) is { Length: > 0 } marker)
        {
            var look = Apply(end with { Underline = false }, level.Look, end);
            if (level.Kind == 23) (marker, look) = (string.Concat(marker.Select(Bullet)), look with { Font = words.Font });
            runs.Add(new WordText(marker, look));
            if (level.Follow == 0) runs.Add(new WordTab(look));
            else if (level.Follow == 1) runs.Add(new WordText(" ", look));
        }
        Runs(line, text, words, runs);
        return new($"{line.StyleId}", style, end, runs);
    }

    /// <summary>Symbol fonts have their own codes for bullets.</summary>
    private static char Bullet(char c) => c switch { '\uF0A7' => '▪', '\uF0D8' => '➢', '\uF0FC' => '✓', >= '\uF000' and <= '\uF0FF' => '•', _ => c };

    private (int End, byte[] Changes) FormattingAt(int character)
    {
        var piece = PieceAt(character);
        var (_, end, own, _) = characters.At(Where(piece, character));
        long left = Math.Min(piece.End, piece.Start + Math.Max(1, (end - piece.At + (piece.IsNarrow ? 0 : 1)) / (piece.IsNarrow ? 1 : 2)));
        return ((int)Math.Max(character + 1, left), piece.Changes.Length > 0 ? [.. own, .. piece.Changes] : own);
    }

    private void Runs(Line line, string text, WordStyle words, List<WordRun> runs)
    {
        for (int at = line.Start; at < line.End;)
        {
            var (end, changes) = FormattingAt(at);
            end = Math.Min(end, line.End);
            bool special = false, removed = false;
            int picture = -1;
            char? symbol = null;
            Changes(changes, change =>
            {
                switch (change.Code)
                {
                    case 0x0855: special = change.Number != 0; break;
                    case 0x0800: removed = change.Number != 0; break;
                    case 0x6A03: picture = change.Number; break;
                    case 0x6A09: symbol = (char)Short(change.Value, 2); break;
                }
            });
            var look = Apply(words, changes, words);
            var said = new StringBuilder();
            void Say()
            {
                if (said.Length > 0) runs.Add(new WordText(look.Caps ? said.ToString().ToUpper(CultureInfo.CurrentCulture) : said.ToString(), look));
                said.Clear();
            }
            void Put(WordRun run)
            {
                Say();
                runs.Add(run);
            }
            for (; at < end; at++)
            {
                char c = text[at];
                // A field holds its instruction first and what it came to second. Only the second is read.
                if (c == FieldStart) fields.Push(false);
                else if (c == FieldMiddle && fields.TryPop(out _)) fields.Push(true);
                else if (c == FieldEnd) fields.TryPop(out _);
                if (c is FieldStart or FieldMiddle or FieldEnd || removed || look.Hidden || fields.Contains(false)) continue;
                switch (c)
                {
                    case '\t': Put(new WordTab(look)); break;
                    case '\v': said.Append('\n'); break;
                    case '\f' or '\u000E': Put(new WordPageBreak(look)); break;
                    case '\u001E': said.Append('\u2011'); break;
                    case '(' when special && symbol is { } sign: said.Append(Bullet(sign)); break;
                    case Picture when special && picture >= 0:
                        if (PictureAt(picture, look) is { } found) Put(found);
                        break;
                    case Drawing when special:
                        if (floating.GetValueOrDefault(at) is { } beside) Put(beside with { Style = look });
                        break;
                    case >= '\uF000' and <= '\uF0FF': said.Append(Bullet(c)); break;
                    case >= ' ': said.Append(c); break;
                }
            }
            Say();
        }
    }

    // Whether each field that's open, from the outside in, has come to its result. One can hold several paragraphs.
    private readonly Stack<bool> fields = [];

    // Pictures

    private WordPicture? PictureAt(int at, WordStyle look)
    {
        if (at + 68 > data.Length) return null;
        int size = Long(data, at), head = Short(data, at + 4), kind = Short(data, at + 6);
        if (size <= head || head < 68 || at + (long)size > data.Length) return null;
        double width = Short(data, at + 28) / 20.0 * Short(data, at + 32) / 1000, height = Short(data, at + 30) / 20.0 * Short(data, at + 34) / 1000;
        var rest = data.AsSpan(at + head, size - head);
        if (kind == 0x66 && rest.Length > 0) rest = rest[Math.Min(rest.Length, rest[0] + 1)..];
        return width > 0 && height > 0 && FirstImage(rest, 0) is { } image ? new(image, width, height, look) : null;
    }

    private delegate bool Record(int kind, int instance, ReadOnlySpan<byte> held);

    /// <summary>Goes through a drawing's records until one is what's looked for.</summary>
    private static void Records(ReadOnlySpan<byte> from, Record each)
    {
        while (from.Length >= 8)
        {
            int size = Long(from, 4);
            if (size < 0 || size > from.Length - 8) return;
            if (each(Short(from, 2), Short(from, 0) >> 4, from.Slice(8, size))) return;
            from = from[(8 + size)..];
        }
    }

    private static byte[]? FirstImage(ReadOnlySpan<byte> from, int depth)
    {
        byte[]? found = null;
        if (depth > 3) return null;
        Records(from, (kind, instance, held) =>
        {
            if (kind == 0xF007 && held.Length > 36) found = FirstImage(held[Math.Min(held.Length, 36 + held[33])..], depth + 1);
            else found = Image(kind, instance, held);
            return found is not null;
        });
        return found;
    }

    /// <summary>A picture in a format Relay can draw: JPEG, PNG or a Windows bitmap. Metafiles are left out.</summary>
    private static byte[]? Image(int kind, int instance, ReadOnlySpan<byte> held)
    {
        // One or two checksums come first, and a byte.
        int skip = (instance & 1) == 1 ? 33 : 17;
        if (kind is not (0xF01D or 0xF01E or 0xF01F or 0xF02A) || held.Length <= skip) return null;
        held = held[skip..];
        if (kind != 0xF01F) return held.ToArray();
        if (held.Length < 40 || Long(held, 0) is < 40 or > 200) return null;
        // A bitmap inside a document lacks the start that a file has.
        int bits = Short(held, 14), colors = Long(held, 32);
        int table = bits <= 8 ? (colors is > 0 and <= 256 ? colors : 1 << bits) * 4 : Long(held, 16) == 3 && Long(held, 0) == 40 ? 12 : 0;
        var file = new byte[14 + held.Length];
        "BM"u8.CopyTo(file);
        BinaryPrimitives.WriteInt32LittleEndian(file.AsSpan(2), file.Length);
        BinaryPrimitives.WriteInt32LittleEndian(file.AsSpan(10), 14 + Long(held, 0) + table);
        held.CopyTo(file.AsSpan(14));
        return file;
    }

    /// <summary>The pictures that text flows around. They're drawn where they're anchored, as in a .docx.</summary>
    private void ReadDrawings()
    {
        var places = Table(40);
        var all = Table(50);
        if (places.Length < 4 || all.Length < 8) return;
        var images = new List<byte[]?>();
        var shapes = new Dictionary<int, int>();
        int size = Long(all, 4);
        if (size < 0 || size > all.Length - 8) return;
        Records(all.Slice(8, size), (kind, _, held) =>
        {
            if (kind != 0xF001) return false;
            Records(held, (inner, instance, image) =>
            {
                byte[]? found = null;
                if (inner == 0xF007 && image.Length >= 36)
                {
                    // It's here, or somewhere in the main part.
                    int at = Long(image, 28);
                    found = image.Length > 36 + image[33] ? FirstImage(image[(36 + image[33])..], 1) : at >= 0 && at < main.Length && Long(image, 24) > 0 ? FirstImage(main.AsSpan(at), 1) : null;
                }
                else found = Image(inner, instance, image);
                images.Add(found);
                return false;
            });
            return true;
        });
        void Shapes(ReadOnlySpan<byte> from, int depth)
        {
            int id = 0;
            Records(from, (kind, instance, held) =>
            {
                if (kind is 0xF002 or 0xF003 or 0xF004 && depth < Deepest) Shapes(held, depth + 1);
                else if (kind == 0xF00A && held.Length >= 8) id = Long(held, 0);
                else if (kind == 0xF00B)
                    for (int i = 0; i < instance && (i + 1) * 6 <= held.Length; i++)
                        if ((Short(held, i * 6) & 0x3FFF) == 0x0104) shapes[id] = Long(held, i * 6 + 2);
                return false;
            });
        }
        // Each part of the document has its drawings after a byte that says which part it is.
        for (int at = 8 + size; at + 9 <= all.Length;)
        {
            int long_ = Long(all, at + 5);
            if (long_ < 0 || long_ > all.Length - at - 9) break;
            Shapes(all.Slice(at + 1, 8 + long_), 0);
            at += 9 + long_;
        }
        int count = (places.Length - 4) / 30;
        for (int i = 0; i < count; i++)
        {
            var place = places.Slice((count + 1) * 4 + i * 26, 26);
            double width = (Long(place, 12) - Long(place, 4)) / 20.0, height = (Long(place, 16) - Long(place, 8)) / 20.0;
            if (width > 0 && height > 0 && shapes.TryGetValue(Long(place, 0), out int image) && images.ElementAtOrDefault(image - 1) is { } found) floating[Long(places, i * 4)] = new(found, width, height, plain);
        }
    }
}
