using System.Diagnostics;
using Avalonia.Threading;
using Relay.Core.Midi;

namespace Relay.Desktop;

/// <summary>This computer's MIDI devices, and network MIDI as one more once it's turned on.</summary>
public sealed class NetworkMidiPorts : IMidiPorts
{
    public static readonly MidiPort Port = new(WindowsMidiPorts.IdOf("Network MIDI"), "Network MIDI");

    private readonly IMidiPorts local;
    private readonly AppSettings settings;
    private readonly List<Action<string, byte[], TimeSpan>> listeners = [];

    public NetworkMidi Network { get; }

    public NetworkMidiPorts(IMidiPorts local, NetworkMidi network, AppSettings settings)
    {
        (this.local, Network, this.settings) = (local, network, settings);
        network.Received += OnReceived;
        if (settings.NetworkMidi) network.TurnOn();
        if (settings.NetworkMidi) foreach (string name in settings.NetworkMidiComputers) network.Connect(name);
        if (settings.NetworkMidi && settings.NetworkMidiIsOpen) network.Open(true);
    }

    public IReadOnlyList<MidiPort> Inputs => WithNetwork(local.Inputs);
    public IReadOnlyList<MidiPort> Outputs => WithNetwork(local.Outputs);

    private IReadOnlyList<MidiPort> WithNetwork(IReadOnlyList<MidiPort> ports) => Network.IsOn ? [.. ports, Port] : ports;

    public void TurnOn()
    {
        Network.TurnOn();
        Save();
    }

    public void Connect(string name)
    {
        Network.Connect(name);
        Save();
    }

    public void Disconnect(string name)
    {
        Network.Disconnect(name);
        Save();
    }

    /// <summary>Lets other computers connect to this one, or stops that.</summary>
    public void Open(bool open)
    {
        Network.Open(open);
        settings.NetworkMidiIsOpen = open;
        Save();
    }

    private void Save()
    {
        (settings.NetworkMidi, settings.NetworkMidiComputers) = (Network.IsOn, [.. Network.Wanted]);
        settings.Save();
    }

    public bool Send(byte[] message, int? destination)
    {
        if (destination == Port.Id) return Network.Send(message);
        // The first port is used when none is chosen, and network MIDI comes last.
        if (destination is null && Network.IsOn && local.Outputs.All(p => p.Name == WindowsMidiPorts.Synth)) return Network.Send(message);
        return local.Send(message, destination);
    }

    public IDisposable Listen(Action<string, byte[], TimeSpan> received)
    {
        listeners.Add(received);
        var here = local.Listen(received);
        return new Ending(() =>
        {
            listeners.Remove(received);
            here.Dispose();
        });
    }

    private void OnReceived(byte[] message, long at) => Dispatcher.UIThread.Post(() =>
    {
        foreach (var listener in listeners.ToList()) listener(Port.Name, message, Stopwatch.GetElapsedTime(at));
    });

    public void Refresh() => local.Refresh();

    public void Dispose()
    {
        Network.Dispose();
        listeners.Clear();
        local.Dispose();
    }

    private sealed class Ending(Action end) : IDisposable
    {
        private Action? end = end;
        public void Dispose()
        {
            end?.Invoke();
            end = null;
        }
    }
}
