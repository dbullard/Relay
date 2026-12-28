using System.Buffers.Binary;
using System.Net.Sockets;
using Relay.Core.Automation;

namespace Relay.Core.Gear;

/// <summary>A channel's compressor and gate, in dB of reduction. Null while it's switched out, or not known yet.</summary>
public readonly record struct ChannelDynamics(float? Compressor, float? Gate)
{
    /// <summary>The gate is fully shut.</summary>
    public const float Shut = float.PositiveInfinity;
}

/// <summary>The newest levels from a console in dB below full scale, channel 1 first.</summary>
public sealed record MeterFrame(float[] Levels, DateTimeOffset At, ChannelDynamics[]? Dynamics = null)
{
    public const float Floor = -90;
}

public interface IMeterSource
{
    MeterFrame? Frame { get; }
    string Address { get; }

    /// <summary>Why it can't be read, or null.</summary>
    string? Failure { get; }
    TimeSpan StaleAfter { get; }

    /// <summary>What a tile shows, so only that is asked for. Null once it's gone.</summary>
    void Want(object tile, IReadOnlyList<int>? channels, bool dynamics);
}

/// <summary>Reads a console's input meters over UDP. It only asks; nothing it sends changes the sound.</summary>
public abstract class ConsoleMeterSource(Endpoint endpoint, int localPort, GearNetwork network) : IMeterSource, IDisposable
{
    protected const double SwitchSeconds = 2, RangeSeconds = 8, NameSeconds = 20;

    private readonly CancellationTokenSource stopping = new();
    private readonly Dictionary<object, (IReadOnlyList<int> Channels, bool Dynamics)> wants = [];
    private readonly Dictionary<string, DateTimeOffset> done = [];
    private readonly SortedDictionary<int, string> names = [];

    protected Endpoint Endpoint { get; } = endpoint;
    protected GearNetwork Network { get; } = network;
    protected Dictionary<int, bool> CompressorIn { get; } = [];
    protected Dictionary<int, bool> GateIn { get; } = [];

    public MeterFrame? Frame { get; protected set; }
    public string Address => Endpoint.Host;
    public string? Failure { get; private set; }
    public virtual TimeSpan StaleAfter => TimeSpan.FromSeconds(1.5);
    public IReadOnlyDictionary<int, string> Names => names;

    /// <summary>The console said what a channel is called, whether or not that changed.</summary>
    public event Action<int, string>? NameRead;

    /// <summary>Something needs every input's name, not only those of the channels on screen.</summary>
    protected bool ReadsAllNames => nameReaders.Count > 0;
    private readonly HashSet<object> nameReaders = [];

    public void WantNames(object reader, bool wants)
    {
        if (!(wants ? nameReaders.Add(reader) : nameReaders.Remove(reader))) return;
        if (wants) done.Remove("names");
        AllNamesWanted();
    }

    protected virtual void AllNamesWanted() { }

    /// <summary>The channels on screen, in order.</summary>
    protected IReadOnlyList<int> Channels { get; private set; } = [];
    protected bool ReadsDynamics { get; private set; }

    /// <summary>Starts reading a console whose model is one of <see cref="ConsoleMetersSettings.Models"/>.</summary>
    public static ConsoleMeterSource Open(Endpoint endpoint, string model, int replyPort, GearNetwork network, DigicoLines? lines = null)
    {
        ConsoleMeterSource source = model switch
        {
            "DiGiCo" => new DigicoMeters(endpoint.Port > 0 ? endpoint : endpoint with { Port = 9000 }, replyPort, network, lines),
            "Behringer_Wing" => new WingMeters(endpoint.Host, network),
            _ => new X32Meters(endpoint.Host, network),
        };
        _ = source.Run();
        return source;
    }

    public void Want(object tile, IReadOnlyList<int>? channels, bool dynamics)
    {
        if (channels is null) wants.Remove(tile);
        else wants[tile] = (channels, dynamics);
        var all = wants.Values.SelectMany(w => w.Channels).Distinct().Where(c => c >= 1 && c <= Most).Order().ToList();
        bool reads = wants.Values.Any(w => w.Dynamics);
        if (all.SequenceEqual(Channels) && reads == ReadsDynamics) return;
        (Channels, ReadsDynamics) = (all, reads);
        done.Clear();
        Rewanted();
    }

    /// <summary>How many input channels the console has.</summary>
    protected abstract int Most { get; }
    protected virtual void Rewanted() { }

