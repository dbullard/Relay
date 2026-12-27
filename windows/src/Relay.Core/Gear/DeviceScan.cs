using System.Net;
using System.Net.Sockets;
using System.Text.Json.Nodes;

namespace Relay.Core.Gear;

/// <summary>A receiver or console a scan found.</summary>
/// <param name="Name">What it's called on the list, and what it's saved as.</param>
public sealed record FoundDevice(string Kind, string Name, Endpoint Endpoint)
{
    public string? Model { get; init; }

    /// <summary>What to show for a model Relay doesn't save, such as "KLANG:vokal+ · KOS 6.1.3".</summary>
    public string? Detail { get; init; }

    /// <summary>What stays the same when its address changes: a Shure device's own id, or a KLANG's serial number.</summary>
    public string? Identity { get; init; }

    /// <summary>The name set on the device itself, when it told.</summary>
    public string? ReportedName { get; init; }

    /// <summary>The address it says is its own. It can answer over more than one network.</summary>
    public string? OwnAddress { get; init; }

    /// <summary>It answered, but without saying what it is.</summary>
    public bool IsVague { get; init; }

    /// <summary>More that's saved with it, under Relay for Mac's names.</summary>
    public JsonObject Extra { get; init; } = [];

    /// <summary>The same through a scan, whatever else is learned about it.</summary>
    public string Key => $"{Kind}|{Endpoint}";

    public DeviceModel? KnownModel => ToProfile().Model;

    public DeviceProfile ToProfile()
    {
        var device = DeviceProfile.Create(Kind, Name, Endpoint.Host, Model);
        device.Endpoint = Endpoint;
        foreach (var (key, value) in Extra) device.Json[key] = value?.DeepClone();
        if (Kind == DeviceProfile.Shure && ReportedName is { } name) device.Json["shureDeviceIDName"] = name;
        return device;
    }
}

/// <summary>
/// Looks for wireless receivers and consoles on this computer's own networks, in each maker's own way. It only
/// asks what things are: nothing it sends changes a setting on anything.
/// </summary>
public sealed class DeviceScan(GearNetwork network, Connections connections) : IDisposable
{
    /// <summary>It ends once this long has passed without anything new.</summary>
    private static readonly TimeSpan Quiet = TimeSpan.FromSeconds(15), Tick = TimeSpan.FromSeconds(0.25);
    private static readonly TimeSpan ConnectLimit = TimeSpan.FromSeconds(2);
    private const int AtOnce = 64;

    private readonly object gate = new();
    private readonly List<FoundDevice> found = [];
    private readonly HashSet<string> notConsoles = [];
    private CancellationTokenSource? stopping;
    private TimeSpan silence;
    private int sweeps;
    private string klangId = "";

    /// <summary>Something was found, or the scan ended. It can come on any thread.</summary>
    public event Action? Changed;

    public bool IsRunning { get; private set; }

    /// <summary>Why Shure gear can't be found, when it can't.</summary>
    public string? Problem { get; private set; }

    public IReadOnlyList<FoundDevice> Found
    {
        get { lock (gate) return [.. found]; }
    }

    public void Start()
    {
        Stop();
        klangId = ScanId();
        CancellationTokenSource run;
        lock (gate)
        {
            found.Clear();
            notConsoles.Clear();
            (stopping, IsRunning, Problem, silence, sweeps) = (run = new(), true, null, TimeSpan.Zero, 0);
        }
        Changed?.Invoke();
        _ = Task.Run(() => Run(run));
    }

    public void Stop()
    {
        lock (gate)
        {
            if (!IsRunning) return;
            IsRunning = false;
            stopping!.Cancel();
        }
        Changed?.Invoke();
    }

    public void Dispose() => Stop();

    private async Task Run(CancellationTokenSource run)
    {
        var stop = run.Token;
        var networks = network.Networks();
        // A self-made address means that network has nothing on it that gives them out. Look there only when there's no other.
        var hosts = (networks.Any(n => !n.IsLinkLocal) ? networks.Where(n => !n.IsLinkLocal) : networks).SelectMany(n => n.Hosts).Distinct().ToList();
        List<IPAddress> everyone = [.. networks.Select(n => n.Broadcast).Append(IPAddress.Broadcast).Distinct()];
        _ = Guarded(() => Shure(stop), stop);
        _ = Guarded(() => Sennheiser(stop), stop);
        _ = Guarded(() => Klang(everyone, stop), stop);
        _ = Guarded(() => Behringer(everyone, networks, stop), stop);
        _ = Guarded(() => Wing(stop), stop);
        _ = Guarded(() => Sweep(hosts, AllenHeathScan.Port, (host, talk) => AllenHeath(host, false, talk, stop), stop), stop);
        _ = Guarded(() => Sweep(hosts, AllenHeathScan.SurfacePort, (host, talk) => AllenHeath(host, true, talk, stop), stop), stop);
        _ = Guarded(() => Sweep(hosts, YamahaScan.Port, (host, talk) => Yamaha(host, talk, stop), stop), stop);

        while (!stop.IsCancellationRequested)
        {
            await network.Wait(Tick, stop);
            lock (gate)
            {
                silence += Tick;
                if (silence >= Quiet && Volatile.Read(ref sweeps) == 0) break;
            }
        }
        // It may have been started again in the meantime.
        lock (gate)
            if (stopping != run) return;
        Stop();
    }

