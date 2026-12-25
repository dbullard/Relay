using System.IO.Compression;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace Relay.Core;

/// <summary>A table read from a file, to choose columns from.</summary>
public sealed record ImportSheet(string Name, IReadOnlyList<IReadOnlyList<string>> Rows)
{
    public int Width => Rows.Count == 0 ? 0 : Rows.Max(r => r.Count);
}

public static class RosterImport
{
    // An Excel file is a zip, and a small one can unpack to more than the computer has room for.
    private const long Largest = 200L * 1024 * 1024;
    private const string Damaged = "The workbook could not be read.";

    /// <exception cref="DashboardFileException">The message says what's wrong with the file.</exception>
    public static IReadOnlyList<ImportSheet> Read(string path)
    {
        try
        {
            using var file = File.OpenRead(path);
            return System.IO.Path.GetExtension(path).ToLowerInvariant() switch
            {
                ".xlsx" => Workbook(file),
                ".csv" or ".txt" => [new(System.IO.Path.GetFileNameWithoutExtension(path), Text(new StreamReader(file, Encoding.UTF8, true).ReadToEnd()))],
                _ => throw new DashboardFileException("That file type isn't supported. Choose a CSV, text or Excel (.xlsx) file."),
            };
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { throw new DashboardFileException("The selected file could not be read.", e); }
        catch (Exception e) when (e is InvalidDataException or XmlException) { throw new DashboardFileException(Damaged, e); }
    }

    /// <summary>Text with commas, tabs or semicolons between the values. The first line shows which.</summary>
    public static IReadOnlyList<IReadOnlyList<string>> Text(string text)
    {
        string first = text.Split('\n', 2)[0];
        int commas = first.Count(c => c == ','), tabs = first.Count(c => c == '\t'), semicolons = first.Count(c => c == ';');
        char between = tabs > commas && tabs >= semicolons ? '\t' : semicolons > commas ? ';' : ',';
        var rows = new List<IReadOnlyList<string>>();
        var row = new List<string>();
        var field = new StringBuilder();
        bool quoted = false;
        void EndField()
        {
            row.Add(field.ToString());
            field.Clear();
        }
        void EndRow()
        {
            EndField();
            if (row.Count > 1 || row[0].Length > 0) rows.Add(row);
            row = [];
        }
        for (int i = 0; i < text.Length; i++)
        {
            char c = text[i];
            if (quoted)
            {
                if (c != '"') field.Append(c);
                else if (i + 1 < text.Length && text[i + 1] == '"') field.Append(text[++i]);
                else quoted = false;
            }
            else if (c == '"') quoted = true;
            else if (c == between) EndField();
            else if (c is '\n' or '\r')
            {
                if (c == '\r' && i + 1 < text.Length && text[i + 1] == '\n') i++;
                EndRow();
            }
            else field.Append(c);
        }
        if (field.Length > 0 || row.Count > 0) EndRow();
        return rows;
    }

    private static IReadOnlyList<ImportSheet> Workbook(Stream file)
    {
        using var zip = new ZipArchive(file, ZipArchiveMode.Read);
        long left = Largest;
        XElement? Part(string name)
        {
            if (zip.GetEntry(name) is not { } entry) return null;
            // The length in the zip is only a claim, so what is really read counts too.
            if ((left -= entry.Length) < 0) throw new InvalidDataException();
            using var stream = entry.Open();
            using var reader = XmlReader.Create(stream, new XmlReaderSettings { DtdProcessing = DtdProcessing.Prohibit, MaxCharactersInDocument = Largest });
            return XElement.Load(reader);
        }
        static IEnumerable<XElement> All(XElement? root, string name) => root?.Descendants().Where(e => e.Name.LocalName == name) ?? [];
        static string? Attribute(XElement e, string name) => e.Attributes().FirstOrDefault(a => a.Name.LocalName == name)?.Value;
        // Phonetic hints sit beside the text in Japanese files.
        static string Words(XElement e) => string.Concat(All(e, "t").Where(t => t.Parent!.Name.LocalName != "rPh").Select(t => t.Value));

        var links = All(Part("xl/_rels/workbook.xml.rels"), "Relationship").ToLookup(r => Attribute(r, "Id"), r => Attribute(r, "Target"));
        var shared = All(Part("xl/sharedStrings.xml"), "si").Select(Words).ToList();
        var sheets = new List<ImportSheet>();
        foreach (var sheet in All(Part("xl/workbook.xml"), "sheet"))
        {
            // Both kinds of id are called "id"; the one that links to the sheet has a namespace.
            string? link = sheet.Attributes().FirstOrDefault(a => a.Name.LocalName == "id" && a.Name.Namespace != XNamespace.None)?.Value;
            if (links[link].FirstOrDefault() is not { } target) continue;
            if (Part(target.StartsWith('/') ? target[1..] : $"xl/{target}") is not { } body) continue;
            var rows = new List<IReadOnlyList<string>>();
            foreach (var line in All(body, "row"))
            {
                var row = new List<string>();
                foreach (var cell in line.Elements().Where(e => e.Name.LocalName == "c"))
                {
                    int at = Column(Attribute(cell, "r")) ?? row.Count;
                    if (at > 16384) throw new InvalidDataException();
                    while (row.Count <= at) row.Add("");
                    string value = All(cell, "v").FirstOrDefault()?.Value ?? Words(cell);
                    row[at] = Attribute(cell, "t") == "s" && int.TryParse(value, out int index) && index >= 0 && index < shared.Count ? shared[index] : value;
                }
                rows.Add(row);
            }
            sheets.Add(new(Attribute(sheet, "name") ?? $"Sheet {sheets.Count + 1}", rows));
        }
        return sheets.Count > 0 ? sheets : throw new DashboardFileException("No worksheets were found in the workbook.");
    }

    /// <summary>"AB12" is the 28th column, so 27.</summary>
    private static int? Column(string? cell)
    {
        int value = 0;
        foreach (char c in (cell ?? "").TakeWhile(char.IsAsciiLetter).Take(4)) value = value * 26 + char.ToUpperInvariant(c) - 'A' + 1;
        return value > 0 ? value - 1 : null;
    }
}
