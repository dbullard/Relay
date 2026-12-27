using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The edges between a rundown's columns, which are dragged in Edit Mode to change a column's width.</summary>
public sealed partial class RundownTable
{
    // As wide and tall as on the Mac, so a finger can hold one on a touchscreen.
    private const double EdgeWidth = 40, EdgeHeight = 30, NeighbourReach = 0.4;

    private sealed record Pull(RundownColumn Column, int Index, double Start, double From, double Scale)
    {
        public bool Moved { get; set; }
    }

    private readonly string moduleId;
    private readonly Canvas edges = new();
    private Pull? pull;
    private List<Slot> drawnSlots = [];
    private List<double> drawnWidths = [];

    private DashboardSession Session => context.Automations.Session;
    private bool HasEdges => !context.IsLive && Session.CanEdit && Module is not null;
    private ModuleModel? Module => Session.Tab?.Tile(tile.Id)?.Modules.FirstOrDefault(m => Json.SameId(m.Id, moduleId));

    private static string Titled(RundownColumn c) => c == RundownColumn.Time ? "Service times" : c.Header;
    private bool CanPull(Slot slot) => HasGap(slot, drawnSlots) && !(slot.Column == RundownColumn.Leader && LeaderBadges) && !(slot.Column == RundownColumn.Time && IsNarrow(slot.Index));
    private double Fitted(RundownColumn c) => Math.Clamp(Math.Ceiling(ContentWidth(c) + 6), c.Min, c.Max);

    /// <summary>Draws the grips over the header. They're laid over the rows, so a grip can reach into the columns beside it.</summary>
    private void DrawEdges()
    {
        edges.Children.Clear();
        if (!HasEdges || drawnSlots.Count == 0 || content is null) return;
        double line = Math.Ceiling(Caption * 1.2) * Scale, bottom = Math.Min(content.DesiredSize.Height * Scale, visibleHeight), narrowest = drawnWidths.Min();
        double x = Step >= RundownFitStep.DropIndent ? 0 : RundownColumns.Indent + RundownColumns.Gap;
        for (int i = 0; i < drawnSlots.Count; i++)
        {
            var slot = drawnSlots[i];
            x += drawnWidths[i];
            double middle = (x + RundownColumns.Gap / 2) * Scale;
            if (HasGap(slot, drawnSlots)) x += RundownColumns.Gap;
            if (!CanPull(slot)) continue;
            bool active = pull is { } p && p.Column == slot.Column && p.Index == slot.Index;
            var guide = new Border { Width = 1, Height = Math.Max(0, bottom - line), Background = new SolidColorBrush(OnBlack.AccentColor, active ? 0.85 : 0.4), IsVisible = active, IsHitTestVisible = false };
            Add(guide, middle - 0.5, line);
            // Two hairlines read as a grip, not just a separator. They turn into a bar under the pointer.
            var idle = OnBlack.Row(2, Hairline(line * 0.75), Hairline(line * 0.75));
            var bar = new Border { Width = 3, Height = line, CornerRadius = new(1.5), Background = new SolidColorBrush(OnBlack.AccentColor, active ? 1 : 0.8) };
            foreach (var part in new Control[] { idle, bar }) (part.HorizontalAlignment, part.VerticalAlignment) = (HorizontalAlignment.Center, VerticalAlignment.Center);
            void Light(bool on) => (guide.IsVisible, bar.IsVisible, idle.IsVisible) = (on, on, !on);
            Light(active);
            double width = Math.Max(RundownColumns.Gap * Scale, Math.Min(EdgeWidth, (RundownColumns.Gap + 2 * NeighbourReach * Math.Min(narrowest, drawnWidths[i])) * Scale));
            // Centered on the header, and never above the top of the tile's own content, where it would be cut off.
            double height = Math.Max(line, EdgeHeight), over = Math.Min(0, (line - height) / 2);
            var handle = new Border { Width = width, Height = height, Background = Brushes.Transparent, Cursor = new(StandardCursorType.SizeWestEast), Child = new Panel { Children = { idle, bar } } };
            AutomationProperties.SetName(handle, $"Resize {Titled(slot.Column)}");
            ToolTip.SetTip(handle, $"Drag to resize {Titled(slot.Column)}. Double-click to fit.");
            handle.PointerEntered += (_, _) => Light(true);
            handle.PointerExited += (_, _) => Light(pull is { } held && held.Column == slot.Column && held.Index == slot.Index);
            Follow(handle, slot);
            Add(handle, middle - width / 2, over);
            if (active) Readout(slot.Column, drawnWidths[i], middle + 9, line);
        }

        Border Hairline(double tall) => new() { Width = 1, Height = tall, Background = color.Faded(0.4).ToBrush() };
        void Add(Control control, double left, double top)
        {
            Canvas.SetLeft(control, left);
            Canvas.SetTop(control, top);
            edges.Children.Add(control);
        }
        void Readout(RundownColumn c, double width, double left, double tall)
        {
            var text = OnBlack.Text($"{Titled(c)} {Math.Round(width)} pt", Math.Max(11, size * 0.45), 600, Brushes.White);
            text.FontFeatures = FontFeatureCollection.Parse("tnum");
            var tag = new Border { Child = text, Padding = new(6, 2), CornerRadius = new(99), Background = OnBlack.Accent, IsHitTestVisible = false, ZIndex = 1 };
            tag.Measure(Size.Infinity);
            // On the other side of the grip where there's no room before the tile ends.
            if (left + tag.DesiredSize.Width > builtFor.Width) left -= 18 + tag.DesiredSize.Width;
            Add(tag, left, Math.Max(0, (tall - tag.DesiredSize.Height) / 2));
        }
    }

