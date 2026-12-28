using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input.Platform;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.SharedValues;

using ValueType = Relay.Core.SharedValues.ValueType;

namespace Relay.Desktop;

/// <summary>The Variables window: every live value, by where it comes from. Clicking one copies its token, or gives it to whoever asked.</summary>
public sealed class VariablesPanel : UserControl
{
    private static readonly Dictionary<string, string> icons = new()
    {
        [""] = Icons.Grid, ["syncedData"] = Icons.Refresh, ["computers"] = Icons.Monitor, ["clock"] = Icons.Clock, ["integrations"] = Icons.Tools, ["planningCenter"] = Icons.Calendar, ["consoles"] = Icons.Sliders,
        ["proPresenter"] = Icons.PlaySquare, ["transcription"] = Icons.Captions, ["rosters"] = Icons.Table, ["wireless"] = Icons.Wireless, ["osc"] = Icons.Wave,
        ["automation"] = NodeIcons.Bolt, ["computed"] = NodeIcons.Equal, ["manual"] = Icons.Pencil,
    };

    private readonly ModuleContext context;
    private readonly SharedValueStore store;
    private readonly ValueGroups groups;
    private readonly Action<SharedValue>? pick;
    private readonly HashSet<string> open = [];
    private readonly StackPanel side = Ui.Column(2), list = Ui.Column(8);
    private readonly TextBlock heading = Ui.Text("All Variables", 17, 700), copied = Ui.Text("", 12, 500, Ui.Secondary);
    private readonly Panel over = new();
    private readonly List<Action> live = [];
    private string category = "", query = "", part = "", listed = "";
    private int ticks;

