using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Headless;
using Avalonia.Headless.XUnit;
using Avalonia.Input;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Audio;
using Relay.Desktop;
using Xunit;

namespace Relay.Tests;

/// <summary>SPL Meter, RTA and Spectrograph tiles, and the page their inputs are set up on, against pretend microphones.</summary>
public sealed partial class WindowTests
{
    private AudioInput AddInput(string name, double calibration = 0, int channel = 0)
    {
        var input = AudioInput.Create(name);
        (input.Calibration, input.Channel) = (calibration, channel);
        Saved.Put(AudioInput.Kind, input);
        return input;
    }

    private static JsonObject Kind(JsonObject module, params (string Key, JsonNode Value)[] settings)
    {
        var inside = new ModuleModel(module).Settings;
        foreach (var (key, value) in settings) inside[key] = value;
        return module;
    }

    /// <summary>Plays into every open input, and lets the tiles draw it.</summary>
    private async Task Play(double hz, double peak, double seconds)
    {
        audio.Tone(hz, peak, seconds);
        await Task.Delay(120);
        Settle();
    }

    [AvaloniaFact]
    public async Task Audio_tiles_measure_in_Live_Mode()
    {
        window.New(1920, 1080);
        var front = AddInput("Front of House", 110);
        var balcony = AddInput("Balcony", 100, 1);
        balcony.Color = new(0.2, 0.7, 1);
        Saved.Put(AudioInput.Kind, balcony);
        AddTile("Meter", 40, 40, 560, 460, Kind(ModuleModel.CreateSplMeter(), ("inputID", front.Id), ("limitColorEnabled", true), ("averagingEnabled", true), ("showBarMeter", true)));
        AddTile("Lows", 40, 540, 560, 460, Kind(ModuleModel.CreateSplMeter(), ("inputID", front.Id), ("weighting", "ca")));
        AddTile("RTA", 640, 40, 1240, 460, Kind(ModuleModel.CreateRta(), ("inputID", front.Id), ("additionalInputIDs", new JsonArray(balcony.Id))));
        AddTile("Waterfall", 640, 540, 800, 460, Kind(ModuleModel.CreateSpectrograph(), ("linkToRTA", true)));
        AddTile("Empty", 1480, 540, 400, 200, ModuleModel.CreateSplMeter());
        AddTile("Gone", 1480, 780, 400, 220, Kind(ModuleModel.CreateRta(), ("inputID", Json.NewId())));
        DrawTiles();
        Assert.True(Shows("Paused: Enable Live Mode to start"));
        Assert.True(Shows("Choose an input in this tile's settings."));
        Assert.True(Shows("Input not available"));
        await Until(() => audio.Open.Count == 0);

        Session.SetLive(true);
        await Until(() => audio.Open.Count == 2);
        await Play(100, 0.05, 0.6);
        await Play(1000, 0.2, 2);
        // 110 dB of calibration, less 17 for the tone.
        await Until(() => ShowsPart("Max All 9"));
        Assert.True(Shows("Near Limit"));
        await Play(440, 0.2, 0.4);
        var rta = Find<Control>("RTA, Front of House, Balcony");
        window.MouseMove(rta.TranslatePoint(new(rta.Bounds.Width * 0.45, 60), window)!.Value);
        Snapshot("audio-tiles");

        // The meter goes on while another tab is in view.
        int before = window.Modules.Meters[Session.Tab!.Tiles.First().Modules[0].Id].Version;
        audio.Tone(1000, 0.9, 0.5);
        Assert.True(window.Modules.Meters[Session.Tab.Tiles.First().Modules[0].Id].Version > before);

        Click(Find<Button>("Hide Balcony"));
        Settle();
        Assert.NotNull(Find<Button>("Show Balcony"));

        // The device goes away.
        audio.Refusal = "This device isn't connected.";
        gear.Now += TimeSpan.FromSeconds(5);
        foreach (var monitor in window.Modules.Gear.Inputs.Running) monitor.Check();
        await Until(() => Shows("No signal from input") && Shows("This device isn't connected."));
        audio.Refusal = null;

        Session.SetLive(false);
        await Until(() => audio.Open.Count == 0);
    }

    [AvaloniaFact]
    public async Task Audio_tiles_say_why_there_is_no_sound()
    {
        window.New(1920, 1080);
        var front = AddInput("Front of House", 110);
        AddTile("Meter", 40, 40, 560, 460, Kind(ModuleModel.CreateSplMeter(), ("inputID", front.Id)));
        AddTile("RTA", 640, 40, 1240, 460, Kind(ModuleModel.CreateRta(), ("inputID", front.Id)));
        AddTile("Waterfall", 640, 540, 800, 460, Kind(ModuleModel.CreateSpectrograph(), ("linkToRTA", true)));
        DrawTiles();
        audio.Refusal = "This computer has no default input.";
        Session.SetLive(true);
        int Said(string words) => window.GetVisualDescendants().OfType<TextBlock>().Count(t => t.IsEffectivelyVisible && t.Text == words);
        await Until(() => Said("No signal from input") == 3 && Said(audio.Refusal) == 3);
        Snapshot("audio-no-input");
        audio.Refusal = null;
    }

