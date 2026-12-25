using System.Text.Json.Nodes;
using Relay.Core.Automation;

namespace Relay.Core.Gear;

public enum KlangPhase { Connecting, Online, NotAnswering, VersionRefused, Failed }

/// <summary>What a KLANG processor says about itself.</summary>
public sealed record KlangUnit(string Name, string Product, string Kos, int Channels, int Mixes)
{
    /// <summary>"vokal rack · KLANG:vokal+ · KOS 6.1.3 · 16 mixes, 48 inputs"</summary>
    public string Text => string.Join(" · ", new[] { Name, Product, Kos.Length > 0 ? $"KOS {Kos}" : "" }.Where(p => p.Length > 0).Append($"{Mixes} mixes, {Channels} inputs"));
}

/// <summary>
/// A live connection to one KLANG in-ear processor (KOS 6.1 or later) over OSC. It reads mix names and output
/// levels; the only change it can make is which mix the cue output plays.
/// </summary>
public sealed class KlangProcessor : IDisposable, IMeterSource
{
    // Relay says it's KLANG:app 6.1.3: an older version is refused, or gets its meters the old way.
    private const int Version = 60103, Technician = 40;
    private const float Silence = 80;
    private static readonly TimeSpan OfflineAfter = TimeSpan.FromSeconds(8), KeepAlive = TimeSpan.FromSeconds(20), Retry = TimeSpan.FromSeconds(3);

    public string Address => endpoint.Host;

    private readonly CancellationTokenSource stopping = new();
    private readonly GearNetwork network;
    private readonly Endpoint endpoint;
    private readonly string uid;
    private readonly SortedDictionary<int, string> mixes = [];
    private IGearDatagrams? line;
    private DateTimeOffset? heardAt, askedAt;
    private bool following;

    public KlangPhase Phase { get; private set; }
    public string? Error { get; private set; }
    public KlangUnit? Unit { get; private set; }
    public MeterFrame? Frame { get; private set; }

    /// <summary>Levels come 4 to 10 times a second, sometimes in bursts.</summary>
    public TimeSpan StaleAfter => TimeSpan.FromSeconds(2);

    public KlangProcessor(Endpoint endpoint, string uid, GearNetwork network)
    {
        (this.endpoint, this.uid, this.network) = (endpoint, uid, network);
        _ = Run();
    }

    /// <summary>By number. A mix the processor hasn't named yet isn't here.</summary>
    public IReadOnlyDictionary<int, string> Mixes => mixes;
    public int MixCount => Math.Max(Unit?.Mixes ?? 0, mixes.Count > 0 ? mixes.Keys.Last() : 0);
    public string MixName(int mix) => mixes.GetValueOrDefault(mix) is { Length: > 0 } name ? name : $"Mix {mix}";

    public string? Failure => Phase switch
    {
        KlangPhase.Failed => Error,
        KlangPhase.VersionRefused => VersionAdvice(Unit?.Kos),
        _ => null,
    };

    /// <summary>It always sends every mix, so there's nothing to ask for.</summary>
    public void Want(object tile, IReadOnlyList<int>? channels, bool dynamics) { }

    public static string VersionAdvice(string? kos)
    {
        const string refused = "The processor didn’t accept Relay’s KLANG version (6.1.3).";
        var parts = (kos ?? "").Split('.').Select(p => int.TryParse(p, out int n) ? n : -1).Where(n => n >= 0).ToList();
        if (parts.Count < 2) return refused + " If it runs a KOS older than 6.1, update it. If it’s newer, check for a Relay update.";
        return (parts[0], parts[1]).CompareTo((6, 1)) < 0 ? refused + " Update the processor to KOS 6.1 or later."
            : refused + $" It runs KOS {kos}, which may be newer than this Relay supports. Check for a Relay update.";
    }