    /// <summary>What to send now. Asked four times a second.</summary>
    protected abstract IEnumerable<byte[]> Due();
    protected abstract void Take(byte[] packet, DateTimeOffset now);

    /// <summary>Anything else that has to run beside the UDP messages.</summary>
    protected virtual Task Beside(IGearDatagrams line, CancellationToken stop) => Task.Delay(Timeout.Infinite, stop);

    protected virtual Task<IGearDatagrams> Connect(int localPort, CancellationToken stop) => Network.OpenUdp(Endpoint, localPort, stop);

    /// <summary>What to send before closing.</summary>
    protected virtual byte[]? Goodbye => null;

    /// <summary>True the first time, then once every so many seconds.</summary>
    protected bool Every(string what, double seconds)
    {
        var now = Network.Now();
        if (done.TryGetValue(what, out var last) && (now - last).TotalSeconds < seconds) return false;
        done[what] = now;
        return true;
    }

    protected void Name(int channel, string name)
    {
        if (name.Trim() is { Length: > 0 } heard) names[channel] = heard;
        else names.Remove(channel);
        NameRead?.Invoke(channel, name);
    }

    private async Task Run()
    {
        var stop = stopping.Token;
        while (!stop.IsCancellationRequested)
        {
            using var closing = CancellationTokenSource.CreateLinkedTokenSource(stop);
            try
            {
                using var line = await Connect(localPort, stop);
                done.Clear();
                Failure = null;
                var ended = await Task.WhenAny(Listen(line, closing.Token), Ask(line, closing.Token), Beside(line, closing.Token));
                closing.Cancel();
                if (stop.IsCancellationRequested && Goodbye is { } last) await line.Send(last, default);
                await ended;
            }
            catch (OperationCanceledException) { }
            catch (Exception e) when (e is GearException or IOException or SocketException) { Failure = $"Couldn't reach {Endpoint.Host}: {(e is GearException ? e.Message : GearNetwork.Reason(e))}"; }
            await Network.Wait(TimeSpan.FromSeconds(3), stop);
        }
    }

    private async Task Listen(IGearDatagrams line, CancellationToken stop)
    {
        while (true) Take(await line.Receive(stop), Network.Now());
    }

    private async Task Ask(IGearDatagrams line, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            foreach (byte[] packet in Due().ToList()) await line.Send(packet, stop);
            await Network.Wait(TimeSpan.FromSeconds(0.25), stop);
        }
    }

    /// <summary>"/ch/07/gate/on" as its channel and the rest, or null for anything else.</summary>
    protected static (int Channel, string What)? Parts(string address, string start)
    {
        if (!address.StartsWith(start, StringComparison.Ordinal)) return null;
        int slash = address.IndexOf('/', start.Length);
        return slash > 0 && int.TryParse(address.AsSpan(start.Length, slash - start.Length), out int channel) ? (channel, address[(slash + 1)..]) : null;
    }

    protected static double? Number(object? argument) => argument switch { int i => i, float f => f, _ => null };

    public void Dispose()
    {
        stopping.Cancel();
        stopping.Dispose();
    }
}

/// <summary>Behringer X32 and Midas M32. Every reply holds all 32 inputs, ten times a second.</summary>
internal sealed class X32Meters(string host, GearNetwork network) : ConsoleMeterSource(new(host, 10023), 0, network)
{
    private readonly Dictionary<int, float> ranges = [];

    protected override int Most => 32;

    protected override IEnumerable<byte[]> Due()
    {
        // The console stops after about ten seconds.
        if (Every("meters", 8)) yield return new OscMessage("/meters", ["/meters/1", 0, 0, 2]).ToBytes();
        if (Every("names", NameSeconds))
            for (int channel = 1; channel <= Most; channel++) yield return Query($"/ch/{channel:00}/config/name");
        if (!ReadsDynamics || !Every("switches", SwitchSeconds)) yield break;
        bool withRanges = Every("ranges", RangeSeconds);
        foreach (int channel in Channels)
        {
            yield return Query($"/ch/{channel:00}/gate/on");
            yield return Query($"/ch/{channel:00}/dyn/on");
            if (withRanges) yield return Query($"/ch/{channel:00}/gate/range");
        }
    }

    /// <summary>A question is the address alone.</summary>
    private static byte[] Query(string address) => new OscMessage(address, []).ToBytes()[..^4];

