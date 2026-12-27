using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>A tile's text settings, as a module draws with them.</summary>
public sealed class TileText(TileModel tile, double usualSize = 24, int usualWeight = 600)
{
    public double Size { get; } = tile.TextFontSize ?? usualSize;
    public int Weight { get; } = tile.TextWeight(usualWeight);
    public RelayColor Color { get; } = tile.TextColor;
    public IBrush Primary { get; } = tile.TextColor.ToBrush();
    public IBrush Secondary { get; } = tile.TextColor.Faded(0.7).ToBrush();
    public Justify Justify { get; } = tile.TextJustification;

    public string Caps(string text) => TextStyle.Capitalize(text, tile.TextCapitalization);

    /// <summary>One line that ends in "…" when it doesn't fit.</summary>
    public TextBlock Line(string text, double size, int weight = 400, IBrush? color = null)
    {
        var line = OnBlack.Text(Caps(text), size, weight, color ?? Primary);
        line.TextTrimming = TextTrimming.CharacterEllipsis;
        return line;
    }

    /// <summary>Digits that keep their width, so a running time doesn't shiver.</summary>
    public TextBlock Digits(string text, double size, int weight = 400, IBrush? color = null)
    {
        var line = Line(text, size, weight, color);
        line.FontFeatures = FontFeatureCollection.Parse("tnum");
        return line;
    }
}

/// <summary>
/// A module that shows something live. Ten times a second it asks what there is to show, and draws again only
/// when that has changed.
/// </summary>
public abstract class GearView : Decorator
{
    private object? shown;
    private IDisposable? held;

    protected ModuleContext Context { get; }
    protected Gear Gear => Context.Gear;

    protected GearView(ModuleContext context)
    {
        Context = context;
        SizeChanged += (_, _) => Redraw();
    }

    /// <summary>Takes hold of the connection this module reads. Asked again whenever a saved connection changes.</summary>
    protected abstract IDisposable? Hold();

    /// <summary>Everything the drawing depends on, compared by value.</summary>
    protected abstract object Shown();

    protected abstract Control Draw();

    protected void Redraw()
    {
        shown = null;
        if (VisualRoot is not null) Refresh();
    }

    private void Refresh()
    {
        object now = Shown();
        if (now.Equals(shown)) return;
        shown = now;
        Child = Draw();
    }

    protected void Reconnect()
    {
        // The new hold comes first, so an unchanged connection carries on.
        var old = held;
        held = Hold();
        old?.Dispose();
        Redraw();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        Gear.Connections.Changed += Reconnect;
        Reconnect();
        Context.Tick += Refresh;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        Context.Tick -= Refresh;
        Gear.Connections.Changed -= Reconnect;
        // A moment later, so a tile redrawn in place carries on with the same connection.
        if (held is { } old) Dispatcher.UIThread.Post(old.Dispose);
        held = null;
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>"Offline · 12s ago", for a header with no room for the whole badge.</summary>
    protected static StackPanel StatusBadge(string word, TimeSpan? age, bool offline, double size)
    {
        var color = offline ? OnBlack.Red : Brushes.Orange;
        var row = OnBlack.Row(4, OnBlack.Icon(offline ? Icons.CloudOff : Icons.Clock, size, color), OnBlack.Text(word, size, 600, Brushes.White));
        if (age is { } a) row.Children.Add(OnBlack.Text(Ago(a), size, 400, OnBlack.Secondary));
        return row;
    }

    public static string Ago(TimeSpan age) => age.TotalSeconds < 60 ? $"{Math.Max(0, (int)age.TotalSeconds)}s ago"
        : age.TotalMinutes < 60 ? $"{(int)age.TotalMinutes}m ago" : $"{(int)age.TotalHours}h ago";
}
