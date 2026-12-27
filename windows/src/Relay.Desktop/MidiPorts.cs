using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia.Threading;

namespace Relay.Desktop;

/// <param name="Id">Saved in dashboards. It comes from the name, so it's the same after a restart or on another PC with the same device.</param>
public sealed record MidiPort(int Id, string Name);

/// <summary>This computer's MIDI devices. Tests hand the app a stand-in.</summary>
public interface IMidiPorts : IDisposable
{
    IReadOnlyList<MidiPort> Inputs { get; }
    IReadOnlyList<MidiPort> Outputs { get; }

    /// <summary>Sends one complete message. False when the destination isn't there.</summary>
    /// <param name="destination">A port's id, or null for the first one.</param>
    bool Send(byte[] message, int? destination);

    /// <summary>
    /// Listens to every input until the result is disposed. <paramref name="received"/> gets the port's name, one
    /// complete message, SysEx included, and how long ago it came in. It's called on the window's thread.
    /// </summary>
    IDisposable Listen(Action<string, byte[], TimeSpan> received);

    /// <summary>Notices devices that were plugged in or taken out. Called every few seconds.</summary>
    void Refresh();
}

/// <summary>MIDI through Windows' own winmm. Elsewhere there are no ports.</summary>
public sealed class WindowsMidiPorts : IMidiPorts
{
    public const string Synth = "Microsoft GS Wavetable Synth";
    private const int BufferSize = 4096, BufferCount = 4;
    private const uint CallbackFunction = 0x30000, InData = 0x3C3, InLongData = 0x3C4, Done = 1;

    // Timecode is sent from a thread of its own.
    private readonly Lock gate = new();
    private readonly Dictionary<string, IntPtr> outputs = [];
    private readonly List<(IntPtr Header, IntPtr Data, IntPtr Output)> sending = [];
    private readonly List<Input> inputs = [];
    private readonly List<Action<string, byte[], TimeSpan>> listeners = [];
    // Kept here so the garbage collector never takes the callback while Windows can still call it.
    private readonly InputCallback callback;
    private List<string> openedInputs = [];

    public WindowsMidiPorts() => callback = OnInput;

    public IReadOnlyList<MidiPort> Inputs => Ports(InputNames());
    public IReadOnlyList<MidiPort> Outputs => Ports(OutputNames());

    /// <summary>Two of the same device get a number, in the order Windows lists them.</summary>
    public static IReadOnlyList<MidiPort> Ports(IEnumerable<string> names)
    {
        var seen = new Dictionary<string, int>();
        return names.Select(name =>
        {
            int count = seen[name] = seen.GetValueOrDefault(name) + 1;
            string unique = count == 1 ? name : $"{name} ({count})";
            return new MidiPort(IdOf(unique), unique);
        }).ToList();
    }

    public static int IdOf(string name)
    {
        uint hash = 2166136261;
        foreach (char c in name) hash = (hash ^ c) * 16777619;
        return (int)(hash & 0x7FFFFFFF);
    }

    private static List<string> InputNames()
    {
        var names = new List<string>();
        if (!OperatingSystem.IsWindows()) return names;
        for (uint i = 0, count = midiInGetNumDevs(); i < count; i++)
            names.Add(midiInGetDevCaps(i, out var caps, (uint)Marshal.SizeOf<InCaps>()) == 0 ? caps.Name : $"MIDI input {i + 1}");
        return names;
    }

    private static List<string> OutputNames()
    {
        var names = new List<string>();
        if (!OperatingSystem.IsWindows()) return names;
        for (uint i = 0, count = midiOutGetNumDevs(); i < count; i++)
            names.Add(midiOutGetDevCaps(i, out var caps, (uint)Marshal.SizeOf<OutCaps>()) == 0 ? caps.Name : $"MIDI output {i + 1}");
        return names;
    }

    // Sending

    public bool Send(byte[] message, int? destination)
    {
        if (message.Length == 0) return false;
        var ports = Outputs;
        // Windows' built-in synth comes first in its list, but it's a sound player, not gear, so it's only used when chosen.
        var port = destination is { } id ? ports.FirstOrDefault(p => p.Id == id) : ports.FirstOrDefault(p => p.Name != Synth);
        if (port is null) return false;
        lock (gate)
        {
            FreeSent();
            if (SendTo(port, ports, message)) return true;
            // The device may have been unplugged and put back since it was opened.
            CloseOutput(port.Name);
            return SendTo(port, ports, message);
        }
    }

