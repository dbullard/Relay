using System.Globalization;
using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>The inspector's settings for a Button tile, in the Mac app's sections and words.</summary>
public sealed class ButtonCards(DashboardSession session, ModuleContext context, Action refresh)
{
    private const SessionChange All = SessionChange.Structure;
    private string? chosen;

    public Control[] Create(ModuleModel module)
    {
        var group = new ButtonGroup(module);
        var buttons = group.Buttons;
        var button = buttons.FirstOrDefault(b => Json.SameId(b.Id, chosen)) ?? buttons.FirstOrDefault();
        chosen = button?.Id;
        var cards = new List<Control> { List(module, buttons) };
        if (button is not null) cards.AddRange([Commands(module, button), Label(module, button), Colors_(module, button), State(module, button), Behavior(module, button)]);
        cards.Add(Layout(module, group));
        if (button is not null) cards.Add(Advanced(module, button));
        return [.. cards];
    }

    // Changing things

    private void EditTile(ModuleModel module, string key, Action<JsonObject> change, SessionChange kind) => session.Edit("Change Button Settings", () =>
    {
        new ButtonGroup(module).PrepareToEdit();
        change(module.Settings);
    }, kind, $"button-{module.Id}-{key}");

    private void Edit(ModuleModel module, ButtonModel button, string key, Action<JsonObject> change, SessionChange kind = SessionChange.Content) =>
        EditTile(module, $"{button.Id}-{key}", s => { if (Find(s, button.Id) is { } json) change(json); }, kind);

    private static JsonObject? Find(JsonObject settings, string id) => settings.Arr("buttons")?.OfType<JsonObject>().FirstOrDefault(b => Json.SameId(b.Str("id"), id));

    private static void Put(JsonObject button, string group, string key, JsonNode? value)
    {
        if (button.Obj(group) is not { } inside) button[group] = inside = [];
        if (value is null) inside.Remove(key);
        else inside[key] = value;
    }

    private static JsonObject? ActionOf(JsonObject button, string id) => button.Arr("actions")?.OfType<JsonObject>().FirstOrDefault(a => Json.SameId(a.Str("id"), id));

    // The list

    private Border List(ModuleModel module, IReadOnlyList<ButtonModel> buttons)
    {
        var list = Ui.Column(4);
        for (int i = 0; i < buttons.Count; i++)
        {
            int index = i;
            var button = buttons[i];
            bool on = Json.SameId(button.Id, chosen);
            string title = button.Title.Trim() is { Length: > 0 } own ? own : $"Button {i + 1}";
            var name = Ui.Text(title, 13, on ? 600 : 500);
            name.TextTrimming = TextTrimming.CharacterEllipsis;
            var row = Ui.Button(name, () => { chosen = button.Id; refresh(); }, null, 8, on ? Ui.Selected : Ui.Fill);
            (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Left, new(10, 7));
            AutomationProperties.SetName(row, $"Edit {title}");
            void Move(int by) => EditTile(module, "order", s =>
            {
                var all = s.Arr("buttons")!;
                var moved = all[index];
                all.RemoveAt(index);
                all.Insert(index + by, moved);
            }, All);
            var up = Ui.Glyph(Icons.ChevronDown, $"Move {title} up", () => Move(-1), size: 11);
            up.RenderTransform = new ScaleTransform(1, -1);
            var down = Ui.Glyph(Icons.ChevronDown, $"Move {title} down", () => Move(1), size: 11);
            (up.IsEnabled, down.IsEnabled) = (i > 0, i < buttons.Count - 1);
            var remove = Ui.Glyph(Icons.Trash, $"Remove {title}", () => EditTile(module, "remove", s => s.Arr("buttons")!.RemoveAt(index), All), size: 12);
            remove.IsEnabled = buttons.Count > 1;
            list.Children.Add(Ui.Split(row, Ui.Row(0, up, down, remove)));
        }
        var add = Ui.Plain("Add button", () =>
        {
            var made = ButtonModel.Create($"Button {buttons.Count + 1}");
            chosen = made.Str("id");
            EditTile(module, "add", s => s.Arr("buttons")!.Add(made), All);
        });
        add.HorizontalAlignment = HorizontalAlignment.Left;
        return Ui.Card("Buttons", list, add, buttons.Count > 1 ? Ui.Wrapped("Select a button to edit it below.", 11) : null);
    }

    // Commands

