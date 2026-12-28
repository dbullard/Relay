using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Relay.Core.Automation;
using Relay.Core.Timecode;

namespace Relay.Core;

/// <summary>A computer this one is linked with, or has blocked.</summary>
public sealed record LinkedComputer(string DeviceId, string DeviceName, string DeviceKind, bool IsBlocked, DateTimeOffset LinkedAt, bool SharesVariables = true);

/// <summary>What sharing remembers between launches.</summary>
public interface ILinkStore
{
    string DeviceId { get; }
    string DeviceName { get; }
    bool IsOn { get; set; }
    int Port { get; set; }
    IReadOnlyDictionary<string, LinkedComputer> Computers { get; }
    void Save(LinkedComputer computer);
    void Forget(string deviceId);
    byte[]? Secret(string deviceId);
    /// <summary>False when the key couldn't be kept: the link would only last until Relay quits.</summary>
    void SetSecret(string deviceId, byte[]? secret);
}

public enum LinkHealth { NotOnNetwork, Checking, Connected, NotTrusted, Older, NotAnswering }

/// <summary>Another computer asking to link with this one.</summary>
public sealed record LinkRequestFrom(string RequestId, string DeviceId, string DeviceName, string DeviceKind, string Reason, string Code);

/// <summary>This computer asking another.</summary>
public sealed record LinkRequestTo(string DeviceId, string DeviceName, string Reason, string? Code);

public enum FetchProblem { None, NotOnNetwork, TurnedOffHere, NotLinked, NotShared, NoAnswer, Unreadable }

/// <summary>A tab that computers edit together, as this one keeps track of it.</summary>
public sealed class SharedGroup(string id, bool isHost, string? hostId, string hostName)
{
    public string Id { get; } = id;
    public bool IsHost { get; } = isHost;
    public string? HostId { get; internal set; } = hostId;
    public string HostName { get; internal set; } = hostName;
    /// <summary>The newest version held, sent to whoever asks.</summary>
    public TabSnapshot? Snapshot { get; internal set; }
    /// <summary>Joined earlier, and not yet known to be the same as the host's: nothing is sent or taken until it is.</summary>
    public bool IsUncompared { get; internal set; }
    public bool IsOrphaned { get; internal set; }
    public bool HostStopped { get; internal set; }
    public bool HostIsVisible { get; internal set; }
    internal bool IsUnverified { get; set; }
    internal int Misses { get; set; }
}

/// <summary>How long things take. Tests make them shorter.</summary>
public sealed record LinkTiming
{
    public TimeSpan Poll { get; init; } = TimeSpan.FromSeconds(1);
    public TimeSpan Health { get; init; } = TimeSpan.FromSeconds(5);
    public TimeSpan PeerLost { get; init; } = TimeSpan.FromSeconds(20);
    public TimeSpan PairingAnswer { get; init; } = TimeSpan.FromSeconds(30);
    public int MissesUntilLost { get; init; } = 8;
    /// <summary>How long after starting the other computers have usually been heard.</summary>
    public TimeSpan Settle { get; init; } = TimeSpan.FromSeconds(4);
    /// <summary>A computer that doesn't answer for this long no longer keeps this one from running the automations.</summary>
    public TimeSpan Silent { get; init; } = TimeSpan.FromSeconds(15);
}

/// <summary>
/// Links this computer with others that have Relay open, Mac or Windows, and carries shared tabs between
/// them. It speaks the language of LANSharedTabsService on the Mac: change both together. Everything here
/// runs on the thread it was started on; only the network itself is elsewhere.
/// </summary>
public sealed class LinkService : IDisposable
{
    private const int MaxPeers = 32, MaxPending = 5;
    private static readonly TimeSpan PendingLimit = TimeSpan.FromSeconds(60), DenyPause = TimeSpan.FromSeconds(10),
        NonceLimit = TimeSpan.FromSeconds(120), PresenceLimit = TimeSpan.FromSeconds(3), SubscriberLimit = TimeSpan.FromSeconds(4);

    private sealed class Contact(Peer peer)
    {
        public Peer Peer = peer;
        public DateTimeOffset LastSeen, HealthAt, AnsweredAt;
        public bool? TakesTriggers;
        public bool SharesVariables = true;
        public DateTimeOffset BatteriesAt;
        public Dictionary<string, HashSet<string>> AutomatedButtons = [];
        public bool IsPolling, HasAnswered;
        public LinkHealth Health = LinkHealth.Checking;
        public IReadOnlyList<TabManifest> Shared = [];
        public IReadOnlyList<OfferedTab> Offered = [];
        public Dictionary<string, HashSet<string>> Subscribers = [];
        public JsonObject? Presence;
        public readonly HashSet<string> Sending = [], SendAgain = [];
    }

    private sealed class Asking(LinkRequestFrom request, string hostKey, byte[] secret, DateTimeOffset at)
    {
        public readonly LinkRequestFrom Request = request;
        public readonly string HostKey = hostKey;
        public readonly byte[] Secret = secret;
        public DateTimeOffset At = at;
        public string Status = "pending";
    }

    private readonly ILinkStore store;
    private readonly INearbyComputers nearby;
    private readonly LinkTiming timing;
    private readonly string appVersion;
    private readonly IPAddress? listenOn;
    private readonly HttpClient http = new(new SocketsHttpHandler
    {
        UseProxy = false, UseCookies = false, AllowAutoRedirect = false, ConnectTimeout = TimeSpan.FromSeconds(4), PooledConnectionLifetime = TimeSpan.Zero,
    }) { Timeout = Timeout.InfiniteTimeSpan, MaxResponseContentBufferSize = 64 * 1024 * 1024 };
    private readonly Dictionary<string, Contact> contacts = [];
    private readonly Dictionary<string, SharedGroup> groups = [];
    private readonly Dictionary<string, Asking> asking = [];
    private readonly Dictionary<string, DateTimeOffset> denied = [], nonces = [];
    private readonly Dictionary<string, Dictionary<string, DateTimeOffset>> subscribers = [];
    private readonly Dictionary<string, (JsonObject Json, DateTimeOffset At)> pushedPresence = [];
    private readonly Dictionary<string, string> unlinkedBy = [];
    private SynchronizationContext? home;
    private CancellationTokenSource? running;
    private LinkServer? server;
    private JsonObject? myPresence;
    private CancellationTokenSource? presenceDelay;

    public LinkService(ILinkStore store, INearbyComputers nearby, string appVersion, LinkTiming? timing = null, IPAddress? listenOn = null)
    {
        (this.store, this.nearby, this.appVersion, this.timing, this.listenOn) = (store, nearby, appVersion, timing ?? new(), listenOn);
        nearby.Found += peer => home?.Post(_ => Found(peer), null);
        nearby.Left += id => home?.Post(_ => Left(id), null);
    }

    /// <summary>Something a list or a badge shows has changed.</summary>
    public event Action? Changed;
    /// <summary>A newer version of a shared tab came in, or a joined tab's connection changed.</summary>
    public event Action<SharedGroup>? GroupChanged;
    public event Action? RequestsChanged;
    /// <summary>Once a second while sharing is on.</summary>
    public event Action? Ticked;
    public event Action<string>? Linked;
    /// <summary>A computer's link ended, from either side.</summary>
    public event Action<string>? Unlinked;

    /// <summary>Set by the dashboard: the tabs this computer lets others copy or view, and their pictures.</summary>
    public Func<IReadOnlyList<OfferedTab>> Offers { get; set; } = () => [];
    public Func<string, JsonObject?> OfferedTabJson { get; set; } = _ => null;
    public Func<string, Task<byte[]?>> OfferedPicture { get; set; } = _ => Task.FromResult<byte[]?>(null);
    /// <summary>The file with this id, when a shared tab uses it.</summary>
    public Func<string, string?> FilePath { get; set; } = _ => null;
    /// <summary>The photo with this file name in this computer's folder of people's photos.</summary>
    public Func<string, string?> PersonPhoto { get; set; } = _ => null;

    /// <summary>Variables from linked computers, and the ones they get.</summary>
    public LinkedVariables Variables { get; } = new();

    /// <summary>Battery levels in console channel names, whose setup linked computers share. Null when there's none to share.</summary>
    public Gear.BatteryNames? Batteries { get; set; }

