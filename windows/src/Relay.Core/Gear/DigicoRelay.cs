using System.Net;
using System.Net.Sockets;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using Relay.Core.Automation;

namespace Relay.Core.Gear;

/// <summary>
/// Lets everything here that talks with one DiGiCo console use one port. The console sends only to the port that
/// was set on it, and a computer can open a port once.
/// </summary>
public sealed class DigicoLines(GearNetwork network)
{
    private readonly object gate = new();
    private readonly Dictionary<(Endpoint Console, int ReplyPort), Line> lines = [];

    /// <summary>Joins the conversation with a console. It ends when the last one leaves.</summary>
    public async Task<IGearDatagrams> Join(Endpoint console, int replyPort, CancellationToken stop) => await Join(console, replyPort, null, stop);

    internal async Task<View> Join(Endpoint console, int replyPort, DigicoRelay? relay, CancellationToken stop)
    {
        Line line;
        View view;
        lock (gate)
        {
            if (!lines.TryGetValue((console, replyPort), out line!)) lines[(console, replyPort)] = line = new();
            view = new(this, line, relay);
            line.Views.Add(view);
            line.Opening ??= Open();
        }
        try
        {
            await line.Opening.WaitAsync(stop);
            return view;
        }
        catch
        {
            view.Dispose();
            throw;
        }

        async Task<IGearDatagrams> Open()
        {
            // Without this the port could answer while the lock is still held.
            await Task.Yield();
            var socket = await network.OpenUdp(console, replyPort, line.Stopping.Token);
            _ = Listen(line, socket);
            return socket;
        }
    }

    private async Task Listen(Line line, IGearDatagrams socket)
    {
        Exception? ended = null;
        try
        {
            while (true)
            {
                byte[] packet = await socket.Receive(line.Stopping.Token);
                lock (gate)
                {
                    var relay = line.Views.FirstOrDefault(v => v.Relay is not null)?.Relay;
                    byte[]? ours = relay is null ? packet : relay.Ours(packet);
                    foreach (var view in line.Views)
                        if ((view.Relay is null ? ours : packet) is { } part) view.Incoming.Writer.TryWrite(part);
                }
            }
        }
        catch (Exception e) when (e is GearException or OperationCanceledException) { ended = e; }
        lock (gate)
        {
            // Whoever joins from here on needs a new one.
            Forget(line);
            foreach (var view in line.Views) view.Incoming.Writer.TryComplete(ended);
        }
    }

    private void Forget(Line line)
    {
        foreach (var key in lines.Where(l => l.Value == line).Select(l => l.Key).ToList()) lines.Remove(key);
    }

    private void Leave(View view, Line line)
    {
        Task<IGearDatagrams>? opening;
        lock (gate)
        {
            if (!line.Views.Remove(view) || line.Views.Count > 0) return;
            Forget(line);
            opening = line.Opening;
            line.Stopping.Cancel();
        }
        if (opening is { IsCompletedSuccessfully: true }) opening.Result.Dispose();
        else opening?.ContinueWith(o => { if (o.IsCompletedSuccessfully) o.Result.Dispose(); else _ = o.Exception; }, TaskScheduler.Default);
    }

    internal sealed class Line
    {
        public readonly List<View> Views = [];
        public readonly CancellationTokenSource Stopping = new();
        public Task<IGearDatagrams>? Opening;
    }

    internal sealed class View(DigicoLines owner, Line line, DigicoRelay? relay) : IGearDatagrams
    {
        public readonly Channel<byte[]> Incoming = Channel.CreateUnbounded<byte[]>();
        public DigicoRelay? Relay => relay;
        public int LocalPort => line.Opening!.Result.LocalPort;

        public async Task Send(ReadOnlyMemory<byte> data, CancellationToken stop)
        {
            DigicoRelay? sharing;
            lock (owner.gate) sharing = relay is null ? line.Views.FirstOrDefault(v => v.Relay is not null)?.Relay : null;
            if (sharing?.MaySend(data.ToArray()) != false) await (await line.Opening!).Send(data, stop);
        }

        public async Task<byte[]> Receive(CancellationToken stop)
        {
            try { return await Incoming.Reader.ReadAsync(stop); }
            catch (ChannelClosedException e) { throw e.InnerException as GearException ?? new GearException("The connection was lost."); }
        }

        public void Dispose() => owner.Leave(this, line);
    }
}