    private static readonly (string Value, string Name)[] RelayCommands =
        [.. Choices.AppCommands.Select(c => (c.Value switch { "clearSplMeters" => "resetSpl", "clearLiveTranscript" => "clearLiveTranscription", var same => same },
            Choices.CommandsNotOnWindows.Contains(c.Value) ? c.Name + " (not on Windows yet)" : c.Name))];

    private Border Commands(ModuleModel module, ButtonModel button)
    {
        var actions = button.Actions;
        var column = Ui.Column(10);
        for (int i = 0; i < actions.Count; i++)
        {
            if (i > 0) column.Children.Add(Ui.Divider());
            column.Children.Add(Command(module, button, actions[i], i, actions.Count));
        }
        void Add(JsonObject made) => Edit(module, button, "command-add", b =>
        {
            if (b.Arr("actions") is not { } list) b["actions"] = list = [];
            list.Add(made);
        }, All);
        MenuItem Item(string title, Action run)
        {
            var item = new MenuItem { Header = title };
            item.Click += (_, _) => run();
            return item;
        }
        var relay = new MenuItem { Header = "Relay command" };
        foreach (var (value, name) in RelayCommands) relay.Items.Add(Item(name, () => Add(ButtonModel.CreateAction("internalCommand", value))));
        var add = Ui.Plain("Add command", () => { });
        add.HorizontalAlignment = HorizontalAlignment.Left;
        add.Flyout = new MenuFlyout { Items = { relay, Item("OSC message", () => Add(ButtonModel.CreateAction("osc"))), Item("MIDI message", () => Add(ButtonModel.CreateAction("midi"))),
            Item("KLANG", () => Add(ButtonModel.CreateAction("klang"))), Item("Companion (Preview)", () => Add(NewCompanion())), Item("Music", () => Add(ButtonModel.CreateAction("music"))) } };
        return Ui.Card("Commands", actions.Count > 0 ? column : null, add,
            Ui.Wrapped(actions.Count == 0 ? "No commands. Pressing this button runs only the automations linked to it." : "Commands run in order when the button is pressed.", 11));
    }

    private StackPanel Command(ModuleModel module, ButtonModel button, JsonObject entry, int index, int count)
    {
        string id = entry.Str("id") ?? "";
        var action = entry.Obj("action") ?? [];
        string kind = action.Str("type") ?? "";
        void Change(string key, Action<JsonObject> change, SessionChange how = SessionChange.Content) => Edit(module, button, $"{id}-{key}", b =>
        {
            if (ActionOf(b, id)?.Obj("action") is { } now) change(now);
        }, how);
        void Move(int by) => Edit(module, button, "command-order", b =>
        {
            var list = b.Arr("actions")!;
            var moved = list[index];
            list.RemoveAt(index);
            list.Insert(index + by, moved);
        }, All);
        var up = Ui.Glyph(Icons.ChevronDown, $"Move command {index + 1} up", () => Move(-1), size: 11);
        up.RenderTransform = new ScaleTransform(1, -1);
        var down = Ui.Glyph(Icons.ChevronDown, $"Move command {index + 1} down", () => Move(1), size: 11);
        (up.IsEnabled, down.IsEnabled) = (index > 0, index < count - 1);
        string title = kind switch { "internalCommand" => "Relay command", "osc" => "OSC message", "midi" => "MIDI message", "klang" => "KLANG", "companion" => "Companion", "music" => "Music", _ => "Command" };
        var rows = Ui.Column(8, Ui.Split(Ui.Text(title, 13, 600), Ui.Row(0, up, down,
            Ui.Glyph(Icons.Trash, $"Remove command {index + 1}", () => Edit(module, button, "command-remove", b => b.Arr("actions")!.RemoveAt(index), All), size: 12))));
        switch (kind)
        {
            case "internalCommand":
                string command = action.Str("internalCommand") ?? "";
                rows.Children.Add(Ui.Setting("Command", Ui.Choice("Command", Known(RelayCommands, command), command, v => Change("command", a => a["internalCommand"] = v))));
                break;
            case "osc": Osc(rows, action.Obj("osc") ?? [], Change); break;
            case "midi": Midi_(rows, action.Obj("midi") ?? [], Change); break;
            case "klang" or "music":
                void Inside(string key, Action<JsonObject> edit, SessionChange how) => Change(key, a => { if (a.Obj(kind) is { } inside) edit(inside); }, how);
                rows.Children.Add(kind == "klang" ? new GearForms(Ui).Klang(action.Obj(kind) ?? [], context, Inside) : new GearForms(Ui).Music(action.Obj(kind) ?? [], context, Inside));
                break;
            case "companion":
                var companion = action.Obj(kind) ?? [];
                rows.Children.Add(new GearForms(Ui).Companion(companion, context, (key, edit, how) => Change(key, a => { if (a.Obj(kind) is { } inside) edit(inside); }, how),
                    Ui.Field("Value", companion.Str("variableValue") ?? "", v => Change("value", a => { if (a.Obj(kind) is { } inside) inside["variableValue"] = v; }), "Value")));
                break;
            default: rows.Children.Add(Ui.Wrapped("This command isn’t on Windows yet. Its settings are kept as they are for Relay for Mac.", 11)); break;
        }
        return rows;
    }

