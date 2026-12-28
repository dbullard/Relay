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

/// <summary>Settings for the nodes that send to consoles, receivers and lighting desks, and for the People and Planning Center nodes they send from.</summary>
public sealed partial class NodeForm
{
    private const int MostRows = 60;

    private TabModel? TabFor(GraphNode of) => view.TabFor(of);

    /// <summary>Changes something the node keeps outside its settings, such as its list of actions.</summary>
    private void EditPart(string table, Func<JsonNode?, JsonNode?> change, SessionChange kind = Rebuild, string key = "") =>
        view.Session.EditBoard("Edit Node", g => { if (g.Nodes.ContainsKey(node.Id)) g.SetPart(table, node.Id, change(g.Part(table, node.Id)?.DeepClone())); }, kind, $"{node.Id}-{table}{key}");

    private void EditRows(string table, Action<JsonArray> change, SessionChange kind = Rebuild, string key = "") => EditPart(table, saved =>
    {
        var rows = saved as JsonArray ?? [];
        change(rows);
        return rows.Count > 0 ? rows : null;
    }, kind, key);

    private void EditRow(string table, string id, Action<JsonObject> change, SessionChange kind = SessionChange.Content, string key = "") =>
        EditRows(table, rows => { if (rows.OfType<JsonObject>().FirstOrDefault(r => Json.SameId(r.Str("id"), id)) is { } row) change(row); }, kind, id + key);

    /// <summary>Changes the device itself: who has which channel belongs to the console, not to the board.</summary>
    private void EditDevice(DeviceProfile device, Action<JsonObject> change)
    {
        change(device.Json);
        Connections.Put("devices", device);
        view.RebuildCard(node.Id);
    }

    private Grid Device(string label, string kind, string key, string none, Func<DeviceProfile, bool>? fits = null)
    {
        List<(string Value, string Name)> devices = [("", none), .. Connections.Devices.Where(d => d.Kind == kind && (fits is null || fits(d))).Select(d => (d.Id, d.Name.Length > 0 ? d.Name : d.KindName))];
        return Wide(label, GearForms.Pick(label, devices, Chosen(devices, settings.Str(key)), v => Set(key, v.Length > 0 ? v : null, Rebuild)));
    }

    private static StackPanel Heading(string text, params Control[] buttons)
    {
        var row = OnBlack.Row(6, buttons);
        return OnBlack.Column(0, OnBlack.Split(OnBlack.Text(text, 11, 600, OnBlack.Secondary), row));
    }

    // Console

    private StackPanel Console()
    {
        var consoles = Connections.Devices.Where(d => d.Kind == DeviceProfile.Console).ToList();
        string? id = ConsoleNode.Device(graph, node, Connections);
        List<(string Value, string Name)> names = [("", "Select console"), .. consoles.Select(d => (d.Id, d.Name.Length > 0 ? d.Name : d.KindName))];
        var picker = Wide("Console", GearForms.Pick("Console", names, Chosen(names, id), v => EditPart(ConsoleNode.Devices, _ => v.Length > 0 ? v : null)));
        var device = consoles.FirstOrDefault(d => Json.SameId(d.Id, id));
        if (device is null) return Rows(picker, Note(consoles.Count == 0 ? "Add a console in Settings › External Devices." : id is null ? "Choose the console this node sends to." : "Linked console device was removed", NodeCard.Orange));

        var abilities = ConsoleAbilities.Of(device);
        var refused = new[] { (Name: "Planning Center", IsLinked: ConsoleNode.Linked(graph, node, People.Plan) && !abilities.Stores), (Name: "People", IsLinked: ConsoleNode.Linked(graph, node, People.Node) && !abilities.Names) }
            .Where(l => l.IsLinked).Select(l => l.Name).ToList();
        string table = ConsoleNode.TableFor(device);
        var actions = ConsoleNode.List(graph, table, node.Id);
        int moves = table == ConsoleNode.Digico ? ConsoleNode.List(graph, ConsoleNode.DigicoMidi, node.Id).Count : 0;
        var members = abilities.Names && ConsoleNode.Linked(graph, node, People.Node) ? ConsoleNode.Members(graph, node, TabFor) : null;
        var items = abilities.Stores && ConsoleNode.Linked(graph, node, People.Plan) ? ConsoleNode.PlanItems(graph, node, TabFor) : null;

        List<(string, string, string)> sections = [("actions", $"Actions {actions.Count + moves}", "")];
        if (members is not null) sections.Add(("names", $"Assignments {members.Count}", ""));
        if (items is not null) sections.Add(("snapshots", $"Snapshots {items.Count}", ""));
        string shown = view.Sections.GetValueOrDefault(node.Id) is { } last && sections.Any(s => s.Item1 == last) ? last : "actions";
        var tabs = sections.Count == 1 ? null : OnBlack.Segments(sections, shown, v =>
        {
            view.Sections[node.Id] = v;
            view.RebuildCard(node.Id);
        });
        if (tabs is not null) tabs.HorizontalAlignment = HorizontalAlignment.Left;
        return Rows(picker, device.Model is null ? Note("Pick this console’s model in Settings › External Devices.", NodeCard.Orange) : null,
            refused.Count == 0 ? null : Note($"{string.Join(" and ", refused)} {(refused.Count == 1 ? "is" : "are")} linked but this console does not support the data sent. Remove the link to clear this warning.", NodeCard.Orange),
            tabs, shown switch { "names" => Assignments(device, members!), "snapshots" => Snapshots(device, items!), _ => ConsoleActions(device, table, actions) });
    }

    private Button TestButton(string text, string part, bool enabled, string what, DeviceProfile device)
    {
        var button = OnBlack.Plain(text, () => view.RunPart(node, part, what, device), enabled: enabled);
        AutomationProperties.SetName(button, part == "actions" ? text : $"Test {(part == "names" ? "assignments" : "snapshots")}");
        return button;
    }

