namespace Relay.Core.Gear;

public enum ProPresenterCheck { Waiting, Checking, Answered, Failed }

/// <summary>A ProPresenter a scan found, or something that might be one until it has answered.</summary>
public sealed record FoundProPresenter(string Name, Endpoint Endpoint)
{
    public ProPresenterCheck Check { get; init; }
    public string? Error { get; init; }
}

/// <summary>
/// Looks for ProPresenter on this network. It says it's there over Bonjour, unless that's blocked; then its usual
/// port is tried on the addresses around this computer and around the saved ones.
/// </summary>
public sealed class ProPresenterScan(GearNetwork network, Connections connections) : IDisposable
{
    /// <summary>The port ProPresenter picks by itself when its network setting is turned on.</summary>
    private const int UsualPort = 49864;
    private const int Around = 6, AtOnce = 24;
    private const string Http = "_http._tcp";
    private static readonly string[] Services = ["_proapiv1ws._tcp", "_pro7._tcp", "_pro6._tcp", "_propresenter._tcp", "_pro7proremote._tcp", "_pro6proremote._tcp", Http];
    private static readonly TimeSpan Quiet = TimeSpan.FromSeconds(6), Tick = TimeSpan.FromSeconds(0.25);

    private readonly object gate = new();
    private readonly List<FoundProPresenter> found = [];
    private CancellationTokenSource? stopping;
    private TimeSpan silence;
    private bool isSweeping;

    /// <summary>It can come on any thread.</summary>
    public event Action? Changed;
    public bool IsRunning { get; private set; }

    public IReadOnlyList<FoundProPresenter> Found
    {
        get { lock (gate) return [.. found]; }
    }

    public void Start()
    {
        Stop();
        var saved = connections.ProPresenter.Select(p => p.Endpoint).ToList();
        CancellationTokenSource run;
        lock (gate)
        {
            found.Clear();
            (stopping, IsRunning, silence, isSweeping) = (run = new(), true, TimeSpan.Zero, false);
        }
        Changed?.Invoke();
        _ = Task.Run(() => Run(run, saved));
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

    private async Task Run(CancellationTokenSource run, IReadOnlyList<Endpoint> saved)
    {
        var stop = run.Token;
        using var browser = network.Browse(Services);
        var seen = new HashSet<Endpoint>();
        TimeSpan waited = TimeSpan.Zero;
        bool swept = false;
        while (!stop.IsCancellationRequested)
        {
            foreach (var service in browser.Found)
            {
                var endpoint = new Endpoint(service.Address.Address.ToString(), service.Address.Port);
                if (!seen.Add(endpoint)) continue;
                // Printers and much else offer web pages too, so those only show once they've answered as ProPresenter.
                _ = service.Type == Http ? Try(service.Name, endpoint, stop) : Validate(new(service.Name.Length > 0 ? service.Name : "ProPresenter", endpoint), stop);
            }
            await network.Wait(Tick, stop);
            waited += Tick;
            bool nothing;
            lock (gate)
            {
                silence += Tick;
                if (silence >= Quiet && !isSweeping && !found.Any(f => f.Check is ProPresenterCheck.Waiting or ProPresenterCheck.Checking)) break;
                nothing = found.Count == 0;
            }
            if (nothing && !swept && waited >= TimeSpan.FromSeconds(1))
            {
                swept = true;
                lock (gate) isSweeping = true;
                _ = Sweep(saved, stop);
            }
        }
        lock (gate)
            if (stopping != run) return;
        Stop();
    }

    private async Task Sweep(IReadOnlyList<Endpoint> saved, CancellationToken stop)
    {
        var networks = network.Networks().Where(n => !n.IsLinkLocal).Take(1).Concat(saved.Select(s => Subnet.Around(s.Host)).OfType<Subnet>()).Select(n => n with { Prefix = Math.Max(24, n.Prefix) });
        var ports = saved.Select(s => s.Port).Prepend(UsualPort).Distinct().SelectMany(p => Enumerable.Range(0, Around + 1).SelectMany(d => new[] { p + d, p - d })).Where(p => p is > 0 and < 65536).Distinct().ToList();
        // This computer can run ProPresenter too.
        var hosts = networks.SelectMany(n => n.Hosts.Prepend(n.Own.ToString())).Distinct().ToList();
        using var few = new SemaphoreSlim(AtOnce);
        var tries = new List<Task>();
        try
        {
            foreach (int port in ports)
                foreach (string host in hosts)
                {
                    await few.WaitAsync(stop);
                    tries.Add(One(new(host, port)));
                }
        }
        catch (OperationCanceledException) { }
        await Task.WhenAll(tries);
        lock (gate) isSweeping = false;

        async Task One(Endpoint endpoint)
        {
            try
            {
                // Hardly any address has something there, and finding that out costs less than asking for a page.
                await using var open = await GearTalk.Open(network, endpoint, TimeSpan.FromSeconds(0.5), stop);
                if (open is null) return;
            }
            finally { few.Release(); }
            await Try("ProPresenter", endpoint, stop);
        }
    }

    /// <summary>Adds it only when it answers as ProPresenter does.</summary>
    private async Task Try(string name, Endpoint endpoint, CancellationToken stop)
    {
        if (await Answer(endpoint, stop) is null) Put(new(name.Length > 0 ? name : "ProPresenter", endpoint) { Check = ProPresenterCheck.Answered }, stop);
    }

    private async Task Validate(FoundProPresenter one, CancellationToken stop)
    {
        Put(one with { Check = ProPresenterCheck.Checking }, stop);
        string? error = await Answer(one.Endpoint, stop);
        Put(one with { Check = error is null ? ProPresenterCheck.Answered : ProPresenterCheck.Failed, Error = error }, stop);
    }

    private async Task<string?> Answer(Endpoint endpoint, CancellationToken stop)
    {
        try
        {
            await new ProPresenterClient(endpoint, "", "auto", network).Get("/v1/status/slide", stop);
            return null;
        }
        catch (GearException e) { return e.Message; }
        catch (OperationCanceledException) { return "The request timed out."; }
    }

    private void Put(FoundProPresenter one, CancellationToken stop)
    {
        lock (gate)
        {
            if (stop.IsCancellationRequested) return;
            int at = found.FindIndex(f => f.Endpoint == one.Endpoint);
            if (at < 0)
            {
                found.Add(one);
                silence = TimeSpan.Zero;
            }
            else found[at] = one;
        }
        Changed?.Invoke();
    }
}