    /// <summary>It notes the only connection there is, so adding another Companion later doesn't stop it.</summary>
    private JsonObject NewCompanion()
    {
        var made = ButtonModel.CreateAction("companion");
        if (context.Gear.Connections.Companions is [var only]) made.Obj("action")!["companion"] = CompanionAction.Create(only.Id);
        return made;
    }

    private static (string, string)[] Known((string Value, string Name)[] choices, string value) => choices.Any(c => c.Value == value) ? choices : [.. choices, (value, value)];

    private delegate void Changer(string key, Action<JsonObject> change, SessionChange how = SessionChange.Content);

    private static TextBox Sized(TextBox box, double width)
    {
        (box.Width, box.MinWidth) = (width, 0);
        return box;
    }

    private static void Osc(StackPanel rows, JsonObject osc, Changer change)
    {
        void Set(string key, Action<JsonObject> edit, SessionChange how = SessionChange.Content) => change(key, a => edit(a.Obj("osc")!), how);
        var endpoint = osc.Obj("endpoint") ?? [];
        void Target(string key, JsonNode value) => Set(key, o => { if (o.Obj("endpoint") is { } e) e[key] = value; });
        rows.Children.Add(Ui.Setting("Host", Sized(Ui.Field("Host", endpoint.Str("host") ?? "", v => Target("host", v.Trim()), "127.0.0.1"), 180)));
        rows.Children.Add(Ui.Setting("Port", Ui.Number("Port", endpoint.Int("port") ?? 8000, 1, 65535, v => Target("port", (int)v), 72)));
        rows.Children.Add(Ui.Setting("Address", Sized(Ui.Field("Address", osc.Str("address") ?? "", v => Set("address", o => o["address"] = v.Trim()), "/relay/button"), 180)));
        var argument = osc.Obj("argument");
        string type = argument?.Str("type") ?? "none";
        rows.Children.Add(Ui.Setting("Argument", Ui.Choice("Argument", [("none", "None"), ("int", "Int"), ("float", "Float"), ("string", "String"), ("bool", "Bool")], type, v => Set("argument", o =>
        {
            JsonNode? usual = v switch { "int" => 0, "float" => 0.0, "string" => "", "bool" => true, _ => null };
            if (usual is null) o.Remove("argument");
            else o["argument"] = new JsonObject { ["type"] = v, [v] = usual };
        }, All))));
        if (argument is null || type == "none") return;
        void Value(JsonNode value) => Set("value", o => { if (o.Obj("argument") is { } a) a[type] = value; });
        rows.Children.Add(Ui.Setting("Value", type switch
        {
            "int" => Ui.Number("Value", argument.Int("int") ?? 0, int.MinValue, int.MaxValue, v => Value((int)v), 100),
            "float" => Exact(argument.Num("float") ?? 0, v => Value(v)),
            "bool" => Ui.Switch("Value", argument.Bool("bool") == true, v => Value(v)),
            _ => Sized(Ui.Field("Value", argument.Str("string") ?? "", v => Value(v)), 180),
        }));
    }

    /// <summary>A decimal number with all of its places. The usual number field rounds to one.</summary>
    private static TextBox Exact(double value, Action<double> changed)
    {
        static string Show(double v) => v.ToString("0.######", CultureInfo.CurrentCulture);
        var box = Sized(Ui.Field("Value", Show(value), text => { if (double.TryParse(text, out double typed) && float.IsFinite((float)typed)) changed(value = typed); }), 100);
        box.LostFocus += (_, _) => box.Text = Show(value);
        return box;
    }

