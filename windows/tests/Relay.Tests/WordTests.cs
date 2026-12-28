using System.IO.Compression;
using Avalonia.Headless.XUnit;
using Avalonia.Media.Imaging;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

public sealed class WordTests
{
    private const string Ns = "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"";

    internal static byte[] Docx(string body, string? styles = null, string? numbering = null)
    {
        var memory = new MemoryStream();
        using (var zip = new ZipArchive(memory, ZipArchiveMode.Create, true))
        {
            void Add(string path, string text)
            {
                using var writer = new StreamWriter(zip.CreateEntry(path).Open());
                writer.Write(text);
            }
            Add("word/document.xml", $"<w:document {Ns}><w:body>{body}</w:body></w:document>");
            if (styles is not null) Add("word/styles.xml", $"<w:styles {Ns}>{styles}</w:styles>");
            if (numbering is not null) Add("word/numbering.xml", $"<w:numbering {Ns}>{numbering}</w:numbering>");
        }
        return memory.ToArray();
    }

    private static string Said(WordBlock block) => string.Concat(((WordParagraph)block).Runs.Select(r => r switch { WordText t => t.Text, WordTab => "\t", _ => "|" }));

    [Fact]
    public void Reads_text_and_the_styles_it_builds_on()
    {
        var word = WordDocument.Read(Docx("""
            <w:p><w:pPr><w:pStyle w:val="Title"/><w:spacing w:before="240"/></w:pPr><w:r><w:t>Run </w:t></w:r><w:r><w:rPr><w:b w:val="0"/><w:color w:val="C00000"/></w:rPr><w:t>sheet</w:t></w:r></w:p>
            <w:p><w:ins><w:r><w:t>new</w:t></w:r></w:ins><w:del><w:r><w:delText>old</w:delText></w:r></w:del><w:r><w:rPr><w:vanish/></w:rPr><w:t>secret</w:t></w:r></w:p>
            <w:sectPr><w:pgSz w:w="15840" w:h="12240"/><w:pgMar w:left="720" w:top="720" w:right="720" w:bottom="720"/></w:sectPr>
            """, """
            <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri"/><w:sz w:val="22"/></w:rPr></w:rPrDefault></w:docDefaults>
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"/>
            <w:style w:type="paragraph" w:styleId="Title"><w:basedOn w:val="Big"/><w:rPr><w:b/></w:rPr></w:style>
            <w:style w:type="paragraph" w:styleId="Big"><w:rPr><w:sz w:val="56"/></w:rPr><w:pPr><w:jc w:val="center"/></w:pPr></w:style>
            """));
        Assert.Equal((792, 612, 36), (word.Width, word.Height, word.Left));
        var title = (WordParagraph)word.Blocks[0];
        Assert.Equal(("center", 12), (title.Style.Align, title.Style.Before));
        Assert.Equal([new WordText("Run ", new("Calibri", 28, Bold: true)), new WordText("sheet", new("Calibri", 28, Color: "C00000"))], title.Runs);
        Assert.Equal("new", Said(word.Blocks[1]));
    }

    [Fact]
    public void Numbers_lists_and_merges_table_cells()
    {
        string Item(int level, string text) => $"""<w:p><w:pPr><w:numPr><w:ilvl w:val="{level}"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>{text}</w:t></w:r></w:p>""";
        string Cell(string text, string more = "") => $"<w:tc><w:tcPr>{more}</w:tcPr><w:p><w:r><w:t>{text}</w:t></w:r></w:p></w:tc>";
        var word = WordDocument.Read(Docx(Item(0, "a") + Item(1, "b") + Item(1, "c") + Item(0, "d") + Item(1, "e") + $"""
            <w:tbl><w:tblPr><w:tblBorders><w:top w:val="single"/></w:tblBorders></w:tblPr><w:tblGrid><w:gridCol w:w="1440"/><w:gridCol w:w="2880"/></w:tblGrid>
            <w:tr>{Cell("wide", "<w:gridSpan w:val=\"2\"/>")}</w:tr><w:tr>{Cell("", "<w:vMerge/>")}{Cell("x", "<w:shd w:fill=\"FFEE00\"/>")}</w:tr></w:tbl>
            """, null, """
            <w:abstractNum w:abstractNumId="7"><w:lvl w:ilvl="0"><w:start w:val="3"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/></w:lvl>
            <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerRoman"/><w:lvlText w:val="%1.%2)"/></w:lvl></w:abstractNum>
            <w:num w:numId="1"><w:abstractNumId w:val="7"/></w:num>
            """));
        Assert.Equal(["3.\ta", "3.i)\tb", "3.ii)\tc", "4.\td", "4.i)\te"], word.Blocks.Take(5).Select(Said));
        var table = (WordTable)word.Blocks[5];
        Assert.Equal([72, 144], table.Columns);
        Assert.Equal((2, true, false), (table.Rows[0][0].Span, table.Rows[0][0].Top, table.Rows[0][0].Left));
        Assert.True(table.Rows[1][0].Continues);
        Assert.Equal("FFEE00", table.Rows[1][1].Fill);
    }

