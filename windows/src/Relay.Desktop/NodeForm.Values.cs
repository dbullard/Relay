using System.Globalization;
using System.Text.RegularExpressions;
using Avalonia.Controls;
using Relay.Core;
using Relay.Core.Automation;
using Relay.Core.Gear;
using Relay.Core.SharedValues;

namespace Relay.Desktop;

/// <summary>Settings for the nodes that read Shared Values, rosters and channel names.</summary>
public sealed partial class NodeForm
{
    /// <summary>A field with a # button beside it, which puts a variable where the cursor is.</summary>
    internal static Grid Token(TextBox box, ModuleContext context, bool replaces = false)
    {
        var button = OnBlack.Glyph(NodeIcons.Hash, "Insert variable", () =>
        {
            int start = Math.Min(box.SelectionStart, box.SelectionEnd), end = Math.Max(box.SelectionStart, box.SelectionEnd);
            context.OpenVariables(value =>
            {
                string text = box.Text ?? "", token = ValueTokens.For(value.Name);
                (start, end) = (Math.Clamp(start, 0, text.Length), Math.Clamp(end, 0, text.Length));
                box.Text = replaces ? token : text[..start] + token + text[end..];
                box.CaretIndex = replaces ? token.Length : start + token.Length;
            });
        });
        Grid.SetColumn(button, 1);
        return new Grid { ColumnDefinitions = new ColumnDefinitions("*,Auto"), Children = { box, button } };
    }

    private Grid TokenText(string key, string name, string? hint = null, bool multiline = false) => Token(Text(key, name, hint, multiline), view.Modules);

    // Value trigger

    [GeneratedRegex(@"#\{[^}]*\}")]
    private static partial Regex Tokens();

    private StackPanel ValueTrigger()
    {
        var rule = ValueRule.From(settings);
        ValueReading? Reading() => ValueRule.From(Now) is { HasValue: true } now ? view.Modules.Values.Store.Reading(now.Token) : null;
        bool isBoolean = Reading()?.Payload.AsBoolean is not null;

        TextBox token = null!;
        token = OnBlack.Field("Value to watch", rule.Token, v =>
        {
            // It watches one value, so another one takes the place of the first.
            if (Tokens().Matches(v) is { Count: > 1 } several && several.Select(m => m.Value).FirstOrDefault(m => m != (Now.Str("token") ?? "")) is { } other)
            {
                token.Text = other;
                return;
            }
            Set("token", v);
        }, "Choose a value");
        token.LostFocus += (_, _) => { if (Reading()?.Payload.AsBoolean is not null != isBoolean) Set("token", Now.Str("token"), Rebuild); };

        var state = Note("");
        void ShowState()
        {
            var now = ValueRule.From(Now);
            var reading = Reading();
            (string text, bool isProblem) = !now.HasValue ? ("Pick one with the # button, or type its name.", false) : reading is null ? ("Relay has no value by this name right now.", true)
                : reading.Freshness == Relay.Core.SharedValues.Freshness.OutOfDate ? ($"Was: {reading.Payload.Display}. Relay isn’t getting this right now, so it won’t fire.", true)
                : ($"Now: {(reading.Payload.Display.Length > 0 ? reading.Payload.Display : "empty")}", false);
            (state.Text, state.Foreground) = (text, isProblem ? NodeCard.Orange : OnBlack.Secondary);
        }
        var problem = Note("", NodeCard.Orange);
        void ShowProblem()
        {
            var now = ValueRule.From(Now);
            string text = now.Rule is not ("above" or "below") ? "" : now.Comparison.Length > 0 && ValuePayload.ParseNumber(now.Comparison) is null ? "Enter a number, like 120."
                : Reading() is { Payload.AsNumber: null } ? "This value isn’t a number right now." : "";
            (problem.Text, problem.IsVisible) = (text, text.Length > 0);
        }
        var free = Note("Without a cooldown, an automation that changes this value can keep setting itself off.", NodeCard.Orange);
        void ShowAll()
        {
            ShowState();
            ShowProblem();
            free.IsVisible = ValueRule.From(Now).Cooldown <= 0;
        }
        ShowAll();
        live.Add(ShowAll);
        token.TextChanged += (_, _) => ShowAll();

        Control? comparison = null;
        if (rule.Rule is "equals" or "notEquals" && isBoolean)
        {
            string chosen = ValueRule.YesNo(rule.Comparison) switch { true => "true", false => "false", _ => "" };
            comparison = Pick("Value", chosen.Length == 0 ? [("", "Choose…"), ("true", "True"), ("false", "False")] : [("true", "True"), ("false", "False")], chosen, v => Set("comparison", v, Rebuild));
        }
        else if (rule.Rule != "changes") comparison = Text("comparison", "Value", rule.Rule is "above" or "below" ? "Number" : "Text or number");
        return Rows(Token(token, view.Modules, true), state,
            Wide("When it", Pick("When it", "rule", ValueRule.Rules, "changes")), comparison is null ? null : Wide("Value", comparison), problem,
            OnBlack.Split(OnBlack.Text(rule.Rule == "changes" ? "Settles for (s)" : "Stays that way for (s)", 12), Number("Seconds to wait", "holdSeconds", 0, 86400, 0)),
            OnBlack.Split(OnBlack.Text("Cooldown (s)", 12), Number("Cooldown", "cooldownSeconds", 0, 86400, 5)), free,
            Note("Relay checks about once a second. It doesn’t fire for what the value already was when Live Mode started."), Fired("Fired"));
    }

