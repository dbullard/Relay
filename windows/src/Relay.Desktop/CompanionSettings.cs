using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.SharedValues;

namespace Relay.Desktop;

/// <summary>Settings › Companion: where each Bitfocus Companion is, and the values Relay reads from it.</summary>
public sealed class CompanionSettingsPage(Gear gear, LiveValues values) : ConnectionsPage<CompanionProfile>(gear)
{
    private readonly Dictionary<string, string> found = [];
    /// <summary>What Companion said about a value just added, before saving starts the regular reading.</summary>
    private readonly Dictionary<CompanionVariable, string> firstAnswers = [];
    private string typed = "";
    private string? problem;

    protected override string Kind => CompanionProfile.Kind;
    protected override string Title => "Companion";
    protected override bool IsPreview => true;
    protected override string Noun => "Companion";
    protected override string AddLabel => "Add Companion";
    protected override string Heading => "Connections";
    protected override string Intro => "Press Bitfocus Companion buttons and set its custom variables from automations and Button tiles. Use its values as Relay variables, and see when a device it controls stops working.";
    protected override string Empty => "In Companion, open Settings › Protocols and turn on HTTP API. Then add the address of the computer that runs Companion here.";
    protected override string Footnote => "Anyone on your network can use Companion's remote control. Its admin password doesn't protect it.";

    protected override Button Help => SettingsPanel.Help("How to connect Companion", "Connect Companion",
        "Relay uses Companion’s HTTP API, so nothing has to be added to Companion itself.",
        "1. In Companion, open Settings › Protocols and turn on HTTP API.\n2. Add the address of the computer that runs Companion. Its port is 8000 unless someone changed it.\n3. In an automation or a Button tile, type a button’s position as Companion shows it, such as 1/0/3.");

    protected override IReadOnlyList<CompanionProfile> Items => Gear.Connections.Companions;
    protected override CompanionProfile New() => CompanionProfile.Create();
    protected override CompanionProfile Copy(CompanionProfile item) => new((JsonObject)item.Json.DeepClone());
    protected override (string, Endpoint) Describe(CompanionProfile item) => (item.ShownName, item.Endpoint);
    protected override bool IsOn(CompanionProfile item) => item.IsEnabled;
    protected override bool CanSave(CompanionProfile item) => CompanionProfile.Address(item.Endpoint.Host, item.Endpoint.Port) is not null;

    protected override string Detail(CompanionProfile item)
    {
        string text = item.Endpoint.ToString();
        if (item.IsEnabled && found.TryGetValue(item.Id, out string? devices)) text += $" · {devices}";
        if (!item.IsEnabled || item.Watched.Count is not (> 0 and var count)) return text;
        int missing = values.Companion(item.Id)?.Missing.Count ?? 0;
        return $"{text} · Reading {count} {(count == 1 ? "value" : "values")}{(missing > 0 ? $", {missing} not found in Companion" : "")}";
    }

    /// <summary>Asks Companion for its devices, which presses nothing.</summary>
    protected override async Task Test(CompanionProfile item) =>
        found[item.Id] = await CompanionClient.Devices(item.Endpoint, Gear.Network, default) is { } devices ? $"{devices.Count} {(devices.Count == 1 ? "device" : "devices")}"
            : "Something answered, but it didn't list its devices. That needs Companion 4.3 or later.";

    protected override Control Action(CompanionProfile item) => Ui.Switch($"Use {item.ShownName}", item.IsEnabled, on =>
    {
        item.IsEnabled = on;
        Gear.Connections.Put(Kind, item);
        Check(item);
        Refresh();
    });

    protected override Control[] Fields(CompanionProfile item)
    {
        var add = Ui.Plain("Add Value", () => { if (Add(item)) Refresh(); });
        var field = Ui.Field("Companion variable", typed, v => typed = v, "$(atem:pgm1_input)");
        var list = Ui.Column(8);
        foreach (var variable in item.Watched) list.Children.Add(Row(item, variable));
        return
        [
            Wide("Name", Ui.Field("Name", item.Name, v => item.Name = v, "Companion")),
            Wide("Address", Ui.Field("Address", item.Endpoint.Host, v => item.Endpoint = item.Endpoint with { Host = v.Trim() }, "192.168.1.20 or name.local")),
            Wide("Port", Left(Ui.Field("Port", item.Endpoint.Port.ToString(), v => item.Endpoint = item.Endpoint with { Port = int.TryParse(v.Trim(), out int port) ? port : 0 }), 90)),
            Ui.Wrapped("Use the address of the computer that runs Companion. Its port is 8000 unless someone changed it.", 11),
            Ui.Divider(),
            Ui.Text("Values to read", 13, 600),
            Ui.Wrapped("Relay offers each one as a variable. In Companion, copy it from the Variables page.", 11),
            list, Ui.Split(field, add),
            .. problem is null ? Array.Empty<Control>() : [Ui.Wrapped(problem, 11, Ui.Orange)],
            .. Devices(item),
        ];
    }

