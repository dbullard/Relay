using System.Text;
using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.Media;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

public sealed class RichTextTests
{
    /// <summary>Encoded by macOS itself: "Hi " in the system font and white, and "there" bold and red on yellow, underlined and struck through.</summary>
    private static JsonNode FromMac() =>
        JsonNode.Parse(File.ReadAllText(Path.Combine(MadeOnWindows.RepositoryRoot(), "RelayTests", "Fixtures", "rich-text-from-mac.json")))!;

    private static JsonObject Archived(string name, AppleArchive.Item item) => new() { [name] = AppleArchive.Write(item) };
    private static byte[] Numbers(string text) => Encoding.ASCII.GetBytes(text + "\0");
    private static string Hex(RelayColor? color) => color is { } c ? c.ToColor().ToString() : "none";

    [Fact]
    public void Reads_what_the_Mac_saved()
    {
        var rich = RichText.Read(FromMac());
        Assert.Equal("Hi there", rich.Text);
        var (plain, bold) = (rich.Parts[0].Format, rich.Parts[1].Format);
        Assert.Equal(new MacFont(".AppleSystemUIFont", 16), MacFont.From(plain));
        Assert.Equal(new MacFont(".AppleSystemUIFontBold", 16), MacFont.From(bold));
        Assert.Equal((RelayColor.White, new RelayColor(1, 0, 0), new RelayColor(1, 1, 0)),
            (MacFormat.Color(plain)!.Value, MacFormat.Color(bold)!.Value, MacFormat.Color(bold, "NSBackgroundColor")!.Value));
        Assert.Equal((0, 2, false, true, true), (MacFormat.Kerning(plain), MacFormat.Kerning(bold), MacFormat.IsUnderlined(plain), MacFormat.IsUnderlined(bold), MacFormat.IsStruck(bold)));
        var paragraph = AppleArchive.Read(plain.Str("NSParagraphStyle")!)!;
        Assert.Equal((2.0, 4.0), (paragraph["NSAlignment"], paragraph["NSLineSpacing"]));
        // Nothing changed, so nothing is written differently.
        Assert.Equal(FromMac().ToJsonString(), rich.ToJson().ToJsonString());
    }

    [Fact]
    public void Reads_a_table_of_formats()
    {
        var rich = RichText.Read(JsonNode.Parse("""{"attributeTable":[{"NSKern":0},{"NSKern":1}],"runs":["a",0,"b",1,"c",1,"d",0]}"""));
        Assert.Equal(["a", "bc", "d"], rich.Parts.Select(p => p.Text));
        Assert.Equal("""["a",{"NSKern":0},"bc",{"NSKern":1},"d",{"NSKern":0}]""", rich.ToJson().ToJsonString());
        Assert.Equal("\"plain\"", RichText.Read("plain").ToJson().ToJsonString());
        Assert.Equal("", RichText.Read(null).Text);
    }

    [Theory]
    [InlineData("", "hearing", 400, false)]
    [InlineData(".AppleSystemUIFontDemi", "", 600, false)]
    [InlineData(".SFNS-BoldItalic", "", 700, true)]
    [InlineData("HelveticaNeue-Bold", "helveticaneue", 700, false)]
    [InlineData("ArialMT", "arial", 400, false)]
    [InlineData("Arial-BoldItalicMT", "arial", 700, true)]
    [InlineData("TimesNewRomanPS-BoldMT", "timesnewroman", 700, false)]
    [InlineData("CourierNewPSMT", "couriernew", 400, false)]
    [InlineData("Avenir-LightOblique", "avenir", 300, true)]
    [InlineData("AvenirNext-UltraLight", "avenirnext", 200, false)]
    public void Knows_a_face_by_its_name(string name, string family, int weight, bool italic)
    {
        var font = new MacFont(name.Length > 0 ? name : "Hearing", 12);
        Assert.Equal((family, weight, italic), (font.FamilyKey, font.Weight, font.IsItalic));
    }

    [Fact]
    public void Reads_colors_in_the_Macs_other_ways_of_saving_them()
    {
        string Read(params (string, object)[] fields) => Hex(MacFormat.Color(Archived("NSColor", new("NSColor", fields))));
        Assert.Equal("#80ff8040", Read(("NSColorSpace", 2), ("NSRGB", Numbers("1 0.5 0.25 0.5"))));
        // The Mac's older standard color space is lighter than sRGB: the numbers macOS gives for 1, 0.5, 0.25.
        Assert.StartsWith("#ff", Read(("NSColorSpace", 1), ("NSRGB", Numbers("0.9891708493 0.4133731127 0.1949946582"))));
        Assert.Equal("Gray", Read(("NSColorSpace", 3), ("NSWhite", Numbers("0.5"))));
        Assert.Equal("#ffff453a", Read(("NSColorSpace", 6), ("NSCatalogName", "System"), ("NSColorName", "systemRedColor")));
        Assert.Equal("Blue", Read(("NSColorSpace", 6), ("NSColorName", "mine"), ("NSColor", new AppleArchive.Item("NSColor", ("NSColorSpace", 2), ("NSRGB", Numbers("0 0 1"))))));
        Assert.Equal("none", Read(("NSColorSpace", 10)));
        Assert.Null(MacFormat.Color(new() { ["NSColor"] = "AAAA" }));
        Assert.Null(MacFormat.Color(new() { ["NSColor"] = "not base64" }));
    }

