using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>The sidebar's settings for the Rundown and LIVE modules.</summary>
internal sealed class PlanningCenterCards(DashboardSession session, PlanningCenter planning, Action openTabSettings, Action openSettings, ModuleCards others)
{
    private const SessionChange All = SessionChange.Structure;
    private static readonly (string, string)[] PhotoSources =
        [("localFolder", "Photo folder"), ("planningCenter", "Planning Center"), ("localThenPlanningCenter", "Folder, then Planning Center")];

    private Border? Banner()
    {
        if (!planning.IsSignedIn)
            return Ui.Card("Planning Center login required",
                Ui.Wrapped("Sign in to Planning Center in Settings › Planning Center to set up this module."), Left(Ui.Prominent("Open Settings", openSettings)));
        if (!PlanningCenter.IsConfigured(session.Tab!))
            return Ui.Card("Planning Center tab setup required",
                Ui.Wrapped("Configure a service, plan, and time in Tab Settings before using this Planning Center module."), Left(Ui.Prominent("Open Tab Settings", openTabSettings)));
        return null;
    }

    private static T Left<T>(T control) where T : Control
    {
        control.HorizontalAlignment = HorizontalAlignment.Left;
        return control;
    }

    private static TextBlock Note(string text) => Ui.Wrapped(text, 11);