    /// <summary>The nodes that can set this one off.</summary>
    private List<(string Id, string Name)> TriggersIn => [.. graph.Links.Where(l => l.IsEnabled && Json.SameId(graph.ToNode(l), node.Id)).Select(l => graph.FromNode(l) is { } from ? graph.Nodes.GetValueOrDefault(from) : null)
        .OfType<GraphNode>().Where(n => n.Kind.Role is not (NodeRole.Source or NodeRole.Unknown)).DistinctBy(n => n.Id).Select(n => (n.Id, view.NameOf(graph, n)))];

    private Control ConsoleActions(DeviceProfile device, string table, IReadOnlyList<JsonObject> actions)
    {
        var triggers = TriggersIn.Select(t => t.Name).ToList();
        string runs = triggers.Count == 0 ? "" : $"Runs when {(triggers.Count == 1 ? triggers[0] : string.Join(", ", triggers.Take(triggers.Count - 1)) + " or " + triggers[^1])} fires";
        var moves = table == ConsoleNode.Digico ? ConsoleNode.List(graph, ConsoleNode.DigicoMidi, node.Id) : [];
        int ready = actions.Concat(moves).Count(a => a.Bool("isEnabled") != false);
        var add = OnBlack.Plain("Add Action", () =>
        {
            var made = table switch { ConsoleNode.Qu => QuMidi.Create(), ConsoleNode.Digico => ConsoleNode.NewDigico(), _ => ConsoleNode.NewStandard(device) };
            view.OpenRows.Add(made.Str("id")!);
            EditRows(table, rows => rows.Add(made));
        }, enabled: table != ConsoleNode.Standard || ConsoleAbilities.Of(device).StandardKinds.Any());
        var column = Rows(
            triggers.Count > 0 ? NodeCard.Note(NodeIcons.Bolt, runs, OnBlack.Secondary) : NodeCard.Note(NodeIcons.Bolt, "No trigger linked. These actions won’t run on their own. Link a Trigger node, or click Test to send them now.", NodeCard.Orange),
            Heading(table switch { ConsoleNode.Qu => "Qu Actions", ConsoleNode.Digico => "DiGiCo Actions", _ => "Console Actions" }));
        if (actions.Count == 0) column.Children.Add(Note("No actions yet. Click Add Action to add one."));
        foreach (var action in actions)
            column.Children.Add(ActionRow(table, action, table switch { ConsoleNode.Qu => NameOf(QuMidi.Menu, QuMidi.MenuOf(action)), ConsoleNode.Digico => NameOf(ConsoleNode.DigicoKinds, action.Str("kind")), _ => NameOf(ConsoleNode.StandardKinds, action.Str("kind")) },
                () => ConsoleNode.Summary(Latest(table, action), device), () => ConsoleNode.Problem(Latest(table, action), device),
                () => table switch { ConsoleNode.Qu => QuFields(action, device), ConsoleNode.Digico => DigicoFields(action, device), _ => StandardFields(action, device) }));
        if (table == ConsoleNode.Digico)
        {
            column.Children.Add(Heading("Snapshots over MIDI · Preview", OnBlack.Plain("Add", () =>
            {
                var made = ConsoleNode.NewSnapshotMove(null);
                view.OpenRows.Add(made.Str("id")!);
                EditRows(ConsoleNode.DigicoMidi, rows => rows.Add(made));
            })));
            foreach (var move in moves)
                column.Children.Add(ActionRow(ConsoleNode.DigicoMidi, move, NameOf(ConsoleNode.SnapshotMoves, move.Str("operation")),
                    () => Latest(ConsoleNode.DigicoMidi, move) is var now && now.Str("operation") == "fire" ? $"#{now.Int("snapshotNumber") ?? 1}" : "",
                    () => Latest(ConsoleNode.DigicoMidi, move) is var now && now.Str("operation") == "fire" && (now.Int("snapshotNumber") ?? 1) is < 1 or > 509 ? "Snapshot numbers go from 1 to 509." : null, () => MoveFields(move)));
            column.Children.Add(Note("Sent on MIDI channel 16. Turn on MIDI Received Fires Snapshots on the console (Snapshot Control By MIDI)."));
        }
        column.Children.Add(OnBlack.Split(add, TestButton(ready == 1 ? "Test 1 Action" : $"Test {ready} Actions", "actions", ready > 0, "the console actions", device)));
        return column;
    }

    /// <summary>An action as it is now: a field being typed in doesn't make a new card.</summary>
    private JsonObject Latest(string table, JsonObject action) =>
        view.Session.Board is { } board ? ConsoleNode.List(board, table, node.Id).FirstOrDefault(a => Json.SameId(a.Str("id"), action.Str("id"))) ?? action : action;

