using System.Globalization;
using System.Numerics;

namespace Relay.Core.Gear;

/// <summary>How a Shure family talks. They share one line format but not their words.</summary>
public enum ShureFamily { Axient, Ulx, Slx, Psm }

/// <summary>The readings a receiver gives about one channel besides the main ones.</summary>
public sealed record ShureStatus
{
    /// <summary>Signal at each antenna in dBm, lettered from A.</summary>
    public IReadOnlyList<(string Antenna, int Dbm)> Antennas { get; init; } = [];
    public string? Transmitter { get; init; }
    public bool Interference { get; init; }
    public bool EncryptionMismatch { get; init; }

    /// <summary>"Menu", "Power", "All", or null when nothing is locked.</summary>
    public string? Lock { get; init; }
    public int? GainDb { get; init; }
    public bool? AudioMuted { get; init; }
}

/// <summary>What's known about one channel. Its receiver updates it line by line.</summary>
public sealed class ShureChannel(int number, ShureFamily family)
{
    // How long a transmitter counts as on after its last sign of life, and as off after its last sign of being off.
    private static readonly TimeSpan OnFor = TimeSpan.FromSeconds(12), OffFor = TimeSpan.FromSeconds(2), MeterFor = TimeSpan.FromSeconds(8);

    public int Number { get; } = number;
    public string? Name { get; private set; }
    public string? Frequency { get; private set; }
    public ShureStatus Status { get; private set; } = new();
    public DateTimeOffset? HeardAt { get; private set; }
    public DateTimeOffset? LevelAt { get; private set; }

    /// <summary>In-ear transmitters: output in milliwatts, and whether it's switched off.</summary>
    public int? RfMilliwatts { get; private set; }
    public bool? RfMuted { get; private set; }

    // Battery

    public int? BatteryPercent => exactPercent ?? (bars is { } b ? b * 20 : null);
    /// <summary>The percentage comes from bars, which is all an AA pack gives.</summary>
    public bool IsBatteryApproximate => exactPercent is null && bars is not null;
    public int? BatteryMinutes { get; private set; }
    private int? exactPercent, bars;

    /// <summary>"5:30" left, "82%", or "80% approx" when the receiver only gives bars.</summary>
    public string? Battery => BatteryMinutes is { } m ? m >= 60 ? $"{m / 60}:{m % 60:00}" : $"{m}m"
        : exactPercent is { } p ? $"{p}%" : bars is { } b ? $"{b * 20}% approx" : null;

    // Radio

    private readonly SortedDictionary<int, (int Bars, bool Overload)> ledBars = [];
    private readonly SortedDictionary<int, int> dbm = [];
    private int rfBars;
    private DateTimeOffset rfAt;
    public bool RfOverload { get; private set; }

    /// <summary>0 to 5, or null before anything was heard.</summary>
    public int? RfBars { get; private set; }

    private void SetRf(int bars, DateTimeOffset now)
    {
        // Axient redraws its lights many times a second, so a short dip isn't shown.
        if (family == ShureFamily.Axient && bars < rfBars && now - rfAt < TimeSpan.FromSeconds(1.5)) return;
        (rfBars, rfAt, RfBars) = (bars, now, bars);
    }

    private void SetDbm(int antenna, int value, DateTimeOffset now)
    {
        dbm[antenna] = value;
        Status = Status with { Antennas = [.. dbm.Select(a => (((char)('A' + a.Key - 1)).ToString(), a.Value))] };
        if (family != ShureFamily.Axient) SetRf(BarsFor(dbm.Values.Max()), now);
    }

    public static int BarsFor(int dbm) => dbm >= -45 ? 5 : dbm >= -60 ? 4 : dbm >= -75 ? 3 : dbm >= -90 ? 2 : dbm >= -105 ? 1 : 0;

    // Audio, from 0 to 20

