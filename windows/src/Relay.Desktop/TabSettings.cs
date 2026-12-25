using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>What applies to a whole tab: its canvas size, and the Planning Center service its tiles read.</summary>
public sealed class TabSettings : UserControl
{
    private readonly DashboardSession session;
    private readonly PlanningCenter planning;
    private readonly Action close, openSettings;
    private readonly Control sharing;
    private readonly TabModel tab;
    private readonly ScrollViewer scroll = new();
    private bool onPlanning;
    private double width, height;

    private IReadOnlyList<PcoServiceType> types = [];
    private IReadOnlyList<PcoPlanChoice> plans = [];
    private IReadOnlyList<PcoTime> times = [];
    private IReadOnlyList<PcoMember> members = [];
    private string? typeId, typeName, planId, planTitle, planDate, error;
    private HashSet<string> chosenTimes, chosenTeams;
    private bool loadingTypes, loadingPlans, loadingTimes, loadingTeams, refreshing;
    private bool advances;
    private int weekday, minutes;
    // Counts choices, so an answer that comes back after another choice was made is dropped.
    private int typeTurn, planTurn;

    public TabSettings(DashboardSession session, PlanningCenter planning, bool onPlanning, Action close, Action openSettings, SharingUi sharing)
    {
        (this.session, this.planning, this.onPlanning, this.close, this.openSettings, tab) = (session, planning, onPlanning, close, openSettings, session.Tab!);
        this.sharing = sharing.SettingsBox(tab);
        (Width, MinHeight, MaxHeight, Focusable) = (860, 520, 640, true);
        (width, height) = session.File!.CanvasSize(tab);
        var json = tab.Json;
        (typeId, typeName, planId, planTitle, planDate) =
            (json.Str("serviceTypeID"), json.Str("serviceTypeName"), json.Str("planID"), json.Str("planTitle"), json.Str("planDateLabel"));
        (chosenTimes, chosenTeams) = ([.. PcoText.Labels(json.Str("serviceTimeName"))], [.. PcoText.Labels(json.Str("teamName"))]);
        advances = json.Bool("pcoAutoAdvanceEnabled") ?? false;
        weekday = json.Int("pcoAutoAdvanceCheckWeekday") is >= 1 and <= 7 and var day ? day : 2;
        minutes = Math.Clamp(json.Int("pcoAutoAdvanceCheckTimeMinutes") ?? 900, 0, 1439);
        Refresh();
        if (planning.IsSignedIn) _ = LoadTypes();
    }

    // Loading

    private async Task LoadTypes()
    {
        loadingTypes = true;
        Refresh();
        try { types = await planning.ServiceTypes(); }
        catch (PcoException e) { error = $"Failed to load service types: {e.Reason}"; }
        loadingTypes = false;
        Refresh();
        if (typeId is not null) await LoadPlans();
    }

    private async Task LoadPlans()
    {
        int turn = ++typeTurn;
        string type = typeId!;
        (loadingPlans, plans) = (true, []);
        Refresh();
        IReadOnlyList<PcoPlanChoice> found = [];
        try { found = await planning.Plans(type); }
        catch (PcoException e) when (turn == typeTurn) { error = $"Failed to load plans: {e.Reason}"; }
        catch (PcoException) { }
        if (turn != typeTurn) return;
        (plans, loadingPlans) = (found, false);
        Refresh();
        if (planId is not null) await LoadPlan();
    }