    private Border ActionRow(string table, JsonObject action, string title, Func<string> summary, Func<string?> problem, Func<Control> fields)
    {
        string id = action.Str("id") ?? "";
        bool isOn = action.Bool("isEnabled") != false, isOpen = view.OpenRows.Contains(id);
        var enabled = OnBlack.Label(OnBlack.Switch($"{title} enabled", isOn, on => EditRow(table, id, r => r["isEnabled"] = on, Rebuild)), isOn ? "Enabled: runs on trigger and Test" : "Disabled: skipped");
        var words = Live(summary, 11.5);
        (words.TextTrimming, words.TextWrapping, words.VerticalAlignment) = (TextTrimming.CharacterEllipsis, TextWrapping.NoWrap, VerticalAlignment.Center);
        var warning = OnBlack.Icon(Icons.Warning, 12, NodeCard.Orange);
        var why = Live(() => problem() ?? "", 11, NodeCard.Orange);
        void Warn() => why.IsVisible = warning.IsVisible = problem() is not null;
        live.Add(Warn);
        Warn();
        var open = OnBlack.Glyph(isOpen ? Icons.ChevronDown : Icons.ChevronRight, isOpen ? $"Close {title}" : $"Edit {title}", () =>
        {
            if (!view.OpenRows.Remove(id)) view.OpenRows.Add(id);
            view.RebuildCard(node.Id);
        });
        var name = OnBlack.Text(title, 12, 600);
        name.VerticalAlignment = VerticalAlignment.Center;
        var line = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,Auto,*,Auto,Auto"), ColumnSpacing = 8, Opacity = isOn ? 1 : 0.55 };
        foreach (var (control, column) in new Control[] { enabled, name, words, warning, open }.Select((c, i) => (c, i)))
        {
            Grid.SetColumn(control, column);
            line.Children.Add(control);
        }
        var body = OnBlack.Column(8, line);
        if (isOpen)
        {
            body.Children.Add(fields());
            body.Children.Add(why);
            var remove = OnBlack.Plain("Remove", () => EditRows(table, rows => { foreach (var row in rows.OfType<JsonObject>().Where(r => Json.SameId(r.Str("id"), id)).ToList()) rows.Remove(row); }), OnBlack.Red);
            remove.HorizontalAlignment = HorizontalAlignment.Left;
            body.Children.Add(remove);
        }
        return new Border { Child = body, Padding = new(10, 7), CornerRadius = new(8), Background = OnBlack.Fill };
    }

    private TextBox RowNumber(string table, JsonObject action, string name, string key, double min, double max, double usual, bool whole = true, double scale = 1) =>
        PlainNumber(OnBlack, name, (action.Num(key) ?? usual) * scale, min, max, whole, v => EditRow(table, action.Str("id")!, r => r[key] = whole && scale == 1 ? JsonValue.Create((int)v) : JsonValue.Create(v / scale), key: key));

    private static Control Left(Control control)
    {
        control.HorizontalAlignment = HorizontalAlignment.Left;
        return control;
    }

    private static StackPanel Unit(Control control, string unit) => OnBlack.Row(6, control, OnBlack.Text(unit, 11, 400, OnBlack.Secondary));

    /// <summary>A picker of choices for one action.</summary>
    private Grid RowPick(string table, JsonObject action, string label, string key, IReadOnlyList<(string Value, string Name)> choices, string usual, Action<JsonObject>? also = null) =>
        Wide(label, Pick(label, [.. choices], action.Str(key) ?? usual, v => EditRow(table, action.Str("id")!, r =>
        {
            r[key] = v;
            also?.Invoke(r);
        }, Rebuild, key)));

    private Control StandardFields(JsonObject action, DeviceProfile device)
    {
        const string table = ConsoleNode.Standard;
        var abilities = ConsoleAbilities.Of(device);
        string kind = action.Str("kind") ?? "sceneRecall";
        var kinds = ConsoleNode.StandardKinds.Where(k => abilities.StandardKinds.Contains(k.Value)).ToArray();
        return Rows(RowPick(table, action, "Action", "kind", kinds, "sceneRecall"),
            kind == "sceneRecall" ? Wide("Scene", OnBlack.Field("Scene", action.Str("sceneNumber") ?? "", v => EditRow(table, action.Str("id")!, r => r["sceneNumber"] = v, key: "scene"), ConsoleNode.IsYamaha(device) ? "1.00" : "1"))
                : Wide("Channel", Left(RowNumber(table, action, "Channel", "channelIndex", 1, 999, 1))),
            kind == "mute" ? RowPick(table, action, "State", "muteMode", [("on", "Mute"), ("off", "Unmute")], "on") : null,
            kind == "level" ? Wide("Level", Unit(RowNumber(table, action, "Level", "levelDb", -90, 10, 0, false), "dB")) : null,
            kind == "pan" ? Wide("Pan", Unit(RowNumber(table, action, "Pan", "panValue", -100, 100, 0, false, 100), "−100 is left, 100 is right")) : null);
    }

    private Control DigicoFields(JsonObject action, DeviceProfile device)
    {
        const string table = ConsoleNode.Digico;
        string kind = action.Str("kind") ?? "mute";
        var known = action.Str("channelType") is "inputChannel" or null ? InputNames(device) : new Dictionary<int, string>();
        Control channel = known.Count == 0 ? Left(RowNumber(table, action, "Channel", "channelIndex", 1, 999, 1))
            : ChannelPick("Channel", device, action.Int("channelIndex"), v => EditRow(table, action.Str("id")!, r => r["channelIndex"] = v ?? 1, Rebuild, "channel"), false);
        if (kind == "macro") return Rows(RowPick(table, action, "Action", "kind", ConsoleNode.DigicoKinds, "mute"), Wide("Macro #:", Left(RowNumber(table, action, "Macro number", "channelIndex", 0, 999, 1))));
        return Rows(RowPick(table, action, "Action", "kind", ConsoleNode.DigicoKinds, "mute"),
            RowPick(table, action, "Type", "channelType", [.. ConsoleNode.DigicoChannels.Select(c => (c.Value, c.Name))], "inputChannel"), Wide("Ch:", channel),
            kind == "fader" ? Wide("Level", Unit(RowNumber(table, action, "Level", "faderDb", -150, 10, 0, false), "dB"))
                : OnBlack.Split(OnBlack.Text(kind == "solo" ? "Solo On" : "Mute On", 12), OnBlack.Switch(kind == "solo" ? "Solo On" : "Mute On", action.Bool("boolValue") != false, on => EditRow(table, action.Str("id")!, r => r["boolValue"] = on, Rebuild, "on"))));
    }