    protected override void Take(byte[] packet, DateTimeOffset now)
    {
        foreach (var message in OscMessage.Parse(packet))
        {
            if (message is { Address: "/meters/1", Arguments: [byte[] blob, ..] }) Levels(blob, now);
            else if (Parts(message.Address, "/ch/") is { } part && message.Arguments is [var value, ..])
                switch (part.What)
                {
                    case "config/name" when value is string name: Name(part.Channel, name); break;
                    case "gate/on" when Number(value) is { } on: GateIn[part.Channel] = on >= 0.5; break;
                    case "dyn/on" when Number(value) is { } on: CompressorIn[part.Channel] = on >= 0.5; break;
                    case "gate/range" when value is float range: ranges[part.Channel] = 3 + 57 * Math.Clamp(range, 0, 1); break;
                }
        }
    }

    /// <summary>A count, then the inputs, their gates and their compressors as plain gains, where 1 is full scale or untouched.</summary>
    private void Levels(byte[] blob, DateTimeOffset now)
    {
        if (blob.Length < 4 + 4 * Most) return;
        float At(int i) => BinaryPrimitives.ReadSingleLittleEndian(blob.AsSpan(4 + 4 * i));
        var levels = Enumerable.Range(0, Most).Select(i => At(i) is > 0 and var v && float.IsFinite(v) ? Math.Max(MeterFrame.Floor, 20 * MathF.Log10(v)) : MeterFrame.Floor).ToArray();
        ChannelDynamics[]? dynamics = null;
        if (ReadsDynamics && blob.Length >= 4 + 12 * Most)
            dynamics = [.. Enumerable.Range(1, Most).Select(channel =>
            {
                float gate = Reduction(At(Most + channel - 1));
                return new ChannelDynamics(CompressorIn.GetValueOrDefault(channel) ? Reduction(At(2 * Most + channel - 1)) : null,
                    !GateIn.GetValueOrDefault(channel) ? null : gate >= ranges.GetValueOrDefault(channel, 60) - 1 ? ChannelDynamics.Shut : gate);
            })];
        Frame = new(levels, now, dynamics);
    }

    private static float Reduction(float gain) => float.IsFinite(gain) && gain > 0 ? Math.Max(0, -20 * MathF.Log10(Math.Min(1, gain))) : 120;
}

/// <summary>
/// Behringer WING. Meters are asked for over TCP and arrive by UDP; names and switches are OSC. How it scales gate
/// and compressor gain hasn't been checked on a console.
/// </summary>
internal sealed class WingMeters(string host, GearNetwork network) : ConsoleMeterSource(new(host, 2223), 0, network)
{
    // "RELY", chosen without the byte that starts a command.
    private static readonly byte[] Report = [0x52, 0x45, 0x4C, 0x59];
    private readonly Dictionary<int, float> ranges = [];

    protected override int Most => 40;

    protected override IEnumerable<byte[]> Due()
    {
        if (Every("names", NameSeconds))
            for (int channel = 1; channel <= Most; channel++) yield return new OscMessage($"/ch/{channel}/name", []).ToBytes();
        if (!ReadsDynamics || !Every("switches", SwitchSeconds)) yield break;
        bool withRanges = Every("ranges", RangeSeconds);
        foreach (int channel in Channels)
        {
            yield return new OscMessage($"/ch/{channel}/gate/on", []).ToBytes();
            yield return new OscMessage($"/ch/{channel}/dyn/on", []).ToBytes();
            if (withRanges) yield return new OscMessage($"/ch/{channel}/gate/range", []).ToBytes();
        }
    }

    protected override async Task Beside(IGearDatagrams line, CancellationToken stop)
    {
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        limited.CancelAfter(TimeSpan.FromSeconds(5));
        Stream link;
        try { link = await Network.OpenTcp(Endpoint with { Port = 2222 }, limited.Token); }
        catch (OperationCanceledException) when (!stop.IsCancellationRequested) { throw new GearException("The request timed out."); }
        using (link)
        {
            var closed = Drain(link, stop);
            await link.WriteAsync(Command([0xD3, (byte)(line.LocalPort >> 8), (byte)line.LocalPort]), stop);
            await link.WriteAsync(Command([0xD4, .. Report, 0xDC, 0xA0, .. Enumerable.Range(0, Most).Select(i => (byte)i), 0xDE]), stop);
            while (!stop.IsCancellationRequested)
            {
                await Network.Wait(TimeSpan.FromSeconds(3), stop);
                if (closed.IsCompleted) throw new GearException("The console closed the connection.");
                await link.WriteAsync(Command([0xD4, .. Report]), stop);
            }
        }
    }