    /// <summary>A document LibreOffice saved as Word 97, with a bit of everything Relay draws.</summary>
    internal static byte[] OldDoc() => File.ReadAllBytes(Path.Combine(MadeOnWindows.RepositoryRoot(), "windows", "tests", "Relay.Tests", "Fixtures", "old-word.doc"));

    [Fact]
    public void Reads_an_older_doc()
    {
        var word = WordDocument.Read(OldDoc());
        // The last section's page: letter paper on its side.
        Assert.Equal((792, 612, 36, 90), (word.Width, word.Height, word.Left, word.Right));
        Assert.Equal(["Sunday run sheet", "Plain, bold and italic red marked H2O “quotes” – naïve 日本語 CAPS", "Centered 1.5", "Left\tRight", "•\tDoors", "•\tBand", "1.\tFirst", "2.\tSecond", "Before | after", "Page two|", "Third page", "Page 3", "Beside |"],
            word.Blocks.OfType<WordParagraph>().Select(Said));
        var paragraphs = word.Blocks.OfType<WordParagraph>().ToList();
        Assert.Equal(26, paragraphs[0].Text.Size);
        WordStyle Look(string text) => paragraphs[1].Runs.OfType<WordText>().Single(r => r.Text.Contains(text)).Style;
        Assert.Equal((true, true, "C00000", "FFFF00", "subscript"), (Look("bold").Bold, Look("italic").Italic, Look("italic").Color, Look("marked").Highlight, Look("2").Raised));
        Assert.Equal(("center", 1.5, 18), (paragraphs[2].Style.Align, paragraphs[2].Style.Line, paragraphs[2].Style.After));
        Assert.Equal([new WordTabStop(360, "right")], paragraphs[3].Style.Tabs);
        Assert.Equal((18, -18), (paragraphs[4].Style.Left, paragraphs[4].Style.First));
        Assert.True(paragraphs[9].Style.PageBreakBefore);
        var pictures = paragraphs.SelectMany(p => p.Runs).OfType<WordPicture>().ToList();
        Assert.Equal([72, 144], pictures.Select(p => Math.Round(p.Width)));
        Assert.All(pictures, p => Assert.Equal([0x89, (byte)'P', (byte)'N', (byte)'G'], p.Data[..4]));

        var table = word.Blocks.OfType<WordTable>().Single();
        Assert.Equal([144, 144, 144], table.Columns);
        Assert.Equal([[2, 1], [1, 1, 1], [1, 1, 1]], table.Rows.Select(r => r.Select(c => c.Span).ToArray()));
        Assert.Equal(("FFEE00", true, false), (table.Rows[1][0].Fill, table.Rows[2][2].Continues, table.Rows[1][2].Continues));
        var inside = table.Rows[2][0].Blocks.OfType<WordTable>().Single();
        Assert.Equal(["in1", "in2"], inside.Rows.Single().Select(c => Said(c.Blocks.Single())));
    }

    [Fact]
    public void A_damaged_or_locked_older_doc_only_says_so()
    {
        byte[] whole = OldDoc();
        int main = whole.AsSpan().IndexOf((byte[])[0xEC, 0xA5, 0x01, 0x01]);
        byte[] Changed(int at, byte to)
        {
            var copy = (byte[])whole.Clone();
            copy[at] = to;
            return copy;
        }
        Assert.Contains("password", Assert.Throws<InvalidDataException>(() => WordDocument.Read(Changed(main + 0x0B, 0x13))).Message);
        Assert.IsType<NotSupportedException>(Assert.Throws<InvalidDataException>(() => WordDocument.Read(Changed(main, 0xDC))).InnerException);
        // Whatever is wrong with the file, it's either read or refused, and soon.
        var random = new Random(7);
        var started = System.Diagnostics.Stopwatch.StartNew();
        for (int i = 0; i < 1500; i++)
        {
            var copy = i % 5 == 0 ? whole[..random.Next(whole.Length)] : (byte[])whole.Clone();
            for (int n = 0; n < 1 + i % 40 && copy.Length > 0; n++) copy[random.Next(copy.Length)] = random.Next(3) switch { 0 => 0xFF, 1 => 0, _ => (byte)random.Next(256) };
            try { WordDocument.Read(copy); }
            catch (InvalidDataException) { }
        }
        Assert.True(started.Elapsed < TimeSpan.FromSeconds(60));
    }