    public Control[] Rundown(ModuleModel module, Func<Control> photosNote)
    {
        var c = module.Rundown;
        void Change(string name, Action<JsonObject, RundownConfig> change, SessionChange kind = All) =>
            session.Edit("Change Rundown Settings", () => module.EditRundown(change), kind, $"rundown-{name}-{module.Id}");
        void Set(string key, JsonNode value) => Change(key, (json, _) => json[key] = value);
        Grid Toggle(string label, string key, bool on) => Ui.Setting(label, Ui.Switch(label, on, v => Set(key, v)));

        var cards = new List<Control>();
        if (Banner() is { } banner) cards.Add(banner);

        var fields = new WrapPanel { ItemSpacing = 4, LineSpacing = 4 };
        if (c.ShowsSummary)
        {
            var order = c.SummaryOrder;
            for (int i = 0; i < order.Count; i++)
            {
                string field = order[i], title = RundownConfig.SummaryFields.First(f => f.Field == field).Title;
                int at = i;
                bool hidden = c.SummaryHidden.Contains(field);
                var eye = Ui.Glyph(hidden ? Icons.EyeOff : Icons.Eye, hidden ? $"Show {title}" : $"Hide {title}",
                    () => Change("hidden", (_, r) => r.SetSummaryHidden(field, !hidden)));
                eye.Padding = new(2);
                var chip = new Border { Child = Ui.Row(5, Ui.Text(title), eye), Padding = new(6, 5), CornerRadius = new(8), Background = Ui.White(0.06), Opacity = hidden ? 0.45 : 1 };
                fields.Children.Add(Dragging.Item(chip, field, true, (from, onto) => Change("summary", (_, r) => r.MoveSummary(from, r.SummaryOrder.ToList().IndexOf(onto))),
                    ("Move Left", i > 0, () => Change("summary", (_, r) => r.MoveSummary(field, at - 1))),
                    ("Move Right", i < order.Count - 1, () => Change("summary", (_, r) => r.MoveSummary(field, at + 1)))));
            }
        }
        cards.Add(Ui.Card("Display",
            Toggle("Show title", "showHeader", c.ShowsTitle),
            Toggle("Show summary line", "showSummaryLine", c.ShowsSummary),
            c.ShowsSummary ? Ui.Column(6, Ui.Text("Summary line fields", 12, 600, Ui.Secondary), fields, Note("Drag to reorder. Click the eye to hide a field.")) : null,
            Toggle("Show rundown list", "showRundownList", c.ShowsList),
            Note(c.ShowsList ? "Shows the plan's items below the title." : "The tile shows only the title and summary line.")));
        if (!c.ShowsList) return [.. cards];

        cards.Add(Columns(c, Change, Toggle("Item type icons", "showRundownItemTypeIcons", c.ShowsIcons)));

        var smallest = Ui.Row(8);
        var percent = Ui.Text($"{c.MinimumScale * 100:0}%", 12, 400, Ui.Secondary);
        var slider = new Slider { Minimum = 30, Maximum = 100, TickFrequency = 5, IsSnapToTickEnabled = true, Value = c.MinimumScale * 100, Width = 130, MinHeight = 0 };
        AutomationProperties.SetName(slider, "Smallest text");
        slider.ValueChanged += (_, e) =>
        {
            percent.Text = $"{e.NewValue:0}%";
            Change("minimumScale", (json, _) => json["rundownMinimumScale"] = Math.Round(e.NewValue) / 100, SessionChange.Content);
        };
        smallest.Children.Add(slider);
        smallest.Children.Add(percent);
        cards.Add(Ui.Card("Layout",
            Ui.Setting("Rows", Ui.Segments([("comfortable", "Comfortable", ""), ("compact", "Compact", "")], c.Compact ? "compact" : "comfortable", v => Set("rundownRowDensity", v))),
            Ui.Setting("Section headers", Ui.Choice("Section headers", [("fullRow", "Full row"), ("compact", "Compact"), ("hidden", "Hidden")], c.SectionHeaders, v => Set("rundownSectionHeaderStyle", v))),
            Ui.Setting("When items don’t fit", Ui.Choice("When items don’t fit", [("shrink", "Shrink"), ("scroll", "Scroll"), ("startAtCurrent", "Start at current item")], c.Overflow, v => Set("rundownOverflowBehavior", v))),
            c.Overflow == "scroll" ? null : Ui.Setting("Smallest text", smallest),
            Note(c.Overflow switch
            {
                "scroll" => "Text stays full size. Scroll the list in Live mode. With a current item marker, the list keeps the current item in view.",
                "startAtCurrent" => "Items before the current one drop off, so the next items always show. Needs a current item marker; without one the whole rundown shows.",
                _ => "Text shrinks down to the smallest size, then the last items are counted as “+N more”.",
            })));

        if (c.Shows(RundownColumn.Leader))
        {
            bool photos = c.LeaderStyle == "photo" || (!c.LeaderBadges && c.LeaderPhotos);
            cards.Add(Ui.Card("Leader column",
                Ui.Setting("Show", Ui.Choice("Leader shows", [("fullName", "Full name"), ("firstName", "First name"), ("lastName", "Last name"), ("initials", "Initials"), ("photo", "Photo")],
                    c.LeaderStyle, v => Set("rundownLeaderStyle", v))),
                c.LeaderBadges ? null : Toggle("Photo beside name", "rundownLeaderShowsPhotoWithName", c.LeaderPhotos),
                photos ? Ui.Setting("Photos from", Ui.Choice("Photos from", PhotoSources, c.PhotoSource, v => Set("rundownLeaderPhotoSource", v))) : null,
                photos && c.PhotoSource != "planningCenter" ? photosNote() : null,
                Note(c.LeaderStyle switch
                {
                    "firstName" => "Shows each leader's first name.",
                    "lastName" => "Shows each leader's last name.",
                    "initials" => "Shows each leader's initials in a circle.",
                    "photo" => "Shows each leader's photo, or their initials when there's no photo.",
                    _ => "Shows each leader's full name.",
                })));
        }
        if (c.Shows(RundownColumn.Time))
        {
            cards.Add(Ui.Card("Service times column",
                Ui.Setting("Show", Ui.Segments([("time", "Times", ""), ("dots", "Dots", "")], c.Dots ? "dots" : "time", v => Set("rundownServiceTimeCellStyle", v))),
                Note(c.Dots ? "Each service column shows a dot where the item is in that service."
                    + (c.WidthMode(RundownColumn.Time) == "auto" ? "" : " Set Service times to Fit in Columns to narrow each column to its dot, with a short header (“8:30”).")
                    : "Each service column shows the item's start time in that service.")));
        }
        if (c.Shows(RundownColumn.Notes)) cards.Add(Notes(c, RundownRow.Categories(session.Tab!), Change));

        cards.Add(Ui.Card("Current item",
            Ui.Setting("Highlight", Ui.Choice("Highlight", [("off", "Off"), ("pcoLive", "PCO Live"), ("timecode", "Timecode"), ("pcoLiveThenTimecode", "PCO Live, then timecode")], c.Marker, v => Set("rundownNowMarkerSource", v))),
            Note(c.Marker switch
            {
                "pcoLive" => "Highlights the item a Services LIVE controller is on. Nothing is highlighted while nobody runs LIVE.",
                "timecode" => "Highlights the item the timecode falls in. Nothing is highlighted without timecode lock.",
                "pcoLiveThenTimecode" => "Follows Services LIVE while someone runs it, and the timecode otherwise.",
                _ => "No row is highlighted.",
            })));
        if (c.FollowsTimecode)
        {
            JsonObject Timecode()
            {
                JsonObject? found = null;
                module.EditRundown((json, _) =>
                {
                    if (json.Obj("rundownNowMarkerTimecode") is null) json["rundownNowMarkerTimecode"] = ModuleModel.TimecodeDefaults();
                    found = json.Obj("rundownNowMarkerTimecode");
                });
                return found!;
            }
            var starts = Ui.Field("Service starts at", RundownMarker.Text(c.TimecodeOffset), text =>
            {
                if (RundownMarker.Seconds(text) is { } seconds) Change("offset", (json, _) => json["rundownNowMarkerTimecodeOffsetSeconds"] = seconds, SessionChange.Content);
            }, "00:00:00:00");
            cards.Add(Ui.Card("Timecode",
            [
                .. others.TimecodeSourceRows(c.Timecode, "Rundown", module.Id, Timecode),
                Ui.Setting("Timecode is", Ui.Choice("Timecode is", [("timeOfDay", "Time of day"), ("fromServiceStart", "From service start")], c.TimecodeFromStart ? "fromServiceStart" : "timeOfDay", v => Set("rundownNowMarkerTimecodeMode", v))),
                c.TimecodeFromStart ? Ui.Setting("Service starts at", starts) : null,
                Note(c.TimecodeFromStart ? "This timecode is the first item of the first service time; each item follows at its planned offset."
                    : "The timecode is read as a clock and compared with each item's start time in Planning Center, in whichever service time it falls."),
            ]));
        }
        return [.. cards];
    }

