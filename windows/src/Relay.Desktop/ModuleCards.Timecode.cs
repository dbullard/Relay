using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Daw;
using Relay.Core.Timecode;

namespace Relay.Desktop;

/// <summary>The sidebar's settings for timecode and DAWs.</summary>
internal sealed partial class ModuleCards
{
    /// <summary>"25 fps · detected", as it's heard. It never starts listening by itself.</summary>
    private sealed class RateRow : Decorator
    {
        private readonly ModuleContext context;
        private readonly Func<ITimecodeStream?> stream;
        private readonly TextBlock words = Ui.Text("", 13, 400, Ui.Secondary);

        public RateRow(ModuleContext context, Func<ITimecodeStream?> stream)
        {
            (this.context, this.stream) = (context, stream);
            Child = Ui.Setting("Frame rate", words);
            Read();
        }

        private void Read() => words.Text = stream()?.Read().Rate is { } rate ? $"{rate.Name} · detected" : "Waiting for timecode";

        protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
        {
            base.OnAttachedToVisualTree(e);
            context.Tick += Read;
        }

        protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
        {
            context.Tick -= Read;
            base.OnDetachedFromVisualTree(e);
        }
    }

    private RateRow MidiRate(int? input) => new(context, () => context.Timecodes.Midi.Peek(input ?? -1));

    public Control[] Timecode(ModuleModel module)
    {
        var config = module.Json.Obj("timecodeConfig");
        return
        [
            Ui.Card("General", Beside(module, "Timecode", "timecodeConfig").Toggle("Show title", "showHeader", config?.Bool("showHeader") ?? true)),
            Ui.Card("Source", TimecodeSourceRows(config, "Timecode", module.Id, () => module.Config("timecodeConfig"))),
        ];
    }

    /// <summary>Picks where timecode comes from, for the Timecode module and for whatever else follows timecode.</summary>
    /// <param name="target">The part of the dashboard that holds the choice, made if it's missing.</param>
    public Control?[] TimecodeSourceRows(JsonObject? config, string name, string id, Func<JsonObject> target)
    {
        var source = TimecodeSource.From(config);
        var devices = Gear.Audio.Devices();
        var midi = context.Automations.Midi;

        var sharing = context.Link?.TimecodeSources ?? [];
        string chosen = source.Link is { } computer ? "link:" + computer : source.Device is { } on ? "ltc:" + on : $"midi:{source.Midi ?? -1}";
        List<(string, string)> choices = [("midi:-1", "Automatic (all sources)"), .. midi.Inputs.Select(p => ($"midi:{p.Id}", p.Name)), .. sharing.Select(p => ("link:" + p.DeviceId, $"{p.DeviceName} (Relay link)")),
            .. devices.Select(d => ("ltc:" + d.Id, $"{d.Name} (LTC)"))];
        if (choices.All(c => c.Item1 != chosen))
            choices.Add((chosen, source.Link is not null ? $"{source.LinkName ?? "Saved device"} (not sharing)" : source.Device is not null ? $"{source.DeviceName ?? "Saved input"} (not connected)" : "Saved source (not connected)"));

        void Pick(string choice) => session.Edit($"Change {name} Settings", () =>
        {
            if (choice == chosen) return;
            var o = target();
            foreach (string key in (string[])["linkSourceDeviceID", "linkSourceName"]) o.Remove(key);
            if (choice.StartsWith("link:", StringComparison.Ordinal))
            {
                // The input chosen before is kept, for switching back.
                (o["linkSourceDeviceID"], o["linkSourceName"]) = (choice[5..], sharing.FirstOrDefault(p => "link:" + p.DeviceId == choice)?.DeviceName ?? source.LinkName);
                return;
            }
            if (choice.StartsWith("ltc:", StringComparison.Ordinal))
            {
                string id = choice[4..];
                if (id != source.Device) o["ltcChannel"] = 0;
                o["ltcDeviceUID"] = id;
                if (devices.FirstOrDefault(d => d.Id == id) is { } device) o["ltcDeviceName"] = device.Name;
                return;
            }
            foreach (string key in (string[])["ltcDeviceUID", "ltcDeviceName", "ltcChannel"]) o.Remove(key);
            o["timecodeMIDISourceID"] = int.Parse(choice[5..], System.Globalization.CultureInfo.InvariantCulture);
        });

        bool sound = source.Link is null && source.Device is not null;
        return
        [
            Ui.Setting("Source", Ui.Choice("Source", choices, chosen, Pick)),
            sound ? Ui.Setting("Channel", Ui.Choice("Channel", [.. Enumerable.Range(0, AudioInput.MostChannels).Select(i => (i, $"{i + 1}"))], source.Channel,
                v => session.Edit($"Change {name} Settings", () => target()["ltcChannel"] = v, All, $"ltcChannel-{id}"))) : null,
            sound ? Note("Reads SMPTE LTC from this input channel. Relay listens only while a tile shows it.") : null,
            Ui.Plain("Refresh devices", () => { midi.Refresh(); refresh(); }),
            new RateRow(context, () => context.Timecodes.Peek(source)),
            sharing.Count == 0 && source.Link is null ? Note("To follow another Relay device's timecode, choose a source under Timecode in its Linked Computers settings.") : null,
        ];
    }

