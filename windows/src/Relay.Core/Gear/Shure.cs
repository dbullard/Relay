using System.Net.Sockets;
using System.Text;

namespace Relay.Core.Gear;

/// <summary>
/// A live connection to one Shure receiver over its command strings (TCP port 2202). It asks for readings and
/// listens; it only changes a setting when <see cref="Change"/> is called.
/// </summary>
public sealed class ShureReceiver : IDisposable
{
    private static readonly TimeSpan Pace = TimeSpan.FromMilliseconds(150), Silence = TimeSpan.FromSeconds(15);

    private readonly GearNetwork network;
    private readonly Endpoint endpoint;
    private readonly CancellationTokenSource stopping = new();
    private readonly Queue<string> urgent = [], normal = [];
    private readonly Dictionary<(int Channel, string Key), DateTimeOffset> asked = [];
    private readonly Dictionary<object, int> rates = [];
    private int lastRate;
    private DateTimeOffset heardAt;

    public ShureState State { get; }
    public bool IsConnected { get; private set; }

    /// <summary>It answered at least once since it started.</summary>
    public bool WasConnected { get; private set; }
    public string? Error { get; private set; }
    public DateTimeOffset StartedAt { get; }

    /// <summary>When it last said anything, about any channel.</summary>
    public DateTimeOffset? HeardAt => WasConnected ? heardAt : null;

    public ShureReceiver(Endpoint endpoint, string? model, int channels, GearNetwork network)
    {
        (this.endpoint, this.network, StartedAt) = (endpoint, network, network.Now());
        State = new(model, channels);
        _ = Run();
    }

    /// <summary>How often a tile needs the meters, in milliseconds. The quickest one wins.</summary>
    public void Want(object tile, int? milliseconds)
    {
        if (milliseconds is { } ms) rates[tile] = ms;
        else rates.Remove(tile);
        if (IsConnected && Rate != lastRate) AskForMeters();
    }

    private int Rate => rates.Count > 0 ? rates.Values.Min() : 1000;

    /// <summary>Changes a setting on the receiver, then reads it back. False when it isn't connected.</summary>
    public bool Change(int channel, string key, string value)
    {
        if (!IsConnected) return false;
        urgent.Enqueue($"SET {channel} {key} {value}");
        urgent.Enqueue($"GET {channel} {key}");
        return true;
    }

