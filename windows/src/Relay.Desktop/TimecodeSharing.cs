using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>Shares timecode this computer hears with linked computers. Which one is chosen in Settings › Linked Computers.</summary>
public sealed class TimecodeShare : IDisposable
{
    private readonly AppSettings settings;
    private readonly Timecodes timecodes;
    private readonly LinkService link;
    private readonly Func<long> clock;
    private readonly IPAddress? listenOn;
    private IDisposable? held;
    private volatile ITimecodeStream? stream;
    private LinkTimecodeSource? sending;

    /// <param name="listenOn">Tests stay inside this computer.</param>
    public TimecodeShare(AppSettings settings, Timecodes timecodes, LinkService link, Func<long> clock, IPAddress? listenOn = null)
    {
        (this.settings, this.timecodes, this.link, this.clock, this.listenOn) = (settings, timecodes, link, clock, listenOn);
        link.TimecodeAsked = (computer, secret) => sending?.Open(computer, secret);
        link.Unlinked += computer => sending?.Close(computer);
        Apply();
    }

    /// <summary>Null while nothing is shared. Never another computer: timecode isn't passed on.</summary>
    public TimecodeSource? Source { get; private set; }
    public bool IsSharing => sending is not null;

    public void Choose(TimecodeSource? source)
    {
        (settings.TimecodeShared, settings.TimecodeSharedName) = (source?.ToStored(), source?.DeviceName);
        settings.Save();
        Apply();
    }

    private void Apply()
    {
        Source = TimecodeSource.Stored(settings.TimecodeShared, settings.TimecodeSharedName) is { Link: null } chosen ? chosen : null;
        var before = held;
        (held, stream) = Source is { } source ? timecodes.Hold(source) : default;
        before?.Dispose();
        if (Source is null)
        {
            sending?.Dispose();
            sending = null;
        }
        else if (sending is null)
        {
            try { sending = new(now => stream?.Anchor(now), clock, listenOn); }
            catch (SocketException) { }
        }
        link.ShareTimecode(IsSharing);
    }

    public void Dispose()
    {
        sending?.Dispose();
        sending = null;
        held?.Dispose();
        (held, stream) = (null, null);
    }
}

/// <summary>
/// Sends timecode from a linked computer, or from sound, as MIDI timecode, so lights, video and DAWs can follow it.
/// A Windows app can't make a MIDI port of its own, so it needs an output to send to.
/// </summary>
public sealed partial class TimecodeOut : IDisposable
{
    private static readonly TimeSpan Idle = TimeSpan.FromMilliseconds(20), Spin = TimeSpan.FromMilliseconds(1.5);

    private readonly AppSettings settings;
    private readonly Timecodes timecodes;
    private readonly Func<byte[], int?, bool> send;
    private readonly Func<long> clock;
    private IDisposable? held;
    private CancellationTokenSource? running;
    private volatile bool failed;

    public TimecodeOut(AppSettings settings, Timecodes timecodes, Func<byte[], int?, bool> send, Func<long> clock)
    {
        (this.settings, this.timecodes, this.send, this.clock) = (settings, timecodes, send, clock);
        Apply();
    }

    /// <summary>Null while nothing is sent.</summary>
    public TimecodeSource? Source { get; private set; }
    public int? Output => settings.TimecodeOutput;
    public string? OutputName => settings.TimecodeOutputName;

    public void Choose(TimecodeSource? source)
    {
        (settings.TimecodeSent, settings.TimecodeSentName) = (source?.ToStored(), source?.LinkName ?? source?.DeviceName);
        settings.Save();
        Apply();
    }

    public void ChooseOutput(MidiPort? output)
    {
        (settings.TimecodeOutput, settings.TimecodeOutputName) = (output?.Id, output?.Name);
        settings.Save();
        Apply();
    }

