using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Avalonia.Media.Imaging;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>Encrypts with a key only this Windows account has.</summary>
public sealed class WindowsSecretBox : ISecretBox
{
    /// <summary>Elsewhere, such as a developer's Mac, there's no such key, so nothing is written.</summary>
    public static ISecretBox Default() => OperatingSystem.IsWindows() ? new WindowsSecretBox() : new NoSecretBox();

    public string? Seal(string secret)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try { return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(secret), null, DataProtectionScope.CurrentUser)); }
        catch (CryptographicException) { return null; }
    }

    public string? Open(string sealed_)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(sealed_), null, DataProtectionScope.CurrentUser)); }
        catch (Exception e) when (e is CryptographicException or FormatException) { return null; }
    }
}

/// <summary>Everything the open dashboard is connected to besides Planning Center. Tiles hold what they show and let go when they close.</summary>
public sealed class Gear
{
    private readonly Dictionary<string, Task<Bitmap?>> pictures = [];

    public Connections Connections { get; }
    public GearNetwork Network { get; }
    public Shared<(Endpoint Endpoint, double Interval), ResolumeMonitor> Resolume { get; }
    public Shared<ProPresenterMonitor.Key, ProPresenterMonitor> ProPresenter { get; }

    public Shared<(Endpoint Endpoint, string? Model, int Channels), ShureReceiver> Shure { get; }
    public Shared<SennheiserReceiver.Key, SennheiserReceiver> Sennheiser { get; }
    public Shared<Endpoint, KlangProcessor> Klang { get; }
    public Shared<(Endpoint Endpoint, string Model, int ReplyPort), ConsoleMeterSource> Consoles { get; }
    /// <summary>A console said what an input is called: its address, its model, the input and the name.</summary>
    public event Action<Endpoint, string, int, string>? ConsoleNameRead;
    public Shared<Endpoint, ShureCharger> Chargers { get; }
    public CompanionQueue CompanionQueue { get; }
    public SmartLights Lights { get; }

    /// <summary>DiGiCo consoles an iPad uses through this PC.</summary>
    public DigicoSharing Sharing { get; }

    /// <summary>The computer's microphones and interfaces, and what each input in Settings hears, by the input's id.</summary>
    public IAudioCapture Audio { get; }
    public Shared<string, AudioMonitor> Inputs { get; }
    public SplLogging SplLogging { get; }

    public NdiVideo Ndi { get; }

    /// <summary>Speech recognition, which runs on this computer.</summary>
    public Speech Speech { get; }

    /// <summary>What Overview tiles have to say. The window shows it.</summary>
    public WirelessAlerts Alerts { get; }

    /// <summary>What the Overview tiles saw in Live Mode over the last hours.</summary>
    public WirelessHistory History { get; } = new();
    public Action<IReadOnlyList<WirelessAlert>, bool> ShowAlerts { get; set; } = (_, _) => { };

    /// <summary>The mix Relay last cued on each KLANG processor. The processor doesn't say, so this is all there is to show.</summary>
    public Dictionary<string, int> CuedMixes { get; } = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>What each tile last showed in Live Mode, kept on screen after it ends.</summary>
    public Dictionary<ProPresenterMonitor.Key, ProPresenterState> Paused { get; } = [];