    private async Task LoadPlan()
    {
        int turn = ++planTurn;
        string type = typeId!, plan = planId!;
        (loadingTimes, loadingTeams, times, members) = (true, true, [], []);
        Refresh();
        try
        {
            var found = PcoTime.From((await planning.Client.PlanItems(type, plan)).Times, planning.Locale);
            if (turn != planTurn) return;
            times = found;
            // A file from another computer can spell the same time with a different space.
            chosenTimes = [.. chosenTimes.Select(c => found.FirstOrDefault(t => PcoText.SameLabel(t.Label, c))?.Label).OfType<string>()];
        }
        // The saved times stay: not loading the list doesn't mean they're wrong.
        catch (PcoException e) when (turn == planTurn) { error = $"Failed to load service times: {e.Reason}"; }
        catch (PcoException) { return; }
        loadingTimes = false;
        Refresh();
        try
        {
            var found = await planning.Client.Members(type, plan);
            if (turn != planTurn) return;
            members = found;
        }
        catch (PcoException e) when (turn == planTurn) { error = $"Failed to load teams: {e.Reason}"; }
        catch (PcoException) { return; }
        loadingTeams = false;
        Refresh();
    }

    private IReadOnlyList<string> Teams()
    {
        var ids = times.Where(t => chosenTimes.Contains(t.Label)).Select(t => t.Id).ToHashSet();
        return members.Where(m => m.Team.Length > 0 && (ids.Count == 0 || m.IsIn(ids))).Select(m => m.Team).Distinct()
            .Order(StringComparer.CurrentCultureIgnoreCase).ToList();
    }

    // Choosing

    private void PickType(PcoServiceType type)
    {
        if (type.Id == typeId) return;
        (typeId, typeName, planId, planTitle, planDate, error) = (type.Id, type.Name, null, null, null, null);
        (times, members, loadingTimes, loadingTeams) = ([], [], false, false);
        chosenTimes.Clear();
        chosenTeams.Clear();
        planTurn++;
        _ = LoadPlans();
    }

    private void PickPlan(string id)
    {
        if (id == planId || plans.FirstOrDefault(p => p.Id == id) is not { } plan) return;
        (planId, planTitle, planDate, error) = (id, plan.Title, plan.Date is { } d ? planning.Locale.Day(d) : null, null);
        _ = LoadPlan();
    }

    private bool CanSave => typeId is not null && planId is not null && chosenTimes.Count > 0;

    /// <summary>Puts the choices in the tab, as one step to undo.</summary>
    private void Apply()
    {
        // In the order they happen, or as they were when the list couldn't be loaded.
        var labels = times.Count > 0 ? times.Select(t => t.Label).Distinct().Where(chosenTimes.Contains) : chosenTimes;
        var values = new Dictionary<string, JsonNode?>
        {
            ["serviceTypeID"] = typeId, ["serviceTypeName"] = typeName, ["planID"] = planId, ["planTitle"] = planTitle, ["planDateLabel"] = planDate,
            ["serviceTimeName"] = string.Join(PcoText.Separator, labels),
            ["teamName"] = chosenTeams.Count > 0 ? string.Join(PcoText.Separator, chosenTeams.Order(StringComparer.CurrentCultureIgnoreCase)) : null,
            ["pcoAutoAdvanceEnabled"] = advances, ["pcoAutoAdvanceCheckWeekday"] = weekday, ["pcoAutoAdvanceCheckTimeMinutes"] = minutes,
        };
        // Settings never touched keep out of the file.
        if (tab.Json["pcoAutoAdvanceEnabled"] is null && !advances)
            foreach (string key in values.Keys.Where(k => k.StartsWith("pcoAuto", StringComparison.Ordinal)).ToList()) values.Remove(key);
        if (values.All(v => JsonNode.DeepEquals(tab.Json[v.Key], v.Value))) return;
        session.Edit("Tab Settings", () =>
        {
            foreach (var (key, value) in values)
            {
                if (value is null) tab.Json.Remove(key);
                else tab.Json[key] = value;
            }
        });
    }

    private void Save()
    {
        if (planning.IsSignedIn && CanSave) Apply();
        if ((width, height) != session.File!.CanvasSize(tab)) session.SetCanvasSize(width, height);
        close();
        if (planning.IsSignedIn && PlanningCenter.IsConfigured(tab) && tab.Json.Str("pcoSnapshotKey") != PcoSnapshot.Key(tab.Json)) _ = planning.Refresh(tab);
    }

