using System.Globalization;
using System.IO.Compression;
using System.Xml;
using System.Xml.Linq;

namespace Relay.Core;

/// <summary>How some words in a Word document look. Sizes are in points.</summary>
public sealed record WordStyle(
    string Font, double Size, bool Bold = false, bool Italic = false, bool Underline = false, bool Strike = false, bool Caps = false,
    string? Color = null, string? Highlight = null, string? Raised = null, bool Hidden = false);

public abstract record WordRun(WordStyle Style);
public sealed record WordText(string Text, WordStyle Style) : WordRun(Style);
public sealed record WordTab(WordStyle Style) : WordRun(Style);
public sealed record WordPicture(byte[] Data, double Width, double Height, WordStyle Style) : WordRun(Style);
public sealed record WordPageBreak(WordStyle Style) : WordRun(Style);

/// <summary>Where a tab goes: <paramref name="Kind"/> is left, center or right.</summary>
public readonly record struct WordTabStop(double At, string Kind);

/// <summary>How a paragraph is set. A line spacing of 1.5 is one and a half lines, unless it's exact, in points.</summary>
public sealed record WordParagraphStyle(
    string Align = "left", double Left = 0, double Right = 0, double First = 0, double Before = 0, double After = 0,
    double Line = 1, string LineRule = "auto", bool PageBreakBefore = false, bool Contextual = false, string? Fill = null, string? List = null, int Level = 0)
{
    public IReadOnlyList<WordTabStop> Tabs { get; init; } = [];
}

public abstract record WordBlock;
public sealed record WordParagraph(string StyleId, WordParagraphStyle Style, WordStyle Text, IReadOnlyList<WordRun> Runs) : WordBlock;
public sealed record WordCell(IReadOnlyList<WordBlock> Blocks, int Span, string? Fill, bool Continues, bool Top, bool Left, bool Bottom, bool Right);
public sealed record WordTable(IReadOnlyList<double> Columns, IReadOnlyList<IReadOnlyList<WordCell>> Rows) : WordBlock;

/// <summary>
/// What a Word document (.docx, or .doc from Word 97 on) says, for Relay to draw: text and its formatting, lists, tables and pictures.
/// Headers, footers, notes and text boxes are left out, as the Mac leaves them out.
/// </summary>
public sealed record WordDocument(double Width, double Height, double Left, double Top, double Right, double Bottom, IReadOnlyList<WordBlock> Blocks)
{
    /// <exception cref="InvalidDataException">It isn't a Word document, or it's damaged.</exception>
    public static WordDocument Read(byte[] file)
    {
        try
        {
            if (CompoundFile.Is(file)) return new OldWordReader(file).Read();
            using var zip = new ZipArchive(new MemoryStream(file, false), ZipArchiveMode.Read);
            return new WordReader(zip).Read();
        }
        // A damaged older file says to look in places it doesn't have.
        catch (Exception e) when (e is XmlException or FormatException or OverflowException or NotSupportedException or IOException or ArgumentException or IndexOutOfRangeException) { throw new InvalidDataException(e.Message, e); }
    }
}

internal sealed class WordReader
{
    private static readonly XNamespace W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main", Strict = "http://purl.oclc.org/ooxml/wordprocessingml/main";
    private const long MostXml = 64 << 20, MostPicture = 48 << 20;
    private const int Deepest = 24;

    private readonly ZipArchive zip;
    private readonly Dictionary<string, XElement> styles = [];
    private readonly Dictionary<string, string> links = [], fonts = [];
    private readonly Dictionary<string, XElement> numbers = [], abstracts = [];
    private readonly Dictionary<(string, int), int> counts = [];
    private readonly Dictionary<string, byte[]?> pictures = [];
    private readonly string main = "word/document.xml";
    private WordStyle plain = new("Times New Roman", 10);
    private WordParagraphStyle paragraph = new();
    private string? usual;