    private double level, right, shownLevel, shownRight;
    private DateTimeOffset drawnAt;
    public bool Clip { get; private set; }

    private void SetLevel(double value, DateTimeOffset now) => (level, LevelAt) = (value, now);

    /// <summary>The level last heard, or null once it's too old to mean anything.</summary>
    public double? LevelNow(DateTimeOffset now) => LevelAt is { } at && now - at <= MeterFor ? right > 0 ? (level + right) / 2 : level : null;

    /// <summary>The level to draw now. It jumps up at once and falls back gently.</summary>
    public (double Left, double Right, bool Clip) Meter(DateTimeOffset now)
    {
        bool stale = LevelAt is not { } at || now - at > MeterFor || IsOn(now) == false;
        double keep = Math.Pow(0.82, Math.Clamp((now - drawnAt).TotalSeconds, 0, 5) * 30);
        drawnAt = now;
        shownLevel = Fall(shownLevel, stale ? 0 : level);
        shownRight = Fall(shownRight, stale ? 0 : right);
        return (shownLevel, shownRight, Clip && !stale);

        double Fall(double from, double to) => to >= from ? to : Math.Max(to, to + (from - to) * keep);
    }

    // Whether its transmitter is on

    private DateTimeOffset? onAt, offAt, offSince;

    private void SetOn(bool on, DateTimeOffset now)
    {
        if (on) (onAt, offSince) = (now, null);
        else
        {
            if (offSince is null || now - offAt > TimeSpan.FromSeconds(8)) offSince = now;
            offAt = now;
            // A dead or switched-off transmitter's last battery reading means nothing.
            if (family != ShureFamily.Axient) (exactPercent, bars, BatteryMinutes) = (null, null, null);
        }
    }

    /// <summary>Null until the receiver has said either way.</summary>
    public bool? IsOn(DateTimeOffset now)
    {
        if (offAt is { } off && (onAt is null || off > onAt))
        {
            // Axient's link quality drops to nothing for a moment when a performer turns around.
            if (family != ShureFamily.Axient || onAt is null || off - offSince >= OffFor) return false;
        }
        return onAt is { } on ? now - on <= OnFor : null;
    }

    public DateTimeOffset? PresenceAt => onAt > offAt || offAt is null ? onAt : offAt;

