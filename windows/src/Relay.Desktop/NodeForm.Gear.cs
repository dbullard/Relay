using System.Globalization;
using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>Settings for the nodes that send to gear and other apps, or listen to them.</summary>
public sealed partial class NodeForm
{
    private static readonly (string Value, string Name)[] Metrics = [("spl", "SPL"), ("peak", "Peak"), ("rawDbFS", "Raw dBFS"), ("rawPeakDbFS", "Raw Peak dBFS")];
    private static readonly (string Value, string Name)[] DawEvents = [("playStarted", "Starts playing"), ("stopped", "Stops"), ("recordStarted", "Starts recording"), ("recordStopped", "Stops recording")];
    private static readonly (string Value, string Name)[] MusicEventNames =
        [("trackChanged", "Track Changed"), ("started", "Playback Started"), ("paused", "Playback Paused or Stopped"), ("quit", "Player Closed or Offline")];

    private Connections Connections => view.Automations.Gear.Connections;

    private Grid Cooldown(double usual, double most = 86400) => Wide("Cooldown", Number("Cooldown", "cooldownSeconds", 0, most, usual, "sec"));

    /// <param name="usual">What no choice means, such as "First enabled".</param>
    private Grid Profile(string usual, IEnumerable<(string Id, string Name)> profiles)
    {
        string chosen = settings.Str("profileId") ?? "";
        List<(string Value, string Name)> choices = [("", usual), .. profiles];
        string selected = choices.FirstOrDefault(c => Json.SameId(c.Value, chosen)).Value ?? chosen;
        if (choices.All(c => c.Value != selected)) choices.Add((selected, "Not on this computer"));
        return Wide("Profile", GearForms.Pick("Profile", choices, selected, v => Set("profileId", v.Length > 0 ? v : null, Rebuild)));
    }

    // ProPresenter

    private StackPanel ProPresenterAction()
    {
        var command = ProPresenterCommand.From(settings);
        var profiles = Connections.ProPresenter;
        void Save(string key, ProPresenterCommand to, string? targetName = null, SessionChange kind = SessionChange.Content) => Change(key, s => to.Save(s, targetName), kind);
        // Typed values build on what's saved now, not on what was there when the card was drawn.
        ProPresenterCommand Current() => ProPresenterCommand.From(Now);
        List<(string, string)> kinds = [.. ProPresenterCommand.Sections.SelectMany(s => s.Kinds)];
        if (command.Kind == ProPresenterCommand.Custom) kinds.Add((ProPresenterCommand.Custom, "Custom request"));
        Control? target = null;
        if (command.List is { } list && Connections.ProPresenterFor(settings.Str("profileId")) is { } profile)
        {
            var names = new Dictionary<string, string>();
            target = Wide(command.TargetName, new ListPicker(OnBlack, command.TargetName, async () =>
            {
                var items = ProPresenterCommand.Items(await view.Modules.GearAutomation.Client(profile).Get(list, default));
                foreach (var (id, name) in items) names[id] = name;
                return items;
            }, command.Target, settings.Str("targetName"), id => Save("target", Current() with { Target = id }, names.GetValueOrDefault(id), Rebuild),
                "ProPresenter has none set up yet.", "Couldn’t read the list from ProPresenter. The saved choice still runs."));
        }
        return Rows(
            profiles.Count == 0 ? Note("No ProPresenter connections configured.", NodeCard.Orange) : null,
            Profile("Active / Global", profiles.Select(p => (p.Id, p.Name))),
            Wide("Action", GearForms.Pick("Action", kinds, command.Kind, v =>
            {
                if (v == command.Kind) return;
                var next = command.As(v);
                Save("kind", next, next.Target.Length > 0 ? settings.Str("targetName") : null, Rebuild);
            })),
            command.Kind is "goToCue" or "goToPlaylistItem" ? Wide(command.Kind == "goToCue" ? "Slide" : "Item", OnBlack.Row(6,
                PlainNumber(OnBlack, command.Kind == "goToCue" ? "Slide number" : "Item number", command.Index + 1.0, 1, 9999, true, v => Save("index", Current() with { Index = (int)v - 1 })), OnBlack.Text("counting from 1", 11, 400, OnBlack.Secondary))) : null,
            command.Kind == "clearLayer" ? Wide("Layer", GearForms.Pick("Layer", ProPresenterCommand.Layers, command.Layer, v => Save("layer", Current() with { Layer = v }, null, Rebuild))) : null,
            target,
            command.Kind is "timer" or "allTimers" ? Wide("Do", GearForms.Pick("Do", ProPresenterCommand.Operations, command.Operation, v => Save("operation", Current() with { Operation = v }, Now.Str("targetName"), Rebuild))) : null,
            command.Kind == "showStageMessage" ? Wide("Text", OnBlack.Field("Stage message", command.Text, v => Save("text", Current() with { Text = v }), "Message")) : null,
            command.Kind == "clearAll" ? Note("Clears slides, media, audio, props, messages, announcements and video input.") : null,
            command.Kind == ProPresenterCommand.Custom ? Note(command.Describe(settings)) : null);
    }