    /// <summary>One way of looking failing leaves the others going.</summary>
    private static async Task Guarded(Func<Task> look, CancellationToken stop)
    {
        try { await look(); }
        catch (Exception e) when (e is GearException or OperationCanceledException or SocketException or IOException or ObjectDisposedException) { }
    }

    /// <summary>Adds it, or changes the one that's there.</summary>
    private void Add(FoundDevice device, Func<FoundDevice, bool>? same = null, Func<FoundDevice, FoundDevice?>? merge = null, CancellationToken stop = default)
    {
        lock (gate)
        {
            if (stop.IsCancellationRequested || !IsRunning) return;
            int at = found.FindIndex(f => f.Kind == device.Kind && (same?.Invoke(f) ?? f.Endpoint.Host == device.Endpoint.Host));
            if (at < 0)
            {
                found.Add(device);
                silence = TimeSpan.Zero;
            }
            else if ((merge is null ? device : merge(found[at])) is { } next && next with { Extra = found[at].Extra } != found[at]) found[at] = next;
            else return;
        }
        Changed?.Invoke();
    }

    // Shure

    private async Task Shure(CancellationToken stop)
    {
        IOpenPort port;
        try { port = network.OpenPort(new(ShureScan.Port, IPAddress.Parse(ShureScan.Group))); }
        catch (GearException)
        {
            lock (gate)
                if (!stop.IsCancellationRequested) Problem = $"Shure devices can't be found: UDP port {ShureScan.Port} is in use by another app (Shure Wireless Workbench, for example).";
            Changed?.Invoke();
            return;
        }
        using var open = port;
        using var few = new SemaphoreSlim(4);
        var asked = new HashSet<string>();
        await Task.WhenAll(Guarded(Ask, stop), Hear(port, (data, from) =>
        {
            if (ShureScan.Read(data, from) is not { } device) return;
            // Each message can hold a part of it.
            Add(device, null, before => before with
            {
                Name = before.ReportedName ?? device.Name, Model = device.Model ?? before.Model, Identity = device.Identity ?? before.Identity, Extra = Merged(before.Extra, device.Extra),
            }, stop);
            if (asked.Add(from)) _ = Guarded(() => AskName(from), stop);
        }, stop));

        async Task Ask()
        {
            var group = new IPEndPoint(IPAddress.Parse(ShureScan.Group), ShureScan.Port);
            for (int round = 0; !stop.IsCancellationRequested; round++)
            {
                await port.Send(ShureScan.Probe(Random.Shared.Next(1, 65536)), group, stop);
                await network.Wait(TimeSpan.FromSeconds(round < 2 ? 1 : 4), stop);
            }
        }

        async Task AskName(string host)
        {
            string? name = null;
            await few.WaitAsync(stop);
            try
            {
                await using var talk = await GearTalk.Open(network, new(host, ShureScan.ControlPort), ConnectLimit, stop);
                if (talk is null) return;
                await talk.Send(ShureScan.AskName, stop);
                await talk.Until(heard => (name = ShureScan.Name(heard)) is not null, TimeSpan.FromSeconds(2.5), stop);
            }
            finally { few.Release(); }
            if (name is null) return;
            lock (gate)
            {
                int at = found.FindIndex(f => f.Kind == DeviceProfile.Shure && f.Endpoint.Host == host);
                if (at < 0) return;
                found[at] = found[at] with { Name = name, ReportedName = name };
            }
            Changed?.Invoke();
        }

        static JsonObject Merged(JsonObject before, JsonObject after)
        {
            var all = (JsonObject)before.DeepClone();
            foreach (var (key, value) in after) all[key] = value?.DeepClone();
            return all;
        }
    }