    private void Apply()
    {
        Source = TimecodeSource.Stored(settings.TimecodeSent, settings.TimecodeSentName) is { } chosen && (chosen.Link ?? chosen.Device) is not null ? chosen : null;
        Stop();
        timecodes.SendsTo = Source is null ? null : OutputName;
        if (Source is not { } source || Output is not { } output) return;
        (held, var stream) = timecodes.Hold(source);
        running = new();
        var token = running.Token;
        new Thread(() => Run(stream, output, token)) { IsBackground = true, Priority = ThreadPriority.Highest, Name = "Timecode out" }.Start();
    }

    private void Stop()
    {
        running?.Cancel();
        running = null;
        held?.Dispose();
        held = null;
        failed = false;
    }

    private void Run(ITimecodeStream stream, int output, CancellationToken stop)
    {
        // Without this, Windows wakes a waiting thread only 64 times a second. Quarter frames come up to 120 times.
        if (OperatingSystem.IsWindows()) _ = timeBeginPeriod(1);
        try
        {
            var generator = new MidiTimecodeOut();
            while (!stop.IsCancellationRequested)
            {
                long now = clock();
                var (messages, next) = generator.Step(stream.Read(), now, now);
                if (messages.Count > 0) failed = !messages.Select(m => send(m.Bytes, output)).ToList().TrueForAll(sent => sent);
                var wait = next is { } due ? TimeSpan.FromTicks(Math.Max(0, (due - clock()) / 100)) : Idle;
                if (wait >= Idle) stop.WaitHandle.WaitOne(Idle);
                // Windows sends at once, not at a time, so the last moment is waited out awake.
                else if (wait > Spin) stop.WaitHandle.WaitOne(wait - Spin);
                else
                {
                    long started = Stopwatch.GetTimestamp();
                    while (Stopwatch.GetElapsedTime(started) < wait) Thread.SpinWait(20);
                }
            }
        }
        finally
        {
            if (OperatingSystem.IsWindows()) _ = timeEndPeriod(1);
        }
    }

    /// <summary>What it's doing right now, or null while it's off.</summary>
    public string? Status()
    {
        if (Source is not { } source) return null;
        if (Output is null) return "Choose a MIDI output to send timecode";
        if (failed) return "Can't send to that MIDI output";
        string name = timecodes.NameOf(source);
        if (timecodes.Peek(source) is not { } stream) return $"Waiting for {name}";
        if (stream.Failure is { } problem) return $"{name}: {problem}";
        var reading = stream.Read();
        return reading.Status switch
        {
            TimecodeStatus.Locked or TimecodeStatus.Freewheel => $"Sending MTC at {reading.Rate!.Name}", TimecodeStatus.Stopped => "Stopped (sent the stop position)",
            TimecodeStatus.NoSignal => $"No timecode from {name}", TimecodeStatus.Lost => $"Link to {name} lost; MTC stopped", TimecodeStatus.Ended => $"{name} stopped sharing",
            _ => $"Waiting for {name}",
        };
    }

    public void Dispose() => Stop();

    [LibraryImport("winmm.dll")] private static partial uint timeBeginPeriod(uint milliseconds);
    [LibraryImport("winmm.dll")] private static partial uint timeEndPeriod(uint milliseconds);
}

/// <summary>Picks one of this computer's timecodes, or none, with the channel when it comes from sound.</summary>
internal sealed class TimecodePicker : UserControl
{
    private readonly string label;
    private readonly ModuleContext context;
    private readonly Func<TimecodeSource?> chosen;
    private readonly Action<TimecodeSource?> choose;
    private readonly bool midi, links;

    public TimecodePicker(string label, ModuleContext context, Func<TimecodeSource?> chosen, Action<TimecodeSource?> choose, bool midi, bool links)
    {
        (this.label, this.context, this.chosen, this.choose, this.midi, this.links) = (label, context, chosen, choose, midi, links);
        Draw();
    }