    /// <summary>Takes in one value. Words this doesn't know are ignored.</summary>
    internal void Take(string key, IReadOnlyList<string> values, DateTimeOffset now)
    {
        HeardAt = now;
        string text = values.Count > 0 ? values[0] : "";
        int? number = int.TryParse(text, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out int n) ? n : null;
        switch (key)
        {
            case "CHAN_NAME":
                Name = string.IsNullOrWhiteSpace(text) ? null : text.Trim();
                break;
            case "FREQUENCY" when double.TryParse(text, CultureInfo.InvariantCulture, out double f):
                Frequency = string.Create(CultureInfo.InvariantCulture, $"{(f > 1000 ? f / 1000 : f):0.000} MHz");
                break;

            // 255 means there's no transmitter, or that it's still finding out.
            case "BATT_CHARGE" or "TX_BATT_CHARGE_PERCENT":
                if (number is >= 0 and <= 100) exactPercent = number;
                break;
            case "BATT_BARS" or "TX_BATT_BARS":
                if (number is >= 0 and <= 5) bars = number;
                break;
            case "BATT_RUN_TIME" or "TX_BATT_MINS":
                BatteryMinutes = number is >= 0 and <= 1440 ? number : null;
                break;
            case "BATT_TYPE" or "TX_BATT_TYPE":
                (exactPercent, bars, BatteryMinutes) = (null, null, null);
                break;

            case "RF_ANTENNA":
                SetOn(!text.Equals("XX", StringComparison.OrdinalIgnoreCase), now);
                break;
            case "TX_MODEL" or "TX_TYPE":
                bool known = text.Length > 0 && !text.Equals("UNKNOWN", StringComparison.OrdinalIgnoreCase) && text != "UNKN";
                Status = Status with { Transmitter = known ? text : null };
                if (family == ShureFamily.Slx) SetOn(known, now);
                break;
            case "TX_DEVICE_ID" when text.Trim().Length > 0:
                SetOn(true, now);
                break;
            case "CHAN_QUALITY" when number is { } q:
                SetOn(q is >= 1 and <= 5, now);
                break;
            case "RX_RF_LVL" when number is { } v:
                SetDbm(1, v - 128, now);
                break;
            case "RSSI" when values.Count > 1 && int.TryParse(values[1], out int strength):
                SetDbm(Math.Clamp(number ?? 1, 1, 26), strength - 120, now);
                break;
            case "RSSI" when number is { } v:
                SetDbm(1, v - 120, now);
                break;
            case "RSSI_LED_BITMAP" when values.Count > 0:
                bool named = values.Count > 1;
                if (int.TryParse(values[^1], out int lights)) SetLights(named ? number ?? 1 : 1, lights, now);
                break;

            case "AUDIO_LVL" when number is { } v:
                SetLevel(v <= 0 ? 0 : (Math.Min(v, 50) + 70) / 6.0, now);
                Clip = v >= 50;
                break;
            case "AUDIO_LEVEL_RMS" when number is { } v:
                SetLevel(Math.Clamp(v, 0, 120) / 6.0, now);
                break;
            case "AUDIO_LED_BITMAP" when number is { } v:
                Clip = (v & 0x80) != 0;
                if (v == 0) SetLevel(0, now);
                break;
            case "AUDIO_IN_LVL_L" or "AUDIO_IN_LVL" when number is { } v:
                SetLevel(FromPsm(v), now);
                break;
            case "AUDIO_IN_LVL_R" when number is { } v:
                (right, LevelAt) = (FromPsm(v), now);
                break;

            case "RF_TX_LVL":
                RfMilliwatts = number;
                break;
            case "RF_MUTE":
                RfMuted = text is not ("0" or "OFF");
                SetOn(RfMuted == false, now);
                break;
            case "AUDIO_GAIN" when number is { } v:
                Status = Status with { GainDb = v - 18 };
                break;
            case "AUDIO_MUTE":
                Status = Status with { AudioMuted = text is "ON" or "1" };
                break;
            case "RF_INT_DET" or "INTERFERENCE_STATUS":
                Status = Status with { Interference = text is "CRITICAL" or "DETECTED" };
                break;
            case "ENCRYPTION_WARNING" or "ENCRYPTION_STATUS":
                Status = Status with { EncryptionMismatch = text is "ON" or "ERROR" };
                break;
            case "TX_LOCK":
                Status = Status with { Lock = text switch { "MENU" => "Menu", "POWER" => "Power", "ALL" => "All", _ => null } };
                break;
            case "TX_MENU_LOCK":
                Status = Status with { Lock = Locks(text == "ON", Status.Lock is "Power" or "All") };
                break;
            case "TX_PWR_LOCK":
                Status = Status with { Lock = Locks(Status.Lock is "Menu" or "All", text == "ON") };
                break;
        }

        static string? Locks(bool menu, bool power) => menu ? power ? "All" : "Menu" : power ? "Power" : null;
        // A transmitter reports a sample value from 0 to about a million, so its scale is logarithmic.
        static double FromPsm(int v) => v <= 100 ? 0 : Math.Clamp((Math.Log10(v) - 2) / 4, 0, 1) * 20;
    }

    private void SetLights(int antenna, int lights, DateTimeOffset now)
    {
        ledBars[antenna] = (BitOperations.PopCount((uint)lights & 0x1F), (lights & 0x20) != 0);
        RfOverload = ledBars.Values.Any(a => a.Overload);
        SetRf(ledBars.Values.Max(a => a.Bars), now);
    }