/// <summary>Sharing one DiGiCo console with a DiGiCo iPad, as it's set for that console on this computer.</summary>
public sealed record IpadShare(bool IsEnabled = false, string Host = "", int ListenPort = 9001, int IpadPort = 8001, bool Announces = true)
{
    public const string Key = "digicoIpadShare";
    internal const int AnnouncementPort = 2029;

    public static IpadShare From(JsonObject? json) => json is null ? new() : new(json.Bool("isEnabled") ?? false, json.Str("ipadHost") ?? "",
        json.Int("relayListenPort") ?? 9001, json.Int("ipadListenPort") ?? 8001, json.Bool("announcesToIPad") ?? true);

    public JsonObject ToJson() => new()
    {
        ["isEnabled"] = IsEnabled, ["ipadHost"] = Host, ["relayListenPort"] = ListenPort, ["ipadListenPort"] = IpadPort, ["announcesToIPad"] = Announces,
    };

    /// <summary>What's wrong with it, or null.</summary>
    public string? Problem(int replyPort)
    {
        string host = Host.Trim();
        if (host.Length == 0) return "Enter the iPad's IP address.";
        if (Address(host) is null) return $"\"{host}\" isn't an IPv4 address.";
        if (ListenPort is < 1 or > 65535 || IpadPort is < 1 or > 65535) return "Ports must be between 1 and 65535.";
        if (ListenPort == replyPort) return $"Port {ListenPort} is already the console's Receive Port. Pick another port for the iPad to send to.";
        return ListenPort == AnnouncementPort ? $"Port {ListenPort} is the console's announcement port. Pick another port for the iPad to send to." : null;
    }

    /// <summary>Four numbers. IPAddress alone would also take "5" or "10.1".</summary>
    internal static IPAddress? Address(string host) =>
        host.Trim().Split('.').Length == 4 && IPAddress.TryParse(host.Trim(), out var ip) && ip.AddressFamily == AddressFamily.InterNetwork ? ip : null;
}

public enum RelayPhase { Stopped, Running, Failed }

/// <summary>How the sharing is going.</summary>
public sealed record RelayStatus(RelayPhase Phase = RelayPhase.Stopped)
{
    public string? Failure { get; init; }
    public int FromConsole { get; init; }
    public DateTimeOffset? ConsoleAt { get; init; }
    public int FromIpad { get; init; }
    public DateTimeOffset? IpadAt { get; init; }
    public int FromOthers { get; init; }
    public string? Other { get; init; }
    public int Announcements { get; init; }
    public string? AnnouncementProblem { get; init; }
    public int Meters { get; init; }
    public int MetersGivenUp { get; init; }
}

/// <summary>
/// Stands between a DiGiCo iPad and its console, since the console talks to one DiGiCo Pad only and that's Relay.
/// Everything the two say passes through unchanged. Relay's own meters are asked for in places of the console's
/// meter table that the iPad doesn't use, and are taken out of what the iPad gets.
/// </summary>
public sealed class DigicoRelay : IDisposable
{
    private static readonly TimeSpan Settle = TimeSpan.FromSeconds(0.15), Retry = TimeSpan.FromSeconds(3);

    private readonly object gate = new();
    private readonly CancellationTokenSource stopping = new();
    private readonly DigicoLines lines;
    private readonly GearNetwork network;
    private readonly IPAddress ipad;
    // What Relay last asked for in each place, and the places the iPad took over since it last cleared the table.
    private readonly Dictionary<int, byte[]> asked = [];
    private readonly HashSet<int> taken = [];
    // Places Relay is done with. The console keeps sending them until the iPad clears the table.
    private readonly HashSet<int> left = [];
    private int clears;
    private RelayStatus status = new();

    public Endpoint Console { get; }
    public int ReplyPort { get; }
    public IpadShare Share { get; }

    /// <param name="share">One without a <see cref="IpadShare.Problem"/>.</param>
    public DigicoRelay(Endpoint console, int replyPort, IpadShare share, DigicoLines lines, GearNetwork network)
    {
        (Console, ReplyPort, Share, this.lines, this.network, ipad) = (console, replyPort, share, lines, network, IpadShare.Address(share.Host)!);
        _ = Task.Run(Run);
    }

    public RelayStatus Status
    {
        get { lock (gate) return status with { Meters = asked.Keys.Count(s => !taken.Contains(s) && !left.Contains(s)) }; }
    }

