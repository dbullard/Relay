using System.Text.Json.Nodes;

namespace Relay.Core;

/// <summary>What another computer's change replaced here, for a notice with Undo.</summary>
public sealed record ReplacedNotice(string GroupId, string ByName, JsonObject Mine, ReplacedWork Replaced);

/// <summary>A tab that was edited on both computers while they couldn't reach each other.</summary>
public sealed record TabConflict(string GroupId, string TabName, string HostName, DateTimeOffset HostEditedAt, DateTimeOffset EditedHereAt);

/// <summary>
/// Keeps the open dashboard's shared tabs the same as on the other computers: notices what changed here and
/// sends it, and brings in what changed there.
/// </summary>
public sealed class TabSharing : IDisposable
{
    private static readonly TimeSpan SendPause = TimeSpan.FromMilliseconds(150);
    private readonly DashboardSession session;
    private readonly LinkService link;
    private readonly SharedFiles files;
    private readonly ISet<string> viewOnly;
    private readonly Action saveViewOnly;
    private readonly RevisionLedger ledger = new();
    private readonly TabHistory history = new();
    private readonly Dictionary<string, JsonObject> noted = [];
    private readonly HashSet<string> comparing = [], postponed = [];
    private readonly Dictionary<string, TabConflict> conflicts = [];
    private int document;
    private bool isLooking, isApplying;
    private DateTime lastLook;

    public TabSharing(DashboardSession session, LinkService link, SharedFiles files, ISet<string> viewOnly, Action saveViewOnly)
    {
        (this.session, this.link, this.files, this.viewOnly, this.saveViewOnly) = (session, link, files, viewOnly, saveViewOnly);
        document = session.Document;
        session.IsViewOnly = tab => tab.SyncGroup is { } group && viewOnly.Contains(group);
        session.Changed += SessionChanged;
        link.GroupChanged += Received;
        link.Ticked += Tick;
        link.FilePath = files.Find;
        link.Variables.Tabs = () => session.File?.Tabs ?? [];
        link.Offers = Offers;
        link.OfferedTabJson = id => Offered(id) is { } tab ? Copyable(tab) : null;
    }

    /// <summary>A list, badge or question about shared tabs may have changed.</summary>
    public event Action? Changed;
    public event Action<ReplacedNotice>? Replaced;

    public void Dispose()
    {
        session.Changed -= SessionChanged;
        link.GroupChanged -= Received;
        link.Ticked -= Tick;
    }

    // What changed here

    private void SessionChanged(SessionChange kind)
    {
        offers = null;
        if (isApplying) return;
        link.ShowSelection(session.IsLive ? null : session.Tab?.SyncGroup, session.SelectedTileIds);
        _ = LookSoon();
    }

    /// <summary>The first change goes out at once, and the ones right after it together.</summary>
    private async Task LookSoon()
    {
        if (isLooking) return;
        isLooking = true;
        var wait = SendPause - (DateTime.UtcNow - lastLook);
        // Never inside the change itself: whoever made it may not be done.
        await (wait > TimeSpan.Zero ? Task.Delay(wait) : Task.Delay(1));
        isLooking = false;
        lastLook = DateTime.UtcNow;
        Look();
        foreach (var group in link.Groups.ToList()) Received(group);
    }

    private JsonObject? Find(string group) => session.File?.Tabs.FirstOrDefault(t => t.SyncGroup == group)?.Json;
    private bool IsMine(JsonObject tab) => SharedTab.IsOwner(tab) && (SharedTab.OwnerId(tab) is not { } owner || owner == link.DeviceId);

    private void Look()
    {
        if (document != session.Document)
        {
            // Another dashboard is open. Its tabs weren't stopped or left, only put away.
            document = session.Document;
            foreach (var group in link.Groups.ToList()) Forget(group.Id, tellOthers: false);
        }
        var present = session.File?.Tabs.Where(t => t.SyncGroup is not null).GroupBy(t => t.SyncGroup!).ToDictionary(g => g.Key, g => g.First().Json) ?? [];
        foreach (var group in link.Groups.Where(g => !present.ContainsKey(g.Id)).ToList()) Forget(group.Id, tellOthers: group.IsHost);
        foreach (var (id, tab) in present)
        {
            if (link.Group(id) is null) Begin(id, tab);
            else Note(id, tab);
        }
    }

    private void Forget(string id, bool tellOthers)
    {
        link.Forget(id, tellOthers);
        ledger.Forget(id);
        history.Forget(id);
        noted.Remove(id);
        conflicts.Remove(id);
        postponed.Remove(id);
        Changed?.Invoke();
    }

