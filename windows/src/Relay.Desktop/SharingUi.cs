using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Everything the window shows about other computers: badges, menus, questions and notices.</summary>
public sealed class SharingUi
{
    public const string
        MonitorIcon = "M 4 3 h 16 a 2 2 0 0 1 2 2 v 10 a 2 2 0 0 1 -2 2 h -16 a 2 2 0 0 1 -2 -2 v -10 a 2 2 0 0 1 2 -2 Z M 8 21 L 16 21 M 12 17 L 12 21",
        SyncIcon = "M 3 12 a 9 9 0 0 1 9 -9 9.75 9.75 0 0 1 6.74 2.74 L 21 8 M 21 3 v 5 h -5 M 21 12 a 9 9 0 0 1 -9 9 9.75 9.75 0 0 1 -6.74 -2.74 L 3 16 M 8 16 H 3 v 5",
        LinkIcon = "M 10 13 a 5 5 0 0 0 7.54 .54 l 3 -3 a 5 5 0 0 0 -7.07 -7.07 l -1.72 1.71 M 14 11 a 5 5 0 0 0 -7.54 -.54 l -3 3 a 5 5 0 0 0 7.07 7.07 l 1.71 -1.71";
    public static readonly IBrush Violet = new SolidColorBrush(Color.FromRgb(0x8F, 0x82, 0xF2)).ToImmutable(), Teal = new SolidColorBrush(Color.FromRgb(0x2E, 0xC9, 0xD6)).ToImmutable();
    private static readonly Color[] People =
        [Color.FromRgb(61, 133, 227), Color.FromRgb(33, 176, 107), Color.FromRgb(240, 143, 38), Color.FromRgb(171, 56, 222), Color.FromRgb(242, 66, 99), Color.FromRgb(18, 181, 199)];

    private readonly DashboardSession session;
    private readonly ModalHost dialogs;
    private readonly Action openSettings;
    private readonly HashSet<string> waiting = [];
    private readonly HashSet<string> told = [];
    private readonly Dictionary<string, Control> notices = [];
    private string? shown;
    private bool reviewing, updatePending;
    private (string DeviceId, string ShareId, string Title, string Host)? viewing;
    private CancellationTokenSource? viewingStop;

    public LinkService Link { get; }
    public TabSharing Sharing { get; }

    /// <summary>Notices over the canvas, above the usual one-line banner.</summary>
    public StackPanel Notices { get; } = new() { Spacing = 8, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Bottom, Margin = new(0, 0, 0, 120) };
    /// <summary>Another computer's tab, while it's being viewed.</summary>
    public Border Mirror { get; } = new() { IsVisible = false, Background = Brushes.Black };
    /// <summary>A badge, a list or who is working where changed.</summary>
    public event Action? Changed;

    public SharingUi(DashboardSession session, TabSharing sharing, LinkService link, ModalHost dialogs, Action openSettings)
    {
        (this.session, Sharing, Link, this.dialogs, this.openSettings) = (session, sharing, link, dialogs, openSettings);
        link.Changed += UpdateSoon;
        link.RequestsChanged += UpdateSoon;
        link.Linked += name => Notify("linked", "Computers Linked", $"{name} and this computer now share tabs.", null, 6);
        sharing.Changed += UpdateSoon;
        session.Changed += _ => UpdateSoon();
        sharing.Replaced += notice => Notify($"replaced-{notice.GroupId}", SharingWording.ReplacedTitle(notice.ByName),
            SharingWording.ReplacedDetail(notice.Replaced, notice.Mine), session.IsLive ? null : ("Undo", () => sharing.PutBack(notice)), 15);
    }

    private void UpdateSoon()
    {
        if (updatePending) return;
        updatePending = true;
        Dispatcher.UIThread.Post(() =>
        {
            updatePending = false;
            Update();
            Changed?.Invoke();
        });
    }

    // Badges on tabs