    private async void RefreshData()
    {
        Apply();
        planning.ForgetLists();
        (refreshing, error) = (true, null);
        Refresh();
        if (!await planning.Refresh(tab)) error = $"Couldn't load Planning Center data: {planning.StatusOf(tab).Error ?? "a load is already running"}";
        refreshing = false;
        Refresh();
    }

    // Drawing

    private static TextBlock Heading(string text) => Ui.Text(text.ToUpper(), 11, 600, Ui.Secondary);

    private static Border Box(Control child) => new()
    {
        Child = child, Padding = new(12), CornerRadius = new(12), Background = Ui.White(0.05), BorderBrush = Ui.White(0.08), BorderThickness = new(1),
    };

    private static Grid Labeled(string label, Control control)
    {
        var name = Ui.Text(label);
        name.TextAlignment = TextAlignment.Right;
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("100,*"), ColumnSpacing = 10, Children = { name, control } };
        Grid.SetColumn(control, 1);
        return grid;
    }

    private static StackPanel Loading(string? text = null)
    {
        var row = Ui.Row(8, new ProgressBar { IsIndeterminate = true, Width = 60, MinWidth = 0, VerticalAlignment = VerticalAlignment.Center });
        if (text is not null) row.Children.Add(Ui.Text(text, 12, 400, Ui.Secondary));
        return row;
    }

    private void Refresh()
    {
        var offset = scroll.Offset;
        (scroll.Parent as Panel)?.Children.Remove(scroll);
        scroll.Content = onPlanning ? Planning() : General();
        scroll.Offset = offset;

        var pages = Ui.Segments([(false, "General", ""), (true, "Planning Center", "")], onPlanning, page =>
        {
            onPlanning = page;
            scroll.Offset = default;
            Refresh();
        });
        pages.HorizontalAlignment = HorizontalAlignment.Left;
        var top = Ui.Column(8, Ui.Text("Tab Settings", 17, 700),
            Ui.Wrapped("Configure settings that apply to this tab, including canvas size and Planning Center."), pages);
        top.Margin = new(0, 0, 0, 16);

        var buttons = Ui.Row(8);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        buttons.Margin = new(0, 14, 0, 0);
        bool choosing = onPlanning && planning.IsSignedIn;
        if (choosing) buttons.Children.Add(Ui.Plain("Refresh Data", RefreshData, enabled: CanSave && !refreshing));
        buttons.Children.Add(Ui.Plain("Cancel", close));
        var save = Ui.Prominent("Save", Save);
        (save.IsEnabled, save.IsDefault) = (!choosing || CanSave, true);
        buttons.Children.Add(save);
        DockPanel.SetDock(top, Dock.Top);
        DockPanel.SetDock(buttons, Dock.Bottom);
        Content = new Border
        {
            Padding = new(24), CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1),
            Child = new DockPanel { Children = { top, buttons, scroll } },
        };
    }

    private StackPanel General()
    {
        static StackPanel Field(string label, Control field) => Ui.Column(6, Ui.Text(label, 11, 400, Ui.Secondary), field);
        if (sharing.Parent is Border old) old.Child = null;
        return Ui.Column(18, Ui.Column(6, Ui.Text("General", 15, 700),
                Ui.Wrapped("The tab's canvas size, and sharing it with your other computers. Sharing is also in the tab's right-click menu.")),
            Box(Ui.Column(10, Ui.Text("Canvas", 13, 600), Ui.Row(12,
                Field("Width", Ui.Number("Canvas width", width, 640, 20000, v => width = v, 90)),
                Field("Height", Ui.Number("Canvas height", height, 360, 20000, v => height = v, 90))))),
            Box(sharing));
    }

    private StackPanel Planning()
    {
        var page = Ui.Column(14, Ui.Column(6, Ui.Text("Planning Center", 15, 700),
            Ui.Wrapped("These Planning Center values apply only to this dashboard tab. Other tiles on this tab can read the selected service type, plan, and time.")));
        if (!planning.IsSignedIn)
        {
            var open = Ui.Plain("Open Settings", openSettings);
            open.HorizontalAlignment = HorizontalAlignment.Left;
            page.Children.Add(Box(Ui.Column(10, Ui.Row(8, Ui.Icon(Icons.People, 16), Ui.Text("Planning Center Login Required", 14, 600)),
                Ui.Wrapped("Sign in to Planning Center in Settings › Planning Center to choose this tab’s service."), open)));
            return page;
        }
        var busy = Loading("Loading from Planning Center…");
        busy.Opacity = loadingTypes || refreshing ? 1 : 0;
        page.Children.Add(busy);

        page.Children.Add(Heading("Service"));
        page.Children.Add(Box(Ui.Column(12, Labeled("Service type", TypeMenu()), Labeled("Plan", PlanMenu()))));

        page.Children.Add(Heading("Filters"));
        var teams = Teams();
        // Teams saved with the tab still show, so a chosen one can always be turned off.
        var allTeams = teams.Union(chosenTeams).Order(StringComparer.CurrentCultureIgnoreCase).ToList();
        var labels = times.Count > 0 ? times.Select(t => t.Label).Distinct().ToList() : [.. chosenTimes];
        var filters = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*"), ColumnSpacing = 16 };
        var left = Ui.Column(8, Ui.Text("Service times", 12.5, 600, Ui.Secondary),
            loadingTimes ? Loading("Loading service times…") : planId is null || labels.Count == 0 ? Ui.Wrapped("Select a plan to load service times") : Chips(labels, chosenTimes));
        var right = Ui.Column(8, Ui.Text("Teams", 12.5, 600, Ui.Secondary),
            loadingTeams ? Loading("Loading teams…") : planId is null || allTeams.Count == 0 ? Ui.Wrapped("No teams available for this selection") : Chips(allTeams, chosenTeams));
        Grid.SetColumn(right, 1);
        filters.Children.Add(left);
        filters.Children.Add(right);
        page.Children.Add(Box(filters));

        page.Children.Add(Heading("Auto refresh"));
        var advance = Ui.Column(12, Ui.Setting("Auto-advance to next plan", Ui.Switch("Auto-advance to next plan", advances, on => { advances = on; Refresh(); })));
        if (advances)
        {
            var days = Enumerable.Range(1, 7).Select(d => (d, planning.Locale.Culture.DateTimeFormat.GetDayName((DayOfWeek)(d - 1)))).ToList();
            string Shown() => DateTime.Today.AddMinutes(minutes).ToString("t", planning.Locale.Culture);
            var time = Ui.Field("Check time", Shown(), _ => { });
            (time.Width, time.MinWidth) = (96, 0);
            void Commit()
            {
                if (DateTime.TryParse(time.Text, planning.Locale.Culture, out var typed)) minutes = (int)typed.TimeOfDay.TotalMinutes;
                time.Text = Shown();
            }
            time.LostFocus += (_, _) => Commit();
            time.KeyDown += (_, e) => { if (e.Key == Avalonia.Input.Key.Enter) { Commit(); e.Handled = true; } };
            var row = Ui.Row(8, Ui.Choice("Check day", days, weekday, d => weekday = d), time);
            advance.Children.Add(Labeled("Check", row));
            advance.Children.Add(Ui.Wrapped("Relay checks Planning Center once each week at this day and time. If the selected service is behind that checkpoint, Relay switches to the next upcoming plan."));
        }
        page.Children.Add(Box(advance));
        if (error is not null) page.Children.Add(Ui.Wrapped(error, 12, Ui.Red));
        return page;
    }

    private static ComboBox Menu(string name, bool enabled)
    {
        var box = new ComboBox { FontSize = 13, CornerRadius = new(6), MinWidth = 220, MaxWidth = 520, PlaceholderText = "Select…", IsEnabled = enabled };
        AutomationProperties.SetName(box, name);
        return box;
    }

    private Control TypeMenu()
    {
        var box = Menu("Service type", !loadingTypes);
        foreach (var folder in types.GroupBy(t => t.Folder))
        {
            box.Items.Add(new ComboBoxItem { Content = Ui.Text(folder.Key, 11, 600, Ui.Secondary), IsEnabled = false });
            foreach (var type in folder) box.Items.Add(new ComboBoxItem { Content = type.Name, Tag = type, Padding = new(20, 5, 11, 5) });
        }
        if (typeId is not null && types.All(t => t.Id != typeId)) box.Items.Add(new ComboBoxItem { Content = typeName ?? "Saved service type", Tag = new PcoServiceType(typeId, typeName ?? "", "") });
        box.SelectedItem = box.Items.OfType<ComboBoxItem>().FirstOrDefault(i => (i.Tag as PcoServiceType)?.Id == typeId && typeId is not null);
        box.SelectionChanged += (_, _) => { if ((box.SelectedItem as ComboBoxItem)?.Tag is PcoServiceType type) PickType(type); };
        return loadingTypes ? Ui.Row(8, box, Loading()) : box;
    }

    private Control PlanMenu()
    {
        string Name(string? title, string? date)
        {
            title = title?.Trim();
            bool titled = !string.IsNullOrEmpty(title) && !title.Equals("(untitled plan)", StringComparison.OrdinalIgnoreCase);
            return titled ? date is null ? title! : $"{title} – {date}" : date ?? "Service Plan";
        }
        var choices = plans.Select(p => (p.Id, Label: Name(p.Title, p.Date is { } d ? planning.Locale.Day(d) : null))).ToList();
        // The saved plan stays in the menu once it's in the past and Planning Center no longer lists it.
        if (planId is not null && plans.All(p => p.Id != planId)) choices.Insert(0, (planId, planTitle is null && planDate is null ? "Saved plan" : Name(planTitle, planDate)));
        var box = Menu("Plan", typeId is not null && !loadingPlans && choices.Count > 0);
        foreach (var (id, label) in choices) box.Items.Add(new ComboBoxItem { Content = label, Tag = id });
        box.SelectedIndex = choices.FindIndex(c => c.Id == planId);
        box.SelectionChanged += (_, _) => { if ((box.SelectedItem as ComboBoxItem)?.Tag is string id) PickPlan(id); };
        return loadingPlans ? Ui.Row(8, box, Loading()) : box;
    }

    private Grid Chips(IReadOnlyList<string> names, HashSet<string> chosen)
    {
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions("*,*"), ColumnSpacing = 8, RowSpacing = 8 };
        for (int i = 0; i < names.Count; i++)
        {
            string name = names[i];
            var chip = Chip(name, chosen.Contains(name), () =>
            {
                if (!chosen.Remove(name)) chosen.Add(name);
                Refresh();
            });
            if (i % 2 == 0) grid.RowDefinitions.Add(new(GridLength.Auto));
            Grid.SetRow(chip, i / 2);
            Grid.SetColumn(chip, i % 2);
            grid.Children.Add(chip);
        }
        return grid;
    }

    /// <summary>A name that's on or off.</summary>
    public static Button Chip(string name, bool on, Action toggle)
    {
        var text = Ui.Text(name, 12.5, 400, on ? Ui.Primary : Ui.Secondary);
        text.TextTrimming = TextTrimming.CharacterEllipsis;
        var chip = Ui.Button(text, toggle, null, 8, on ? new SolidColorBrush(Ui.AccentColor, 0.18) : Ui.White(0.06));
        (chip.HorizontalAlignment, chip.HorizontalContentAlignment, chip.Padding, chip.BorderThickness, chip.BorderBrush) =
            (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(10, 6), new(1), on ? new SolidColorBrush(Ui.AccentColor, 0.6) : Ui.White(0.1));
        AutomationProperties.SetName(chip, name);
        AutomationProperties.SetItemStatus(chip, on ? "Selected" : "");
        return chip;
    }
}