    public string DeviceId => store.DeviceId;
    public string DeviceName => store.DeviceName;
    public bool IsOn => store.IsOn;
    public int? ListeningPort => server?.Port;
    public string? StartProblem { get; private set; }
    public DateTimeOffset? StartedAt { get; private set; }
    public LinkTiming Timing => timing;

    /// <summary>Set by whoever runs the automations: holds or resumes them for a dashboard. False when they don't run here.</summary>
    public Func<string, bool, bool>? HoldAsked { get; set; }
    /// <summary>Takes a trigger for a dashboard. False when its automations don't run here.</summary>
    public Func<string, HeardTrigger, bool>? TriggerPassed { get; set; }
    /// <summary>Presses a button on a shared tab, by group, module and button. Null when it isn't here, or whether it started anything.</summary>
    public Func<string, string, string, bool?>? ButtonPassed { get; set; }
    /// <summary>The buttons on a shared tab that start an automation here.</summary>
    public Func<string, IReadOnlyList<string>>? AutomatedButtons { get; set; }

    /// <summary>A linked computer sent a notice, with that computer's name.</summary>
    public event Action<LanNotice, string>? NoticeCame;

    // Starting and stopping

    public void Start()
    {
        home = SynchronizationContext.Current ?? throw new InvalidOperationException("Sharing needs a thread of its own to run on.");
        if (!store.IsOn || running is not null) return;
        StartProblem = null;
        (running, StartedAt) = (new(), Now);
        try { server = LinkServer.Start(store.Port, Receive, listenOn); }
        catch (Exception e) when (e is InvalidOperationException or System.Net.Sockets.SocketException)
        {
            StartProblem = "Relay couldn't open a network port, so other computers can't reach this one.";
        }
        try { nearby.Start(Me); }
        catch (System.Net.Sockets.SocketException)
        {
            StartProblem = "Relay couldn't look for other computers. Another program may be blocking the network.";
        }
        _ = Poll(running.Token);
        Changed?.Invoke();
    }

    private void Stop()
    {
        if (running is null) return;
        running.Cancel();
        (running, StartedAt) = (null, null);
        nearby.Stop();
        server?.Dispose();
        server = null;
        contacts.Clear();
        Variables.Keep(false, _ => false);
        Variables.Keep(true, _ => false);
        foreach (var group in groups.Values.Where(g => !g.IsHost)) (group.IsOrphaned, group.IsUncompared, group.HostIsVisible) = (true, true, false);
        asking.Clear();
        Outgoing = null;
        subscribers.Clear();
        pushedPresence.Clear();
    }

    public void SetOn(bool on)
    {
        if (on == store.IsOn) return;
        store.IsOn = on;
        Restart();
    }

    public void SetPort(int port)
    {
        if (port == store.Port) return;
        store.Port = port;
        Restart();
    }

    private void Restart()
    {
        Stop();
        Start();
        RequestsChanged?.Invoke();
        Changed?.Invoke();
    }

    public void Dispose()
    {
        Stop();
        nearby.Dispose();
        http.Dispose();
    }

    private static DateTimeOffset Now => DateTimeOffset.UtcNow;

    // Who is there

    private void Found(Peer peer)
    {
        if (running is null || peer.DeviceId == DeviceId) return;
        peer = peer with { DeviceName = CleanName(peer.DeviceName) };
        if (!contacts.TryGetValue(peer.DeviceId, out var contact))
        {
            if (contacts.Count >= MaxPeers) return;
            contacts[peer.DeviceId] = contact = new(peer) { AnsweredAt = Now };
        }
        else if (contact.Peer == peer)
        {
            contact.LastSeen = Now;
            return;
        }
        (contact.Peer, contact.LastSeen) = (peer, Now);
        if (store.Computers.TryGetValue(peer.DeviceId, out var known) && known.DeviceName != peer.DeviceName && !known.IsBlocked)
            store.Save(known with { DeviceName = peer.DeviceName });
        Changed?.Invoke();
    }

    private void Left(string id)
    {
        if (contacts.Remove(id)) Changed?.Invoke();
    }

    public IReadOnlyList<Peer> Nearby => contacts.Values.Select(c => c.Peer).OrderBy(p => p.DeviceName, StringComparer.CurrentCultureIgnoreCase).ToList();
    public IReadOnlyList<LinkedComputer> Computers =>
        store.Computers.Values.Where(c => !c.IsBlocked).OrderBy(c => c.DeviceName, StringComparer.CurrentCultureIgnoreCase).ToList();
    public IReadOnlyList<LinkedComputer> Blocked => store.Computers.Values.Where(c => c.IsBlocked).OrderBy(c => c.DeviceName, StringComparer.CurrentCultureIgnoreCase).ToList();
    public bool IsLinked(string id) => store.Computers.TryGetValue(id, out var c) && !c.IsBlocked && store.Secret(id) is not null;
    public string? UnlinkedByName(string id) => unlinkedBy.GetValueOrDefault(id);

    public LinkHealth Health(string id) => !contacts.TryGetValue(id, out var c) ? LinkHealth.NotOnNetwork : store.Computers.ContainsKey(id) && !IsLinked(id) ? LinkHealth.NotTrusted : c.Health;

    /// <summary>Tabs another computer lets this one edit with it.</summary>
    public IReadOnlyList<TabManifest> SharedBy(string id) => contacts.TryGetValue(id, out var c) ? c.Shared : [];
    /// <summary>Its other tabs, to view or copy.</summary>
    public IReadOnlyList<OfferedTab> OfferedBy(string id) => contacts.TryGetValue(id, out var c) ? c.Offered : [];

    /// <summary>The computers that have a shared tab open now, this one left out.</summary>
    public IReadOnlyList<string> OpenOn(string groupId)
    {
        if (!groups.TryGetValue(groupId, out var group)) return [];
        IEnumerable<string> ids = group.IsHost
            ? (subscribers.GetValueOrDefault(groupId) ?? []).Where(s => Now - s.Value < SubscriberLimit).Select(s => s.Key)
            : group.HostId is { } host && contacts.TryGetValue(host, out var c) ? c.Subscribers.GetValueOrDefault(groupId) ?? [] : [];
        return ids.Where(id => id != DeviceId).ToList();
    }

    public string NameOf(string id) =>
        contacts.TryGetValue(id, out var c) ? c.Peer.DeviceName : store.Computers.TryGetValue(id, out var l) ? l.DeviceName : "";

    // Asking and answering

