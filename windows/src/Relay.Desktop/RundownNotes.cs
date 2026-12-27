using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>
/// The bubble a note on a rundown item is written in, in Live Mode. Enter saves, Shift+Enter starts a new
/// line and Escape cancels. Clicking elsewhere saves too, and so does leaving Live Mode.
/// </summary>
internal static class RundownNoteEditor
{
    public static void Open(Control row, ModuleContext context, string tabId, string plan, string item, string note)
    {
        // The rundown is drawn again whenever Planning Center has something new, so the bubble hangs from the
        // window instead, and what's being typed stays.
        if (TopLevel.GetTopLevel(row) is not { Content: Control window }) return;
        var session = context.Automations.Session;
        var flyout = new Flyout { Placement = PlacementMode.Pointer };
        var field = new TextBox { Text = note, PlaceholderText = "Note", AcceptsReturn = true, TextWrapping = Avalonia.Media.TextWrapping.Wrap, MinLines = 3, MaxLines = 8, FontSize = 13 };
        AutomationProperties.SetName(field, "Note");
        var done = Ui.Prominent("Done", flyout.Hide);
        done.HorizontalAlignment = HorizontalAlignment.Right;
        var column = Ui.Column(8, field, done);
        column.Width = 256;
        flyout.Content = column;

        bool cancelled = false;
        field.AddHandler(InputElement.KeyDownEvent, (_, e) =>
        {
            if (e.Key == Key.Escape) cancelled = true;
            else if (e.Key != Key.Enter || e.KeyModifiers.HasFlag(KeyModifiers.Shift)) return;
            e.Handled = true;
            flyout.Hide();
        }, RoutingStrategies.Tunnel);

        void Left(SessionChange change)
        {
            if (!session.IsLive) flyout.Hide();
        }
        session.Changed += Left;
        flyout.Closed += (_, _) =>
        {
            session.Changed -= Left;
            if (!cancelled) session.StoreNote(tabId, plan, item, field.Text ?? "", DateTimeOffset.Now);
        };
        flyout.ShowAt(window, true);
        Dispatcher.UIThread.Post(() =>
        {
            field.Focus();
            field.CaretIndex = field.Text?.Length ?? 0;
        }, DispatcherPriority.Loaded);
    }
}