    /// <summary>Plays a mix on the cue output, or nothing for 0. The processor doesn't say what it's cueing, so nothing can check it.</summary>
    public async Task<bool> Cue(int mix)
    {
        if (Phase != KlangPhase.Online || line is not { } open) return false;
        try
        {
            await open.Send(new OscMessage("/KLANGfabrik/control/AssignCueOut", [mix, uid]).ToBytes(), stopping.Token);
            return true;
        }
        catch (Exception e) when (e is GearException or OperationCanceledException) { return false; }
    }

    private async Task Run()
    {
        var stop = stopping.Token;
        while (!stop.IsCancellationRequested)
        {
            using var closing = CancellationTokenSource.CreateLinkedTokenSource(stop);
            try
            {
                using var open = await network.OpenUdp(endpoint, 0, stop);
                (line, askedAt, Error) = (open, null, null);
                if (Phase == KlangPhase.Failed) Phase = KlangPhase.Connecting;
                var ended = await Task.WhenAny(Listen(open, closing.Token), Ask(open, closing.Token));
                closing.Cancel();
                await ended;
            }
            catch (OperationCanceledException) { }
            catch (GearException e) { (Phase, Error) = (KlangPhase.Failed, e.Message); }
            line = null;
            await network.Wait(Retry, stop);
        }
    }

    private async Task Listen(IGearDatagrams open, CancellationToken stop)
    {
        while (true)
        {
            byte[] packet = await open.Receive(stop);
            heardAt = network.Now();
            // The followed mix's settings come compressed. Nothing here shows them.
            if (packet is [0x78, ..]) continue;
            foreach (var message in OscMessage.Parse(packet)) Take(message, heardAt.Value);
        }
    }

    private void Take(OscMessage message, DateTimeOffset now)
    {
        var a = message.Arguments;
        string Text(int i) => a.ElementAtOrDefault(i) as string ?? "";
        switch (message.Address)
        {
            case "/KLANGapp/control/UserInfo" or "/Ka/control/UserInfo":
                if (Text(0) == "Version Mismatch") Phase = KlangPhase.VersionRefused;
                else if (a.ElementAtOrDefault(2) is int mix and > 0)
                {
                    mixes[mix] = Text(0).Trim();
                    Unit = new(Text(11), Text(7), Text(8), a.ElementAtOrDefault(12) as int? ?? 0, a.ElementAtOrDefault(13) as int? ?? 0);
                    if (Phase != KlangPhase.VersionRefused) Phase = KlangPhase.Online;
                }
                break;
            case "/KLANGfabrik/user/OutputMeters" or "/Kf/user/OutputMeters" when Bytes(a) is { } levels:
                // Two for each mix, left and right. The louder one shows.
                Frame = new([.. levels.Chunk(2).Where(p => p.Length == 2).Select(p => Math.Max(Level(p[0]), Level(p[1])))], now);
                break;
        }
    }

    private static float Level(byte value) => value >= Silence ? MeterFrame.Floor : -value;

    /// <summary>A count, then one byte for each meter, four to a number, the lowest first.</summary>
    internal static byte[]? Bytes(IReadOnlyList<object?> arguments)
    {
        if (arguments.FirstOrDefault() is not int count || count is < 0 or > 1024) return null;
        var bytes = arguments.Skip(1).OfType<int>().SelectMany(n => new[] { (byte)n, (byte)(n >> 8), (byte)(n >> 16), (byte)(n >> 24) }).Take(count).ToArray();
        return bytes.Length == count ? bytes : null;
    }