    private bool SendTo(MidiPort port, IReadOnlyList<MidiPort> ports, byte[] message)
    {
        if (!outputs.TryGetValue(port.Name, out var output))
        {
            if (midiOutOpen(out output, (uint)ports.ToList().IndexOf(port), IntPtr.Zero, IntPtr.Zero, 0) != 0) return false;
            outputs[port.Name] = output;
        }
        if (message[0] != 0xF0 && message.Length <= 3)
        {
            uint packed = 0;
            for (int i = 0; i < message.Length; i++) packed |= (uint)message[i] << (8 * i);
            return midiOutShortMsg(output, packed) == 0;
        }
        var data = Marshal.AllocHGlobal(message.Length);
        Marshal.Copy(message, 0, data, message.Length);
        var header = MakeHeader(data, message.Length);
        if (midiOutPrepareHeader(output, header, HeaderSize) == 0)
        {
            if (midiOutLongMsg(output, header, HeaderSize) == 0)
            {
                // Windows still reads the memory after this returns; it's freed once it says it's done.
                sending.Add((header, data, output));
                return true;
            }
            _ = midiOutUnprepareHeader(output, header, HeaderSize);
        }
        Free(header, data);
        return false;
    }

    private void FreeSent()
    {
        foreach (var sent in sending.Where(s => (Marshal.PtrToStructure<Header>(s.Header).Flags & Done) != 0).ToList())
        {
            _ = midiOutUnprepareHeader(sent.Output, sent.Header, HeaderSize);
            Free(sent.Header, sent.Data);
            sending.Remove(sent);
        }
    }

    private void CloseOutput(string name)
    {
        if (!outputs.Remove(name, out var output)) return;
        _ = midiOutReset(output);
        foreach (var sent in sending.Where(s => s.Output == output).ToList())
        {
            _ = midiOutUnprepareHeader(output, sent.Header, HeaderSize);
            Free(sent.Header, sent.Data);
            sending.Remove(sent);
        }
        _ = midiOutClose(output);
    }

    // Receiving

    private sealed class Input
    {
        public required string Name { get; init; }
        public IntPtr Handle { get; set; }
        public List<(IntPtr Header, IntPtr Data)> Buffers { get; } = [];
        /// <summary>A SysEx that is longer than one buffer arrives in parts.</summary>
        public List<byte> SysEx { get; } = [];
    }

    public IDisposable Listen(Action<string, byte[], TimeSpan> received)
    {
        listeners.Add(received);
        if (listeners.Count == 1) OpenInputs();
        return new Ending(() =>
        {
            listeners.Remove(received);
            if (listeners.Count == 0) CloseInputs();
        });
    }

    public void Refresh()
    {
        if (listeners.Count == 0 || InputNames().SequenceEqual(openedInputs)) return;
        CloseInputs();
        OpenInputs();
    }

    private void OpenInputs()
    {
        openedInputs = InputNames();
        var ports = Ports(openedInputs);
        for (int i = 0; i < ports.Count; i++)
        {
            var input = new Input { Name = ports[i].Name };
            inputs.Add(input);
            // Another program can have the port to itself. The others still open.
            if (midiInOpen(out var handle, (uint)i, callback, inputs.Count - 1, CallbackFunction) != 0) continue;
            input.Handle = handle;
            for (int b = 0; b < BufferCount; b++)
            {
                var data = Marshal.AllocHGlobal(BufferSize);
                var header = MakeHeader(data, BufferSize);
                input.Buffers.Add((header, data));
                _ = midiInPrepareHeader(handle, header, HeaderSize);
                _ = midiInAddBuffer(handle, header, HeaderSize);
            }
            _ = midiInStart(handle);
        }
    }

    private void CloseInputs()
    {
        var closing = inputs.ToList();
        inputs.Clear();
        openedInputs = [];
        foreach (var input in closing.Where(i => i.Handle != IntPtr.Zero))
        {
            _ = midiInReset(input.Handle);
            foreach (var (header, data) in input.Buffers)
            {
                _ = midiInUnprepareHeader(input.Handle, header, HeaderSize);
                Free(header, data);
            }
            _ = midiInClose(input.Handle);
        }
    }

