using System.Diagnostics;
using System.Globalization;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;
using Relay.Core;
using Relay.Core.Audio;

namespace Relay.Desktop;

/// <summary>Settings › Audio Inputs: the microphones and interface channels tiles measure, their calibration, and SPL logging.</summary>
public sealed class AudioInputsPage : UserControl
{
    private static readonly TimeSpan CaptureTime = TimeSpan.FromSeconds(5);

    private readonly Gear gear;
    private readonly Func<string, Task<string?>> chooseFolder;
    private readonly Func<string, string, string, Task<bool>> confirm;
    private readonly TranscriptionInputsList transcription;
    private bool showsTranscription;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private IReadOnlyList<AudioDevice> devices = [];
    private string? chosen;
    private Relay.Core.Gear.Shared<string, AudioMonitor>.Lease? held;
    private Calibrating? calibrating;
    private Action? show;

    /// <summary>A calibration in progress. Cancel puts the first offset back.</summary>
    private sealed class Calibrating(double original)
    {
        public double Original => original;
        public double Target { get; set; } = 94;
        public double? Captured { get; set; }
        public DateTimeOffset? Began { get; set; }
        public DateTimeOffset LastAt { get; set; }
        public List<double> Levels { get; } = [];
        public string? Problem { get; set; }
    }

    public AudioInputsPage(Gear gear, Func<string, Task<string?>> chooseFolder, Func<string, string, string, Task<bool>> confirm, bool showsTranscription = false)
    {
        (this.gear, this.chooseFolder, this.confirm) = (gear, chooseFolder, confirm);
        timer.Tick += (_, _) => Follow();
        (transcription, this.showsTranscription) = (new(gear, confirm), showsTranscription);
    }

    private AudioInput? Input => gear.Connections.AudioInput(chosen);

    protected override void OnAttachedToVisualTree(VisualTreeAttachmentEventArgs e)
    {
        base.OnAttachedToVisualTree(e);
        timer.Start();
        Refresh();
        LoadDevices();
    }

    protected override void OnDetachedFromVisualTree(VisualTreeAttachmentEventArgs e)
    {
        timer.Stop();
        EndCalibration(false);
        held?.Dispose();
        held = null;
        base.OnDetachedFromVisualTree(e);
    }

    /// <summary>A driver can take a while to answer, so the page doesn't wait for it.</summary>
    private async void LoadDevices()
    {
        devices = await Task.Run(gear.Audio.Devices);
        if (VisualRoot is not null) Refresh();
    }

    private void Choose(string? id)
    {
        EndCalibration(false);
        chosen = id;
        held?.Dispose();
        held = gear.HoldInput(id);
        Refresh();
    }

    private void Save(Action<AudioInput> change)
    {
        if (Input is not { } input) return;
        change(input);
        gear.Connections.Put(AudioInput.Kind, input);
    }

    private void Refresh()
    {
        (transcription.Parent as Panel)?.Children.Remove(transcription);
        var kinds = Ui.Segments([(false, "Measurement", "Inputs for SPL Meter, RTA and Spectrograph"), (true, "Transcription", "Inputs for Live Transcription")], showsTranscription, on =>
        {
            if (on) Choose(null);
            showsTranscription = on;
            Refresh();
        });
        kinds.HorizontalAlignment = HorizontalAlignment.Left;
        if (showsTranscription)
        {
            show = null;
            transcription.Refresh(devices);
            Content = SettingsPanel.Frame("Audio Inputs", null, Ui.Column(16, kinds, transcription));
            return;
        }
        var add = Ui.Glyph(Icons.Plus, "Add Input", () =>
        {
            var input = AudioInput.Create($"Input {gear.Connections.AudioInputs.Count + 1}");
            gear.Connections.Put(AudioInput.Kind, input);
            Choose(input.Id);
        }, Ui.Primary, 15);
        var list = Ui.Column(4, Ui.Split(Ui.Text("Measurement", 11, 600, Ui.Secondary), add));
        foreach (var input in gear.Connections.AudioInputs) list.Children.Add(Row(input));
        if (list.Children.Count == 1) list.Children.Add(Ui.Wrapped("No measurement inputs. Click + to add one.", 11));
        var left = Ui.Column(16, list, Logging());
        show = null;
        Control right = Input is not { } picked ? Ui.Wrapped("Choose a measurement input from the list to edit its settings.") : calibrating is { } c ? Calibration(picked, c) : Detail(picked);
        var body = new Grid { ColumnDefinitions = new("230,*"), ColumnSpacing = 20, Children = { left, right } };
        (left.VerticalAlignment, right.VerticalAlignment) = (VerticalAlignment.Top, VerticalAlignment.Top);
        Grid.SetColumn(right, 1);
        Content = SettingsPanel.Frame("Audio Inputs", null, Ui.Column(16, kinds, body));
        show?.Invoke();
    }

