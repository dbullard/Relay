using System.Net;
using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Shares each DiGiCo console that's set up for it with its iPad, for as long as Relay is open.</summary>
public sealed class DigicoSharing(Connections connections, GearNetwork network, DigicoLines lines) : IDisposable
{
    private readonly Dictionary<string, DigicoRelay> relays = new(StringComparer.OrdinalIgnoreCase);
    private bool isOver;

    /// <summary>Set by tests, which mustn't change how the computer sleeps.</summary>
    public Action<bool> KeepAwake { get; init; } = Awake.Keep;

    public IpadShare Share(string deviceId) => IpadShare.From(connections.Settings(IpadShare.Key)?.Obj(deviceId));
    public void Set(string deviceId, IpadShare share) => connections.EditSettings(IpadShare.Key, all => all[deviceId] = share.ToJson());
    public RelayStatus? Status(string deviceId) => relays.GetValueOrDefault(deviceId)?.Status;

    /// <summary>The address this PC has towards the iPad or the console. With both wired and Wi-Fi those can differ.</summary>
    public string OwnAddress(string towards) =>
        (IPAddress.TryParse(towards.Trim(), out var there) ? network.OwnAddress(there) : null)?.ToString() ?? "this PC's IP address";

    /// <summary>The consoles an iPad is using through this PC right now.</summary>
    public IReadOnlyList<string> Sharing =>
    [
        .. connections.Devices.Where(d => Status(d.Id)?.Phase == RelayPhase.Running)
            .Select(d => d.Name.Trim() is { Length: > 0 } name ? name : "DiGiCo console").Order(StringComparer.CurrentCultureIgnoreCase),
    ];

    /// <summary>Starts, changes and ends the sharing to match what's saved.</summary>
    public void Match()
    {
        if (isOver) return;
        var wanted = new Dictionary<string, (Endpoint Console, int ReplyPort, IpadShare Share)>(StringComparer.OrdinalIgnoreCase);
        foreach (var device in connections.Devices)
        {
            if (device is not { Kind: DeviceProfile.Console, IsEnabled: true, Model.Id: "DiGiCo" } || device.Endpoint.Host.Trim() is not { Length: > 0 } host) continue;
            var share = Share(device.Id);
            if (share.IsEnabled && share.Problem(device.DigicoReplyPort) is null)
                wanted[device.Id] = (new(host, device.Endpoint.Port > 0 ? device.Endpoint.Port : 9000), device.DigicoReplyPort, share);
        }
        foreach (var (id, relay) in relays.ToList())
        {
            if (wanted.TryGetValue(id, out var same) && same == (relay.Console, relay.ReplyPort, relay.Share)) continue;
            relay.Dispose();
            relays.Remove(id);
        }
        bool wasOn = isAwake;
        foreach (var (id, (console, port, share)) in wanted)
            if (!relays.ContainsKey(id)) relays[id] = new(console, port, share, lines, network);
        isAwake = relays.Count > 0;
        if (isAwake != wasOn) KeepAwake(isAwake);
    }

    private bool isAwake;

    public void Dispose()
    {
        isOver = true;
        foreach (var relay in relays.Values) relay.Dispose();
        relays.Clear();
        if (isAwake) KeepAwake(isAwake = false);
    }
}

/// <summary>Keeps the PC from going to sleep by itself. The screen may still turn off.</summary>
public static partial class Awake
{
    private const uint Continuous = 0x80000000, SystemRequired = 1;

    [LibraryImport("kernel32.dll")] private static partial uint SetThreadExecutionState(uint flags);

    /// <summary>It lasts as long as the thread that asks, so only the window's asks.</summary>
    public static void Keep(bool on)
    {
        if (OperatingSystem.IsWindows()) SetThreadExecutionState(on ? Continuous | SystemRequired : Continuous);
    }
}