    public void Draw()
    {
        var source = chosen();
        var devices = context.Gear.Audio.Devices();
        var ports = midi ? context.Automations.Midi.Inputs : [];
        List<(string Id, string Name, TimecodeSource? Source)> choices = [("off", "Off", null)];
        void Add(TimecodeSource to, string name) => choices.Add((Key(to), name, to));
        if (midi)
        {
            Add(TimecodeSource.Stored("auto")!, "Automatic (all MIDI sources)");
            foreach (var port in ports) Add(TimecodeSource.Stored($"midi:{port.Id}")!, port.Name);
        }
        if (links)
            foreach (var peer in context.Link?.TimecodeSources ?? []) Add(TimecodeSource.Stored($"link:{peer.DeviceId}", peer.DeviceName)!, $"{peer.DeviceName} (Relay link)");
        foreach (var device in devices) Add(TimecodeSource.Stored($"ltc:0:{device.Id}", device.Name)!, $"{device.Name} (LTC)");
        string now = source is null ? "off" : Key(source);
        if (source is not null && choices.All(c => c.Id != now))
            Add(source, source.Link is not null ? $"{context.Timecodes.NameOf(source)} (not sharing)" : source.Device is not null ? $"{source.DeviceName ?? "Saved input"} (not connected)" : "Saved source (not connected)");

        var rows = Ui.Column(8, Ui.Setting(label, Ui.Choice(label, [.. choices.Select(c => (c.Id, c.Name))], now, id => Pick(id == now ? source : choices.First(c => c.Id == id).Source))));
        if (source is { Link: null, Device: not null })
            rows.Children.Add(Ui.Setting("Channel", Ui.Choice("Channel", [.. Enumerable.Range(0, AudioInput.MostChannels).Select(i => (i, $"{i + 1}"))], source.Channel, c => Pick(source with { Channel = c }))));
        Content = rows;
    }

    private static string Key(TimecodeSource source) => source.Device is { } device ? $"ltc:{device}" : source.ToStored();

    private void Pick(TimecodeSource? source)
    {
        choose(source);
        Draw();
    }
}

/// <summary>"Timecode Out" in Settings › MIDI, OSC & Timecode.</summary>
internal sealed class TimecodeOutSettings : UserControl
{
    private readonly ModuleContext context;
    private readonly TextBlock status = Ui.Wrapped("", 12);
    private readonly ContentControl output = new() { HorizontalContentAlignment = Avalonia.Layout.HorizontalAlignment.Stretch };

    public TimecodeOutSettings(ModuleContext context)
    {
        this.context = context;
        var sender = context.TimecodeOut!;
        Content = Ui.Card("Timecode Out", new TimecodePicker("Send MIDI timecode", context, () => sender.Source, source => { sender.Choose(source); Draw(); }, midi: false, links: true), output, status,
            Ui.Wrapped("Sends timecode this PC receives as MIDI timecode, for lighting, video and DAW apps, through a MIDI interface. For an app on this PC, use a virtual MIDI cable such as loopMIDI: Windows doesn’t let Relay make a port of its own.", 11));
        Draw();
    }

    private void Draw()
    {
        var sender = context.TimecodeOut!;
        var ports = context.Automations.Midi.Outputs;
        List<(int, string)> choices = [.. ports.Select(p => (p.Id, p.Name))];
        if (sender.Output is null) choices.Insert(0, (-1, "Choose an output"));
        else if (ports.All(p => p.Id != sender.Output)) choices.Add((sender.Output.Value, "Saved output (not connected)"));
        output.IsVisible = sender.Source is not null;
        output.Content = Ui.Setting("MIDI output", Ui.Choice("MIDI output", choices, sender.Output ?? -1, id =>
        {
            if (ports.FirstOrDefault(p => p.Id == id) is { } port) sender.ChooseOutput(port);
            Draw();
        }));
        Read();
    }

    private void Read()
    {
        status.Text = context.TimecodeOut!.Status() ?? "";
        status.IsVisible = status.Text.Length > 0;
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        context.Tick += Read;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        context.Tick -= Read;
        base.OnDetachedFromVisualTree(e);
    }
}