    private StackPanel ProPresenterState() => Rows(
        Connections.ProPresenter.Count == 0 ? Note("No ProPresenter connections configured. Add one in Settings before this trigger can fire.", NodeCard.Orange) : null,
        Wide("Event", Pick("Event", "event", ProPresenterChanges.Events, "slideChanged")),
        Profile("Active / Global", Connections.ProPresenter.Select(p => (p.Id, p.Name))),
        Wide("Filter", OnBlack.Field("Filter", settings.Str("filter") ?? "", v => Set("filter", v), "Any change")),
        Cooldown(0.5),
        Note($"Filter is the name of the {settings.Str("event") switch { "presentationChanged" => "presentation", "messageChanged" => "message", "timerChanged" => "timer", _ => "slide’s group" }}. Leave it empty for any change. Relay watches ProPresenter in Live Mode."),
        Fired("Fired"));

    // Resolume

    private StackPanel ResolumeAction()
    {
        var target = ResolumeTarget.From(settings);
        var profiles = Connections.Resolume;
        var profile = Connections.ResolumeFor(settings.Str("profileId"));
        var found = new Dictionary<string, ResolumeTarget>();
        static string Id(ResolumeTarget t) => string.Create(CultureInfo.InvariantCulture, $"{t.Layer}/{t.Clip}/{t.Column}/{t.Name}");
        Control? picker = profile is null ? null : new ListPicker(OnBlack, target.IsColumn ? "Column" : "Clip", async () =>
        {
            var choices = ResolumeTarget.Choices(await view.Modules.GearAutomation.Composition(profile.Endpoint), target.IsColumn);
            foreach (var (choice, _) in choices) found[Id(choice)] = choice;
            // One that moved is still the same clip.
            return [.. choices.Select(c => (Id(c.Target), c.Label))];
        }, target.IsChosen ? Id(target) : "", target.IsChosen ? $"{(target.LayerName.Length > 0 ? target.LayerName + " › " : "")}{(target.Name.Length > 0 ? target.Name : target.Label)}" : null,
            id => { if (found.TryGetValue(id, out var chosen)) Change("target", chosen.Save, Rebuild); },
            target.IsColumn ? "This composition has no columns." : "This composition has no clips.", $"Can’t reach Resolume at {profile.Endpoint}. The saved choice is kept.");
        return Rows(
            profiles.Count == 0 ? Note("Add a Resolume profile in Settings › Resolume.", NodeCard.Orange) : null,
            Profile("First enabled", profiles.Select(p => (p.Id, p.Name))),
            Wide("Fire", OnBlack.Segments([("clip", "Clip", ""), ("column", "Column", "")], target.IsColumn ? "column" : "clip", v =>
            {
                if (v == "column" != target.IsColumn) Change("kind", new ResolumeTarget(v == "column", null, null, null, "", "").Save, Rebuild);
            })),
            picker is null ? null : Wide(target.IsColumn ? "Column" : "Clip", picker));
    }

    // Timecode, sound level, DAW and music