    [AvaloniaFact]
    public void Audio_tiles_have_their_settings()
    {
        window.New(1920, 1080);
        var input = AddInput("Front of House", 100);
        Session.AddTile(module: ModuleModel.CreateSplMeter());
        JsonObject Now() => Session.SelectedTile!.Modules[^1].Settings;
        OpenSidebar();
        Choose("Input", "Front of House");
        Assert.Equal(input.Id, Now().Str("inputID"));
        Click(ScrolledTo(Find<ToggleButton>("Average SPL")));
        Click(ScrolledTo(WithText("5m")));
        Assert.Equal(300, Now().Num("averagingWindowSeconds"));
        Click(ScrolledTo(Find<ToggleButton>("Color by limits")));
        ScrolledTo(Find<TextBox>("Alert (dB)"));
        Fill("Alert (dB)", "80");
        Press(Key.Enter);
        // An alert can't come before its warning.
        Assert.Equal(90, Now().Num("limitAlertDb"));
        Click(ScrolledTo(WithText("C-A")));
        Assert.True(Shows("Upper limit"));
        Snapshot("spl-settings");

        Session.AddTile(module: ModuleModel.CreateSpectrograph());
        Assert.True(Shows("No RTA module found in this tab. Add one to link."));
        Session.AddTile(module: ModuleModel.CreateRta());
        Choose("Input", "Front of House");
        Assert.True(Shows("dBFS ignores the input's SPL calibration. Choose dB SPL to match the SPL Meter."));
        Click(ScrolledTo(WithText("dB SPL")));
        Assert.Equal((10, 100, 100), (Now().Num("dBRangeLow"), Now().Num("dBRangeHigh"), Now().Num("rangeCalibrationDb")));
        Snapshot("rta-settings");

        // The spectrograph takes both from the RTA.
        Session.SelectTile(Session.Tab!.Tiles.First(t => t.Modules[0].Type == "spectrograph").Id);
        Click(ScrolledTo(Find<ToggleButton>("Link to RTA in this tab")));
        Assert.True(Shows("Following the RTA's source (Front of House) and level range."));
        Choose("Preset", "Amber");
        Assert.Equal("amber", Now().Obj("colorMap")!.Str("preset"));
        Snapshot("spectrograph-settings");
    }

    [AvaloniaFact]
    public async Task An_input_is_added_calibrated_and_logged_in_Settings()
    {
        window.New(1920, 1080);
        window.OpenSettings("Audio Inputs");
        Click(Find<Button>("Add Input"));
        var input = Assert.Single(Saved.AudioInputs);
        await Until(() => Shows("Default device · ch 1") && audio.Open.Count == 1);
        await Play(1000, 0.1, 0.5);
        await Until(() => Shows("-20.0 dBFS peak"));
        Choose("Device", "USB Interface");
        Choose("Channel", "4");
        await Until(() => audio.Open.Count == 1 && audio.Open.First() is ("usb", 3));
        await Until(() => Shows("USB Interface · ch 4"));
        await Play(1000, 0.1, 0.5);
        Snapshot("audio-inputs");

        Click(ScrolledTo(WithText("Calibrate…")));
        Click(ScrolledTo(WithText("Capture & Apply")));
        for (int i = 0; i < 12; i++) await Play(1000, 0.1, 0.5);
        await Until(() => Saved.AudioInputs[0].Calibration > 0);
        Assert.Equal(94 + 23.01, Saved.AudioInputs[0].Calibration, 0.05);
        Snapshot("audio-calibration");
        Click(ScrolledTo(WithText("Cancel")));
        Assert.Equal(0, Saved.AudioInputs[0].Calibration);

        Click(ScrolledTo(Find<Button>("Start Logging")));
        await Play(1000, 0.1, 2.5);
        Assert.True(Shows("Recording 1 input…"));
        Assert.Null(((Relay.Core.Automation.IAutomationHost)window).Run("stopSplLogging"));
        Assert.Contains(",z,slow,", File.ReadAllText(Assert.Single(Directory.GetFiles(Path.Combine(folder, "SPL Logs")))));

        Click(Find<Button>("Delete Input 1"));
        await Until(() => Shows("Delete “Input 1”?"));
    }
}
