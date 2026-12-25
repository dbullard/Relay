using System.Net.Sockets;
using System.Text;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>A networked charger that a Shure Overview tile watches.</summary>
public sealed class ChargerProfile(JsonObject json) : JsonModel(json)
{
    public string Name { get => Json.Str("name") ?? ""; set => Json["name"] = value; }
    public string Host { get => (Json.Str("host") ?? "").Trim(); set => Json["host"] = value; }
    public Endpoint Endpoint => new(Host, Json.Int("port") is > 0 and { } port ? port : 2202);
    public static JsonObject Create() => new() { ["id"] = Relay.Core.Json.NewId(), ["name"] = "", ["host"] = "", ["port"] = 2202 };
}

public enum BayTone { Empty, Good, Charging, Warning, Bad }

public sealed record ChargerBay(int Number)
{
    public bool? Detected { get; init; }
    public int? Percent { get; init; }
    public int? Health { get; init; }
    public int? Cycles { get; init; }
    public string? State { get; init; }
    public int? Error { get; init; }
    public int? MinutesToFull { get; init; }
    public bool IsFull { get; init; }

    public bool HasBattery => Detected ?? (State is not null ? State != "NO_BATT" : Percent is not null);

    /// <summary>One line for the bay, and how worried to be about it.</summary>
    public (string Words, BayTone Tone) Summary
    {
        get
        {
            if (!HasBattery) return ("Empty", BayTone.Empty);
            string? error = Error switch
            {
                null or 0 or 255 => State == "ERROR" ? "Charger error" : null,
                1 => "Unknown battery module", 2 => "Battery not recognized", 3 => "Deep discharge recovery failed", 4 => "Charge failed",
                5 => "Check battery", 6 => "Check charger", 7 => "Can't talk to the battery", _ => $"Error {Error}",
            };
            if (error is not null) return (error, BayTone.Bad);
            string percent = Percent is { } p ? $" · {p}%" : "";
            return State switch
            {
                "FULL" or "WARM_FULL" => ("Full", BayTone.Good),
                "READY_TO_STORE" => ("Ready to store" + percent, BayTone.Good),
                "HOT" => ("Too hot to charge", BayTone.Warning),
                "COLD" => ("Too cold to charge", BayTone.Warning),
                "DISCHARGING" or "DISCHARGING_WARM" or "DISCHARGING_COLD" or "DISCHARGE_CALC" => ("Discharging for storage" + percent, BayTone.Charging),
                _ when IsFull => ("Full", BayTone.Good),
                _ => ("Charging" + percent + (MinutesToFull is { } m ? $" · {WirelessOverview.Duration(m)} to full" : "") + (State == "WARM" ? " · warm" : ""), BayTone.Charging),
            };
        }
    }

    internal ChargerBay With(string key, string value)
    {
        int? number = int.TryParse(value, out int n) ? n : null;
        return key switch
        {
            "BATT_DETECTED" => this with { Detected = value switch { "YES" => true, "NO" => false, _ => null } },
            "BATT_CHARGE" => this with { Percent = number <= 100 ? number : null },
            "BATT_HEALTH" => this with { Health = number <= 100 ? number : null },
            "BATT_CYCLE" => this with { Cycles = number < 65534 ? number : null },
            "BATT_STATE" => this with { State = value },
            "BATT_ERROR" => this with { Error = number },
            // Past 65528 minutes come codes: 65529 is full, and the rest aren't known.
            "BATT_TIME_TO_FULL" when number is not null => this with { IsFull = number == 65529, MinutesToFull = number <= 65528 ? number : null },
            _ => this,
        };
    }
}

/// <summary>A Shure SBC220, SBC240 or SBC840 charger, read the way receivers are, with bays in place of channels.</summary>
public sealed class ShureCharger : IDisposable
{
    private static readonly TimeSpan Every = TimeSpan.FromSeconds(60);
    private readonly Endpoint endpoint;
    private readonly GearNetwork network;
    private readonly CancellationTokenSource stopping = new();
    private readonly SortedDictionary<int, ChargerBay> bays = [];
    private DateTimeOffset heardAt;

    public bool IsConnected { get; private set; }

