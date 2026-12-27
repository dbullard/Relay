using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>A scan for receivers and consoles, for Settings and the Setup Wizard alike. Everything here is on the window's thread.</summary>
public sealed class GearSearch : IDisposable
{
    public const string CannotFind = "The scan can't find DiGiCo and Avid S6L consoles, or Shure ANX4, ADTD and ADTQ.";
    public const string Hint = $"Check that it's turned on and on the same network as this PC, or add it by IP. {CannotFind}";

    private readonly Gear gear;
    private readonly DeviceScan scan;
    private bool isWaiting;

    public event Action? Updated;

    public GearSearch(Gear gear)
    {
        this.gear = gear;
        scan = new(gear.Network, gear.Connections);
        scan.Changed += () =>
        {
            // A network full of gear answers in bursts. One look at the list is enough for each.
            if (Interlocked.Exchange(ref isWaiting, true)) return;
            Dispatcher.UIThread.Post(() =>
            {
                Volatile.Write(ref isWaiting, false);
                Updated?.Invoke();
            });
        };
    }

    public bool IsRunning => scan.IsRunning;
    public string? Problem => scan.Problem;
    public void Start() => scan.Start();

    /// <summary>Ends the scan, and notes what it learned about the devices that were already saved.</summary>
    public void Stop()
    {
        scan.Stop();
        ScanMatch.Learn(scan.Found, gear.Connections);
    }

    public void Dispose() => Stop();

    /// <summary>In the order they're listed.</summary>
    public IReadOnlyList<(FoundDevice Device, ScanMatch Match)> Found =>
    [
        .. from device in scan.Found
           orderby KindName(device), device.Name
           select (device, ScanMatch.Of(device, gear.Connections.Devices)),
    ];

    public static string KindName(FoundDevice device) => DeviceProfile.Kinds.First(k => k.Kind == device.Kind).Name;

    /// <summary>Adds the new ones and gives the moved ones their new address. Then the receivers tell what their channels are called.</summary>
    public void Save(IEnumerable<FoundDevice> devices)
    {
        ScanMatch.Learn(scan.Found, gear.Connections);
        foreach (var device in devices.Select(d => ScanMatch.Save(d, gear.Connections)).OfType<DeviceProfile>().ToList())
            if (device.Kind == DeviceProfile.Shure) _ = gear.ReadNames(device);
    }
}

/// <summary>Settings › External Devices › Scan Network: what's on the network, with the ones to add picked from it.</summary>
public sealed class NetworkScanView : UserControl
{
    private readonly GearSearch search;
    private readonly HashSet<string> picked = [];
    private readonly Action close, addByAddress;

    public NetworkScanView(Gear gear, Action close, Action addByAddress)
    {
        (this.close, this.addByAddress) = (close, addByAddress);
        search = new(gear);
        search.Updated += Updated;
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        search.Start();
        Draw();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        search.Updated -= Updated;
        search.Dispose();
        base.OnDetachedFromVisualTree(e);
    }

    private void Updated() => Ui.DrawAfterPress(this, Draw);