    private StackPanel Timecode()
    {
        string kind = settings.Str("event") ?? "atTimecode";
        int source = settings.Int("sourceID") ?? -1;
        List<(int, string)> inputs = [(-1, "Automatic (any MIDI input)"), .. view.Automations.Midi.Inputs.Select(i => (i.Id, i.Name))];
        if (inputs.All(i => i.Item1 != source)) inputs.Add((source, "Saved MIDI source (not connected)"));
        var note = Note("");
        void Say(string? text)
        {
            bool isValid = TimecodeTrigger.Parse(text) is not null;
            note.Text = isValid ? "Fires when timecode plays past this point. A jump past it doesn’t fire." : "Enter hours, minutes, seconds and frames, like 01:00:10:00.";
            note.Foreground = isValid ? OnBlack.Secondary : NodeCard.Orange;
        }
        Say(settings.Str("timecode"));
        var at = OnBlack.Field("Timecode", settings.Str("timecode") ?? "", v =>
        {
            Set("timecode", v.Trim());
            Say(v);
        }, "HH:MM:SS:FF");
        var midi = OnBlack.Choice("MIDI source", inputs, source, v => Set("sourceID", v, Rebuild));
        midi.HorizontalAlignment = HorizontalAlignment.Stretch;
        return Rows(
            Wide("Event", Pick("Event", "event", TimecodeTrigger.Events, "atTimecode")),
            kind == "atTimecode" ? Wide("Timecode", at) : null, kind == "atTimecode" ? note : null,
            Wide("MIDI source", midi), Cooldown(0), Fired("Fired"));
    }

    private StackPanel SoundLevel() => Rows(
        Wide("Metric", Pick("Metric", "metric", Metrics, "spl")),
        Wide("When", Pick("When", "comparison", [("above", "Above"), ("below", "Below")], "above")),
        Wide("Threshold", Number("Threshold", "threshold", -200, 200, 70, "dB")),
        Cooldown(2),
        Note("Requires a link from a SPL Meter tile to this trigger."), Fired("Fired"));

    private StackPanel DawTrigger()
    {
        var tiles = view.Session.File!.Tabs.SelectMany(tab => tab.Tiles.SelectMany(t => t.Modules).Where(m => m.Type == "dawTransport").Select((m, i) => (Tab: tab, Module: m, Index: i))).ToList();
        string chosen = settings.Str("moduleID") ?? "";
        List<(string Value, string Name)> choices = [("", "Any DAW Transport tile"), .. tiles.Select(t => (t.Module.Id, t.Index == 0 ? t.Tab.Name : $"{t.Tab.Name} {t.Index + 1}"))];
        string selected = choices.FirstOrDefault(c => Json.SameId(c.Value, chosen)).Value ?? chosen;
        if (choices.All(c => c.Value != selected)) choices.Add((selected, "Removed tile"));
        return Rows(
            Wide("When the DAW", Pick("When the DAW", "event", DawEvents, "playStarted")),
            Wide("Tile", GearForms.Pick("Tile", choices, selected, v => Set("moduleID", v.Length > 0 ? v : null, Rebuild))),
            Note("Reads the DAW’s Play and Record lights over HUI or MCU. The tile must have been shown since Relay opened."),
            Cooldown(0), Fired("Fired"));
    }

    private StackPanel MusicTrigger()
    {
        var app = MusicApps.From(settings.Str("app"));
        return Rows(
            Wide("Player", GearForms.Pick("Player", [.. GearForms.Players.Select(a => (a.Raw(), a.PickerTitle()))], app.Raw(), v => Set("app", v, Rebuild))),
            Wide("Fire when", Pick("Fire when", "event", MusicEventNames, "trackChanged")),
            Cooldown(1, 60),
            Note("Relay follows the player in Live Mode while this is linked to another node. The song is the payload."),
            Note(app.Footnote()), Fired("Fired"));
    }

    // Shure and Sennheiser