    private void Midi_(StackPanel rows, JsonObject midi, Changer change)
    {
        void Set(string key, JsonNode? value, SessionChange how = SessionChange.Content) => change(key, a =>
        {
            if (value is null) a.Obj("midi")!.Remove(key);
            else a.Obj("midi")![key] = value;
        }, how);
        string kind = midi.Str("kind") ?? "noteOn";
        Control Whole(string name, string key, int min, int max, int usual) => Ui.Setting(name, Ui.Number(name, midi.Int(key) ?? usual, min, max, v => Set(key, (int)v)));
        rows.Children.Add(Ui.Text("Destination"));
        rows.Children.Add(NodeForm.MidiDevice(Ui, context.Automations.Midi, midi.Int("destinationID"), v => Set("destinationID", v, All), refresh));
        rows.Children.Add(Ui.Setting("Message", Ui.Choice("Message", Known([.. Choices.MidiKinds.Where(k => k.Value != "sysex")], kind), kind, v => Set("kind", v, All))));
        rows.Children.Add(Whole("Channel", "channel", 1, 16, 1));
        if (kind is "noteOn" or "noteOff")
        {
            rows.Children.Add(Whole("Note", "note", 0, 127, 60));
            rows.Children.Add(Whole("Velocity", "velocity", 0, 127, 100));
        }
        else if (kind == "controlChange")
        {
            rows.Children.Add(Whole("Control", "control", 0, 127, 1));
            rows.Children.Add(Whole("Value", "value", 0, 127, 127));
        }
        else if (kind == "programChange") rows.Children.Add(Whole("Program", "program", 0, 127, 0));
        rows.Children.Add(Ui.Wrapped("Buttons can't send SysEx messages yet.", 11));
    }

    // Look

    private Control SymbolPicker(string name, string current, bool canBeEmpty, Action<string> pick)
    {
        var grid = new WrapPanel { Width = 264 };
        var picture = current.Length > 0 ? Ui.Icon(NodeIcons.Symbol(current), 15) : Ui.Text("Same", 12, 400, Ui.Secondary);
        string words = NodeIcons.Symbols.FirstOrDefault(s => s.Symbol == current).Name ?? current;
        var open = Ui.Button(Ui.Row(7, picture, Ui.Text(words, 12), Ui.Icon(Icons.ChevronDown, 10, Ui.Secondary)), () => { }, null, 7, Ui.Fill);
        AutomationProperties.SetName(open, name);
        var flyout = new Flyout { Content = grid };
        void Choose(string symbol)
        {
            flyout.Hide();
            pick(symbol);
        }
        foreach (var (symbol, title, path) in NodeIcons.Symbols)
        {
            var one = Ui.Button(Ui.Icon(path, 18), () => Choose(symbol), title, 8, symbol == current ? Ui.Accent : null);
            (one.Width, one.Height, one.Padding) = (44, 38, default);
            grid.Children.Add(one);
        }
        if (canBeEmpty) grid.Children.Add(Ui.Plain("Same as the button's icon", () => Choose("")));
        open.Flyout = flyout;
        return open;
    }

    private Border Label(ModuleModel module, ButtonModel button)
    {
        bool hasIcon = button.Icon.Str("source") is { } source && source != "none";
        string symbol = button.Icon.Str("systemName") ?? "";
        void Icon(string key, JsonNode value, SessionChange kind = SessionChange.Content) => Edit(module, button, "icon-" + key, b => Put(b, "icon", key, value), kind);
        return Ui.Card("Label and icon",
            Ui.Setting("Label", Sized(Ui.Field("Label", button.Title, v => Edit(module, button, "title", b => b["title"] = v), "Label"), 220)),
            Ui.Setting("Subtitle", Sized(Ui.Field("Subtitle", button.Subtitle, v => Edit(module, button, "subtitle", b => b["subtitle"] = v), "Optional"), 220)),
            Ui.Setting("Icon", Ui.Segments([(false, "None", ""), (true, "Symbol", "")], hasIcon, on => Edit(module, button, "icon", b =>
            {
                Put(b, "icon", "source", on ? "symbol" : "none");
                if (on && string.IsNullOrWhiteSpace(symbol)) Put(b, "icon", "systemName", "play.fill");
            }, All))),
            !hasIcon ? null : Ui.Setting("Symbol", SymbolPicker("Symbol", symbol, false, v => Icon("systemName", v, All))),
            !hasIcon ? null : Ui.Setting("Placement", Ui.Choice("Icon placement", [("leading", "Beside the label"), ("top", "Above the label")], button.Icon.Str("placement") ?? "leading", v => Icon("placement", v))),
            !hasIcon ? null : Inspector.SliderRow("Icon size", button.Icon.Num("size") ?? 18, 10, 64, 18, "pt", v => Icon("size", Math.Round(v))));
    }

