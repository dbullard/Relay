using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Media.TextFormatting;
using Avalonia.Skia.Helpers;
using Avalonia.Threading;
using Relay.Core;
using SkiaSharp;

namespace Relay.Desktop;

/// <summary>
/// Lays a Word document out on pages and makes a PDF of it, which is how the Mac shows one too. It follows the
/// document's text, but not every setting Word has, so lines and pages can end in other places than in Word.
/// </summary>
internal static class WordPages
{
    private const int MostPages = 500;
    private const double DefaultTab = 36;

    /// <exception cref="InvalidDataException">It isn't a Word document.</exception>
    public static async Task<byte[]> Pdf(byte[] file)
    {
        var document = WordDocument.Read(file);
        // Text is laid out where the rest of the app's is.
        return await Dispatcher.UIThread.InvokeAsync(() => Draw(document));
    }

    private static async Task<byte[]> Draw(WordDocument document)
    {
        var pages = Paginate(document);
        using var stream = new MemoryStream();
        using (var pdf = SKDocument.CreatePdf(stream))
        {
            foreach (var pieces in pages)
            {
                var page = new Page(pieces);
                var area = new Rect(0, 0, document.Width, document.Height);
                page.Measure(area.Size);
                page.Arrange(area);
                await DrawingContextHelper.RenderAsync(pdf.BeginPage((float)document.Width, (float)document.Height), page, area, new(96, 96));
                pdf.EndPage();
            }
            pdf.Close();
        }
        return stream.ToArray();
    }

    private sealed class Page(List<Piece> pieces) : Control
    {
        public override void Render(DrawingContext context)
        {
            foreach (var piece in pieces) piece.Draw(context, new(piece.X, piece.Y));
        }
    }

    /// <summary>A line, a picture or a table row, and where it goes on its page.</summary>
    private sealed record Piece(double Height, Action<DrawingContext, Point> Draw, bool StartsPage = false, bool IsGap = false)
    {
        public double X { get; init; }
        public double Y { get; init; }
    }

    private static List<List<Piece>> Paginate(WordDocument document)
    {
        double width = Math.Max(36, document.Width - document.Left - document.Right), height = Math.Max(36, document.Height - document.Top - document.Bottom);
        List<List<Piece>> pages = [[]];
        double y = 0;
        void Next()
        {
            pages.Add([]);
            y = 0;
        }
        foreach (var piece in Lay(document.Blocks, width, height))
        {
            if (piece.StartsPage && pages[^1].Count > 0) Next();
            // Space between paragraphs isn't kept at the top of a page.
            if (piece.IsGap && y == 0 && pages.Count > 1) continue;
            if (!piece.IsGap && y > 0 && y + piece.Height > height + 0.5) Next();
            if (pages.Count > MostPages) break;
            if (!piece.IsGap || piece.StartsPage) pages[^1].Add(piece with { X = document.Left, Y = document.Top + y });
            y += piece.Height;
        }
        if (pages.Count > 1 && pages[^1].Count == 0) pages.RemoveAt(pages.Count - 1);
        return pages;
    }

    private static readonly Action<DrawingContext, Point> Nothing = (_, _) => { };

    private static List<Piece> Lay(IReadOnlyList<WordBlock> blocks, double width, double pageHeight)
    {
        var pieces = new List<Piece>();
        for (int i = 0; i < blocks.Count; i++)
        {
            if (blocks[i] is WordTable table)
            {
                Rows(table, width, pageHeight, pieces);
                continue;
            }
            if (blocks[i] is not WordParagraph p) continue;
            bool Same(int at) => p.Style.Contextual && blocks.ElementAtOrDefault(at) is WordParagraph other && other.StyleId == p.StyleId;
            if (p.Style.PageBreakBefore) pieces.Add(new(0, Nothing, true, true));
            // The larger of the space after one paragraph and before the next, not both.
            double before = Same(i - 1) ? 0 : p.Style.Before - (pieces is [.., { IsGap: true } gap] ? gap.Height : 0);
            if (before > 0) pieces.Add(new(before, Nothing, IsGap: true));
            Lines(p, width, pageHeight, pieces);
            if (p.Style.After > 0 && !Same(i + 1)) pieces.Add(new(p.Style.After, Nothing, IsGap: true));
        }
        return pieces;
    }

    // Paragraphs

    private static IBrush? Paint(string? color) => color is null ? null : new SolidColorBrush(Color.Parse("#" + color));