    private Control MoveFields(JsonObject move)
    {
        const string table = ConsoleNode.DigicoMidi;
        var outputs = view.Automations.Midi.Outputs;
        List<(string, string)> ports = [("", "Default MIDI output"), .. outputs.Select(p => (p.Id.ToString(CultureInfo.InvariantCulture), p.Name))];
        string port = move.Int("destinationUniqueID")?.ToString(CultureInfo.InvariantCulture) ?? "";
        if (ports.All(p => p.Item1 != port)) ports.Add((port, "Saved MIDI output (not connected)"));
        return Rows(RowPick(table, move, "Action", "operation", ConsoleNode.SnapshotMoves, "next"),
            move.Str("operation") == "fire" ? Wide("Snapshot", Left(RowNumber(table, move, "Snapshot", "snapshotNumber", 1, 509, 1))) : null,
            Wide("MIDI out", GearForms.Pick("MIDI out", ports, port, v => EditRow(table, move.Str("id")!, r =>
            {
                if (int.TryParse(v, CultureInfo.InvariantCulture, out int chosen)) r["destinationUniqueID"] = chosen;
                else r.Remove("destinationUniqueID");
            }, Rebuild, "port"))));
    }

    private Control QuFields(JsonObject action, DeviceProfile device)
    {
        const string table = ConsoleNode.Qu;
        string id = action.Str("id")!, menu = QuMidi.MenuOf(action);
        var kind = Wide("Action", Pick("Action", QuMidi.Menu, menu, v => EditRow(table, id, r =>
        {
            r["useManualParameter"] = v == "raw";
            r["kind"] = v switch { "softKey" => "softKey", "sceneRecall" => "sceneRecall", "mute" => "channelMute", "pan" => "channelPan", _ => "channelLevel" };
            if (v == "pan") r["value"] = QuMidi.Centre;
            else if (menu == "pan") r["value"] = QuMidi.FromDb(0);
        }, Rebuild, "kind")));
        Control Index(string label, string key, int most) => Wide(label, Left(RowNumber(table, action, label, key, 1, most, 1)));
        string source = action.Str("sourceKind") ?? "input", to = action.Str("destinationKind") ?? "lr";
        int sources = QuMidi.MostSources(source), destinations = QuMidi.MostDestinations(to);
        var rows = Rows(kind);
        if (menu is "level" or "pan" or "mute")
        {
            rows.Children.Add(RowPick(table, action, "Source", "sourceKind", QuMidi.Sources, "input", r => r["sourceIndex"] = 1));
            if (sources > 1) rows.Children.Add(Index("Source number", "sourceIndex", sources));
        }
        if (menu is "level" or "pan" && source is not ("mix" or "lr"))
        {
            rows.Children.Add(RowPick(table, action, "To", "destinationKind", QuMidi.Destinations, "lr", r => r["destinationIndex"] = 1));
            if (destinations > 1) rows.Children.Add(Index("To number", "destinationIndex", destinations));
        }
        int value = action.Int("value") ?? 0;
        switch (menu)
        {
            case "level": rows.Children.Add(Wide("Level", Unit(PlainNumber(OnBlack, "Level", Math.Round(QuMidi.ToDb(value), 1), -80, 10, false, v => EditRow(table, id, r => r["value"] = QuMidi.FromDb(v), key: "value")), "dB"))); break;
            case "pan": rows.Children.Add(Wide("Pan", Unit(PlainNumber(OnBlack, "Pan", QuMidi.PanPercent(value), -100, 100, true, v => EditRow(table, id, r => r["value"] = QuMidi.PanValue((int)v), key: "value")), "−100 is left, 100 is right"))); break;
            case "mute": rows.Children.Add(RowPick(table, action, "State", "muteMode", QuMidi.MuteModes, "on")); break;
            case "softKey": rows.Children.Add(Index("Soft Key", "softKey", 16)); break;
            case "sceneRecall":
                rows.Children.Add(RowPick(table, action, "Mode", "sceneRecallMode", QuMidi.SceneModes, "custom"));
                bool isStep = action.Str("sceneRecallMode") is "next" or "previous";
                rows.Children.Add(Wide(isStep ? "From scene" : "Scene", Left(PlainNumber(OnBlack, "Scene", QuMidi.Scene(action) ?? 1, 1, QuMidi.Scenes, true, v => EditRow(table, id, r => QuMidi.SetScene(r, (int)v), key: "scene")))));
                break;
            default:
                rows.Children.Add(Wide("MSB", Left(RowNumber(table, action, "MSB", "manualMSB", 0, 127, 0))));
                rows.Children.Add(Wide("LSB", Left(RowNumber(table, action, "LSB", "manualLSB", 0, 127, 0))));
                rows.Children.Add(Wide("Value", Left(RowNumber(table, action, "Value", "value", 0, 16383, 0))));
                break;
        }
        if (device.Json.Int("consoleBaseMidiChannel") is null) rows.Children.Add(Index("MIDI channel", "midiChannel", 16));
        return rows;
    }

    // Channel names

    private IReadOnlyDictionary<int, string> InputNames(DeviceProfile device) => Runtime.Sources.ConsoleNames(device);

    private ComboBox ChannelPick(string name, DeviceProfile device, int? channel, Action<int?> pick, bool canBeNone = true)
    {
        var names = InputNames(device);
        bool isQu = device.Model?.Id == "AH_Qu";
        var numbers = (device.Json.Arr("digicoInputChannels") ?? []).OfType<JsonObject>().Select(c => c.Int("channel") ?? 0).Where(n => n > 0).ToList() is { Count: > 0 } known ? known : [.. Enumerable.Range(1, isQu ? 32 : ConsoleAbilities.Of(device).Channels)];
        if (channel is { } set && !numbers.Contains(set)) numbers.Add(set);
        List<(string, string)> choices = [.. numbers.Distinct().Order().Select(n => ($"{n}", names.TryGetValue(n, out string? shown) ? $"#{n} — {shown}" : $"#{n}"))];
        if (canBeNone) choices.Insert(0, ("", "—"));
        return GearForms.Pick(name, choices, channel?.ToString(CultureInfo.InvariantCulture) ?? (canBeNone ? "" : "1"), v => pick(int.TryParse(v, out int n) ? n : null));
    }

