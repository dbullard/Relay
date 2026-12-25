using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Speech;

namespace Relay.Desktop;

/// <summary>The sidebar's settings for Live Transcription.</summary>
internal sealed partial class ModuleCards
{
    private IReadOnlyList<AudioDevice>? audioDevices;

    /// <summary>For the names of devices. A driver can take a while to answer, so nothing waits for it.</summary>
    private async void LoadAudioDevices()
    {
        audioDevices = [];
        await Task.Yield();
        audioDevices = await Task.Run(Gear.Audio.Devices);
        refresh();
    }

    public Control[] Transcription(ModuleModel module)
    {
        if (audioDevices is null) LoadAudioDevices();
        var s = TranscriptionSettings.From(module);
        var edit = Inside(module, "Live Transcription");
        var inputs = Gear.Connections.TranscriptionInputs;
        int on = TranscriptionSettings.Enabled(session.File!);
        void Change(string key, Action<JsonArray> change, SessionChange kind = All) => session.Edit("Change Live Transcription Settings", () =>
        {
            if (module.Settings.Arr("sources") is not { } list) module.Settings["sources"] = list = [];
            change(list);
        }, kind, $"{key}-{module.Id}");

        var rows = new List<Control?>();
        for (int i = 0; i < s.Sources.Count; i++)
        {
            if (i > 0) rows.Add(Ui.Divider());
            rows.AddRange(SourceRows(s, i, inputs, on, Change));
        }
        if (s.Sources.Count == 0) rows.Add(Note("No inputs yet."));
        var menu = new MenuFlyout();
        void Item(string title, Action action)
        {
            var item = new MenuItem { Header = title };
            item.Click += (_, _) => action();
            menu.Items.Add(item);
        }
        foreach (var input in inputs.Where(i => !s.Sources.Any(x => Json.SameId(x.InputId, i.Id)))) Item(input.Name, () => Change("add", list =>
        {
            var source = TranscriptionSource.Create(input);
            if (on >= TranscriptionSettings.MostSources) source["isEnabled"] = false;
            list.Add(source);
        }));
        if (menu.Items.Count > 0) menu.Items.Add(new Separator());
        Item("New input…", () => context.OpenSettings(TranscriptionPage));
        var add = Ui.Plain("Add input", () => { });
        add.Flyout = menu;
        rows.Add(Ui.Split(add, Link("Edit transcription inputs…", () => context.OpenSettings(TranscriptionPage))));
        rows.Add(Note(on >= TranscriptionSettings.MostSources ? $"All {TranscriptionSettings.MostSources} inputs this dashboard allows are on. Turn one off on another tile to turn on more here."
            : $"Inputs on across this dashboard: {on} of {TranscriptionSettings.MostSources}. Several can share one transcript; more than 2 at once may slow it down."));

        Grid Limit(string label, string key, int value, int most, string unit) => Ui.Setting(label, Ui.Row(6, Ui.Number(label, value, 0, most, v => session.Edit("Change Live Transcription Settings", () =>
        {
            if (module.Settings.Obj("retention") is not { } limits) module.Settings["retention"] = limits = [];
            limits[key] = (int)v;
        }), 70), Ui.Text(unit, 11, 400, Ui.Secondary)));
        var label = Ui.Field("Label", module.Settings.Str("label") ?? "", v => edit.Set("label", v, SessionChange.Content), "Live Transcription");
        label.Width = 170;
        return
        [
            Ui.Card("General", edit.Toggle("Enabled", "isEnabled", s.IsEnabled), edit.Toggle("Listen outside Live mode", "listensOutsideLiveMode", s.ListensOutsideLive),
                Note(s.ListensOutsideLive ? "Keeps transcribing while you edit, so word triggers still fire. Inputs set to “Only in Live mode” still stop." : "Transcribes only in Live mode."),
                Ui.Setting("Label", label), Gear.Speech.IsReady ? null : Ui.Wrapped("Relay needs a speech model to transcribe. Get one in Settings › Audio Inputs.", 11, Brushes.Orange)),
            Ui.Card("Inputs", [.. rows]),
            Ui.Card("Display", edit.Toggle("Relative timestamps", "usesRelativeTimestamps", s.RelativeTimes)),
            Ui.Card("History", Ui.Setting("Limit transcript history", Ui.Switch("Limit transcript history", s.Limits.IsOn, v => session.Edit("Change Live Transcription Settings", () =>
                {
                    if (module.Settings.Obj("retention") is not { } limits) module.Settings["retention"] = limits = [];
                    limits["limitsEnabled"] = v;
                }))),
                s.Limits.IsOn ? Limit("Keep the last", "maxMinutes", s.Limits.Minutes, 240, "min") : null, s.Limits.IsOn ? Limit("Most lines", "maxEntries", s.Limits.Lines, 5000, "") : null,
                s.Limits.IsOn ? Limit("Most characters", "maxCharacters", s.Limits.Characters, 200_000, "") : null,
                Note(s.Limits.IsOn ? "The oldest lines are dropped once any limit is reached. Set a limit to 0 to turn it off." : "The transcript keeps every line until you clear it.")),
            Ui.Card("Advanced", edit.Toggle("Show diagnostics", "showsDiagnostics", s.ShowsDiagnostics), Note("Copy, export and clear the transcript from the tile's ••• menu.")),
        ];
    }