    private Border Colors_(ModuleModel module, ButtonModel button)
    {
        Grid Well(string name, string key, RelayColor usual) => Ui.Setting(name, Ui.ColorWell(name + " color", button.Color(key, usual), true,
            c => Edit(module, button, key, b => Put(b, "color", key, c.ToJson()))));
        return Ui.Card("Colors", Well("Background", "backgroundColor", ButtonModel.UsualBackground), Well("Border", "borderColor", ButtonModel.UsualBorder), Well("Label", "titleColor", RelayColor.White),
            Well("Subtitle", "subtitleColor", ButtonModel.UsualSubtitle), Well("Icon", "iconColor", button.Color("titleColor", RelayColor.White)));
    }

    private static readonly (string, string)[] Sources =
    [
        ("none", "None"), ("liveMode", "Live Mode"), ("splLogging", "SPL logging"), ("toggle", "Toggle state"), ("running", "Running"), ("error", "Error state"),
        ("success", "Last result: success"), ("failure", "Last result: failure"), ("selectedTab", "Selected tab"),
    ];

    private static readonly string[] StateFields = ["Title", "Subtitle", "IconToken"];

    private Border State(ModuleModel module, ButtonModel button)
    {
        var state = button.State;
        void Set(string key, JsonNode value, SessionChange kind = SessionChange.Content) => Edit(module, button, "state-" + key, b => Put(b, "statePresentation", key, value), kind);
        Control? Custom(string name, string prefix)
        {
            if (button.StateSource == "none") return null;
            var fields = Ui.Column(8,
                Ui.Setting("Label", Sized(Ui.Field($"{name} label", state.Str(prefix + "Title") ?? "", v => Set(prefix + "Title", v), "Same"), 200)),
                Ui.Setting("Subtitle", Sized(Ui.Field($"{name} subtitle", state.Str(prefix + "Subtitle") ?? "", v => Set(prefix + "Subtitle", v), "Same"), 200)),
                Ui.Setting("Icon", SymbolPicker($"{name} icon", state.Str(prefix + "IconToken") ?? "", true, v => Set(prefix + "IconToken", v, All))));
            bool isSet = StateFields.Any(f => !string.IsNullOrWhiteSpace(state.Str(prefix + f)));
            fields.IsVisible = isSet;
            return Ui.Column(8, Ui.Setting($"Customize {name} state", Ui.Switch($"Customize {name} state", isSet, on =>
            {
                fields.IsVisible = on;
                if (!on && isSet) Edit(module, button, "state-clear", b => { foreach (string f in StateFields) Put(b, "statePresentation", prefix + f, ""); }, All);
            })), fields);
        }
        return Ui.Card("State display",
            Ui.Setting("Follow", Ui.Choice("Follow", Known(Sources, button.StateSource), button.StateSource, v => Set("source", v, All))),
            button.StateSource == "none" ? Ui.Wrapped("The button keeps the same label and icon all the time.", 11) : null,
            button.StateSource != "selectedTab" ? null : Ui.Setting("Tab number", Ui.Number("Tab number", state.Int("selectedTabIndex") ?? 1, 1, 99, v => Set("selectedTabIndex", (int)v))),
            button.StateSource == "none" ? null : Ui.Setting("Show state badge", Ui.Switch("Show state badge", state.Bool("showsBadge") ?? true, v => Set("showsBadge", v))),
            Custom("active", "active"), Custom("inactive", "inactive"));
    }

    // Behavior

    private Border Behavior(ModuleModel module, ButtonModel button)
    {
        var behavior = button.Behavior;
        void Set(string key, JsonNode value, SessionChange kind = SessionChange.Content) => Edit(module, button, "behavior-" + key, b => Put(b, "behavior", key, value), kind);
        bool asks = behavior.Bool("requiresConfirmation") == true;
        return Ui.Card("Behavior",
            Ui.Setting("Press type", Ui.Segments([("momentary", "Momentary", ""), ("toggle", "Toggle", "")], behavior.Str("interactionMode") ?? "momentary", v => Set("interactionMode", v, All))),
            Ui.Setting("Works in", Ui.Choice("Works in", [("liveOnly", "Live Mode only"), ("editOnly", "Edit mode only"), ("always", "Always")], button.WorksIn, v => Edit(module, button, "works-in", b =>
            {
                Put(b, "availability", "liveModeRequirement", v);
                Put(b, "behavior", "allowsTriggerWhileEditing", false);
            }))),
            Ui.Setting("Ask before running", Ui.Switch("Ask before running", asks, v => Set("requiresConfirmation", v, All))),
            !asks ? null : Ui.Setting("Question", Sized(Ui.Field("Question", behavior.Str("confirmationTitle") ?? "", v => Set("confirmationTitle", v), button.Question), 200)),
            !asks ? null : Ui.Setting("Message", Sized(Ui.Field("Message", behavior.Str("confirmationMessage") ?? "", v => Set("confirmationMessage", v), "Optional"), 200)),
            Ui.Setting("Cooldown", Ui.Row(6, Decimal("Cooldown", behavior.Num("cooldownSeconds") ?? 0, 0, 10, v => Set("cooldownSeconds", v)), Ui.Text("sec", 11, 400, Ui.Secondary))));
    }