    private async Task Poll(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            foreach (var contact in contacts.Values.Where(c => Now - c.LastSeen > timing.PeerLost).ToList()) Left(contact.Peer.DeviceId);
            foreach (var contact in contacts.Values.ToList()) _ = Ask(contact, token);
            CheckHosts();
            Variables.Keep(false, contacts.ContainsKey);
            Batteries?.KeepComputers(id => contacts.ContainsKey(id) && IsLinked(id));
            Variables.Keep(true, id => groups.TryGetValue(id, out var g) && g.HostIsVisible);
            Ticked?.Invoke();
            if (asking.Values.Any(a => a.Status == "pending" && Now - a.At > PendingLimit)) PruneRequests();
            try { await Task.Delay(timing.Poll, token); }
            catch (OperationCanceledException) { return; }
        }
    }

    private async Task Ask(Contact contact, CancellationToken token)
    {
        if (contact.IsPolling) return;
        contact.IsPolling = true;
        try
        {
            string id = contact.Peer.DeviceId;
            bool linked = IsLinked(id), changed = false;
            if (linked && Now - contact.HealthAt > timing.Health)
            {
                contact.HealthAt = Now;
                var answer = await Send(contact.Peer, "GET", "/peer/v1", token: token);
                var health = answer.Status switch
                {
                    200 => Parse(answer.Body)?.Bool("trustsYou") == true ? LinkHealth.Connected : LinkHealth.NotTrusted,
                    401 or 403 => LinkHealth.NotTrusted,
                    404 => LinkHealth.Older,
                    _ => LinkHealth.NotAnswering,
                };
                if (health == LinkHealth.Connected)
                {
                    bool takes = Texts(Parse(answer.Body)?["features"]).Contains("triggerFireHandoff");
                    changed |= takes != contact.TakesTriggers;
                    contact.TakesTriggers = takes;
                    bool shares = Parse(answer.Body)?.Bool("sharesVariablesWithYou") == true;
                    changed |= shares != contact.SharesVariables;
                    contact.SharesVariables = shares;
                }
                changed |= health != contact.Health;
                contact.Health = health;
            }
            string joined = string.Join(',', groups.Values.Where(g => !g.IsHost && !g.IsOrphaned).Select(g => Uri.EscapeDataString(g.Id)));
            var tabs = await Send(contact.Peer, "GET", joined == "" ? "/syncedTabs" : $"/syncedTabs?joined={joined}", token: token);
            if (token.IsCancellationRequested) return;
            contact.HasAnswered = tabs.Status == 200;
            if (tabs.Status == 200)
            {
                contact.LastSeen = contact.AnsweredAt = Now;
                var node = ParseNode(tabs.Body);
                var list = (node as JsonArray ?? (node as JsonObject)?.Arr("manifests") ?? []).Select(TabManifest.From).OfType<TabManifest>()
                    .Where(m => m.DeviceId == id).ToList();
                changed |= !list.Select(m => (m.GroupId, m.TabName, m.DeviceName)).SequenceEqual(contact.Shared.Select(m => (m.GroupId, m.TabName, m.DeviceName)));
                contact.Shared = list;
                var open = ((node as JsonObject)?.Obj("liveSubscribersByGroupID") ?? []).ToDictionary(p => p.Key, p => Texts(p.Value).ToHashSet());
                changed |= open.Count != contact.Subscribers.Count || open.Any(o => !contact.Subscribers.TryGetValue(o.Key, out var was) || !was.SetEquals(o.Value));
                contact.Subscribers = open;
                contact.AutomatedButtons = ((node as JsonObject)?.Obj("automatedButtonIDsByGroupID") ?? []).ToDictionary(p => p.Key, p => Texts(p.Value).ToHashSet(StringComparer.OrdinalIgnoreCase));
                if (linked) await CatchUp(contact, token);
            }
            if (linked)
            {
                var offered = await Send(contact.Peer, "GET", "/sharedTabs", token: token);
                if (offered.Status == 200)
                {
                    var list = (ParseNode(offered.Body) as JsonArray ?? []).Select(OfferedTab.From).OfType<OfferedTab>().Where(o => o.DeviceId == id).ToList();
                    changed |= !list.Select(o => (o.ShareId, o.TabName)).SequenceEqual(contact.Offered.Select(o => (o.ShareId, o.TabName)));
                    contact.Offered = list;
                }
                if (groups.Count > 0)
                {
                    var presence = await Send(contact.Peer, "GET", "/syncedPresence", token: token);
                    var now = presence.Status == 200 ? Parse(presence.Body) : presence.Status == 204 ? null : contact.Presence;
                    changed |= !JsonNode.DeepEquals(now, contact.Presence);
                    contact.Presence = now;
                }
            }
            if (linked) await AskVariables(contact, token);
            if (linked) await AskBatteries(contact, token);
            if (changed) Changed?.Invoke();
        }
        finally { contact.IsPolling = false; }
    }

    private async Task AskVariables(Contact contact, CancellationToken token)
    {
        string id = contact.Peer.DeviceId;
        if (SharesVariables(id))
        {
            var (status, body) = await Send(contact.Peer, "GET", "/linkedVariables/v1", token: token);
            // It can have been unlinked or turned off meanwhile.
            if (!token.IsCancellationRequested && IsLinked(id) && SharesVariables(id)) Variables.Receive(false, id, contact.Peer.DeviceName, null, status, body);
        }
        else Variables.Clear(false, id);
        foreach (var group in groups.Values.Where(g => !g.IsHost && g.HostId == id && g.HostIsVisible).ToList())
        {
            var (status, body) = await Send(contact.Peer, "GET", $"/syncedVariables/v1?groupID={Uri.EscapeDataString(group.Id)}", token: token);
            if (!token.IsCancellationRequested && groups.ContainsKey(group.Id)) Variables.Receive(true, group.Id, contact.Peer.DeviceName, group.Snapshot?.TabName, status, body);
        }
    }

    private async Task AskBatteries(Contact contact, CancellationToken token)
    {
        if (Batteries is not { } batteries || Now - contact.BatteriesAt <= timing.Health) return;
        contact.BatteriesAt = Now;
        var (status, body) = await Send(contact.Peer, "GET", "/batteryNames/v1", token: token);
        string id = contact.Peer.DeviceId;
        if (token.IsCancellationRequested || !IsLinked(id)) return;
        switch (status)
        {
            case 200 when body.Length <= 1_000_000 && ParseNode(body) is JsonArray { Count: <= Relay.Core.Gear.BatteryNameShare.Most } list:
                batteries.NoteComputer(id, contact.Peer.DeviceName, null);
                batteries.Receive(list.Select(Relay.Core.Gear.BatteryNameShare.From).OfType<Relay.Core.Gear.BatteryNameShare>());
                break;
            case 404: batteries.NoteComputer(id, contact.Peer.DeviceName, "runs an older Relay; update it there"); break;
            case 401 or 403: batteries.NoteComputer(id, contact.Peer.DeviceName, "has Relay sharing off, or isn’t linked with this computer"); break;
        }
    }

    /// <summary>Whether this computer gives a linked one its variables, and takes that one's.</summary>
    public bool SharesVariables(string id) => store.Computers.TryGetValue(id, out var c) && c.SharesVariables;
    /// <summary>Whether that computer gives this one its variables, as far as it has said.</summary>
    public bool SharesVariablesHere(string id) => contacts.TryGetValue(id, out var c) && c.SharesVariables;

    public void SetSharesVariables(string id, bool on)
    {
        if (!store.Computers.TryGetValue(id, out var computer) || computer.SharesVariables == on) return;
        store.Save(computer with { SharesVariables = on });
        if (!on) Variables.Clear(false, id);
        Changed?.Invoke();
    }

    /// <summary>Takes versions whose push never arrived, and sends mine again when the host missed it.</summary>
    private async Task CatchUp(Contact contact, CancellationToken token)
    {
        foreach (var manifest in contact.Shared)
        {
            if (!groups.TryGetValue(manifest.GroupId, out var group) || group.IsUncompared || group.IsHost || group.Snapshot is not { } mine) continue;
            if (manifest.Version > mine.Version)
            {
                var (snapshot, _) = await FetchFrom(contact.Peer, manifest.GroupId, token);
                if (snapshot is not null && !group.IsUncompared) Take(group, snapshot);
            }
            else if (manifest.Version < mine.Version) Push(contact, group);
        }
    }

    /// <summary>Notices when the computer that shares a joined tab is gone, and when it's back.</summary>
    private void CheckHosts()
    {
        foreach (var group in groups.Values.Where(g => !g.IsHost).ToList())
        {
            var host = contacts.Values.FirstOrDefault(c => c.HasAnswered && c.Shared.Any(m => m.GroupId == group.Id) && (group.HostId is null || c.Peer.DeviceId == group.HostId));
            var before = (group.IsOrphaned, group.HostIsVisible, group.IsUncompared, group.HostStopped);
            if (host is not null)
            {
                (group.Misses, group.IsOrphaned, group.HostIsVisible, group.IsUnverified, group.HostStopped) = (0, false, true, false, false);
                group.HostId ??= host.Peer.DeviceId;
            }
            else
            {
                group.HostIsVisible = false;
                if (++group.Misses >= (group.IsUnverified ? Math.Min(2, timing.MissesUntilLost) : timing.MissesUntilLost)) (group.IsOrphaned, group.IsUncompared) = (true, true);
            }
            if (before != (group.IsOrphaned, group.HostIsVisible, group.IsUncompared, group.HostStopped))
            {
                GroupChanged?.Invoke(group);
                Changed?.Invoke();
            }
        }
    }

    private Task<LinkResponse> Receive(LinkRequest request)
    {
        var done = new TaskCompletionSource<LinkResponse>(TaskCreationOptions.RunContinuationsAsynchronously);
        home!.Post(async _ =>
        {
            try { done.SetResult(running is null ? LinkResponse.NotFound : await Answer(request)); }
            catch (Exception e) { done.SetException(new IOException("The request failed.", e)); }
        }, null);
        return done.Task;
    }

    private async Task<LinkResponse> Answer(LinkRequest r)
    {
        string? sender = Sender(r);
        switch (r.Method, r.Path)
        {
            case ("POST", "/pair/request"): return AnswerPairing(r, sender);
            case ("GET", "/pair/status"): return PairingStatus(r.Query("requestId"));
            case ("GET", "/peer/v1"):
                return LinkResponse.Json(new JsonObject
                {
                    ["version"] = appVersion, ["features"] = new JsonArray("syncedTabs", "unlink", "wordTriggerHandoff", "triggerFireHandoff", "buttonPress", "timecode", "variables", "batteryNames"), ["trustsYou"] = sender is not null,
                    ["sharesVariablesWithYou"] = sender is not null && SharesVariables(sender),
                });
            case ("GET", "/syncedTabs"): return SharedList(r, sender);
            case ("GET", "/sharedTabs"): return LinkResponse.Json(new JsonArray(Offers().Select(o => (JsonNode)o.ToJson()).ToArray()));
        }
        if (r.Method is not ("GET" or "POST")) return LinkResponse.Json("""{"error":"method_not_allowed"}""", 405);
        string[] path = r.Path.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(Uri.UnescapeDataString).ToArray();
        bool known = (r.Method, path) is ("POST", ["notify"] or ["pair", "unlink"] or ["timecode", "subscribe"] or ["syncedTab", "push"] or ["syncedTab", "stop"]
                or ["automation", "hold" or "triggerFire" or "wordTrigger" or "buttonPress", "v1"]) or (_, ["syncedPresence"])
            or ("GET", ["syncedTab" or "sharedTab" or "sharedTabBundle" or "sharedTabRender" or "localFile" or "localPersonPhoto", _] or ["linkedVariables" or "syncedVariables" or "batteryNames", "v1"]);
        if (!known) return LinkResponse.NotFound;
        if (sender is null) return LinkResponse.Unauthorized;
        if (path is ["timecode", "subscribe"])
            return TimecodeAsked?.Invoke(sender, store.Secret(sender)!) is { } session ? LinkResponse.Json(session.ToJson()) : LinkResponse.NotFound;
        var body = r.Method == "POST" ? Parse(r.Body) : null;
        if (r.Method == "POST" && body is null) return LinkResponse.BadRequest;
        switch (path)
        {
            case ["pair", "unlink"]:
                unlinkedBy[sender] = CleanName(body!.Str("deviceName") ?? NameOf(sender));
                Drop(sender);
                return LinkResponse.Json("""{"ok":true}""");
            case ["notify"]:
                if (body!.Str("title") is not { } title || body!.Str("message") is not { } message) return LinkResponse.BadRequest;
                NoticeCame?.Invoke(new(CleanText(title, 120), CleanText(message, 500), LanNotice.Clamped(body!.Num("durationSeconds"))), NameOf(sender));
                return LinkResponse.Json("""{"ok":true}""", 202);
            case ["automation", "buttonPress", _]:
                if (body!.Str("groupID") is not { } pressedIn || body!.Str("moduleID") is not { } module || body!.Str("buttonID") is not { } button) return LinkResponse.BadRequest;
                return ButtonPassed?.Invoke(pressedIn, module, button) is { } ran ? LinkResponse.Json(new JsonObject { ["ran"] = ran }.ToJsonString(), ran ? 202 : 200) : Conflict;
            case ["automation", var what, _]:
                if (body!.Str("dashboardID") is not { } dashboard) return LinkResponse.BadRequest;
                bool? taken = what switch
                {
                    "hold" => body!.Bool("isHeld") is { } hold ? HoldAsked?.Invoke(dashboard, hold) ?? false : null,
                    "wordTrigger" => HeardTrigger.FromWord(body!) is { } word ? TriggerPassed?.Invoke(dashboard, word) ?? false : null,
                    _ => HeardTrigger.From(body!) is { } fire ? TriggerPassed?.Invoke(dashboard, fire) ?? false : null,
                };
                return taken is null ? LinkResponse.BadRequest : taken == true ? LinkResponse.Json("""{"ok":true}""", 202) : Conflict;
            case ["syncedTab", "push"]:
                if (TabSnapshot.From(body) is not { } pushed) return LinkResponse.BadRequest;
                bool applied = groups.TryGetValue(pushed.GroupId, out var to) && !(to.IsUncompared && (to.HostId is null || to.HostId == sender)) && Take(to, pushed);
                return LinkResponse.Json(new JsonObject { ["ok"] = true, ["applied"] = applied });
            case ["syncedTab", "stop"]:
                if (body!.Str("groupID") is { } id && groups.TryGetValue(id, out var stopped) && !stopped.IsHost && (stopped.HostId is null || stopped.HostId == sender))
                {
                    (stopped.IsOrphaned, stopped.IsUncompared, stopped.HostStopped, stopped.HostIsVisible) = (true, true, true, false);
                    if (contacts.TryGetValue(sender, out var host)) host.Shared = host.Shared.Where(m => m.GroupId != id).ToList();
                    GroupChanged?.Invoke(stopped);
                    Changed?.Invoke();
                }
                return LinkResponse.Json("""{"ok":true}""");
            case ["syncedPresence"] when r.Method == "POST":
                pushedPresence[sender] = (body!, Now);
                Changed?.Invoke();
                return LinkResponse.Json("""{"ok":true}""");
            case ["syncedPresence"]:
                return myPresence is null ? LinkResponse.NoContent : LinkResponse.Json(myPresence);
            case ["syncedTab", var group]:
                return groups.TryGetValue(group, out var held) && held.Snapshot is { } snapshot ? LinkResponse.Json(snapshot.ToJson()) : LinkResponse.NotFound;
            case ["localFile", var file]:
                if (FilePath(file) is not { } filePath) return LinkResponse.NotFound;
                try { return new(200, await File.ReadAllBytesAsync(filePath), "application/octet-stream"); }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return LinkResponse.NotFound; }
            case ["linkedVariables", _]:
                return SharesVariables(sender) ? LinkResponse.Json(Variables.ForComputers()) : LinkResponse.Json("""{"error":"forbidden"}""", 403);
            case ["batteryNames", _]:
                return LinkResponse.Json(new JsonArray([.. (Batteries?.Shared() ?? []).Select(s => s.ToJson())]));
            case ["syncedVariables", _]:
                if (r.Query("groupID") is not { } used || !groups.TryGetValue(used, out var hosted) || hosted is not { IsHost: true, Snapshot: { } now }) return LinkResponse.NotFound;
                // Asking for them shows that the tab is still open there.
                HasOpen(used, sender);
                return LinkResponse.Json(Variables.ForTab(now.TabJson));
            case ["localPersonPhoto", var name]:
                if (PersonPhoto(name) is not { } photo) return LinkResponse.NotFound;
                try
                {
                    byte[] data = await File.ReadAllBytesAsync(photo);
                    return r.Header("If-None-Match") == SharedFiles.IdOf(data) ? new(304, []) : new(200, data, "image/jpeg");
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return LinkResponse.NotFound; }
            case ["sharedTabRender", var tab]:
                return await OfferedPicture(tab) is { } picture ? new(200, picture, "image/png") : LinkResponse.NotFound;
            case [var kind, var tab] when OfferedTabJson(tab) is { } json:
                byte[] exported = SharedTab.Bytes(json);
                var payload = new JsonObject
                {
                    ["shareId"] = json.Str("id"), ["tabName"] = json.Str("name") ?? "", ["exportedTabJSON"] = Convert.ToBase64String(exported),
                    ["schemaVersion"] = 1, ["hash"] = Convert.ToHexStringLower(SHA256.HashData(exported)),
                };
                return LinkResponse.Json(kind == "sharedTab" ? payload : new JsonObject { ["payload"] = payload });
            default:
                return LinkResponse.NotFound;
        }
    }

    private static LinkResponse Conflict => LinkResponse.Json("""{"error":"conflict"}""", 409);

    private LinkResponse SharedList(LinkRequest r, string? sender)
    {
        if (sender is not null)
            foreach (string id in (r.Query("joined") ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries))
            {
                if (!groups.TryGetValue(id, out var group) || !group.IsHost) continue;
                HasOpen(id, sender);
            }
        var hosted = groups.Values.Where(g => g is { IsHost: true, Snapshot: not null }).ToList();
        var list = new JsonObject
        {
            ["manifests"] = new JsonArray(hosted.Select(g => Manifest(g.Snapshot!)).OfType<JsonNode>().ToArray()),
            // A computer that isn't linked sees which tabs there are, not who has them open.
            ["liveSubscribersByGroupID"] = new JsonObject(hosted.Select(g => KeyValuePair.Create(g.Id,
                (JsonNode?)new JsonArray(sender is null ? [] : OpenOn(g.Id).Select(id => (JsonNode)id).ToArray())))),
        };
        if (sender is not null && AutomatedButtons is { } buttons)
            list["automatedButtonIDsByGroupID"] = new JsonObject(hosted.Select(g => KeyValuePair.Create(g.Id, (JsonNode?)new JsonArray(buttons(g.Id).Select(id => (JsonNode)id).ToArray()))));
        return LinkResponse.Json(list);
    }

    private void HasOpen(string groupId, string deviceId)
    {
        if (!subscribers.TryGetValue(groupId, out var open)) subscribers[groupId] = open = [];
        bool isNew = !open.TryGetValue(deviceId, out var last) || Now - last > SubscriberLimit;
        open[deviceId] = Now;
        if (isNew) Changed?.Invoke();
    }

    private readonly Dictionary<string, (TabSnapshot, JsonObject)> manifests = [];

    /// <summary>Asked for every second by every computer, so it's only worked out again when the tab changed.</summary>
    private JsonNode? Manifest(TabSnapshot snapshot)
    {
        if (!manifests.TryGetValue(snapshot.GroupId, out var made) || made.Item1 != snapshot)
        {
            if (snapshot.Tab() is not { } tab) return null;
            manifests[snapshot.GroupId] = made = (snapshot, (SharedTab.Manifest(new TabModel(tab), DeviceId, DeviceName) with { GroupId = snapshot.GroupId, Version = snapshot.Version }).ToJson());
        }
        return made.Item2.DeepClone();
    }

    /// <summary>The linked computer a request really comes from, or null.</summary>
    private string? Sender(LinkRequest r)
    {
        if (r.Header("X-Relay-Device-Id") is not { } id || !IsLinked(id) || store.Secret(id) is not { } secret) return null;
        if (r.Header("X-Relay-Nonce") is not { Length: > 0 and <= 64 } nonce || r.Header("X-Relay-Signature") is not { } signature
            || !long.TryParse(r.Header("X-Relay-Timestamp"), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out long at)
            || !LinkSignature.Verify(secret, signature, r.Method, r.Target, at, nonce, r.Body, Now)) return null;
        foreach (string old in nonces.Where(n => Now - n.Value > NonceLimit).Select(n => n.Key).ToList()) nonces.Remove(old);
        return nonces.TryAdd($"{id}|{nonce}", Now) ? id : null;
    }

    private async Task<(int Status, byte[] Body)> Send(Peer peer, string method, string target, byte[]? body = null, bool sign = true, byte[]? secret = null, TimeSpan? limit = null, CancellationToken token = default, string? have = null)
    {
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(token);
        stop.CancelAfter(limit ?? TimeSpan.FromSeconds(method == "GET" && !target.StartsWith("/local", StringComparison.Ordinal) ? 5 : 20));
        using var request = new HttpRequestMessage(new(method), new Uri($"http://{peer.Address}{target}")) { Version = HttpVersion.Version11 };
        body ??= [];
        if (method == "POST")
        {
            request.Content = new ByteArrayContent(body);
            request.Content.Headers.ContentType = new("application/json");
        }
        request.Headers.ConnectionClose = true;
        request.Headers.Add("X-Relay-Device-Id", DeviceId);
        if (have is not null) request.Headers.TryAddWithoutValidation("If-None-Match", have);
        if (sign && (secret ?? store.Secret(peer.DeviceId)) is { } key)
        {
            long at = Now.ToUnixTimeSeconds();
            string nonce = Json.NewId();
            request.Headers.Add("X-Relay-Timestamp", at.ToString(CultureInfo.InvariantCulture));
            request.Headers.Add("X-Relay-Nonce", nonce);
            request.Headers.Add("X-Relay-Signature", LinkSignature.Sign(key, method, request.RequestUri!.PathAndQuery, at, nonce, body));
        }
        try
        {
            using var response = await http.SendAsync(request, stop.Token);
            return ((int)response.StatusCode, await response.Content.ReadAsByteArrayAsync(stop.Token));
        }
        catch (Exception e) when (e is HttpRequestException or OperationCanceledException or IOException or ObjectDisposedException) { return (0, []); }
    }

    // Linking

    public IReadOnlyList<LinkRequestFrom> Requests => asking.Values.Where(a => a.Status == "pending").OrderBy(a => a.At).Select(a => a.Request).ToList();
    public LinkRequestTo? Outgoing { get; private set; }
    private CancellationTokenSource? outgoingCancel;

    private LinkResponse AnswerPairing(LinkRequest r, string? sender)
    {
        if (Parse(r.Body) is not { } body || body.Str("requestId") is not { Length: > 0 and <= 64 } requestId || body.Str("deviceId") is not { Length: > 0 and <= 64 } device
            || device == DeviceId || r.Header("X-Relay-Device-Id") is { } header && header != device) return LinkResponse.BadRequest;
        string reason = Clean(body.Str("reason") ?? "", 80);
        if (store.Computers.TryGetValue(device, out var known) && known.IsBlocked) return Status("denied");
        if (sender == device && reason != "connect") return Status("approved");
        if (denied.TryGetValue(device, out var at) && Now - at < DenyPause) return Status("denied");
        PruneRequests();
        // The same request again, because the answer got lost: the same code has to stay on screen.
        if (asking.TryGetValue(requestId, out var same))
            return same.Request.DeviceId == device && same.Status == "pending" ? Pending(same.HostKey) : Status("denied");
        if (asking.Values.Count(a => a.Status == "pending" && a.Request.DeviceId != device) >= MaxPending) return Status("denied");
        var key = new LinkKey();
        if (body.Str("publicKey") is not { } theirs || key.Secret(theirs, requestId) is not { } secret) return Status("denied");
        foreach (var old in asking.Where(a => a.Value.Request.DeviceId == device).ToList()) asking.Remove(old.Key);
        asking[requestId] = new(new(requestId, device, CleanName(body.Str("deviceName") ?? ""), body.Str("deviceKind") ?? "unknown", reason,
            LinkSignature.Code(theirs, key.PublicKey, secret)), key.PublicKey, secret, Now);
        RequestsChanged?.Invoke();
        return Pending(key.PublicKey);

        static LinkResponse Status(string status) => LinkResponse.Json(new JsonObject { ["status"] = status }, 202);
        static LinkResponse Pending(string hostKey) => LinkResponse.Json(new JsonObject { ["status"] = "pending", ["hostPublicKey"] = hostKey }, 202);
    }

    private LinkResponse PairingStatus(string? requestId)
    {
        var json = new JsonObject { ["status"] = "pending" };
        if (requestId is not null && asking.TryGetValue(requestId, out var found))
        {
            json["status"] = found.Status;
            if (found.Status != "denied") json["hostPublicKey"] = found.HostKey;
        }
        return LinkResponse.Json(json);
    }

    private void PruneRequests()
    {
        var old = asking.Where(a => Now - a.Value.At > PendingLimit).ToList();
        foreach (var (id, _) in old) asking.Remove(id);
        if (old.Any(a => a.Value.Status == "pending")) RequestsChanged?.Invoke();
    }

    public void Approve(string requestId)
    {
        if (!asking.TryGetValue(requestId, out var found) || found.Status != "pending") return;
        (found.Status, found.At) = ("approved", Now);
        Trust(found.Request.DeviceId, found.Request.DeviceName, found.Request.DeviceKind, found.Secret);
        RequestsChanged?.Invoke();
        Linked?.Invoke(found.Request.DeviceName);
    }

    public void Deny(string requestId)
    {
        if (!asking.TryGetValue(requestId, out var found) || found.Status != "pending") return;
        (found.Status, found.At) = ("denied", Now);
        denied[found.Request.DeviceId] = Now;
        // Refusing a plain request to link blocks the computer, so it can't keep asking.
        if (found.Request.Reason == "connect")
            store.Save(new(found.Request.DeviceId, found.Request.DeviceName, found.Request.DeviceKind, true, Now));
        RequestsChanged?.Invoke();
        Changed?.Invoke();
    }

    private void Trust(string id, string name, string kind, byte[] secret)
    {
        store.SetSecret(id, secret);
        store.Save(new(id, name, kind, false, Now, !store.Computers.TryGetValue(id, out var before) || before.SharesVariables));
        unlinkedBy.Remove(id);
        if (contacts.TryGetValue(id, out var contact)) (contact.HealthAt, contact.Health) = (default, LinkHealth.Checking);
        Changed?.Invoke();
    }

    /// <summary>Asks another computer to link. Null when it did, or why it didn't; "" when the person cancelled.</summary>
    public async Task<string?> Link(string deviceId, string reason)
    {
        if (!contacts.TryGetValue(deviceId, out var contact)) return LinkWording.Unreachable(NameOf(deviceId));
        CancelLink();
        var cancel = outgoingCancel = CancellationTokenSource.CreateLinkedTokenSource(running!.Token);
        var peer = contact.Peer;
        string name = peer.DeviceName;
        Outgoing = new(deviceId, name, reason, null);
        RequestsChanged?.Invoke();
        try
        {
            var key = new LinkKey();
            string requestId = Json.NewId();
            var answer = await Send(peer, "POST", "/pair/request", SharedTab.Bytes(new JsonObject
            {
                ["requestId"] = requestId, ["deviceId"] = DeviceId, ["deviceName"] = DeviceName, ["deviceKind"] = "windowsPC", ["reason"] = reason, ["publicKey"] = key.PublicKey,
            }), token: cancel.Token);
            if (cancel.IsCancellationRequested) return "";
            if (answer.Status == 0) return LinkWording.Unreachable(name);
            if (answer.Status == 404) return LinkWording.NotAccepting(name);
            if (answer.Status is not (200 or 202)) return LinkWording.Refused(name, answer.Status);
            var json = Parse(answer.Body);
            switch (json?.Str("status"))
            {
                case "approved": return null;
                case "denied": return LinkWording.Declined(name);
            }
            string? hostKey = json?.Str("hostPublicKey");
            if (key.Secret(hostKey, requestId) is not { } secret) return LinkWording.TooOld(name);
            Outgoing = new(deviceId, name, reason, LinkSignature.Code(key.PublicKey, hostKey!, secret));
            RequestsChanged?.Invoke();
            var until = Now + timing.PairingAnswer;
            while (Now < until)
            {
                await Task.Delay(timing.Poll, cancel.Token);
                var status = Parse((await Send(peer, "GET", $"/pair/status?requestId={requestId}", sign: false, token: cancel.Token)).Body);
                if (status?.Str("status") == "denied") return LinkWording.Declined(name);
                if (status?.Str("status") != "approved") continue;
                // Another key than the one the code was made from means someone is in between.
                if (status.Str("hostPublicKey") is { } confirmed && confirmed != hostKey) return LinkWording.Declined(name);
                cancel.Token.ThrowIfCancellationRequested();
                Trust(deviceId, name, peer.DeviceKind, secret);
                return null;
            }
            return LinkWording.NoResponse(name);
        }
        catch (OperationCanceledException) { return ""; }
        finally
        {
            if (outgoingCancel == cancel)
            {
                (Outgoing, outgoingCancel) = (null, null);
                RequestsChanged?.Invoke();
            }
            cancel.Dispose();
        }
    }

    public void CancelLink()
    {
        outgoingCancel?.Cancel();
        (outgoingCancel, Outgoing) = (null, null);
        RequestsChanged?.Invoke();
    }

    public void Unlink(string deviceId)
    {
        // Signed with the key that is about to go.
        if (contacts.TryGetValue(deviceId, out var contact) && store.Secret(deviceId) is { } secret)
            _ = Send(contact.Peer, "POST", "/pair/unlink", SharedTab.Bytes(new JsonObject { ["deviceName"] = DeviceName }), secret: secret);
        Drop(deviceId);
    }

    private void Drop(string deviceId)
    {
        store.SetSecret(deviceId, null);
        store.Forget(deviceId);
        pushedPresence.Remove(deviceId);
        Variables.Clear(false, deviceId);
        foreach (var open in subscribers.Values) open.Remove(deviceId);
        if (contacts.TryGetValue(deviceId, out var contact)) (contact.Offered, contact.Presence, contact.Health) = ([], null, LinkHealth.Checking);
        Unlinked?.Invoke(deviceId);
        Changed?.Invoke();
    }

    public void Unblock(string deviceId)
    {
        store.Forget(deviceId);
        denied.Remove(deviceId);
        Changed?.Invoke();
    }

    // Tabs edited together

    public SharedGroup? Group(string id) => groups.GetValueOrDefault(id);
    public IReadOnlyCollection<SharedGroup> Groups => groups.Values;

    /// <summary>Shares a tab from this computer.</summary>
    public SharedGroup Host(string id) => groups[id] = new(id, true, DeviceId, DeviceName);

    /// <param name="restored">It came out of a file, so nobody knows yet whether it's still the same as the host's.</param>
    public SharedGroup Join(string id, string? hostId, string hostName, bool restored) =>
        groups[id] = new(id, false, hostId, hostName) { IsUncompared = restored, IsUnverified = restored, HostIsVisible = !restored };

    public void Forget(string id, bool tellOthers = false)
    {
        if (!groups.Remove(id)) return;
        subscribers.Remove(id);
        manifests.Remove(id);
        Variables.Clear(true, id);
        if (tellOthers)
            foreach (var contact in LinkedContacts())
                _ = Send(contact.Peer, "POST", "/syncedTab/stop", SharedTab.Bytes(new JsonObject { ["groupID"] = id, ["deviceID"] = DeviceId, ["deviceName"] = DeviceName }));
        Changed?.Invoke();
    }

    /// <summary>The joined tab is now the same as the host's, so changes go both ways again.</summary>
    public void Reconnected(string id)
    {
        if (!groups.TryGetValue(id, out var group)) return;
        (group.IsUncompared, group.IsOrphaned, group.IsUnverified, group.HostStopped, group.Misses) = (false, false, false, false, 0);
        Changed?.Invoke();
    }

    /// <summary>Holds a version made here and sends it to every linked computer.</summary>
    public void Publish(TabSnapshot snapshot, bool send = true)
    {
        if (!groups.TryGetValue(snapshot.GroupId, out var group)) return;
        // One that came in meanwhile and is newer still has to be shown here.
        if (group.Snapshot is null || !(group.Snapshot.Version > snapshot.Version)) group.Snapshot = snapshot;
        if (!send) return;
        foreach (var contact in LinkedContacts()) Push(contact, group);
    }

    private IEnumerable<Contact> LinkedContacts() => contacts.Values.Where(c => IsLinked(c.Peer.DeviceId)).ToList();

    /// <summary>One at a time to each computer, always the newest: an older one that arrives late would only be refused.</summary>
    private async void Push(Contact contact, SharedGroup group)
    {
        if (group.IsUncompared && contact.Peer.DeviceId == group.HostId) return;
        if (!contact.Sending.Add(group.Id))
        {
            contact.SendAgain.Add(group.Id);
            return;
        }
        do
        {
            contact.SendAgain.Remove(group.Id);
            if (group.Snapshot is { } snapshot) await Send(contact.Peer, "POST", "/syncedTab/push", SharedTab.Bytes(snapshot.ToJson()));
        }
        while (contact.SendAgain.Contains(group.Id));
        contact.Sending.Remove(group.Id);
    }

    private bool Take(SharedGroup group, TabSnapshot snapshot)
    {
        if (group.Snapshot is { } held && !(snapshot.Version > held.Version)) return false;
        if (snapshot.Tab() is null) return false;
        group.Snapshot = snapshot;
        GroupChanged?.Invoke(group);
        return true;
    }

    /// <summary>Gets a tab to open it here: from the computer that shares it, or from another that has it open.</summary>
    public async Task<(TabSnapshot? Snapshot, FetchProblem Problem)> Fetch(string groupId, string? hostId, bool hostOnly)
    {
        if (!IsOn || running is null) return (null, FetchProblem.TurnedOffHere);
        var from = LinkedContacts().Where(c => hostOnly ? c.Peer.DeviceId == hostId : true).OrderByDescending(c => c.Peer.DeviceId == hostId).ToList();
        if (from.Count == 0) return (null, hostId is not null && contacts.ContainsKey(hostId) ? FetchProblem.NotLinked : FetchProblem.NotOnNetwork);
        var problem = FetchProblem.None;
        foreach (var contact in from)
        {
            var (snapshot, why) = await FetchFrom(contact.Peer, groupId, running?.Token ?? default);
            if (snapshot is not null) return (snapshot, FetchProblem.None);
            if (problem == FetchProblem.None) problem = why;
        }
        return (null, problem);
    }

    private async Task<(TabSnapshot?, FetchProblem)> FetchFrom(Peer peer, string groupId, CancellationToken token)
    {
        var (status, body) = await Send(peer, "GET", $"/syncedTab/{Uri.EscapeDataString(groupId)}", token: token);
        return status switch
        {
            200 when TabSnapshot.From(ParseNode(body)) is { } snapshot && snapshot.GroupId == groupId && snapshot.Tab() is not null => (snapshot, FetchProblem.None),
            200 => (null, FetchProblem.Unreadable),
            401 or 403 => (null, FetchProblem.NotLinked),
            404 => (null, FetchProblem.NotShared),
            _ => (null, FetchProblem.NoAnswer),
        };
    }

    // Timecode

    /// <summary>Set while this computer shares timecode: opens a session for a linked computer that asks, with the key of their link.</summary>
    public Func<string, byte[], LinkTimecodeSession?>? TimecodeAsked { get; set; }

    /// <summary>Tells the others whether there's timecode to follow here.</summary>
    public void ShareTimecode(bool shares)
    {
        if (shares == sharesTimecode) return;
        sharesTimecode = shares;
        if (running is not null) nearby.Change(Me);
    }

    /// <summary>The linked computers whose timecode can be followed.</summary>
    public IReadOnlyList<Peer> TimecodeSources => LinkedContacts().Select(c => c.Peer).Where(p => p.SharesTimecode).OrderBy(p => p.DeviceName, StringComparer.CurrentCultureIgnoreCase).ToList();

    /// <summary>Asks a linked computer for its timecode. Null while it isn't here or doesn't share any.</summary>
    public async Task<LinkTimecodeFollower?> FollowTimecode(string deviceId, Func<long> clock)
    {
        if (TimecodeSources.FirstOrDefault(p => Json.SameId(p.DeviceId, deviceId)) is not { } peer || store.Secret(peer.DeviceId) is not { } secret) return null;
        var (status, body) = await Send(peer, "POST", "/timecode/subscribe");
        if (status != 200 || LinkTimecodeSession.From(Parse(body)) is not { } session) return null;
        try { return new(new(peer.Address.Address, session.Port), session.Id, LinkTimecodePacket.Key(secret, session.Nonce), clock); }
        catch (System.Net.Sockets.SocketException) { return null; }
    }

    // Tabs to view or copy

    public async Task<(JsonObject? Tab, FetchProblem Problem)> FetchOffered(string deviceId, string shareId)
    {
        if (!contacts.TryGetValue(deviceId, out var contact)) return (null, FetchProblem.NotOnNetwork);
        var (status, body) = await Send(contact.Peer, "GET", $"/sharedTab/{Uri.EscapeDataString(shareId)}");
        if (status != 200) return (null, status switch { 401 or 403 => FetchProblem.NotLinked, 404 => FetchProblem.NotShared, _ => FetchProblem.NoAnswer });
        try
        {
            byte[] exported = Convert.FromBase64String(Parse(body)?.Str("exportedTabJSON") ?? "");
            return Parse(exported) is { } tab && tab.Arr("tiles") is not null ? (tab, FetchProblem.None) : (null, FetchProblem.Unreadable);
        }
        catch (FormatException) { return (null, FetchProblem.Unreadable); }
    }

    public async Task<byte[]?> FetchPicture(string deviceId, string shareId)
    {
        if (!contacts.TryGetValue(deviceId, out var contact)) return null;
        var (status, body) = await Send(contact.Peer, "GET", $"/sharedTabRender/{Uri.EscapeDataString(shareId)}");
        return status == 200 && body.Length > 0 ? body : null;
    }

    /// <summary>A picture on a shared tab, from whichever linked computer has it.</summary>
    public async Task<byte[]?> FetchFile(string id)
    {
        foreach (var contact in LinkedContacts())
        {
            var (status, body) = await Send(contact.Peer, "GET", $"/localFile/{id}");
            if (status == 200 && SharedFiles.IdOf(body) == id) return body;
        }
        return null;
    }

    /// <summary>
    /// A person's photo from the folder on the computer that shares a tab, unless it's still the one with the id
    /// <paramref name="have"/>. The status is 0 while that computer isn't there.
    /// </summary>
    public async Task<(int Status, byte[] Body)> FetchPersonPhoto(string groupId, string name, string? have) =>
        groups.GetValueOrDefault(groupId) is { IsHost: false, HostId: { } host } && IsLinked(host) && contacts.TryGetValue(host, out var contact)
            ? await Send(contact.Peer, "GET", $"/localPersonPhoto/{Uri.EscapeDataString(name)}", have: have) : (0, []);

    // Who is working on which tile

    /// <summary>Shows the others the tiles selected here.</summary>
    public void ShowSelection(string? groupId, params IReadOnlyList<string> tileIds)
    {
        JsonObject Tiles() => new() { [groupId!] = new JsonArray([.. tileIds.Select(id => (JsonNode)id)]) };
        var now = groupId is null || tileIds.Count == 0 ? null
            : new JsonObject { ["deviceID"] = DeviceId, ["deviceName"] = DeviceName, ["editingByGroup"] = Tiles(), ["selectedByGroup"] = Tiles() };
        if (JsonNode.DeepEquals(now, myPresence)) return;
        myPresence = now;
        presenceDelay?.Cancel();
        presenceDelay = new();
        _ = Tell(presenceDelay.Token);

        async Task Tell(CancellationToken token)
        {
            try { await Task.Delay(300, token); }
            catch (OperationCanceledException) { return; }
            byte[] body = SharedTab.Bytes(myPresence ?? new JsonObject { ["deviceID"] = DeviceId, ["deviceName"] = DeviceName, ["editingByGroup"] = new JsonObject(), ["selectedByGroup"] = new JsonObject() });
            foreach (var contact in LinkedContacts()) _ = Send(contact.Peer, "POST", "/syncedPresence", body, token: token);
        }
    }

    /// <summary>The tiles others are working on in a shared tab, with who it is.</summary>
    public IReadOnlyList<(string TileId, string DeviceId, string Name)> Working(string groupId)
    {
        var all = new List<(string, string, string)>();
        foreach (var contact in contacts.Values.Where(c => IsLinked(c.Peer.DeviceId)))
        {
            string id = contact.Peer.DeviceId;
            var presence = pushedPresence.TryGetValue(id, out var pushed) && Now - pushed.At < PresenceLimit ? pushed.Json : contact.Presence;
            foreach (string tile in Texts(presence?.Obj("editingByGroup")?[groupId]).Concat(Texts(presence?.Obj("selectedByGroup")?[groupId])).Distinct(StringComparer.OrdinalIgnoreCase))
                all.Add((tile, id, contact.Peer.DeviceName));
        }
        return all;
    }

    // Who runs a dashboard's automations

    private AutomationAd? automation;
    private bool sharesTimecode;
    private Advert Me => new(DeviceId, DeviceName, server?.Port ?? store.Port, automation, sharesTimecode);

    /// <summary>Tells the others which dashboard is open here, and whether its automations run here.</summary>
    public void Announce(AutomationAd? ad)
    {
        if (ad == automation) return;
        automation = ad;
        if (running is not null) nearby.Change(Me);
    }

    /// <summary>
    /// The linked computers that have a dashboard with automations open. One that no longer trusts this computer,
    /// or stopped answering, can't be relied on to send, so it's left out.
    /// </summary>
    public IReadOnlyList<AutomationPeer> AutomationPeers => running is null ? [] :
        (from c in LinkedContacts() where c.Peer.Automation is not null && c.Health != LinkHealth.NotTrusted && Now - c.AnsweredAt < timing.Silent
         select new AutomationPeer(c.Peer.DeviceId, c.Peer.DeviceName, c.Peer.Automation!, c.TakesTriggers)).ToList();

    /// <summary>Passes something to the computer that runs the automations. The answer is what went wrong, or null.</summary>
    public async Task<string?> PassToRunner(string deviceId, string path, JsonObject body)
    {
        if (!contacts.TryGetValue(deviceId, out var contact)) return $"{NameOf(deviceId)} isn’t on the network.";
        var (status, _) = await Send(contact.Peer, "POST", path, SharedTab.Bytes(body), limit: TimeSpan.FromSeconds(5));
        return status == 409 ? $"{contact.Peer.DeviceName} doesn’t run this dashboard’s automations right now." : PassProblem(status, contact.Peer.DeviceName);
    }

    /// <summary>Passes a press on a joined tab to the computer that shares it. The answer is what went wrong, or null.</summary>
    public async Task<string?> PassPress(string deviceId, string name, string groupId, string moduleId, string buttonId)
    {
        if (!contacts.TryGetValue(deviceId, out var contact)) return $"{name} isn’t on the network.";
        var body = new JsonObject { ["groupID"] = groupId, ["moduleID"] = moduleId, ["buttonID"] = buttonId, ["fromDeviceName"] = "" };
        var (status, _) = await Send(contact.Peer, "POST", "/automation/buttonPress/v1", SharedTab.Bytes(body), limit: TimeSpan.FromSeconds(5));
        return status switch { 200 => null, 409 => $"{name} isn’t sharing this tab right now.", _ => PassProblem(status, name) };
    }

    /// <summary>The linked computers on the network now, which can be sent a notice.</summary>
    public IReadOnlyList<Peer> Reachable => [.. LinkedContacts().Select(c => c.Peer).OrderBy(p => p.DeviceName, StringComparer.CurrentCultureIgnoreCase)];

    /// <summary>The computer a LAN Notification names: by its id, or as older Macs saved it, by its address or name.</summary>
    public Peer? Named(string peer) => peer.Length == 0 ? null : Reachable.FirstOrDefault(p => p.DeviceId == peer) ?? Reachable.FirstOrDefault(p => p.Address.ToString() == peer)
        ?? Reachable.FirstOrDefault(p => string.Equals(p.DeviceName, peer, StringComparison.OrdinalIgnoreCase));

    /// <summary>Shows a notice on the computers it's for.</summary>
    public async Task<(string? Failure, string Detail)> Notify(LanNotice notice)
    {
        const string noBrowsers = "This PC doesn’t share with web browsers.";
        if (notice.Target == LanNotice.Browsers) return (noBrowsers, "");
        if (running is null) return ("Linked Computers is turned off in Settings.", "");
        if (notice is { Target: LanNotice.One, PeerId.Length: 0 }) return ("Choose which computer to notify.", "");
        var to = notice.Target == LanNotice.One ? Named(notice.PeerId) is { } one ? [one] : [] : Reachable;
        if (to.Count == 0) return (notice.Target == LanNotice.One ? $"{(store.Computers.ContainsKey(notice.PeerId) ? NameOf(notice.PeerId) : "That computer")} isn’t on the network." : "No linked computer is on the network.", "");
        byte[] body = SharedTab.Bytes(notice.ToJson(DeviceId, DeviceName));
        var problems = (await Task.WhenAll(to.Select(async p => PassProblem((await Send(p, "POST", "/notify", body, limit: TimeSpan.FromSeconds(5))).Status, p.DeviceName)))).OfType<string>().ToList();
        if (problems.Count > 0) return (string.Join(" ", problems), "");
        return (null, $"Shown on {(to.Count == 1 ? to[0].DeviceName : $"{to.Count} computers")}{(notice.Target == LanNotice.Everyone ? ". " + noBrowsers : "")}");
    }

    private static string? PassProblem(int status, string name) => status switch
    {
        202 => null,
        0 => $"{name} didn’t answer.",
        401 or 403 => $"{name} doesn’t trust this computer. Link them again in Settings › Linked Computers.",
        404 => $"{name} has Linked Computers turned off, or runs an older Relay.",
        _ => $"{name} answered with an error ({status}).",
    };

    /// <summary>Whether a button on a joined tab starts an automation on the computer that shares it. Null when it hasn't said.</summary>
    public bool? IsAutomated(string deviceId, string groupId, string buttonId) =>
        contacts.TryGetValue(deviceId, out var c) && c.AutomatedButtons.TryGetValue(groupId, out var buttons) ? buttons.Contains(buttonId) : null;

    // Reading what others send

    private static IEnumerable<string> Texts(JsonNode? node) =>
        (node as JsonArray ?? []).Select(n => n is JsonValue v && v.TryGetValue(out string? s) ? s : null).OfType<string>();

    private static JsonObject? Parse(byte[] body) => ParseNode(body) as JsonObject;

    private static JsonNode? ParseNode(byte[] body)
    {
        if (body.Length == 0) return null;
        try { return JsonNode.Parse(body, documentOptions: new JsonDocumentOptions { MaxDepth = 256, AllowDuplicateProperties = false }); }
        catch (Exception e) when (e is JsonException or ArgumentException or InvalidOperationException) { return null; }
    }

    private static string Clean(string text, int length)
    {
        var clean = new StringBuilder();
        foreach (var rune in text.EnumerateRunes())
            if (!Rune.IsControl(rune) && Rune.GetUnicodeCategory(rune) is not (UnicodeCategory.Format or UnicodeCategory.LineSeparator or UnicodeCategory.ParagraphSeparator)) clean.Append(rune);
        string trimmed = clean.ToString().Trim();
        return trimmed.Length <= length ? trimmed : trimmed[..length];
    }

    private static string CleanText(string text, int length) => Clean(text.ReplaceLineEndings(" ").Replace('\t', ' '), length);

    /// <summary>Another computer chose its name, and it's shown in questions people answer.</summary>
    private static string CleanName(string name) => Clean(name, 40) is { Length: > 0 } clean ? clean : "Unknown device";
}

