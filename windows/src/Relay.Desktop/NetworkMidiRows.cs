using Avalonia;
using Avalonia.Controls;
using Avalonia.Threading;
using Relay.Core.Daw;
using Relay.Core.Midi;

namespace Relay.Desktop;

/// <summary>Connects to network MIDI on a DAW's computer, and points a DAW Transport tile at it.</summary>
internal sealed class NetworkMidiRows : StackPanel
{
    private readonly NetworkMidiPorts ports;
    private readonly bool isUsed;
    private readonly Action<int> use;
    private IDisposable? watching;
    private string? chosen, drawn;

    public NetworkMidiRows(NetworkMidiPorts ports, DawTransportSettings settings, Action<int> use)
    {
        (this.ports, this.use) = (ports, use);
        isUsed = settings.Input == NetworkMidiPorts.Port.Id && settings.Output == NetworkMidiPorts.Port.Id;
        Spacing = 8;
        Draw();
    }

    private void Draw()
    {
        var network = ports.Network;
        var peers = network.Peers;
        if (peers.All(p => p.Name != chosen || p.IsWanted || p.IsGuest)) chosen = null;
        string now = $"{network.IsOn} {network.IsOpen} {network.OpenProblem} {chosen} {string.Join('\n', peers)}";
        if (now == drawn) return;
        drawn = now;
        Children.Clear();
        Children.Add(Ui.Setting("This computer", network.IsOn ? Ui.Text($"On · {network.Name}", 13, 400, Ui.Secondary) : Ui.Plain("Turn on network MIDI", () =>
        {
            ports.TurnOn();
            Draw();
        })));
        if (network.IsOn)
        {
            Children.Add(Ui.Setting("Let others connect", Ui.Switch("Let others connect", network.IsOpen, on =>
            {
                ports.Open(on);
                Draw();
            })));
            Children.Add(Ui.Wrapped(network.OpenProblem is { } why ? $"Other computers can’t connect: {why}" : network.IsOpen
                ? $"Any computer on this network can connect to “{network.Name}” and send MIDI to Relay. If Windows asks, allow Relay on private networks."
                : "Turn this on to connect from the other computer, for example in Audio MIDI Setup on a Mac.", 11, Ui.Secondary));
        }
        foreach (var peer in peers.Where(p => p.IsWanted || p.IsGuest))
        {
            Children.Add(Ui.Setting(peer.Name, Ui.Row(8, Ui.Text(peer.IsGuest ? "Connected to this PC" : peer.IsConnected ? "Connected" : "Connecting…", 13, 400, Ui.Secondary), Ui.Plain("Disconnect", () =>
            {
                ports.Disconnect(peer.Name);
                Draw();
            }))));
            if (peer.Problem is { } problem && !peer.IsConnected) Children.Add(Ui.Wrapped(problem, 11, Ui.Secondary));
        }
        var others = peers.Where(p => !p.IsWanted && !p.IsGuest).ToList();
        if (others.Count > 0)
        {
            var connect = Ui.Plain("Connect", () =>
            {
                if (chosen is { } name) ports.Connect(name);
                Draw();
            });
            connect.IsEnabled = chosen is not null;
            Children.Add(Ui.Setting("DAW computer", Ui.Row(8, Ui.Choice<string?>("DAW computer", [(null, "Choose…"), .. others.Select(p => ((string?)p.Name, p.Name))], chosen, name =>
            {
                chosen = name;
                Draw();
            }), connect)));
        }
        else if (peers.Count == 0) Children.Add(Ui.Wrapped("No network MIDI sessions found on other computers.", 11, Ui.Secondary));
        if (network.IsOn && !isUsed) Children.Add(Ui.Plain("Use network MIDI for this tile", () => use(NetworkMidiPorts.Port.Id)));
    }

    private void OnChanged() => Dispatcher.UIThread.Post(() =>
    {
        if (watching is not null) Draw();
    });

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        ports.Network.Changed += OnChanged;
        watching = ports.Network.Watch();
        Draw();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        ports.Network.Changed -= OnChanged;
        watching?.Dispose();
        watching = null;
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>The steps for the DAW's computer.</summary>
    public static string Help(DawProfile daw) =>
        "DAW on a Mac: on that computer open Audio MIDI Setup, choose Window › Show MIDI Studio, then click the globe (Network). Add a session with +, tick Enabled, and set Who may connect to me to Anyone. "
        + "Here, turn on network MIDI, pick that computer and click Connect, then Use network MIDI for this tile."
        + (daw == DawProfile.ProTools
            ? " In Pro Tools on that computer: Setup › MIDI › MIDI Input Devices, enable the network session; Setup › Peripherals › MIDI Controllers, Type HUI, Receive From and Send To the network session."
            : " In the DAW, choose the network session as the control surface's MIDI input and output.");
}