    /// <summary>Which linked trigger sends the names, or the snapshots.</summary>
    private ComboBox Follows(string key, string name)
    {
        List<(string Value, string Name)> choices = [("", "No trigger"), .. TriggersIn.Select(t => (t.Id, "→ " + t.Name))];
        string saved = settings.Str(key) ?? "";
        // One that was unlinked doesn't send any more.
        return GearForms.Pick(name, choices, choices.FirstOrDefault(c => Json.SameId(c.Value, saved)).Value ?? "", v => Set(key, v.Length > 0 ? v : null, Rebuild));
    }

    private Control Assignments(DeviceProfile device, IReadOnlyList<Member> members)
    {
        var channels = device.Json.Obj("consoleChannelAssignments");
        bool showsSettings = view.OpenRows.Contains(node.Id + "-names");
        var column = Rows(Heading("Assignments", OnBlack.Plain("Auto", () => EditDevice(device, j => j["consoleChannelAssignments"] = ConsoleNode.AutoAssign(device, members)), enabled: members.Count > 0),
                OnBlack.Plain("Clear", () => EditDevice(device, j =>
                {
                    if (j.Obj("consoleChannelAssignments") is { } all) foreach (var member in members) all.Remove(member.Label);
                }), enabled: members.Any(m => channels?.Int(m.Label) > 0)),
                OnBlack.Plain("Settings", () => Toggle("-names")), TestButton("Test", "names", members.Any(m => channels?.Int(m.Label) > 0), "channel names", device)),
            Wide("Send when", Follows("assignmentsTriggerNodeId", "Send names when")));
        if (showsSettings) column.Children.Add(NameSettings(device, members));
        if (members.Count == 0) column.Children.Add(Note("No one is on the plan yet. Choose a plan in Tab Settings, or add people to the linked People node."));
        foreach (var member in members.Take(MostRows))
        {
            var name = OnBlack.Text(member.Name, 12, 600);
            name.TextTrimming = TextTrimming.CharacterEllipsis;
            var sent = member.Shown(device.Json.Str("consoleNameFormat"), device.Json.Str("consoleNameCasing"));
            var words = OnBlack.Column(1, name, OnBlack.Text(member.Position.Length > 0 ? $"{member.Position} · {sent}" : sent, 11, 400, OnBlack.Secondary));
            var pick = ChannelPick($"Channel for {member.Label}", device, channels?.Int(member.Label), n => EditDevice(device, j =>
            {
                if (j.Obj("consoleChannelAssignments") is not { } all) j["consoleChannelAssignments"] = all = [];
                if (n is { } channel) all[member.Label] = channel;
                else all.Remove(member.Label);
            }));
            pick.Width = 170;
            column.Children.Add(OnBlack.Split(words, pick));
        }
        if (members.Count > MostRows) column.Children.Add(Note($"+ {members.Count - MostRows} more"));
        return column;
    }

    private void Toggle(string what)
    {
        if (!view.OpenRows.Remove(node.Id + what)) view.OpenRows.Add(node.Id + what);
        view.RebuildCard(node.Id);
    }

    private Control NameSettings(DeviceProfile device, IReadOnlyList<Member> members)
    {
        var defaults = device.Json.Obj("consolePositionChannelDefaults") ?? [];
        void Default(string position, int? channel) => EditDevice(device, j =>
        {
            if (j.Obj("consolePositionChannelDefaults") is not { } all) j["consolePositionChannelDefaults"] = all = [];
            if (channel is { } n) all[position] = n;
            else all.Remove(position);
        });
        var column = Rows(
            Wide("Name Format", Pick("Name Format", [("first", "First Name"), ("last", "Last Name"), ("position", "Position")], device.Json.Str("consoleNameFormat") ?? "first", v => EditDevice(device, j => j["consoleNameFormat"] = v))),
            Wide("Casing", Pick("Casing", [("title", "Title Case"), ("upper", "UPPERCASE")], device.Json.Str("consoleNameCasing") == "upper" ? "upper" : "title", v => EditDevice(device, j => j["consoleNameCasing"] = v))),
            OnBlack.Text("Auto Assign Defaults (by Position)", 11, 600, OnBlack.Secondary),
            Note("Auto gives these channels to these positions first. They’re saved for this console."));
        foreach (var (position, _) in defaults.OrderBy(d => d.Key, StringComparer.CurrentCultureIgnoreCase).ToList())
        {
            var pick = ChannelPick($"Channel for {position}", device, defaults.Int(position), n => Default(position, n));
            pick.Width = 150;
            column.Children.Add(OnBlack.Split(OnBlack.Text(position, 12), pick));
        }
        List<(string, string)> more = [("", "Add a position…"), .. members.Select(m => m.Position).Where(p => p.Length > 0 && !defaults.ContainsKey(p)).Distinct().Order(StringComparer.CurrentCultureIgnoreCase).Select(p => (p, p))];
        if (more.Count > 1) column.Children.Add(GearForms.Pick("Add a position", more, "", v => { if (v.Length > 0) Default(v, 1); }));
        return new Border { Child = column, Padding = new(10), CornerRadius = new(8), Background = OnBlack.Fill };
    }

    private static TextBlock Middle(TextBlock text)
    {
        text.VerticalAlignment = VerticalAlignment.Center;
        return text;
    }