    private static Border Columns(RundownConfig c, Action<string, Action<JsonObject, RundownConfig>, SessionChange> change, Control icons)
    {
        var list = Ui.Column(4);
        var order = c.Order;
        for (int i = 0; i < order.Count; i++)
        {
            var column = order[i];
            int at = i;
            bool shown = c.Shows(column);
            var check = new CheckBox { Content = Ui.Text(column.Title, 13, 400, shown ? Ui.Primary : Ui.Secondary), IsChecked = shown, IsEnabled = column != RundownColumn.Item, MinHeight = 0, MinWidth = 0, Padding = new(6, 0, 0, 0) };
            AutomationProperties.SetName(check, $"Show {column.Title}");
            ToolTip.SetTip(check, column == RundownColumn.Item ? "The item column always shows." : shown ? "Hide this column" : "Show this column");
            check.IsCheckedChanged += (_, _) => change("shown", (_, r) => r.SetShown(column, check.IsChecked == true), All);
            var side = Ui.Row(4);
            if (shown)
            {
                side.Children.Add(Ui.Choice($"{column.Title} width", [("fixed", "Fixed"), ("auto", "Fit"), ("fill", "Fill")], c.WidthMode(column), v => change("mode", (_, r) => r.SetWidthMode(column, v), All)));
                bool wraps = c.Wraps(column);
                var wrap = Ui.Button(Ui.Text("Wrap", 11, 400, wraps ? Brushes.White : Ui.Primary), () => change("wrap", (_, r) => r.SetWraps(column, !wraps), All),
                    "Let long text in this column use more lines instead of being cut off.", 5, wraps ? Ui.Accent : Ui.White(0.1));
                AutomationProperties.SetName(wrap, $"Wrap {column.Title}");
                AutomationProperties.SetItemStatus(wrap, wraps ? "On" : "Off");
                wrap.Padding = new(6, 3);
                // Without one, its room keeps the width menus lined up.
                if (!column.Wraps) (wrap.Opacity, wrap.IsHitTestVisible, wrap.Focusable) = (0, false, false);
                side.Children.Add(wrap);
            }
            var row = new Border
            {
                Child = Ui.Split(Ui.Row(6, Ui.Icon(Icons.Separator, 12, Ui.Tertiary), check), side), Padding = new(8, 4), MinHeight = 34, CornerRadius = new(8), Background = Ui.White(shown ? 0.06 : 0.03),
            };
            list.Children.Add(Dragging.Item(row, column, false, (from, onto) => change("order", (_, r) => r.Drop(from, onto), All),
                ("Move Up", i > 0, () => change("order", (_, r) => r.Move(column, at - 1), All)),
                ("Move Down", i < order.Count - 1, () => change("order", (_, r) => r.Move(column, at + 1), All))));
        }
        return Ui.Card("Columns", list, icons,
            c.HasCustomWidths ? Left(Ui.Plain("Reset column widths", () => change("reset", (_, r) => r.ResetWidths(), All))) : null,
            Note("Drag a column to reorder it. Fit sizes a column to its content, Fill gives it the room the others leave, and Fixed keeps the width you drag it to in Edit mode. Wrap lets long text use more lines."));
    }

