using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;
using Relay.Core.Automation;

namespace Relay.Core;

/// <summary>A computer's word that it runs a dashboard's automations.</summary>
/// <param name="Epoch">One higher with each “Run Automations Here”, so that outranks any earlier claim.</param>
/// <param name="Since">When it started running them, in seconds since 1970.</param>
public sealed record RunnerClaim(long Epoch, double Since)
{
    public override string ToString() => string.Create(CultureInfo.InvariantCulture, $"{Epoch}:{Since:R}");

    public static RunnerClaim? Parse(string? text) => text?.Split(':') is [var epoch, var since]
        && long.TryParse(epoch, NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out long e)
        && double.TryParse(since, NumberStyles.Float, CultureInfo.InvariantCulture, out double s) && double.IsFinite(s) ? new(e, s) : null;

    /// <summary>Whether a beats b: the higher epoch, then whoever ran them first, then the id, so two computers always agree.</summary>
    public static bool Outranks(RunnerClaim a, string aDevice, RunnerClaim b, string bDevice) =>
        a.Epoch != b.Epoch ? a.Epoch > b.Epoch : a.Since != b.Since ? a.Since < b.Since : string.CompareOrdinal(aDevice, bDevice) < 0;
}

/// <summary>What a computer says on the network about the dashboard it has open.</summary>
/// <param name="Claim">Null while it lets another computer send.</param>
/// <param name="IsHeld">Hold Automations is on there, where they run.</param>
/// <param name="Shape">The same for two copies whose automations are built the same (<see cref="AutomationRunner.ShapeOf"/>). Null until it's known, and from an older Relay.</param>
public sealed record AutomationAd(string DashboardId, RunnerClaim? Claim, bool IsHeld, string? Shape = null)
{
    /// <summary>The names the Mac app gives these (AutomationRunnerTXT).</summary>
    public IEnumerable<string> ToTexts()
    {
        yield return $"ad={DashboardId}";
        if (Shape is not null) yield return $"af={Shape}";
        if (Claim is null) yield break;
        yield return $"ac={Claim}";
        if (IsHeld) yield return "ah=1";
    }

    public static AutomationAd? From(IReadOnlyDictionary<string, string> texts) =>
        texts.GetValueOrDefault("ad") is { Length: > 0 and <= 64 } id ? new(id, RunnerClaim.Parse(texts.GetValueOrDefault("ac")), texts.GetValueOrDefault("ah") == "1",
            texts.GetValueOrDefault("af") is { Length: > 0 and <= 64 } shape ? shape : null) : null;
}

/// <summary>A linked computer that has a dashboard with automations open.</summary>
/// <param name="TakesTriggers">Whether it can send for triggers heard here. Null until it has said.</param>
public sealed record AutomationPeer(string DeviceId, string Name, AutomationAd Ad, bool? TakesTriggers);

public enum RunnerState { RunsHere, HeldBy, Looking }

/// <summary>Holding or resuming didn't reach the computer that runs the automations.</summary>
public sealed record HoldProblem(string RunnerName, bool WantedHeld, string Reason)
{
    public string Title => WantedHeld ? $"{RunnerName} Isn’t Held" : $"{RunnerName} Is Still Held";
    public string Explanation => WantedHeld
        ? $"{Reason} It runs this dashboard’s automations, so they can still send. You can run them on this computer instead, held."
        : $"{Reason} It runs this dashboard’s automations, so they still don’t send.";
}

/// <summary>
/// When one dashboard is open on linked computers, Mac or Windows, only one runs its automations, so nothing is
/// sent twice. Each says on the network which dashboard it has open and since when it runs it. Whoever ran it
/// first keeps it, until someone presses “Run Automations Here” elsewhere or that computer goes away. This is
/// AutomationRunnerClaim.swift of the Mac app: change both together.
/// </summary>
public sealed class AutomationRunner
{
    private static readonly TimeSpan Quiet = TimeSpan.FromMilliseconds(500);
    private static readonly TimeSpan LongestLook = TimeSpan.FromSeconds(10), HoldNews = TimeSpan.FromSeconds(10), HoldMoves = TimeSpan.FromHours(4);