    private string DeviceName(AudioInput input) => (input.DeviceId is null ? "Default device" : devices.FirstOrDefault(d => d.Id == input.DeviceId)?.Name ?? "Device unavailable") + $" · ch {input.Channel + 1}";

    private Grid Row(AudioInput input)
    {
        bool on = Json.SameId(input.Id, chosen);
        var name = Ui.Text(input.Name, 13, 500);
        var device = Ui.Text(DeviceName(input), 11, 400, Ui.Secondary);
        (name.TextTrimming, device.TextTrimming) = (TextTrimming.CharacterEllipsis, TextTrimming.CharacterEllipsis);
        var dot = new Ellipse { Width = 10, Height = 10, Fill = input.Color.ToBrush(), Margin = new(0, 0, 10, 0), VerticalAlignment = VerticalAlignment.Center };
        DockPanel.SetDock(dot, Dock.Left);
        var row = Ui.Button(new DockPanel { Children = { dot, Ui.Column(2, name, device) } }, () => Choose(input.Id), null, 8, on ? Ui.Selected : Ui.Fill);
        (row.HorizontalAlignment, row.HorizontalContentAlignment, row.Padding) = (HorizontalAlignment.Stretch, HorizontalAlignment.Stretch, new(10, 7));
        AutomationProperties.SetName(row, input.Name);
        AutomationProperties.SetItemStatus(row, on ? "Selected" : "");
        return Ui.Split(row, Ui.Glyph(Icons.MinusCircle, $"Delete {input.Name}", async () =>
        {
            if (!await confirm($"Delete “{input.Name}”?", "This will remove the input from all modules that reference it.", "Delete")) return;
            if (Json.SameId(input.Id, chosen)) Choose(null);
            gear.Connections.Remove(AudioInput.Kind, input.Id);
            Refresh();
        }, Ui.Red, 15));
    }