    private void Draw()
    {
        var found = search.Found;
        var open = found.Where(f => !f.Match.IsAdded).ToList();
        var chosen = open.Where(f => picked.Contains(f.Device.Key)).ToList();
        bool all = open.Count > 0 && chosen.Count == open.Count;

        var select = Ui.Plain(all ? "Unselect All" : "Select All", () =>
        {
            if (all) picked.Clear();
            else picked.UnionWith(open.Select(f => f.Device.Key));
            Draw();
        }, enabled: open.Count > 0);
        var scan = Ui.Button(Ui.Row(6, Ui.Icon(search.IsRunning ? Icons.Stop : Icons.Wireless, 12), Ui.Text(search.IsRunning ? "Stop" : "Scan", 13, 500)), () =>
        {
            if (search.IsRunning) search.Stop();
            else search.Start();
        }, null, 7, Ui.Fill);
        AutomationProperties.SetName(scan, search.IsRunning ? "Stop" : "Scan");
        var card = Ui.Card("Network Scan", Ui.Split(
            Ui.Text(search.IsRunning ? "Scanning local network…" : found.Count == 0 ? "No devices discovered" : "Scan complete", 11, 400, Ui.Secondary), Ui.Row(8, select, scan)));
        var rows = (StackPanel)card.Child!;
        if (search.Problem is { } problem) rows.Children.Add(Ui.Split(Ui.Wrapped(problem, 11, new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A))), new Panel()));
        foreach (var kind in found.GroupBy(f => GearSearch.KindName(f.Device)))
        {
            var heading = Ui.Text(kind.Key, 11, 600, Ui.Secondary);
            heading.Margin = new(0, 6, 0, 0);
            rows.Children.Add(heading);
            foreach (var (device, match) in kind) rows.Children.Add(Row(device, match));
        }
        if (found.Count == 0) rows.Children.Add(Ui.Wrapped("No devices discovered yet.", 11));

        var hint = Ui.Card("Don't see a device?", Ui.Split(Ui.Wrapped(GearSearch.Hint, 11), Ui.Plain("Add by IP…", addByAddress)));
        int moved = chosen.Count(f => f.Match.HasMoved), added = chosen.Count - moved;
        var add = Ui.Prominent(Label(added, moved), () =>
        {
            search.Save(chosen.Select(f => f.Device));
            close();
        });
        add.IsEnabled = chosen.Count > 0;
        var end = Ui.Row(10);
        if (found.Count > 0 && chosen.Count == 0) end.Children.Add(Ui.Text(open.Count == 0 ? "Everything found is already added" : "Select devices to add", 11, 400, Ui.Secondary));
        end.Children.Add(add);
        Content = Ui.Column(16, card, hint, Ui.Split(Ui.Row(8, Ui.Plain("Cancel", close)), end));
    }

    private static string Label(int added, int moved)
    {
        string Devices(int n) => n == 1 ? "1 Device" : $"{n} Devices";
        return (added, moved) switch
        {
            (0, 0) => "Add Selected", (_, 0) => $"Add {Devices(added)}", (0, _) => $"Update {Devices(moved)}", _ => $"Add {added}, Update {moved}",
        };
    }

    private Control Row(FoundDevice device, ScanMatch match)
    {
        bool isPicked = !match.IsAdded && picked.Contains(device.Key);
        var title = Ui.Row(6, Ui.Text(device.Name, 13, 500, match.IsAdded ? Ui.Secondary : null));
        if (device.KnownModel?.IsPreview == true) title.Children.Add(Badge("Preview", Ui.Fill));
        if (match.IsAdded) title.Children.Add(Badge("Added", Ui.Fill));
        if (match.HasMoved) title.Children.Add(Badge("New IP", new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A), 0.3)));
        string detail = $"{device.Detail ?? device.KnownModel?.Name ?? device.Model ?? "Model unknown"} - {device.Endpoint}{(match.OldHost is { } old ? $" · was {old}" : "")}";
        var mark = Ui.Icon(isPicked || match.IsAdded ? Icons.CheckCircle : Icons.Record, 18, isPicked ? Ui.Accent : match.IsAdded ? Ui.Tertiary : Ui.Secondary);
        var row = Ui.Button(Ui.Split(Ui.Column(2, title, Ui.Text(detail, 11, 400, Ui.Secondary)), mark), () =>
        {
            if (!picked.Remove(device.Key)) picked.Add(device.Key);
            Draw();
        }, null, 8, Ui.Fill);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding, row.IsHitTestVisible, row.Focusable) =
            (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(12, 8), !match.IsAdded, !match.IsAdded);
        AutomationProperties.SetName(row, match.IsAdded ? $"{device.Name} is already added" : isPicked ? $"Deselect {device.Name}" : $"Select {device.Name}");
        return row;
    }

    internal static Border Badge(string text, IBrush color) => new()
    {
        Child = Ui.Text(text, 10, 500), Background = color, CornerRadius = new(8), Padding = new(6, 1), VerticalAlignment = VerticalAlignment.Center,
    };
}