    private static async Task Drain(Stream link, CancellationToken stop)
    {
        var ignored = new byte[1024];
        try { while (await link.ReadAsync(ignored, stop) > 0) { } }
        catch (Exception e) when (e is IOException or OperationCanceledException or ObjectDisposedException) { }
    }

    /// <summary>Picks the meter channel, then sends the data with anything that looks like a command marked as data.</summary>
    internal static byte[] Command(byte[] data)
    {
        var sent = new List<byte> { 0xDF, 0xD3 };
        for (int i = 0; i < data.Length; i++)
        {
            sent.Add(data[i]);
            if (data[i] == 0xDF && (i + 1 == data.Length || data[i + 1] is >= 0xD0 and <= 0xDE)) sent.Add(0xDE);
        }
        return [.. sent];
    }

    protected override void Take(byte[] packet, DateTimeOffset now)
    {
        if (packet.AsSpan().StartsWith(Report))
        {
            // Eight values a channel: in, in, out, out, gate key, gate, compressor key, compressor.
            int channels = Math.Min(Most, (packet.Length - 4) / 16);
            short At(int channel, int value) => BinaryPrimitives.ReadInt16BigEndian(packet.AsSpan(4 + 16 * channel + 2 * value));
            var levels = Enumerable.Range(0, channels).Select(c => Math.Max(MeterFrame.Floor, Math.Max(At(c, 0), At(c, 1)) / 256f)).ToArray();
            Frame = new(levels, now, !ReadsDynamics ? null : [.. Enumerable.Range(0, channels).Select(c =>
            {
                float gate = Reduction(At(c, 5));
                return new ChannelDynamics(CompressorIn.GetValueOrDefault(c + 1) ? Reduction(At(c, 7)) : null,
                    !GateIn.GetValueOrDefault(c + 1) ? null : gate >= ranges.GetValueOrDefault(c + 1, 60) - 1 ? ChannelDynamics.Shut : gate);
            })]);
            return;
        }
        foreach (var message in OscMessage.Parse(packet))
        {
            if (Parts(message.Address, "/ch/") is not { } part) continue;
            // An answer is the words shown, a position and the real value. The last number is the one that counts.
            double? value = message.Arguments.Select(Number).LastOrDefault(n => n is not null);
            switch (part.What)
            {
                case "name" when message.Arguments is [string name, ..]: Name(part.Channel, name); break;
                case "gate/on" when value is { } on: GateIn[part.Channel] = on >= 0.5; break;
                case "dyn/on" when value is { } on: CompressorIn[part.Channel] = on >= 0.5; break;
                case "gate/range" when value is { } range: ranges[part.Channel] = (float)range; break;
            }
        }
    }

    private static float Reduction(short raw) => Math.Abs((int)raw) / 256f * 20;
}

/// <summary>
/// DiGiCo consoles, through a "DiGiCo Pad" entry in the console's External Control. The console answers to the port
/// typed there, and sends a meter again only when it changes.
/// </summary>
internal sealed class DigicoMeters(Endpoint endpoint, int replyPort, GearNetwork network, DigicoLines? lines) : ConsoleMeterSource(endpoint, replyPort, network)
{
    private const int FirstSlot = 32, Silent = 126;
    private const string Inputs = "/Input_Channels/";
    private static readonly byte[] Clear = new OscMessage("/Meters/clear", []).ToBytes();

    private readonly Dictionary<int, (int Channel, int Meter)> slots = [];
    private readonly Dictionary<(int Channel, int Meter), int> values = [];

    protected override int Most => 256;
    protected override byte[] Goodbye => Clear;

    /// <summary>The next input to ask the name of, when all are wanted. Asked a few at a time, so the console keeps up.</summary>
    private int nextName = 1;
    protected override void AllNamesWanted() => nextName = 1;

    /// <summary>An iPad may be sharing the console through this PC, over the same port.</summary>
    protected override Task<IGearDatagrams> Connect(int localPort, CancellationToken stop) => lines?.Join(Endpoint, localPort, stop) ?? base.Connect(localPort, stop);

    /// <summary>The console says something about twice a second even in silence.</summary>
    public override TimeSpan StaleAfter => TimeSpan.FromSeconds(3);

    protected override void Rewanted()
    {
        slots.Clear();
        // Every level, then every compressor, then every gate.
        foreach (int meter in ReadsDynamics ? new[] { 0, 1, 2 } : [0])
            foreach (int channel in Channels) slots[FirstSlot + slots.Count] = (channel, meter);
        foreach (var gone in values.Keys.Where(k => !Channels.Contains(k.Channel)).ToList()) values.Remove(gone);
    }