    public WordReader(ZipArchive zip)
    {
        this.zip = zip;
        if (Xml("_rels/.rels") is { } root && root.Elements().FirstOrDefault(r => ((string?)r.Attribute("Type"))?.EndsWith("/officeDocument") == true)?.Attribute("Target")?.Value is { } target)
            main = target.TrimStart('/');
    }

    /// <summary>One of the parts, with every element in the same namespace, whichever kind of Word file it is.</summary>
    private XElement? Xml(string path)
    {
        if (zip.GetEntry(path) is not { } entry) return null;
        if (entry.Length > MostXml) throw new InvalidDataException("Too large.");
        using var stream = entry.Open();
        using var reader = XmlReader.Create(new Limited(stream, MostXml), new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, XmlResolver = null });
        var root = XElement.Load(reader, LoadOptions.PreserveWhitespace);
        foreach (var e in root.DescendantsAndSelf().Where(e => e.Name.Namespace == Strict || e.Attributes().Any(a => a.Name.Namespace == Strict)))
        {
            var attributes = e.Attributes().Where(a => a.Name.Namespace == Strict).ToList();
            foreach (var a in attributes)
            {
                e.SetAttributeValue(a.Name, null);
                e.SetAttributeValue(W + a.Name.LocalName, a.Value);
            }
            if (e.Name.Namespace == Strict) e.Name = W + e.Name.LocalName;
        }
        return root;
    }

    /// <summary>Stops at a size, whatever the file says about itself.</summary>
    private sealed class Limited(Stream from, long most) : Stream
    {
        private long left = most;
        public override int Read(byte[] buffer, int offset, int count)
        {
            int read = from.Read(buffer, offset, count);
            return (left -= read) < 0 ? throw new InvalidDataException("Too large.") : read;
        }
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }

    private string Beside(string part) => $"{main[..(main.LastIndexOf('/') + 1)]}{part}";
    private static string? Val(XElement? e, string name = "val") => (string?)e?.Attribute(W + name);
    private static double? Number(string? text) => double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out double n) && Math.Abs(n) < 1e6 ? n : null;
    /// <summary>Word measures in twentieths of a point. Newer files may say "12pt" instead.</summary>
    private static double? Points(XElement? e, string name)
    {
        string? text = Val(e, name);
        return text?.EndsWith("pt") == true ? Number(text[..^2]) : Number(text) / 20;
    }
    private static bool? On(XElement? e) => e is null ? null : Val(e) is not ("0" or "false" or "off" or "none");
    private static string? Hex(string? color) => color is { Length: 6 } && color.All(char.IsAsciiHexDigit) ? color.ToUpperInvariant() : null;

    public WordDocument Read()
    {
        var body = Xml(main)?.Element(W + "body") ?? throw new InvalidDataException("Not a Word document.");
        string name = main[(main.LastIndexOf('/') + 1)..];
        foreach (var r in Xml(Beside($"_rels/{name}.rels"))?.Elements() ?? [])
            if ((string?)r.Attribute("Id") is { } id && (string?)r.Attribute("Target") is { } target && (string?)r.Attribute("TargetMode") != "External")
                links[id] = target.StartsWith('/') ? target[1..] : Beside(target);
        ReadFonts();
        ReadStyles();
        ReadNumbers();
        var blocks = Blocks(body, 0);
        var section = body.Elements(W + "sectPr").LastOrDefault();
        XElement? size = section?.Element(W + "pgSz"), margins = section?.Element(W + "pgMar");
        double width = Math.Clamp(Points(size, "w") ?? 612, 72, 3000), height = Math.Clamp(Points(size, "h") ?? 792, 72, 3000);
        double Margin(string side, double most) => Math.Clamp(Math.Abs(Points(margins, side) ?? 72), 0, most * 0.4);
        return new(width, height, Margin("left", width), Margin("top", height), Margin("right", width), Margin("bottom", height), blocks);
    }

    private void ReadFonts()
    {
        if (Xml(Beside("theme/theme1.xml")) is not { } theme) return;
        foreach (string kind in new[] { "major", "minor" })
            if ((string?)theme.Descendants().FirstOrDefault(e => e.Name.LocalName == $"{kind}Font")?.Elements().FirstOrDefault(e => e.Name.LocalName == "latin")?.Attribute("typeface") is { Length: > 0 } font)
                fonts[kind] = font;
    }

    private void ReadStyles()
    {
        if (Xml(Beside("styles.xml")) is not { } root) return;
        var defaults = root.Element(W + "docDefaults");
        plain = Apply(plain, defaults?.Element(W + "rPrDefault")?.Element(W + "rPr"));
        paragraph = Apply(paragraph, defaults?.Element(W + "pPrDefault")?.Element(W + "pPr"));
        foreach (var style in root.Elements(W + "style"))
        {
            if (Val(style, "styleId") is not { } id) continue;
            styles[id] = style;
            if (Val(style, "type") == "paragraph" && Val(style, "default") is "1" or "true") usual = id;
        }
    }

    /// <summary>A style after the ones it's based on, so later ones win.</summary>
    private IEnumerable<XElement> Chain(string? id)
    {
        var chain = new List<XElement>();
        for (int i = 0; i < Deepest && id is not null && styles.TryGetValue(id, out var style); i++, id = Val(style.Element(W + "basedOn"))) chain.Insert(0, style);
        return chain;
    }

    private void ReadNumbers()
    {
        if (Xml(Beside("numbering.xml")) is not { } root) return;
        foreach (var a in root.Elements(W + "abstractNum")) if (Val(a, "abstractNumId") is { } id) abstracts[id] = a;
        foreach (var n in root.Elements(W + "num")) if (Val(n, "numId") is { } id) numbers[id] = n;
    }

    private WordStyle Apply(WordStyle s, XElement? p)
    {
        if (p is null) return s;
        if (p.Element(W + "rFonts") is { } f)
        {
            string? theme = Val(f, "asciiTheme") ?? Val(f, "hAnsiTheme");
            string? font = theme is null ? Val(f, "ascii") ?? Val(f, "hAnsi") : fonts.GetValueOrDefault(theme.StartsWith("major") ? "major" : "minor") ?? Val(f, "ascii");
            if (!string.IsNullOrWhiteSpace(font)) s = s with { Font = font };
        }
        string? highlight = Val(p.Element(W + "highlight")) is { } h ? Highlights.GetValueOrDefault(h) ?? "" : Val(p.Element(W + "shd"), "fill") is { } fill ? Hex(fill) ?? "" : null;
        return s with
        {
            Size = Number(Val(p.Element(W + "sz"))) is > 0 and var half ? Math.Clamp(half / 2, 1, 400) : s.Size,
            Bold = On(p.Element(W + "b")) ?? s.Bold, Italic = On(p.Element(W + "i")) ?? s.Italic, Underline = On(p.Element(W + "u")) ?? s.Underline,
            Strike = On(p.Element(W + "strike")) ?? On(p.Element(W + "dstrike")) ?? s.Strike, Caps = On(p.Element(W + "caps")) ?? On(p.Element(W + "smallCaps")) ?? s.Caps,
            Hidden = On(p.Element(W + "vanish")) ?? s.Hidden, Color = p.Element(W + "color") is { } c ? Hex(Val(c)) : s.Color,
            Highlight = highlight is null ? s.Highlight : highlight.Length > 0 ? highlight : null,
            Raised = p.Element(W + "vertAlign") is { } v ? Val(v) is "superscript" or "subscript" ? Val(v) : null : s.Raised,
        };
    }

    private static readonly Dictionary<string, string> Highlights = new()
    {
        ["yellow"] = "FFFF00", ["green"] = "00FF00", ["cyan"] = "00FFFF", ["magenta"] = "FF00FF", ["blue"] = "0000FF", ["red"] = "FF0000", ["darkBlue"] = "000080",
        ["darkCyan"] = "008080", ["darkGreen"] = "008000", ["darkMagenta"] = "800080", ["darkRed"] = "800000", ["darkYellow"] = "808000", ["darkGray"] = "808080",
        ["lightGray"] = "C0C0C0", ["black"] = "000000", ["white"] = "FFFFFF",
    };

    private static WordParagraphStyle Apply(WordParagraphStyle s, XElement? p)
    {
        if (p is null) return s;
        if (p.Element(W + "ind") is { } ind)
        {
            double? hanging = Points(ind, "hanging");
            s = s with
            {
                Left = Points(ind, "left") ?? Points(ind, "start") ?? s.Left, Right = Points(ind, "right") ?? Points(ind, "end") ?? s.Right,
                First = hanging is { } h ? -h : Points(ind, "firstLine") ?? s.First,
            };
        }
        if (p.Element(W + "spacing") is { } spacing)
        {
            string rule = Val(spacing, "lineRule") ?? (Val(spacing, "line") is null ? s.LineRule : "auto");
            double? line = Points(spacing, "line");
            s = s with
            {
                Before = Points(spacing, "before") ?? s.Before, After = Points(spacing, "after") ?? s.After, LineRule = rule,
                Line = line is not > 0 ? s.Line : rule == "auto" ? line.Value / 12 : line.Value,
            };
        }
        if (p.Element(W + "tabs") is { } tabs)
        {
            var stops = s.Tabs.ToList();
            foreach (var tab in tabs.Elements(W + "tab"))
            {
                if (Points(tab, "pos") is not { } at) continue;
                stops.RemoveAll(t => Math.Abs(t.At - at) < 0.5);
                if (Val(tab) is not ("clear" or "bar")) stops.Add(new(at, Val(tab) switch { "center" => "center", "right" or "end" or "decimal" => "right", _ => "left" }));
            }
            s = s with { Tabs = stops.OrderBy(t => t.At).ToList() };
        }
        if (p.Element(W + "numPr") is { } list)
        {
            string? id = Val(list.Element(W + "numId"));
            s = s with { List = id is null ? s.List : id == "0" ? null : id, Level = (int)(Number(Val(list.Element(W + "ilvl"))) ?? s.Level) };
        }
        return s with
        {
            Align = Val(p.Element(W + "jc")) switch { "center" => "center", "right" or "end" => "right", "both" or "distribute" => "justify", null => s.Align, _ => "left" },
            PageBreakBefore = On(p.Element(W + "pageBreakBefore")) ?? s.PageBreakBefore, Contextual = On(p.Element(W + "contextualSpacing")) ?? s.Contextual,
            Fill = p.Element(W + "shd") is { } fill ? Hex(Val(fill, "fill")) : s.Fill,
        };
    }

    private List<WordBlock> Blocks(XElement parent, int depth)
    {
        var blocks = new List<WordBlock>();
        if (depth > Deepest) return blocks;
        foreach (var e in parent.Elements())
        {
            if (e.Name == W + "p") blocks.Add(Paragraph(e));
            else if (e.Name == W + "tbl") blocks.Add(Table(e, depth));
            else if (e.Name == W + "sdt" && e.Element(W + "sdtContent") is { } held) blocks.AddRange(Blocks(held, depth + 1));
            else if (e.Name == W + "customXml" || e.Name == W + "ins") blocks.AddRange(Blocks(e, depth + 1));
        }
        return blocks;
    }

    private WordParagraph Paragraph(XElement p)
    {
        var own = p.Element(W + "pPr");
        string? id = Val(own?.Element(W + "pStyle")) ?? usual;
        var (text, style) = (plain, paragraph);
        foreach (var s in Chain(id)) (text, style) = (Apply(text, s.Element(W + "rPr")), Apply(style, s.Element(W + "pPr")));
        var list = Apply(style, own?.Element(W + "numPr") is { } n ? new XElement(W + "pPr", n) : null);
        XElement? level = Level(list.List, list.Level);
        // A list's own indents come after the style's, and what the paragraph says itself comes last.
        style = Apply(Apply(style, level?.Element(W + "pPr")) with { List = list.List, Level = list.Level }, own);
        var runs = new List<WordRun>();
        if (level is not null && Marker(style.List!, style.Level, level) is { Length: > 0 } marker)
        {
            var look = Apply(Apply(text, own?.Element(W + "rPr")) with { Underline = false }, level.Element(W + "rPr"));
            // Symbol fonts have their own codes for bullets.
            if (marker.Any(c => c is >= '\uF000' and <= '\uF0FF'))
                (marker, look) = (string.Concat(marker.Select(c => c switch { '\uF0A7' => '▪', '\uF0D8' => '➢', '\uF0FC' => '✓', >= '\uF000' and <= '\uF0FF' => '•', _ => c })), look with { Font = text.Font });
            runs.Add(new WordText(marker, look));
            string? after = Val(level.Element(W + "suff"));
            if (after == "space") runs.Add(new WordText(" ", look));
            else if (after != "nothing") runs.Add(new WordTab(look));
        }
        Runs(p, text, runs, 0);
        return new(id ?? "", style, Apply(text, own?.Element(W + "rPr")), runs);
    }

    private void Runs(XElement parent, WordStyle text, List<WordRun> runs, int depth)
    {
        if (depth > Deepest) return;
        foreach (var e in parent.Elements())
        {
            if (e.Name.LocalName == "AlternateContent")
            {
                if (e.Elements().FirstOrDefault(c => c.Name.LocalName == "Choice") is { } choice) Runs(choice, text, runs, depth + 1);
            }
            else if (e.Name == W + "r") Run(e, text, runs, depth);
            else if (e.Name == W + "sdt") Runs(e.Element(W + "sdtContent") ?? e, text, runs, depth + 1);
            else if (e.Name == W + "hyperlink" || e.Name == W + "ins" || e.Name == W + "smartTag" || e.Name == W + "fldSimple" || e.Name == W + "customXml" || e.Name == W + "moveTo")
                Runs(e, text, runs, depth + 1);
        }
    }

    private void Run(XElement r, WordStyle text, List<WordRun> runs, int depth)
    {
        var own = r.Element(W + "rPr");
        foreach (var s in Chain(Val(own?.Element(W + "rStyle")))) text = Apply(text, s.Element(W + "rPr"));
        text = Apply(text, own);
        if (text.Hidden) return;
        void Add(string words)
        {
            if (words.Length > 0) runs.Add(new WordText(text.Caps ? words.ToUpper(CultureInfo.CurrentCulture) : words, text));
        }
        foreach (var e in r.Elements())
        {
            if (e.Name.LocalName == "AlternateContent" && e.Elements().FirstOrDefault(c => c.Name.LocalName == "Choice") is { } choice)
            {
                foreach (var drawing in choice.Elements(W + "drawing")) Picture(drawing, text, runs);
                continue;
            }
            if (e.Name.Namespace != W) continue;
            switch (e.Name.LocalName)
            {
                case "t": Add(string.Concat(e.Value.Where(c => c is not ('\r' or '\n' or '\t')))); break;
                case "tab": case "ptab": runs.Add(new WordTab(text)); break;
                case "br" when Val(e, "type") == "page": runs.Add(new WordPageBreak(text)); break;
                case "br": case "cr": Add("\n"); break;
                case "noBreakHyphen": Add("\u2011"); break;
                case "sym": Add(Val(e, "char") is { } code && int.TryParse(code, NumberStyles.HexNumber, null, out int c) ? c is >= 0xF000 and <= 0xF0FF ? "•" : ((char)c).ToString() : ""); break;
                case "drawing": Picture(e, text, runs); break;
                case "pict": OldPicture(e, text, runs); break;
            }
        }
    }

    private byte[]? Bytes(string? link)
    {
        if (link is null || !links.TryGetValue(link, out string? path)) return null;
        if (pictures.TryGetValue(path, out var known)) return known;
        if (zip.GetEntry(path) is not { Length: <= MostPicture } entry) return pictures[path] = null;
        using var stream = entry.Open();
        var memory = new MemoryStream();
        new Limited(stream, MostPicture).CopyTo(memory);
        return pictures[path] = memory.ToArray();
    }

    private void Picture(XElement drawing, WordStyle text, List<WordRun> runs)
    {
        var size = drawing.Descendants().FirstOrDefault(e => e.Name.LocalName == "extent");
        string? link = drawing.Descendants().FirstOrDefault(e => e.Name.LocalName == "blip")?.Attributes().FirstOrDefault(a => a.Name.LocalName == "embed")?.Value;
        // 12,700 of these make a point.
        double? width = Long(size, "cx") / 12700.0, height = Long(size, "cy") / 12700.0;
        if (width > 0 && height > 0 && Bytes(link) is { } data) runs.Add(new WordPicture(data, width.Value, height.Value, text));
        static double? Long(XElement? e, string name) => long.TryParse((string?)e?.Attribute(name), out long n) ? n : null;
    }

    private void OldPicture(XElement pict, WordStyle text, List<WordRun> runs)
    {
        var data = pict.Descendants().FirstOrDefault(e => e.Name.LocalName == "imagedata");
        string? style = (string?)data?.Parent?.Attribute("style");
        double? Of(string name) => style?.Split(';').Select(s => s.Split(':')).FirstOrDefault(s => s.Length == 2 && s[0].Trim() == name)?[1].Trim() is { } v
            ? v.EndsWith("pt") ? Number(v[..^2]) : v.EndsWith("in") ? Number(v[..^2]) * 72 : null : null;
        if (Of("width") is > 0 and var w && Of("height") is > 0 and var h && Bytes(data!.Attributes().FirstOrDefault(a => a.Name.LocalName == "id")?.Value) is { } bytes)
            runs.Add(new WordPicture(bytes, w, h, text));
    }

    // Lists

    private XElement? Level(string? list, int level)
    {
        if (list is null || !numbers.TryGetValue(list, out var number)) return null;
        string at = level.ToString(CultureInfo.InvariantCulture);
        return number.Elements(W + "lvlOverride").FirstOrDefault(o => Val(o, "ilvl") == at)?.Element(W + "lvl")
            ?? abstracts.GetValueOrDefault(Val(number.Element(W + "abstractNumId")) ?? "")?.Elements(W + "lvl").FirstOrDefault(l => Val(l, "ilvl") == at);
    }

    /// <summary>The bullet or number of the next item, counting it.</summary>
    private string Marker(string list, int level, XElement look)
    {
        // Lists that share their definition carry on from each other, unless one starts over.
        var number = numbers[list];
        bool own = number.Elements(W + "lvlOverride").Any(o => o.Element(W + "startOverride") is not null);
        string key = own ? "n" + list : "a" + Val(number.Element(W + "abstractNumId"));
        int Start(int at) => (int)(Number(Val(number.Elements(W + "lvlOverride").FirstOrDefault(o => Val(o, "ilvl") == $"{at}")?.Element(W + "startOverride"))) ?? Number(Val(Level(list, at)?.Element(W + "start"))) ?? 1);
        counts[(key, level)] = counts.TryGetValue((key, level), out int now) ? now + 1 : Start(level);
        foreach (var deeper in counts.Keys.Where(k => k.Item1 == key && k.Item2 > level).ToList()) counts.Remove(deeper);
        string text = Val(look.Element(W + "lvlText")) ?? "";
        for (int at = 0; at <= Math.Min(level, 8); at++)
        {
            string mark = $"%{at + 1}";
            if (text.Contains(mark)) text = text.Replace(mark, Count(counts.TryGetValue((key, at), out int n) ? n : Start(at), Val(Level(list, at)?.Element(W + "numFmt"))));
        }
        return text;
    }

    internal static string Count(int n, string? format)
    {
        switch (format)
        {
            case "none": return "";
            case "decimalZero": return n.ToString("00", CultureInfo.InvariantCulture);
            case "lowerLetter" or "upperLetter" when n > 0:
                string letters = new((char)('a' + (n - 1) % 26), Math.Min((n - 1) / 26 + 1, 20));
                return format == "upperLetter" ? letters.ToUpperInvariant() : letters;
            case "lowerRoman" or "upperRoman" when n is > 0 and < 4000:
                string roman = "";
                foreach (var (value, sign) in new[] { (1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i") })
                    for (; n >= value; n -= value) roman += sign;
                return format == "upperRoman" ? roman.ToUpperInvariant() : roman;
            default: return n.ToString(CultureInfo.InvariantCulture);
        }
    }

    // Tables

    private WordTable Table(XElement table, int depth)
    {
        var own = table.Element(W + "tblPr");
        var chain = Chain(Val(own?.Element(W + "tblStyle"))).Select(s => s.Element(W + "tblPr")).Append(own).ToList();
        bool Edge(params string[] sides) => chain.Select(p => p?.Element(W + "tblBorders")).LastOrDefault(b => b is not null) is { } borders && Drawn(borders, false, sides);
        static bool Drawn(XElement? borders, bool usual, params string[] sides) =>
            sides.Select(s => borders?.Element(W + s)).FirstOrDefault(e => e is not null) is { } side ? Val(side) is not ("nil" or "none") : usual;
        var (top, left, bottom, right, across, down) = (Edge("top"), Edge("left", "start"), Edge("bottom"), Edge("right", "end"), Edge("insideH"), Edge("insideV"));

        // The table's style also sets the text inside it, before each paragraph's own.
        var (text, style) = (plain, paragraph);
        foreach (var s in Chain(Val(own?.Element(W + "tblStyle")))) (plain, paragraph) = (Apply(plain, s.Element(W + "rPr")), Apply(paragraph, s.Element(W + "pPr")));

        var rows = table.Elements().SelectMany(e => e.Name == W + "tr" ? [e] : e.Name == W + "sdt" ? e.Element(W + "sdtContent")?.Elements(W + "tr") ?? [] : Enumerable.Empty<XElement>()).ToList();
        var found = new List<IReadOnlyList<WordCell>>();
        for (int r = 0; r < rows.Count; r++)
        {
            var cells = rows[r].Elements().SelectMany(e => e.Name == W + "tc" ? [e] : e.Name == W + "sdt" ? e.Element(W + "sdtContent")?.Elements(W + "tc") ?? [] : Enumerable.Empty<XElement>()).ToList();
            var line = new List<WordCell>();
            for (int c = 0; c < cells.Count; c++)
            {
                var p = cells[c].Element(W + "tcPr");
                var borders = p?.Element(W + "tcBorders");
                bool continues = p?.Element(W + "vMerge") is { } merge && Val(merge) != "restart";
                line.Add(new(continues ? [] : Blocks(cells[c], depth + 1), (int)Math.Clamp(Number(Val(p?.Element(W + "gridSpan"))) ?? 1, 1, 63), Hex(Val(p?.Element(W + "shd"), "fill")), continues,
                    !continues && Drawn(borders, r == 0 ? top : across, "top"), Drawn(borders, c == 0 ? left : down, "left", "start"),
                    Drawn(borders, r == rows.Count - 1 && bottom, "bottom"), Drawn(borders, c == cells.Count - 1 ? right : false, "right", "end")));
            }
            found.Add(line);
        }
        (plain, paragraph) = (text, style);
        int most = found.Select(r => r.Sum(c => c.Span)).DefaultIfEmpty(1).Max();
        var columns = table.Element(W + "tblGrid")?.Elements(W + "gridCol").Select(g => Math.Max(1, Points(g, "w") ?? 72)).ToList() ?? [];
        while (columns.Count < most) columns.Add(columns.Count > 0 ? columns.Average() : 72);
        return new(columns, found);
    }
}