    private Grid Row(CompanionProfile item, CompanionVariable variable)
    {
        var reader = values.Companion(item.Id);
        string says = reader?.Missing.Contains(variable) == true ? "Not found in Companion"
            : reader?.Values.TryGetValue(variable, out var value) == true ? (value.Display.Length > 0 ? value.Display : "Empty") + (reader.IsConnected == true ? "" : " · not connected")
            : firstAnswers.GetValueOrDefault(variable) ?? "Not read yet";
        var name = Ui.Text(values.Store.Values.FirstOrDefault(v => v.Binding is ValueBinding.System system && system.Key == variable.ValueKey(item.Id))?.Token ?? "", 11, 400, Ui.Secondary);
        name.TextTrimming = TextTrimming.CharacterEllipsis;
        ToolTip.SetTip(name, "Use this in Relay");
        var remove = Ui.Glyph(Icons.Trash, $"Stop reading {variable.Token}", () =>
        {
            item.Watched = [.. item.Watched.Where(v => v != variable)];
            firstAnswers.Remove(variable);
            Refresh();
        }, size: 12);
        return Ui.Split(Ui.Column(1, Ui.Text(variable.Token, 12), Ui.Text(says, 11, 400, Ui.Secondary)), Ui.Row(8, name, remove));
    }

    /// <summary>What Companion controls, once Relay reads it, and whose problems the toolbar shows.</summary>
    private Control[] Devices(CompanionProfile item)
    {
        if (values.Companion(item.Id) is not { IsConnected: { } connected } reader) return [];
        var title = Ui.Text("Devices", 13, 600);
        if (reader.Devices is not { Count: > 0 } devices)
            return [Ui.Divider(), title, Ui.Wrapped(!connected ? reader.Error ?? "" : reader.ListsDevices ? "Companion doesn’t control any devices yet." : "This Companion doesn’t list its devices. That needs Companion 4.3 or later.", 11)];
        var list = Ui.Column(8);
        foreach (var device in devices.OrderBy(d => d.Label, StringComparer.CurrentCultureIgnoreCase))
        {
            string says = !connected ? "Not known: Companion isn’t answering" : !device.IsEnabled ? "Turned off in Companion"
                : ConnectionHealth.Of(device) is var (state, detail) ? ConnectionHealth.Word(state) + (detail is null ? "" : $" · {detail}") : "No status";
            var shows = Ui.Switch($"Show problems with {device.Label}", !item.IgnoredDevices.Contains(device.Id), on => item.Ignore(device.Id, !on));
            ToolTip.SetTip(shows, "Show problems with this device");
            list.Children.Add(Ui.Split(Ui.Column(1, Ui.Text(device.Label, 12), Ui.Text(says, 11, 400, Ui.Secondary)), shows));
        }
        return [Ui.Divider(), title, Ui.Wrapped("When one stops working, Relay shows it in the toolbar. Turn off the ones you don’t want to hear about.", 11), list];
    }

    /// <summary>Adds what was typed and asks Companion for it once, so a wrong name shows right away.</summary>
    private bool Add(CompanionProfile item)
    {
        if (typed.Trim().Length == 0) return true;
        problem = item.Watch(typed);
        if (problem is not null)
        {
            Refresh();
            return false;
        }
        typed = "";
        var variable = item.Watched[^1];
        if (item.IsEnabled && CompanionProfile.Address(item.Endpoint.Host, item.Endpoint.Port) is { } endpoint) _ = First(variable, endpoint);
        return true;
    }

    private async Task First(CompanionVariable variable, Endpoint endpoint)
    {
        firstAnswers[variable] = "Reading…";
        try { firstAnswers[variable] = await CompanionClient.Value(variable, endpoint, Gear.Network, default) switch { null => "Not found in Companion", "" => "Empty", var text => text }; }
        catch (GearException e) { firstAnswers[variable] = e.Message; }
        if (IsEditing) Refresh();
    }

    protected override void Began(CompanionProfile item)
    {
        (typed, problem) = ("", null);
        firstAnswers.Clear();
    }

    protected override void Saved(CompanionProfile item)
    {
        // Don't drop a value that was typed but not added.
        if (typed.Trim().Length > 0) item.Watch(typed);
        (typed, problem) = ("", null);
        firstAnswers.Clear();
        item.Endpoint = CompanionProfile.Address(item.Endpoint.Host, item.Endpoint.Port) ?? item.Endpoint;
    }
}
