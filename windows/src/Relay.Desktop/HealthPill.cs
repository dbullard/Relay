using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core.Automation;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Looks every two seconds at what Relay is connected to, and hears of sends that fail.</summary>
public sealed class HealthWatch : IDisposable
{
    private readonly ModuleContext context;
    private readonly Func<bool> hasDashboard;
    private int ticks;

    public HealthWatch(ModuleContext context, Func<bool> hasDashboard)
    {
        (this.context, this.hasDashboard) = (context, hasDashboard);
        context.Tick += OnTick;
        context.Automations.Runtime.SendFailed += Failed;
    }

    public HealthCenter Center { get; } = new();

    private void Failed(string node, string source, string message) => Center.Record(new(Now, source, message, node));

    private DateTimeOffset Now => context.Gear.Network.Now();

    private void OnTick()
    {
        if (++ticks % 20 == 0) Look();
    }

    public void Look() => Center.Update(hasDashboard() ? Found() : [], Now);

    private IEnumerable<ConnectionHealth> Found()
    {
        var gear = context.Gear;
        foreach (var device in gear.Connections.Devices.Where(d => d.IsEnabled))
            switch (device.Kind)
            {
                // Only what a tile or a trigger reads now. Outside Live Mode Relay hangs up, which isn't the receiver being offline.
                case DeviceProfile.Shure when gear.RunningShure(device) is { } receiver: yield return ConnectionHealth.Of(device, receiver, Now); break;
                case DeviceProfile.Sennheiser when gear.Sennheiser.Running.FirstOrDefault(r => Relay.Core.Json.SameId(r.DeviceId, device.Id)) is { } receiver: yield return ConnectionHealth.Of(device, receiver); break;
                case DeviceProfile.Klang when gear.Klang.Peek(device.Endpoint with { Port = 9110 }) is { } processor: yield return ConnectionHealth.Of(device, processor.Phase, processor.Error, processor.HeardAt, Now); break;
            }
        foreach (var entry in ConnectionHealth.Of(gear.Resolume.Running, gear.Connections.Resolume, Now)) yield return entry;
        foreach (var profile in gear.Connections.Companions)
            if (context.Values.Companion(profile.Id) is { } reader)
                foreach (var entry in ConnectionHealth.Of(profile, reader)) yield return entry;
    }

    public void Dispose()
    {
        context.Tick -= OnTick;
        context.Automations.Runtime.SendFailed -= Failed;
    }
}

/// <summary>
/// "2 offline" in the toolbar, hidden while everything is online and nothing has failed. It opens the list. The
/// Mac calls it ConnectionHealthPill. The toolbar keeps this one each time it's drawn.
/// </summary>
public sealed class HealthPill : UserControl
{
    private readonly HealthCenter center;
    private readonly Flyout flyout = new() { Placement = PlacementMode.Bottom };

    public HealthPill(HealthCenter center)
    {
        this.center = center;
        flyout.Opened += (_, _) => ShowList();
        flyout.Closed += (_, _) => flyout.Content = null;
        center.Changed += Refresh;
        Refresh();
    }

    public void Refresh()
    {
        string? text = center.Summary;
        IsVisible = text is not null;
        if (text is null) flyout.Hide();
        else
        {
            var dot = new Border { Width = 7, Height = 7, CornerRadius = new(4), Background = center.Problems.Count > 0 ? Ui.Red : Ui.Orange, VerticalAlignment = VerticalAlignment.Center };
            if (Content is not Button pill)
            {
                pill = Ui.Button(new Panel(), () => { }, "Connections and automation sends that need attention", 14);
                (pill.Height, pill.Padding, pill.Flyout) = (30, new(8, 0), flyout);
                Content = pill;
            }
            pill.Content = Ui.Row(5, dot, Ui.Text(text, 12, 500, Ui.Secondary));
            AutomationProperties.SetName(pill, $"Connections: {text}");
        }
        if (flyout.IsOpen) ShowList();
    }

    private void ShowList() => flyout.Content = new ScrollViewer
    {
        Content = new Border { Child = List(), Padding = new(4) }, Width = 320, MaxHeight = 420, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
    };

    private StackPanel List()
    {
        var column = Ui.Column(10);
        var problems = center.Problems;
        if (problems.Count == 0) column.Children.Add(Ui.Row(6, Ui.Icon(Icons.CheckCircle, 14, Ui.Green), Ui.Text("All connections online", 13, 400, Ui.Green)));
        else column.Children.Add(Ui.Text("Connections", 13, 700));
        foreach (var entry in problems) column.Children.Add(Row(entry));
        if (center.Failures.Count == 0) return column;
        column.Children.Add(Ui.Divider());
        column.Children.Add(Ui.Split(Ui.Text("Failed sends", 13, 700), Ui.Plain("Clear", center.ClearFailures)));
        foreach (var failure in center.Failures.Take(20)) column.Children.Add(Row(failure));
        if (center.Failures.Count > 20) column.Children.Add(Ui.Text($"and {center.Failures.Count - 20} more", 11, 400, Ui.Secondary));
        return column;
    }

    private static string IconOf(string kind) => kind switch
    {
        ConnectionHealth.Shure or ConnectionHealth.Sennheiser => Icons.Mic, ConnectionHealth.Klang => Icons.Headphones, ConnectionHealth.Resolume => Icons.PlaySquare, _ => Icons.Grid,
    };

    private static Grid Line(string icon, IBrush color, Control words)
    {
        var mark = new Border { Child = Ui.Icon(icon, 14, color), Width = 18, Margin = new(0, 1, 0, 0), VerticalAlignment = VerticalAlignment.Top };
        Grid.SetColumn(words, 1);
        return new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*"), ColumnSpacing = 8, Children = { mark, words } };
    }

    public static Control Row(ConnectionHealth entry)
    {
        var name = Ui.Text(entry.Name, 12.5, 500);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        var line = Ui.Wrapped(entry.Line, 11);
        line.MaxLines = 2;
        return Line(IconOf(entry.Kind), entry.State == HealthState.Offline ? Ui.Red : Ui.Orange, Ui.Column(2, name, line));
    }

    public static Control Row(FailedSend failure)
    {
        var message = Ui.Wrapped(failure.Message, 12.5, Ui.Primary);
        (message.MaxLines, message.TextTrimming) = (3, TextTrimming.CharacterEllipsis);
        return Line(Icons.Warning, Ui.Red, Ui.Column(2, Ui.Text($"{failure.Source} · {failure.At.ToLocalTime():T}", 11, 500, Ui.Secondary), message));
    }

    /// <summary>The sidebar's "Live" section. Null while all is well.</summary>
    public static Control? Section(HealthCenter center)
    {
        if (center.Summary is null) return null;
        var failures = center.Failures;
        var column = Ui.Column(8, Ui.Split(Ui.Row(6, Ui.Icon(Icons.Broadcast, 12, Ui.Red), Ui.Text("Live", 11.5, 600, Ui.Secondary)), Ui.Text($"{center.Problems.Count + failures.Count}", 11, 500, Ui.Secondary)));
        foreach (var entry in center.Problems) column.Children.Add(Row(entry));
        foreach (var failure in failures.Take(5)) column.Children.Add(Row(failure));
        if (failures.Count > 0)
        {
            var clear = Ui.Plain(failures.Count > 5 ? $"Clear {failures.Count} failed sends" : "Clear failed sends", center.ClearFailures);
            clear.HorizontalAlignment = HorizontalAlignment.Left;
            column.Children.Add(clear);
        }
        return new Border { Child = column, Padding = new(10, 2, 10, 12) };
    }
}
