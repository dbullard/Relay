using System.Globalization;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.Speech;

namespace Relay.Desktop;

/// <summary>A node's settings, with the Mac app's names for them.</summary>
/// <param name="live">What to run when automations change something shown here, such as a Counter's count.</param>
public sealed partial class NodeForm(AutomationView view, AutomationGraph graph, GraphNode node, List<Action> live)
{
    private const SessionChange Rebuild = SessionChange.Structure;

    private readonly JsonObject settings = graph.Settings(node);
    private AutomationRuntime Runtime => view.Runtime;

    /// <summary>The settings as they are now. The ones read when the card was made may be from before an Undo.</summary>
    private JsonObject Now => view.Session.Board is { } board && board.Nodes.TryGetValue(node.Id, out var current) ? board.Settings(current) : settings;

    private void Change(string key, Action<JsonObject> change, SessionChange kind = SessionChange.Content) =>
        view.Session.EditBoard("Edit Node", g => { if (g.Nodes.TryGetValue(node.Id, out var n)) change(g.SettingsToEdit(n)); }, kind, $"{node.Id}-{key}");

    private void Set(string key, JsonNode? value, SessionChange kind = SessionChange.Content) => Change(key, s =>
    {
        if (value is null) s.Remove(key);
        else s[key] = value;
    }, kind);

    public Control? Build() => node.Kind.Key switch
    {
        "moduleGroup.manualTrigger" => Manual(),
        "moduleGroup.keystrokeTrigger" => Keystroke(),
        "moduleGroup.oscReceive" => OscReceive(),
        "moduleGroup.midiReceive" => MidiReceive(),
        "moduleGroup.time" => Time(),
        "moduleGroup.appState" => AppState(),
        "moduleGroup.pcoItemChanged" => PlanningCenterTrigger(),
        "moduleGroup.timecodeTrigger" => Timecode(),
        "moduleGroup.dbThreshold" => SoundLevel(),
        "moduleGroup.shure" => Wireless(true),
        "moduleGroup.sennheiser" => Wireless(false),
        "moduleGroup.musicPlayer" => MusicTrigger(),
        "moduleGroup.valueTrigger" => ValueTrigger(),
        "moduleGroup.dawTransportTrigger" => DawTrigger(),
        "moduleGroup.proPresenterTrigger" => ProPresenterState(),
        "action.proPresenterTrigger" => ProPresenterAction(),
        "action.resolumeTrigger" => ResolumeAction(),
        CompanionAction.Key => new GearForms(OnBlack).Companion(settings, view.Modules, (key, change, kind) => Change(key, change, kind), TokenText("variableValue", "Value", "Value")),
        LightAction.Key => SmartLight(),
        "action.klang" => new GearForms(OnBlack).Klang(settings, view.Modules, (key, change, kind) => Change(key, change, kind)),
        "action.musicPlayer" => new GearForms(OnBlack).Music(settings, view.Modules, (key, change, kind) => Change(key, change, kind)),
        ConsoleNode.Key => Console(),
        "action.sendAllConsoles" => SendAll(),
        WirelessSend.Shure or WirelessSend.Sennheiser => WirelessSender(),
        VistaCommand.Key => Vista(),
        People.Node => PeopleList(),
        People.Plan => PlanList(),
        NodeCatalog.Button => Fired("Pressed"),
        NodeCatalog.Transcription => Words(),
        NodeCatalog.Words => SharedWords(),
        "action.oscSend" => OscSend(),
        "action.midiSend" => MidiSend(),
        "action.httpRequest" => Http(),
        "action.notify" => Notify(),
        LanNotice.Key => LanNotify(),
        "action.appControl" => AppControl(),
        "action.setVariable" => SetVariable(),
        "utility.repeater" => Rows(
            Steps("Outputs", "outputCount", 1, 8, 1, 2, v => $"{v}", rebuild: true),
            Steps("Repeats", "repeatCount", 1, 50, 1, 1, v => $"{v}x"),
            Steps("Delay", "delayMs", 0, 5000, 50, 250, v => $"{v} ms")),
        "utility.delay" => Rows(Steps("Delay", "delayMs", 0, 10000, 50, 500, v => $"{v} ms")),
        "utility.merge" => Note("Fires whenever any linked trigger fires."),
        "utility.toggle" => Toggle(),
        "utility.counter" => Counter(),
        "utility.sequence" => Sequence(),
        "utility.latch" => Latch(),
        "utility.condition" => Condition(),
        "utility.variable" => Variable(),
        "source.staticLabel" => StaticLabel(),
        "source.currentTime" => CurrentTime(),
        "source.roster" => RosterSource(),
        "source.consoleImport" => ConsoleSource(),
        "source.wirelessImport" => WirelessSource(),
        _ => null,
    };