    private Control Snapshots(DeviceProfile device, IReadOnlyList<(string Title, string Key)> items)
    {
        var edits = view.Runtime.Snapshots;
        var ask = new JsonObject();
        edits.Fill(ask, device.Id, items);
        bool isX32 = device.Model?.Id is "Behringer_X32" or "Midas_M32";
        IReadOnlyList<(int Index, string Name)> Names(bool typed) =>
            ConsoleNode.SnapshotNames(device, items.Select(i => i.Title), ConsoleNode.InRows(ask, "snapshotKeys"), typed ? ConsoleNode.InRows(ask, "snapshotNames") : null);
        var (names, plain) = (Names(true), Names(false));
        void Format(Action<JsonObject> change)
        {
            change(device.Json);
            edits.Reformat(device, items);
            EditDevice(device, _ => { });
        }
        void Reset()
        {
            edits.Reset(device.Id);
            view.RebuildCard(node.Id);
        }
        var column = Rows(Heading("Snapshots", OnBlack.Plain("Settings", () => Toggle("-snapshots")), TestButton("Test", "snapshots", names.Count > 0, "snapshot names", device)),
            Wide("Send when", Follows("snapshotsTriggerNodeId", "Send snapshots when")));
        if (view.OpenRows.Contains(node.Id + "-snapshots"))
        {
            bool shortens = device.Json.Bool("consoleSnapshotShortenEnabled") == true;
            var most = PlainNumber(OnBlack, "Max Length", device.Json.Int("consoleSnapshotShortenLimit") ?? 12, 6, 32, true, _ => { });
            most.LostFocus += (_, _) => { if (int.TryParse(most.Text, out int n) && n != (device.Json.Int("consoleSnapshotShortenLimit") ?? 12)) Format(j => j["consoleSnapshotShortenLimit"] = n); };
            column.Children.Add(new Border
            {
                Padding = new(10), CornerRadius = new(8), Background = OnBlack.Fill,
                Child = Rows(Wide("Casing", Pick("Snapshot casing", [("title", "Title Case"), ("upper", "ALL CAPS")], device.Json.Str("consoleSnapshotNameCasing") == "upper" ? "upper" : "title", v => Format(j => j["consoleSnapshotNameCasing"] = v))),
                    OnBlack.Split(OnBlack.Text("Smart shorten", 12), OnBlack.Switch("Smart shorten", shortens, on =>
                    {
                        // Turning it off goes back to the plan's full names, since typed ones may have been cut.
                        if (!on) edits.Reset(device.Id);
                        Format(j => j["consoleSnapshotShortenEnabled"] = on);
                    })),
                    items.Count == 0 ? null : OnBlack.Split(OnBlack.Text("Append key", 12), OnBlack.Switch("Append key", edits.AppendsKey(device.Id), on =>
                    {
                        edits.AppendKey(device, items, on);
                        view.RebuildCard(node.Id);
                    })),
                    shortens ? Wide("Max Length", Left(most)) : null,
                    items.Count == 0 ? null : Left(OnBlack.Plain("Reset from Rundown", Reset))),
            });
        }
        if (names.Count == 0) column.Children.Add(Note("This plan has no items yet. Choose a plan in Tab Settings, and Relay makes a snapshot for each of its items."));
        else if (names[0].Index > 0) column.Children.Add(Note($"Offset: starting at #{names[0].Index}."));
        foreach (var ((index, name), i) in names.Take(MostRows).Select((n, i) => (n, i)))
        {
            var words = OnBlack.Field($"Name of snapshot {i + 1}", name, text => edits.Rename(device.Id, items, i, text == plain[i].Name ? "" : text), plain[i].Name);
            words.LostFocus += (_, _) => { if (string.IsNullOrWhiteSpace(words.Text)) words.Text = plain[i].Name; };
            Grid.SetColumn(words, 2);
            var target = OnBlack.Text(isX32 ? ConsoleNode.CueNumber(index) : $"#{index}", 11.5, 400, OnBlack.Secondary);
            Grid.SetColumn(target, 1);
            column.Children.Add(new Grid { ColumnDefinitions = new ColumnDefinitions("32,56,*"), Children = { Middle(OnBlack.Text($"{i + 1}", 11.5, 400, OnBlack.Tertiary)), Middle(target), words } });
        }
        if (names.Count > MostRows) column.Children.Add(Note($"+ {names.Count - MostRows} more"));
        return column;
    }

    private StackPanel SendAll() => Rows(Switch("Include assignments", "includeAssignments", true), Switch("Include snapshots", "includeSnapshots", true), Steps("Stagger", "staggerMs", 0, 2000, 20, 0, v => $"{v} ms"),
        Note("Sends to every console that has a link on this board, from the top down. Stagger is the wait between them."));

    // People and Planning Center

