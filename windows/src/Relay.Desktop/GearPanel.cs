using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>Where mics, in-ears and other gear are given to positions and people. Nothing changes until Save.</summary>
public sealed class GearPanel : UserControl
{
    private static readonly IBrush Orange = new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A)).ToImmutable();

    private readonly GearDraft draft;
    private readonly IReadOnlyList<TeamMember> members;
    private readonly IReadOnlyList<(string Team, string Position)> catalog;
    private readonly IReadOnlyList<GearType> types;
    private readonly IReadOnlyList<GearChannel> channels;
    private readonly Func<TeamMember, Bitmap?> photo;
    private readonly ContentControl header = new(), filters = new();
    private readonly ScrollViewer list = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly Button clear;
    private readonly TextBox search;
    private bool defaults, showsUnscheduled;
    private string query = "";
    private string? team, filter;

    // Worked out again on every change.
    private IReadOnlyDictionary<string, IReadOnlyList<(string Person, string Name)>> holders = null!;
    private IReadOnlyDictionary<string, IReadOnlyDictionary<string, string>> clashes = null!;
    private List<string> always = [];

    /// <param name="save">Runs with the edited gear, or null when nothing should change.</param>
    public GearPanel(JsonObject? extras, TabModel tab, RosterModel? equipment, IReadOnlyList<GearChannel> channels, Func<TeamMember, Bitmap?> photo, Action<JsonObject?> save)
    {
        (draft, members, types, this.channels, this.photo) = (new(extras), TeamMember.From(tab), GearType.All(equipment), channels, photo);
        // Positions people hold count even when the list of teams hasn't loaded.
        catalog = [.. (tab.Json.Obj("pcoTeamPositionsByTeamName") ?? []).SelectMany(p => (p.Value as JsonArray ?? []).Select(n => (Team(p.Key), n is JsonValue v && v.TryGetValue(out string? name) ? name.Trim() : "")))
            .Concat(members.Select(m => (Team(m.Team), m.Position))).Where(p => p.Item2.Length > 0).DistinctBy(p => (p.Item1, TeamGear.Normal(p.Item2)))];
        (Width, Height, Focusable) = (860, 700, true);

        clear = Ui.Plain("Clear All", () => { draft.Clear(); Refresh(); }, Ui.Red);
        ToolTip.SetTip(clear, "Removes every position default and every person's gear. Cancel undoes it.");
        clear.HorizontalAlignment = HorizontalAlignment.Left;
        search = Ui.Field("Search gear", "", text => { query = text.Trim(); Refresh(); });
        (search.Width, search.VerticalAlignment) = (220, VerticalAlignment.Center);
        var bottom = Ui.Column(12, Ui.Divider(), Ui.Split(clear, Ui.Row(8, Ui.Plain("Cancel", () => save(null)), Ui.Prominent("Save", () => save(draft.Finished())))));
        bottom.Margin = new(0, 12, 0, 0);
        DockPanel.SetDock(bottom, Dock.Bottom);
        var top = Ui.Column(12, header, Ui.Row(8, search, filters));
        top.Margin = new(0, 0, 0, 6);
        DockPanel.SetDock(top, Dock.Top);
        Content = new Border
        {
            CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), Padding = new(18),
            Child = new DockPanel { Children = { top, bottom, list } },
        };
        Refresh();
    }

    private static string Team(string name) => name.Trim() is { Length: > 0 } team ? team : "Unassigned Team";
    private static string First(TeamMember m) => m.Person.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? m.Person;
    private static bool Has(string text, string part) => text.Contains(part, StringComparison.CurrentCultureIgnoreCase);

    private void Refresh()
    {
        holders = TeamGear.Holders(members, draft.Extras);
        clashes = TeamGear.Clashes(members, draft.Extras);
        always = [];
        if (channels.Any(c => !c.IsIem) || draft.Uses(GearItem.Mic)) always.Add(GearItem.Mic);
        if (channels.Any(c => c.IsIem) || draft.Uses(GearItem.Iem)) always.Add(GearItem.Iem);
        clear.IsEnabled = draft.HasGear;
        search.PlaceholderText = defaults ? "Search positions" : "Search people or positions";
        header.Content = Header();
        filters.Content = Filters();
        var offset = list.Offset;
        var rows = defaults ? Positions() : People();
        rows.Margin = new(0, 0, 12, 8);
        list.Content = rows;
        list.Offset = offset;
    }

    private StackPanel Header()
    {
        int people = members.Select(m => m.Key).Distinct().Count();
        int With(string type) => members.Where(m => TeamGear.For(draft.Extras, m).Any(g => g.Type == type)).Select(m => m.Key).Distinct().Count();
        var parts = new List<string> { $"{people} {(people == 1 ? "person" : "people")}" };
        if (always.Contains(GearItem.Mic)) parts.Add(With(GearItem.Mic) is 1 ? "1 mic" : $"{With(GearItem.Mic)} mics");
        if (always.Contains(GearItem.Iem)) parts.Add(With(GearItem.Iem) is 1 ? "1 IEM" : $"{With(GearItem.Iem)} IEMs");
        var line = Ui.Row(10, Ui.Text("Gear", 17, 700), Ui.Text(string.Join(" · ", parts), 13, 400, Ui.Secondary));
        if (clashes.Count > 0) line.Children.Add(Ui.Text($"· {clashes.Count} {(clashes.Count == 1 ? "clash" : "clashes")}", 13, 400, Orange));
        var view = Ui.Segments([(false, "People", ""), (true, "Position Defaults", "")], defaults, picked => { defaults = picked; list.Offset = default; Refresh(); });
        view.HorizontalAlignment = HorizontalAlignment.Left;
        return Ui.Column(12, line, view);
    }

    private StackPanel Filters()
    {
        var row = Ui.Row(8);
        var teams = catalog.Select(c => c.Team).Concat(members.Select(m => Team(m.Team))).Distinct().Order(StringComparer.CurrentCultureIgnoreCase).ToList();
        if (teams.Count > 1) row.Children.Add(Ui.Choice("Team", [("", "All Teams"), .. teams.Select(t => (t, t))], team ?? "", picked => { team = picked.Length > 0 ? picked : null; Refresh(); }));
        if (defaults) return row;
        void Chip(string kind, string title, int count, IBrush tint)
        {
            bool on = filter == kind;
            if (count == 0 && !on) return;
            var chip = Ui.Button(Ui.Text($"{title} ({count})", 12.5, 600, on ? Brushes.White : tint), () => { filter = on ? null : kind; Refresh(); }, null, 8, on ? Ui.Accent : Ui.White(0.06));
            chip.Padding = new(10, 6);
            AutomationProperties.SetItemStatus(chip, on ? "Selected" : "");
            row.Children.Add(chip);
        }
        var found = Found().ToList();
        Chip("noGear", "No Gear", found.Count(HasNone), Ui.Primary);
        Chip("clashes", "Clashes", found.Count(Clashing), Orange);
        return row;
    }

    private bool HasNone(TeamMember m) => TeamGear.For(draft.Extras, m).All(g => g.Type == GearItem.Notes);
    private bool Clashing(TeamMember m) => clashes.Values.Any(c => c.ContainsKey(m.Key));

    private IEnumerable<TeamMember> Found() => members.Where(m => (team is null || Team(m.Team) == team) && (query.Length == 0 || Has(m.Person, query) || Has(m.Position, query) || Has(Team(m.Team), query)));

    private static TextBlock Section(string title)
    {
        var text = Ui.Text(title.ToUpper(System.Globalization.CultureInfo.CurrentCulture), 11, 600, Ui.Secondary);
        text.Margin = new(0, 14, 0, 4);
        return text;
    }

    private static TextBlock Nothing(string text)
    {
        var line = Ui.Text(text, 13, 400, Ui.Secondary);
        (line.HorizontalAlignment, line.Margin) = (HorizontalAlignment.Center, new(0, 40));
        return line;
    }

    // Lists

    private StackPanel People()
    {
        var rows = Ui.Column(0);
        var order = StringComparer.CurrentCultureIgnoreCase;
        var shown = Found().Where(m => filter switch { "noGear" => HasNone(m), "clashes" => Clashing(m), _ => true }).ToList();
        if (shown.Count == 0) rows.Children.Add(Nothing(filter is null ? "No one matches your search." : "No one matches this filter."));
        foreach (var group in shown.GroupBy(m => Team(m.Team)).OrderBy(g => g.Key, order))
        {
            rows.Children.Add(Section(group.Key));
            foreach (var m in group.OrderBy(m => m.Position, order).ThenBy(m => m.Person, order))
                rows.Children.Add(Row(Ui.Row(10, PeoplePhotos.Circle(m.Person, 30, photo(m), Ui.White(0.2)), Names(m.Person, m.Position)), draft.For(m, types, always).Select(b => Box(m, b)),
                    AddMenu([.. draft.For(m, types, always).Select(b => b.Type.Id)], m.Key, $"Add gear for {m.Person}", (type, item) => draft.SetPerson(m, type, null, item))));
        }
        return rows;
    }

    private StackPanel Positions()
    {
        var rows = Ui.Column(0);
        var order = StringComparer.CurrentCultureIgnoreCase;
        var shown = catalog.Where(c => (team is null || c.Team == team) && (query.Length == 0 || Has(c.Position, query))).ToList();
        if (shown.Count == 0) rows.Children.Add(Nothing("No positions match your search."));
        int People(string position) => members.Where(m => TeamGear.Normal(m.Position) == TeamGear.Normal(position)).Select(m => m.Key).Distinct().Count();
        foreach (var group in shown.GroupBy(c => c.Team).OrderBy(g => g.Key, order))
        {
            rows.Children.Add(Section(group.Key));
            var positions = group.Select(c => (c.Position, Count: People(c.Position))).OrderBy(p => p.Position, order).ToList();
            foreach (var (position, count) in positions.Where(p => p.Count > 0)) rows.Children.Add(Position(position, count));
            var idle = positions.Where(p => p.Count == 0).ToList();
            if (idle.Count == 0) continue;
            bool open = showsUnscheduled || query.Length > 0;
            if (query.Length == 0)
            {
                var more = Ui.Button(Ui.Row(6, Ui.Icon(open ? Icons.ChevronDown : Icons.ChevronRight, 12, Ui.Secondary), Ui.Text($"Not scheduled this plan ({idle.Count})", 12.5, 600, Ui.Secondary)),
                    () => { showsUnscheduled = !showsUnscheduled; Refresh(); });
                (more.HorizontalAlignment, more.Padding) = (HorizontalAlignment.Left, new(0, 6));
                rows.Children.Add(more);
            }
            if (open) foreach (var (position, _) in idle) rows.Children.Add(Position(position, 0));
        }
        return rows;
    }

    private Border Position(string position, int count)
    {
        var boxes = draft.For(position, types, always);
        return Row(Names(position, count switch { 0 => "Nobody this plan", 1 => "1 person this plan", _ => $"{count} people this plan" }), boxes.Select(b => Box(position, b)),
            AddMenu([.. boxes.Select(b => b.Type.Id)], null, $"Add gear for {position}", (type, item) => draft.SetPosition(position, type, null, item)));
    }

    private static StackPanel Names(string name, string detail)
    {
        var (first, second) = (Ui.Text(name, 13.5, 600), Ui.Text(detail, 11.5, 400, Ui.Secondary));
        (first.TextTrimming, second.TextTrimming, first.MaxWidth, second.MaxWidth) = (TextTrimming.CharacterEllipsis, TextTrimming.CharacterEllipsis, 160, 160);
        (first.HorizontalAlignment, second.HorizontalAlignment) = (HorizontalAlignment.Left, HorizontalAlignment.Left);
        var column = Ui.Column(1, first, second);
        column.VerticalAlignment = VerticalAlignment.Center;
        return column;
    }

    private static Border Row(Control who, IEnumerable<Control> boxes, Control? add)
    {
        var flow = new WrapPanel { ItemSpacing = 6, LineSpacing = 6, VerticalAlignment = VerticalAlignment.Center };
        flow.Children.AddRange(boxes);
        if (add is not null) flow.Children.Add(add);
        var grid = new Grid { ColumnDefinitions = new("200,*"), ColumnSpacing = 12, Children = { who, flow } };
        who.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(flow, 1);
        return new() { Child = grid, Padding = new(0, 7), BorderBrush = Ui.White(0.08), BorderThickness = new(0, 1, 0, 0) };
    }

    // Boxes

    private enum Look { Usual, Own, Empty, TurnedOff, Warning }

    private string Value(GearItem item)
    {
        if (item.Wireless is not { } w) return item.Shown(_ => null).Text;
        if (channels.FirstOrDefault(c => c.Is(w)) is { } channel) return channel.Label;
        return w.Str("channelName")?.Trim() is { Length: > 0 } name ? name : $"{w.Str("deviceName") ?? "Receiver"} CH {w.Int("channelIndex")}";
    }

    private bool IsMissing(GearItem? item) => item?.Wireless is { } w && !channels.Any(c => c.Is(w));

    private Control Box(TeamMember m, GearBox box)
    {
        string first = First(m), title = box.Type.Short, type = box.Type.Id;
        if (box.Type.Source == GearSource.Text)
        {
            bool usual = box is { Kind: GearBoxKind.Gear, Own: false } or { Kind: GearBoxKind.TurnedOff };
            string said = box.Item is null ? "" : Value(box.Item);
            return TextBox($"{title} for {m.Person}", title, box.Own && box.Kind == GearBoxKind.Gear ? said : "", usual ? said : box.Type.Hint,
                usual ? $"{m.Position} default · type to change" : $"Set for {first}", usual ? Look.Usual : Look.Own, text => draft.SetPersonText(m, type, text));
        }

        var (value, caption, look) = ("Choose…", "No default", Look.Empty);
        if (box is { Kind: GearBoxKind.TurnedOff, Item: { } hidden }) (value, caption, look) = (Value(hidden), $"None for {first}", Look.TurnedOff);
        else if (box.Item is { } item)
        {
            var others = item.Key is { } key && clashes.TryGetValue(key, out var people) && people.ContainsKey(m.Key) ? people.Where(p => p.Key != m.Key).Select(p => p.Value).ToList() : [];
            (value, caption, look) = others.Count > 0 ? (Value(item), $"Also {string.Join(", ", others)}", Look.Warning)
                : IsMissing(item) ? (Value(item), "Receiver missing", Look.Warning)
                : !box.Own ? (Value(item), $"{m.Position} default", Look.Usual)
                : (Value(item), $"Set for {first}{(box.Usual is { } replaced ? $" · replaces {Value(replaced)}" : "")}", Look.Own);
        }
        string? own = box is { Own: true, Item: { } mine } ? mine.Json.Str("id") : null;
        return MenuBox($"{title} for {m.Person}", title, value, caption, look, menu =>
        {
            Choices(menu, box.Type, box.Kind == GearBoxKind.Gear ? box.Item?.Key : null, m.Key, picked => draft.SetPerson(m, type, own, picked));
            var extra = new List<MenuItem>();
            if (own is not null || box.Kind == GearBoxKind.TurnedOff)
                extra.Add(Item($"Use {m.Position} Default", box.Usual is { } usual ? Value(usual) : $"{m.Position} has no default {(title == "IEM" ? title : title.ToLowerInvariant())}", () => draft.UsePosition(m, type)));
            if (box.Usual is not null)
            {
                if (box.Kind != GearBoxKind.TurnedOff) extra.Add(Item($"No {title} for {first}", null, () => draft.TurnOff(m, type)));
            }
            else if (own is not null) extra.Add(Item($"Remove {title} for {first}", null, () => draft.UsePosition(m, type)));
            if (extra.Count > 0) menu.Add(new Separator());
            foreach (var line in extra) menu.Add(line);
        });
    }

    private Control Box(string position, GearBox box)
    {
        string title = box.Type.Short, type = box.Type.Id;
        if (box.Type.Source == GearSource.Text)
            return TextBox($"{title} for {position}", title, box.Kind == GearBoxKind.Gear ? Value(box.Item!) : "", box.Type.Hint, $"Everyone in {position}", Look.Own, text => draft.SetPositionText(position, type, text));
        string? id = box.Item?.Json.Str("id");
        var (value, caption, look) = box.Item is not { } item ? ("Choose…", "No default", Look.Empty)
            : IsMissing(item) ? (Value(item), "Receiver missing", Look.Warning)
            : (Value(item), item.Wireless?.Str("deviceName") ?? (item.IsRoster ? item.Title : ""), Look.Own);
        return MenuBox($"{title} for {position}", title, value, caption, look, menu =>
        {
            Choices(menu, box.Type, box.Item?.Key, null, picked => draft.SetPosition(position, type, id, picked));
            if (id is null) return;
            menu.Add(new Separator());
            menu.Add(Item($"No Default {title}", null, () => draft.RemovePosition(position, id)));
        });
    }

    private static Panel Chrome(Look look, Control content)
    {
        var fill = look switch
        {
            Look.Usual => Ui.White(0.05), Look.Own => new SolidColorBrush(Ui.AccentColor, 0.16), Look.TurnedOff => Ui.White(0.03),
            Look.Warning => new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A), 0.13), _ => Brushes.Transparent,
        };
        var back = new Rectangle { RadiusX = 8, RadiusY = 8, Fill = fill, StrokeThickness = 1 };
        if (look == Look.Empty) (back.Stroke, back.StrokeDashArray) = (Ui.White(0.2), [4, 3]);
        if (look == Look.Warning) back.Stroke = new SolidColorBrush(Color.FromRgb(0xFF, 0x9F, 0x0A), 0.45);
        content.Margin = new(9, 5);
        return new Panel { MinWidth = 128, MaxWidth = 230, MinHeight = 44, Children = { back, content } };
    }

    private static TextBlock Caption(string text, Look look)
    {
        var caption = Ui.Text(text, 10.5, 400, look switch { Look.Own => Ui.Accent, Look.Warning => Orange, _ => Ui.Secondary });
        caption.TextTrimming = TextTrimming.CharacterEllipsis;
        return caption;
    }

    private Button MenuBox(string name, string title, string value, string caption, Look look, Action<ItemCollection> fill)
    {
        var shown = Ui.Text(value, 13, look is Look.Own or Look.Warning ? 600 : 400,
            look switch { Look.Usual => Ui.Secondary, Look.Empty or Look.TurnedOff => Ui.White(0.48), Look.Warning when caption == "Receiver missing" => Orange, _ => Ui.Primary });
        shown.TextTrimming = TextTrimming.CharacterEllipsis;
        if (look == Look.TurnedOff) shown.TextDecorations = TextDecorations.Strikethrough;
        var lines = Ui.Column(1, Ui.Text(title.ToUpper(System.Globalization.CultureInfo.CurrentCulture), 10, 600, Ui.Tertiary), shown, Caption(caption, look));
        var button = Ui.Button(Chrome(look, lines), () => { });
        (button.Padding, button.HorizontalContentAlignment) = (new(0), HorizontalAlignment.Stretch);
        var menu = new MenuFlyout();
        menu.Opening += (_, _) => { menu.Items.Clear(); fill(menu.Items); };
        button.Flyout = menu;
        AutomationProperties.SetName(button, name);
        AutomationProperties.SetItemStatus(button, $"{value}. {caption}");
        return button;
    }

    private static Panel TextBox(string name, string title, string text, string hint, string caption, Look look, Action<string> changed)
    {
        // Typing only changes the draft, so the field stays where it is.
        var field = Ui.Field(name, text, changed, hint);
        field.Width = 190;
        return Chrome(look, Ui.Column(2, Ui.Text(title.ToUpper(System.Globalization.CultureInfo.CurrentCulture), 10, 600, Ui.Tertiary), field, Caption(caption, look)));
    }

    // Menus

    private MenuItem Item(string title, string? detail, Action change, bool picked = false)
    {
        var lines = Ui.Column(0, Ui.Text(title));
        if (detail is { Length: > 0 }) lines.Children.Add(Ui.Text(detail, 11, 400, Ui.Secondary));
        var item = new MenuItem { Header = lines, Icon = picked ? Ui.Icon(Icons.Check, 13) : null };
        AutomationProperties.SetName(item, title);
        item.Click += (_, _) => { change(); Refresh(); };
        return item;
    }

    private static MenuItem Heading(string text) => new() { Header = Ui.Text(text, 11, 600, Ui.Secondary), IsEnabled = false };

    /// <summary>The channels by receiver, or the values of a roster column, and who has each one already.</summary>
    private void Choices(ItemCollection menu, GearType type, string? chosen, string? person, Action<JsonObject> pick)
    {
        void Choice(string title, JsonObject item)
        {
            string? key = new GearItem(new JsonObject { ["itemRef"] = item.DeepClone() }).Key;
            bool on = key is not null && key == chosen;
            var others = key is null ? [] : holders.GetValueOrDefault(key, []).Where(h => h.Person != person).Select(h => h.Name).ToList();
            menu.Add(Item(title, others.Count > 0 ? (on ? "Also " : "") + string.Join(", ", others) : null, () => pick(item), on));
        }
        if (type.Source == GearSource.Roster)
        {
            menu.Add(Heading(type.Choices.Count > 0 ? type.Title : "No values in the equipment roster"));
            foreach (var (name, item) in type.Choices) Choice(name, item);
            return;
        }
        var mine = channels.Where(c => c.IsIem == (type.Source == GearSource.Iem)).ToList();
        if (mine.Count == 0) menu.Add(Heading(type.Source == GearSource.Iem ? "No IEM transmitters set up" : "No wireless mic receivers set up"));
        foreach (var device in mine.GroupBy(c => c.DeviceId))
        {
            menu.Add(Heading(device.First().Device));
            foreach (var channel in device) Choice(channel.Name is { Length: > 0 } name ? name : $"CH {channel.Channel}", channel.Item());
        }
    }

    private Button? AddMenu(IReadOnlyList<string> present, string? person, string name, Action<string, JsonObject?> add)
    {
        var missing = types.Where(t => !present.Contains(t.Id)).ToList();
        if (missing.Count == 0) return null;
        var button = Ui.Button(Ui.Icon(Icons.Plus, 14, Ui.Secondary), () => { }, "Add gear", 8, Ui.White(0.06));
        (button.Width, button.Height, button.Padding, button.VerticalAlignment, button.HorizontalContentAlignment) = (30, 30, new(0), VerticalAlignment.Center, HorizontalAlignment.Center);
        AutomationProperties.SetName(button, name);
        var menu = new MenuFlyout();
        foreach (var type in missing)
        {
            if (type.Source == GearSource.Text)
            {
                menu.Items.Add(Item(type.Title, null, () => add(type.Id, null)));
                continue;
            }
            var inside = new MenuItem { Header = type.Title };
            Choices(inside.Items, type, null, person, item => add(type.Id, item));
            menu.Items.Add(inside);
        }
        button.Flyout = menu;
        return button;
    }
}