    private StackPanel Wireless(bool isShure)
    {
        var trigger = WirelessTrigger.From(settings, isShure);
        string brand = isShure ? "Shure" : "Sennheiser";
        var devices = Connections.Devices.Where(d => d.Kind == (isShure ? DeviceProfile.Shure : DeviceProfile.Sennheiser)).ToList();
        var device = devices.FirstOrDefault(d => Json.SameId(d.Id, trigger.DeviceId));
        List<(string, string)> names = [("", "Select…"), .. devices.Select(d => (d.Id, d.Name))];
        if (trigger.DeviceId is { } saved && device is null) names.Add((saved, "Not on this computer"));

        string channel = trigger.AnyChannel ? "any" : trigger.Channel?.ToString(CultureInfo.InvariantCulture) ?? "";
        List<(string Value, string Name)> channels = [("", "Select…"), ("any", "Any Channel")];
        if (device is not null)
            channels.AddRange(Enumerable.Range(1, Math.Max(device.Channels, trigger.Channel ?? 0)).Select(n => (n.ToString(CultureInfo.InvariantCulture), view.Automations.Gear.ChannelName(device.Id, n) ?? $"CH {n}")));
        void PickDevice(string id) => Change("device", s =>
        {
            if (id.Length == 0) s.Remove("deviceID");
            else s["deviceID"] = id;
            // Another receiver's channels aren't these.
            s.Remove("channelIndex");
            s.Remove("anyChannel");
        }, Rebuild);
        void PickChannel(string value) => Change("channel", s =>
        {
            s.Remove("channelIndex");
            s.Remove("anyChannel");
            if (value == "any") s["anyChannel"] = true;
            else if (value.Length > 0) s["channelIndex"] = int.Parse(value, CultureInfo.InvariantCulture);
        }, Rebuild);

        WirelessReceiver? Receiver() => trigger.DeviceId is { } id ? view.Modules.GearAutomation.Receiver(id) : null;
        TriggerReading? Reading() => Receiver() is { IsConnected: true } r ? r.Channels.FirstOrDefault(c => c.Channel == trigger.Channel) : null;
        Grid Readout(string name, Func<string> text) => OnBlack.Split(OnBlack.Text(name, 11, 400, OnBlack.Secondary), Live(text));
        bool isOne = !trigger.AnyChannel && trigger.Channel is not null;

        Control? threshold = trigger.Kind switch
        {
            "batteryBelow" => Wide("Threshold", Number("Threshold", "threshold", 0, 100, 25, "%")),
            "rfBelow" when isShure => Wide("Threshold", OnBlack.Row(6, PlainNumber(OnBlack, "Threshold", trigger.Threshold, 0, 5, true, v => Set("threshold", v)), OnBlack.Text("of 5", 11, 400, OnBlack.Secondary))),
            "rfBelow" => Wide("Threshold", OnBlack.Row(6, PlainNumber(OnBlack, "Threshold", trigger.Threshold, 0, 1, false, v => Set("threshold", v)), OnBlack.Text("0 to 1", 11, 400, OnBlack.Secondary))),
            "audioClip" when !isShure => Wide("Threshold", OnBlack.Row(6, PlainNumber(OnBlack, "Threshold", trigger.Threshold, 0, 1, false, v => Set("threshold", v)), OnBlack.Text("0 to 1", 11, 400, OnBlack.Secondary))),
            _ => null,
        };
        string when = trigger.Kind switch
        {
            "disconnected" => $"Fires when a receiver that was connected stops answering. Relay waits to be sure, usually 5 to {(isShure ? 25 : 35)} seconds. Leaving Live Mode doesn’t count.",
            "reconnected" => "Fires when the receiver answers again after Disconnected.",
            _ when trigger.AnyChannel => "Fires once for each channel when the problem starts, and says which channel. Mics and packs that are off are ignored.",
            _ when trigger.FiresOnce => "Fires once when the problem starts.",
            _ => "Fires again after each cooldown while it lasts.",
        };
        return Rows(
            devices.Count == 0 ? Note($"No {brand} devices yet. Add one in Settings › External Devices.", NodeCard.Orange) : null,
            Wide("Device", GearForms.Pick("Device", names, device?.Id ?? trigger.DeviceId ?? "", PickDevice)),
            trigger.WatchesReceiver ? null : Wide("Channel", GearForms.Pick("Channel", channels, channel, PickChannel)),
            device is null ? null : Readout("Connected", () => Receiver() is { } r ? r.IsConnected ? "Yes" : "No" : "—"),
            isOne ? Readout("Battery", () => Reading()?.Battery is { } b ? $"{b:0}%" : "—") : null,
            isOne ? Readout("RF", () => Reading()?.Rf is { } rf ? isShure ? $"{rf:0} of 5" : $"{rf:P0}" : "—") : null,
            isOne ? Readout("Audio", () => Reading() is not { } c ? "—" : c.IsClipping ? "Clipping" : c.Audio is { } a ? $"{a:P0}" : "OK") : null,
            Wide("Trigger", GearForms.Pick("Trigger", isShure ? WirelessTrigger.ShureKinds : WirelessTrigger.SennheiserKinds, trigger.Kind, v => Change("kind", s => WirelessTrigger.SetKind(s, v, isShure), Rebuild))),
            threshold, Note(when), Note("Once this is linked to another node, Relay keeps the receiver connected during Live Mode."),
            Cooldown(60), Fired("Fired"));
    }
}