    private Control PeopleList()
    {
        var tab = TabFor(node);
        bool isCustom = People.IsCustom(graph, node);
        var column = Rows(Wide("Source", Pick("Source", [("pco", "Planning Center"), ("custom", "Custom")], isCustom ? "custom" : "pco", v => EditPart(People.Source, _ => v))));
        if (!isCustom)
        {
            var teams = People.TeamFilter(graph, node);
            var all = People.TeamsOf(tab).Concat(teams).Distinct().ToList();
            if (all.Count > 0) column.Children.Add(OnBlack.Text(teams.Count == 0 ? "Teams: All" : "Teams", 11, 600, OnBlack.Secondary));
            foreach (string team in all)
                column.Children.Add(OnBlack.Split(OnBlack.Text(team, 12), OnBlack.Switch(team, teams.Contains(team), on =>
                    EditPart(People.Teams, _ => (on ? teams.Append(team) : teams.Where(t => t != team)).Distinct().Order(StringComparer.Ordinal).Select(t => (JsonNode)t).ToArray() is { Length: > 0 } chosen ? new JsonArray(chosen) : null))));
        }
        var typed = ConsoleNode.List(graph, People.Custom, node.Id);
        if (isCustom || typed.Count > 0)
        {
            foreach (var entry in typed)
            {
                string id = entry.Str("id") ?? "";
                TextBox Part(string name, string key, string hint) => OnBlack.Field(name, entry.Str(key) ?? "", v => EditRow(People.Custom, id, r => r[key] = v, key: key), hint);
                TextBox position = Part("Position", "position", "Position"), name = Part("Name", "name", "Name");
                var remove = OnBlack.Glyph(Icons.Close, "Remove person", () => EditRows(People.Custom, rows => { foreach (var row in rows.OfType<JsonObject>().Where(r => Json.SameId(r.Str("id"), id)).ToList()) rows.Remove(row); }), size: 10);
                Grid.SetColumn(name, 1);
                Grid.SetColumn(remove, 2);
                column.Children.Add(new Grid { ColumnDefinitions = new ColumnDefinitions("*,*,Auto"), ColumnSpacing = 6, Children = { position, name, remove } });
            }
            column.Children.Add(Left(OnBlack.Plain("Add Person", () => EditRows(People.Custom, rows => rows.Add(new JsonObject { ["id"] = Json.NewId(), ["position"] = "", ["name"] = "" })))));
        }
        if (isCustom) return column;
        column.Children.Add(Live(() => view.Session.Board is { } board && board.Nodes.TryGetValue(node.Id, out var now) ? Listed([.. People.Of(board, now, TabFor(now)).Select(m => m.Label)], "No one is scheduled on this tab’s plan yet.") : "", 12, OnBlack.Primary));
        return column;
    }

    private Control PlanList() => Live(() => Listed(People.Titles(TabFor(node)), "Choose a plan in Tab Settings to list its items."), 12, OnBlack.Primary);

    private static string Listed(IReadOnlyList<string> texts, string none) => texts.Count == 0 ? none : string.Join('\n', texts.Take(12)) + (texts.Count > 12 ? $"\n+{texts.Count - 12} more" : "");

    // Receivers

    private StackPanel WirelessSender()
    {
        string key = node.Kind.Key;
        bool isShure = key == WirelessSend.Shure;
        string brand = isShure ? "Shure" : "Sennheiser", kind = WirelessSend.Kind(key, settings);
        string type = isShure ? DeviceProfile.Shure : DeviceProfile.Sennheiser;
        var device = Connections.Device(settings.Str("deviceId")) is { } found && found.Kind == type ? found : null;
        int channels = device?.Channels ?? Math.Max(1, settings.Int("channelIndex") ?? 1);
        bool any = Connections.Devices.Any(d => d.Kind == type && d.Model?.OnNetwork == true), hasCommands = isShure || WirelessSend.HasCommands(device);
        var rows = Rows(Device("Device", type, "deviceId", "Select device", d => d.Model?.OnNetwork == true), any ? null : Note($"No {brand} devices with control support are configured."),
            hasCommands || device is null ? null : Note("No action templates are available for this model. Use Advanced (Raw) to send direct requests."));
        var kinds = isShure ? WirelessSend.ShureKinds : hasCommands || device is null ? WirelessSend.SennheiserKinds : [WirelessSend.SennheiserKinds[^1]];
        rows.Children.Add(Wide(isShure ? "Command" : "Action", Pick(isShure ? "Command" : "Action", isShure ? kinds : [.. kinds, .. WirelessSend.SennheiserKinds.Where(k => k.Value == kind && !kinds.Contains(k))], kind, v => Set("commandKind", v, Rebuild))));
        (string, string)[] numbers = [.. Enumerable.Range(1, channels).Select(n => ($"{n}", device?.ChannelName(n) is { } name ? $"CH {n} — {name}" : $"CH {n}"))];
        Control Channel() => Wide("Channel", Pick("Channel", numbers, $"{settings.Int("channelIndex") ?? 1}", v => Set("channelIndex", int.Parse(v, CultureInfo.InvariantCulture), Rebuild)));
        switch (kind)
        {
            case "setChannelName": Naming(rows, numbers, Channel); break;
            case "rawCommand": rows.Children.Add(TokenText("rawCommand", "Raw command", "Raw command (ex: GET 1 CHAN_NAME)")); break;
            case "setMute": rows.Children.AddRange([Channel(), Switch("Muted", "muteEnabled", false)]); break;
            case "setGain": rows.Children.AddRange([Channel(), Steps("Gain", "gainDb", -3, 42, 3, 0, v => $"{v} dB")]); break;
            case "setRfMute": rows.Children.Add(Note("RF On/Off is not supported for EW-DX SSC v1. Use Advanced (Raw) if your model exposes an endpoint.")); break;
            default:
                rows.Children.AddRange([Wide("Method", Pick("Method", "method", [.. new[] { "GET", "POST", "PUT", "PATCH" }.Select(m => (m, m))], "POST")), Wide("Scheme", Pick("Scheme", "scheme", [("http", "http"), ("https", "https")], "http")),
                    Wide("Path", TokenText("path", "Path", "/")), TokenText("jsonBody", "JSON body", "JSON body (optional)", true)]);
                break;
        }
        return rows;
    }