    [Fact]
    public void Says_when_it_is_not_a_Word_document()
    {
        Assert.Throws<InvalidDataException>(() => WordDocument.Read([1, 2, 3]));
        Assert.Throws<InvalidDataException>(() => WordDocument.Read(Docx("<w:p>")));
        // Nothing outside the file is read because the file says so.
        var memory = new MemoryStream();
        using (var zip = new ZipArchive(memory, ZipArchiveMode.Create, true))
        using (var writer = new StreamWriter(zip.CreateEntry("word/document.xml").Open()))
            writer.Write("<!DOCTYPE x [<!ENTITY a \"b\">]><x>&a;</x>");
        Assert.Throws<InvalidDataException>(() => WordDocument.Read(memory.ToArray()));
    }

    [AvaloniaFact]
    public async Task Becomes_a_PDF_with_its_pages()
    {
        string Line(string text) => $"<w:p><w:r><w:t>{text}</w:t></w:r></w:p>";
        string folder = Directory.CreateTempSubdirectory().FullName, source = Path.Combine(folder, "Run sheet.docx");
        string row = $"<w:tr><w:tc>{string.Concat(Enumerable.Range(0, 150).Select(i => Line($"Cell {i}")))}</w:tc></w:tr>";
        await File.WriteAllBytesAsync(source, Docx($"{Line("One")}<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>{Line("Two")}<w:p><w:pPr><w:pageBreakBefore/></w:pPr></w:p><w:tbl>{row}</w:tbl>"), TestContext.Current.CancellationToken);
        try
        {
            var got = await Documents.Import(source, folder);
            // Two short pages, and a table row that starts on the third and goes on.
            Assert.Equal(("Run sheet.docx", 5), (got.Name, got.Pages));
            Assert.EndsWith(".pdf", got.Path);
            Assert.NotNull(got.Picture);
            string older = Path.Combine(folder, "Older.doc");
            File.WriteAllBytes(older, OldDoc());
            Assert.Equal(("Older.doc", 3), (await Documents.Import(older, folder)) is var old ? (old.Name, old.Pages) : default);
            File.WriteAllBytes(source, [0xD0, 0xCF, 0x11, 0xE0]);
            Assert.Contains("password", (await Assert.ThrowsAsync<IOException>(() => Documents.Import(source, folder))).Message);
        }
        finally { Directory.Delete(folder, true); }
    }

    [AvaloniaFact]
    public async Task HEIC_photos_go_through_Windows()
    {
        string folder = Directory.CreateTempSubdirectory().FullName, photo = Path.Combine(folder, "Sam Lee.HEIC");
        byte[] heic = [0, 0, 0, 24, .. "ftypheic"u8, 0, 0, 0, 0];
        await File.WriteAllBytesAsync(photo, heic, TestContext.Current.CancellationToken);
        var before = Pictures.ReadHeic;
        try
        {
            Pictures.ReadHeic = (_, _) => Task.FromResult<Bitmap?>(null);
            Assert.Equal(Pictures.NeedsHevc, (await Assert.ThrowsAsync<IOException>(() => ImageImport.Import(photo, folder))).Message);
            byte[] picture = Documents.Snapshot(PeopleTests.TwoPages(), 0)!;
            Pictures.ReadHeic = (data, _) => Task.FromResult<Bitmap?>(data.SequenceEqual(heic) ? new Bitmap(new MemoryStream(picture)) : null);
            Assert.EndsWith(".png", await ImageImport.Import(photo, folder));

            var loaded = new TaskCompletionSource();
            var people = new PeoplePhotos(new AppSettings { PersonImagesFolder = folder }) { Loaded = loaded.SetResult };
            // It opens while the tile shows initials, and the tile is drawn again once it's there.
            Assert.Null(people.Find("Sam Lee"));
            await loaded.Task.WaitAsync(TimeSpan.FromSeconds(10), TestContext.Current.CancellationToken);
            Assert.NotNull(people.Find("Sam Lee"));
        }
        finally
        {
            Pictures.ReadHeic = before;
            Directory.Delete(folder, true);
        }
    }
}