    private async Task Ask(IGearDatagrams open, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            var now = network.Now();
            bool answering = heardAt is { } at && now - at < OfflineAfter;
            if (!answering)
            {
                following = false;
                if (heardAt is not null && Phase is (KlangPhase.Online or KlangPhase.Connecting)) Phase = KlangPhase.NotAnswering;
            }
            else if (Phase == KlangPhase.NotAnswering && Unit is not null) Phase = KlangPhase.Online;
            if (askedAt is null || now - askedAt >= (answering ? KeepAlive : Retry))
            {
                askedAt = now;
                await open.Send(new OscMessage("/KLANGfabrik/control/ConnectRequest", [open.LocalPort, Version, Technician, "Relay", uid]).ToBytes(), stop);
            }
            // Meters only come to those who follow a mix. Which one makes no difference.
            if (Phase == KlangPhase.Online && !following)
            {
                following = true;
                await open.Send(new OscMessage("/KLANGfabrik/control/SwitchUser", [1, "", Technician, uid]).ToBytes(), stop);
            }
            await network.Wait(TimeSpan.FromSeconds(0.5), stop);
        }
    }

    public void Dispose()
    {
        stopping.Cancel();
        stopping.Dispose();
    }
}

/// <summary>What Relay may change on a processor. Off until turned on for that processor, on this computer only.</summary>
public sealed record KlangControl(bool IsEnabled, bool AllowsCue)
{
    public static KlangControl From(JsonObject? json) => new(json?.Bool("isEnabled") ?? false, json?.Bool("allowsCue") ?? true);

    /// <summary>What in the settings stops a cue, or null.</summary>
    public string? Problem(DeviceProfile device) =>
        !device.IsEnabled ? $"{device.Name} is turned off in Settings › External Devices."
        : !IsEnabled ? $"Control is off for {device.Name}. Turn it on in Settings › External Devices."
        : !AllowsCue ? $"Engineer Cue isn’t allowed on {device.Name}. Allow it in Settings › External Devices."
        : null;
}

public sealed record KlangCueSettings(string? DeviceId, IReadOnlyList<int>? Mixes, int Columns, bool ShowsOff, bool TapTurnsOff, bool WorksWhileEditing)
{
    public const int MostMixes = 16, MostColumns = 8;

    public static KlangCueSettings From(ModuleModel module)
    {
        var s = module.Settings;
        return new(s.Str("deviceID"), s.Arr("mixes")?.Select(n => Json.Num(n)).OfType<double>().Select(n => (int)n).Where(n => n is >= 1 and <= MostMixes).Distinct().Order().ToList(),
            Math.Clamp(s.Int("columns") ?? 0, 0, MostColumns), s.Bool("showsOffButton") ?? true, s.Bool("tapCuedMixToTurnOff") ?? true, s.Bool("worksWhileEditing") ?? false);
    }

    /// <summary>The processor that was picked, or the only one there is.</summary>
    public DeviceProfile? Device(IEnumerable<DeviceProfile> devices)
    {
        var processors = devices.Where(d => d.Kind == DeviceProfile.Klang).ToList();
        return DeviceId is null ? processors.Count == 1 ? processors[0] : null : processors.FirstOrDefault(d => Json.SameId(d.Id, DeviceId));
    }

    public IReadOnlyList<int> Shown(int count)
    {
        if (count == 0) count = MostMixes;
        return Mixes is { } picked ? [.. picked.Where(m => m <= count)] : [.. Enumerable.Range(1, count)];
    }

    /// <summary>Columns and button height. Narrower buttons are used before the list has to scroll.</summary>
    public (int Columns, double Height, bool Scrolls) Layout(double width, double height, int count)
    {
        const double gap = 6, least = 28;
        if (count == 0) return (1, least, false);
        int Rows(int columns) => (count + columns - 1) / columns;
        double Needed(int columns) => Rows(columns) * least + gap * (Rows(columns) - 1);
        int columns = Columns > 0 ? Math.Min(Columns, count) : Math.Clamp((int)(width / 96), 1, count);
        if (Columns == 0)
            for (int most = Math.Max(columns, Math.Min(count, (int)(width / 60))); columns < most && Needed(columns) > height;) columns++;
        return (columns, Math.Clamp((height - gap * (Rows(columns) - 1)) / Rows(columns), least, 64), Needed(columns) > height + 0.5);
    }
}