    private static GenericTextRunProperties Look(WordStyle s)
    {
        var family = new FontFamily(string.Concat(s.Font.Where(c => c is not (',' or '#' or '/' or ':'))) is { Length: > 0 } name ? name : "Times New Roman");
        TextDecorationCollection? lines = null;
        if (s.Underline || s.Strike)
        {
            lines = [];
            if (s.Underline) lines.AddRange(TextDecorations.Underline);
            if (s.Strike) lines.AddRange(TextDecorations.Strikethrough);
        }
        return new(new Typeface(family, s.Italic ? FontStyle.Italic : FontStyle.Normal, s.Bold ? FontWeight.Bold : FontWeight.Normal), s.Raised is null ? s.Size : s.Size * 0.65,
            lines, Paint(s.Color) ?? Brushes.Black, Paint(s.Highlight), s.Raised switch { "superscript" => BaselineAlignment.Superscript, "subscript" => BaselineAlignment.Subscript, _ => BaselineAlignment.Baseline });
    }

    /// <summary>Room for a tab, or a picture, in a line of text.</summary>
    private sealed class Block(double width, double height, TextRunProperties look, Bitmap? picture = null) : DrawableTextRun
    {
        public override Size Size => new(width, height);
        public override double Baseline => height;
        public override TextRunProperties Properties => look;
        public override void Draw(DrawingContext context, Point origin)
        {
            if (picture is not null) context.DrawImage(picture, new Rect(origin, Size));
        }
    }

    private sealed class Source(IReadOnlyList<TextRun> runs) : ITextSource
    {
        public TextRun GetTextRun(int index)
        {
            foreach (var run in runs)
            {
                if (index < run.Length) return index > 0 && run is TextCharacters words ? new TextCharacters(words.Text[index..], words.Properties!) : run;
                index -= run.Length;
            }
            return new TextEndOfParagraph();
        }
    }

    private static void Lines(WordParagraph p, double width, double pageHeight, List<Piece> pieces)
    {
        // A page break ends the lines before it. What follows starts the next page.
        var part = new List<WordRun>();
        bool starts = false, first = true;
        foreach (var run in p.Runs.Append(null))
        {
            if (run is not (null or WordPageBreak))
            {
                part.Add(run);
                continue;
            }
            // A break at the end of a paragraph leaves no empty line behind on the next page.
            if (part.Count > 0 || first && run is null && !starts) Set(p, part, first, width, pageHeight, pieces, starts);
            else if (starts) pieces.Add(new(0, Nothing, true, true));
            if (part.Count > 0) first = false;
            starts = run is not null;
            if (run is null) break;
            part = [];
        }
    }

    private static void Set(WordParagraph p, List<WordRun> parts, bool first, double width, double pageHeight, List<Piece> pieces, bool startsPage)
    {
        var style = p.Style;
        double left = Math.Clamp(style.Left, 0, width * 0.8), indent = first ? Math.Clamp(style.First, -left, width * 0.8 - left) : 0;
        double room = Math.Max(18, width - left - Math.Max(0, style.Right));
        var plain = Look(p.Text);
        var formatter = TextFormatter.Current;
        var align = style.Align switch { "center" => TextAlignment.Center, "right" => TextAlignment.Right, "justify" => TextAlignment.Justify, _ => TextAlignment.Left };

        double Wide(List<TextRun> these)
        {
            if (these.Count == 0) return 0;
            using var line = formatter.FormatLine(new Source(these), 0, double.PositiveInfinity, new GenericTextParagraphProperties(plain, TextAlignment.Left, TextWrapping.NoWrap));
            return line?.WidthIncludingTrailingWhitespace ?? 0;
        }

        // Tabs are as wide as it takes to reach their stop, so what's before and after each one is measured first.
        var stretches = new List<List<TextRun>> { new() };
        var tabs = new List<TextRunProperties>();
        foreach (var run in parts)
        {
            if (run is WordTab tab)
            {
                tabs.Add(Look(tab.Style));
                stretches.Add([]);
            }
            else if (run is WordText words) stretches[^1].Add(new TextCharacters(words.Text, Look(words.Style)));
            else if (run is WordPicture picture)
            {
                double scale = Math.Min(1, Math.Min(room / picture.Width, pageHeight / picture.Height));
                Bitmap? image = Decode(picture.Data);
                if (image is not null) stretches[^1].Add(new Block(picture.Width * scale, picture.Height * scale, plain, image));
            }
        }
        var runs = new List<TextRun>(stretches[0]);
        double at = left + indent + Wide(stretches[0]);
        for (int i = 0; i < tabs.Count; i++)
        {
            double next = Wide(stretches[i + 1]);
            // The left indent is a stop too, which is what puts a list's text beside its bullet.
            var stop = style.Tabs.Append(new WordTabStop(indent < 0 ? left : -1, "left")).Where(t => t.At > at + 0.5).OrderBy(t => t.At).Select(t => (WordTabStop?)t).FirstOrDefault()
                ?? new WordTabStop((Math.Floor((at + 0.5) / DefaultTab) + 1) * DefaultTab, "left");
            double to = stop.Kind switch { "right" => stop.At - next, "center" => stop.At - next / 2, _ => stop.At };
            double gap = Math.Clamp(to - at, 1, room);
            runs.Add(new Block(gap, 0.01, tabs[i]));
            runs.AddRange(stretches[i + 1]);
            at += gap + next;
            // Past the end the text goes on to another line, so stops count from there.
            if (at > left + room) at = left + (at - left) % room;
        }

        var source = new Source(runs);
        int length = runs.Sum(r => r.Length), from = 0;
        TextLineBreak? carried = null;
        bool begins = true;
        do
        {
            double shift = begins ? indent : 0;
            var line = formatter.FormatLine(source, from, room - shift, new GenericTextParagraphProperties(plain, align, TextWrapping.Wrap), carried);
            if (line is null) break;
            double tall = style.LineRule switch { "exact" => style.Line, "atLeast" => Math.Max(style.Line, line.Height), _ => line.Height * style.Line };
            double x = left + shift, down = Math.Max(0, tall - line.Height), fill = left;
            var paint = Paint(style.Fill);
            pieces.Add(new(tall, (context, origin) =>
            {
                if (paint is not null) context.FillRectangle(paint, new Rect(origin.X + fill, origin.Y, room, tall + 0.5));
                line.Draw(context, new(origin.X + x, origin.Y + down));
            }, startsPage && begins));
            begins = false;
            if (line.Length == 0) break;
            from += line.Length;
            carried = line.TextLineBreak;
        }
        while (from < length);
    }