    private StackPanel Detail(AudioInput input)
    {
        var name = Ui.Field("Name", input.Name, v => Save(i => i.Name = v), "Input");
        // The list shows the new name once it's typed.
        name.LostFocus += (_, _) => { if (VisualRoot is not null) Dispatcher.UIThread.Post(Refresh); };
        name.Width = 200;
        var choices = new List<(string, string)> { ("", "Default") };
        choices.AddRange(devices.Select(d => (d.Id, d.Name)));
        if (input.DeviceId is { } id && devices.All(d => d.Id != id)) choices.Add((id, "Device unavailable"));
        var device = Ui.Choice("Device", choices, input.DeviceId ?? "", v => { Save(i => i.DeviceId = v.Length > 0 ? v : null); Refresh(); });
        device.MaxWidth = 230;

        var level = new Border { Height = 8, CornerRadius = new(4), HorizontalAlignment = HorizontalAlignment.Left, Width = 0 };
        var track = new Border { Height = 8, CornerRadius = new(4), Background = Ui.White(0.1), ClipToBounds = true, Child = level };
        var words = Ui.Wrapped("", 11);
        show = () =>
        {
            var reading = held?.Value.Reading;
            bool heard = reading is { IsLost: false };
            double peak = heard ? Math.Pow(10, reading!.RawPeak / 20) : 0;
            level.Width = track.Bounds.Width * Math.Clamp(peak, 0, 1);
            level.Background = peak >= 0.3 ? Ui.Red : peak >= 0.18 ? Brushes.Gold : Brushes.LimeGreen;
            words.Text = held?.Value.Failure ?? (reading is null ? "Listening…" : heard ? $"{reading.RawPeak.ToString("0.0", CultureInfo.InvariantCulture)} dBFS peak" : "No signal from this device.");
        };
        AutomationProperties.SetName(track, "Input Level");

        var offset = Ui.Row(8, Ui.Number("Calibration Offset (dB)", input.Calibration, -200, 200, v => { Save(i => i.Calibration = v); Refresh(); }, 70));
        if (input.Calibration != 0) offset.Children.Insert(0, Ui.Plain("Reset to 0 dB", () => { Save(i => i.Calibration = 0); Refresh(); }, Ui.Red));
        return Ui.Column(12,
            Ui.Card("Input", Ui.Setting("Name", name), Ui.Setting("Color", Ui.ColorWell("Color", input.Color, false, c => Save(i => i.Color = c)))),
            Ui.Card("Device", Ui.Setting("Device", device), Ui.Setting("Channel", Ui.Choice("Channel", [.. Enumerable.Range(0, AudioInput.MostChannels).Select(n => (n, $"{n + 1}"))], input.Channel, v => { Save(i => i.Channel = v); Refresh(); }))),
            Ui.Card("Input Level", track, words),
            Ui.Card("Calibration", Ui.Setting("Calibration Offset (dB)", offset), Ui.Plain("Calibrate…", () => { calibrating = new(input.Calibration); Refresh(); }),
                Ui.Wrapped("Offset applied to all SPL readings from this input across every module.", 11)));
    }

    // Calibration

    private static string Decibels(double level) => level.ToString("0.0", CultureInfo.InvariantCulture);

    private double Raw => held?.Value.Reading is { IsLost: false } reading ? reading.Raw : -120;

    private Border Calibration(AudioInput input, Calibrating c)
    {
        var progress = new ProgressBar { Minimum = 0, Maximum = 1, MinWidth = 0, Foreground = Ui.Accent, Height = 5 };
        var percent = Ui.Text("", 11, 400, Ui.Secondary);
        var measured = Ui.Text("", 13, 400, Ui.Secondary);
        var required = Ui.Text("", 13, 400, Ui.Secondary);
        AutomationProperties.SetName(measured, "Measured level");
        var capture = Ui.Prominent(c.Began is null ? "Capture & Apply" : "Capturing…", () =>
        {
            (c.Began, c.Problem, c.Captured) = (gear.Network.Now(), null, null);
            c.Levels.Clear();
            Refresh();
        });
        (capture.IsEnabled, capture.HorizontalAlignment) = (c.Began is null, HorizontalAlignment.Right);
        var done = Ui.Plain("Done", () => { EndCalibration(true); Refresh(); }, enabled: c.Began is null);
        show = () =>
        {
            double part = c.Began is { } began ? Math.Clamp((gear.Network.Now() - began) / CaptureTime, 0, 1) : 1, level = c.Captured ?? Raw;
            (progress.Value, percent.Text) = (part, $"{part * 100:0}%");
            measured.Text = $"Measured Level is: {Decibels(level)} dBFS RMS";
            required.Text = $"{Decibels(c.Target - level)} dB";
        };
        double typed = input.Calibration;
        var offset = Ui.Number("Offset dB", input.Calibration, -200, 200, v => typed = v, 70);
        return Ui.Card($"Calibrate {input.Name}", Ui.Text("Calibration Progress", 13, 600), progress, percent, measured, c.Problem is { } problem ? Ui.Wrapped(problem, 11, Brushes.Orange) : null,
            Ui.Setting("Set this value to:", Ui.Row(6, Ui.Number("Set this value to", c.Target, 0, 200, v => { c.Target = v; Apply(c); }, 70), Ui.Text("dB", 13, 400, Ui.Secondary))),
            Ui.Setting("Offset required is:", required), Ui.Setting("Current Offset", Ui.Text($"{Decibels(input.Calibration)} dB", 13, 400, Ui.Secondary)),
            Ui.Setting("Set it by hand", Ui.Row(8, offset, Ui.Plain("Set Offset", () => { c.Captured = null; Save(i => i.Calibration = typed); Refresh(); }))),
            capture, Ui.Split(Ui.Row(0, Ui.Plain("Cancel", () => { EndCalibration(false); Refresh(); })), done));
    }

