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