    private static Bitmap? Decode(byte[] data)
    {
        try { return new Bitmap(new MemoryStream(data)); }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException) { return null; }
    }

    // Tables

    private const double PadAcross = 5.4;
    private static readonly IPen Rule = new Pen(Brushes.Black, 0.5).ToImmutable();

    private static void Rows(WordTable table, double width, double pageHeight, List<Piece> pieces)
    {
        double all = table.Columns.Sum(), scale = Math.Min(1, width / Math.Max(1, all));
        var columns = table.Columns.Select(c => c * scale).ToList();
        foreach (var row in table.Rows)
        {
            var cells = new List<(WordCell Cell, double X, double Width, Queue<Piece> Pieces)>();
            int column = 0;
            foreach (var cell in row)
            {
                double x = columns.Take(column).Sum(), across = columns.Skip(column).Take(cell.Span).Sum();
                column += cell.Span;
                if (across > 0) cells.Add((cell, x, across, new(Lay(cell.Blocks, Math.Max(12, across - PadAcross * 2), pageHeight))));
            }
            // A row taller than a page is cut into slices, which fill this page and go on over the next ones.
            double most = cells.Any(c => c.Pieces.Sum(p => p.Height) > pageHeight) ? pageHeight / 10 : pageHeight;
            for (bool more = true, begins = true; more; begins = false)
            {
                var placed = new List<(Piece Piece, double X, double Y)>();
                double tallest = 0;
                foreach (var (_, x, _, waiting) in cells)
                {
                    double y = 0;
                    while (waiting.TryPeek(out var piece) && (y == 0 || y + piece.Height <= most))
                    {
                        placed.Add((waiting.Dequeue(), x + PadAcross, y));
                        y += piece.Height;
                    }
                    tallest = Math.Max(tallest, y);
                }
                more = cells.Any(c => c.Pieces.Count > 0);
                bool starts = begins, ends = !more;
                double height = tallest;
                pieces.Add(new(height, (context, origin) =>
                {
                    foreach (var (cell, x, across, _) in cells)
                    {
                        var area = new Rect(origin.X + x, origin.Y, across, height);
                        if (Paint(cell.Fill) is { } fill) context.FillRectangle(fill, area);
                        if (cell.Top && starts) context.DrawLine(Rule, area.TopLeft, area.TopRight);
                        if (cell.Bottom && ends) context.DrawLine(Rule, area.BottomLeft, area.BottomRight);
                        if (cell.Left) context.DrawLine(Rule, area.TopLeft, area.BottomLeft);
                        if (cell.Right) context.DrawLine(Rule, area.TopRight, area.BottomRight);
                    }
                    foreach (var (piece, x, y) in placed) piece.Draw(context, new(origin.X + x, origin.Y + y));
                }));
            }
        }
    }
}