    private SharedGroup? Group(TabModel tab) => tab.SyncGroup is { } id ? Link.Group(id) : null;
    private bool IsOwner(TabModel tab) => Group(tab)?.IsHost ?? SharedTab.IsOwner(tab.Json);
    private string Host(TabModel tab) => Group(tab)?.HostName is { Length: > 0 } name ? name : SharedTab.OwnerName(tab.Json);

    /// <summary>The icon and words beside a tab's name. Color alone isn't enough.</summary>
    public (string Icon, string? Text, IBrush Color, string Tip)? Badge(TabModel tab)
    {
        if (tab.IsMirror) return (Icons.Lock, null, Teal, "View only: this tab belongs to another computer");
        if (tab.SyncGroup is not { } id) return null;
        bool watching = Sharing.IsViewOnly(id);
        if (IsOwner(tab)) return (SyncIcon, null, Link.IsOn ? Violet : Ui.Tertiary, Link.IsOn ? "Shared for editing" : "Shared, but Work with other Relay computers is off");
        string host = Host(tab), from = $"From {(host == "" ? "another computer" : host)}";
        var group = Group(tab);
        string? state = !Link.IsOn || group is null or { IsOrphaned: true } ? "Not connected" : group.IsUncompared || !group.HostIsVisible ? "Not updating" : null;
        string text = (state, watching) switch { (null, true) => "View only", (null, false) => from, (_, true) => $"{state} · View only", _ => state };
        return (LinkIcon, text, state switch { null => Violet, "Not connected" => Ui.Red, _ => Ui.Tertiary }, state is null ? from : $"{from}. {state}.");
    }

    /// <summary>Changes when the toolbar has to be drawn again.</summary>
    public string BadgeKey => string.Join('|', (session.File?.Tabs ?? []).Select(t => Badge(t)?.ToString())) + OthersHaveTabs + viewing;

    public IReadOnlyList<(string TileId, string Name, IBrush Color)> Working() => session.Tab?.SyncGroup is { } id
        ? Link.Working(id).Select(w => (w.TileId, w.Name, (IBrush)new SolidColorBrush(PersonColor(w.DeviceId)).ToImmutable())).ToList() : [];

    /// <summary>The color the Mac gives the same computer.</summary>
    private static Color PersonColor(string deviceId)
    {
        long hash = 0;
        foreach (var rune in deviceId.EnumerateRunes()) hash = unchecked(hash * 31 + rune.Value);
        return People[(int)(Math.Abs(hash) % People.Length)];
    }

    // The menu of a tab

    public IEnumerable<Control> TabMenu(TabModel tab, int index)
    {
        if (tab.IsMirror) yield break;
        yield return new Separator();
        if (tab.SyncGroup is not { } id)
        {
            yield return Item("Share This Tab for Editing", () => Share(index), !session.IsLive);
            yield break;
        }
        bool owner = IsOwner(tab);
        if (!owner)
        {
            bool watching = Sharing.IsViewOnly(id);
            var view = Item("View Only on This Computer", () => Sharing.SetViewOnly(id, !watching));
            view.Icon = watching ? Ui.Icon(Icons.Check, 13) : null;
            yield return view;
            if (Group(tab) is { IsUncompared: true }) yield return Item($"Reconnect to {SharingWording.Computer(Host(tab))}", () => Reconnect(id));
        }
        yield return Item(owner ? "Stop Sharing This Tab…" : "Leave This Tab…", () => _ = Leave(tab), !session.IsLive);
    }

    private static MenuItem Item(string title, Action action, bool enabled = true)
    {
        var item = new MenuItem { Header = title, IsEnabled = enabled };
        item.Click += (_, _) => action();
        return item;
    }