    /// <summary>A shared tab that just appeared here: shared now, opened with its dashboard, or back by undo.</summary>
    private void Begin(string id, JsonObject tab)
    {
        if (IsMine(tab)) link.Host(id);
        else
        {
            tab["syncIsOwner"] = false;
            link.Join(id, SharedTab.OwnerId(tab), SharedTab.OwnerName(tab), restored: true);
        }
        files.Stamp(tab);
        Settle(id, tab, send: IsMine(tab));
        Changed?.Invoke();
    }

    /// <summary>This is the version shown here now, and the others can have it.</summary>
    private void Settle(string id, JsonObject tab, bool send)
    {
        ledger.Hold(tab);
        history.Record(tab);
        noted[id] = (JsonObject)tab.DeepClone();
        link.Publish(Outgoing(tab), send);
    }

    private TabSnapshot Outgoing(JsonObject tab)
    {
        if (tab.Pair("canvasSize") is not null) return TabSnapshot.Of(tab);
        // The others can't know how large this dashboard's canvas is.
        var (width, height) = session.File!.CanvasSize(new TabModel(tab));
        var sized = (JsonObject)tab.DeepClone();
        sized["canvasSize"] = Json.Pair(width, height);
        return TabSnapshot.Of(sized);
    }

    private void Note(string id, JsonObject tab)
    {
        if (!noted.TryGetValue(id, out var before)) return;
        bool mine = IsMine(tab);
        bool resized = mine && tab.Pair("canvasSize") != before.Pair("canvasSize");
        if (!resized && TabCompare.SameTab(before, tab)) return;
        if (!mine && viewOnly.Contains(id))
        {
            noted[id] = (JsonObject)tab.DeepClone();
            return;
        }
        files.Stamp(tab);
        ledger.StampEdit(tab, link.DeviceId, link.DeviceName, DateTimeOffset.UtcNow, resized || !TabCompare.SameTab(before, tab, editsOnly: true));
        Settle(id, tab, send: true);
    }

    // What changed there

    private void Received(SharedGroup group)
    {
        if (document != session.Document || Find(group.Id) is not { } tab || link.Group(group.Id) != group) return;
        if (group.IsUncompared)
        {
            if (!group.HostIsVisible) postponed.Remove(group.Id);
            else if (!postponed.Contains(group.Id) && !conflicts.ContainsKey(group.Id)) _ = Compare(group.Id);
            Changed?.Invoke();
            return;
        }
        if (group.Snapshot is not { } snapshot || !(snapshot.Version > SharedTab.Version(tab)) || snapshot.Tab() is not { } sent) return;
        // A change made here a moment ago has to be numbered first, or it would be lost without anyone knowing.
        Note(group.Id, tab);
        if (!(snapshot.Version > SharedTab.Version(tab))) return;

        var incoming = AsHere(snapshot, sent, tab);
        bool watching = !IsMine(tab) && viewOnly.Contains(group.Id);
        var from = history.Base(tab, incoming);
        bool editing = !watching && !session.IsLive && session.Tab?.SyncGroup == group.Id;
        // Looked at again as soon as something else is selected.
        if (editing && session.SelectedTileIds.Any(id => TabMerge.Waits(incoming, tab, from, id))) return;

        ledger.Note(snapshot.Version.Revision, group.Id);
        history.Record(incoming, isReceived: true);
        if (watching || !TabMerge.HasOwnWork(tab, incoming, link.DeviceId))
        {
            Show(group.Id, incoming, send: false);
            return;
        }
        var mine = (JsonObject)tab.DeepClone();
        var merged = from is null ? new(incoming, ReplacedWork.WholeTab, false) : TabMerge.Merge(from, tab, incoming);
        if (merged.KeptLocalWork) ledger.StampEdit(merged.Tab, link.DeviceId, link.DeviceName, DateTimeOffset.UtcNow, countsAsEdit: false);
        Show(group.Id, merged.Tab, send: merged.KeptLocalWork);
        if (!merged.Replaced.IsEmpty) Replaced?.Invoke(new(group.Id, snapshot.EditedByName, mine, merged.Replaced));
    }

    private static JsonObject AsHere(TabSnapshot snapshot, JsonObject sent, JsonObject tab)
    {
        var incoming = SharedTab.Applying(snapshot, sent, tab);
        LocalGear.Keep(incoming, tab);
        return incoming;
    }

    private void Show(string id, JsonObject tab, bool send)
    {
        isApplying = true;
        try { session.ApplyShared(id, tab); }
        finally { isApplying = false; }
        if (Find(id) is { } shown) Settle(id, shown, send);
    }

    // Finding the other computer again