    // Sources

    private TextBlock Preview(string none) => Live(() => view.Session.Board is { } board && board.Nodes.TryGetValue(node.Id, out var now)
        && Runtime.Sources.Texts(board, now, Runtime.Now()) is { Count: > 0 } texts ? string.Join('\n', texts.Take(12)) + (texts.Count > 12 ? $"\n+{texts.Count - 12} more" : "") : none, 12, OnBlack.Primary);

    private StackPanel RosterSource()
    {
        bool whole = settings.Str("mode") == "wholeColumn";
        var tabs = view.Session.File!.Tabs.Select(t => (Tab: t, Columns: RosterColumn.From(t.Json.Arr("rosterColumns")))).Where(t => t.Columns.Any()).ToList();
        if (tabs.Count == 0) return Rows(Note("Add roster columns and rows in Rosters before using this source."));
        List<(string Value, string Name)> columns = [("", "Select column"), .. tabs.SelectMany(t => t.Columns.Select(c => (c.Id, tabs.Count == 1 ? c.Title : $"{t.Tab.Name}: {c.Title}")))];
        string column = Chosen(columns, settings.Str("selectedColumnID"));
        List<(string Value, string Name)> rows = [("", "Select row")];
        if (Runtime.Sources.Roster(column) is { } tab)
            rows.AddRange(RosterRow.From(tab.Json.Arr("rosterRows")).Select((r, i) => (r.Id, $"{i + 1}. {(r.Value(column) is { Length: > 0 } text ? text : "Empty")}")));
        return Rows(
            Wide("Mode", Pick("Mode", "mode", [("singleValue", "Single"), ("wholeColumn", "Whole Column")], "singleValue")),
            Wide("Column", GearForms.Pick("Column", columns, column, v => Change("column", s =>
            {
                s["selectedColumnID"] = v.Length > 0 ? v : null;
                // Another tab's rows aren't these.
                if (!ReferenceEquals(Runtime.Sources.Roster(v), Runtime.Sources.Roster(column))) s["selectedRowID"] = null;
            }, Rebuild))),
            whole ? null : Wide("Row", GearForms.Pick("Row", rows, Chosen(rows, settings.Str("selectedRowID")), v => Set("selectedRowID", v.Length > 0 ? v : null, Rebuild))),
            Preview(whole ? "Select a roster column." : "Select a roster row and column."));
    }

    private static string Chosen(List<(string Value, string Name)> choices, string? saved)
    {
        if (saved is not { Length: > 0 }) return "";
        if (choices.FirstOrDefault(c => Json.SameId(c.Value, saved)).Value is { } found) return found;
        choices.Add((saved, "Not on this computer"));
        return saved;
    }