    private static Border Notes(RundownConfig c, IReadOnlyList<string> categories, Action<string, Action<JsonObject, RundownConfig>, SessionChange> change)
    {
        const string key = "rundownVisibleNoteCategories";
        if (categories.Count == 0) return Ui.Card("Notes column", Note("Refresh the rundown to load available note categories."));
        var chosen = c.NoteCategories;
        var chips = new WrapPanel { ItemSpacing = 6, LineSpacing = 6 };
        foreach (string category in categories)
        {
            chips.Children.Add(TabSettings.Chip(category, chosen?.Contains(category) ?? true, () => change("notes", (json, _) =>
            {
                var now = chosen?.ToHashSet() ?? [.. categories];
                if (!now.Remove(category)) now.Add(category);
                // None chosen shows them all, on the Mac too, so that's saved as no choice.
                if (now.Count == 0) json.Remove(key);
                else json[key] = string.Join(PcoText.Separator, now.Order(StringComparer.CurrentCultureIgnoreCase));
            }, All)));
        }
        return Ui.Card("Notes column", chips,
            chosen is null ? null : Left(Ui.Plain("Show all", () => change("notes", (json, _) => json.Remove(key), All))),
            Note(chosen is null ? "All note categories are visible." : "Only the selected note categories appear in the Notes column."));
    }

    public Control[] Team(ModuleModel module, Func<Control> photosNote, Action openGear)
    {
        const string name = "Change Team Assignments Settings";
        var c = new TeamAssignmentSettings(module.Json.Obj("pcoConfig"));
        void Set(string key, JsonNode? value) => session.Edit(name, () =>
        {
            if (value is null) module.Config("pcoConfig").Remove(key);
            else module.Config("pcoConfig")[key] = value;
        }, All, $"{key}-{module.Id}");
        void Extra(string key, JsonNode value) => session.Edit(name, () => TeamGear.Extras(module.Config("pcoConfig"))[key] = value, All, $"{key}-{module.Id}");
        Grid Toggle(string label, string key, bool on) => Ui.Setting(label, Ui.Switch(label, on, v => Set(key, v)));

        var cards = new List<Control>();
        if (Banner() is { } banner) cards.Add(banner);
        cards.Add(Ui.Card("Display", Toggle("Show title", "showHeader", c.ShowsTitle), Toggle("Show team member status", "showTeamMemberStatus", c.ShowsStatus),
            Toggle("Use simplified status styling", "useStatusStyledAssignmentCards", c.IsSimple), Toggle("Hide declined positions", "hideDeclinedAssignments", c.HidesDeclined)));
        cards.Add(Ui.Card("Layout", Ui.Setting("Sort by", Ui.Choice("Sort by", TeamAssignmentSettings.Sorts, c.Sort, v => Set("teamAssignmentSortMode", v))),
            Ui.Setting("Two columns at", Ui.Row(6, Ui.Number("Two columns at", c.TwoColumnsAt, 1, 50, v => Set("assignmentTwoColumnThreshold", (int)Math.Round(v))), Ui.Text("people", 11, 400, Ui.Secondary)))));
        cards.Add(Ui.Card("Avatars", Ui.Setting("Show person avatars", Ui.Switch("Show person avatars", c.ShowsAvatars, on => Extra("showPersonAvatars", on))),
            c.ShowsAvatars ? Ui.Setting("Photos from", Ui.Choice("Photos from",
                PhotoSources, c.PhotoSource, v => Extra("personPhotoSource", v))) : null,
            c.ShowsAvatars && c.PhotoSource != "planningCenter" ? photosNote() : null));

        var tab = session.Tab!;
        var known = (tab.Json.Obj("pcoTeamPositionsByTeamName")?.Select(p => p.Key) ?? []).Concat(TeamMember.From(tab).Select(m => m.Team)).Concat(c.OwnTeams)
            .Where(t => t.Length > 0).Distinct(StringComparer.CurrentCultureIgnoreCase).Order(StringComparer.CurrentCultureIgnoreCase).ToList();
        if (known.Count > 0)
        {
            var chips = new WrapPanel { ItemSpacing = 6, LineSpacing = 6 };
            var picked = c.OwnTeams;
            foreach (string team in known)
                chips.Children.Add(TabSettings.Chip(team, picked.Any(t => PcoText.Same(t, team)), () =>
                {
                    var now = picked.Where(t => !PcoText.Same(t, team)).ToList();
                    if (now.Count == picked.Count) now.Add(team);
                    Set("teamName", now.Count == 0 ? null : string.Join(PcoText.Separator, now));
                }));
            cards.Add(Ui.Card("Teams", chips, picked.Count > 0 ? Left(Ui.Plain("Use the tab's teams", () => Set("teamName", null))) : null,
                Note(picked.Count == 0 ? "Follows the teams chosen in Tab Settings. Pick some to choose for this tile alone." : "Only the picked teams show on this tile.")));
        }
        var members = TeamMember.From(tab);
        if (members.Count > 0)
        {
            var (people, withGear, clashes) = TeamGear.Coverage(members, c.Extras);
            var summary = Ui.Row(4, Ui.Text($"{withGear} of {people} {(people == 1 ? "person has" : "people have")} gear", 11, 400, Ui.Secondary));
            if (clashes > 0) summary.Children.Add(Ui.Text($"· {clashes} {(clashes == 1 ? "clash" : "clashes")}", 11, 400, Ui.Orange));
            var open = Ui.Button(Ui.Split(Ui.Row(8, Ui.Icon(Icons.Mic, 15, Ui.Secondary), Ui.Column(2, Ui.Text("Edit gear…"), summary)), Ui.Icon(Icons.ChevronRight, 14, Ui.Secondary)), openGear);
            (open.HorizontalAlignment, open.HorizontalContentAlignment, open.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(4));
            AutomationProperties.SetName(open, "Edit gear");
            cards.Add(Ui.Card("Gear", open, Note("Set gear by position, then change it for anyone who needs something different.")));
        }
        return [.. cards];
    }