    public Gear(Connections connections, GearNetwork? network = null, IAudioCapture? audio = null, string? logFolder = null, INdi? ndi = null, Speech? speech = null, Action<bool>? keepAwake = null)
    {
        (Connections, Network, Audio) = (connections, network ?? new(), audio ?? new NoAudio());
        CompanionQueue = new(Network);
        Lights = new(Connections, Network);
        Resolume = new(k => new(k.Endpoint, k.Interval, Network));
        ProPresenter = new(k => new(k, Network));
        Shure = new(k => new(k.Endpoint, k.Model, k.Channels, Network));
        Sennheiser = new(k => new(k, Network));
        Klang = new(k => new(k, KlangId, Network));
        Chargers = new(k => new(k, Network));
        Speech = speech ?? new(Connections, Path.Combine(AppSettings.Folder, "Speech"));
        Ndi = new(ndi ?? NdiRuntime.Lazily(), Network.Now, Network.Wait);
        Alerts = new((alerts, sound) =>
        {
            History.Record(alerts, Network.Now());
            ShowAlerts(alerts, sound);
        });
        var lines = new DigicoLines(Network);
        Consoles = new(k =>
        {
            var source = ConsoleMeterSource.Open(k.Endpoint, k.Model, k.ReplyPort, Network, lines);
            source.NameRead += (input, name) => ConsoleNameRead?.Invoke(k.Endpoint, k.Model, input, name);
            return source;
        });
        Sharing = new(Connections, Network, lines) { KeepAwake = keepAwake ?? Awake.Keep };
        Inputs = new(id => new(Connections.AudioInput(id) ?? AudioInput.Create("Input"), Audio, () => Network.Now()));
        SplLogging = new(Connections, Inputs, logFolder ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "Relay", "SPL Logs"), () => Network.Now());
        Connections.Changed += () =>
        {
            foreach (var monitor in Inputs.Running)
                if (Connections.AudioInput(monitor.InputId) is { } input) monitor.Update(input);
            SplLogging.Match();
            Sharing.Match();
        };
        Sharing.Match();
    }

    /// <summary>Null for an input this computer doesn't have, such as one a tile brought from another.</summary>
    public Shared<string, AudioMonitor>.Lease? HoldInput(string? id) => Connections.AudioInput(id) is { } input ? Inputs.Hold(input.Id) : null;

    public double? Calibration(string id) => Connections.AudioInput(id)?.Calibration;

    public static Gear Default() => new(new(Path.Combine(AppSettings.Folder, "connections.json"), WindowsSecretBox.Default()), audio: NoAudio.OrReal());

    public double ProPresenterInterval => Connections.Settings("proPresenterSettings")?.Num("pollInterval") is { } s ? Math.Clamp(s, 0.1, 10) : 0.5;

    // Mixers and wireless

    /// <summary>What KLANG lists Relay under, the same each time so it counts as one device.</summary>
    private string KlangId
    {
        get
        {
            if (Connections.Value("klangClientId") is { Length: 4 } saved) return saved;
            string made = Random.Shared.Next(0x1000, 0x10000).ToString("x4");
            Connections.SetValue("klangClientId", made);
            return made;
        }
    }

    /// <summary>Null for a device that isn't on the network, or has no address yet.</summary>
    public Shared<(Endpoint, string?, int), ShureReceiver>.Lease? HoldShure(DeviceProfile device) =>
        device.IsEnabled && device.Endpoint.Host.Length > 0 && device.Model?.OnNetwork != false ? Shure.Hold(ShureKey(device)) : null;

    private static (Endpoint, string?, int) ShureKey(DeviceProfile device) => (device.Endpoint with { Port = 2202 }, device.Model?.Id, device.Channels);

    /// <summary>The connection to a receiver if something has it open.</summary>
    public ShureReceiver? RunningShure(DeviceProfile device) => Shure.Peek(ShureKey(device));

    public Shared<SennheiserReceiver.Key, SennheiserReceiver>.Lease? HoldSennheiser(DeviceProfile device) =>
        device.IsEnabled && device.Endpoint.Host.Length > 0 && device.Model is { OnNetwork: true } model
            ? Sennheiser.Hold(new(device.Id, device.Endpoint with { Port = model.Port }, model.Id, device.Channels, device.PollSeconds, Connections.Secret(device.Id), Certificate(device))) : null;

    public Shared<Endpoint, KlangProcessor>.Lease? HoldKlang(DeviceProfile device) =>
        device.IsEnabled && device.Endpoint.Host.Length > 0 ? Klang.Hold(device.Endpoint with { Port = 9110 }) : null;

    /// <summary>A console's meters, or a KLANG processor's.</summary>
    public (IDisposable Lease, IMeterSource Source)? HoldMeters(DeviceProfile device)
    {
        if (device.Kind == DeviceProfile.Klang) return HoldKlang(device) is { } processor ? (processor, processor.Value) : null;
        if (!device.IsEnabled || device.Endpoint.Host.Length == 0 || !ConsoleMetersSettings.IsSupported(device)) return null;
        var lease = Consoles.Hold((device.Endpoint, device.Model!.Id, device.DigicoReplyPort));
        return (lease, lease.Value);
    }

    /// <summary>The certificate that was trusted for a Spectera.</summary>
    public string? Certificate(DeviceProfile device) => Connections.Settings("trustedCertificates")?.Str(device.Id);
    public void Trust(DeviceProfile device, string certificate) => Connections.EditSettings("trustedCertificates", o => o[device.Id] = certificate);

    public KlangControl KlangControl(DeviceProfile device) => Relay.Core.Gear.KlangControl.From(Connections.Settings("klangControl")?.Obj(device.Id));

    private const string KlangChanges = "klangChanges";
    private readonly Dictionary<string, KlangLimiter> klangLimiters = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Changes a KLANG processor if its settings allow it, and keeps what was sent in the list Settings shows.
    /// Every change goes through here.
    /// </summary>
    /// <param name="source">What asked for it: "Automation", "Button" or "Cue tile".</param>
    public async Task<(string? Failure, string Detail)> ChangeKlang(DeviceProfile device, KlangProcessor processor, KlangAction action, string source)
    {
        if (KlangControl(device).Problem(device, action) is { } problem) return (problem, "");
        var (write, refusal) = processor.Plan(action, device.Name);
        if (write is null) return (refusal, "");
        if (!klangLimiters.TryGetValue(device.Id, out var limiter)) klangLimiters[device.Id] = limiter = new();
        if (!limiter.Allows(Network.Now())) return ("Too many KLANG changes at once. Relay skipped this one.", "");
        string summary = processor.Describe(write);
        var change = await processor.Send(write);
        var entry = new KlangLogEntry(Json.NewId(), Network.Now(), device.Id, summary, source, change.Status, change.Detail);
        KeepKlang(log => [entry, .. log]);
        if (change.Status == KlangChangeStatus.NotSent) return (change.Detail, "");
        if (write.Kind == KlangWriteKind.Cue) CuedMixes[device.Id] = write.Mix;
        if (change.Status == KlangChangeStatus.Sent) _ = Check();
        return (null, summary);

        async Task Check()
        {
            await change.Settled;
            KeepKlang(log => log.Select(e => e.Id == entry.Id ? e with { Status = change.Status, Detail = change.Detail } : e));
        }
    }

    /// <summary>What Relay changed on a processor, the newest first.</summary>
    public IReadOnlyList<KlangLogEntry> KlangLog(DeviceProfile device) => [.. AllKlangLog.Where(e => Json.SameId(e.DeviceId, device.Id))];
    public void ClearKlangLog(DeviceProfile device) => KeepKlang(log => log.Where(e => !Json.SameId(e.DeviceId, device.Id)));

    private IEnumerable<KlangLogEntry> AllKlangLog => Connections.Settings(KlangChanges)?.Arr("log")?.OfType<JsonObject>().Select(KlangLogEntry.From).OfType<KlangLogEntry>() ?? [];

    private void KeepKlang(Func<IEnumerable<KlangLogEntry>, IEnumerable<KlangLogEntry>> change)
    {
        var kept = change(AllKlangLog.ToList()).Take(KlangLogEntry.Most).ToList();
        Connections.EditSettings(KlangChanges, all => all["log"] = new JsonArray([.. kept.Select(e => (JsonNode)e.ToJson())]));
    }

    /// <summary>Keeps a name the receiver reported, so tiles can show it before they connect.</summary>
    public void Hear(DeviceProfile device, ShureReceiver receiver)
    {
        if (receiver.State.Channels.Count(c => c.Name is { } name && device.Hear(c.Number, name)) > 0) Connections.Put("devices", device);
    }

    /// <summary>Asks a receiver that was just added what its channels are called, so tiles have names before Live Mode.</summary>
    public async Task ReadNames(DeviceProfile device)
    {
        if (HoldShure(device) is not { } lease) return;
        using (lease)
            for (int i = 0; i < 50 && lease.Value.Error is null; i++)
            {
                await Network.Wait(TimeSpan.FromSeconds(0.1), default);
                if (!lease.Value.IsConnected || lease.Value.State.Channels.All(c => c.Name is null)) continue;
                // The names come one by one. By then they've all had time to.
                await Network.Wait(TimeSpan.FromSeconds(1), default);
                break;
            }
        // It may have been changed or removed meanwhile.
        if (Connections.Device(device.Id) is { } now) Hear(now, lease.Value);
    }

    /// <summary>The wireless channels of every receiver set up here, by receiver.</summary>
    public IReadOnlyList<GearChannel> Channels() =>
    [
        .. from device in Connections.Devices
           where device.Kind is DeviceProfile.Shure or DeviceProfile.Sennheiser
           orderby device.Name
           from channel in Enumerable.Range(1, device.Channels)
           select new GearChannel(device.Kind == DeviceProfile.Shure ? "shure" : "sennheiser", device.Id, device.Name, channel, HeardName(device, channel), device.IsIem),
    ];

    /// <summary>What a channel saved in a dashboard is called, or null when its receiver isn't on this computer's list.</summary>
    public string? ChannelName(string? deviceId, int channel)
    {
        if (Connections.Device(deviceId) is not { } device) return null;
        return HeardName(device, channel) ?? $"{device.Name} CH {channel}";
    }

    /// <summary>What the receiver itself calls a channel, or null.</summary>
    public string? HeardName(DeviceProfile device, int channel) => device.Kind == DeviceProfile.Sennheiser
        ? Sennheiser.Running.FirstOrDefault(r => Json.SameId(r.DeviceId, device.Id))?.State[channel]?.Name : device.ChannelName(channel);

    /// <summary>A picture from gear, loaded once for each version of it. Null until it's here, and when there isn't one.</summary>
    public Bitmap? Picture(Endpoint endpoint, string? path, string? version)
    {
        if (path is null) return null;
        string key = $"{endpoint}{path}|{version}";
        if (!pictures.TryGetValue(key, out var task))
        {
            // Clips come and go all day; the ones not on screen load again if they return.
            if (pictures.Count >= 200) pictures.Clear();
            pictures[key] = task = Load(endpoint, path);
        }
        return task.IsCompletedSuccessfully ? task.Result : null;
    }

    private async Task<Bitmap?> Load(Endpoint endpoint, string path)
    {
        try { return Decode(await Network.Send(HttpMethod.Get, endpoint, path, TimeSpan.FromSeconds(4), default)); }
        catch (GearException) { return null; }
    }

    public static Bitmap? Decode(byte[]? data)
    {
        if (data is not { Length: > 0 }) return null;
        try { return new Bitmap(new MemoryStream(data)); }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or IOException) { return null; }
    }
}
