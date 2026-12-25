using System.Globalization;
using System.Text;

namespace Relay.Core.Audio;

/// <summary>
/// Writes every input's levels to its own CSV file, a row a second, whether or not Live Mode is on. The files are
/// the same as Relay for Mac's.
/// </summary>
public sealed class SplLogging(Gear.Connections connections, Gear.Shared<string, AudioMonitor> monitors, string usualFolder, Func<DateTimeOffset> now) : IDisposable
{
    private const string Key = "splLogging";
    private readonly Dictionary<string, Log> logs = new(StringComparer.OrdinalIgnoreCase);
    private (string Folder, string Session, DateTimeOffset Began) session;
    private volatile string? failure;

    public string UsualFolder => usualFolder;

    /// <summary>The folder that was chosen, or null for the usual one.</summary>
    public string? ChosenFolder => connections.Settings(Key)?.Str("folderPath") is { Length: > 0 } path ? path : null;

    /// <summary>Kept, so logging carries on when Relay is opened again.</summary>
    public bool WasLogging => connections.Settings(Key)?.Bool("isLogging") ?? false;
    public bool IsLogging { get; private set; }

    /// <summary>Where the files are going now, which is the usual folder when the chosen one can't be written.</summary>
    public string? ActiveFolder => IsLogging ? session.Folder : null;
    public string? Failure => failure;
    public string? Notice { get; private set; }

    /// <summary>Takes effect the next time logging starts.</summary>
    public void Choose(string? folder)
    {
        failure = null;
        connections.EditSettings(Key, o => o["folderPath"] = folder ?? "");
    }

    public bool Start()
    {
        Close();
        (failure, Notice) = (null, null);
        string wanted = ChosenFolder ?? usualFolder, id = Json.NewId()[..8];
        var inputs = Inputs;
        session = (wanted, id, now());
        if (!Open(inputs) && ChosenFolder is not null)
        {
            // A drive that isn't there: keep the choice for next time, but don't lose tonight's log.
            session.Folder = usualFolder;
            if (Open(inputs)) Notice = $"Couldn't write to \"{wanted}\". Logging to \"{usualFolder}\" instead.";
        }
        IsLogging = inputs.Count == 0 || logs.Count > 0;
        if (!IsLogging) failure = $"Can't write to \"{session.Folder}\". Choose a different folder.";
        connections.EditSettings(Key, o => o["isLogging"] = IsLogging);
        return IsLogging;
    }

    public void Stop()
    {
        Close();
        (failure, Notice) = (null, null);
        connections.EditSettings(Key, o => o["isLogging"] = false);
    }

    /// <summary>Follows inputs that were added or removed while logging.</summary>
    public void Match()
    {
        if (!IsLogging) return;
        var inputs = Inputs;
        foreach (string gone in logs.Keys.Where(id => inputs.All(i => !Json.SameId(i.Id, id))).ToList())
        {
            logs[gone].Dispose();
            logs.Remove(gone);
        }
        Open([.. inputs.Where(i => !logs.ContainsKey(i.Id))]);
    }

    private IReadOnlyList<AudioInput> Inputs => connections.AudioInputs;

    private bool Open(IReadOnlyList<AudioInput> inputs)
    {
        foreach (var input in inputs)
        {
            string name = string.Join('-', new string([.. input.Name.Select(c => char.IsLetterOrDigit(c) ? c : ' ')]).Split(' ', StringSplitOptions.RemoveEmptyEntries));
            string path = Path.Combine(session.Folder, $"SPL-{name}-{session.Began.ToLocalTime().ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture)}-{session.Session}-{logs.Count + 1}.csv");
            try
            {
                Directory.CreateDirectory(session.Folder);
                logs[input.Id] = new(new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read), input, monitors.Hold(input.Id), now(),
                    why => failure = $"Couldn't write to \"{Path.GetFileName(path)}\": {why}");
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException or ArgumentException or NotSupportedException) { }
        }
        return logs.Count > 0;
    }

    private void Close()
    {
        foreach (var log in logs.Values) log.Dispose();
        logs.Clear();
        IsLogging = false;
    }

    /// <summary>Closes the files. Logging starts again the next time Relay does.</summary>
    public void Dispose() => Close();

    private sealed class Log : IDisposable
    {
        private readonly Lock gate = new();
        private readonly StreamWriter file;
        private readonly Gear.Shared<string, AudioMonitor>.Lease held;
        private readonly Action<string> failed;
        private SplReading? start;
        private double aSlowMax = double.NegativeInfinity, rawPeakMax = double.NegativeInfinity, zFastMax = double.NegativeInfinity;
        private bool closed;

        public Log(Stream stream, AudioInput input, Gear.Shared<string, AudioMonitor>.Lease held, DateTimeOffset at, Action<string> failed)
        {
            (this.held, this.failed) = (held, failed);
            file = new(stream, new UTF8Encoding(false)) { NewLine = "\n", AutoFlush = true };
            file.Write(string.Join('\n',
                "# SPL Input Log", $"# Generated: {SplMeter.Stamp(at)}", $"# Input Name: {input.Name}", $"# Device UID: {input.DeviceId}", $"# Channel Index: {input.Channel}",
                $"# Calibration Offset dB: {Number(input.Calibration)}", "# One row per second. spl = Z slow at the row time; peak = highest Z fast in the second;",
                "# leq_* = equivalent continuous level over the second. raw_* columns are uncalibrated dBFS.",
                "timestamp_iso,spl,peak,raw_dbfs,raw_peak_dbfs,raw_peak_dbfs_max_hold,raw_ac_dbfs,raw_dc_dbfs,calibration_offset_db,sample_rate_hz,weighting,time_weighting," +
                "a_fast,a_slow,a_slow_max,c_fast,c_slow,z_fast,z_slow,ca_fast,ca_slow,leq_a,leq_c,leq_z\n"));
            held.Value.Measured += Hear;
        }

        private static string Number(double value) => double.IsFinite(value) ? value.ToString("0.00", CultureInfo.InvariantCulture) : "";

        private void Hear(SplReading r)
        {
            lock (gate)
            {
                if (closed) return;
                if (r.IsLost)
                {
                    // A gap is left out, not logged as silence.
                    start = null;
                    return;
                }
                (aSlowMax, rawPeakMax, zFastMax) = (Math.Max(aSlowMax, r.ASlow), Math.Max(rawPeakMax, r.RawPeak), Math.Max(zFastMax, r.ZFast));
                if (start is null) start = r;
                if ((r.At - start.At).TotalSeconds < 1) return;
                double[] numbers = [r.ZSlow, zFastMax, r.Raw, r.RawPeak, rawPeakMax, r.CFast - r.Calibration, double.NaN, r.Calibration, r.Rate];
                double[] levels = [r.AFast, r.ASlow, aSlowMax, r.CFast, r.CSlow, r.ZFast, r.ZSlow, r.CFast - r.AFast, r.CSlow - r.ASlow, r.Average("a", start), r.Average("c", start), r.Average("z", start)];
                (start, zFastMax) = (r, r.ZFast);
                try { file.WriteLine($"{SplMeter.Stamp(r.At)},{string.Join(',', numbers.Select(Number))},z,slow,{string.Join(',', levels.Select(Number))}"); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    closed = true;
                    failed(e.Message);
                }
            }
        }

        public void Dispose()
        {
            held.Value.Measured -= Hear;
            lock (gate)
            {
                closed = true;
                try { file.Dispose(); }
                catch (IOException) { }
            }
            held.Dispose();
        }
    }
}
