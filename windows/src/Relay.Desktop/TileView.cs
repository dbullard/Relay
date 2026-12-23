using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>A tile as it looks on the canvas: background, name and modules.</summary>
public sealed class TileView : Panel
{
    public TileModel Tile { get; }

    public TileView(TileModel tile, TabModel tab, ModuleContext context, int index)
    {
        Tile = tile;
        Width = tile.Width;
        Height = tile.Height;
        string name = tile.Name.Trim().Length > 0 ? tile.Name.Trim() : $"Tile {index + 1}";
        AutomationProperties.SetName(this, name);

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
        Children.Add(new Border { Background = Background_(tile), CornerRadius = new(radius), BoxShadow = glow });

        var content = new Canvas();
        if (!folded)
        {
            double top = tile.Collapse == "up" ? 0 : header;
            var modules = tile.Modules;
            if (modules.Count == 0 && !context.IsLive) content.Children.Add(Place(EmptyHint(), 0, top, tile.Width, tile.Height - header));
            foreach (var frame in ModuleLayoutPlan.Frames(tile))
            {
                var view = ModuleViews.Create(frame.Module, tile, tab, context);
                content.Children.Add(Place(new Border { Child = view, ClipToBounds = true }, frame.X, frame.Y + top, frame.Width, frame.Height));
            }
        }
        if (header > 0)
        {
            var bar = Header(name, tile, header);
            double y = tile.Collapse == "up" && !folded ? tile.Height - header : 0;
            if (context.IsLive && tile.Collapse is not null)
            {
                var button = Ui.Button(bar, () => ToggleFold(context), null, 0);
                (button.Padding, button.HorizontalContentAlignment, button.VerticalContentAlignment) =
                    (default, HorizontalAlignment.Stretch, VerticalAlignment.Stretch);
                AutomationProperties.SetName(button, folded ? $"Open {name}" : $"Close {name}");
                content.Children.Add(Place(button, 0, y, tile.Width, header));
            }
            else content.Children.Add(Place(bar, 0, y, tile.Width, header));
        }
        Children.Add(new Border { Child = content, CornerRadius = new(radius), ClipToBounds = true });
        if (tile.Border is { } border)
            Children.Add(new Border { BorderBrush = border.Color.ToBrush(), BorderThickness = new(border.Width), CornerRadius = new(radius), IsHitTestVisible = false });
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
        var label = Ui.Text(TextStyle.Capitalize(name, style.Capitalization), style.FontSize, style.Weight, style.Color.ToBrush());
        (label.TextTrimming, label.TextAlignment, label.Margin) = (TextTrimming.CharacterEllipsis, ModuleViews.Alignment(style.Alignment), new(inset, 0));
        var panel = new Panel { Children = { label } };
        if (style.IsBar) panel.Background = style.BarColor.ToBrush();
        else
        {
            panel.Background = Brushes.Transparent;
            if (style.ShowsDivider)
                panel.Children.Add(new Border { Height = 1, Background = Ui.Hairline, Margin = new(inset, 0), VerticalAlignment = VerticalAlignment.Bottom });
        }
        return panel;
    }

    private static Control EmptyHint()
    {
        var icon = Ui.Icon(Icons.Grid, 20, Ui.White(0.7));
        var title = Ui.Text("Empty Tile", 13, 700, Brushes.White);
        var hint = Ui.Text("Double-click to add content and edit.", 11, 400, Ui.White(0.7));
        foreach (Control c in new[] { icon, title, hint }) c.HorizontalAlignment = HorizontalAlignment.Center;
        return new Viewbox { StretchDirection = StretchDirection.DownOnly, Child = Ui.Column(8, icon, title, hint) };
    }
}