    /// <summary>Works out whose version counts, and asks the person only when both changed.</summary>
    private async Task<FetchProblem> Compare(string id)
    {
        if (!comparing.Add(id)) return FetchProblem.None;
        try
        {
            if (link.Group(id) is not { } group) return FetchProblem.None;
            var (snapshot, problem) = await link.Fetch(id, group.HostId, hostOnly: true);
            if (snapshot is null) return problem;
            Look();
            if (link.Group(id) != group || !group.IsUncompared || Find(id) is not { } tab || snapshot.Tab() is not { } sent) return FetchProblem.None;
            var host = AsHere(snapshot, sent, tab);
            switch (TabReconnect.Outcome(tab, host, link.DeviceId, group.HostId, viewOnly.Contains(id)))
            {
                case ReconnectOutcome.TakeHost:
                    TakeHost(id, host);
                    break;
                case ReconnectOutcome.KeepLocal:
                    KeepLocal(id, tab, host);
                    break;
                default:
                    conflicts[id] = new(id, tab.Str("name") ?? "", group.HostName, At(host), At(tab));
                    break;
            }
            Changed?.Invoke();
            return FetchProblem.None;
        }
        finally { comparing.Remove(id); }

        static DateTimeOffset At(JsonObject tab) => DateTimeOffset.FromUnixTimeMilliseconds((long)(SharedTab.Version(tab).EditedAt * 1000));
    }

    private void TakeHost(string id, JsonObject host)
    {
        link.Reconnected(id);
        history.Record(host, isReceived: true);
        Show(id, host, send: false);
    }

    private void KeepLocal(string id, JsonObject tab, JsonObject host)
    {
        ledger.Note(SharedTab.Version(host).Revision, id);
        if (SharedTab.Version(tab).Revision <= SharedTab.Version(host).Revision)
            ledger.StampEdit(tab, link.DeviceId, link.DeviceName, DateTimeOffset.UtcNow, countsAsEdit: false);
        link.Reconnected(id);
        Settle(id, tab, send: true);
    }

    /// <summary>Tabs waiting for a person to choose a version.</summary>
    public IReadOnlyCollection<TabConflict> Conflicts => conflicts.Values;

    public void DecideLater(string id)
    {
        conflicts.Remove(id);
        postponed.Add(id);
        Changed?.Invoke();
    }

    /// <summary>False when the other computer didn't answer: nothing changed, and Relay asks again when it does.</summary>
    public async Task<bool> Settle(string id, bool useHost)
    {
        if (link.Group(id) is not { } group) return true;
        var (snapshot, _) = await link.Fetch(id, group.HostId, hostOnly: true);
        if (link.Group(id) != group || Find(id) is not { } tab) return true;
        conflicts.Remove(id);
        if (snapshot?.Tab() is not { } sent)
        {
            Changed?.Invoke();
            return false;
        }
        var host = AsHere(snapshot, sent, tab);
        if (useHost) TakeHost(id, host);
        else
        {
            // It replaces the other version knowingly, so it counts as made after it.
            ledger.Hold(host);
            ledger.StampEdit(tab, link.DeviceId, link.DeviceName, DateTimeOffset.UtcNow);
            KeepLocal(id, tab, host);
        }
        Changed?.Invoke();
        return true;
    }

    /// <summary>Tries now, because the person asked. The problem, if there is one.</summary>
    public async Task<FetchProblem> Reconnect(string id)
    {
        postponed.Remove(id);
        conflicts.Remove(id);
        return link.Group(id) is { IsUncompared: true } ? await Compare(id) : FetchProblem.None;
    }

    // What a person does with shared tabs

    public void Share(int index)
    {
        if (session.File?.Tabs.ElementAtOrDefault(index) is not { SyncGroup: null, IsMirror: false }) return;
        session.EditDocument("Share Tab", () => SharedTab.Share(session.File!.Tabs[index].Json, link.DeviceId, link.DeviceName, DateTimeOffset.UtcNow));
        Look();
    }

    /// <summary>Stops sharing this computer's tab, or leaves another's and keeps a copy.</summary>
    public void Leave(string id)
    {
        if (Find(id) is not { } tab) return;
        session.EditDocument(IsMine(tab) ? "Stop Sharing Tab" : "Leave Tab", () => SharedTab.Leave(tab));
        SetViewOnly(id, false);
        Look();
    }

    public void Remove(string id)
    {
        if (session.File is not { } file || Find(id) is not { } tab) return;
        session.EditDocument("Leave Tab", () =>
        {
            int index = file.TabArray.IndexOf(tab);
            file.TabArray.Remove(tab);
            if (file.Tabs.Count == 0) file.TabArray.Add(TabModel.Create("Tab 1"));
            session.KeepTabInView(index);
        });
        Look();
    }