    /// <summary>Opens Settings › Audio Inputs at its transcription inputs.</summary>
    public const string TranscriptionPage = "Transcription Inputs";

    private IEnumerable<Control?> SourceRows(TranscriptionSettings s, int index, IReadOnlyList<TranscriptionInput> inputs, int on, Action<string, Action<JsonArray>, SessionChange> change)
    {
        var source = s.Sources[index];
        var input = source.Effective(inputs);
        string name = input?.Name ?? (source.DisplayName.Length > 0 ? source.DisplayName : "Unknown input");
        void Edit(string key, JsonNode? value, SessionChange kind = All) => change($"{key}-{source.Id}", list =>
        {
            if (list[index] is not JsonObject o) return;
            if (value is null) o.Remove(key);
            else o[key] = value;
        }, kind);
        void LinkTo(TranscriptionInput to) => Edit("transInputID", to.Id);

        var title = Ui.Text(name, 13, 500, input is null ? Ui.Secondary : null);
        title.TextTrimming = TextTrimming.CharacterEllipsis;
        var about = Ui.Column(1, title);
        if (input is not null)
        {
            var where = Ui.Text($"{TranscriptionInputsList.Where(Gear, audioDevices ?? [], input.DeviceId, input.Channel)} · {(input.AutoGain ? "Auto-gain" : "Fixed gain")}", 11, 400, Ui.Secondary);
            where.TextTrimming = TextTrimming.CharacterEllipsis;
            about.Children.Add(where);
        }
        var toggle = Ui.Switch($"Transcribe {name}", source.IsEnabled, v => Edit("isEnabled", v));
        toggle.IsEnabled = source.IsEnabled || on < TranscriptionSettings.MostSources;
        var end = Ui.Row(6);
        if (s.Sources.Count > 1) end.Children.Add(Ui.Glyph(Icons.Trash, $"Remove {name} from this tile", () => change("remove", list => list.RemoveAt(index), All), Ui.Red));
        end.Children.Add(toggle);
        yield return Ui.Split(new DockPanel { HorizontalSpacing = 10, Children = { Ui.ColorWell($"Transcript color for {name}", source.Color, false, c => Edit("color", c.ToJson(), SessionChange.Content)), about } }, end);

        var called = Ui.Field($"Name in transcript for {name}", source.ChannelName ?? "", v => Edit("channelName", v.Length > 0 ? v : null, SessionChange.Content), name);
        called.Width = 150;
        yield return Ui.Setting("Name in transcript", called);
        if (s.ListensOutsideLive) yield return Ui.Setting("Only in Live mode", Ui.Switch($"Only in Live mode for {name}", source.LiveOnly, v => Edit("liveModeOnly", v)));
        if (source.Linked(inputs) is not null) yield break;

        if (input is not null)
        {
            yield return Note($"Not linked. Using {input.Name}, the input on the same device and channel.");
            yield return Ui.Row(0, Ui.Plain("Link", () => LinkTo(input)));
            yield break;
        }
        yield return Ui.Wrapped(s.Profanity.Mode == "off" ? "Not linked to a transcription input, so no profanity or word filters apply."
            : "Not linked to a transcription input. Only this tile's older profanity setting applies; word filters don't.", 11, Brushes.Orange);
        var links = Ui.Column(6);
        if (inputs.Count > 0)
        {
            var menu = new MenuFlyout();
            foreach (var other in inputs)
            {
                var item = new MenuItem { Header = other.Name };
                item.Click += (_, _) => LinkTo(other);
                menu.Items.Add(item);
            }
            var pick = Ui.Plain("Link to input", () => { });
            (pick.Flyout, pick.HorizontalAlignment) = (menu, Avalonia.Layout.HorizontalAlignment.Left);
            links.Children.Add(pick);
        }
        var create = Ui.Plain("Create input from this source", () =>
        {
            var made = TranscriptionInput.Create(source.Name(inputs));
            (made.DeviceId, made.Channel, made.Color, made.Profanity) = (source.DeviceId, source.Channel, source.Color, s.Profanity);
            Gear.Connections.Put(TranscriptionInput.Kind, made);
            LinkTo(made);
        });
        create.HorizontalAlignment = Avalonia.Layout.HorizontalAlignment.Left;
        links.Children.Add(create);
        yield return links;
    }
}
