using System.Globalization;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Core.Speech;

namespace Relay.Desktop;

/// <summary>The Transcription side of Settings › Audio Inputs: the speech model, and the inputs with their gain and word filters.</summary>
internal sealed class TranscriptionInputsList : Decorator
{
    private readonly Gear gear;
    private readonly Func<string, string, string, Task<bool>> confirm;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private IReadOnlyList<AudioDevice> devices = [];
    private string? chosen;
    private AudioLine? line;
    private double peak;
    private bool heard;
    private Action? show, showProgress;

    public TranscriptionInputsList(Gear gear, Func<string, string, string, Task<bool>> confirm)
    {
        (this.gear, this.confirm) = (gear, confirm);
        timer.Tick += (_, _) =>
        {
            show?.Invoke();
            showProgress?.Invoke();
        };
    }

    private TranscriptionInput? Input => chosen is null ? null : gear.Connections.TranscriptionInputs.FirstOrDefault(i => Json.SameId(i.Id, chosen));

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        gear.Speech.Changed += Again;
        timer.Start();
        Listen();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        gear.Speech.Changed -= Again;
        timer.Stop();
        line?.Dispose();
        line = null;
        base.OnDetachedFromVisualTree(e);
    }

    private void Again() => Refresh(devices);

    /// <summary>For the level meter, while this input is open here.</summary>
    private void Listen()
    {
        line?.Dispose();
        line = null;
        (peak, heard) = (0, false);
        if (Input is not { } input) return;
        line = new(gear.Audio, () => gear.Network.Now(), input.DeviceId, input.Channel, (samples, _) =>
        {
            float most = 0;
            foreach (float s in samples) most = Math.Max(most, Math.Abs(s));
            Volatile.Write(ref peak, most);
            Volatile.Write(ref heard, true);
        }, () => Volatile.Write(ref heard, false));
    }

    private void Choose(string? id)
    {
        chosen = id;
        Listen();
        Again();
    }

    private void Save(Action<TranscriptionInput> change, bool redraw = false)
    {
        if (Input is not { } input) return;
        change(input);
        gear.Connections.Put(TranscriptionInput.Kind, input);
        if (redraw) Again();
    }

    public void Refresh(IReadOnlyList<AudioDevice> found)
    {
        devices = found;
        var inputs = gear.Connections.TranscriptionInputs;
        var add = Ui.Glyph(Icons.Plus, "Add Input", () =>
        {
            var input = TranscriptionInput.Create($"Input {inputs.Count + 1}");
            gear.Connections.Put(TranscriptionInput.Kind, input);
            Choose(input.Id);
        }, Ui.Primary, 15);
        var list = Ui.Column(4, Ui.Split(Ui.Text("Transcription", 11, 600, Ui.Secondary), add));
        foreach (var input in inputs) list.Children.Add(Row(input));
        if (list.Children.Count == 1) list.Children.Add(Ui.Wrapped("No transcription inputs. Click + to add one.", 11));
        list.Children.Add(Ui.Wrapped("Transcription inputs have independent auto-gain from measurement inputs.", 11));
        show = null;
        Control right = Input is { } picked ? Detail(picked) : Ui.Wrapped("Choose a transcription input from the list to edit its settings.");
        var body = new Grid { ColumnDefinitions = new("230,*"), ColumnSpacing = 20, Children = { list, right } };
        (list.VerticalAlignment, right.VerticalAlignment) = (VerticalAlignment.Top, VerticalAlignment.Top);
        Grid.SetColumn(right, 1);
        Child = Ui.Column(16, Model(), body);
        show?.Invoke();
        showProgress?.Invoke();
    }

    // The speech model

    private Border Model()
    {
        var speech = gear.Speech;
        var rows = new List<Control?>();
        showProgress = null;
        foreach (var model in speech.Models)
        {
            bool installed = speech.IsInstalled(model), on = speech.Chosen == model;
            var pick = new RadioButton { IsChecked = on, GroupName = "speech model", Content = Ui.Text(model.Title, 13, 600) };
            AutomationProperties.SetName(pick, $"Use the {model.Title} speech model");
            pick.IsCheckedChanged += (_, _) => { if (pick.IsChecked == true && speech.Chosen != model) speech.Chosen = model; };
            Control action;
            if (speech.Progress?.Model == model)
            {
                var bar = new ProgressBar { Minimum = 0, Maximum = 1, MinWidth = 0, Width = 120, Height = 5, Foreground = Ui.Accent, VerticalAlignment = VerticalAlignment.Center };
                var percent = Ui.Text("", 11, 400, Ui.Secondary);
                showProgress = () => { if (speech.Progress is { } p) (bar.Value, percent.Text) = (p.Part, $"{p.Part * 100:0}%"); };
                action = Ui.Row(8, bar, percent, Ui.Plain("Cancel", speech.CancelDownload));
            }
            else action = installed
                ? Ui.Row(8, Ui.Text("Downloaded", 12, 400, Ui.Green), Ui.Glyph(Icons.Trash, $"Delete the {model.Title} speech model", async () =>
                {
                    if (await confirm($"Delete the {model.Title} speech model?", "It can be downloaded again.", "Delete")) speech.Remove(model);
                }, Ui.Red))
                : Ui.Plain($"Download ({model.Size})", () => _ = speech.Download(model), enabled: speech.Progress is null);
            rows.Add(Ui.Split(pick, action));
            rows.Add(Ui.Wrapped($"{model.About} By NVIDIA, under the {model.License}: {model.Page}", 11));
            if (on && speech.Language is { } language)
            {
                rows.Add(Ui.Setting("Language", GearForms.Pick("Transcription language", SpeechModel.Languages, language, v => speech.Language = v)));
                if (language == SpeechModel.AnyLanguage) rows.Add(Ui.Wrapped("Automatic follows whoever is speaking. It gets more words right when you choose the language.", 11));
            }
        }
        if (speech.Problem is { } problem) rows.Add(Ui.Wrapped(problem, 12, Ui.Orange));
        rows.Add(Ui.Wrapped("Relay turns speech into text on this PC. Nothing that's said is sent anywhere. The download comes from GitHub, once.", 11));
        return Ui.Card("Speech Model", [.. rows]);
    }

    // Inputs

    private Grid Row(TranscriptionInput input)
    {
        bool on = Json.SameId(input.Id, chosen);
        var name = Ui.Text(input.Name, 13, 500);
        var device = Ui.Text(Where(gear, devices, input.DeviceId, input.Channel), 11, 400, Ui.Secondary);
        (name.TextTrimming, device.TextTrimming) = (TextTrimming.CharacterEllipsis, TextTrimming.CharacterEllipsis);
        var dot = new Ellipse { Width = 10, Height = 10, Fill = input.Color.ToBrush(), Margin = new(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(dot, Dock.Left);
        var row = Ui.Button(new DockPanel { Children = { dot, Ui.Column(2, name, device) } }, () => Choose(input.Id), null, 8, on ? Ui.Selected : Ui.Fill);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(10, 7));
        AutomationProperties.SetName(row, input.Name);
        AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
        return Ui.Split(row, Ui.Glyph(Icons.MinusCircle, $"Delete {input.Name}", async () =>
        {
            if (!await confirm($"Delete “{input.Name}”?", "Live Transcription tiles that use it go on with its device and channel, but without its filters.", "Delete")) return;
            gear.Connections.Remove(TranscriptionInput.Kind, input.Id);
            if (on) Choose(null);
            else Again();
        }, Ui.Red, 15));
    }

    public static string Where(Gear gear, IReadOnlyList<AudioDevice> devices, string? device, int channel) =>
        (device is null ? "Default device" : devices.FirstOrDefault(d => d.Id == device)?.Name ?? "Device unavailable") + $" · ch {channel + 1}";

    /// <summary>A field that takes effect on leaving it or on Enter, so a filter isn't applied half typed.</summary>
    private static TextBox Typed(string name, string value, string hint, Action<string> changed)
    {
        var box = Ui.Field(name, value, _ => { }, hint);
        void Commit() { if ((box.Text ?? "") != value) changed(value = box.Text ?? ""); }
        box.LostFocus += (_, _) => Commit();
        box.KeyDown += (_, e) => { if (e.Key == Key.Enter) { e.Handled = true; Commit(); } };
        return box;
    }

    private StackPanel Detail(TranscriptionInput input)
    {
        var name = Typed("Name", input.Name, "Input", v => Save(i => i.Name = v, true));
        name.Width = 200;
        var choices = new List<(string, string)> { ("", "Default") };
        choices.AddRange(devices.Select(d => (d.Id, d.Name)));
        if (input.DeviceId is { } id && devices.All(d => d.Id != id)) choices.Add((id, "Device unavailable"));
        var device = Ui.Choice("Device", choices, input.DeviceId ?? "", v => { Save(i => i.DeviceId = v.Length > 0 ? v : null, true); Listen(); });
        device.MaxWidth = 230;

        var level = new Border { Height = 8, CornerRadius = new(4), HorizontalAlignment = HorizontalAlignment.Left, Width = 0 };
        var track = Ui.Label(new Border { Height = 8, CornerRadius = new(4), Background = Ui.White(0.1), ClipToBounds = true, Child = level }, "Input Level");
        var words = Ui.Wrapped("", 11);
        show = () =>
        {
            bool on = Volatile.Read(ref heard);
            double most = on ? Volatile.Read(ref peak) : 0;
            level.Width = track.Bounds.Width * Math.Clamp(most, 0, 1);
            level.Background = most >= 0.9 ? Ui.Red : most >= 0.5 ? Ui.Gold : Ui.Lime;
            words.Text = line?.Failure ?? (on ? $"{Decibels.FromPeak(most).ToString("0.0", CultureInfo.InvariantCulture)} dBFS peak" : "Listening…");
        };

        var profanity = input.Profanity;
        void Filter(ProfanitySettings changed) => Save(i => i.Profanity = changed, true);
        bool filters = profanity.Mode != "off";
        var swaps = input.Swaps.ToList();
        var substitutions = new List<Control?>();
        for (int n = 0; n < swaps.Count; n++)
        {
            int at = n;
            void Swap(Func<(string Id, string From, string To), (string, string, string)> change) => Save(i => { swaps[at] = change(swaps[at]); i.Swaps = swaps; });
            var row = new Grid { ColumnDefinitions = new("*,Auto,*,Auto"), ColumnSpacing = 8 };
            Control[] cells =
            [
                Typed($"Transcribed {n + 1}", swaps[n].From, "Transcribed", v => Swap(s => (s.Id, v, s.To))), Ui.Icon(Icons.ArrowRight, 13, Ui.Secondary),
                Typed($"Replace with {n + 1}", swaps[n].To, "Replace with", v => Swap(s => (s.Id, s.From, v))),
                Ui.Glyph(Icons.Trash, $"Remove filter {n + 1}", () => { swaps.RemoveAt(at); Save(i => i.Swaps = swaps, true); }, Ui.Red),
            ];
            for (int c = 0; c < cells.Length; c++)
            {
                Grid.SetColumn(cells[c], c);
                row.Children.Add(cells[c]);
            }
            substitutions.Add(row);
        }
        substitutions.Add(Ui.Plain("Add Word Filter", () => Save(i => i.Swaps = [.. swaps, (Json.NewId(), "", "")], true)));
        substitutions.Add(Ui.Wrapped("Matches whole words or phrases, case-insensitively. Applied before profanity filtering, so you can swap a blocked word for a clean one. Use these for custom corrections or shorthand expansions.", 11));

        return Ui.Column(12,
            Ui.Card("Input", Ui.Setting("Name", name), Ui.Setting("Color", Ui.ColorWell("Color", input.Color, false, c => Save(i => i.Color = c)))),
            Ui.Card("Device", Ui.Setting("Device", device), Ui.Setting("Channel", Ui.Choice("Channel", [.. Enumerable.Range(0, AudioInput.MostChannels).Select(n => (n, $"{n + 1}"))], input.Channel, v =>
            {
                Save(i => i.Channel = v, true);
                Listen();
            })), track, words),
            Ui.Card("Input Gain", Ui.Setting("Auto-gain", Ui.Switch("Auto-gain", input.AutoGain, on => Save(i => i.AutoGain = on, true))),
                input.AutoGain ? Inspector.SliderRow("Sensitivity", input.Sensitivity * 100, 0, 100, 40, "%", v => Save(i => i.Sensitivity = Math.Round(v) / 100)) : null,
                Ui.Wrapped("Auto-gain normalizes signal to the transcription engine. Higher sensitivity picks up quieter speech; lower reduces background noise pickup.", 11)),
            Ui.Card("Profanity", Ui.Setting("Profanity filter", Ui.Switch("Profanity filter", filters, on => Filter(profanity with { Mode = on ? "mask" : "off" }))),
                filters ? Ui.Setting("Mode", Ui.Segments([("mask", "Mask (••••)", ""), ("remove", "Remove", "")], profanity.Mode, v => Filter(profanity with { Mode = v }))) : null,
                filters ? Ui.Setting("Use built-in list", Ui.Switch("Use built-in list", profanity.UsesList, on => Filter(profanity with { UsesList = on }))) : null,
                filters ? Ui.Text("Custom words", 13) : null, filters ? Typed("Custom words", profanity.Words, "word, another word", v => Filter(profanity with { Words = v })) : null,
                Ui.Wrapped("Mask replaces detected words with bullets. Remove drops them entirely. Custom words are comma-separated and match whole words, case-insensitively.", 11)),
            Ui.Card("Word Substitutions", [.. substitutions]));
    }
}