    protected override IEnumerable<byte[]> Due()
    {
        // A fresh table each time the tiles change, so meters no longer shown stop coming.
        if (Every("clear", double.MaxValue)) yield return Clear;
        if (Every("meters", 5))
            foreach (var (slot, (channel, meter)) in slots)
                yield return new OscMessage($"/Meters/request/{slot}", [$"{Inputs}{channel}/" + meter switch
                {
                    1 => "Dynamics/GR_meter_1", 2 => "Dynamics/gate_meter", _ => "Channel_Input/post_meter/left",
                }]).ToBytes();
        if (Every("names", NameSeconds))
            foreach (int channel in Channels) yield return Query(channel, "Channel_Input/name");
        for (int i = 0; ReadsAllNames && i < 8 && nextName <= Most; i++) yield return Query(nextName++, "Channel_Input/name");
        if (!ReadsDynamics || !Every("switches", 5)) yield break;
        // The console says when one changes. Asking for all of them again covers a lost message.
        bool all = Every("all switches", 30);
        foreach (int channel in Channels)
        {
            if (all || !CompressorIn.ContainsKey(channel)) yield return Query(channel, "Dynamics/comp_in");
            if (all || !GateIn.ContainsKey(channel)) yield return Query(channel, "Dynamics/gate_in");
        }
    }

    private static byte[] Query(int channel, string what) => new OscMessage($"{Inputs}{channel}/{what}/?", []).ToBytes();

    protected override void Take(byte[] packet, DateTimeOffset now)
    {
        foreach (var message in OscMessage.Parse(packet))
        {
            if (message.Address == "/Meters/values")
            {
                foreach (var pair in message.Arguments.Chunk(2))
                    if (pair is [int slot, var value] && Number(value) is { } raw && slots.TryGetValue(slot, out var key)) values[key] = (int)((long)raw & 0xFFFF);
            }
            else if (Parts(message.Address, Inputs) is { } part && message.Arguments is [var value, ..])
                switch (part.What)
                {
                    case "Channel_Input/name" when value is string name: Name(part.Channel, name); break;
                    case "Dynamics/comp_in" when Number(value) is { } on: CompressorIn[part.Channel] = on >= 0.5; break;
                    case "Dynamics/gate_in" when Number(value) is { } on: GateIn[part.Channel] = on >= 0.5; break;
                }
        }
        int last = Channels.Count > 0 ? Channels[^1] : 0;
        var levels = new float[last];
        Array.Fill(levels, MeterFrame.Floor);
        foreach (int channel in Channels)
            if (values.TryGetValue((channel, 0), out int level) && level < Silent) levels[channel - 1] = Math.Max(MeterFrame.Floor, -level);
        ChannelDynamics[]? dynamics = null;
        if (ReadsDynamics)
        {
            dynamics = new ChannelDynamics[last];
            foreach (int channel in Channels)
            {
                int squeeze = values.GetValueOrDefault((channel, 1)), gate = values.GetValueOrDefault((channel, 2));
                dynamics[channel - 1] = new(CompressorIn.GetValueOrDefault(channel) ? squeeze < Silent ? squeeze : 0 : null,
                    GateIn.GetValueOrDefault(channel) ? gate < Silent ? gate : ChannelDynamics.Shut : null);
            }
        }
        Frame = new(levels, now, dynamics);
    }
}

public enum MeterStatus { Connecting, Live, Stale, NoData, Failed }

/// <summary>Levels as they're drawn: they jump up, fall slowly, and leave a mark at the peak.</summary>
public sealed class MeterBallistics(DateTimeOffset now)
{
    private const float Fall = 24, Step = 0.5f;
    private static readonly TimeSpan Hold = TimeSpan.FromSeconds(1.5), Patience = TimeSpan.FromSeconds(4);

    private DateTimeOffset[] peakedAt = [];
    private readonly DateTimeOffset started = now;
    private DateTimeOffset last = now;
    private bool heard;

    public MeterStatus Status { get; private set; }
    public float[] Levels { get; private set; } = [];
    public float[] Peaks { get; private set; } = [];
    public ChannelDynamics[] Dynamics { get; private set; } = [];