    [Fact]
    public void Writes_formatting_it_can_read()
    {
        JsonObject format = [];
        new MacFont("Arial-BoldMT", 22.5).Save(format);
        MacFormat.SetColor(format, new(1, 0.5, 0.25));
        MacFormat.SetParagraph(format, Justify.Trailing, 6.5);
        Assert.Equal(new MacFont("Arial-BoldMT", 22.5), MacFont.From(format));
        Assert.Equal(new RelayColor(1, 0.5, 0.25), MacFormat.Color(format));
        // Changing one thing about a paragraph keeps the rest.
        MacFormat.SetParagraph(format, null, 2);
        var paragraph = AppleArchive.Read(format.Str("NSParagraphStyle")!)!;
        Assert.Equal((1.0, 2.0), (paragraph["NSAlignment"], paragraph["NSLineSpacing"]));
        Assert.Equal((".AppleSystemUIFontBoldItalic", ".AppleSystemUIFont"), (MacFont.System(16, 700, true).Name, MacFont.System(16).Name));
    }

    [Fact]
    public void A_damaged_archive_is_not_an_error()
    {
        byte[] good = Convert.FromBase64String(FromMac()[1]!["NSFont"]!.GetValue<string>());
        for (int at = 0; at < good.Length; at++)
        {
            byte[] bad = [.. good];
            bad[at] ^= 0xFF;
            AppleArchive.Read(Convert.ToBase64String(bad));
            AppleArchive.Read(Convert.ToBase64String(good[..at]));
        }
    }

    [Fact]
    public void Typing_takes_the_look_of_what_is_before_it()
    {
        JsonNode start = JsonNode.Parse("""["ab",{"NSKern":1},"bc",{"NSKern":2}]""")!;
        string After(string text, int caret, JsonObject? typing = null)
        {
            var rich = RichText.Read(start);
            rich.Follow(text, caret, caret, typing);
            Assert.Equal(text, rich.Text);
            return string.Join('|', rich.Parts.Select(p => p.Text + (p.Format.Num("NSKern") ?? 0)));
        }
        Assert.Equal("abx1|bc2", After("abxbc", 2));
        // The same letter twice: the caret says which one this is.
        Assert.Equal("ab1|bbc2", After("abbbc", 3));
        Assert.Equal("abb1|bc2", After("abbbc", 2));
        Assert.Equal("a1|bc2", After("abc", 2));
        Assert.Equal("ab1|c2", After("abc", 3));
        Assert.Equal("xab1|bc2", After("xabbc", 0));
        Assert.Equal("ab1|x0|bc2", After("abxbc", 2, []));
        Assert.Equal("", After("", 0));
        Assert.Equal("aNEW1|c2", After("aNEWc", 1));
    }
}

public sealed partial class WindowTests
{
    private RichTextBox Words => Find<RichTextBox>("Content");
    private JsonObject TextSettings => Session.SelectedTile!.Modules[0].Settings;

    private void EditWords(string text)
    {
        window.New(1920, 1080);
        Session.AddTile(module: ModuleModel.CreateText(text));
        Press(Key.I, RawInputModifiers.Control | RawInputModifiers.Alt);
        Words.Focus();
        Settle();
    }

    private void SelectWords(int start, int end)
    {
        (Words.SelectionStart, Words.SelectionEnd) = (start, end);
        Settle();
    }