    private StackPanel ConsoleSource()
    {
        bool one = settings.Str("mode") == "singleChannel";
        var consoles = Connections.Devices.Where(d => d.Kind == DeviceProfile.Console).ToList();
        if (consoles.Count == 0) return Rows(Note("No consoles are available."));
        List<(string Value, string Name)> names = [("", "Select console"), .. consoles.Select(d => (d.Id, d.Name))];
        string chosen = Chosen(names, settings.Str("deviceId"));
        return Rows(
            Wide("Mode", Pick("Mode", "mode", [("singleChannel", "Single"), ("allChannels", "All Channels")], "allChannels")),
            Wide("Console", GearForms.Pick("Console", names, chosen, v => Set("deviceId", v.Length > 0 ? v : null, Rebuild))),
            one ? Steps("Channel", "channelIndex", 1, 256, 1, 1, v => $"CH {v}") : null,
            Preview(chosen.Length == 0 ? "Select a console and channel." : one ? $"No synced channel name for CH {settings.Int("channelIndex") ?? 1}." : "No synced channel names found."));
    }

    private StackPanel WirelessSource()
    {
        bool one = settings.Str("mode") == "singleChannel";
        string kind = settings.Str("deviceKind") == "sennheiser" ? "sennheiser" : "shure";
        var receivers = Connections.Devices.Where(d => d.Kind == (kind == "shure" ? DeviceProfile.Shure : DeviceProfile.Sennheiser)).ToList();
        List<(string Value, string Name)> names = [("", "Select device"), .. receivers.Select(d => (d.Id, d.Name))];
        string chosen = Chosen(names, settings.Str("deviceId"));
        var device = receivers.FirstOrDefault(d => Json.SameId(d.Id, chosen));
        int channel = settings.Int("channelIndex") ?? 1;
        List<(string, string)> channels = [.. Enumerable.Range(1, Math.Max(device?.Channels ?? 1, channel)).Select(n =>
            (n.ToString(CultureInfo.InvariantCulture), device is not null && Runtime.Sources.WirelessName(device, n) is { Length: > 0 } name ? $"CH {n} · {name}" : $"CH {n}"))];
        return Rows(
            Wide("Mode", Pick("Mode", "mode", [("singleChannel", "Single"), ("allChannels", "All Channels")], "allChannels")),
            Wide("Type", Pick("Type", [("shure", "Shure"), ("sennheiser", "Sennheiser")], kind, v => Change("deviceKind", s =>
            {
                (s["deviceKind"], s["channelIndex"]) = (v, 1);
                s.Remove("deviceId");
            }, Rebuild))),
            receivers.Count == 0 ? Note("No devices are available for the selected wireless type.") : null,
            Wide("Device", GearForms.Pick("Device", names, chosen, v => Set("deviceId", v.Length > 0 ? v : null, Rebuild))),
            one ? Wide("Channel", GearForms.Pick("Channel", channels, channel.ToString(CultureInfo.InvariantCulture), v => Set("channelIndex", int.Parse(v, CultureInfo.InvariantCulture), Rebuild))) : null,
            Preview(chosen.Length == 0 ? "Select a wireless device and channel." : one ? $"No cached channel name for CH {channel}." : "No cached channel names found."));
    }

    /// <summary>What a Variable node follows, and the way to choose it.</summary>
    private Control Followed()
    {
        void Follow(string? token) => Change("sharedValueToken", s =>
        {
            foreach (string field in new[] { "sharedValueToken", "currentTextValue", "currentNumberValue", "currentBooleanValue", "sourceNodeId" }) s.Remove(field);
            if (token is not null) s["sharedValueToken"] = token;
        }, Rebuild);
        void Choose() => view.Modules.OpenVariables(value => Follow(ValueTokens.For(value.Name)));
        if (settings.Str("sharedValueToken") is not { } token)
        {
            var use = OnBlack.Plain("Use Universal Variable", Choose);
            use.HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Left;
            ToolTip.SetTip(use, "Choose a live variable from the Variables window");
            return use;
        }
        return Rows(OnBlack.Split(OnBlack.Wrapped($"Source: {token}", 11), OnBlack.Row(6, OnBlack.Plain("Change", Choose), OnBlack.Plain("Clear", () => Follow(null)))),
            Note("Manual value is overridden by the selected universal variable."));
    }
}