    /// <param name="pick">Gets the variable that's clicked. Null copies its token instead.</param>
    public VariablesPanel(ModuleContext context, Action<SharedValue>? pick, Action close)
    {
        (this.context, store, this.pick, Width, Height, Focusable) = (context, context.Values.Store, pick, 960, 700, true);
        var tiles = context.Automations.Session.File?.Tabs.SelectMany(t => t.Tiles.SelectMany(tile => tile.Modules.Select(m => (Id: ValueCatalog.Key(m.Id), Name: tile.Modules.Count == 1 ? tile.Name : null, Tab: t.Name))))
            .DistinctBy(t => t.Id).ToDictionary(t => t.Id, t => (t.Name is { Length: > 0 } name ? name : null, t.Tab)) ?? [];
        var devices = context.Gear.Connections;
        groups = new(id => devices.Device(id)?.Name, (id, channel) => devices.Device(id) is { } device ? context.Gear.HeardName(device, channel) ?? device.ChannelName(channel) : null,
            id => context.Automations.Session.File?.Tabs.FirstOrDefault(t => Json.SameId(t.Id, id))?.Name, id => tiles.TryGetValue(ValueCatalog.Key(id), out var tile) ? tile : null);

        var search = Ui.Field("Search variables", "", v => { query = v; Refresh(); }, "Search variables");
        search.Margin = new(0, 0, 0, 10);
        DockPanel.SetDock(search, Dock.Top);
        var left = new Border
        {
            Width = 250, Padding = new(14), BorderBrush = Ui.Hairline, BorderThickness = new(0, 0, 1, 0), Background = Ui.White(0.03),
            Child = new DockPanel { Children = { search, new ScrollViewer { Content = side, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled } } },
        };
        DockPanel.SetDock(left, Dock.Left);

        var more = Ui.Glyph(Icons.More, "More options", () => { }, null, 16);
        Ui.OpensMenu(more, menu => menu.Items.Add(Item("Remove Stale Variables…", RemoveStale)));
        var top = Ui.Split(heading, Ui.Row(8, copied, Ui.Plain("New Variable", New), more, Ui.Prominent("Done", close)));
        top.Margin = new(18, 14, 18, 10);
        DockPanel.SetDock(top, Dock.Top);
        var hint = Ui.Wrapped(pick is null ? "Click a variable to copy its token. Paste it into a Text tile or an automation." : "Click a variable to use it.", 11);
        hint.Margin = new(18, 0, 18, 10);
        DockPanel.SetDock(hint, Dock.Top);
        list.Margin = new(18, 0, 18, 18);
        var right = new DockPanel { Children = { top, hint, new ScrollViewer { Content = list, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled } } };
        Content = new Border
        {
            CornerRadius = new(14), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1), ClipToBounds = true,
            Child = new Panel { Children = { new DockPanel { Children = { left, right } }, over } },
        };
        context.Values.Update();
        Refresh();
    }

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        context.Tick += OnTick;
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        context.Tick -= OnTick;
        base.OnDetachedFromVisualTree(e);
    }

    private void OnTick()
    {
        if (++ticks % 5 != 0) return;
        // New variables draw the list again. A new value only changes its own row.
        if (Listed() != listed) Refresh();
        else foreach (var update in live) update();
    }

    private string Listed() => $"{store.Membership}|{string.Join('|', store.AllLinked().Select(v => v.Name))}|{string.Join('|', store.RecentOsc.Select(o => o.Address))}|{string.Join('|', store.RecentTriggers.Select(t => t.TriggerId + t.Field))}";

    private void Refresh()
    {
        listed = Listed();
        live.Clear();
        var found = store.Values.Concat(store.AllLinked()).Where(v => groups.Matches(v, query)).GroupBy(ValueGroups.Category).ToDictionary(g => g.Key, g => g.ToList());
        side.Children.Clear();
        side.Children.Add(Place("", "All Variables", found.Values.Sum(v => v.Count)));
        var label = Ui.Text("Categories", 11, 600, Ui.Secondary);
        label.Margin = new(8, 10, 0, 2);
        side.Children.Add(label);
        foreach (var (id, title) in ValueGroups.Categories)
            if (found.ContainsKey(id) || id == category || id == "osc" && store.RecentOsc.Count > 0 || id == "automation" && store.RecentTriggers.Count > 0) side.Children.Add(Place(id, title, found.GetValueOrDefault(id)?.Count ?? 0));

        heading.Text = category.Length == 0 ? "All Variables" : ValueGroups.Categories.First(c => c.Id == category).Title;
        list.Children.Clear();
        if (category == "planningCenter")
            list.Children.Add(Ui.Segments([("", "All", "Everything"), ("Plan Details", "Plan", "Plan details"), ("Rundown Items", "Rundown", "Rundown items"), ("Team Assignments", "Teams", "Team assignments")],
                part, v => { part = v; Refresh(); }));
        foreach (var (id, title) in ValueGroups.Categories.Where(c => category.Length == 0 || c.Id == category))
        {
            var rows = new List<Control>();
            if (found.TryGetValue(id, out var some))
                foreach (var group in groups.In(id, some)) rows.AddRange(group.Title.Length == 0 ? group.Rows.Select(r => Row(r, false)) : [Group(group, 0)]);
            if (id == "osc") rows.AddRange(store.RecentOsc.Where(o => Has(o.Address) && !store.Values.Any(v => v.Binding is ValueBinding.Osc b && b.Address == o.Address))
                .Select(o => Recent(o.Address, $"Recent OSC • {o.Payload.Display}", Icons.Wave, () => store.Suggest($"osc_{o.Address}", new ValueBinding.Osc(o.Address, o.Payload.Type), o.Payload, o.At))));
            if (id == "automation") rows.AddRange(store.RecentTriggers.Where(t => Has(t.Field) && !store.Values.Any(v => v.Binding is ValueBinding.Trigger b && b.TriggerId == t.TriggerId && b.Field == t.Field))
                .Select(t => Recent($"Trigger {t.TriggerId[..Math.Min(8, t.TriggerId.Length)]} • {t.Field}", $"Recent automation • {t.Payload.Display}", NodeIcons.Bolt,
                    () => store.Suggest($"trigger_{t.TriggerId[..Math.Min(8, t.TriggerId.Length)]}_{t.Field}", new ValueBinding.Trigger(t.TriggerId, t.Field, t.Payload.Type), t.Payload, t.At))));
            if (rows.Count == 0) continue;
            if (category.Length == 0) list.Children.Add(Ui.Text(title, 12, 600, Ui.Secondary));
            list.Children.AddRange(rows);
        }
        if (list.Children.Count == 0 || category == "planningCenter" && list.Children.Count == 1)
        {
            var none = Ui.Column(6, Ui.Text("No Variables", 17, 700), Ui.Text("Try another search or choose a different category.", 13, 400, Ui.Secondary));
            foreach (var line in none.Children) line.HorizontalAlignment = HorizontalAlignment.Center;
            none.Margin = new(0, 120, 0, 0);
            list.Children.Add(none);
        }

        bool Has(string text) => query.Trim().Length == 0 || text.Contains(query.Trim(), StringComparison.OrdinalIgnoreCase);
    }

    private Button Place(string id, string title, int count)
    {
        bool on = id == category;
        var row = Ui.Button(Ui.Split(Ui.Row(8, Ui.Icon(icons[id], 13, on ? Brushes.White : Ui.Secondary), Ui.Text(title, 13, 400, on ? Brushes.White : Ui.Primary)),
            Ui.Text(count.ToString(CultureInfo.CurrentCulture), 11, 400, on ? Brushes.White : Ui.Secondary)), () => { category = id; Refresh(); }, null, 6, on ? Ui.Accent : null);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(8, 6));
        AutomationProperties.SetName(row, title);
        AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
        return row;
    }

    private StackPanel Group(ValueGroup group, int depth)
    {
        // A search opens what it finds, unless that's a great many.
        bool isOpen = open.Contains(group.Id) || query.Trim().Length > 0 && group.Count <= 60;
        var parts = depth == 0 && category == "planningCenter" && part.Length > 0 ? group.Groups.Where(g => g.Title == part).ToList() : group.Groups;
        var head = Ui.Button(Ui.Split(Ui.Row(8, Ui.Icon(isOpen ? Icons.ChevronDown : Icons.ChevronRight, 11, Ui.Secondary), Ui.Text(group.Title, 13, 600)),
            Ui.Text(group.Count.ToString(CultureInfo.CurrentCulture), 11, 400, Ui.Secondary)), () =>
        {
            if (!open.Remove(group.Id)) open.Add(group.Id);
            Refresh();
        }, null, 8, Ui.White(0.04));
        (head.HorizontalAlignment, head.HorizontalContentAlignment, head.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(10, 8));
        AutomationProperties.SetName(head, group.Title);
        AutomationProperties.SetItemStatus(head, isOpen ? "Open" : "Closed");
        var all = Ui.Column(6, head);
        if (!isOpen) return all;
        var inside = Ui.Column(6);
        inside.Margin = new(16, 0, 0, 0);
        foreach (var one in parts) inside.Children.Add(Group(one, depth + 1));
        foreach (var row in group.Rows) inside.Children.Add(Row(row, true));
        all.Children.Add(inside);
        return all;
    }

    private Border Row(ValueGroup.Row row, bool showsToken)
    {
        var value = row.Value;
        bool isLinked = value.Binding is ValueBinding.Linked;
        var name = Ui.Wrapped(row.Label, 13, Ui.Primary);
        name.FontWeight = FontWeight.SemiBold;
        var now = Ui.Text("", 12, 400, Ui.Secondary);
        (now.MaxWidth, now.TextTrimming) = (240, TextTrimming.CharacterEllipsis);
        var words = Ui.Column(3, Ui.Split(name, now));
        if (showsToken) words.Children.Add(Ui.Wrapped(ValueTokens.For(value.Name), 11));
        var caption = Ui.Wrapped("", 11);
        words.Children.Add(caption);
        void Update()
        {
            // One from another computer is a new object each time it comes in.
            if (isLinked) value = store.Linked(row.Value.Name) ?? value;
            now.Text = value.Display.Length > 0 ? value.Display.ReplaceLineEndings(" ") : "—";
            string text = $"{(isLinked ? "" : value.IsSuggested ? "Suggested • " : "Custom • ")}{groups.Source(value)} • {Status(value)}";
            if (caption.Text != text) caption.Text = text;
            caption.Foreground = value.Status == ValueStatus.Live ? Ui.Secondary : Ui.Orange;
        }
        Update();
        live.Add(Update);
        var use = Ui.Button(words, () => Use(value), null, 10);
        (use.HorizontalAlignment, use.HorizontalContentAlignment, use.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(12, 10));
        AutomationProperties.SetName(use, $"Insert {ValueTokens.For(value.Name)}");

        List<(string, Action)> choices = [];
        if (value.Binding is ValueBinding.Manual) choices.Add(("Edit Value", () => EditValue(value)));
        if (value.Binding is ValueBinding.System { Key: "clock:date" or "clock:time" } clock) choices.Add(("Format Date and Time", () => FormatClock(value, clock.Key)));
        if (!value.IsSuggested && !isLinked) choices.Add(("Delete Variable", () => Delete(value)));
        var menu = new ContextMenu { Items = { Item("Copy Token", () => Copy(value)) } };
        foreach (var (title, run) in choices) menu.Items.Add(Item(title, run));
        Control content = use;
        if (choices.Count > 0)
        {
            var more = Ui.Glyph(Icons.More, $"More options for {value.Name}", () => { });
            Ui.OpensMenu(more, m => { foreach (var (title, run) in choices) m.Items.Add(Item(title, run)); });
            content = Ui.Split(use, more);
        }
        return new Border { Child = content, CornerRadius = new(10), Background = Ui.White(0.05), BorderBrush = Ui.Hairline, BorderThickness = new(1), ContextMenu = menu };
    }

    private static string Status(SharedValue value)
    {
        string status = value.Status switch { ValueStatus.Live => "Live", ValueStatus.Stale => "Stale", ValueStatus.Disconnected => "Disconnected", _ => "Never received" };
        if (value.Binding is ValueBinding.System { Key: var key } && key.StartsWith("clock:", StringComparison.Ordinal)) return status;
        if (value.UpdatedAt is not { } at) return "Never received";
        var age = DateTime.Now - at;
        string ago = age.TotalSeconds < 5 ? "now" : age.TotalMinutes < 1 ? $"{age.Seconds} seconds ago" : age.TotalHours < 1 ? Many((int)age.TotalMinutes, "minute") : age.TotalDays < 1 ? Many((int)age.TotalHours, "hour") : Many((int)age.TotalDays, "day");
        return $"{status} • Updated {ago}";

        static string Many(int n, string what) => $"{n} {what}{(n == 1 ? "" : "s")} ago";
    }

    private Button Recent(string title, string detail, string icon, Func<SharedValue> pin)
    {
        var row = Ui.Button(Ui.Row(10, Ui.Icon(icon, 14, Ui.Secondary), Ui.Column(2, Ui.Text(title, 13, 500), Ui.Text(detail, 11, 400, Ui.Secondary))), () =>
        {
            Use(pin());
            if (pick is null) Refresh();
        }, null, 10, Ui.White(0.03));
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(12, 9));
        AutomationProperties.SetName(row, title);
        return row;
    }

    private static MenuItem Item(string title, Action run)
    {
        var item = new MenuItem { Header = title };
        item.Click += (_, _) => run();
        return item;
    }

    private void Use(SharedValue value)
    {
        if (pick is not null) pick(value);
        else Copy(value);
    }

    private void Copy(SharedValue value)
    {
        _ = TopLevel.GetTopLevel(this)?.Clipboard?.SetTextAsync(ValueTokens.For(value.Name));
        copied.Text = $"Copied {ValueTokens.For(value.Name)}";
        copied.MaxWidth = 260;
        copied.TextTrimming = TextTrimming.CharacterEllipsis;
    }

    // What opens over the list

    private void Cover(string title, Control[] rows, string confirm, Func<bool> run, IBrush? color = null, Func<bool>? allow = null, bool cancel = true)
    {
        void Close() => over.Children.Clear();
        var yes = Ui.Prominent(confirm, () => { if (run()) { Close(); Refresh(); } }, color);
        var buttons = Ui.Row(8, cancel ? [Ui.Plain("Cancel", Close), yes] : [yes]);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        var box = new Border
        {
            Width = 440, Padding = new(20), CornerRadius = new(12), Background = Ui.Solid, BorderBrush = Ui.Hairline, BorderThickness = new(1),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Child = Ui.Column(12, [Ui.Text(title, 15, 700), .. rows, buttons]),
        };
        if (allow is not null)
        {
            void Check() => yes.IsEnabled = allow();
            box.AddHandler(TextBox.TextChangedEvent, (_, _) => Check());
            box.AddHandler(SelectingItemsControl.SelectionChangedEvent, (_, _) => Check());
            Check();
        }
        over.Children.Clear();
        over.Children.Add(new Border { Background = new SolidColorBrush(Colors.Black, 0.45), Child = box });
    }

    private void Delete(SharedValue value)
    {
        int used = store.UsedBy(value.Name);
        string first = used == 0 ? "" : used == 1 ? "1 computed variable uses it. " : $"{used} computed variables use it. ";
        Cover($"Delete “{value.Name}”?", [Ui.Wrapped($"{first}Tiles and automations that use {ValueTokens.For(value.Name)} will show nothing until a variable with that name exists again. This can't be undone.", 13)],
            "Delete Variable", () => { store.Delete([value.Id]); return true; }, Ui.Red);
    }

    private void RemoveStale()
    {
        var stale = store.Unused(context.Values.Document, true, DateTime.Now);
        if (stale.Count == 0) Cover("No Stale Variables", [Ui.Wrapped("No variable is both stale and unused.", 13)], "OK", () => true, cancel: false);
        else Cover($"Remove {stale.Count} stale variable{(stale.Count == 1 ? "" : "s")}?",
            [Ui.Wrapped("These are variables Relay created that aren’t updating and that nothing in this dashboard uses. Another dashboard may still use one; each comes back when its source sends it again.", 13)],
            "Remove", () => { store.Delete(stale); return true; }, Ui.Red);
    }

    private static readonly (ValueType, string)[] types = [(ValueType.Text, "Text"), (ValueType.Number, "Number"), (ValueType.Boolean, "Boolean"), (ValueType.Payload, "Payload")];

    /// <summary>A manual value being typed.</summary>
    private sealed class Draft
    {
        public ValueType Type;
        public string Text = "";
        public bool On;

        public ValuePayload? Payload => Type switch
        {
            ValueType.Boolean => ValuePayload.Of(On), ValueType.Text => ValuePayload.Of(Text), ValueType.Number => ValuePayload.ParseNumber(Text) is { } n ? ValuePayload.Of(n) : null,
            _ => IsJson(Text) ? ValuePayload.OfJson(Text) : null,
        };

        private static bool IsJson(string text)
        {
            try { return System.Text.Json.Nodes.JsonNode.Parse(text) is not null; }
            catch (System.Text.Json.JsonException) { return false; }
        }

        public Control Editor()
        {
            var holder = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
            void Show() => holder.Content = Type switch
            {
                ValueType.Boolean => Ui.Setting("Value", Ui.Switch("Value", On, on => On = on)),
                ValueType.Payload => Ui.Field("JSON payload", Text, v => Text = v, "JSON payload", true), _ => Ui.Field("Value", Text, v => Text = v, "Value"),
            };
            Show();
            return Ui.Column(12, Ui.Setting("Value type", Ui.Choice("Value type", types, Type, v => { Type = v; Show(); })), holder);
        }
    }

    private void EditValue(SharedValue value)
    {
        var draft = new Draft { Type = value.Payload?.Type ?? ValueType.Text, Text = value.Display, On = value.Payload?.AsBoolean ?? false };
        Cover("Edit Variable", [Ui.Text(value.Name, 13, 600), draft.Editor()], "Save", () =>
        {
            if (draft.Payload is not { } payload) return false;
            store.SetManual(value.Id, payload);
            return true;
        }, allow: () => draft.Payload is not null);
    }

    private void New()
    {
        string name = "", source = "manual", address = "", expression = "", device = "", field = "batteryPercent";
        var type = ValueType.Text;
        int channel = 1;
        var manual = new Draft();
        var problem = Ui.Wrapped("", 11, Ui.Orange);
        var holder = new ContentControl { HorizontalContentAlignment = HorizontalAlignment.Stretch };
        void Show()
        {
            string kind = source == "shure" ? DeviceProfile.Shure : DeviceProfile.Sennheiser, label = source == "shure" ? "Shure Wireless" : "Sennheiser Wireless";
            var devices = context.Gear.Connections.Devices.Where(d => d.Kind == kind).ToList();
            holder.Content = source switch
            {
                "manual" => manual.Editor(),
                "osc" => Ui.Column(12, Ui.Field("OSC address", address, v => address = v, "OSC address"), Ui.Setting("Value type", Ui.Choice("Value type", types, type, v => type = v))),
                "computed" => Ui.Column(12, Ui.Field("Expression", expression, v => expression = v, "Expression, such as #{count} * 2"),
                    Ui.Setting("Result type", Ui.Choice("Result type", types[..3], type == ValueType.Payload ? ValueType.Text : type, v => type = v))),
                _ => devices.Count == 0 ? Ui.Wrapped($"Add a {label} device in Settings before pinning telemetry.", 12)
                    : Ui.Column(12, Ui.Setting("Device", Ui.Choice("Device", [("", "Choose device"), .. devices.Select(d => (d.Id, d.Name))], device, v => device = v)),
                        Ui.Setting("Channel", Ui.Number("Channel", channel, 1, 128, v => channel = (int)v)),
                        Ui.Setting("Field", Ui.Choice("Field", [.. ValueBinding.WirelessFields.Select(f => (f, ValueGroups.Field(f)))], field, v => field = v))),
            };
        }
        Show();
        ValueBinding? Binding() => source switch
        {
            "manual" => manual.Payload is null ? null : new ValueBinding.Manual(), "osc" => address.Trim() is ['/', _, ..] a ? new ValueBinding.Osc(a, type) : null,
            "computed" => expression.Trim() is { Length: > 0 } e ? new ValueBinding.Computed(e, type == ValueType.Payload ? ValueType.Text : type) : null,
            _ => device.Length > 0 ? new ValueBinding.Wireless(source == "shure", device, channel, field) : null,
        };
        Cover("New Variable",
        [
            Ui.Field("Variable name", "", v => name = v, "Variable name"),
            Ui.Setting("Source", Ui.Choice("Source", [("manual", "Manual"), ("shure", "Shure Wireless"), ("sennheiser", "Sennheiser Wireless"), ("osc", "OSC Address"), ("computed", "Computed")], source, v =>
            {
                (source, device) = (v, "");
                Show();
            })), holder, problem,
        ], "Add", () => Binding() is { } binding && store.Create(name, binding, source == "manual" ? manual.Payload : null) is not null, allow: () =>
        {
            string? wrong = name.Trim().Length == 0 ? null : store.Problem(name);
            (problem.Text, problem.IsVisible) = (wrong ?? "", wrong is not null);
            return name.Trim().Length > 0 && wrong is null && Binding() is not null;
        });
    }

    private void FormatClock(SharedValue value, string key)
    {
        bool isDate = key == "clock:date";
        (string, string)[] presets = isDate
            ? [("yyyy-MM-dd", "ISO date"), ("MMM d, yyyy", "Short date"), ("EEEE, MMMM d, yyyy", "Full date"), ("M/d/yy", "Numeric date"), ("custom", "Custom")]
            : [("HH:mm:ss", "24-hour with seconds"), ("h:mm a", "12-hour"), ("h:mm:ss a", "12-hour with seconds"), ("HH:mm", "24-hour"), ("custom", "Custom")];
        var saved = context.Values.ClockFormatOf(key);
        string pattern = saved?.Pattern ?? presets[0].Item1, zone = saved?.Zone switch { null => "local", "UTC" => "utc", _ => "other" }, other = saved?.Zone is { } z && z != "UTC" ? z : "";
        var text = Ui.Field("Date and time format", pattern, v => pattern = v, "Date and time format");
        var otherZone = Ui.Field("Time zone", other, v => other = v, "Time zone, such as America/Chicago");
        otherZone.IsVisible = zone == "other";
        var preview = Ui.Text("", 13);
        ClockFormat Format() => new(pattern.Trim(), zone switch { "local" => null, "utc" => "UTC", _ => other.Trim() });
        Cover(isDate ? "Format Date" : "Format Time",
        [
            Ui.Text(value.Name, 13, 600),
            Ui.Setting("Style", Ui.Choice("Style", presets, presets.Any(p => p.Item1 == pattern) ? pattern : "custom", v => { if (v != "custom") text.Text = v; })), text,
            Ui.Wrapped("Use yyyy for year, MMMM for month, dd for day, HH or h for hour, mm for minute, ss for second, and a for AM/PM.", 11),
            Ui.Setting("Time zone", Ui.Choice("Time zone", [("local", "Device local"), ("utc", "UTC"), ("other", "Other time zone")], zone, v => { zone = v; otherZone.IsVisible = v == "other"; })), otherZone,
            Ui.Setting("Preview", preview),
        ], "Save", () => { context.Values.SetClockFormat(key, Format()); return true; }, allow: () =>
        {
            bool works = pattern.Trim().Length is > 0 and <= 120 && (zone != "other" || ClockFormat.IsZone(other.Trim()));
            preview.Text = works ? Format().Write(new DateTimeOffset(context.Now())) : "—";
            return works;
        });
    }
}