    private void Apply(Calibrating c)
    {
        if (c.Captured is { } level) Save(i => i.Calibration = c.Target - level);
        Refresh();
    }

    private void EndCalibration(bool keep)
    {
        if (calibrating is not { } c) return;
        calibrating = null;
        if (!keep && Input?.Calibration != c.Original) Save(i => i.Calibration = c.Original);
    }

    private void Follow()
    {
        if (calibrating is { Began: { } began } c)
        {
            if (held?.Value.Reading is { IsLost: false } reading && reading.At > c.LastAt && reading.Raw > -115)
            {
                c.LastAt = reading.At;
                c.Levels.Add(reading.Raw);
            }
            if (gear.Network.Now() - began >= CaptureTime)
            {
                c.Began = null;
                double change = c.Levels.Count == 0 ? 0 : c.Levels.Max() - c.Levels.Min();
                if (Relay.Core.Audio.Decibels.Average(c.Levels) is not { } average) c.Problem = "No signal detected. Check the input and the calibrator, then try again.";
                else if (change > 2) c.Problem = $"Signal varied by {Decibels(change)} dB. Keep it within ±1 dB.";
                else c.Captured = average;
                Apply(c);
            }
        }
        show?.Invoke();
    }

    // SPL logging

    private Border Logging()
    {
        var log = gear.SplLogging;
        string folder = log.ActiveFolder ?? log.ChosenFolder ?? log.UsualFolder;
        var path = Ui.Text(folder, 11, 400, Ui.Secondary);
        path.TextTrimming = TextTrimming.PathSegmentEllipsis;
        ToolTip.SetTip(path, folder);
        var pick = Ui.Row(6, Ui.Plain("Choose…", async () =>
        {
            if (await chooseFolder("Choose a folder for SPL logs") is not { } to) return;
            log.Choose(to);
            Refresh();
        }));
        if (log.ChosenFolder is not null) pick.Children.Add(Ui.Plain("Use Default", () => { log.Choose(null); Refresh(); }));
        var button = Ui.Button(Ui.Row(6, Ui.Icon(log.IsLogging ? Icons.Stop : Icons.Record, 13, log.IsLogging ? Ui.Red : Ui.Primary), Ui.Text(log.IsLogging ? "Stop Logging" : "Start Logging", 13, 500)), () =>
        {
            if (log.IsLogging) log.Stop();
            else log.Start();
            Refresh();
        }, null, 7, Ui.Fill);
        AutomationProperties.SetName(button, log.IsLogging ? "Stop Logging" : "Start Logging");
        button.HorizontalAlignment = HorizontalAlignment.Left;
        int count = gear.Connections.AudioInputs.Count;
        return Ui.Card("SPL Logging", Ui.Text(log.ChosenFolder is null ? "Folder (default)" : "Folder", 12), path, pick,
            log.Notice is { } notice ? Ui.Wrapped(notice, 11) : null, log.Failure is { } failure ? Ui.Wrapped(failure, 11, Brushes.Orange) : null, button,
            log.IsLogging ? Ui.Wrapped($"Recording {count} input{(count == 1 ? "" : "s")}…", 11) : null);
    }
}