    /// <summary>Many values at once, sent several times a second while metering is on.</summary>
    internal void Sample(IReadOnlyList<string> v, DateTimeOffset now)
    {
        void One(string key, params string[] values) => Take(key, values, now);
        switch (family)
        {
            case ShureFamily.Slx when v.Count >= 3:
                One("AUDIO_LEVEL_RMS", v[1]);
                One("RSSI", v[2]);
                Clip = int.TryParse(v[0], out int peak) && peak >= 120;
                break;
            case ShureFamily.Ulx when v.Count >= 3:
                One("RF_ANTENNA", v[0]);
                One("RX_RF_LVL", v[1]);
                One("AUDIO_LVL", v[2]);
                break;
            case ShureFamily.Axient when v.Count >= 5:
                One("CHAN_QUALITY", v[0]);
                One("AUDIO_LEVEL_RMS", v[3]);
                One("AUDIO_LED_BITMAP", v[1]);
                for (int i = 5, antenna = 1; i + 1 < v.Count; i += 2, antenna++)
                {
                    One("RSSI_LED_BITMAP", antenna.ToString(CultureInfo.InvariantCulture), v[i]);
                    One("RSSI", antenna.ToString(CultureInfo.InvariantCulture), v[i + 1]);
                }
                break;
        }
    }
}

/// <summary>Reads the lines Shure receivers and in-ear transmitters send, such as "&lt; REP 1 CHAN_NAME {Pastor} &gt;".</summary>
public sealed class ShureState
{
    public ShureFamily Family { get; }
    public IReadOnlyList<ShureChannel> Channels { get; }

    /// <summary>The name given to the receiver on its own front panel.</summary>
    public string? DeviceId { get; private set; }

    public ShureState(string? model, int channels)
    {
        Family = model switch
        {
            "P10T" => ShureFamily.Psm, "SLXD4" or "SLXD4D" => ShureFamily.Slx, "ULXD4" or "ULXD4D" or "ULXD4Q" or "QLXD4" => ShureFamily.Ulx, _ => ShureFamily.Axient,
        };
        Channels = [.. Enumerable.Range(1, channels).Select(n => new ShureChannel(n, Family))];
    }

    public ShureChannel? this[int channel] => channel >= 1 && channel <= Channels.Count ? Channels[channel - 1] : null;

    /// <summary>Takes in what's between "&lt;" and "&gt;".</summary>
    public void Take(string line, DateTimeOffset now)
    {
        var words = Split(line);
        if (words.Count < 2) return;
        string verb = words[0].ToUpperInvariant();
        if (verb is not ("REP" or "REPORT" or "SAMPLE")) return;
        if (!int.TryParse(words[1], out int number))
        {
            if (words[1].Equals("DEVICE_ID", StringComparison.OrdinalIgnoreCase) && words.Count > 2 && words[2].Trim() is { Length: > 0 } id) DeviceId = id;
            return;
        }
        if (words.Count < 3 || this[number] is not { } channel) return;
        if (verb == "SAMPLE")
        {
            if (words[2].Equals("ALL", StringComparison.OrdinalIgnoreCase)) channel.Sample(words[3..], now);
        }
        else channel.Take(words[2].ToUpperInvariant(), words[3..], now);
    }

    /// <summary>Text with spaces comes in braces.</summary>
    private static List<string> Split(string line)
    {
        var words = new List<string>();
        for (int i = 0; i < line.Length;)
        {
            if (char.IsWhiteSpace(line[i])) i++;
            else if (line[i] == '{')
            {
                int end = line.IndexOf('}', i);
                if (end < 0) end = line.Length;
                words.Add(line[(i + 1)..end]);
                i = end + 1;
            }
            else
            {
                int end = i;
                while (end < line.Length && !char.IsWhiteSpace(line[end]) && line[end] != '{') end++;
                words.Add(line[i..end]);
                i = end;
            }
        }
        return words;
    }
}
