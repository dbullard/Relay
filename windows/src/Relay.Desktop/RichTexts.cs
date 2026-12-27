using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Media;
using Avalonia.Media.TextFormatting;
using Relay.Core;
using SkiaSharp;

namespace Relay.Desktop;

/// <summary>The fonts on this computer, by the names Relay for Mac saves.</summary>
internal static class Fonts
{
    private static readonly Dictionary<string, string> similar = new() { ["helvetica"] = "Arial", ["helveticaneue"] = "Arial", ["times"] = "Times New Roman", ["courier"] = "Courier New" };
    private static Dictionary<string, string>? installed;

    private static Dictionary<string, string> Installed => installed ??= FontManager.Current.SystemFonts
        .GroupBy(f => MacFont.Key(f.Name)).Where(g => g.Key.Length > 0).ToDictionary(g => g.Key, g => g.First().Name);

    public static IEnumerable<string> Families => Installed.Values.Order(StringComparer.CurrentCultureIgnoreCase);

    /// <summary>The family's name here, or null for the system font and for one this computer doesn't have.</summary>
    public static string? Family(MacFont font)
    {
        if (font.IsSystem) return null;
        // Some faces, such as Arial Black, are families of their own here.
        return Installed.GetValueOrDefault(MacFont.Key(font.Name)) ?? Installed.GetValueOrDefault(font.FamilyKey)
            ?? (similar.GetValueOrDefault(font.FamilyKey) is { } other ? Installed.GetValueOrDefault(MacFont.Key(other)) : null);
    }

    public static Typeface Typeface(MacFont font) => new(Family(font) is { } name ? new FontFamily(name) : FontFamily.Default,
        font.IsItalic ? FontStyle.Italic : FontStyle.Normal, (FontWeight)font.Weight);

    /// <summary>The Mac's name for a face of a family on this computer.</summary>
    public static MacFont Named(string family, double size, int weight, bool italic)
    {
        using var face = SKTypeface.FromFamilyName(family, (SKFontStyleWeight)weight, SKFontStyleWidth.Normal, italic ? SKFontStyleSlant.Italic : SKFontStyleSlant.Upright);
        string? name = face is not null && MacFont.Key(face.FamilyName) == MacFont.Key(family) ? face.PostScriptName : null;
        return new(string.IsNullOrWhiteSpace(name) ? Made(family.Replace(" ", ""), weight, italic) : name, size);
    }

    /// <summary>The same font bold or not, slanted or not.</summary>
    public static MacFont With(MacFont font, int weight, bool italic)
    {
        if (font.IsSystem) return MacFont.System(font.Size, weight, italic);
        // A font that isn't on this computer keeps its own name, for the Mac that has it.
        if (Installed.GetValueOrDefault(font.FamilyKey) is { } family) return Named(family, font.Size, weight, italic);
        int dash = font.Name.IndexOf('-');
        return font with { Name = Made(dash < 0 ? font.Name : font.Name[..dash], weight, italic) };
    }

    private static string Made(string family, int weight, bool italic)
    {
        string style = (weight switch { < 200 => "Thin", < 400 => "Light", < 500 => "", < 600 => "Medium", < 700 => "Semibold", < 800 => "Bold", < 900 => "Heavy", _ => "Black" }) + (italic ? "Italic" : "");
        return style.Length > 0 ? $"{family}-{style}" : family;
    }
}

/// <summary>What the words of a Text module look like where they have no formatting of their own.</summary>
internal readonly record struct TextLook(double Size, int Weight, RelayColor Color)
{
    public static TextLook Of(TileModel tile) => new(tile.TextFontSize ?? MacFont.UsualSize, tile.TextWeight(400), tile.TextColor);

    public MacFont Font => MacFont.System(Size, Weight);
}

/// <summary>Draws a <see cref="RichText"/>, in a tile and while it's being edited.</summary>
internal static class RichTexts
{
    public static MacFont Font(JsonObject format, TextLook usual) => MacFont.From(format) ?? usual.Font;

    /// <summary>The Mac applies one alignment and line spacing to the whole text.</summary>
    public static (Justify Justify, double LineSpacing) Paragraphs(JsonObject settings, TileModel tile) => (
        settings.Str("alignment") is { } own ? TextStyle.Justification(own) : tile.TextJustification,
        settings.Num("lineSpacing") is { } spacing ? Math.Clamp(spacing, 0, 200) : 4);

    public static TextBlock Block(JsonObject settings, TileModel tile, Action<RichText> fill)
    {
        var rich = RichText.Read(settings["content"]);
        fill(rich);
        rich.Recase(0, rich.Length, text => TextStyle.Capitalize(text, tile.TextCapitalization));
        var usual = TextLook.Of(tile);
        var (justify, spacing) = Paragraphs(settings, tile);
        var block = new TextBlock
        {
            FontSize = usual.Size, TextWrapping = TextWrapping.Wrap, TextAlignment = ModuleViews.Alignment(justify), LineSpacing = spacing,
            LetterSpacing = Kerning(rich), VerticalAlignment = ModuleViews.Vertical(tile), Foreground = usual.Color.ToBrush(),
        };
        foreach (var part in rich.Parts)
        {
            var font = Font(part.Format, usual);
            var face = Fonts.Typeface(font);
            block.Inlines!.Add(new Run(part.Text)
            {
                FontFamily = face.FontFamily, FontStyle = face.Style, FontWeight = face.Weight, FontSize = font.Size,
                Foreground = (MacFormat.Color(part.Format) ?? usual.Color).ToBrush(), Background = MacFormat.Color(part.Format, "NSBackgroundColor")?.ToBrush(),
                TextDecorations = Lines(part.Format),
            });
        }
        return block;
    }

    /// <summary>Avalonia has one letter spacing for a whole text, so the one most of it has is used.</summary>
    public static double Kerning(RichText rich) =>
        rich.Parts.GroupBy(p => MacFormat.Kerning(p.Format)).MaxBy(g => g.Sum(p => p.Text.Length))?.Key is { } most ? Math.Clamp(most, -20, 50) : 0;

    private static TextDecorationCollection? Lines(JsonObject format)
    {
        bool under = MacFormat.IsUnderlined(format), through = MacFormat.IsStruck(format);
        if (!under && !through) return null;
        return [.. under ? TextDecorations.Underline : [], .. through ? TextDecorations.Strikethrough : []];
    }

    public static TextRunProperties Properties(JsonObject format, TextLook usual, bool underline = false)
    {
        var font = Font(format, usual);
        return new GenericTextRunProperties(Fonts.Typeface(font), font.Size, underline ? TextDecorations.Underline : Lines(format),
            (MacFormat.Color(format) ?? usual.Color).ToBrush(), MacFormat.Color(format, "NSBackgroundColor")?.ToBrush());
    }
}