    /// <summary>Moves on to now. False when nothing on screen changes.</summary>
    public bool Advance(IMeterSource source, DateTimeOffset now)
    {
        float fall = Fall * (float)Math.Clamp((now - last).TotalSeconds, 0, 0.25);
        last = now;
        var frame = source.Frame is { } f && now - f.At <= source.StaleAfter ? f : null;
        heard |= frame is not null;
        var status = frame is not null ? MeterStatus.Live : source.Failure is not null ? MeterStatus.Failed : heard ? MeterStatus.Stale
            : now - started > Patience ? MeterStatus.NoData : MeterStatus.Connecting;
        int count = frame?.Levels.Length ?? Levels.Length;
        var (levels, peaks) = (new float[count], new float[count]);
        if (peakedAt.Length != count) peakedAt = [.. Enumerable.Repeat(now, count)];
        for (int i = 0; i < count; i++)
        {
            float target = frame?.Levels[i] ?? MeterFrame.Floor, before = i < Levels.Length ? Levels[i] : MeterFrame.Floor, peak = i < Peaks.Length ? Peaks[i] : MeterFrame.Floor;
            levels[i] = Round(target >= before ? target : Math.Max(target, before - fall));
            if (levels[i] >= peak) (peak, peakedAt[i]) = (levels[i], now);
            else if (now - peakedAt[i] > Hold) peak = Round(Math.Max(levels[i], peak - fall));
            peaks[i] = peak;
        }
        var dynamics = frame?.Dynamics ?? [];
        bool same = status == Status && levels.AsSpan().SequenceEqual(Levels) && peaks.AsSpan().SequenceEqual(Peaks) && dynamics.AsSpan().SequenceEqual(Dynamics);
        (Status, Levels, Peaks, Dynamics) = (status, levels, peaks, dynamics);
        return !same;
    }

    private static float Round(float value) => MathF.Round(value / Step) * Step;
}

/// <summary>What a Console Meters tile shows. "Channels" are mixes on a KLANG processor.</summary>
public sealed record ConsoleMetersSettings(string? DeviceId, int First, int Count, IReadOnlyList<int>? Picked, bool ShowsNames, string Style, bool ShowsValues, bool ShowsPeaks, bool ShowsDynamics)
{
    public const int MostShown = 32;

    public static readonly IReadOnlyList<string> Models = ["Behringer_X32", "Midas_M32", "DiGiCo", "Behringer_Wing"];

    public static ConsoleMetersSettings From(ModuleModel module)
    {
        var s = module.Settings;
        return new(s.Str("deviceID"), s.Int("firstChannel") ?? 1, s.Int("channelCount") ?? 16, s.Arr("pickedChannels")?.Select(n => Json.Num(n)).OfType<double>().Select(n => (int)n).ToList(),
            s.Bool("showChannelNames") ?? true, s.Str("style") is "bridge" or "rows" ? s.Str("style")! : "automatic", s.Bool("showDBValues") ?? true, s.Bool("showPeakHold") ?? true, s.Bool("showDynamics") ?? true);
    }

    public static bool IsSupported(DeviceProfile device) =>
        device.Kind == DeviceProfile.Klang || device.Kind == DeviceProfile.Console && device.Model is { } model && Models.Contains(model.Id);

    /// <summary>The console that was picked, or the only one there is.</summary>
    public DeviceProfile? Device(IEnumerable<DeviceProfile> devices)
    {
        var consoles = devices.Where(IsSupported).ToList();
        return DeviceId is null ? consoles.Count == 1 ? consoles[0] : null : consoles.FirstOrDefault(d => Json.SameId(d.Id, DeviceId));
    }

    public static int Most(DeviceProfile device) => device.Kind == DeviceProfile.Klang ? 16 : device.Model?.Id switch { "DiGiCo" => 256, "Behringer_Wing" => 40, _ => 32 };

    public IReadOnlyList<int> Channels(int most)
    {
        if (Picked?.Where(c => c >= 1 && c <= most).Distinct().Order().Take(MostShown).ToList() is { Count: > 0 } picked) return picked;
        int first = Math.Clamp(First, 1, most);
        return [.. Enumerable.Range(first, Math.Clamp(Count, 1, Math.Min(MostShown, most - first + 1)))];
    }

    /// <summary>"Ch 5", "Ch 1–12" or "6 channels"</summary>
    public static string Summary(IReadOnlyList<int> channels, bool mixes)
    {
        string prefix = mixes ? "Mix" : "Ch";
        return channels.Count == 0 ? "" : channels.Count == 1 ? $"{prefix} {channels[0]}"
            : channels[^1] - channels[0] + 1 == channels.Count ? $"{prefix} {channels[0]}–{channels[^1]}" : $"{channels.Count} {(mixes ? "mixes" : "channels")}";
    }
}