    private void Note(Func<RelayStatus, RelayStatus> change)
    {
        lock (gate) status = change(status);
    }

    private async Task Run()
    {
        var stop = stopping.Token;
        while (!stop.IsCancellationRequested)
        {
            using var closing = CancellationTokenSource.CreateLinkedTokenSource(stop);
            try
            {
                if (IpadShare.Address(Console.Host) is not { } console) throw new GearException($"The console address \"{Console.Host}\" isn't an IPv4 address.");
                using var pad = Open(new(Share.ListenPort));
                using var line = await lines.Join(Console, ReplyPort, this, stop);
                Note(_ => new(RelayPhase.Running));
                using var announcements = Announcements();
                var to = new IPEndPoint(console, Console.Port);
                var work = new List<Task> { FromConsole(line, pad, closing.Token), FromIpad(pad, to, closing.Token) };
                if (announcements is not null) work.Add(Announce(announcements, console, closing.Token));
                var ended = await Task.WhenAny(work);
                closing.Cancel();
                await ended;
            }
            catch (OperationCanceledException) { }
            catch (GearException e) { Note(_ => new(RelayPhase.Failed) { Failure = e.Message }); }
            closing.Cancel();
            await network.Wait(Retry, stop);
        }
        Note(s => s with { Phase = RelayPhase.Stopped });
    }

    private IOpenPort Open(PortChoice choice)
    {
        try { return network.OpenPort(choice); }
        catch (GearException) { throw new GearException($"Port {choice.Port} is already in use on this PC."); }
    }

    /// <summary>The rest works without these, so a port that's taken only costs the announcements.</summary>
    private IOpenPort? Announcements()
    {
        if (!Share.Announces) return null;
        try { return Open(new(IpadShare.AnnouncementPort, IsShared: true)); }
        catch (GearException e)
        {
            Note(s => s with { AnnouncementProblem = $"The console announcement isn't passed on: {e.Message}" });
            return null;
        }
    }

    // Console to iPad

    private async Task FromConsole(IGearDatagrams line, IOpenPort pad, CancellationToken stop)
    {
        var to = new IPEndPoint(ipad, Share.IpadPort);
        while (true)
        {
            byte[] packet = await line.Receive(stop);
            Note(s => s with { FromConsole = s.FromConsole + 1, ConsoleAt = network.Now() });
            if (Split(packet) is { } parts) packet = parts.Ipad.Count == 0 ? [] : Values(parts.Ipad);
            if (packet.Length > 0) await Try(pad, packet, to, stop);
        }
    }

    /// <summary>What Relay itself should read of a packet from the console: all of it, except the iPad's meters.</summary>
    internal byte[]? Ours(byte[] packet) => Split(packet) is not { } parts ? IsValues(packet) ? null : packet : Values(parts.Relay);

    /// <summary>The meters in a packet, by who asked for them. Null when none are Relay's.</summary>
    private (List<object?> Relay, List<object?> Ipad)? Split(byte[] packet)
    {
        if (!IsValues(packet) || OscMessage.Parse(packet) is not [var message] || message.Arguments.Count % 2 != 0) return null;
        List<object?> relay = [], other = [];
        lock (gate)
            foreach (var pair in message.Arguments.Chunk(2))
            {
                if (pair is not [int slot, int or float]) return null;
                (asked.ContainsKey(slot) && !taken.Contains(slot) ? relay : other).AddRange(pair);
            }
        return relay.Count > 0 ? (relay, other) : null;
    }

    private static bool IsValues(byte[] packet) => packet.AsSpan().StartsWith("/Meters/values\0"u8);
    private static byte[] Values(List<object?> pairs) => new OscMessage("/Meters/values", pairs).ToBytes();

    // iPad to console