    [AvaloniaFact]
    public void Colors_and_styles_single_words()
    {
        EditWords("Doors open at nine");
        SelectWords(6, 10);
        Press(Key.B, RawInputModifiers.Control);
        Press(Key.U, RawInputModifiers.Control);
        Find<ColorPicker>("Text color").Color = Color.FromRgb(0xFF, 0x80, 0x00);
        Find<TextBox>("Font size").Focus();
        Find<TextBox>("Font size").Text = "40";
        Press(Key.Enter);
        Settle();
        var rich = RichText.Read(TextSettings["content"]);
        Assert.Equal(["Doors ", "open", " at nine"], rich.Parts.Select(p => p.Text));
        Assert.Empty(rich.Parts[0].Format);
        var format = rich.Parts[1].Format;
        Assert.Equal(new MacFont(".AppleSystemUIFontBold", 40), MacFont.From(format));
        Assert.True(MacFormat.IsUnderlined(format));
        Assert.Equal("#ffff8000", MacFormat.Color(format)!.Value.ToColor().ToString());

        // The tile shows it too.
        var runs = window.GetVisualDescendants().OfType<TextBlock>().First(b => b.Inlines?.Count == 3).Inlines!.Cast<Run>().ToList();
        Assert.Equal((16, 40, FontWeight.Bold), (runs[0].FontSize, runs[1].FontSize, runs[1].FontWeight));
        Assert.Equal(Color.FromRgb(0xFF, 0x80, 0x00), ((ISolidColorBrush)runs[1].Foreground!).Color);
        Snapshot("text-single-words");

        // The selection is still there, and the toolbar shows what differs once more is selected.
        Assert.Equal((6, 10), (Words.SelectionStart, Words.SelectionEnd));
        Words.Focus();
        SelectWords(0, 10);
        Assert.Equal("", Find<TextBox>("Font size").Text);
        SelectWords(7, 7);
        Words.Focus();
        window.KeyTextInput("X");
        Settle();
        Assert.Equal("oXpen", RichText.Read(TextSettings["content"]).Parts[1].Text);
        for (int i = 0; i < 6; i++) Press(Key.Z, RawInputModifiers.Control);
        Assert.Equal("Doors open at nine", TextSettings["content"]!.GetValue<string>());
        Press(Key.Y, RawInputModifiers.Control);
        Assert.Equal(".AppleSystemUIFontBold", MacFont.From(RichText.Read(TextSettings["content"]).Parts[1].Format)!.Name);
    }

    [AvaloniaFact]
    public void Text_settings_without_a_selection_match_the_Macs()
    {
        EditWords("ab");
        SelectWords(2, 2);
        // Bold is for what's typed next. Size is for everything.
        Press(Key.B, RawInputModifiers.Control);
        window.KeyTextInput("c");
        window.KeyTextInput("d");
        Settle();
        var rich = RichText.Read(TextSettings["content"]);
        Assert.Equal(["ab", "cd"], rich.Parts.Select(p => p.Text));
        Assert.True(MacFont.From(rich.Parts[1].Format)!.IsBold);
        Click(Find<RepeatButton>("Raise line spacing"));
        Assert.Equal(4.5, TextSettings.Num("lineSpacing"));
        Click(Find<Button>("Align Center"));
        Assert.Equal("center", TextSettings.Str("alignment"));
        Assert.All(RichText.Read(TextSettings["content"]).Parts, p => Assert.Equal((2.0, 4.5), Paragraph(p.Format)));
        var cases = Find<ComboBox>("Letter case");
        cases.SelectedIndex = 1;
        Settle();
        Assert.Equal("ABCD", RichText.Read(TextSettings["content"]).Text);
        cases.SelectedIndex = 0;
        Settle();
        Assert.Equal("abcd", RichText.Read(TextSettings["content"]).Text);
        var font = Find<ComboBox>("Font");
        string family = font.Items.Cast<string>().First(f => f is "Georgia" or "Times New Roman" or "Liberation Serif" or "DejaVu Serif");
        font.SelectedItem = family;
        Settle();
        var fonts = RichText.Read(TextSettings["content"]).Parts.Select(p => MacFont.From(p.Format)!).ToList();
        Assert.All(fonts, f => Assert.Equal(family, Fonts.Family(f)));
        Assert.Equal([false, true], fonts.Select(f => f.IsBold));
        Snapshot("text-toolbar");

        static (double, double) Paragraph(JsonObject format)
        {
            var p = AppleArchive.Read(format.Str("NSParagraphStyle")!)!;
            return ((double)p["NSAlignment"]!, (double)p["NSLineSpacing"]!);
        }
    }

    [AvaloniaFact]
    public void Shows_text_formatted_on_the_Mac()
    {
        EditWords("x");
        TextSettings["content"] = JsonNode.Parse(File.ReadAllText(Path.Combine(MadeOnWindows.RepositoryRoot(), "RelayTests", "Fixtures", "rich-text-from-mac.json")));
        Session.Edit("x", () => { });
        Settle();
        Assert.Equal("Hi there", Words.Text);
        SelectWords(4, 6);
        Assert.Equal("On", Avalonia.Automation.AutomationProperties.GetItemStatus(Find<Button>("Bold (Ctrl+B)")));
        Snapshot("text-from-mac");
    }
}