/// <summary>The part of a DiGiCo console's settings that shares it with a DiGiCo iPad. What's set here counts at once.</summary>
public sealed class DigicoShareCard : UserControl
{
    private static readonly IBrush Orange = new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A)).ToImmutable();
    private readonly Gear gear;
    private readonly DeviceProfile device;
    private readonly ContentControl status = new();
    private readonly DispatcherTimer clock = new() { Interval = TimeSpan.FromSeconds(1) };

    public DigicoShareCard(Gear gear, DeviceProfile device)
    {
        (this.gear, this.device) = (gear, device);
        clock.Tick += (_, _) => DrawStatus();
        Draw();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        clock.Start();
        DrawStatus();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        clock.Stop();
        base.OnDetachedFromVisualTree(e);
    }

    private IpadShare Share => gear.Sharing.Share(device.Id);

    private void Change(IpadShare share)
    {
        if (share == Share) return;
        gear.Sharing.Set(device.Id, share);
        // Leaving a field for a button would lose the press if the button were gone by then.
        Dispatcher.UIThread.Post(Draw);
    }

    private void Draw()
    {
        var share = Share;
        var rows = new List<Control?>
        {
            Toggle("Share this console with a DiGiCo iPad", share.IsEnabled, on => Change(Share with { IsEnabled = on })),
            Note("The console enables only one DiGiCo Pad, and Relay uses it. With sharing on, the DiGiCo iPad connects to this PC instead and Relay passes its control through, so both work at once."),
        };
        if (share.IsEnabled)
        {
            rows.Add(Ui.Setting("iPad IP address", Typed("iPad IP address", share.Host, 150, "192.168.1.50", v => Change(Share with { Host = v }))));
            rows.Add(Ui.Setting("iPad sends to port", Port("iPad sends to port", share.ListenPort, port => Change(Share with { ListenPort = port }))));
            rows.Add(Ui.Setting("iPad listens on port", Port("iPad listens on port", share.IpadPort, port => Change(Share with { IpadPort = port }))));
            rows.Add(Toggle("Announce this PC to the DiGiCo iPad as the console", share.Announces, on => Change(Share with { Announces = on })));
            rows.Add(Note("Passes the console's network announcement on to the DiGiCo iPad only, with this PC's address in it, so the app finds a console where it connects. Turn it off if the iPad app connects without it."));
            if (share.Problem(device.DigicoReplyPort) is { } problem) rows.Add(Ui.Wrapped(problem, 11, Orange));
            else
            {
                rows.Add(Note($"In the DiGiCo app on the DiGiCo iPad, connect to this PC instead of the console:\n•  Console IP: {gear.Sharing.OwnAddress(share.Host)}\n•  Port the app sends to: {share.ListenPort}\n•  Port the app listens on: {share.IpadPort}"));
                rows.Add(Note($"On the console, the DiGiCo Pad entry points at this PC ({gear.Sharing.OwnAddress(device.Endpoint.Host)}). It receives on port {device.Endpoint.Port} and sends to port {device.DigicoReplyPort}, the two ports above. Use that entry's ports here, which can differ from the console's other OSC entries."));
                (status.Parent as Panel)?.Children.Remove(status);
                rows.Add(status);
            }
            rows.Add(Note("This PC stays awake while sharing is on. If it sleeps or Relay quits, the iPad loses the console until it's switched back to a direct connection."));
        }
        Content = Ui.Card("DiGiCo iPad Sharing", [.. rows]);
        DrawStatus();
    }

    private void DrawStatus()
    {
        if (gear.Sharing.Status(device.Id) is not { } s)
        {
            status.Content = gear.Connections.Device(device.Id) is null ? Note("Save the console to start sharing.") : device.IsEnabled ? null : Note("Turn the console on to start sharing.");
            return;
        }
        var lines = Ui.Column(2, s.Phase switch
        {
            RelayPhase.Running => Ui.Row(6, Ui.Icon(Icons.Swap, 13, Ui.Green), Ui.Text("Relaying", 12, 600, Ui.Green)),
            RelayPhase.Failed => Ui.Wrapped(s.Failure ?? "", 12, Ui.Red),
            _ => Ui.Text("Stopped", 12, 600, Ui.Secondary),
        });
        lines.Children.Add(Note($"From console: {Heard(s.FromConsole, s.ConsoleAt)}"));
        lines.Children.Add(Note($"From iPad: {Heard(s.FromIpad, s.IpadAt)}"));
        if (Share.Announces) lines.Children.Add(s.AnnouncementProblem is { } problem ? Ui.Wrapped(problem, 11, Orange) : Note($"Console announcements passed on: {s.Announcements}"));
        if (s.Meters > 0 || s.MetersGivenUp > 0) lines.Children.Add(Note($"Relay meters: {s.Meters}{(s.MetersGivenUp > 0 ? $", {s.MetersGivenUp} given up to the iPad" : "")}"));
        if (s.FromOthers > 0) lines.Children.Add(Ui.Wrapped($"Ignored {s.FromOthers} packets from {s.Other}. Check the iPad IP address.", 11, Orange));
        status.Content = lines;
    }

    private string Heard(int count, DateTimeOffset? at)
    {
        if (at is not { } last) return "nothing yet";
        int seconds = Math.Max(0, (int)(gear.Network.Now() - last).TotalSeconds);
        return $"{count} packets, last {(seconds < 1 ? "just now" : $"{seconds} s ago")}";
    }

    private static TextBlock Note(string text) => Ui.Wrapped(text, 11);
    private static Grid Toggle(string label, bool on, Action<bool> set) => Ui.Setting(label, Ui.Switch(label, on, set));

    private static TextBox Port(string label, int value, Action<int> set) =>
        Typed(label, value.ToString(), 80, null, text => set(int.TryParse(text, out int port) ? Math.Clamp(port, 1, 65535) : value));

    /// <summary>Counts once it's finished: half an address can be another device's.</summary>
    private static TextBox Typed(string label, string value, double width, string? hint, Action<string> set)
    {
        var box = Ui.Field(label, value, _ => { }, hint);
        (box.Width, box.HorizontalAlignment) = (width, HorizontalAlignment.Right);
        box.LostFocus += (_, _) => set((box.Text ?? "").Trim());
        box.KeyDown += (_, e) =>
        {
            if (e.Key != Key.Enter) return;
            e.Handled = true;
            set((box.Text ?? "").Trim());
        };
        return box;
    }
}
