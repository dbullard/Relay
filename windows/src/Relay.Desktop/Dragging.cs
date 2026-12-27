using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.VisualTree;

namespace Relay.Desktop;

/// <summary>Things in a list that are dragged onto one another to put them in order.</summary>
internal static class Dragging
{
    private sealed class Slot<T>(T value) : Panel
    {
        public T Value { get; } = value;
        public Border Line { get; } = new() { Background = Ui.Accent, IsVisible = false, IsHitTestVisible = false };
    }

    /// <summary>
    /// Makes one item of a list draggable. A line shows where it would go. The right-click menu, which the
    /// keyboard's menu key opens too, has the same moves.
    /// </summary>
    public static Control Item<T>(Control item, T value, bool sideways, Action<T, T> drop, params (string Title, bool Enabled, Action Pick)[] menu)
    {
        var slot = new Slot<T>(value) { Children = { item }, Background = Avalonia.Media.Brushes.Transparent };
        slot.Children.Add(slot.Line);
        var flyout = new MenuFlyout();
        foreach (var (title, enabled, pick) in menu)
        {
            var choice = new MenuItem { Header = title, IsEnabled = enabled };
            choice.Click += (_, _) => pick();
            flyout.Items.Add(choice);
        }
        slot.ContextFlyout = flyout;

        Point? start = null;
        bool dragging = false;
        double opacity = 1;
        Slot<T>? onto = null;

        void Aim(Slot<T>? next)
        {
            if (next == onto) return;
            onto?.Line.IsVisible = false;
            onto = next;
            if (next?.Parent is not Panel list) return;
            // Moving on puts it after the one it's dropped on, and moving back puts it before.
            bool after = list.Children.IndexOf(next) > list.Children.IndexOf(slot);
            var line = next.Line;
            (line.Width, line.Height, line.HorizontalAlignment, line.VerticalAlignment, line.Margin) = sideways
                ? (2.0, double.NaN, after ? HorizontalAlignment.Right : HorizontalAlignment.Left, VerticalAlignment.Stretch, new Thickness(after ? 0 : -3, 2, after ? -3 : 0, 2))
                : (double.NaN, 2.0, HorizontalAlignment.Stretch, after ? VerticalAlignment.Bottom : VerticalAlignment.Top, new Thickness(0, after ? 0 : -3, 0, after ? -3 : 0));
            line.IsVisible = true;
        }

        void End()
        {
            Aim(null);
            if (dragging) item.Opacity = opacity;
            (start, dragging) = (null, false);
        }

        slot.AddHandler(InputElement.PointerPressedEvent, (_, e) =>
        {
            // A menu or a button inside keeps its own press, unless the pointer moves away with it.
            bool menuInside = (e.Source as Visual)?.FindAncestorOfType<ComboBox>(true) is not null;
            start = e.GetCurrentPoint(slot).Properties.IsLeftButtonPressed && !menuInside ? e.GetPosition(slot) : null;
        }, RoutingStrategies.Tunnel);
        slot.AddHandler(InputElement.PointerMovedEvent, (_, e) =>
        {
            if (start is not { } from || slot.Parent is not Panel list) return;
            if (!dragging)
            {
                var moved = e.GetPosition(slot) - from;
                if (Math.Abs(moved.X) + Math.Abs(moved.Y) < 5) return;
                dragging = true;
                opacity = item.Opacity;
                item.Opacity = opacity * 0.5;
                e.Pointer.Capture(slot);
            }
            e.Handled = true;
            var at = e.GetPosition(list);
            Aim(list.Children.OfType<Slot<T>>().FirstOrDefault(s => s != slot && s.Bounds.Contains(at)));
        }, RoutingStrategies.Tunnel);
        // A button inside keeps its release to itself.
        slot.AddHandler(InputElement.PointerReleasedEvent, (_, _) =>
        {
            if (!dragging) start = null;
        }, RoutingStrategies.Tunnel);
        slot.PointerReleased += (_, e) =>
        {
            var target = dragging ? onto : null;
            if (dragging) e.Handled = true;
            End();
            e.Pointer.Capture(null);
            if (target is not null) drop(value, target.Value);
        };
        slot.PointerCaptureLost += (_, e) =>
        {
            // The checkbox or button inside loses it when a drag starts, too.
            if (dragging && e.Source == slot) End();
        };
        return slot;
    }
}