/// <summary>Settings › ProPresenter: the ones on this network, tried as they're found.</summary>
public sealed class FoundProPresenterCard : UserControl
{
    private readonly Gear gear;
    private readonly ProPresenterScan scan;
    private readonly Action<ProPresenterProfile> add;
    private bool isWaiting;

    /// <param name="add">Opens a profile with the address filled in, to give it a name and password.</param>
    public FoundProPresenterCard(Gear gear, Action<ProPresenterProfile> add)
    {
        (this.gear, this.add) = (gear, add);
        scan = new(gear.Network, gear.Connections);
        scan.Changed += () =>
        {
            if (Interlocked.Exchange(ref isWaiting, true)) return;
            Dispatcher.UIThread.Post(() =>
            {
                Volatile.Write(ref isWaiting, false);
                Ui.DrawAfterPress(this, Draw);
            });
        };
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        if (!scan.IsRunning && scan.Found.Count == 0) scan.Start();
        Draw();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnDetachedFromVisualTree(e);
        // The page takes this out and puts it back whenever it draws itself again.
        Dispatcher.UIThread.Post(() =>
        {
            if (VisualRoot is null) scan.Stop();
        });
    }

    private void Draw()
    {
        var found = scan.Found;
        var again = Ui.Button(Ui.Row(6, Ui.Icon(Icons.Refresh, 12), Ui.Text(scan.IsRunning ? "Scanning…" : "Rescan", 13, 500)), scan.Start, null, 7, Ui.Fill);
        again.IsEnabled = !scan.IsRunning;
        AutomationProperties.SetName(again, "Rescan");
        var card = Ui.Card("Discovered ProPresenter", Ui.Split(
            Ui.Text(scan.IsRunning ? "Scanning for ProPresenter…" : found.Count == 0 ? "No ProPresenter instances discovered" : "Scan complete", 11, 400, Ui.Secondary), again));
        var rows = (StackPanel)card.Child!;
        foreach (var one in found) rows.Children.Add(Row(one));
        if (found.Count == 0) rows.Children.Add(Ui.Wrapped("No ProPresenter instances discovered yet.", 11));
        rows.Children.Add(Ui.Wrapped("Tip: Relay scans via Bonjour. Ensure ProPresenter’s network/remote control is enabled.", 11));
        Content = card;
    }

    private Control Row(FoundProPresenter one)
    {
        var (color, word) = one.Check switch
        {
            ProPresenterCheck.Checking => (Brushes.Yellow, "Validating…"), ProPresenterCheck.Answered => (Ui.Green, "Connected ✓"),
            ProPresenterCheck.Failed => (Ui.Red, one.Error ?? "Connection failed"), _ => (Ui.Tertiary, "Not validated"),
        };
        var dot = new Avalonia.Controls.Shapes.Ellipse { Width = 10, Height = 10, Fill = color, VerticalAlignment = VerticalAlignment.Center };
        var words = Ui.Column(2, Ui.Text(one.Name, 13, 500), Ui.Text($"{one.Endpoint}", 11, 400, Ui.Secondary), Ui.Wrapped(word, 11));
        var saved = gear.Connections.ProPresenter.FirstOrDefault(p => p.Endpoint == one.Endpoint);
        if (saved is not null) words.Children.Add(Ui.Text($"Already saved as {(saved.Name.Length > 0 ? saved.Name : "ProPresenter")}", 11, 400, Ui.Secondary));
        Control end = saved is not null ? NetworkScanView.Badge("Saved", Ui.Fill)
            : Ui.Glyph(Icons.Plus, "Add as Profile", () => add(ProPresenterProfile.Create(one.Name, one.Endpoint.Host, one.Endpoint.Port)), Ui.Accent, 16);
        return new Border { Child = Ui.Split(Ui.Row(12, dot, words), end), Background = Ui.Fill, CornerRadius = new(8), Padding = new(12, 8) };
    }
}