    public Control[] Live(ModuleModel module)
    {
        var s = module.Settings;
        void Set(string key, JsonNode value) => session.Edit("Change LIVE Settings", () => s[key] = value, All, $"{key}-{module.Id}");
        Grid Toggle(string label, string key, bool usual) => Ui.Setting(label, Ui.Switch(label, s.Bool(key) ?? usual, v => Set(key, v)));

        var tab = session.Tab!.Json;
        string plan = string.Join(" · ", new[] { tab.Str("serviceTypeName"), tab.Str("planTitle") ?? tab.Str("planDateLabel") }.Where(t => !string.IsNullOrWhiteSpace(t)));
        string mode = s.Str("countdownMode") ?? "fullItemLength";
        int warn = s.Int("warningSeconds") ?? 30, every = s.Int("updateIntervalSeconds") ?? PcoLiveStatus.Usual;
        var warnings = new[] { 0, 10, 15, 30, 60, 120 }.Append(warn).Distinct().Order()
            .Select(w => (w, w == 0 ? "Off" : $"{w / 60}:{w % 60:00} before the end")).ToList();
        var checks = new[] { 2, 3, 5, 10 }.Append(every).Distinct().Order().Select(n => (n, $"{n} seconds")).ToList();

        var cards = new List<Control>();
        if (Banner() is { } banner) cards.Add(banner);
        cards.Add(Ui.Card("Plan", Ui.Wrapped(tab.Str("planID") is null || plan.Length == 0 ? "No plan chosen. Choose one in Tab Settings." : plan, 13, Ui.Primary),
            Note("Follows the tab’s plan in Planning Center LIVE using your Planning Center sign-in. Relay only follows LIVE; run it from Planning Center.")));
        cards.Add(Ui.Card("Countdown",
            Ui.Setting("Count down to", Ui.Choice("Count down to",
                [("fullItemLength", "Full item length"), ("endItemOnTime", "End item on time"), ("endServiceOnTime", "End service on time")], mode, v => Set("countdownMode", v))),
            Ui.Setting("Warn", Ui.Choice("Warn", warnings, warn, v => Set("warningSeconds", v))),
            Note(mode switch
            {
                "endItemOnTime" => "Until the item’s planned end time in this service, so it stays in step with the plan.",
                "endServiceOnTime" => "What’s left for this item if the service is to end on time, given the items still to come.",
                _ => "The item’s whole planned length from when it started, even if the service is running long.",
            })));
        cards.Add(Ui.Card("Show", Toggle("Next item", "showsNext", true), Toggle("Service clock", "showsServiceClock", true),
            Toggle("Who’s running LIVE", "showsController", true), Toggle("Item description", "showsItemDetail", false),
            Note("Short tiles leave out the description, then the service clock, then the next item.")));
        cards.Add(Ui.Card("Updates", Ui.Setting("Check LIVE every", Ui.Choice("Check LIVE every", checks, every, v => Set("updateIntervalSeconds", v))),
            Note("A new item shows within this time; the countdown itself ticks every second. Every tile on this computer shares one check per plan, and Relay slows down if Planning Center asks it to.")));
        return [.. cards];
    }
}