    public Control[] DawTransport(ModuleModel module)
    {
        var s = DawTransportSettings.From(module);
        var daw = s.Daw;
        var edit = new Editor(session, module, "DAW Transport", () => DawTransportSettings.Edit(module));
        var midi = context.Automations.Midi;
        List<DawProfile> kinds = [DawProfile.ProTools, DawProfile.Generic];
        if (!kinds.Contains(daw)) kinds.Insert(0, daw);

        Control?[] Port(string label, string key, int? chosen, IReadOnlyList<MidiPort> ports, int mac, string macName)
        {
            List<(int?, string)> choices = [(null, "Automatic"), .. ports.Select(p => ((int?)p.Id, p.Name))];
            bool missing = chosen is not null && ports.All(p => p.Id != chosen);
            if (missing) choices.Add((chosen, chosen == mac ? macName : "Saved port (not connected)"));
            var problem = !missing ? null : Note(chosen == mac ? $"{macName} exists only in Relay on a Mac. Choose the MIDI port your DAW uses with this PC."
                : $"The selected {label} port is not currently available.");
            if (problem is not null) problem.Foreground = Ui.Red;
            return [Ui.Setting(label, Ui.Choice(label, choices, chosen, id => edit.Set(key, id))), problem];
        }

        string counter = s.Timecode ? "mtc" : s.Both ? "both" : "daw";
        (string, string)[] sources = !daw.HasCounter ? [("mtc", "MIDI timecode")] : daw == DawProfile.ProTools ? [("daw", "DAW main counter"), ("mtc", "MIDI timecode")]
            : [("daw", "DAW main counter"), ("mtc", "MIDI timecode"), ("both", "DAW main counter + MTC")];
        return
        [
            Ui.Card("Display", edit.Toggle("Show title", "showHeader", s.ShowsTitle), edit.Toggle("Show counter", "showTimer", s.ShowsCounter), edit.Toggle("Show transport buttons", "showTransportButtons", s.ShowsButtons)),
            Ui.Card("Connection",
            [
                Ui.Setting("DAW", Ui.Choice("DAW", [.. kinds.Select(k => (k.Id, k.Title))], daw.Id, id => session.Edit("Change DAW Transport Settings", () =>
                {
                    var (o, picked) = (DawTransportSettings.Edit(module), DawProfile.From(id));
                    (o["dawType"], o["commandMode"], o["displayMode"]) = (id, picked.Preferred.ToString().ToLowerInvariant(), picked.HasCounter ? "automatic" : "timecode");
                    if (!picked.HasCounter || picked == DawProfile.ProTools) o["appendMTCToDAWDisplay"] = false;
                }))),
                Note($"Protocol: {daw.Protocol}\nCounter: {daw.Counter}\nExpected: {daw.Formats}\n{daw.Notes}"),
                Ui.Setting("Connection name", Ui.Field("Connection name", s.Name, v => edit.Set("connectionName", v, SessionChange.Content), "Optional")),
                .. Port("MIDI input", "midiInputSourceID", s.Input, midi.Inputs, DawTransportSettings.MacInput, "Relay HUI In"),
                .. Port("MIDI output", "midiOutputDestinationID", s.Output, midi.Outputs, DawTransportSettings.MacOutput, "Relay HUI Out"),
                Ui.Plain("Refresh MIDI devices", () => { midi.Refresh(); refresh(); }), Note(daw.Setup),
            ]),
            Ui.Card("Network MIDI", new NetworkMidiRows(context.NetworkMidi, s, id => session.Edit("Change DAW Transport Settings", () =>
                {
                    var o = DawTransportSettings.Edit(module);
                    (o["midiInputSourceID"], o["midiOutputDestinationID"]) = (id, id);
                })), Note(NetworkMidiRows.Help(daw))),
            Ui.Card("Counter", Ui.Setting("Source", Ui.Choice("Counter source", sources, counter, v => session.Edit("Change DAW Transport Settings", () =>
                {
                    var o = DawTransportSettings.Edit(module);
                    (o["displayMode"], o["appendMTCToDAWDisplay"]) = (v == "mtc" ? "timecode" : "automatic", v == "both");
                }))),
                counter == "daw" ? null : MidiRate(s.Input),
                Note(counter switch
                {
                    "daw" => "Shows whatever the DAW main counter is sending over HUI or MCU, including bars|beats or time.", "mtc" => "Shows MIDI timecode from the selected MIDI input instead of the DAW HUI/MCU counter.",
                    _ => "Shows the DAW main counter and adds separate MIDI timecode underneath when MTC is available.",
                })),
            Ui.Card("Advanced", edit.Toggle("Show debug UI", "showDebugUI", s.ShowsDetails)),
        ];
    }
}
