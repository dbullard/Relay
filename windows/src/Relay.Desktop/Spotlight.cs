using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Styling;

namespace Relay.Desktop;

/// <summary>A small card at the bottom left that offers a lesson. It never blocks the canvas.</summary>
public sealed class LearnOffer : Border
{
    public bool IsOffering => Child is not null;

    public LearnOffer() => (MaxWidth, HorizontalAlignment, VerticalAlignment, IsVisible) = (360, HorizontalAlignment.Left, VerticalAlignment.Bottom, false);

    public void Hide() => (Child, IsVisible) = (null, false);

    public void Show(string icon, string title, string message, (string Title, Action Run) first, (string Title, Action Run)? second)
    {
        Action Then(Action run) => () =>
        {
            Hide();
            run();
        };
        var buttons = Ui.Row(8, Ui.Prominent(first.Title, Then(first.Run)));
        if (second is { } other) buttons.Children.Add(Ui.Plain(other.Title, Then(other.Run)));
        var picture = Ui.Icon(icon, 22, Ui.Accent);
        picture.VerticalAlignment = VerticalAlignment.Top;
        var close = Ui.Disc(Icons.Close, "Not now", Hide, size: 22);
        close.VerticalAlignment = VerticalAlignment.Top;
        var words = Ui.Column(10, Ui.Column(3, Ui.Text(title, 14, 600), Ui.Wrapped(message, 12.5)), buttons);
        Grid.SetColumn(words, 1);
        Grid.SetColumn(close, 2);
        var card = Ui.Glass(new Grid { ColumnDefinitions = new("Auto,*,Auto"), ColumnSpacing = 12, Children = { picture, words, close } }, 14);
        card.Padding = new(14);
        (Child, IsVisible) = (card, true);
        Motion.Play(this, TimeSpan.FromSeconds(0.3), 1,
            (new(OpacityProperty, 0.0), new(OpacityProperty, 1.0)), (new(TranslateTransform.YProperty, 12.0), new(TranslateTransform.YProperty, 0.0)));
    }
}

/// <summary>“Show Me” from a lesson: dims the window, leaves one control lit, and says what it does beside it.</summary>
public sealed class Spotlight : Panel
{
    private const double Around = 6, Radius = 12, CardWidth = 300, Gap = 14, Edge = 16;
    private readonly Avalonia.Controls.Shapes.Path scrim = new() { Fill = new SolidColorBrush(Colors.Black, 0.5) };
    private readonly Canvas over = new();
    private readonly Border ring = Ring(1.5, 0.85), pulse = Ring(2, 0.6);
    private readonly Border card = new() { Width = CardWidth };
    private Func<Control?>? target;
    private (Rect? Hole, Size Size, double Card) placed;

    public Spotlight()
    {
        IsVisible = false;
        pulse.Opacity = 0;
        over.Children.AddRange([ring, pulse, card]);
        Children.AddRange([scrim, over]);
        // A click anywhere else only puts this away, what's lit included.
        Background = Brushes.Transparent;
        PointerPressed += (_, e) => e.Handled = Close();
        card.PointerPressed += (_, e) => e.Handled = true;
        // The toolbar makes new buttons and moves with the window, so what's lit is looked up again each time.
        LayoutUpdated += (_, _) => Place();
    }

    private static Border Ring(double width, double opacity) => new()
    {
        BorderBrush = new SolidColorBrush(Colors.White, opacity), BorderThickness = new(width), CornerRadius = new(Radius), IsHitTestVisible = false,
    };

    public void Show(Func<Control?> target, string title, string message, Action back)
    {
        this.target = target;
        var again = OnBlack.Button(OnBlack.Row(6, OnBlack.Icon(Icons.ChevronLeft, 12), OnBlack.Text("Back to Lesson", 13, 500)), () =>
        {
            Close();
            back();
        }, null, 7, OnBlack.Fill);
        again.HorizontalAlignment = HorizontalAlignment.Left;
        var done = OnBlack.Prominent("Got It", () => Close());
        done.IsDefault = true;
        var box = OnBlack.Glass(OnBlack.Column(10, OnBlack.Column(4, OnBlack.Text(title, 14, 600), OnBlack.Wrapped(message, 12.5)), OnBlack.Split(again, done)), 14);
        box.Padding = new(14);
        card.Child = new ThemeVariantScope { RequestedThemeVariant = ThemeVariant.Dark, Child = box };
        (IsVisible, placed) = (true, default);
        KeyboardNavigation.SetTabNavigation(this, KeyboardNavigationMode.Cycle);
        Avalonia.Threading.Dispatcher.UIThread.Post(() => done.Focus());
        Motion.Play(pulse, TimeSpan.FromSeconds(1), 2, (new(OpacityProperty, 1.0), new(OpacityProperty, 0.0)),
            (new(ScaleTransform.ScaleXProperty, 1.0), new(ScaleTransform.ScaleXProperty, 1.25)), (new(ScaleTransform.ScaleYProperty, 1.0), new(ScaleTransform.ScaleYProperty, 1.25)));
    }

    public bool Close()
    {
        if (!IsVisible) return false;
        (IsVisible, target, card.Child) = (false, null, null);
        return true;
    }

    protected override void OnKeyDown(KeyEventArgs e)
    {
        base.OnKeyDown(e);
        if (e.Key == Key.Right) e.Handled = Close();
    }

    private void Place()
    {
        if (!IsVisible) return;
        Rect? hole = target?.Invoke() is { IsEffectivelyVisible: true } control && control.TranslatePoint(default, this) is { } at
            ? new Rect(at, control.Bounds.Size).Intersect(new Rect(Bounds.Size)).Inflate(Around) : null;
        var now = (hole, Bounds.Size, card.Bounds.Height);
        if (now == placed || Bounds.Width == 0) return;
        placed = now;
        var dark = new GeometryGroup { FillRule = FillRule.EvenOdd, Children = { new RectangleGeometry(new(Bounds.Size)) } };
        ring.IsVisible = pulse.IsVisible = hole is not null;
        if (hole is { } lit)
        {
            dark.Children.Add(new RectangleGeometry(lit, Radius, Radius));
            foreach (var line in new[] { ring, pulse })
            {
                (line.Width, line.Height) = (lit.Width, lit.Height);
                Canvas.SetLeft(line, lit.X);
                Canvas.SetTop(line, lit.Y);
            }
        }
        scrim.Data = dark;
        var spot = CardAt(hole, Bounds.Size, card.Bounds.Height);
        Canvas.SetLeft(card, spot.X);
        Canvas.SetTop(card, spot.Y);
    }

    /// <summary>Below what's lit when there's room, else above it, else beside it. In the middle when it isn't there.</summary>
    internal static Point CardAt(Rect? hole, Size window, double height)
    {
        if (hole is not { } lit) return new((window.Width - CardWidth) / 2, (window.Height - height) / 2);
        double x = Math.Max(Edge, Math.Min(lit.Center.X - CardWidth / 2, window.Width - CardWidth - Edge));
        if (lit.Bottom + Gap + height + Edge <= window.Height) return new(x, lit.Bottom + Gap);
        if (lit.Top - Gap - height >= Edge) return new(x, lit.Top - Gap - height);
        double y = Math.Max(Edge, Math.Min(lit.Center.Y - height / 2, window.Height - height - Edge));
        return new(lit.Left - Gap - CardWidth >= Edge ? lit.Left - Gap - CardWidth : Math.Min(lit.Right + Gap, window.Width - CardWidth - Edge), y);
    }
}