    /// <summary>One line that says what a node does, for when it's zoomed out.</summary>
    public static string? Brief(AutomationGraph graph, GraphNode node)
    {
        var s = graph.Settings(node);
        switch (node.Kind.Key)
        {
            case "moduleGroup.keystrokeTrigger": return AutomationRuntime.Shortcut(s) is { Length: > 0 } keys ? keys : "Not Set";
            case "moduleGroup.time": return s.Str("mode") == "atTime" ? $"At {s.Str("timeOfDay")}" : $"Every {OnBlack.Format(s.Num("intervalSeconds") ?? 60)} sec";
            case "moduleGroup.appState": return Choices.Name(Choices.AppStates, s.Str("eventKind"));
            case "moduleGroup.pcoItemChanged": return Choices.Name(Choices.PlanEvents, s.Str("event") ?? "planUpdated");
            case "action.oscSend": return $"{s.Str("address")} to {s.Str("targetIP")}:{s.Int("targetPort")}";
            case "action.midiSend": return SendText.Midi(Midi.Bytes(s));
            case "action.httpRequest": return s.Str("urlString") is { Length: > 0 } url ? $"{s.Str("method")} {url}" : null;
            case "action.notify" or LanNotice.Key: return s.Str("message") is { Length: > 0 } message ? message : s.Str("title");
            case "action.appControl": return Choices.Name(Choices.AppCommands, Choices.AppCommand(s));
            case "utility.delay": return $"Waits {Math.Max(0, s.Int("delayMs") ?? 0)} ms";
            case "utility.repeater":
                int outputs = Math.Clamp(s.Int("outputCount") ?? 1, 1, 8);
                return $"{outputs} output{(outputs == 1 ? "" : "s")} • {s.Int("repeatCount") ?? 1}× every {Math.Max(0, s.Int("delayMs") ?? 0)} ms";
            case "utility.condition":
                string source = s.Str("sourceKind") != "variable" ? Choices.Name(Choices.ConditionSources, s.Str("sourceKind"))
                    : s.Str("variableNodeId") is { } id && graph.Nodes.TryGetValue(id, out var variable) ? $"Variable {graph.VariableName(variable)}" : "No variable selected";
                return $"{source} {Choices.Name(Choices.Operators, s.Str("operator"))} {Compared(graph, s) switch
                {
                    "text" => $"“{s.Str("comparisonText")}”", "number" => (s.Num("comparisonNumber") ?? 0).ToString(CultureInfo.CurrentCulture),
                    "boolean" => s.Bool("comparisonBoolean") == false ? "false" : "true", _ => "",
                }}".TrimEnd();
            case "moduleGroup.timecodeTrigger":
                return s.Str("event") is "started" or "stopped" ? NameOf(TimecodeTrigger.Events, s.Str("event")) : $"At {s.Str("timecode")}";
            case "moduleGroup.dbThreshold":
                return $"{NameOf(Metrics, s.Str("metric") ?? "spl")} {(s.Str("comparison") == "below" ? "below" : "above")} {OnBlack.Format(s.Num("threshold") ?? 70)} dB";
            case "moduleGroup.shure" or "moduleGroup.sennheiser":
                return NameOf(WirelessTrigger.ShureKinds, WirelessTrigger.From(s, node.Kind.Key == "moduleGroup.shure").Kind);
            case "moduleGroup.musicPlayer": return $"{MusicApps.From(s.Str("app")).Title()}: {NameOf(MusicEventNames, s.Str("event") ?? "trackChanged")}";
            case "moduleGroup.dawTransportTrigger": return NameOf(DawEvents, s.Str("event") ?? "playStarted");
            case "moduleGroup.proPresenterTrigger": return NameOf(ProPresenterChanges.Events, s.Str("event") ?? "slideChanged");
            case "action.proPresenterTrigger": return ProPresenterCommand.From(s).Describe(s);
            case "action.resolumeTrigger": return ResolumeTarget.From(s) is { IsChosen: true } target ? $"Fire {target.Label}" : "Nothing chosen";
            case "moduleGroup.valueTrigger":
                var rule = Relay.Core.SharedValues.ValueRule.From(s);
                return !rule.HasValue ? "Nothing chosen" : $"{Relay.Core.SharedValues.ValueTokens.Name(rule.Token)} {NameOf(Relay.Core.SharedValues.ValueRule.Rules, rule.Rule).ToLowerInvariant()}{(rule.Rule == "changes" ? "" : " " + rule.Comparison.Trim())}";
            case CompanionAction.Key: return CompanionAction.From(s).Summary;
            case LightAction.Key: return LightAction.From(s) is { Problem: null } light ? light.Text : "Nothing chosen";
            case "action.klang": return KlangAction.From(s).Summary;
            case "action.musicPlayer": return MusicAction.From(s).Summary;
            default: return null;
        }
    }

    private static string NameOf((string Value, string Name)[] names, string? value) => names.FirstOrDefault(n => n.Value == value).Name ?? names[0].Name;

    // Building blocks

    private static StackPanel Rows(params Control?[] rows)
    {
        var column = OnBlack.Column(9);
        foreach (var row in rows) if (row is not null) column.Children.Add(row);
        return column;
    }

    private static TextBlock Note(string text, IBrush? color = null) => OnBlack.Wrapped(text, 11, color);

    private static Grid Wide(string label, Control control)
    {
        Grid.SetColumn(control, 1);
        return new Grid { ColumnDefinitions = new ColumnDefinitions("104,*"), Children = { OnBlack.Text(label, 12, 400, OnBlack.Secondary), control } };
    }

    private TextBox Text(string key, string name, string? hint = null, bool multiline = false)
    {
        var box = OnBlack.Field(name, settings.Str(key) ?? "", value => Set(key, value), hint, multiline);
        if (multiline) box.MinHeight = 64;
        return box;
    }

    private StackPanel Number(string name, string key, double min, double max, double usual, string unit = "", double width = 76)
    {
        var box = PlainNumber(OnBlack, name, settings.Num(key) ?? usual, min, max, false, v => Set(key, v), width);
        return unit.Length == 0 ? OnBlack.Row(0, box) : OnBlack.Row(6, box, OnBlack.Text(unit, 11, 400, OnBlack.Secondary));
    }

    /// <summary>A number that is saved as it's typed, so Run uses what's on screen. It goes back when left with something else in it.</summary>
    internal static TextBox PlainNumber(Look ui, string name, double value, double min, double max, bool whole, Action<double> changed, double width = 76)
    {
        static string Show(double v) => v.ToString("0.######", CultureInfo.CurrentCulture);
        double current = value;
        var box = ui.Field(name, Show(value), text =>
        {
            if (!double.TryParse(text, out double typed) || !double.IsFinite(typed) || typed < min || typed > max || whole && typed != Math.Truncate(typed) || typed == current) return;
            changed(current = typed);
        });
        (box.Width, box.MinWidth, box.TextAlignment) = (width, 0, TextAlignment.Right);
        box.LostFocus += (_, _) => box.Text = Show(current);
        return box;
    }

    private StackPanel Whole(string name, string key, int min, int max, int usual, double width = 76) =>
        OnBlack.Row(0, PlainNumber(OnBlack, name, settings.Int(key) ?? usual, min, max, true, v => Set(key, (int)v), width));

    /// <summary>A whole number that can be left empty, for any.</summary>
    private TextBox Optional(string name, string key, int min, int max, string hint = "Any")
    {
        int? current = settings.Int(key);
        string Show() => current?.ToString(CultureInfo.InvariantCulture) ?? "";
        var box = OnBlack.Field(name, Show(), text =>
        {
            int? typed = int.TryParse(text, out int number) ? number : null;
            if (typed is null && text.Trim().Length > 0 || typed < min || typed > max || typed == current) return;
            current = typed;
            Set(key, typed);
        }, hint);
        (box.Width, box.MinWidth) = (90, 0);
        box.LostFocus += (_, _) => box.Text = Show();
        return box;
    }

    private Grid Switch(string label, string key, bool usual, SessionChange kind = SessionChange.Content) =>
        OnBlack.Split(OnBlack.Text(label, 12), OnBlack.Switch(label, settings.Bool(key) ?? usual, on => Set(key, on, kind)));

    private ComboBox Pick(string name, (string Value, string Name)[] choices, string selected, Action<string> pick)
    {
        var box = OnBlack.Choice(name, choices.Any(c => c.Value == selected) ? choices : [.. choices, (selected, selected)], selected, pick);
        box.HorizontalAlignment = HorizontalAlignment.Stretch;
        return box;
    }

    private ComboBox Pick(string name, string key, (string Value, string Name)[] choices, string usual) =>
        Pick(name, choices, settings.Str(key) ?? usual, v => Set(key, v, Rebuild));

    /// <summary>A number with − and + beside it, like the Mac's stepper.</summary>
    private Grid Steps(string label, string key, int min, int max, int step, int usual, Func<int, string> show, bool rebuild = false)
    {
        int value = settings.Int(key) ?? usual;
        var text = OnBlack.Text(show(value), 12.5, 500);
        (text.MinWidth, text.TextAlignment) = (64, TextAlignment.Right);
        text.FontFeatures = FontFeatureCollection.Parse("tnum");
        AutomationProperties.SetName(text, label);
        void Move(int by)
        {
            // A value from the Mac that's between steps moves to the next one.
            int next = Math.Clamp(by > 0 ? (value / step + 1) * step : (value + step - 1) / step * step - step, min, max);
            if (next == value) return;
            value = next;
            text.Text = show(value);
            Set(key, value, rebuild ? Rebuild : SessionChange.Content);
        }
        Button Step(string sign, string tip, int by)
        {
            var button = OnBlack.Button(OnBlack.Text(sign, 15, 600), () => Move(by), $"{tip} {label.ToLowerInvariant()}", 6, OnBlack.Fill);
            (button.Width, button.Height, button.Padding) = (28, 24, default);
            // Holding it keeps going.
            var again = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(400) };
            again.Tick += (_, _) => { again.Interval = TimeSpan.FromMilliseconds(60); if (button.IsPressed) Move(by); else again.Stop(); };
            button.PropertyChanged += (_, e) => { if (e.Property == Button.IsPressedProperty && button.IsPressed && !rebuild) { again.Interval = TimeSpan.FromMilliseconds(400); again.Start(); } };
            button.DetachedFromVisualTree += (_, _) => again.Stop();
            return button;
        }
        return OnBlack.Split(OnBlack.Text(label, 12), OnBlack.Row(6, text, Step("−", "Lower", -1), Step("+", "Raise", 1)));
    }

    private TextBlock Live(Func<string> text, double size = 11, IBrush? color = null)
    {
        var block = OnBlack.Text(text(), size, 400, color ?? OnBlack.Secondary);
        block.TextWrapping = TextWrapping.Wrap;
        live.Add(() => block.Text = text());
        return block;
    }

    private static string Clock(DateTime? at) => at?.ToString("T") ?? "—";

    private TextBlock Fired(string word) => Live(() => Runtime.Fires(node.Id) is { } f ? $"{word}: {f.Count} • Last: {Clock(f.Last)}" : $"{word}: 0 • Last: —");

    // Triggers

    private StackPanel Manual()
    {
        var fire = OnBlack.Button(OnBlack.Row(6, OnBlack.Icon(NodeIcons.Bolt, 12, Brushes.White, true), OnBlack.Text("Fire Trigger", 12.5, 600, Brushes.White)), () => view.Fire(node), null, 7, OnBlack.Accent);
        fire.HorizontalAlignment = HorizontalAlignment.Left;
        // Works in Live Mode too, where the rest of the settings don't.
        AutomationProperties.SetName(fire, "Fire Trigger");
        return Rows(fire, Fired("Fired"));
    }

    private StackPanel Keystroke()
    {
        bool isSet = AutomationRuntime.Shortcut(settings).Length > 0;
        var shown = new Border
        {
            Child = OnBlack.Text(isSet ? AutomationRuntime.Shortcut(settings) : "Not Set", 12.5, 600), Padding = new(10, 6), CornerRadius = new(8), Background = OnBlack.Fill, MinWidth = 90,
        };
        var words = (TextBlock)shown.Child;
        var hint = Note("Press the shortcut to assign it. Esc cancels.");
        hint.IsVisible = false;
        Button record = null!;
        void Show(bool recording)
        {
            hint.IsVisible = recording;
            record.Content = OnBlack.Row(5, OnBlack.Icon(recording ? Icons.Close : Icons.Record, 11, recording ? OnBlack.Primary : OnBlack.Red), OnBlack.Text(recording ? "Cancel" : "Record", 12, 500));
            words.Text = recording ? "Press keys…" : isSet ? AutomationRuntime.Shortcut(settings) : "Not Set";
        }
        void Heard(string key, Relay.Core.Automation.KeyModifiers held)
        {
            view.StopRecording();
            Change("shortcut", s =>
            {
                s["keyEquivalent"] = key;
                Hold(s, held);
            }, Rebuild);
        }
        record = OnBlack.Button(new Panel(), () =>
        {
            if (hint.IsVisible) view.StopRecording();
            else
            {
                view.Record(Heard, () => Show(false));
                Show(true);
            }
        }, null, 7, OnBlack.Fill);
        AutomationProperties.SetName(record, "Record shortcut");
        Show(false);
        var row = OnBlack.Row(8, shown, record);
        if (isSet) row.Children.Add(OnBlack.Glyph(Icons.Close, "Clear shortcut", () => Set("keyEquivalent", "", Rebuild)));
        // Command and Control are the same key here, so there's one switch for them.
        Grid Modifier(string label, string key, bool on) => OnBlack.Split(OnBlack.Text(label, 12), OnBlack.Switch(label, on, value => Change("shortcut", s =>
        {
            s[key] = value;
            if (key == "requiresCommand") s["requiresControl"] = false;
        }, Rebuild)));
        return Rows(OnBlack.Text("Shortcut", 11, 400, OnBlack.Secondary), row, hint,
            Modifier("Ctrl", "requiresCommand", (settings.Bool("requiresCommand") ?? true) || settings.Bool("requiresControl") == true),
            Modifier("Shift", "requiresShift", settings.Bool("requiresShift") == true),
            Modifier("Alt", "requiresOption", settings.Bool("requiresOption") == true),
            Note("Ctrl is Command on a Mac, and Alt is Option."),
            Switch("Allow Key Repeat", "allowsRepeat", false),
            Wide("Cooldown", Number("Cooldown", "cooldownSeconds", 0, 86400, 0, "sec")), Fired("Fired"));
    }

    private static void Hold(JsonObject s, Relay.Core.Automation.KeyModifiers held)
    {
        s["requiresCommand"] = held.HasFlag(Relay.Core.Automation.KeyModifiers.Ctrl);
        s["requiresControl"] = false;
        s["requiresShift"] = held.HasFlag(Relay.Core.Automation.KeyModifiers.Shift);
        s["requiresOption"] = held.HasFlag(Relay.Core.Automation.KeyModifiers.Alt);
    }

    private StackPanel OscReceive()
    {
        bool own = settings.Bool("useCustomPort") == true;
        int Port() => Now.Bool("useCustomPort") == true ? Now.Int("customListenPort") ?? 9000 : view.Automations.OscPort;
        var refused = Live(() => view.Automations.IsOscRefused(Port()) ? $"Another program is using port {Port()}, so Relay can’t listen on it." : "", 11, NodeCard.Orange);
        live.Add(() => refused.IsVisible = refused.Text?.Length > 0);
        return Rows(
            Note("Listening is controlled globally in Settings › OSC & Timecode. These fields only define what this node matches."),
            Switch("Override global listen port", "useCustomPort", false, Rebuild),
            own ? Wide("Listen", Whole("Port", "customListenPort", 1, 65535, 9000)) : Note($"Global: {view.Automations.OscPort}"),
            Wide("Address", OptionalText("addressFilter", "Address", "/any/address")),
            refused,
            Live(() => Seen("Packets", "packets", view.Automations.OscSeen(Port()))));
    }

    private TextBox OptionalText(string key, string name, string hint) => OnBlack.Field(name, settings.Str(key) ?? "", v => Set(key, v.Trim().Length > 0 ? v : null), hint);

    private static string Seen(string word, string plain, (int Count, DateTime Last)? seen) => seen is not { } s ? $"No recent {plain} • {word}: 0 • Last: —"
        : $"{(DateTime.Now - s.Last < TimeSpan.FromSeconds(5) ? "Receiving" : $"No recent {plain}")} • {word}: {s.Count} • Last: {Clock(s.Last)}";

    private StackPanel MidiReceive()
    {
        string kind = settings.Str("messageType") ?? "programChange";
        return Rows(
            Note("Listening is controlled globally in Settings › MIDI. These fields only define what this node matches."),
            view.Automations.ListensToMidi ? null : Note("MIDI is currently disabled globally.", NodeCard.Orange),
            Wide("Type", Pick("Type", "messageType", [.. Choices.MidiKinds, ("any", "Any")], "programChange")),
            kind == "programChange" ? Wide("Program", Optional("Program", "programFilter", 0, 127)) : null,
            kind is "noteOn" or "noteOff" ? Wide("Note", Optional("Note", "noteFilter", 0, 127)) : null,
            kind == "controlChange" ? Wide("CC", OnBlack.Row(8, Optional("CC number", "ccNumberFilter", 0, 127, "Number"), OnBlack.Text("Val", 12, 400, OnBlack.Secondary), Optional("CC value", "ccValueFilter", 0, 127))) : null,
            kind == "sysex" ? Wide("SysEx", OptionalText("sysexPrefixHex", "SysEx prefix", "Hex prefix (optional)")) : null,
            kind is "sysex" or "any" ? null : Wide("Channel", Optional("Channel", "channelFilter", 1, 16)),
            Live(() => Seen("Messages", "messages", view.Automations.MidiSeen)));
    }

    private StackPanel Time()
    {
        bool atTime = settings.Str("mode") == "atTime";
        TextBox At()
        {
            string saved = settings.Str("timeOfDay") ?? "09:00";
            var box = OnBlack.Field("Time of day", saved, text =>
            {
                if (TimeOnly.TryParseExact(text.Trim(), ["H:mm", "HH:mm"], CultureInfo.InvariantCulture, DateTimeStyles.None, out var time))
                    Set("timeOfDay", saved = time.ToString("HH:mm", CultureInfo.InvariantCulture));
            }, "HH:mm");
            (box.Width, box.HorizontalAlignment) = (90, HorizontalAlignment.Left);
            box.LostFocus += (_, _) => box.Text = saved;
            return box;
        }
        return Rows(OnBlack.Text("Time Trigger", 11, 400, OnBlack.Secondary),
            Wide("Mode", Pick("Mode", "mode", [("interval", "Interval"), ("atTime", "At Time")], "interval")),
            atTime ? Wide("Time", At()) : Wide("Every", Number("Every, in seconds", "intervalSeconds", 1, 604800, 60, "sec")),
            Wide("Cooldown", Number("Cooldown", "cooldownSeconds", 0, 604800, 0, "sec")), Fired("Fired"));
    }

    private StackPanel AppState() => Rows(
        Wide("Event", Pick("Event", "eventKind", Choices.AppStates, "enterLiveMode")),
        Wide("Cooldown (s)", Number("Cooldown", "cooldownSeconds", 0, 86400, 0)), Fired("Fired"));

    private StackPanel PlanningCenterTrigger()
    {
        // Without the setting, it's from before there was a choice.
        string kind = settings.Str("event") ?? "planUpdated";
        bool isLive = kind != "planUpdated";
        string filter = (settings.Str("titleFilter") ?? "").Trim();
        var titles = view.Session.File!.Tabs.SelectMany(Automations.PlanTitles).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        (string, string)[] items = [("", isLive ? "Any item" : "Any plan update"), .. titles.Select(t => (t, t))];
        if (filter.Length > 0 && !titles.Contains(filter, StringComparer.OrdinalIgnoreCase)) items = [.. items, (filter, filter)];
        string selected = items.FirstOrDefault(i => string.Equals(i.Item1, filter, StringComparison.OrdinalIgnoreCase)).Item1 ?? filter;
        string item = filter.Length == 0 ? "" : $" \"{filter}\"";
        return Rows(
            Wide("Event", Pick("Event", "event", Choices.PlanEvents, kind)),
            OnBlack.Text(isLive ? "Only for the item" : "Only fire when plan includes", 12, 400, OnBlack.Secondary),
            Pick("Plan item", items, selected, v => Set("titleFilter", v, Rebuild)),
            titles.Count == 0 ? Note("No Planning Center plan loaded yet") : null,
            Wide("Cooldown (s)", Number("Cooldown", "cooldownSeconds", 0, 86400, 0)),
            Note(kind switch
            {
                "liveItemChanged" => $"Fires when Planning Center LIVE moves to{(filter.Length == 0 ? " another item" : item)}, for the tab's plan. Relay checks LIVE every few seconds, so it can fire up to 5 s late. The new item's title is the payload.",
                "liveItemOverran" => $"Fires once when the LIVE item{item} reaches the end of its planned length.",
                _ => filter.Length == 0 ? "Fires whenever the plan is loaded or refreshed in Relay." : $"Fires only when the loaded plan contains \"{filter}\".",
            }), Fired("Fired"));
    }

    private StackPanel Words()
    {
        // The tab this node came from, whose Live Transcription tiles it hears.
        var tab = view.Session.File!.Tabs.FirstOrDefault(t => Json.SameId(AutomationGraph.TileNodeId(t.Id, node.Kind.Key), node.Id));
        var inputs = view.Automations.Gear.Connections.TranscriptionInputs;
        var sources = tab is null ? [] : tab.Tiles.SelectMany(t => t.Modules).Where(m => m.Type == "liveTranscription").SelectMany(m => TranscriptionSettings.From(m).Sources).ToList();
        void Edit(string key, Action<JsonArray> change, SessionChange kind) => Change(key, s =>
        {
            if (s.Arr("rules") is not { } all) s["rules"] = all = [];
            change(all);
        }, kind);
        var column = Rows(OnBlack.Text("Trigger Words", 11, 400, OnBlack.Secondary));
        var rules = (settings.Arr("rules") ?? []).OfType<JsonObject>().ToList();
        for (int i = 0; i < rules.Count; i++)
        {
            int index = i;
            var rule = rules[i];
            string id = rule.Str("id") ?? "", name = $"Rule {i + 1}";
            void Save(string key, JsonNode value, SessionChange kind = SessionChange.Content) => Edit($"rule-{id}-{key}", all => ((JsonObject)all[index]!)[key] = value, kind);
            var phrase = OnBlack.Field($"{name} phrase", rule.Str("phrase") ?? "", _ => { }, "Phrase");
            // The output beside the card has the phrase on it, so that's redrawn once it's finished.
            void Commit() { if (phrase.Text != (rule.Str("phrase") ?? "")) Save("phrase", phrase.Text ?? "", Rebuild); }
            phrase.LostFocus += (_, _) => Commit();
            phrase.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Commit(); } };
            var remove = OnBlack.Glyph(Icons.Trash, $"Remove {name}", () => view.Session.EditBoard("Remove Rule", g =>
            {
                if (!g.Nodes.TryGetValue(node.Id, out var n)) return;
                g.SettingsToEdit(n).Arr("rules")?.RemoveAt(index);
                g.Unlink(l => string.Equals(l.FromPort, Ports.Rule(node.Id, id), StringComparison.OrdinalIgnoreCase));
            }), size: 12);
            var body = Rows(new DockPanel { HorizontalSpacing = 6, Children = { Docked(remove), phrase } },
                OnBlack.Segments([("contains", "Contains", ""), ("wholeWord", "Whole word", "")], rule.Str("matchMode") ?? "contains", v => Save("matchMode", v, Rebuild)),
                OnBlack.Split(OnBlack.Text("Final only", 12), OnBlack.Switch($"{name} final only", rule.Bool("finalOnly") ?? true, on => Save("finalOnly", on))),
                Wide("Cooldown", OnBlack.Row(6, PlainNumber(OnBlack, $"{name} cooldown", rule.Num("cooldownSeconds") ?? 2, 0, 86400, false, v => Save("cooldownSeconds", v)), OnBlack.Text("sec", 11, 400, OnBlack.Secondary))));
            if (sources.Count > 1)
            {
                body.Children.Add(OnBlack.Text("Sources", 11, 400, OnBlack.Secondary));
                var chosen = (rule.Arr("sourceIds") ?? []).OfType<JsonValue>().Select(v => v.TryGetValue(out string? s) ? s : null).OfType<string>().ToList();
                foreach (var source in sources)
                    body.Children.Add(OnBlack.Split(OnBlack.Text(source.Name(inputs), 12), OnBlack.Switch($"{name} hears {source.Name(inputs)}", chosen.Count == 0 || chosen.Any(c => Json.SameId(c, source.Id)), on =>
                    {
                        // No list means all of them.
                        var next = (chosen.Count == 0 ? sources.Select(s => s.Id) : chosen).Where(c => !Json.SameId(c, source.Id)).ToList();
                        if (on) next.Add(source.Id);
                        if (sources.All(s => next.Any(n => Json.SameId(n, s.Id)))) next = [];
                        else if (next.Count == 0) { view.RebuildCards(); return; }
                        Save("sourceIds", new JsonArray([.. next.Select(n => (JsonNode)n)]), Rebuild);
                    })));
            }
            column.Children.Add(new Border { Child = body, Padding = new(8), CornerRadius = new(8), Background = OnBlack.White(0.06) });
        }
        var add = OnBlack.Button(OnBlack.Row(5, OnBlack.Icon(Icons.Plus, 11), OnBlack.Text("Add Rule", 12, 500)), () => Edit("rule-add", all => all.Add(new JsonObject
        {
            ["id"] = Json.NewId(), ["phrase"] = "", ["matchMode"] = "contains", ["sourceIds"] = new JsonArray(), ["finalOnly"] = false, ["cooldownSeconds"] = 2.0, ["debounceSeconds"] = 0.0,
        }), Rebuild), null, 7, OnBlack.Fill);
        add.HorizontalAlignment = HorizontalAlignment.Left;
        column.Children.Add(add);
        column.Children.Add(Fired("Fired"));
        return column;

        static Control Docked(Control control)
        {
            DockPanel.SetDock(control, Dock.Right);
            return control;
        }
    }

    /// <summary>A Word Trigger added by hand on a Mac, which shares the rules of a tab's own Word Trigger.</summary>
    private static StackPanel SharedWords() => Rows(Note("This node shares its rules with the Word Trigger that comes with a tab's Live Transcription tile. Change them there."));

    // Actions

    private static readonly (string, string)[] ArgumentTypes =
    [
        ("int32", "Int32"), ("float32", "Float32"), ("string", "String"), ("blobBase64", "Blob"), ("true", "True"), ("false", "False"),
        ("null", "Null"), ("impulse", "Impulse"), ("timetag", "Timetag"),
    ];

    private StackPanel OscSend()
    {
        var list = OnBlack.Column(6);
        var arguments = (settings.Arr("arguments") ?? []).OfType<JsonObject>().ToList();
        void Edit(string key, Action<JsonArray> change, SessionChange kind) => Change(key, s =>
        {
            if (s.Arr("arguments") is not { } all) s["arguments"] = all = [];
            change(all);
        }, kind);
        for (int i = 0; i < arguments.Count; i++)
        {
            int index = i;
            var value = arguments[i].Obj("value") ?? [];
            string type = value.Str("type") ?? "int32";
            var picker = Pick($"Argument {index + 1} type", ArgumentTypes, type, t => Edit("argument-type", all => ((JsonObject)all[index]!)["value"] = Empty(t), Rebuild));
            picker.Width = 104;
            string saved = value[type] switch { JsonValue v => v.ToString(), _ => "" };
            Control field = type is "true" or "false" or "null" or "impulse" ? OnBlack.Text("No value", 11, 400, OnBlack.Secondary)
                : OnBlack.Field($"Argument {index + 1} value", saved, text =>
                {
                    if (Parse(type, text) is { } parsed) Edit($"argument-{index}", all => ((JsonObject)all[index]!)["value"] = new JsonObject { ["type"] = type, [type] = parsed }, SessionChange.Content);
                }, type switch { "blobBase64" => "Base64", "timetag" => "Timetag", _ => "Value" });
            void Move(int by) => Edit("argument-move", all =>
            {
                var moved = all[index];
                all.RemoveAt(index);
                all.Insert(index + by, moved);
            }, Rebuild);
            var up = OnBlack.Glyph(Icons.ChevronDown, $"Move argument {index + 1} up", () => Move(-1), size: 10);
            up.RenderTransform = new ScaleTransform(1, -1);
            var down = OnBlack.Glyph(Icons.ChevronDown, $"Move argument {index + 1} down", () => Move(1), size: 10);
            (up.IsEnabled, down.IsEnabled) = (index > 0, index < arguments.Count - 1);
            var row = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), ColumnSpacing = 6 };
            Control[] cells = [picker, field, OnBlack.Row(0, up, down, OnBlack.Glyph(Icons.Trash, $"Delete argument {index + 1}", () => Edit("argument-delete", all => all.RemoveAt(index), Rebuild), size: 11))];
            for (int c = 0; c < cells.Length; c++)
            {
                Grid.SetColumn(cells[c], c);
                row.Children.Add(cells[c]);
            }
            list.Children.Add(row);
        }
        var add = OnBlack.Button(OnBlack.Row(5, OnBlack.Icon(Icons.Plus, 11), OnBlack.Text("Add Argument", 12, 500)),
            () => Edit("argument-add", all => all.Add(new JsonObject { ["id"] = Json.NewId(), ["value"] = Empty("int32") }), Rebuild), null, 7, OnBlack.Fill);
        add.HorizontalAlignment = HorizontalAlignment.Left;
        return Rows(OnBlack.Text("Send OSC", 11, 400, OnBlack.Secondary),
            Wide("IP", Text("targetIP", "Target IP", "127.0.0.1")), Wide("Port", Whole("Target port", "targetPort", 1, 65535, 9000)),
            Wide("Address", Text("address", "OSC address", "/address")), OnBlack.Text("Arguments", 12, 400, OnBlack.Secondary), arguments.Count > 0 ? list : null, add);
    }

    private static JsonObject Empty(string type)
    {
        var value = new JsonObject { ["type"] = type };
        JsonNode? usual = type switch { "int32" or "timetag" => 0, "float32" => 0.0, "string" or "blobBase64" => "", _ => null };
        if (usual is not null) value[type] = usual;
        return value;
    }

    /// <summary>Null for something half typed, which isn't saved.</summary>
    private static JsonNode? Parse(string type, string text) => type switch
    {
        "int32" => int.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out int i) ? i : null,
        "float32" => double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out double f) && float.IsFinite((float)f) ? f : null,
        "timetag" => ulong.TryParse(text, NumberStyles.Integer, CultureInfo.InvariantCulture, out ulong t) ? t : null,
        "blobBase64" => Convert.TryFromBase64String(text, new byte[text.Length], out _) ? text : null,
        _ => text,
    };

    private static readonly (string, string)[] Channels = [.. Enumerable.Range(1, 16).Select(c => ($"{c}", $"Ch {c}"))];

    private StackPanel MidiSend()
    {
        string kind = settings.Str("messageKind") ?? "noteOn";
        return Rows(OnBlack.Text("Send MIDI", 11, 400, OnBlack.Secondary),
            Wide("Device", MidiDevice(OnBlack, view.Automations.Midi, settings.Int("destinationUniqueID"), v => Set("destinationUniqueID", v, Rebuild), view.RebuildCards)),
            Wide("Type", Pick("Message type", "messageKind", Choices.MidiKinds, "noteOn")),
            kind == "sysex" ? null : Wide("Channel", Pick("Channel", Channels, $"{settings.Int("channel") ?? 1}", v => Set("channel", int.Parse(v, CultureInfo.InvariantCulture)))),
            kind is "noteOn" or "noteOff" ? Wide("Note", Whole("Note", "note", 0, 127, 60)) : null,
            kind is "noteOn" or "noteOff" ? Wide("Velocity", Whole("Velocity", "velocity", 0, 127, 100)) : null,
            kind == "programChange" ? Wide("Program", Whole("Program", "program", 0, 127, 0)) : null,
            kind == "controlChange" ? Wide("CC", Whole("CC", "control", 0, 127, 1)) : null,
            kind == "controlChange" ? Wide("Value", Whole("Value", "value", 0, 127, 0)) : null,
            kind == "sysex" ? Wide("SysEx", Text("sysexHex", "SysEx bytes", "F0 7E 7F 09 01 F7")) : null);
    }

    /// <summary>The list of MIDI destinations. One that isn't here, such as one picked on a Mac, stays picked and says so.</summary>
    public static Control MidiDevice(Look ui, IMidiPorts midi, int? chosen, Action<JsonNode?> pick, Action refresh)
    {
        (int?, string)[] choices = [(null, "Default"), .. midi.Outputs.Select(o => ((int?)o.Id, o.Name))];
        if (chosen is not null && choices.All(c => c.Item1 != chosen)) choices = [.. choices, (chosen, "Not on this computer")];
        var box = ui.Choice("MIDI destination", choices, chosen, v => pick(v));
        box.HorizontalAlignment = HorizontalAlignment.Stretch;
        return ui.Split(box, ui.Plain("Refresh", () => { midi.Refresh(); refresh(); }));
    }

    private StackPanel Http() => Rows(
        TokenText("urlString", "URL", "https://example.com/webhook"),
        Wide("Method", Pick("Method", "method", [("GET", "GET"), ("POST", "POST"), ("PUT", "PUT"), ("PATCH", "PATCH"), ("DELETE", "DELETE")], "POST")),
        TokenText("headersJSON", "Headers JSON (optional)", "Headers JSON (optional)", true), TokenText("body", "Body (optional)", "Body (optional)", true),
        Wide("Timeout (s)", Number("Timeout", "timeoutSeconds", 1, 600, 10)));

    private StackPanel Notify() => Rows(OnBlack.Text("Notification", 11, 400, OnBlack.Secondary), Wide("Title", TokenText("title", "Notification title", "Title")),
        Wide("Message", TokenText("message", "Notification message", "Message")), Wide("Duration", Number("Duration", "durationSeconds", 1, 60, 3, "sec")));

    private StackPanel LanNotify()
    {
        var link = view.Modules.Link!;
        string mode = LanNotice.From(settings).Target, peer = settings.Str("peerDeviceId") ?? "";
        Control? who = null;
        if (mode == LanNotice.One)
        {
            var peers = link.Reachable;
            string chosen = link.Named(peer)?.DeviceId ?? peer;
            var choices = peers.Select(p => (p.DeviceId, p.DeviceName)).Prepend(("", "Select Peer")).ToList();
            // One that's away keeps its place, by the name it's linked under.
            if (choices.All(c => c.Item1 != chosen)) choices.Add((chosen, (link.Computers.FirstOrDefault(c => c.DeviceId == chosen)?.DeviceName ?? "Another computer") + " (not on the network)"));
            who = peers.Count == 0 && chosen.Length == 0 ? Note("No LAN peers discovered yet.") : Wide("Peer", Pick("Peer", [.. choices], chosen, v => Set("peerDeviceId", v, Rebuild)));
        }
        return Rows(OnBlack.Text("LAN Notification", 11, 400, OnBlack.Secondary), Wide("Target", Pick("Target", "targetMode", LanNotice.Targets, LanNotice.All)), who,
            mode is LanNotice.Browsers or LanNotice.Everyone ? Note("This PC doesn’t share with web browsers, so only a Mac can reach them.") : null,
            Wide("Title", TokenText("title", "Notification title", "Title")), Wide("Message", TokenText("message", "Notification message", "Message")),
            Wide("Duration", Number("Duration", "durationSeconds", LanNotice.Shortest, LanNotice.Longest, 3, "sec")));
    }

    private static readonly (string, string)[] Commands =
        [.. Choices.AppCommands.Select(c => Choices.CommandsNotOnWindows.Contains(c.Value) ? (c.Value, c.Name + " (not on Windows yet)") : c)];

    private StackPanel AppControl() => Rows(Wide("Action", Pick("In-app action", Commands, Choices.AppCommand(settings), v => Change("command", s => Choices.SetAppCommand(s, v), Rebuild))));

    private (string, string)[] VariableChoices => [("", "Select Variable"), .. graph.Variables.Select(v => (v.Id, graph.VariableName(v)))];

    private StackPanel SetVariable()
    {
        string chosen = settings.Str("targetVariableNodeId") ?? "";
        var target = graph.Variables.FirstOrDefault(v => Json.SameId(v.Id, chosen));
        string type = target is null ? "text" : graph.Settings(target).Str("valueType") ?? "text";
        return Rows(Pick("Variable", VariableChoices, target?.Id ?? "", v => Set("targetVariableNodeId", v.Length > 0 ? v : null, Rebuild)),
            target is null ? Note("Select a variable to set.") : Note($"Type: {Choices.Name(Choices.ValueTypes, type)}"),
            target is null ? null : type switch
            {
                "boolean" => Switch("Value", "booleanValue", false),
                "number" => Wide("Value", Number("Value", "numberValue", -1e15, 1e15, 0, width: 120)),
                "float" => Wide("Value", Number("Value", "numberValue", -1e15, 1e15, 0, width: 120)),
                _ => Wide("Value", TokenText("textValue", "Value", "Value")),
            });
    }

    // Utilities

    private static Button Small(string text, Action action)
    {
        var button = OnBlack.Button(OnBlack.Text(text, 12, 500), action, null, 7, OnBlack.Fill);
        button.HorizontalAlignment = HorizontalAlignment.Left;
        return button;
    }

    private Grid State(string label, Func<string> text) => OnBlack.Split(OnBlack.Text(label, 12, 400, OnBlack.Secondary), Live(text, 12.5, OnBlack.Primary));

    private StackPanel Toggle() => Rows(State("Current state", () => Now.Bool("currentState") == true ? "On" : "Off"),
        Switch("Reset to Off on launch", "resetOnLaunch", false), Note("Each trigger fire alternates between the On and Off output ports."));

    private StackPanel Counter() => Rows(
        OnBlack.Split(OnBlack.Text("Fire after", 12, 400, OnBlack.Secondary), OnBlack.Row(6, Whole("Fire after", "threshold", 1, 9999, 3), OnBlack.Text("triggers", 11, 400, OnBlack.Secondary))),
        State("Count", () => $"{Now.Int("currentCount") ?? 0} / {Now.Int("threshold") ?? 3}"),
        Switch("Reset after firing", "resetAfterFire", true), Switch("Reset to 0 on launch", "resetOnLaunch", false),
        Small("Reset Count", () => Set("currentCount", 0)));

    private StackPanel Sequence() => Rows(Steps("Steps", "stepCount", 2, 8, 1, 3, v => $"{v}", rebuild: true),
        State("Current step", () => $"{(Now.Int("currentStep") ?? 0) + 1} of {Now.Int("stepCount") ?? 3}"), Switch("Reset to step 1 on launch", "resetOnLaunch", false),
        Small("Reset to Step 1", () => Set("currentStep", 0)), Note("Wire output 1 to the first action, output 2 to the second, etc."));

    private StackPanel Latch()
    {
        // Only what's linked into it can open or close it.
        var linked = graph.Links.Where(l => l.IsEnabled && Json.SameId(graph.ToNode(l), node.Id)).Select(l => graph.FromNode(l)).OfType<string>()
            .Where(graph.Nodes.ContainsKey).Distinct(StringComparer.OrdinalIgnoreCase).Select(id => (id, view.NameOf(graph, graph.Nodes[id]))).ToList();
        ComboBox Trigger(string name, string key)
        {
            string chosen = settings.Str(key) ?? "";
            string selected = linked.FirstOrDefault(l => Json.SameId(l.id, chosen)).id ?? "";
            return Pick(name, [("", "None"), .. linked], selected, v => Set(key, v.Length > 0 ? v : null, Rebuild));
        }
        return Rows(State("State", () => Now.Bool("isEnabled") ?? true ? "Enabled (open)" : "Disabled (closed)"),
            Wide("Enable trigger", Trigger("Enable trigger", "enableTriggerNodeId")), Wide("Disable trigger", Trigger("Disable trigger", "disableTriggerNodeId")),
            linked.Count == 0 ? Note("Link the triggers to this node to choose them here.") : null,
            Switch("Reset to Enabled on launch", "resetOnLaunch", false), Note("When disabled, all signal triggers are blocked."));
    }

    /// <summary>What an If / Else compares with: text, number, boolean, or nothing.</summary>
    private static string Compared(AutomationGraph graph, JsonObject s)
    {
        string source = s.Str("sourceKind") ?? "payloadBoolean";
        string kind = source switch
        {
            "payloadText" => "text", "payloadNumber" => "number", "payloadBoolean" => "boolean",
            _ => s.Str("variableNodeId") is { } id && graph.Nodes.TryGetValue(id, out var v) ? graph.Settings(v).Str("valueType") switch { "number" or "float" => "number", "boolean" => "boolean", _ => "text" } : "text",
        };
        return (s.Str("operator"), kind) switch
        {
            ("equals" or "notEquals", _) => kind, ("contains", "text") => "text", ("greaterThan" or "lessThan", "number") => "number", _ => "",
        };
    }

    private StackPanel Condition()
    {
        string chosen = settings.Str("variableNodeId") ?? "";
        var target = graph.Variables.FirstOrDefault(v => Json.SameId(v.Id, chosen));
        return Rows(
            Wide("Source", Pick("Source", "sourceKind", Choices.ConditionSources, "payloadBoolean")),
            settings.Str("sourceKind") == "variable" ? Wide("Variable", Pick("Variable", VariableChoices, target?.Id ?? "", v => Set("variableNodeId", v.Length > 0 ? v : null, Rebuild))) : null,
            Wide("Operator", Pick("Operator", "operator", Choices.Operators, "isTrue")),
            Compared(graph, settings) switch
            {
                "text" => Wide("Text", TokenText("comparisonText", "Comparison Text", "Comparison Text")),
                "number" => Wide("Number", Number("Number", "comparisonNumber", -1e15, 1e15, 0, width: 120)),
                "boolean" => Switch("Expected Boolean", "comparisonBoolean", true),
                _ => null,
            },
            OnBlack.Text("Last Payload", 11, 600, OnBlack.Secondary),
            Live(() => Runtime.LastCheck(node.Id) is not { } last ? "Resolved Input: —\nLast Result: —"
                : $"Message: {last.Payload.Text ?? (last.Payload.Number is { } n ? GraphValues.Number(n, false) : last.Payload.Boolean is { } b ? b ? "true" : "false" : "—")}\nResolved Input: {last.Value}\nLast Result: {(last.Result ? "TRUE" : "FALSE")}"),
            Problem());

        TextBlock Problem()
        {
            var problem = Live(() => Runtime.LastCheck(node.Id)?.Problem ?? "", 11, OnBlack.Red);
            live.Add(() => problem.IsVisible = problem.Text?.Length > 0);
            return problem;
        }
    }

    private StackPanel Variable()
    {
        string type = settings.Str("valueType") ?? "text", name = (settings.Str("name") ?? "").Trim();
        bool linked = graph.DataInput(node.Id) is not null, shared = settings.Str("sharedValueToken") is not null;
        var title = OnBlack.Field("Variable name", settings.Str("name") ?? "", _ => { }, "Variable name");
        // Other nodes list variables by name, so they're redrawn once it's finished rather than at every letter.
        void Commit() { if (title.Text != (Now.Str("name") ?? "")) Set("name", title.Text ?? "", Rebuild); }
        title.LostFocus += (_, _) => Commit();
        title.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Commit(); } };
        // A new manual value takes over from one an automation set.
        void Manual(string key, JsonNode value) => Change(key, s =>
        {
            s[key] = value;
            if (linked) return;
            foreach (string field in new[] { "currentTextValue", "currentNumberValue", "currentBooleanValue", "lastUpdatedAt", "sourceNodeId" }) s.Remove(field);
        });
        Control manual = type switch
        {
            "number" or "float" => Wide("Manual value", OnBlack.Row(0, PlainNumber(OnBlack, "Manual value", settings.Num("manualNumberValue") ?? 0, -1e15, 1e15, type == "number", v => Manual("manualNumberValue", v), 120))),
            "boolean" => OnBlack.Split(OnBlack.Text("Manual value", 12), OnBlack.Switch("Manual value", settings.Bool("manualBooleanValue") ?? false, on => Manual("manualBooleanValue", on))),
            _ => Wide("Manual value", OnBlack.Field("Manual value", settings.Str("manualTextValue") ?? "", v => Manual("manualTextValue", v), "Manual value")),
        };
        manual.IsEnabled = !shared;
        return Rows(title, Wide("Type", Pick("Type", "valueType", Choices.ValueTypes, "text")), manual,
            Followed(),
            linked && !shared ? Note("Manual value overridden by linked input.") : null,
            name.Length == 0 ? Note("Variable name is required.", NodeCard.Orange) : graph.IsVariableNameTaken(name, node.Id) ? Note("Variable name must be unique within this tab.", NodeCard.Orange) : null,
            Note("Variables store values — they don't trigger actions when updated. Use a Condition node to act on a variable's value."),
            OnBlack.Text("Current value", 11, 400, OnBlack.Secondary),
            new Border { Padding = new(10, 8), CornerRadius = new(8), Background = OnBlack.White(0.06), Child = Live(Value, 13, OnBlack.Primary) });

        string Value() => view.Session.Board is { } board && board.Nodes.TryGetValue(node.Id, out var now) && GraphValues.Variable(board, now, Runtime.Now(), Runtime.Sources) is { Length: > 0 } value ? value : "Empty value";
    }

    // Sources

    private StackPanel StaticLabel()
    {
        bool list = settings.Str("mode") == "labelList";
        return Rows(Wide("Mode", Pick("Mode", "mode", [("singleValue", "Single"), ("labelList", "List")], "singleValue")),
            TokenText("label", list ? "Labels" : "Label", list ? "Labels" : "Label", list));
    }

    private StackPanel CurrentTime() => Rows(Wide("Format", Pick("Format", "format", Choices.TimeFormats, "timeOfDay")),
        Live(() => $"Current value: {GraphValues.CurrentTime(Now.Str("format"), Runtime.Now())}"));
}