    private async Task FromIpad(IOpenPort pad, IPEndPoint console, CancellationToken stop)
    {
        while (true)
        {
            var (packet, from) = await pad.Receive(stop);
            if (!from.Address.Equals(ipad))
            {
                Note(s => s with { FromOthers = s.FromOthers + 1, Other = from.Address.ToString() });
                continue;
            }
            Note(s => s with { FromIpad = s.FromIpad + 1, IpadAt = network.Now() });
            foreach (var message in OscMessage.Parse(packet))
            {
                if (IsClear(message))
                {
                    int clear;
                    lock (gate)
                    {
                        taken.Clear();
                        foreach (int slot in left) asked.Remove(slot);
                        left.Clear();
                        clear = ++clears;
                    }
                    _ = AskAgain(clear);
                }
                else if (Slot(message) is { } slot)
                    lock (gate)
                        if (taken.Add(slot) && asked.ContainsKey(slot)) status = status with { MetersGivenUp = status.MetersGivenUp + 1 };
            }
            await Try(pad, packet, console, stop);
        }

        // The iPad's clear took Relay's meters off the console too. It sends several in a row, so this waits for the last.
        async Task AskAgain(int clear)
        {
            await network.Wait(Settle, stop);
            List<byte[]> again;
            lock (gate)
            {
                if (clear != clears || stop.IsCancellationRequested) return;
                again = [.. asked.Where(a => !taken.Contains(a.Key)).Select(a => a.Value)];
            }
            try { foreach (byte[] request in again) await Try(pad, request, console, stop); }
            catch (OperationCanceledException) { }
        }
    }

    private static bool IsClear(OscMessage message) => message.Address.Equals("/Meters/clear", StringComparison.OrdinalIgnoreCase);
    private static int? Slot(OscMessage message) => message.Address.StartsWith("/Meters/request/", StringComparison.OrdinalIgnoreCase) && message.Arguments is [string, ..]
        && int.TryParse(message.Address.AsSpan("/Meters/request/".Length), out int slot) ? slot : null;

    /// <summary>Whether something Relay wants to send to the console leaves the iPad alone.</summary>
    internal bool MaySend(byte[] packet)
    {
        foreach (var message in OscMessage.Parse(packet))
        {
            // This would take the iPad's meters off its screen. Relay's old ones are kept apart until the iPad clears the table itself.
            if (IsClear(message))
            {
                lock (gate) left.UnionWith(asked.Keys);
                return false;
            }
            if (Slot(message) is not { } slot) continue;
            lock (gate)
            {
                asked[slot] = packet;
                left.Remove(slot);
                if (taken.Contains(slot)) return false;
            }
        }
        return true;
    }

    // The console's announcement

    /// <summary>The iPad looks for a console by what the console announces, so that's passed on with this PC's address in it. Only the iPad gets it.</summary>
    private async Task Announce(IOpenPort port, IPAddress console, CancellationToken stop)
    {
        while (true)
        {
            var (packet, from) = await port.Receive(stop);
            if (!from.Address.Equals(console) || network.OwnAddress(ipad) is not { } own || Readdressed(packet, console, own) is not { } changed) continue;
            await Try(port, changed, new(ipad, IpadShare.AnnouncementPort), stop);
            Note(s => s with { Announcements = s.Announcements + 1 });
        }
    }

    /// <summary>Null when the console's address isn't in it.</summary>
    internal static byte[]? Readdressed(byte[] packet, IPAddress console, IPAddress own)
    {
        byte[] changed = [.. packet], old = console.GetAddressBytes();
        bool found = false;
        for (int at = 0; at + 4 <= changed.Length; at++)
        {
            if (!changed.AsSpan(at, 4).SequenceEqual(old)) continue;
            own.GetAddressBytes().CopyTo(changed, at);
            (found, at) = (true, at + 3);
        }
        return found ? changed : null;
    }

    /// <summary>One that can't be reached for a moment, such as an iPad that's asleep, doesn't end the sharing.</summary>
    private static async Task Try(IOpenPort port, byte[] data, IPEndPoint to, CancellationToken stop)
    {
        try { await port.Send(data, to, stop); }
        catch (GearException) { }
    }

    public void Dispose() => stopping.Cancel();

    /// <summary>What to ask before quitting, or null when nothing is shared.</summary>
    public static (string Title, string Message)? QuitWarning(IReadOnlyList<string> consoles) => consoles.Count == 0 ? null :
    (
        $"Quit Relay while sharing {(consoles.Count switch { 1 => consoles[0], 2 => $"{consoles[0]} and {consoles[1]}", _ => $"{string.Join(", ", consoles.SkipLast(1))}, and {consoles[^1]}" })} with a DiGiCo iPad?",
        $"{(consoles.Count == 1 ? "The DiGiCo iPad" : "Each DiGiCo iPad")} connects to the console through this PC. If Relay quits, the iPad loses the console until it's switched back to a direct connection."
    );
}
