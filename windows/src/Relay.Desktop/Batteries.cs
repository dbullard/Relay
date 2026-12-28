using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Connects battery levels in channel names to the app's receivers, consoles and Live Mode.</summary>
public sealed class Batteries : IDisposable
{
    private readonly Gear gear;
    private readonly AutomationRuntime runtime;
    private readonly DashboardSession session;
    private readonly Dictionary<string, (object Route, IDisposable? Lease)> held = [];
    private readonly CancellationTokenSource closing = new();
    private bool isAsking;

    public BatteryNames Names { get; }

    public Batteries(Gear gear, DashboardSession session, AutomationRuntime runtime, Func<string> computerId, Action<string, string> announce)
    {
        (this.gear, this.session, this.runtime) = (gear, session, runtime);
        Names = new(gear.Connections)
        {
            Send = Send, Read = Read, Hold = Hold, Mics = () => Mics(sinceStart: true), AskForMicNames = AskForMicNames, KeepReceivers = Keep, Announce = announce, ComputerId = computerId,
            Now = () => gear.Network.Now(),
        };
        gear.ConsoleNameRead += OnConsoleName;
    }

    /// <summary>Like anything an automation sends, a rename waits for Live Mode, Hold, Sandbox Mode and another computer.</summary>
    private BatteryNameHold? Hold() => runtime.RunnerHold?.Invoke() is { } elsewhere ? new(elsewhere, IsElsewhere: true)
        : AutomationSandbox.Shared.IsOn ? new("Paused in Sandbox Mode") : runtime.IsHeld ? new("Paused while automations are held") : session.IsLive ? null : BatteryNames.NotLive;

    private async Task<string?> Send(DeviceProfile console, int input, string name)
    {
        var result = await ConsoleCommands.Send(console, [new ConsoleCommand.ChannelName(input, name)], gear.Network, closing.Token, gear.Connections.Secret(console.Id));
        if (result.NewCertificate is { } certificate && gear.Connections.Device(console.Id) is { } saved)
        {
            saved.Json["consoleTLSCertificateSHA256"] = certificate;
            gear.Connections.Put("devices", saved);
        }
        return result.Failure;
    }

    /// <summary>From a connection that's open anyway. This never opens one.</summary>
    public BatteryReading Read(DeviceProfile receiver, int channel) => gear.RunningShure(receiver) is not { IsConnected: true } open ? default
        : open.State[channel] is { } c ? new(true, c.IsOn(gear.Network.Now()), c.BatteryPercent, c.IsBatteryApproximate) : new(true);

    /// <param name="sinceStart">Leaves out names that are only remembered from before.</param>
    public IReadOnlyList<MicChannel> Mics(bool sinceStart = false) =>
    [
        .. from device in gear.Connections.Devices
           where device.IsMicReceiver()
           let open = gear.RunningShure(device)
           from channel in Enumerable.Range(1, device.Channels)
           let c = open?.State[channel]
           let name = c?.Name ?? (sinceStart ? null : device.ChannelName(channel)) ?? ""
           where !sinceStart || name.Length > 0
           select new MicChannel(device.Id, channel, name, open?.IsConnected == true && c?.IsOn(gear.Network.Now()) == true),
    ];

    private void Keep(IReadOnlyCollection<DeviceProfile> receivers)
    {
        var wanted = receivers.ToDictionary(r => r.Id.ToUpperInvariant());
        foreach (var (id, (route, lease)) in held.ToList())
        {
            if (wanted.TryGetValue(id, out var same) && (same.Route, same.IsEnabled).Equals(route)) continue;
            held.Remove(id);
            lease?.Dispose();
        }
        foreach (var (id, receiver) in wanted)
            if (!held.ContainsKey(id)) held[id] = ((receiver.Route, receiver.IsEnabled), gear.HoldShure(receiver));
    }

    /// <summary>Connects to every mic receiver long enough to hear its names.</summary>
    private async void AskForMicNames()
    {
        if (isAsking) return;
        isAsking = true;
        var leases = gear.Connections.Devices.Where(d => d.IsMicReceiver()).Select(gear.HoldShure).ToList();
        try { await Task.Delay(TimeSpan.FromSeconds(15), closing.Token); }
        catch (OperationCanceledException) { }
        foreach (var lease in leases) lease?.Dispose();
        isAsking = false;
    }

    private void OnConsoleName(Endpoint endpoint, string model, int input, string name)
    {
        foreach (string id in gear.Connections.Devices.Where(d => d.Kind == DeviceProfile.Console && d.Endpoint == endpoint && d.Model?.Id == model).Select(d => d.Id).ToList()) Names.NameRead(id, input, name);
    }

    /// <summary>Reads a console's input names until it's disposed. It only asks.</summary>
    public IDisposable? ReadNames(DeviceProfile console)
    {
        if (!console.IsEnabled || console.Endpoint.Host.Length == 0) return null;
        if (ConsoleNames.CanRead(console))
        {
            var stop = CancellationTokenSource.CreateLinkedTokenSource(closing.Token);
            _ = ConsoleNames.Read(console, gear.Network, (input, name) => Names.NameRead(console.Id, input, name), stop.Token);
            return new Ending(() =>
            {
                stop.Cancel();
                stop.Dispose();
            });
        }
        if (gear.HoldMeters(console) is not (var lease, ConsoleMeterSource source)) return null;
        var reader = new object();
        // Another tile may have read them already.
        foreach (var (input, name) in source.Names.ToList()) Names.NameRead(console.Id, input, name);
        source.WantNames(reader, true);
        return new Ending(() =>
        {
            source.WantNames(reader, false);
            lease.Dispose();
        });
    }

    private sealed class Ending(Action end) : IDisposable
    {
        private Action? end = end;
        public void Dispose() => Interlocked.Exchange(ref end, null)?.Invoke();
    }

    public void Dispose()
    {
        gear.ConsoleNameRead -= OnConsoleName;
        Names.Dispose();
        closing.Cancel();
    }
}