    private async Task Hear(IOpenPort port, Action<byte[], string> take, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            var (data, from) = await port.Receive(stop);
            take(data, from.Address.ToString());
        }
    }

    // Sennheiser

    private async Task Sennheiser(CancellationToken stop)
    {
        using var browser = network.Browse(["_ssc._udp", "_ssc._tcp"]);
        var asked = new HashSet<string>();
        while (!stop.IsCancellationRequested)
        {
            // The one over UDP is the one Relay reads.
            foreach (var service in browser.Found.OrderBy(s => s.Type != "_ssc._udp"))
            {
                var endpoint = new Endpoint(service.Address.Address.ToString(), service.Address.Port);
                if (!asked.Add(endpoint.Host)) continue;
                string? model = SennheiserScan.Model(service.Name) ?? (endpoint.Port == 443 ? SennheiserModels.Spectera : null);
                _ = Guarded(() => Identify(new(DeviceProfile.Sennheiser, service.Name, endpoint) { Model = model }), stop);
            }
            await network.Wait(Tick, stop);
        }

        async Task Identify(FoundDevice device)
        {
            Add(device, stop: stop);
            // A Spectera's own interface is encrypted, with a password.
            if (device.Endpoint.Port == 443) return;
            using var line = await network.OpenUdp(device.Endpoint, 0, stop);
            await line.Send(SennheiserScan.Probe, stop);
            using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
            var answer = Answer();
            await Task.WhenAny(answer, network.Wait(TimeSpan.FromSeconds(2), limited.Token));
            if (!answer.IsCompletedSuccessfully)
            {
                limited.Cancel();
                return;
            }
            limited.Cancel();
            var (product, name) = await answer;
            // Ceiling microphones and speakers answer the same way.
            if (product is not null && SennheiserModels.All.FirstOrDefault(m => m.Id == SennheiserScan.Model(product)) is not { OnNetwork: true })
            {
                lock (gate) found.RemoveAll(f => f.Key == device.Key);
                Changed?.Invoke();
                return;
            }
            Add(device with { Name = name ?? device.Name, Model = SennheiserScan.Model(product) ?? device.Model, ReportedName = name }, stop: stop);

            async Task<(string? Product, string? Name)> Answer()
            {
                while (true)
                    if (SennheiserScan.Read(await line.Receive(limited.Token)) is { } read && (read.Product ?? read.Name) is not null) return read;
            }
        }
    }

    // KLANG

    private async Task Klang(IReadOnlyList<IPAddress> everyone, CancellationToken stop)
    {
        using var port = network.OpenPort(new());
        await Task.WhenAll(Guarded(Ask, stop), Hear(port, (data, from) =>
        {
            if (KlangScan.Read(data, from) is not { } device) return;
            Add(device, f => (device.Identity is not null && f.Identity == device.Identity) || f.Endpoint.Host == device.Endpoint.Host, before =>
                (before.IsVague && !device.IsVague ? device : before) with { Endpoint = Better(before.Endpoint, device.Endpoint, before.OwnAddress, device.OwnAddress) }, stop);
        }, stop));

        async Task Ask()
        {
            byte[] probe = KlangScan.Probe(port.LocalPort, klangId);
            for (int round = 0; round < 2; round++)
            {
                if (round > 0) await network.Wait(TimeSpan.FromSeconds(1.5), stop);
                foreach (var address in everyone) await Try(port, probe, address, KlangScan.Port, stop);
            }
        }

        static Endpoint Better(Endpoint first, Endpoint second, params string?[] own) =>
            first == second || own.Contains(first.Host) ? first : own.Contains(second.Host) || first.Host.StartsWith("169.254.") ? second : first;
    }

    /// <summary>One id for every scan, so the processor's list of devices shows "Relay Scan" once. It can't be the one a connection uses.</summary>
    private string ScanId()
    {
        string? connection = connections.Value("klangClientId");
        if (connections.Value("klangScanClientId") is { Length: 4 } saved && saved != connection) return saved;
        string id;
        do id = Random.Shared.Next(0x1000, 0x10000).ToString("x4"); while (id == connection);
        connections.SetValue("klangScanClientId", id);
        return id;
    }

    /// <summary>A network that refuses one message, such as one without a way out, doesn't stop the rest.</summary>
    private static async Task Try(IOpenPort port, byte[] data, IPAddress to, int toPort, CancellationToken stop)
    {
        try { await port.Send(data, new(to, toPort), stop); }
        catch (GearException) { }
    }

    // Behringer and Midas

    private async Task Behringer(IReadOnlyList<IPAddress> everyone, IReadOnlyList<Subnet> networks, CancellationToken stop)
    {
        using var port = network.OpenPort(new());
        await Task.WhenAll(Guarded(Ask, stop), Hear(port, (data, from) =>
        {
            if (BehringerScan.Read(data, from) is { } device) Add(device, f => f.Endpoint == device.Endpoint, stop: stop);
        }, stop));

        async Task Ask()
        {
            foreach (var address in everyone) await Try(port, BehringerScan.Probe, address, BehringerScan.Port, stop);
            // Some networks don't pass on a message to everyone.
            int sent = 0;
            foreach (string host in networks.Where(n => !n.IsLinkLocal).SelectMany(n => n.Hosts).Distinct())
            {
                await Try(port, BehringerScan.Probe, IPAddress.Parse(host), BehringerScan.Port, stop);
                if (++sent % 16 == 0) await network.Wait(TimeSpan.FromMilliseconds(20), stop);
            }
        }
    }

    private async Task Wing(CancellationToken stop)
    {
        using var port = network.OpenPort(new());
        await Task.WhenAll(Guarded(Ask, stop), Hear(port, (data, from) =>
        {
            if (BehringerScan.ReadWing(data, from) is { } device) Add(device, f => f.Endpoint == device.Endpoint, stop: stop);
        }, stop));

        async Task Ask()
        {
            while (!stop.IsCancellationRequested)
            {
                await Try(port, BehringerScan.WingProbe, IPAddress.Broadcast, BehringerScan.WingPort, stop);
                await network.Wait(TimeSpan.FromSeconds(3), stop);
            }
        }
    }

    // Consoles that take a connection

    /// <summary>Tries a port on every address, a few at a time so that switches and routers don't mind.</summary>
    private async Task Sweep(IReadOnlyList<string> hosts, int port, Func<string, GearTalk, Task> talk, CancellationToken stop)
    {
        Interlocked.Increment(ref sweeps);
        try
        {
            using var few = new SemaphoreSlim(AtOnce);
            var tries = new List<Task>();
            foreach (string host in hosts)
            {
                await few.WaitAsync(stop);
                tries.Add(One(host));
                if (tries.Count % 16 == 0) await network.Wait(TimeSpan.FromMilliseconds(50), stop);
                if (stop.IsCancellationRequested) break;
            }
            await Task.WhenAll(tries);

            async Task One(string host)
            {
                try
                {
                    await Guarded(async () =>
                    {
                        await using var open = await GearTalk.Open(network, new(host, port), ConnectLimit, stop);
                        if (open is not null) await talk(host, open);
                    }, stop);
                }
                finally { few.Release(); }
            }
        }
        finally { Interlocked.Decrement(ref sweeps); }
    }

    /// <summary>
    /// Works out which Allen &amp; Heath console it is by what it answers to, asking the ones that could mind the question
    /// least first. Each question only reads.
    /// </summary>
    private async Task AllenHeath(string host, bool isSurface, GearTalk talk, CancellationToken stop)
    {
        (byte Input, string Name, int Channel)? Named(byte input) => AllenHeathScan.Names(talk.Heard).Where(n => n.Input == input).Select(n => ((byte, string, int)?)n).FirstOrDefault();

        await talk.Send(AllenHeathScan.NameProbe, stop);
        bool answered = await talk.Until(h => AllenHeathScan.Names(h).Any(), TimeSpan.FromSeconds(isSurface ? 2.5 : 0.8), stop);
        if (!answered && !isSurface)
        {
            await talk.Send(AllenHeathScan.MuteProbe, stop);
            answered = await talk.Until(h => AllenHeathScan.Names(h).Any() || AllenHeathScan.MuteChannel(h, 0) is not null, TimeSpan.FromSeconds(1.7), stop);
        }
        if (!answered)
        {
            if (!isSurface) await OldQu();
            return;
        }
        if (!AllenHeathScan.Names(talk.Heard).Any())
        {
            int channel = AllenHeathScan.MuteChannel(talk.Heard, 0)!.Value;
            // Only an SQ has 48 inputs.
            await talk.Send(AllenHeathScan.AskMute(channel, AllenHeathScan.Input48Mute), stop);
            bool isSq = await talk.Until(h => AllenHeathScan.MuteChannel(h, AllenHeathScan.Input48Mute) is not null, TimeSpan.FromSeconds(0.6), stop);
            Console(isSq ? "AH_SQ" : "AH_Qu", null, channel);
            return;
        }
        // An Avantis has no input 97, and the answer about that one may still be on its way.
        if (Named(AllenHeathScan.Input97) is null && !isSurface)
            await talk.Until(_ => Named(AllenHeathScan.Input97) is not null, TimeSpan.FromSeconds(0.4), stop);
        if (Named(AllenHeathScan.Input97) is { } far) Console("AH_dLive", AllenHeathScan.DLiveName(far.Name, isSurface ? "dLive Surface" : "dLive MixRack"), far.Channel);
        else if (Named(AllenHeathScan.Input1) is { } first) Console(isSurface ? "AH_dLive" : "AH_Avantis", isSurface ? "dLive Surface" : null, first.Channel);

        async Task OldQu()
        {
            await talk.DisposeAsync();
            await using var again = await GearTalk.Open(network, new(host, AllenHeathScan.Port), ConnectLimit, stop);
            if (again is null) return;
            await again.Send(AllenHeathScan.QuProbe, stop);
            string? name = null;
            await again.Until(h => (name = AllenHeathScan.QuName(h)) is not null, TimeSpan.FromSeconds(5), stop);
            if (name is not null) Console("AH_Qu", name, null);
        }

        void Console(string model, string? name, int? channel)
        {
            var device = new FoundDevice(DeviceProfile.Console, name ?? DeviceProfile.ConsoleModels.First(m => m.Id == model).Name, new(host, isSurface ? AllenHeathScan.SurfacePort : AllenHeathScan.Port)) { Model = model };
            if (channel is { } base_) device.Extra["consoleBaseMidiChannel"] = base_;
            if (model == "AH_dLive") device.Extra["consoleSubmodelIdentifier"] = isSurface ? "dlive_surface" : "dlive_mixrack";
            Add(device, f => f.Endpoint == device.Endpoint, stop: stop);
        }
    }

    private async Task Yamaha(string host, GearTalk talk, CancellationToken stop)
    {
        await talk.Send(YamahaScan.Probe, stop);
        await talk.Until(YamahaScan.HasAnswered, TimeSpan.FromSeconds(1.5), stop);
        if (YamahaScan.Read(talk.Heard, host) is { } device) Add(device, f => f.Endpoint == device.Endpoint, stop: stop);
    }
}