    /// <summary>Runs on a thread of Windows' own, which mustn't call back into winmm: everything moves to the window's thread.</summary>
    private void OnInput(IntPtr handle, uint kind, nint index, IntPtr first, IntPtr second)
    {
        // The window can be busy for a moment, and timecode has to know when it really came.
        long at = Stopwatch.GetTimestamp();
        if (kind == InData)
        {
            uint packed = (uint)(ulong)first;
            var bytes = new[] { (byte)packed, (byte)(packed >> 8), (byte)(packed >> 16) }[..LengthOf((byte)packed)];
            Dispatcher.UIThread.Post(() => Received(handle, (int)index, bytes, at));
        }
        else if (kind == InLongData)
        {
            var header = Marshal.PtrToStructure<Header>(first);
            // Closing the port hands every buffer back empty.
            if (header.Recorded == 0) return;
            var part = new byte[header.Recorded];
            Marshal.Copy(header.Data, part, 0, part.Length);
            Dispatcher.UIThread.Post(() =>
            {
                if (index >= inputs.Count || inputs[(int)index] is not { } input || input.Handle != handle) return;
                _ = midiInAddBuffer(handle, first, HeaderSize);
                if (part[0] == 0xF0) input.SysEx.Clear();
                input.SysEx.AddRange(part);
                if (part[^1] != 0xF7) return;
                byte[] whole = [.. input.SysEx];
                input.SysEx.Clear();
                Received(handle, (int)index, whole, at);
            });
        }
    }

    private void Received(IntPtr handle, int index, byte[] message, long at)
    {
        if (index >= inputs.Count || inputs[index].Handle != handle) return;
        foreach (var listener in listeners.ToList()) listener(inputs[index].Name, message, Stopwatch.GetElapsedTime(at));
    }

    public static int LengthOf(byte status) => status switch
    {
        >= 0xF8 or 0xF6 => 1, 0xF1 or 0xF3 => 2, 0xF2 => 3, >= 0xF0 => 1, >= 0xC0 and < 0xE0 => 2, _ => 3,
    };

    public void Dispose()
    {
        listeners.Clear();
        CloseInputs();
        lock (gate)
            foreach (string name in outputs.Keys.ToList()) CloseOutput(name);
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

    // winmm

    private static readonly uint HeaderSize = (uint)Marshal.SizeOf<Header>();

    private static IntPtr MakeHeader(IntPtr data, int length)
    {
        var header = Marshal.AllocHGlobal(Marshal.SizeOf<Header>());
        Marshal.StructureToPtr(new Header { Data = data, Length = (uint)length, Recorded = (uint)length }, header, false);
        return header;
    }

    private static void Free(IntPtr header, IntPtr data)
    {
        Marshal.FreeHGlobal(header);
        Marshal.FreeHGlobal(data);
    }

    /// <summary>MIDIHDR. Windows' own header packs it without gaps, on 64-bit too.</summary>
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct Header
    {
        public IntPtr Data;
        public uint Length, Recorded;
        public IntPtr User;
        public uint Flags;
        public IntPtr Next, Reserved;
        public uint Offset;
        public IntPtr R0, R1, R2, R3, R4, R5, R6, R7;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct InCaps
    {
        public ushort Maker, Product;
        public uint Driver;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        public uint Support;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct OutCaps
    {
        public ushort Maker, Product;
        public uint Driver;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        public ushort Technology, Voices, Notes, ChannelMask;
        public uint Support;
    }

    private delegate void InputCallback(IntPtr handle, uint kind, nint instance, IntPtr first, IntPtr second);

    [DllImport("winmm.dll")] private static extern uint midiInGetNumDevs();
    [DllImport("winmm.dll")] private static extern uint midiOutGetNumDevs();
    [DllImport("winmm.dll", CharSet = CharSet.Unicode, EntryPoint = "midiInGetDevCapsW")] private static extern uint midiInGetDevCaps(nuint device, out InCaps caps, uint size);
    [DllImport("winmm.dll", CharSet = CharSet.Unicode, EntryPoint = "midiOutGetDevCapsW")] private static extern uint midiOutGetDevCaps(nuint device, out OutCaps caps, uint size);
    [DllImport("winmm.dll")] private static extern uint midiInOpen(out IntPtr handle, uint device, InputCallback callback, nint instance, uint flags);
    [DllImport("winmm.dll")] private static extern uint midiInPrepareHeader(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint midiInUnprepareHeader(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint midiInAddBuffer(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint midiInStart(IntPtr handle);
    [DllImport("winmm.dll")] private static extern uint midiInReset(IntPtr handle);
    [DllImport("winmm.dll")] private static extern uint midiInClose(IntPtr handle);
    [DllImport("winmm.dll")] private static extern uint midiOutOpen(out IntPtr handle, uint device, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] private static extern uint midiOutShortMsg(IntPtr handle, uint message);
    [DllImport("winmm.dll")] private static extern uint midiOutPrepareHeader(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint midiOutUnprepareHeader(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint midiOutLongMsg(IntPtr handle, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint midiOutReset(IntPtr handle);
    [DllImport("winmm.dll")] private static extern uint midiOutClose(IntPtr handle);
}