    private async Task Run()
    {
        var stop = stopping.Token;
        double pause = 1;
        while (!stop.IsCancellationRequested)
        {
            using var closing = CancellationTokenSource.CreateLinkedTokenSource(stop);
            try
            {
                using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
                limited.CancelAfter(TimeSpan.FromSeconds(5));
                using var stream = await network.OpenTcp(endpoint, limited.Token);
                heardAt = network.Now();
                urgent.Clear();
                normal.Clear();
                asked.Clear();
                Begin();
                var reading = Read(stream, closing.Token);
                var writing = Write(stream, closing.Token);
                var ended = await Task.WhenAny(reading, writing);
                closing.Cancel();
                stream.Close();
                try { await Task.WhenAll(reading, writing); }
                catch (OperationCanceledException) when (!ended.IsFaulted) { }
                Error = "The receiver closed the connection.";
            }
            catch (OperationCanceledException) { Error = "The request timed out."; }
            catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException or GearException) { Error = e is GearException ? e.Message : GearNetwork.Reason(e); }
            if (IsConnected) pause = 1;
            IsConnected = false;
            await network.Wait(TimeSpan.FromSeconds(pause * (0.8 + Random.Shared.NextDouble() * 0.4)), stop);
            pause = Math.Min(60, pause * 2);
        }
    }

    private async Task Read(Stream stream, CancellationToken stop)
    {
        var part = new byte[8192];
        var held = new StringBuilder();
        while (await stream.ReadAsync(part, stop) is var count and > 0)
        {
            held.Append(Encoding.UTF8.GetString(part, 0, count));
            string text = held.ToString();
            int from = 0;
            while (text.IndexOf('<', from) is var start and >= 0 && text.IndexOf('>', start) is var end and >= 0)
            {
                (heardAt, IsConnected, WasConnected, Error) = (network.Now(), true, true, null);
                State.Take(text[(start + 1)..end], heardAt);
                from = end + 1;
            }
            held.Clear();
            // Something this long without an end isn't a Shure receiver.
            if (text.Length - from < 65536) held.Append(text, from, text.Length - from);
        }
    }

    private async Task Write(Stream stream, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            if (network.Now() - heardAt > Silence) throw new GearException("The receiver stopped answering.");
            if (urgent.Count == 0 && normal.Count == 0) Poll();
            if (urgent.TryDequeue(out string? line) || normal.TryDequeue(out line))
                await stream.WriteAsync(Encoding.ASCII.GetBytes($"< {line} >\r\n"), stop);
            await network.Wait(Pace, stop);
        }
    }

    // What to ask

    private static string[] First(ShureFamily family) => family switch
    {
        ShureFamily.Ulx => ["CHAN_NAME", "FREQUENCY", "RX_RF_LVL", "RF_ANTENNA", "AUDIO_LVL", "BATT_CHARGE", "BATT_BARS", "BATT_RUN_TIME"],
        ShureFamily.Slx => ["CHAN_NAME", "FREQUENCY", "TX_MODEL", "RSSI", "AUDIO_LEVEL_RMS", "TX_BATT_BARS", "TX_BATT_MINS"],
        ShureFamily.Psm => ["CHAN_NAME", "FREQUENCY", "GROUP_CHAN", "RF_TX_LVL", "RF_MUTE", "AUDIO_IN_LVL"],
        _ => ["CHAN_NAME", "FREQUENCY", "TX_DEVICE_ID", "CHAN_QUALITY", "RSSI 0", "RSSI_LED_BITMAP 0", "AUDIO_LEVEL_RMS", "AUDIO_LED_BITMAP", "TX_BATT_CHARGE_PERCENT", "TX_BATT_BARS", "TX_BATT_MINS"],
    };

    private void Begin()
    {
        if (State.Family != ShureFamily.Psm) normal.Enqueue("GET 0 ALL");
        normal.Enqueue("GET DEVICE_ID");
        foreach (var channel in State.Channels)
            foreach (string key in First(State.Family)) normal.Enqueue($"GET {channel.Number} {key}");
        var now = network.Now();
        foreach (var channel in State.Channels)
            foreach (var (_, key, _) in Regular(State.Family)) asked[(channel.Number, key)] = now;
        AskForMeters();
    }

    private void AskForMeters()
    {
        lastRate = Rate;
        if (State.Family == ShureFamily.Psm) return;
        foreach (var channel in State.Channels) urgent.Enqueue($"SET {channel.Number} METER_RATE {lastRate:00000}");
    }

    /// <summary>What to ask again, and how often. Live readings are only asked for when they've stopped coming by themselves.</summary>
    private static (string Command, string Key, double Seconds)[] Regular(ShureFamily family) =>
    [
        .. (family switch
        {
            ShureFamily.Ulx => new[] { ("GET # RF_ANTENNA", "presence", 6.0), ("SAMPLE # ALL", "meter", 3) },
            ShureFamily.Slx => [("GET # TX_MODEL", "presence", 6), ("GET # AUDIO_LEVEL_RMS", "meter", 3), ("GET # RSSI", "rf", 3)],
            ShureFamily.Psm => [("GET # RF_MUTE", "presence", 6), ("GET # RF_TX_LVL", "power", 20)],
            _ => [("GET # TX_DEVICE_ID", "presence", 6), ("GET # CHAN_QUALITY", "quality", 6), ("GET # AUDIO_LEVEL_RMS", "meter", 1), ("GET # RSSI_LED_BITMAP 0", "rf", 3)],
        }),
        ("GET # FREQUENCY", "frequency", 45),
        .. (family switch
        {
            ShureFamily.Ulx => new[] { ("GET # BATT_CHARGE", "charge", 20.0), ("GET # BATT_BARS", "bars", 20), ("GET # BATT_RUN_TIME", "minutes", 20), ("GET # AUDIO_MUTE", "mute", 20) },
            ShureFamily.Slx => [("GET # TX_BATT_BARS", "bars", 20), ("GET # TX_BATT_MINS", "minutes", 20)],
            ShureFamily.Psm => [],
            _ => [("GET # TX_BATT_CHARGE_PERCENT", "charge", 20), ("GET # TX_BATT_BARS", "bars", 20), ("GET # TX_BATT_MINS", "minutes", 20), ("GET # AUDIO_MUTE", "mute", 20)],
        }),
    ];

    /// <summary>Picks the one question most overdue, so many channels share the line evenly.</summary>
    private void Poll()
    {
        var now = network.Now();
        (string Command, (int, string) Key, double Late)? next = null;
        foreach (var channel in State.Channels)
            foreach (var (command, key, seconds) in Regular(State.Family))
            {
                var last = asked.GetValueOrDefault((channel.Number, key));
                var heard = key switch { "presence" => channel.PresenceAt, "meter" => channel.LevelAt, _ => null } ?? default;
                double late = (now - (heard > last ? heard : last)).TotalSeconds / seconds;
                if (late >= 1 && (next is null || late > next.Value.Late)) next = (command.Replace("#", channel.Number.ToString()), (channel.Number, key), late);
            }
        if (next is not { } ask) return;
        asked[ask.Key] = now;
        normal.Enqueue(ask.Command);
    }

    public void Dispose()
    {
        stopping.Cancel();
        stopping.Dispose();
    }
}
