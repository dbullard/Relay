using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>
/// A tile as it looks on the canvas: background, name and modules. A changed tile is drawn again in place, so an
/// open webpage never leaves the window. A browser that does has to start over.
/// </summary>
public sealed class TileView : Panel
{
    private readonly ModuleContext context;
    private readonly Canvas content = new();
    private readonly Border back = new(), clip, front = new() { IsHitTestVisible = false };

    public TileModel Tile { get; private set; }

    public TileView(TileModel tile, TabModel tab, ModuleContext context, int index)
    {
        (Tile, this.context) = (tile, context);
        clip = new() { Child = content, ClipToBounds = true };
        Children.AddRange([back, clip, front]);
        Show(tile, tab, index);
    }

    public void Show(TileModel tile, TabModel tab, int index)
    {
        Tile = tile;
        Width = tile.Width;
        Height = tile.Height;
        string name = tile.Name.Trim().Length > 0 ? tile.Name.Trim() : $"Tile {index + 1}";
        AutomationProperties.SetName(this, name);

        Margin = default;
        bool folded = context.IsLive && tile.Collapse is not null && !context.OpenTiles.Contains(tile.Id);
        double header = tile.TitleHeaderHeight;
        if (folded)
        {
            Height = header;
            if (tile.Collapse == "up") Margin = new(0, tile.Height - header, 0, 0);
        }

        double radius = Math.Min(tile.CornerRadius, Math.Min(Width, Height) / 2);
        var glow = tile.Glow is { } g
            ? new BoxShadows(new BoxShadow { Blur = g.Radius * 2, Color = g.Color.ToColor() }) : default;
        (back.Background, back.CornerRadius, back.BoxShadow) = (Background_(tile), new(radius), glow);

        var shown = new List<Control>();
        if (!folded)
        {
            double top = tile.Collapse == "up" ? 0 : header;
            var modules = tile.Modules;
            if (modules.Count == 0 && !context.IsLive) shown.Add(Place(EmptyHint(), 0, top, tile.Width, tile.Height - header));
            foreach (var frame in ModuleLayoutPlan.Frames(tile))
            {
                var holder = content.Children.OfType<Border>().FirstOrDefault(b => b.Child is WebpageView page && page.Show(frame.Module))
                    ?? new() { Child = ModuleViews.Create(frame.Module, tile, tab, context), ClipToBounds = true };
                shown.Add(Place(holder, frame.X, frame.Y + top, frame.Width, frame.Height));
            }
        }
        if (header > 0)
        {
            var bar = Header(name, tile, header);
            double y = tile.Collapse == "up" && !folded ? tile.Height - header : 0;
            if (context.IsLive && tile.Collapse is not null)
            {
                var button = OnBlack.Button(bar, () => ToggleFold(context), null, 0);
                (button.Padding, button.HorizontalContentAlignment, button.VerticalContentAlignment) =
                    (default, HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
                AutomationProperties.SetName(button, folded ? $"Open {name}" : $"Close {name}");
                shown.Add(Place(button, 0, y, tile.Width, header));
            }
            else shown.Add(Place(bar, 0, y, tile.Width, header));
        }
        Arrange(content.Children, shown);
        (clip.CornerRadius, front.CornerRadius, front.IsVisible) = (new(radius), new(radius), tile.Border is not null);
        if (tile.Border is { } border) (front.BorderBrush, front.BorderThickness) = (border.Color.ToBrush(), new(border.Width));
    }

    /// <summary>Makes a panel hold exactly these, the last on top. The ones that stay never leave it, not even to change places.</summary>
    internal static void Arrange(Avalonia.Controls.Controls children, List<Control> wanted)
    {
        var staying = wanted.ToHashSet();
        for (int i = children.Count - 1; i >= 0; i--)
            if (!staying.Contains(children[i])) children.RemoveAt(i);
        for (int i = 0; i < wanted.Count; i++)
        {
            wanted[i].ZIndex = i;
            if (!children.Contains(wanted[i])) children.Add(wanted[i]);
        }
    }

    public event Action? FoldChanged;

    private void ToggleFold(ModuleContext context)
    {
        if (!context.OpenTiles.Remove(Tile.Id)) context.OpenTiles.Add(Tile.Id);
        FoldChanged?.Invoke();
    }

    private static T Place<T>(T control, double x, double y, double width, double height) where T : Control
    {
        Canvas.SetLeft(control, x);
        Canvas.SetTop(control, y);
        control.Width = Math.Max(0, width);
        control.Height = Math.Max(0, height);
        return control;
    }

    private static IBrush Background_(TileModel tile)
    {
        double opacity = tile.BackgroundOpacity;
        if (tile.Gradient is not { } g) return tile.BackgroundColor.Faded(opacity).ToBrush();
        var (start, end) = g.Direction switch
        {
            "right" => (new Point(0, 0.5), new Point(1, 0.5)),
            "downRight" => (new Point(0, 0), new Point(1, 1)),
            "downLeft" => (new Point(1, 0), new Point(0, 1)),
            _ => (new Point(0.5, 0), new Point(0.5, 1)),
        };
        return new LinearGradientBrush
        {
            StartPoint = new(start, RelativeUnit.Relative), EndPoint = new(end, RelativeUnit.Relative), Opacity = opacity,
            GradientStops = { new(g.Start.ToColor(), 0), new(g.End.ToColor(), 1) },
        };
    }

    private static Control Header(string name, TileModel tile, double height)
    {
        var style = tile.TitleStyle;
        double inset = Math.Max(10, tile.ContentPadding);
        var label = OnBlack.Text(TextStyle.Capitalize(name, style.Capitalization), style.FontSize, style.Weight, style.Color.ToBrush());
        (label.TextTrimming, label.TextAlignment, label.Margin) = (TextTrimming.CharacterEllipsis, ModuleViews.Alignment(style.Alignment), new(inset, 0));
        var panel = new Panel { Children = { label } };
        if (style.IsBar) panel.Background = style.BarColor.ToBrush();
        else
        {
            panel.Background = Brushes.Transparent;
            if (style.ShowsDivider)
                panel.Children.Add(new Border { Height = 1, Background = OnBlack.Hairline, Margin = new(inset, 0), VerticalAlignment = VerticalAlignment.Bottom });
        }
        return panel;
    }

    private static Control EmptyHint()
    {
        var icon = OnBlack.Icon(Icons.Grid, 20, OnBlack.White(0.7));
        var title = OnBlack.Text("Empty Tile", 13, 700, Brushes.White);
        var hint = OnBlack.Text("Double-click to add content and edit.", 11, 400, OnBlack.White(0.7));
        foreach (Control c in new[] { icon, title, hint }) c.HorizontalAlignment = HorizontalAlignment.Center;
        return new Viewbox { StretchDirection = StretchDirection.DownOnly, Child = OnBlack.Column(8, icon, title, hint) };
    }
}
