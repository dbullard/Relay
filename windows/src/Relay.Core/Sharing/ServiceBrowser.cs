using System.Net;
using System.Net.Sockets;

namespace Relay.Core;

/// <summary>Something on this network that says it offers a service, such as "_http._tcp".</summary>
public sealed record FoundService(string Type, string Name, IPEndPoint Address, IReadOnlyDictionary<string, string> Texts);

/// <summary>What's found so far. <see cref="Changed"/> can come on any thread.</summary>
public interface IServiceBrowser : IDisposable
{
    IReadOnlyList<FoundService> Found { get; }
    event Action? Changed;
}

/// <summary>
/// Looks for services over Bonjour, by type. It only asks and listens: nothing about this computer is sent.
/// Reading and writing the messages is <see cref="Bonjour"/>'s.
/// </summary>
public sealed class ServiceBrowser : IServiceBrowser
{
    private const int Ptr = 12, Txt = 16, Srv = 33;

    /// <summary>Everything answers every question, so three rounds without a word means it's gone.</summary>
    private static readonly TimeSpan GoneAfter = TimeSpan.FromSeconds(35);

    private readonly object gate = new();
    private readonly string[] services;
    private readonly Dictionary<string, (FoundService Service, DateTime HeardAt)> found = new(StringComparer.OrdinalIgnoreCase);
    // A service's port and its details can come in separate messages.
    private readonly Dictionary<string, IReadOnlyDictionary<string, string>> texts = new(StringComparer.OrdinalIgnoreCase);
    private readonly CancellationTokenSource stopping = new();
    private readonly Socket? socket;

    public event Action? Changed;

    /// <param name="types">Such as "_apple-midi._udp".</param>
    public ServiceBrowser(params string[] types) : this(types, listens: true) { }

    internal ServiceBrowser(string[] types, bool listens)
    {
        services = [.. types.Select(t => t.TrimEnd('.') + ".local")];
        if (!listens) return;
        try { socket = Bonjour.Open(); }
        // Another app keeps the port to itself. There's nothing to find then.
        catch (SocketException) { return; }
        _ = Task.Run(Listen);
        _ = Task.Run(Ask);
    }

    public IReadOnlyList<FoundService> Found
    {
        get { lock (gate) return [.. found.Values.Select(f => f.Service).OrderBy(s => s.Name, StringComparer.CurrentCultureIgnoreCase)]; }
    }

    public void Dispose()
    {
        lock (gate)
        {
            stopping.Cancel();
            socket?.Dispose();
        }
    }

    private async Task Ask()
    {
        try
        {
            for (int round = 0; ; round++)
            {
                Send([.. services.Select(s => (s, Ptr))]);
                await Task.Delay(TimeSpan.FromSeconds(round < 3 ? 1 : 10), stopping.Token);
                Forget(DateTime.UtcNow);
            }
        }
        catch (OperationCanceledException) { }
    }

    private void Send(IReadOnlyList<(string Name, int Type)> questions)
    {
        lock (gate)
            if (socket is not null && !stopping.IsCancellationRequested) Bonjour.SendEverywhere(socket, Bonjour.Questions(questions));
    }

    private async Task Listen()
    {
        byte[] buffer = new byte[9000];
        while (!stopping.IsCancellationRequested)
        {
            try
            {
                var got = await socket!.ReceiveFromAsync(buffer, SocketFlags.None, new IPEndPoint(IPAddress.Any, 0), stopping.Token);
                Send(Take(buffer.AsSpan(0, got.ReceivedBytes), ((IPEndPoint)got.RemoteEndPoint).Address, DateTime.UtcNow));
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException) { return; }
            // Windows reports an earlier message nobody received here; the socket still works.
            catch (SocketException) { }
        }
    }

    internal void Forget(DateTime now)
    {
        int gone = 0;
        lock (gate)
            foreach (string name in found.Where(f => now - f.Value.HeardAt > GoneAfter).Select(f => f.Key).ToList())
                if (found.Remove(name)) gone++;
        if (gone > 0) Changed?.Invoke();
    }

    /// <summary>Reads a message, and returns what still has to be asked about the services in it.</summary>
    internal IReadOnlyList<(string Name, int Type)> Take(ReadOnlySpan<byte> data, IPAddress from, DateTime now)
    {
        if (Bonjour.Packet.Read(data) is not { IsResponse: true } packet) return [];
        var missing = new List<(string, int)>();
        bool changed = false;
        lock (gate)
        {
            foreach (var text in packet.Records.Where(r => r.Type == Txt && ServiceOf(r.Name) is not null))
            {
                if (texts.Count >= 512 && !texts.ContainsKey(text.Name)) continue;
                texts[text.Name] = text.Texts;
                if (found.TryGetValue(text.Name, out var known) && !Same(known.Service.Texts, text.Texts))
                {
                    found[text.Name] = (known.Service with { Texts = text.Texts }, now);
                    changed = true;
                }
            }
            foreach (var record in packet.Records)
            {
                if (record.Type == Ptr && services.Contains(record.Name, StringComparer.OrdinalIgnoreCase) && ServiceOf(record.Target) is not null)
                {
                    if (record.Ttl == 0) changed |= found.Remove(record.Target);
                    else if (found.TryGetValue(record.Target, out var known)) found[record.Target] = (known.Service, now);
                    // An answer can hold only the service's name.
                    else if (!packet.Records.Any(r => r.Type == Srv && Same(r.Name, record.Target))) missing.AddRange([(record.Target, Srv), (record.Target, Txt)]);
                }
                if (record.Type != Srv || ServiceOf(record.Name) is not { } service) continue;
                if (record.Ttl == 0) changed |= found.Remove(record.Name);
                else if (record.Port > 0 && (found.Count < 512 || found.ContainsKey(record.Name)))
                {
                    // The address it speaks from is one this computer can reach; the ones it lists may not be.
                    var next = new FoundService(service[..^".local".Length], record.Name[..^(service.Length + 1)], new(from, record.Port), texts.GetValueOrDefault(record.Name) ?? new Dictionary<string, string>());
                    changed |= !found.TryGetValue(record.Name, out var before) || !before.Service.Address.Equals(next.Address);
                    found[record.Name] = (next, now);
                }
            }
        }
        if (changed) Changed?.Invoke();
        return missing;
    }

    private string? ServiceOf(string name) => services.FirstOrDefault(s => name.Length > s.Length + 1 && name.EndsWith("." + s, StringComparison.OrdinalIgnoreCase));
    private static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
    private static bool Same(IReadOnlyDictionary<string, string> a, IReadOnlyDictionary<string, string> b) => a.Count == b.Count && a.All(p => b.TryGetValue(p.Key, out string? other) && other == p.Value);
}