    /// <summary>The names a receiver gets: from what's linked, from a linked People node, or typed.</summary>
    private void Naming(StackPanel rows, (string Value, string Name)[] numbers, Func<Control> channel)
    {
        var linked = Runtime.LinkedTexts(graph, node);
        if (linked.Count <= 1) rows.Children.Add(channel());
        if (linked.Count > 1)
        {
            var picked = settings.Obj("channelAssignments") ?? [];
            rows.Children.Add(Heading($"Assignments ({linked.Count})", OnBlack.Plain("Auto", () => Change("auto", s =>
            {
                int first = Math.Clamp(s.Int("channelIndex") ?? 1, 1, numbers.Length);
                var made = new JsonObject();
                foreach (var (name, i) in linked.Distinct().Take(numbers.Length).Select((n, i) => (n, i))) made[name] = (first - 1 + i) % numbers.Length + 1;
                s["channelAssignments"] = made;
            }, Rebuild)), OnBlack.Plain("Clear", () => Set("channelAssignments", new JsonObject(), Rebuild))));
            foreach (string name in linked.Distinct().Take(MostRows))
            {
                var pick = GearForms.Pick($"Channel for {name}", [("", "—"), .. numbers], picked.Int(name)?.ToString(CultureInfo.InvariantCulture) ?? "", v => Change("assign", s =>
                {
                    if (s.Obj("channelAssignments") is not { } all) s["channelAssignments"] = all = [];
                    if (int.TryParse(v, out int n)) all[name] = n;
                    else all.Remove(name);
                }, Rebuild));
                pick.Width = 150;
                rows.Children.Add(OnBlack.Split(OnBlack.Text(name, 12), pick));
            }
            if (picked.Count == 0) rows.Children.Add(Note($"With none picked, they fill the channels from CH {settings.Int("channelIndex") ?? 1} on."));
            return;
        }
        if (linked.Count == 1)
        {
            rows.Children.Add(Wide("Linked Source", OnBlack.Text(linked[0], 12.5, 500)));
            return;
        }
        var people = ConsoleNode.Linked(graph, node, People.Node) ? ConsoleNode.Members(graph, node, TabFor) : [];
        if (people.Count == 0)
        {
            var box = OnBlack.Field("Channel name", settings.Str("channelName") ?? "", v => Change("name", s => (s["channelName"], s["channelNameSource"]) = (v, "manual")), "Channel name (max 8 chars)");
            rows.Children.Add(Wide("Name", box));
            return;
        }
        List<(string, string)> names = [("", "Choose…"), .. people.Select(p => (p.Label, WirelessSend.PersonName(p.Label, settings) + (p.Position.Length > 0 ? $" · {p.Position}" : "")))];
        string chosen = settings.Str("channelName")?.Trim() ?? "";
        if (names.All(n => n.Item1 != chosen)) names.Add((chosen, chosen));
        rows.Children.Add(Wide("Channel name", GearForms.Pick("Channel name", names, chosen, v => Change("name", s => (s["channelName"], s["channelNameSource"]) = (v, "people"), Rebuild))));
        rows.Children.Add(Wide("Name Format", Pick("Name Format", "nameFormat", [("first", "First Name"), ("last", "Last Name"), ("position", "Position")], "first")));
        rows.Children.Add(Wide("Casing", Pick("Casing", "nameCasing", [("title", "Title Case"), ("upper", "UPPERCASE")], "upper")));
    }

    // Vista

    private StackPanel Vista()
    {
        var desk = Connections.Device(settings.Str("selectedDeviceID")) is { Kind: DeviceProfile.Vista } found ? found : null;
        var plan = ConsoleNode.Into(graph, node, People.Plan).FirstOrDefault();
        var tab = plan is null ? null : TabFor(plan);
        var cues = tab is null ? [] : People.Items(tab).Select(i => new VistaCommand.Cue(i.Title, i.Key.Length > 0 ? $"Key: {i.Key}" : null)).ToList();
        string usual = string.Join(" - ", new[] { tab?.Json.Str("serviceTypeName")?.Trim(), tab?.Json.Str("planDateLabel")?.Trim() }.Where(t => !string.IsNullOrEmpty(t))) is { Length: > 0 } service ? service : "Relay Generated Service";
        bool isFader = VistaCommand.IsFader(settings);
        var level = new Slider { Minimum = 0, Maximum = 1, Value = settings.Num("gmFaderValue") ?? 1 };
        AutomationProperties.SetName(level, "GM Fader");
        level.PropertyChanged += (_, e) => { if (e.Property == Slider.ValueProperty) Set("gmFaderValue", Math.Round(level.Value, 2)); };
        var export = OnBlack.Plain("Export CSV", async () =>
            await view.Modules.SaveText("Export CSV", VistaCommand.FileName(Now, usual), VistaCommand.Csv(Now, cues, usual)), enabled: cues.Count > 0);
        return Rows(Heading("OSC Control"), Device("Console", DeviceProfile.Vista, "selectedDeviceID", "Select Vista console"),
            Connections.Devices.Any(d => d.Kind == DeviceProfile.Vista) ? null : Note("Add a Vista Console in Settings › External Devices."),
            desk is null ? null : Note($"{desk.Endpoint} • {VistaCommand.Target(desk, settings)}"),
            Wide("Command", Pick("Command", "commandKind", VistaCommand.Kinds, "play")), isFader ? Wide("GM Fader", level) : null,
            isFader ? Note("A trigger that carries a number, from 0 to 1, sets the fader to it.") : null,
            Live(() => "Example OSC: " + VistaCommand.Preview(desk, Now)), TriggersIn.Count > 0 ? null : Note("Link a trigger to run this on its own."),
            Heading("Cue List", export), Wide("Cue List #", Text("cuelistID", "Cue List number", "900")), Wide("Cuelist Label", Text("cuelistLabel", "Cuelist Label", usual)),
            Note(plan is null ? "Connect a Planning Center node to export Vista cues." : Listed([.. cues.Select((c, i) => $"{i + 1}. {c.Title}")], "This plan has no items yet.")),
            cues.Count == 0 ? null : Note("In Vista, choose File › Import. Set Import to Cuelist to From Data, match Cuelists and Cues by ID, and leave Create missing Cuelists checked."));
    }
}