    private readonly DashboardSession session;
    private readonly LinkService link;
    private readonly AutomationRuntime runtime;
    private RunnerClaim? claim;
    private DateTimeOffset openedAt;
    private DateTimeOffset? heldSince;
    private (string Runner, bool IsHeld, DateTimeOffset Until)? awaitedHold;
    private (string Runner, string Problem)? failedTrigger;
    private string? shape;
    private DateTimeOffset? editedAt;
    private bool isFollowing;
    private object? shown;

    public AutomationRunner(DashboardSession session, LinkService link, AutomationRuntime runtime)
    {
        (this.session, this.link, this.runtime) = (session, link, runtime);
        // Asked at every trigger. A dashboard that was opened this instant may not have been looked at yet.
        runtime.RunnerHold = () =>
        {
            Update();
            return HoldReason;
        };
        runtime.HeldChanged += OnHeldChanged;
        runtime.HeardForAnother += PassOn;
        session.Opened += Update;
        session.Changed += _ =>
        {
            editedAt = Now();
            Update();
        };
        link.Changed += Update;
        link.Ticked += Update;
        link.HoldAsked = (dashboard, held) =>
        {
            if (!Runs(dashboard)) return false;
            runtime.SetHeld(held);
            return true;
        };
        link.TriggerPassed = (dashboard, trigger) => Runs(dashboard) && runtime.TakeTrigger(trigger);
        link.ButtonPassed = Press;
        link.AutomatedButtons = AutomatedButtons;
        Update();
    }

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;

    /// <summary>Something shown about who sends has changed.</summary>
    public event Action? Changed;

    public string? DashboardId { get; private set; }
    public RunnerState State { get; private set; }

    /// <summary>The computer that sends instead of this one.</summary>
    public AutomationPeer? Runner { get; private set; }

    /// <summary>Computers with this dashboard open that don't send, because this one does.</summary>
    public IReadOnlyList<string> AlsoOpenOn { get; private set; } = [];
    public HoldProblem? HoldProblem { get; private set; }

    /// <summary>Computers with a copy of this dashboard whose automations differ from the ones here.</summary>
    public IReadOnlyList<string> DifferentOn { get; private set; } = [];

    /// <summary>Why triggers heard here don't reach the computer that sends, or null.</summary>
    public string? TriggerProblem => Runner is not { } runner ? null
        : runner.TakesTriggers == false ? $"{runner.Name} runs an older Relay that can’t take the triggers heard here. Update Relay on {runner.Name}."
        : failedTrigger is { } failed && failed.Runner == runner.DeviceId ? failed.Problem : null;

    /// <summary>Shown on the nodes that don't send. Null while this computer sends.</summary>
    public string? HoldReason => State switch
    {
        RunnerState.HeldBy => $"{Runner!.Name} sends instead", RunnerState.Looking => "Finding linked computers", _ => null,
    };

    /// <summary>Kinds of nodes linked on a board that this app can't run, by title: nothing sends them while this computer runs the automations.</summary>
    public IReadOnlyList<string> CannotSend => session.File is not { } file ? []
        : AutomationBoards.Running(file).SelectMany(b => b.Graph.Links.Where(l => l.IsEnabled).Select(l => b.Graph.ToNode(l) is { } id ? b.Graph.Nodes.GetValueOrDefault(id) : null))
            .OfType<GraphNode>().Where(n => !n.Kind.OnWindows && n.Kind.Category is NodeCategory.Actions or NodeCategory.Destinations)
            .Select(n => n.Kind.Title).Distinct().Order(StringComparer.CurrentCulture).ToList();

