using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>An sRGB color with 0–1 channels, as Relay stores it.</summary>
public readonly record struct RelayColor(double Red, double Green, double Blue, double Alpha = 1)
{
    public static readonly RelayColor White = new(1, 1, 1);
    public static readonly RelayColor Black = new(0, 0, 0);

    public static RelayColor? From(JsonObject? o)
    {
        if (o?.Num("red") is not { } r || o.Num("green") is not { } g || o.Num("blue") is not { } b) return null;
        return new(Math.Clamp(r, 0, 1), Math.Clamp(g, 0, 1), Math.Clamp(b, 0, 1), Math.Clamp(o.Num("alpha") ?? 1, 0, 1));
    }

    public JsonObject ToJson() => new() { ["red"] = Red, ["green"] = Green, ["blue"] = Blue, ["alpha"] = Alpha };

    public RelayColor Faded(double by) => this with { Alpha = Alpha * Math.Clamp(by, 0, 1) };

    /// <summary>The named tile backgrounds, in the dark-appearance colors macOS draws them with.</summary>
    public static RelayColor ForBackgroundStyle(string? style) => style switch
    {
        "blue" => Bytes(0x0A, 0x84, 0xFF),
        "green" => Bytes(0x30, 0xD1, 0x58),
        "orange" => Bytes(0xFF, 0x9F, 0x0A),
        "red" => Bytes(0xFF, 0x45, 0x3A),
        "purple" => Bytes(0xBF, 0x5A, 0xF2),
        "gray" => Bytes(0x98, 0x98, 0x9D),
        _ => Black,
    };

    private static RelayColor Bytes(byte r, byte g, byte b) => new(r / 255.0, g / 255.0, b / 255.0);
}

public enum Justify { Leading, Center, Trailing }

public static class TextStyle
{
    public static Justify Justification(string? raw) => raw switch
    {
        "center" => Justify.Center,
        "trailing" => Justify.Trailing,
        _ => Justify.Leading,
    };

    public static int Weight(string? raw, int fallback) => raw switch
    {
        "thin" => 100,
        "light" => 300,
        "regular" => 400,
        "medium" => 500,
        "semibold" => 600,
        "bold" => 700,
        "heavy" => 800,
        "black" => 900,
        _ => fallback,
    };

    public static string Capitalize(string text, string? raw) => raw switch
    {
        "uppercase" => text.ToUpper(),
        "lowercase" => text.ToLower(),
        "titlecase" => System.Globalization.CultureInfo.CurrentCulture.TextInfo.ToTitleCase(text.ToLower()),
        _ => text,
    };
}

/// <summary>How a tile's name looks in its header row.</summary>
public sealed record TitleStyle(
    bool IsBar, double FontSize, int Weight, RelayColor Color, Justify Alignment, string? Capitalization,
    bool ShowsDivider, RelayColor BarColor)
{
    public static readonly TitleStyle Standard = new(
        false, 16, 700, RelayColor.White, Justify.Leading, null, true, new(0x1F / 255.0, 0x4F / 255.0, 0x8F / 255.0));

    public static TitleStyle From(JsonObject? o)
    {
        // Relay for Mac drops a style it can't read, so a missing kind means the default look.
        if (o?.Str("style") is not ("text" or "bar")) return Standard;
        return new(
            o.Str("style") == "bar",
            Math.Clamp(o.Num("fontSize") ?? 16, 10, 32),
            TextStyle.Weight(o.Str("fontWeight"), 700),
            RelayColor.From(o.Obj("color")) ?? Standard.Color,
            TextStyle.Justification(o.Str("alignment")),
            o.Str("capitalization"),
            o.Bool("showsDivider") ?? true,
            RelayColor.From(o.Obj("barColor")) ?? Standard.BarColor);
    }

    public double HeaderHeight => Math.Ceiling(FontSize * 1.25) + 18 + (!IsBar && ShowsDivider ? 1 : 0);
}