/// <summary>A tab another computer lets this one view or copy.</summary>
public sealed record OfferedTab(string ShareId, string DeviceId, string DeviceName, string TabName, double Width, double Height, int TileCount, IReadOnlyList<string> ModuleTypes, string Hash, double UpdatedAt)
{
    public JsonObject ToJson() => new()
    {
        ["shareId"] = ShareId, ["deviceId"] = DeviceId, ["deviceName"] = DeviceName, ["deviceKind"] = "windowsPC",
        ["referenceCanvasWidth"] = Width, ["referenceCanvasHeight"] = Height, ["updatedAt"] = UpdatedAt, ["tabName"] = TabName,
        ["summary"] = SharedTab.Summary(TileCount, ModuleTypes), ["hash"] = Hash,
    };

    public static OfferedTab? From(JsonNode? node) =>
        node is JsonObject o && o.Str("shareId") is { Length: > 0 } id && o.Str("deviceId") is { } device
            ? new(id, device, o.Str("deviceName") ?? "", o.Str("tabName") ?? "", o.Num("referenceCanvasWidth") ?? 1920, o.Num("referenceCanvasHeight") ?? 1080,
                o.Obj("summary")?.Int("tileCount") ?? 0, [], o.Str("hash") ?? "", o.Num("updatedAt") ?? 0)
            : null;
}

/// <summary>Why linking didn't work, in the Mac's words.</summary>
public static class LinkWording
{
    public static string Unreachable(string name) => $"Could not reach {name}. Check that Relay is open and both computers are on the same network.";
    public static string NotAccepting(string name) =>
        $"{name} is not accepting Relay connections. Make sure Work with other Relay computers is on in its Linked Computers settings and Relay is up to date.";
    public static string Refused(string name, int status) => $"Could not connect to {name} (response {status}). Check its Linked Computers settings and try again.";
    public static string Declined(string name) => $"The connection request was declined or blocked on {name}.";
    public static string NoResponse(string name) => $"No approval response came back from {name}. Keep Relay open there and try again.";
    public static string TooOld(string name) => $"{name} runs an older Relay that can't link with this one. Update Relay there and try again.";
}