    /// <summary>
    /// The dashboard's name on the network: the id of its shared board, when anything is linked on it. The Mac
    /// app moves boards kept on tabs into the shared one as it opens a file, so this answers as if that was done.
    /// </summary>
    public static string? IdOf(DashboardFile file)
    {
        static bool IsLinkedUp(JsonObject? graph) => graph?.Arr("links") is { Count: > 0 };
        var own = file.Tabs.Where(t => t.Json.Str("automationMode") != "universal" && !t.RunsElsewhere).ToList();
        if (own.Count == 0 && file.Tabs.All(t => t.Json.Str("automationMode") != "universal")) return null;
        var graphs = own.Select(t => t.Json.Obj("graph")).Prepend(file.Root.Obj("universalGraph")).OfType<JsonObject>().ToList();
        return graphs.Any(IsLinkedUp) ? graphs[0].Str("id")?.ToUpperInvariant() : null;
    }

    /// <summary>
    /// How the automations are built: which nodes there are and what is linked, not their settings or places, because
    /// counters and toggles keep their state in their settings. Null when nothing is linked, or while a tab still
    /// has a board of its own: the Mac app moves those into the shared one with new ids.
    /// </summary>
    public static string? ShapeOf(DashboardFile file)
    {
        if (IdOf(file) is not { } id || file.Root.Obj("universalGraph") is not { } graph || AutomationBoards.Running(file).Any(b => b.TabId is not null)) return null;
        static string Id(JsonObject o, string key) => o.Str(key)?.ToUpperInvariant() ?? "";
        var lines = (graph.Arr("links") ?? []).OfType<JsonObject>()
            .Select(l => $"link:{Id(l, "fromTileId")}/{l.Str("fromPortId")}->{Id(l, "toTileId")}/{l.Str("toPortId")}:{l.Str("kind")}:{(l.Bool("isEnabled") == true ? "true" : "false")}")
            .Concat((graph.Arr("moduleGroupNodeInstances") ?? []).OfType<JsonObject>().Select(n => $"node:{n.Str("groupKey")}:{Id(n, "id")}"))
            .Concat(graph.Where(t => t.Key.EndsWith("ByNodeId", StringComparison.Ordinal)).SelectMany(t => (t.Value as JsonObject ?? []).Select(row => $"{t.Key}:{row.Key}")))
            .Select(line => $"{id}>{line}").Order(StringComparer.Ordinal);
        return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(string.Join('\n', lines))))[..16];
    }

    /// <summary>“Make This a Separate Dashboard”: its automations get a new id, so computers with the original open no longer hold for this one.</summary>
    public void MakeSeparate() => session.EditDocument("Make Separate Dashboard", () =>
    {
        foreach (var graph in session.File!.Tabs.Where(t => !t.RunsElsewhere).Select(t => t.Json.Obj("graph")).Prepend(session.File.Root.Obj("universalGraph")).OfType<JsonObject>())
            graph["id"] = Json.NewId();
    });

    private bool Runs(string dashboard)
    {
        Update();
        return State == RunnerState.RunsHere && DashboardId is { } id && Json.SameId(id, dashboard);
    }

    // Deciding

    private void Update()
    {
        var now = Now();
        string? id = session.File is { } file ? IdOf(file) : null;
        if (id != DashboardId) (DashboardId, claim, openedAt, shape, editedAt) = (id, null, now, null, DateTimeOffset.MinValue);
        // Worked out once the editing pauses, because a big board takes a moment.
        if (editedAt is { } edited && now - edited >= Quiet) (shape, editedAt) = (session.File is { } open ? ShapeOf(open) : null, null);
        Decide(now);
    }

    /// <summary>“Run Automations Here”: a claim above every one on the network.</summary>
    public void RunHere()
    {
        Update();
        if (DashboardId is null) return;
        var now = Now();
        long top = Others().Select(p => p.Ad.Claim?.Epoch ?? 0).Append(claim?.Epoch ?? 0).Max();
        claim = new(top + 1, now.ToUnixTimeMilliseconds() / 1000.0);
        Decide(now);
    }

    private List<AutomationPeer> Others() => link.AutomationPeers.Where(p => Json.SameId(p.Ad.DashboardId, DashboardId)).ToList();

    private void Decide(DateTimeOffset now)
    {
        var others = DashboardId is null ? [] : Others();
        AutomationPeer? strongest = null;
        foreach (var peer in others.Where(p => p.Ad.Claim is not null))
            if (strongest is null || RunnerClaim.Outranks(peer.Ad.Claim!, peer.DeviceId, strongest.Ad.Claim!, strongest.DeviceId)) strongest = peer;

        bool wasHeldBy = State == RunnerState.HeldBy;
        (Runner, AlsoOpenOn) = (null, []);
        DifferentOn = others.Where(p => shape is not null && p.Ad.Shape is not null && p.Ad.Shape != shape).Select(p => p.Name).Distinct().Order(StringComparer.CurrentCulture).ToList();
        if (strongest is not null && !(claim is not null && RunnerClaim.Outranks(claim, link.DeviceId, strongest.Ad.Claim!, strongest.DeviceId)))
            (claim, Runner, State) = (null, strongest, RunnerState.HeldBy);
        else if (DashboardId is not null && claim is null && now < LookingUntil()) State = RunnerState.Looking;
        else
        {
            State = RunnerState.RunsHere;
            if (DashboardId is not null) claim ??= new(0, now.ToUnixTimeMilliseconds() / 1000.0);
            AlsoOpenOn = others.Select(p => p.Name).Distinct().Order(StringComparer.CurrentCulture).ToList();
        }

        if (Runner is null) (HoldProblem, failedTrigger, awaitedHold) = (null, null, null);
        // Held here, and another computer turns out to run them (now): they're held there too. A hold from long ago doesn't move.
        else if (!wasHeldBy && runtime.IsHeld && heldSince is { } since && now - since < HoldMoves) AskToHold(true);
        FollowHold(now);
        link.Announce(DashboardId is null ? null : new(DashboardId, claim, claim is not null && runtime.IsHeld, shape));

        var show = (State, Runner?.Name, string.Join('|', AlsoOpenOn), string.Join('|', DifferentOn), HoldProblem, TriggerProblem);
        if (show.Equals(shown)) return;
        shown = show;
        Changed?.Invoke();
    }

    /// <summary>How long a dashboard that was just opened waits to hear whether another computer runs it. Without linked computers there's nothing to wait for.</summary>
    private DateTimeOffset LookingUntil()
    {
        if (!link.IsOn || link.Computers.Count == 0) return DateTimeOffset.MinValue;
        var latest = openedAt + LongestLook;
        if (link.StartedAt is not { } started) return latest;
        var settled = started + link.Timing.Settle;
        return settled > latest ? latest : settled;
    }

    // Hold Automations

    private void OnHeldChanged()
    {
        heldSince = runtime.IsHeld ? Now() : null;
        if (isFollowing) return;
        HoldProblem = null;
        if (Runner is not null) AskToHold(runtime.IsHeld);
        Update();
    }

    private async void AskToHold(bool held)
    {
        if (Runner is not { } runner || DashboardId is not { } dashboard) return;
        awaitedHold = (runner.DeviceId, held, Now() + HoldNews);
        string? problem = await link.PassToRunner(runner.DeviceId, "/automation/hold/v1", new() { ["dashboardID"] = dashboard, ["isHeld"] = held });
        if (problem is null || awaitedHold is not { } awaited || awaited.Runner != runner.DeviceId || awaited.IsHeld != held) return;
        awaitedHold = null;
        if (Runner?.DeviceId == runner.DeviceId) HoldProblem = new(runner.Name, held, problem);
        Update();
    }

    /// <summary>Shows what the computer that runs them says, except just after a press here that it hasn't answered yet.</summary>
    private void FollowHold(DateTimeOffset now)
    {
        if (Runner is not { } runner) return;
        bool theirs = runner.Ad.IsHeld;
        if (awaitedHold is { } awaited && awaited.Runner == runner.DeviceId && awaited.IsHeld != theirs && now < awaited.Until) return;
        awaitedHold = null;
        if (HoldProblem?.WantedHeld == theirs) HoldProblem = null;
        isFollowing = true;
        runtime.SetHeld(theirs);
        isFollowing = false;
    }

    /// <summary>For when the other computer can't be told to hold: they run here instead, held. It stops as soon as it sees this.</summary>
    public void HoldHere()
    {
        RunHere();
        runtime.SetHeld(true);
    }

    public void DismissHoldProblem()
    {
        HoldProblem = null;
        Update();
    }

    // Triggers and buttons

    private async void PassOn(HeardTrigger trigger)
    {
        if (Runner is not { } runner || DashboardId is not { } dashboard) return;
        string? problem = await link.PassToRunner(runner.DeviceId, trigger.Path, trigger.ToJson(dashboard));
        if (problem is not null) failedTrigger = (runner.DeviceId, problem);
        else if (failedTrigger?.Runner == runner.DeviceId) failedTrigger = null;
        Update();
    }

    /// <summary>A button on a tab shared from here, pressed on another computer. Null when it isn't here, or whether it started anything.</summary>
    private bool? Press(string groupId, string moduleId, string buttonId)
    {
        if (SharedFromHere(groupId)?.FirstOrDefault(m => Json.SameId(m.Id, moduleId)) is not { } module) return null;
        var buttons = new ButtonGroup(module).Buttons;
        if (buttons.FirstOrDefault(b => Json.SameId(b.Id, buttonId)) is not { } button) return null;
        if (!runtime.HasAutomation(module.Id, button.Id, buttons.Count)) return false;
        _ = runtime.Press(module.Id, button.Id, buttons.Count);
        return true;
    }

    private IReadOnlyList<string> AutomatedButtons(string groupId) =>
        (from module in SharedFromHere(groupId) ?? [] let buttons = new ButtonGroup(module).Buttons
         from button in buttons where runtime.HasAutomation(module.Id, button.Id, buttons.Count) select button.Id).ToList();

    private IEnumerable<ModuleModel>? SharedFromHere(string groupId) =>
        session.File?.Tabs.FirstOrDefault(t => t.SyncGroup == groupId && !t.RunsElsewhere)?.Tiles.SelectMany(t => t.Modules).Where(m => m.Type == "button");

    /// <summary>
    /// Has the computer that shares a tab run what a button on it starts. Null when the press is this computer's
    /// own; otherwise the answer is what to show on the button, or null.
    /// </summary>
    public Task<string?>? PressOnHost(string moduleId, ButtonModel button, int buttonCount)
    {
        if (session.File?.Tabs.FirstOrDefault(t => t.RunsElsewhere && t.Tiles.Any(i => i.Modules.Any(m => Json.SameId(m.Id, moduleId)))) is not { } tab
            || runtime.HasAutomation(moduleId, button.Id, buttonCount) || SharedTab.OwnerId(tab.Json) is not { } host) return null;
        string name = SharedTab.OwnerName(tab.Json) is { Length: > 0 } known ? known : "The computer that shares this tab";
        // That computer isn't in Sandbox Mode just because this one is: it would really send.
        if (runtime.LogInsteadOfPressing($"The press, to {name}")) return Task.FromResult<string?>(null);
        return Ask();

        async Task<string?> Ask()
        {
            string? problem = await link.PassPress(host, name, tab.SyncGroup!, moduleId, button.Id);
            bool isAutomated = link.IsAutomated(host, tab.SyncGroup!, button.Id) ?? button.Actions.Count == 0;
            return problem is null || !isAutomated ? null : $"{problem} This button’s automation runs there, so it didn’t run.";
        }
    }
}