    /// <summary>Opens another computer's tab here, to edit it together.</summary>
    public async Task<FetchProblem> Open(TabManifest shared)
    {
        if (session.File?.Tabs.ToList().FindIndex(t => t.SyncGroup == shared.GroupId) is >= 0 and var at)
        {
            session.SelectTab(at);
            return await Reconnect(shared.GroupId);
        }
        int before = session.Document;
        var (snapshot, problem) = await link.Fetch(shared.GroupId, shared.DeviceId, hostOnly: false);
        if (snapshot?.Tab() is not { } tab) return problem;
        if (session.File is null || session.Document != before || Find(shared.GroupId) is not null) return FetchProblem.None;
        Look();
        tab["id"] = Json.NewId();
        tab.Remove("lanMirrorShareId");
        tab.Remove("lanMirrorDeviceName");
        tab["syncGroupID"] = shared.GroupId;
        tab["syncIsOwner"] = false;
        tab["syncOwnerDeviceID"] = shared.DeviceId;
        tab["syncOwnerDeviceName"] = shared.DeviceName;
        SharedTab.SetVersion(tab, snapshot.Version, snapshot.EditedByName);
        link.Join(shared.GroupId, shared.DeviceId, shared.DeviceName, restored: false);
        history.Record(tab, isReceived: true);
        Add("Open Shared Tab", tab);
        if (Find(shared.GroupId) is { } added) Settle(shared.GroupId, added, send: false);
        else link.Forget(shared.GroupId);
        Changed?.Invoke();
        return FetchProblem.None;
    }

    public async Task<FetchProblem> Copy(OfferedTab offered)
    {
        int before = session.Document;
        var (tab, problem) = await link.FetchOffered(offered.DeviceId, offered.ShareId);
        if (tab is null) return problem;
        if (session.File is null || session.Document != before) return FetchProblem.None;
        SharedTab.Leave(tab);
        tab.Remove("lanMirrorShareId");
        tab.Remove("lanMirrorDeviceName");
        tab["id"] = Json.NewId();
        Add("Copy Tab", tab);
        return FetchProblem.None;
    }

    private void Add(string name, JsonObject tab) => session.EditDocument(name, () =>
    {
        session.File!.TabArray.Add(tab);
        session.KeepTabInView(session.File.TabArray.Count - 1);
    });

    public bool IsViewOnly(string id) => viewOnly.Contains(id);

    public void SetViewOnly(string id, bool on)
    {
        if (!(on ? viewOnly.Add(id) : viewOnly.Remove(id))) return;
        saveViewOnly();
        if (on) session.SelectTile(null);
        Changed?.Invoke();
    }

    /// <summary>Puts back what another computer's change replaced, as a new change made here.</summary>
    public void PutBack(ReplacedNotice notice)
    {
        if (Find(notice.GroupId) is not { } tab) return;
        session.EditDocument("Put Back My Change", () => TabPatch.Apply(tab, TabMerge.Restoring(notice.Replaced, notice.Mine, tab)));
    }

    // Pictures and tabs others can view or copy

    private void Tick()
    {
        var shared = session.File?.Tabs.Where(t => t.SyncGroup is not null).Select(t => t.Json).ToList() ?? [];
        if (shared.Count > 0) _ = files.FetchMissing(shared, link.FetchFile, DateTimeOffset.UtcNow);
    }

    /// <summary>Set when this computer can draw a tab for others to watch. Without that it offers none.</summary>
    public Func<TabModel, Task<byte[]?>>? Draw
    {
        set => link.OfferedPicture = id => value is not null && Offered(id) is { } tab ? value(tab) : Task.FromResult<byte[]?>(null);
    }

    private IReadOnlyList<OfferedTab>? offers;

    private TabModel? Offered(string id) =>
        session.File?.Tabs.FirstOrDefault(t => Json.SameId(t.Id, id) && !t.IsMirror && (t.SyncGroup is null || IsMine(t.Json)));

    private static JsonObject Copyable(TabModel tab)
    {
        var copy = (JsonObject)tab.Json.DeepClone();
        // Someone can copy the tab, and the copy would claim to be the shared one.
        SharedTab.Leave(copy);
        return copy;
    }

    private IReadOnlyList<OfferedTab> Offers() => offers ??= session.File is not { } file ? [] : file.Tabs.Select(t => Offered(t.Id)).OfType<TabModel>().Select(t =>
    {
        var (width, height) = file.CanvasSize(t);
        return new OfferedTab(t.Id, link.DeviceId, link.DeviceName, t.Name, width, height, t.Tiles.Count(), SharedTab.ModuleTypes(t),
            SharedFiles.IdOf(SharedTab.Bytes(Copyable(t))), SharedTab.Seconds(DateTimeOffset.UtcNow));
    }).ToList();
}