    public async void Share(int index)
    {
        if (!Link.IsOn)
        {
            if (await dialogs.Ask("Work with other Relay computers?", "It’s off in Settings › Linked Computers. Other computers can’t open the tab until it’s on.", ["Turn On and Share"]) != 0) return;
            Link.SetOn(true);
        }
        Sharing.Share(index);
        if (Link.Computers.Count == 0)
            Notify("share", "Tab Shared", "Link the other computer in Settings › Linked Computers to open it there.", ("Open Settings", openSettings), 10);
    }

    private IReadOnlyList<string> OpenOn(string id) => Link.OpenOn(id).Select(Link.NameOf).Select(SharingWording.Computer).ToList();

    /// <summary>Asks first, and says who still has the tab open. True when it's no longer shared here.</summary>
    public async Task<bool> Leave(TabModel tab)
    {
        if (tab.SyncGroup is not { } id) return false;
        if (IsOwner(tab))
        {
            var (title, message) = SharingWording.StopSharing(tab.Name, OpenOn(id));
            if (await dialogs.Ask(title, message, ["Stop Sharing"], danger: true) != 0) return false;
            Sharing.Leave(id);
            return true;
        }
        var ask = SharingWording.Leave(tab.Name, Host(tab));
        switch (await dialogs.Ask(ask.Title, ask.Message, ["Keep a Copy", "Remove Tab"]))
        {
            case 0: Sharing.Leave(id); return true;
            case 1: Sharing.Remove(id); return true;
            default: return false;
        }
    }

    /// <summary>For the Delete Tab command on a shared tab.</summary>
    public async Task Delete(TabModel tab)
    {
        if (!IsOwner(tab))
        {
            await Leave(tab);
            return;
        }
        var (title, message) = SharingWording.DeleteShared(tab.Name, OpenOn(tab.SyncGroup!));
        if (await dialogs.Ask(title, message, ["Delete Tab"], danger: true) == 0) session.DeleteTab();
    }

    private async void Reconnect(string id)
    {
        if (Link.Group(id) is not { } group) return;
        if (group.HostId is { } host && !Link.IsLinked(host) && Link.Nearby.Any(p => p.DeviceId == host) && !await EnsureLinked(host, "reconnect")) return;
        var problem = await Sharing.Reconnect(id);
        if (problem != FetchProblem.None) await dialogs.Tell("Still Not Connected", SharingWording.Problem(problem, group.HostName));
        UpdateSoon();
    }

    // Other Computers

    private bool OthersHaveTabs => Link.Nearby.Any(p => ToEdit(p.DeviceId).Count > 0 || Link.OfferedBy(p.DeviceId).Count > 0);

    private List<TabManifest> ToEdit(string deviceId) =>
        Link.SharedBy(deviceId).Where(m => session.File?.Tabs.Any(t => t.SyncGroup == m.GroupId) != true).ToList();