    /// <summary>Why it's offline, or null while it's connected or still connecting the first time.</summary>
    public string? Error { get; private set; }
    public string? Model { get; private set; }
    public string? Name { get; private set; }
    public IReadOnlyList<ChargerBay> Bays => [.. bays.Values];

    public ShureCharger(Endpoint endpoint, GearNetwork network)
    {
        (this.endpoint, this.network) = (endpoint, network);
        _ = Run();
    }

    private async Task Run()
    {
        var stop = stopping.Token;
        double pause = 5;
        while (!stop.IsCancellationRequested)
        {
            using var closing = CancellationTokenSource.CreateLinkedTokenSource(stop);
            try
            {
                using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
                limited.CancelAfter(TimeSpan.FromSeconds(5));
                using var stream = await network.OpenTcp(endpoint, limited.Token);
                (IsConnected, Error, heardAt, pause) = (true, null, network.Now(), 5);
                var reading = Read(stream, closing.Token);
                var asking = Ask(stream, closing.Token);
                var ended = await Task.WhenAny(reading, asking);
                closing.Cancel();
                stream.Close();
                try { await Task.WhenAll(reading, asking); }
                catch (OperationCanceledException) when (!ended.IsFaulted) { }
                Error = "The charger closed the connection.";
            }
            catch (OperationCanceledException) { Error = "The request timed out."; }
            catch (Exception e) when (e is IOException or SocketException or ObjectDisposedException or GearException) { Error = e is GearException ? e.Message : GearNetwork.Reason(e); }
            IsConnected = false;
            await network.Wait(TimeSpan.FromSeconds(pause), stop);
            pause = Math.Min(60, pause * 2);
        }
    }

    /// <summary>It reports changes by itself. Asking again now and then shows whether it's still there.</summary>
    private async Task Ask(Stream stream, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            if (network.Now() - heardAt > Every * 1.5) throw new GearException("The charger stopped answering.");
            await stream.WriteAsync("< GET 0 ALL >"u8.ToArray(), stop);
            await network.Wait(Every, stop);
        }
    }

    private async Task Read(Stream stream, CancellationToken stop)
    {
        var part = new byte[8192];
        string held = "";
        while (await stream.ReadAsync(part, stop) is var count and > 0)
        {
            heardAt = network.Now();
            held += Encoding.UTF8.GetString(part, 0, count);
            for (int end; (end = held.IndexOf('>')) >= 0; held = held[(end + 1)..]) Take(held[..end]);
            if (held.Length > 16384) held = "";
        }
    }

    internal void Take(string line)
    {
        var words = line.Trim('<', '>', ' ', '\r', '\n', '\t').Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (words.Length < 4 || !words[0].Equals("REP", StringComparison.OrdinalIgnoreCase) || !int.TryParse(words[1], out int bay)) return;
        string key = words[2].ToUpperInvariant();
        if (bay > 0) bays[bay] = (bays.GetValueOrDefault(bay) ?? new(bay)).With(key, words[3].ToUpperInvariant());
        else if (line.IndexOf('{') is var from and >= 0 && line.IndexOf('}', from) is var to and >= 0 && line[(from + 1)..to].Trim() is { Length: > 0 } text)
        {
            if (key == "MODEL") Model = text.Split(' ')[0];
            else if (key == "DEVICE_ID") Name = text;
        }
    }

    public void Dispose() => stopping.Cancel();

    /// <summary>What the chip says about all of a tile's chargers.</summary>
    public static (string Words, BayTone Tone) Summary(IReadOnlyList<ShureCharger> chargers)
    {
        var tones = chargers.SelectMany(c => c.bays.Values).Where(b => b.HasBattery).Select(b => b.Summary.Tone).ToList();
        int bad = tones.Count(t => t is BayTone.Bad or BayTone.Warning), offline = chargers.Count(c => c.Error is not null), charging = tones.Count(t => t == BayTone.Charging), full = tones.Count(t => t == BayTone.Good);
        return bad > 0 ? (bad == 1 ? "1 battery to check" : $"{bad} batteries to check", BayTone.Bad)
            : offline > 0 ? (offline == 1 ? "Charger offline" : $"{offline} chargers offline", BayTone.Warning)
            : charging > 0 ? ($"{charging} charging · {full} full", BayTone.Charging)
            : full > 0 ? ($"{full} full", BayTone.Good) : ("Chargers", BayTone.Empty);
    }
}