    private void Follow(Border handle, Slot slot)
    {
        handle.PointerPressed += (_, e) =>
        {
            // The press would otherwise move the tile.
            e.Handled = true;
            var buttons = e.GetCurrentPoint(this).Properties;
            if (buttons.IsRightButtonPressed) EdgeMenu(slot.Column).ShowAt(handle, true);
            else if (buttons.IsLeftButtonPressed && e.ClickCount == 2) Resize("Fit Column", r => r.SetWidth(slot.Column, Fitted(slot.Column)));
            else if (buttons.IsLeftButtonPressed)
            {
                double now = config.WidthMode(slot.Column) == "fixed" ? config.Width(slot.Column) : drawnWidths[drawnSlots.IndexOf(slot)];
                pull = new(slot.Column, slot.Index, e.GetPosition(this).X, Math.Clamp(now, slot.Column.Min, slot.Column.Max), Math.Max(Scale, 0.1));
                e.Pointer.Capture(this);
            }
        };
    }

    private MenuFlyout EdgeMenu(RundownColumn column)
    {
        MenuItem Item(string title, bool enabled, Action pick)
        {
            var item = new MenuItem { Header = title, IsEnabled = enabled };
            item.Click += (_, _) => pick();
            return item;
        }
        return new MenuFlyout
        {
            Items =
            {
                Item($"Fit {Titled(column)} to Content", true, () => Resize("Fit Column", r => r.SetWidth(column, Fitted(column)))),
                Item("Fit All Columns to Content", true, () => Resize("Fit Columns", r =>
                {
                    foreach (var c in drawnSlots.Where(CanPull).Select(s => s.Column).Append(RundownColumn.Item).Distinct()) r.SetWidth(c, Fitted(c));
                })),
                Item("Reset Column Widths", config.HasCustomWidths, () => Resize("Reset Column Widths", r => r.ResetWidths())),
            },
        };
    }

    private void Resize(string name, Action<RundownConfig> change)
    {
        if (Module is { } module) Session.Edit(name, () => module.EditRundown((_, r) => change(r)));
    }

    protected override void OnPointerMoved(PointerEventArgs e)
    {
        base.OnPointerMoved(e);
        if (pull is null) return;
        e.Handled = true;
        double by = e.GetPosition(this).X - pull.Start;
        if (!pull.Moved && Math.Abs(by) < 2) return;
        // Only this tile follows the pointer. The dashboard changes once, when the edge is let go.
        if (!pull.Moved) config = new(config.Copy());
        pull.Moved = true;
        // Dragging a Fit or Fill column fixes it at the width it has now.
        config.SetWidthMode(pull.Column, "fixed");
        config.SetWidth(pull.Column, Math.Round(pull.From + by / pull.Scale));
        fitted.Remove(pull.Column);
        builtFor = new(-1, -1);
        InvalidateMeasure();
    }

    protected override void OnPointerReleased(PointerReleasedEventArgs e)
    {
        base.OnPointerReleased(e);
        if (pull is not { } done) return;
        pull = null;
        e.Handled = true;
        e.Pointer.Capture(null);
        if (done.Moved) Resize("Resize Column", r =>
        {
            r.SetWidthMode(done.Column, "fixed");
            r.SetWidth(done.Column, config.Width(done.Column));
        });
        else DrawEdges();
    }

    protected override void OnPointerCaptureLost(PointerCaptureLostEventArgs e)
    {
        base.OnPointerCaptureLost(e);
        if (pull is not { } stopped) return;
        pull = null;
        // Interrupted: the column goes back to what the dashboard has.
        if (stopped.Moved && Module is { } module) config = module.Rundown;
        FitColumns();
        builtFor = new(-1, -1);
        InvalidateMeasure();
    }
}