    /// <summary>A number of seconds, in quarters as on the Mac.</summary>
    private static TextBox Decimal(string name, double value, double min, double max, Action<double> changed)
    {
        string Show() => value.ToString("0.##", CultureInfo.CurrentCulture);
        var box = Sized(Ui.Field(name, Show(), text =>
        {
            if (double.TryParse(text, out double typed) && typed >= min && typed <= max && Math.Round(typed * 4) / 4 is var rounded && rounded != value && rounded >= min) changed(value = rounded);
        }), 64);
        box.TextAlignment = TextAlignment.Right;
        box.LostFocus += (_, _) => box.Text = Show();
        return box;
    }

    private Border Layout(ModuleModel module, ButtonGroup group)
    {
        void Style(string key, double value) => EditTile(module, key, s => Put(s, "sharedStyle", key, value), SessionChange.Content);
        Grid Row(string name, string key, double max, double usual) => Inspector.SliderRow(name, group.Style(key, usual), 0, max, usual, "pt", v => Style(key, Math.Round(v)));
        return Ui.Card("Layout",
            Ui.Setting("Fixed columns per row", Ui.Switch("Fixed columns per row", group.Columns is not null, on => EditTile(module, "columns", s =>
            {
                if (on) Put(s, "layout", "columnsPerRow", 2);
                else s.Obj("layout")?.Remove("columnsPerRow");
            }, All))),
            group.Columns is not { } columns ? null : Ui.Setting("Columns", Ui.Number("Columns", columns, 1, 8, v => EditTile(module, "columns", s => Put(s, "layout", "columnsPerRow", (int)v), SessionChange.Content))),
            Row("Button spacing", "buttonSpacing", 24, 8), Row("Corner radius", "cornerRadius", 40, 12), Row("Horiz. padding", "horizontalPadding", 40, 12), Row("Vert. padding", "verticalPadding", 30, 10),
            Ui.Wrapped("Shared by every button in this tile.", 11));
    }

    private Border Advanced(ModuleModel module, ButtonModel button)
    {
        void Set(string group, string key, JsonNode value, SessionChange kind = SessionChange.Content) => Edit(module, button, key, b => Put(b, group, key, value), kind);
        Grid Toggle(string name, string group, string key, JsonObject from, SessionChange kind = SessionChange.Content) =>
            Ui.Setting(name, Ui.Switch(name, from.Bool(key) ?? true, v => Set(group, key, v, kind)));
        return Ui.Card("Advanced",
            Ui.Setting("Can be pressed", Ui.Choice("Can be pressed", [("any", "Any time"), ("active", "Only when active"), ("inactive", "Only when inactive")],
                button.Availability.Str("stateRequirement") ?? "any", v => Set("availability", "stateRequirement", v))),
            Ui.Setting("Delay between commands", Ui.Row(6, Ui.Number("Delay between commands", button.CommandDelay, 0, 2000, v => Set("behavior", "commandDelayMilliseconds", (int)v)), Ui.Text("ms", 11, 400, Ui.Secondary))),
            Toggle("Ignore presses while running", "availability", "disablesWhileRunning", button.Availability), Toggle("Animate press", "feedback", "animatePress", button.Feedback),
            Toggle("Show running indicator", "feedback", "showsRunningIndicator", button.Feedback), Toggle("Show result badge", "feedback", "showsResultBadge", button.Feedback, All),
            !button.ShowsResultBadge ? null : Ui.Setting("Result badge duration", Ui.Row(6,
                Decimal("Result badge duration", button.Feedback.Num("resultBadgeDurationSeconds") ?? 1.5, 0.25, 5, v => Set("feedback", "resultBadgeDurationSeconds", v)), Ui.Text("sec", 11, 400, Ui.Secondary))));
    }
}