    public Button OtherComputersButton()
    {
        Button button;
        const string tip = "Open, view or copy tabs from your other computers";
        if (OthersHaveTabs)
        {
            button = Ui.Button(Ui.Row(7, Ui.Icon(MonitorIcon, 15), Ui.Text("Other Computers", 12.5, 600)), () => { }, tip, 18, Ui.White(0.05));
            (button.Height, button.Padding, button.BorderBrush, button.BorderThickness) = (36, new(13, 0), Ui.White(0.08), new(1));
        }
        else button = Ui.Disc(MonitorIcon, tip, () => { });
        AutomationProperties.SetName(button, "Other Computers");
        var menu = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedRight };
        menu.Opening += (_, _) => FillOthers(menu);
        button.Flyout = menu;
        return button;
    }

    private void FillOthers(MenuFlyout menu)
    {
        menu.Items.Clear();
        if (viewing is { } open)
        {
            menu.Items.Add(Item($"Stop Viewing “{open.Title}”", StopViewing));
            menu.Items.Add(new Separator());
        }
        if (!Link.IsOn)
        {
            menu.Items.Add(Item("Work with other Relay computers is off", () => { }, false));
            menu.Items.Add(Item("Linked Computers…", openSettings));
            return;
        }
        // A computer can share tabs before it's linked: opening one asks to link.
        var computers = Link.Computers.Select(c => (c.DeviceId, c.DeviceName))
            .Concat(Link.Nearby.Where(p => !Link.IsLinked(p.DeviceId) && Link.SharedBy(p.DeviceId).Count > 0).Select(p => (p.DeviceId, p.DeviceName))).DistinctBy(c => c.DeviceId).ToList();
        if (computers.Count == 0) menu.Items.Add(Item("No linked computers yet. Link one in Settings › Linked Computers.", openSettings));
        foreach (var (id, name) in computers)
        {
            if (menu.Items.Count > 0 && menu.Items[^1] is not Separator) menu.Items.Add(new Separator());
            menu.Items.Add(new MenuItem { Header = Ui.Text(name, 11, 600, Ui.Secondary), IsEnabled = false });
            var edit = ToEdit(id);
            var view = Link.OfferedBy(id);
            foreach (var tab in edit) menu.Items.Add(Item($"Edit “{tab.TabName}” Together", () => _ = Open(tab, name), session.IsOpen && !session.IsLive));
            foreach (var tab in view)
            {
                menu.Items.Add(Item($"View “{tab.TabName}”", () => View(tab, name)));
                menu.Items.Add(Item($"Copy “{tab.TabName}” to This Dashboard", () => _ = Copy(tab, name), session.IsOpen && !session.IsLive));
            }
            string? note = Link.Nearby.All(p => p.DeviceId != id) ? "Not on the network"
                : edit.Count + view.Count > 0 ? null : Link.SharedBy(id).Count > 0 ? "Its shared tabs are already open here" : "Not sharing any tabs";
            if (note is not null) menu.Items.Add(Item(note, () => { }, false));
        }
    }

    /// <summary>Links with the computer if needed. False when that didn't happen; the person has been told why.</summary>
    public async Task<bool> EnsureLinked(string deviceId, string reason, bool again = false)
    {
        if (!again && Link.IsLinked(deviceId) && Link.Health(deviceId) != LinkHealth.NotTrusted) return true;
        string? problem = await Link.Link(deviceId, reason);
        if (problem is null) return true;
        if (problem != "") await dialogs.Tell("Could Not Connect", problem);
        UpdateSoon();
        return false;
    }

    public async Task Open(TabManifest tab, string name)
    {
        string reason = $"join \"{tab.TabName}\"";
        if (!await EnsureLinked(tab.DeviceId, reason)) return;
        var problem = await Sharing.Open(tab);
        if (problem == FetchProblem.NotLinked && await EnsureLinked(tab.DeviceId, reason, again: true)) problem = await Sharing.Open(tab);
        if (problem != FetchProblem.None) await dialogs.Tell($"Couldn’t Open “{tab.TabName}”", SharingWording.Problem(problem, name));
        else StopViewing();
    }

    private async Task Copy(OfferedTab tab, string name)
    {
        if (!await EnsureLinked(tab.DeviceId, $"import \"{tab.TabName}\"")) return;
        var problem = await Sharing.Copy(tab);
        if (problem != FetchProblem.None) await dialogs.Tell($"Couldn’t Copy “{tab.TabName}”", SharingWording.Problem(problem, name));
        else StopViewing();
    }

    // Viewing another computer's tab

    public bool IsViewing => viewing is not null;

    private async void View(OfferedTab tab, string name)
    {
        if (!await EnsureLinked(tab.DeviceId, $"view \"{tab.TabName}\"")) return;
        StopViewing();
        viewing = (tab.DeviceId, tab.ShareId, tab.TabName, name);
        var stop = viewingStop = new CancellationTokenSource();
        var picture = new Image { Stretch = Stretch.Uniform, Margin = new(24, 84, 24, 60) };
        var note = Ui.Text($"Waiting for the picture from {name}…", 14, 500, Ui.Secondary);
        note.HorizontalAlignment = HorizontalAlignment.Center;
        var bar = Ui.Glass(Ui.Row(12, Ui.Icon(MonitorIcon, 14, Teal), Ui.Text($"Viewing “{tab.TabName}” on {name}", 13, 600), Ui.Plain("Stop Viewing", StopViewing)), 14);
        (bar.Padding, bar.HorizontalAlignment, bar.VerticalAlignment, bar.Margin) = (new(14, 6, 6, 6), HorizontalAlignment.Center, VerticalAlignment.Bottom, new(0, 0, 0, 12));
        Mirror.Child = new Panel { Children = { picture, note, bar } };
        Mirror.IsVisible = true;
        UpdateSoon();
        int misses = 0;
        while (!stop.IsCancellationRequested)
        {
            byte[]? data = await Link.FetchPicture(tab.DeviceId, tab.ShareId);
            if (stop.IsCancellationRequested) break;
            if (data is not null && Decode(data) is { } next)
            {
                var old = picture.Source as Bitmap;
                (picture.Source, misses, note.IsVisible, picture.Opacity) = (next, 0, false, 1);
                old?.Dispose();
            }
            else if (++misses >= 4)
            {
                // The last picture stays, but it has to be clear that it isn't live.
                (note.Text, note.IsVisible, picture.Opacity) = ($"{name} isn’t sending a picture. Trying again…", true, 0.35);
            }
            try { await Task.Delay(1000, stop.Token); }
            catch (OperationCanceledException) { break; }
        }
        (picture.Source as Bitmap)?.Dispose();
        picture.Source = null;
    }

    private static Bitmap? Decode(byte[] data)
    {
        try { return new Bitmap(new MemoryStream(data)); }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or IOException) { return null; }
    }

    public void StopViewing()
    {
        if (viewing is null) return;
        viewingStop?.Cancel();
        viewing = null;
        (Mirror.Child, Mirror.IsVisible) = (null, false);
        UpdateSoon();
    }

    // Questions

    /// <summary>Shows the one question that matters most now, or none.</summary>
    private void Update()
    {
        var tabs = (session.File?.Tabs ?? []).Where(t => t.SyncGroup is not null).ToList();
        foreach (string id in waiting.Concat(told).Where(id => Link.Group(id) is not { IsOrphaned: true }).ToList())
        {
            waiting.Remove(id);
            if (Sharing.Conflicts.All(c => c.GroupId != id)) told.Remove(id);
        }
        var request = Link.Requests.FirstOrDefault();
        if (request is null) reviewing = false;
        if (request is not null && session.IsLive && !reviewing)
        {
            int count = Link.Requests.Count;
            Notify("request", count == 1 ? "A computer wants to link" : $"{count} computers want to link",
                $"“{request.DeviceName}” wants to link with this computer. Nothing is allowed until you review it.", ("Review", () => { reviewing = true; UpdateSoon(); }), null);
        }
        else Withdraw("request");

        var conflict = Sharing.Conflicts.FirstOrDefault();
        var lost = session.Tab is { SyncGroup: { } current } tab && Link.IsOn && Link.Group(current) is { IsOrphaned: true, IsHost: false } group && !waiting.Contains(current) ? (tab, group) : default;
        if (session.IsLive) TellLive(tabs, conflict);

        if (Link.Outgoing is { } asking) Show($"out-{asking.DeviceId}-{asking.Code}", () => Waiting(asking), Link.CancelLink);
        else if (request is not null && (!session.IsLive || reviewing)) Show($"in-{request.RequestId}", () => Approval(request), () => Link.Deny(request.RequestId));
        else if (conflict is not null && !session.IsLive) Show($"conflict-{conflict.GroupId}", () => Choose(conflict), () => Sharing.DecideLater(conflict.GroupId));
        else if (lost.group is not null && !session.IsLive) Show($"lost-{lost.group.Id}-{lost.group.HostStopped}", () => Lost(lost.tab, lost.group), () => waiting.Add(lost.group.Id));
        else if (shown is not null)
        {
            shown = null;
            dialogs.Close();
        }
    }

    /// <summary>In Live Mode nothing covers the dashboard: a notice says it, and the question comes afterwards.</summary>
    private void TellLive(List<TabModel> tabs, TabConflict? conflict)
    {
        if (conflict is not null && told.Add(conflict.GroupId))
            Notify("conflict", "Edited on Both Computers", $"“{conflict.TabName}” was edited here and on {conflict.HostName}. This version stays on screen until you choose, after Live Mode.", null, 8);
        var lost = tabs.Where(t => Group(t) is { IsHost: false, IsOrphaned: true } && told.Add(t.SyncGroup!)).ToList();
        if (lost.Count == 0) return;
        Notify("lost", lost.All(t => Group(t)!.HostStopped) ? "Sharing Stopped" : "Connection Lost", lost.Count == 1
            ? $"“{lost[0].Name}” isn’t updating. It stays on screen." : $"{lost.Count} shared tabs aren’t updating. They stay on screen.", null, 8);
    }

    private void Show(string key, Func<Control> content, Action dismiss)
    {
        // Another question, such as Leave This Tab, waits for its own answer first.
        if (shown == key || (shown is null && dialogs.IsOpen)) return;
        // Changing one panel for the next isn't an answer to the first.
        dialogs.Close();
        shown = key;
        dialogs.Show(content(), () =>
        {
            shown = null;
            dismiss();
            UpdateSoon();
        });
    }

    private void Done(Action action)
    {
        shown = null;
        dialogs.Close();
        action();
        UpdateSoon();
    }

    private static Border Panel(double width, string icon, IBrush color, string title, string text, params Control[] rest)
    {
        static T Centered<T>(T block) where T : TextBlock
        {
            (block.TextAlignment, block.TextWrapping, block.HorizontalAlignment) = (TextAlignment.Center, TextWrapping.Wrap, HorizontalAlignment.Center);
            return block;
        }
        var picture = Ui.Icon(icon, 38, color);
        picture.HorizontalAlignment = HorizontalAlignment.Center;
        var body = Ui.Column(14, picture, Ui.Column(6, Centered(Ui.Text(title, 15, 700)), Centered(Ui.Wrapped(text, 13))));
        foreach (var control in rest) body.Children.Add(control is TextBlock block ? Centered(block) : control);
        return new Border
        {
            Width = width, Padding = new(24), CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), Focusable = true, Child = body,
        };
    }

    private static Button Wide(Button button)
    {
        button.HorizontalAlignment = HorizontalAlignment.Stretch;
        return button;
    }

    private static Border Code(string? code)
    {
        var digits = Ui.Text(code ?? "···· ····", 30, 600);
        (digits.HorizontalAlignment, digits.FontFeatures) = (HorizontalAlignment.Center, FontFeatureCollection.Parse("tnum"));
        AutomationProperties.SetName(digits, $"Code {code}");
        return new Border { Child = digits, Padding = new(16, 10), CornerRadius = new(10), Background = Ui.White(0.06) };
    }

    private Border Approval(LinkRequestFrom request)
    {
        var answers = new Grid { ColumnDefinitions = new("*,*"), ColumnSpacing = 10 };
        var approve = Wide(Ui.Prominent("Approve", () => Done(() => Link.Approve(request.RequestId))));
        Grid.SetColumn(approve, 1);
        answers.Children.Add(Wide(Ui.Plain("Deny", () => Done(() => Link.Deny(request.RequestId)))));
        answers.Children.Add(approve);
        return Panel(380, MonitorIcon, Ui.Accent, $"“{request.DeviceName}” wants to link",
            $"{(request.Reason == "" ? "" : $"It asks to {request.Reason}. ")}Linked computers can open the tabs you share. Approve only a computer you know.",
            Ui.Text("Confirm this code matches the other computer", 12, 400, Ui.Secondary), Code(request.Code), answers);
    }

    private Border Waiting(LinkRequestTo request) => Panel(380, MonitorIcon, Ui.Accent, $"Waiting for approval on {request.DeviceName}…",
        $"Requesting to {request.Reason} — approve the request on {request.DeviceName} to continue.",
        Ui.Text("Confirm this code matches the other computer", 12, 400, Ui.Secondary), Code(request.Code), Wide(Ui.Plain("Cancel", () => Done(Link.CancelLink))));

    private Border Lost(TabModel tab, SharedGroup group)
    {
        string host = SharingWording.Computer(group.HostName);
        var buttons = Ui.Column(8);
        if (!group.HostStopped)
            buttons.Children.Add(Wide(group.HostIsVisible ? Ui.Prominent("Reconnect", () => Done(() => Reconnect(group.Id)))
                : Ui.Prominent($"Wait for {host}", () => Done(() => waiting.Add(group.Id)))));
        buttons.Children.Add(Wide(Ui.Plain("Keep a Copy", () => Done(() => Sharing.Leave(group.Id)))));
        buttons.Children.Add(Wide(Ui.Plain("Remove", () => Done(() => Sharing.Remove(group.Id)), Ui.Red)));
        return Panel(360, group.HostStopped ? "M 2 12 A 10 10 0 1 0 22 12 A 10 10 0 1 0 2 12 Z M 9 9 h 6 v 6 h -6 Z" : Icons.Warning, group.HostStopped ? Ui.Red : Brushes.Orange,
            group.HostStopped ? $"{host} stopped sharing “{tab.Name}”" : $"“{tab.Name}” lost its connection to {host}",
            group.HostStopped ? "The tab won’t get any more changes. Keep a copy or remove it." : $"Wait, and the tab updates again when {host} is back.", buttons);
    }

    private Border Choose(TabConflict conflict)
    {
        string host = SharingWording.Computer(conflict.HostName);
        static string When(DateTimeOffset at) => $"edited {at.LocalDateTime.ToString("ddd", CultureInfo.CurrentCulture)} {at.LocalDateTime.ToString("t", CultureInfo.CurrentCulture)}";
        async void Settle(bool useHost)
        {
            shown = null;
            dialogs.Close();
            if (!await Sharing.Settle(conflict.GroupId, useHost))
                await dialogs.Tell("Nothing Changed", $"{char.ToUpper(host[0])}{host[1..]} didn’t answer. Relay asks again when it does.");
            UpdateSoon();
        }
        return Panel(400, SyncIcon, Brushes.Orange, $"“{conflict.TabName}” was edited on both computers",
            "They lost their connection for a while. Choose the version every computer should use. The other one is replaced.",
            Ui.Column(4, Ui.Split(Ui.Text("This computer’s version", 12.5), Ui.Text(When(conflict.EditedHereAt), 12.5)), Ui.Split(Ui.Text($"{host}’s version", 12.5), Ui.Text(When(conflict.HostEditedAt), 12.5))),
            Ui.Column(8, Wide(Ui.Plain($"Use {host}’s Version", () => Settle(true))), Wide(Ui.Plain("Keep This Computer’s Version", () => Settle(false))),
                Wide(Ui.Plain("Decide Later", () => Done(() => Sharing.DecideLater(conflict.GroupId)), Ui.Secondary))),
            Ui.Wrapped($"Until you choose, this tab stays as it is here and gets no changes from {host}. To choose later, open the tab’s menu and pick Reconnect to {host}.", 11));
    }

    // Notices

    /// <param name="seconds">Null keeps it until it's withdrawn.</param>
    private void Notify(string key, string title, string detail, (string Title, Action Run)? action, double? seconds)
    {
        if (seconds is null && notices.TryGetValue(key, out var same) && Equals(same.Tag, title + detail)) return;
        Withdraw(key);
        var words = Ui.Column(2, Ui.Text(title, 13, 600), Ui.Wrapped(detail, 12));
        words.MaxWidth = 420;
        var row = Ui.Row(16, words);
        if (action is { } offered) row.Children.Add(Ui.Plain(offered.Title, () => { Withdraw(key); offered.Run(); }));
        var notice = Ui.Glass(row, 12);
        (notice.Padding, notice.Tag, notice.HorizontalAlignment) = (new(16, 10), title + detail, HorizontalAlignment.Center);
        AutomationProperties.SetLiveSetting(notice, AutomationLiveSetting.Polite);
        AutomationProperties.SetName(notice, $"{title}. {detail}");
        notices[key] = notice;
        Notices.Children.Add(notice);
        if (seconds is { } time)
            DispatcherTimer.RunOnce(() => { if (notices.GetValueOrDefault(key) == notice) Withdraw(key); }, TimeSpan.FromSeconds(time));
    }

    private void Withdraw(string key)
    {
        if (notices.Remove(key, out var notice)) Notices.Children.Remove(notice);
    }

    // Tab Settings

    /// <summary>The sharing part of Tab Settings. It draws itself again when something changes.</summary>
    public Control SettingsBox(TabModel tab)
    {
        var holder = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        string? drawn = null;
        void Draw()
        {
            string? id = tab.SyncGroup;
            var open = id is null ? [] : Link.OpenOn(id);
            string key = $"{id}|{string.Join(',', open)}|{string.Join(',', Link.Computers.Select(c => c.DeviceName))}|{(id is not null && Sharing.IsViewOnly(id))}|{Badge(tab)}";
            if (key == drawn) return;
            drawn = key;
            bool joined = id is not null && !IsOwner(tab);
            string host = SharingWording.Computer(Host(tab));
            var body = Ui.Column(10, Ui.Setting(joined ? $"{host}’s Tab" : "Share This Tab for Editing", Ui.Switch("Share This Tab for Editing", id is not null, async on =>
            {
                if (on) Share(session.File!.Tabs.ToList().FindIndex(t => t.Json == tab.Json));
                else if (!joined) await Leave(tab);
                else if (await dialogs.Ask($"Leave “{tab.Name}”?", $"It’s {host}’s tab. You keep a copy that no longer updates. Nothing changes on {host}.", ["Leave and Keep a Copy"]) == 0) Sharing.Leave(id!);
                drawn = null;
                Draw();
            })), Ui.Wrapped(joined ? $"You and {host} see the same tab. Turn this off to leave it and keep a copy."
                : "Linked computers can open this tab and edit it with you. What anyone changes shows on every computer."));
            if (joined)
            {
                bool watching = Sharing.IsViewOnly(id!);
                body.Children.Add(Ui.Setting("On this computer", Ui.Segments([(false, "Edit", ""), (true, "View", "")], watching, on => { Sharing.SetViewOnly(id!, on); Draw(); })));
                body.Children.Add(Ui.Wrapped(watching ? "The tab keeps updating. You can scroll its lists, but nothing you do here changes it or presses its buttons."
                    : "Choose View to keep this tab up to date without changing it by accident. Other computers aren’t affected."));
            }
            else if (id is not null && Link.Computers.Count > 0)
            {
                body.Children.Add(Ui.Text("Linked Computers", 11, 400, Ui.Secondary));
                foreach (var computer in Link.Computers)
                    body.Children.Add(Ui.Split(Ui.Text(computer.DeviceName), Ui.Text(open.Contains(computer.DeviceId) ? "Open now" : "Not open", 12, 400, Ui.Secondary)));
            }
            body.Children.Add(Ui.Wrapped("Manage linked computers in Settings › Linked Computers.", 11));
            holder.Content = body;
        }
        holder.AttachedToVisualTree += (_, _) => { Changed += Draw; Draw(); };
        holder.DetachedFromVisualTree += (_, _) => Changed -= Draw;
        Draw();
        return holder;
    }
}