/// <summary>A short conversation over a plain connection: say something, and listen until the answer is there or time is up.</summary>
internal sealed class GearTalk(Stream stream, GearNetwork network) : IAsyncDisposable
{
    private const int Largest = 64 * 1024;
    private readonly List<byte> heard = [];
    private readonly byte[] chunk = new byte[4096];
    private Task<int>? reading;
    private bool isOver;

    public byte[] Heard => [.. heard];

    /// <summary>Null when nothing answers there.</summary>
    public static async Task<GearTalk?> Open(GearNetwork network, Endpoint endpoint, TimeSpan limit, CancellationToken stop)
    {
        using var limited = CancellationTokenSource.CreateLinkedTokenSource(stop);
        try
        {
            var opening = network.OpenTcp(endpoint, limited.Token);
            await Task.WhenAny(opening, network.Wait(limit, limited.Token));
            // Ends whichever is still going. A connection that's given up on closes itself.
            if (!opening.IsCompleted) limited.Cancel();
            return new(await opening, network);
        }
        catch (Exception e) when (e is SocketException or GearException or OperationCanceledException or IOException) { return null; }
    }

    public async Task Send(byte[] data, CancellationToken stop)
    {
        try { await stream.WriteAsync(data, stop); }
        catch (Exception e) when (e is IOException or ObjectDisposedException) { isOver = true; }
    }

    public async Task<bool> Until(Func<byte[], bool> done, TimeSpan limit, CancellationToken stop)
    {
        using var ending = CancellationTokenSource.CreateLinkedTokenSource(stop);
        var late = network.Wait(limit, ending.Token);
        try
        {
            while (!done(Heard))
            {
                if (isOver || heard.Count > Largest) return false;
                reading ??= stream.ReadAsync(chunk, CancellationToken.None).AsTask();
                await Task.WhenAny(reading, late);
                if (!reading.IsCompleted) return false;
                try
                {
                    int count = await reading;
                    isOver = count == 0;
                    heard.AddRange(chunk.AsSpan(0, count));
                }
                catch (Exception e) when (e is IOException or ObjectDisposedException or OperationCanceledException) { isOver = true; }
                reading = null;
            }
            return true;
        }
        finally { ending.Cancel(); }
    }

    public async ValueTask DisposeAsync()
    {
        await stream.DisposeAsync();
        // Closing ends a read that's still waiting, with an error nobody needs.
        _ = reading?.ContinueWith(r => r.Exception, TaskContinuationOptions.OnlyOnFaulted);
        reading = null;
    }
}
