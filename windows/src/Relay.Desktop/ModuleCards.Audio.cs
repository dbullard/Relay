using System.Text.Json.Nodes;
using Avalonia.Controls;
using Relay.Core;
using Relay.Core.Audio;

namespace Relay.Desktop;

/// <summary>The sidebar's settings for the modules that listen to an audio input.</summary>
internal sealed partial class ModuleCards
{
    private const string AudioPage = "Audio Inputs";

    private Control[] AudioSource(string? chosen, Action<string> pick) =>
        Source("Input", [.. Gear.Connections.AudioInputs.Select(i => (i.Id, i.Name))], chosen, "No audio inputs are set up yet.", AudioPage, pick);

    private Control Limit(Editor edit, string label, string key, double value, Func<double, double> allowed) =>
        Ui.Setting(label, Ui.Number(label, value, -120, 200, v => edit.Set(key, allowed(v)), 64));

    public Control[] SplMeter(ModuleModel module)
    {
        var s = SplMeterSettings.From(module);
        var edit = Inside(module, "SPL Meter");
        Grid Color(string label, string key, RelayColor value) => Ui.Setting(label, Ui.ColorWell(label, value, false, c => edit.Set(key, c.ToJson(), SessionChange.Content)));
        var quick = Ui.Row(6);
        foreach (int minutes in (int[])[1, 5, 10])
        {
            var button = Ui.Plain($"{minutes}m", () => edit.Set("averagingWindowSeconds", minutes * 60.0), s.AverageSeconds == minutes * 60 ? Ui.Accent : null);
            quick.Children.Add(button);
        }
        bool ca = s.IsDifference;
        return
        [
            Ui.Card("General", edit.Toggle("Enabled", "isEnabled", s.IsEnabled), edit.Toggle("Show title", "showsTitle", s.ShowsTitle)),
            Ui.Card("Input", AudioSource(s.InputId, id => edit.Set("inputID", id))),
            Ui.Card("Weighting",
                Ui.Setting("Weighting", Ui.Segments([("a", "A", ""), ("c", "C", ""), ("z", "Z", ""), ("ca", "C-A", "How much louder the lows are than the rest")], s.Weighting, v => edit.Set("weighting", v))),
                Ui.Setting("Time weighting", Ui.Segments([("fast", "Fast", ""), ("slow", "Slow", "")], s.Slow ? "slow" : "fast", v => edit.Set("timeWeighting", v)))),
            Ui.Card("Averaging", edit.Toggle("Average SPL", "averagingEnabled", s.Averages),
                s.Averages ? Ui.Setting("Average window (sec)", Ui.Number("Average window (sec)", s.AverageSeconds, 1, 86400, v => edit.Set("averagingWindowSeconds", v), 64)) : null, s.Averages ? quick : null),
            Ui.Card("Display", edit.Toggle("Show SPL value", "showMainValue", s.ShowsValue), edit.Toggle("Show graph", "showGraph", s.ShowsGraph),
                s.ShowsGraph ? edit.Toggle("Graph units", "showGraphUnits", s.ShowsUnits) : null,
                s.ShowsGraph ? edit.Slider("Graph height", "graphHeight", s.GraphHeight, 120, 300, 120, "pt") : null,
                s.ShowsGraph ? edit.Slider("Visible history", "historyWindowSeconds", s.GraphSeconds, 5, 30, 30, "s") : null, edit.Toggle("Show bar meter", "showBarMeter", s.ShowsBar)),
            Ui.Card("Limits",
                ca ? Limit(edit, "Upper limit", "caUpperLimit", s.Upper, v => Math.Max(v, s.Lower + 0.5)) : null, ca ? Limit(edit, "Lower limit", "caLowerLimit", s.Lower, v => Math.Min(v, s.Upper - 0.5)) : null,
                edit.Toggle("Color by limits", "limitColorEnabled", s.HasLimits), s.HasLimits ? edit.Toggle("Show warning text", "showsLimitText", s.ShowsLimitText) : null,
                s.HasLimits && !ca ? Limit(edit, "Warning (dB)", "limitWarningDb", s.Warning, v => Math.Min(v, s.Alert)) : null, s.HasLimits && !ca ? Limit(edit, "Alert (dB)", "limitAlertDb", s.Alert, v => Math.Max(v, s.Warning)) : null,
                s.HasLimits ? Color(ca ? "Safe" : "Normal", "limitColorNormal", s.Normal) : null, s.HasLimits ? Color(ca ? "Limit" : "Warning", "limitColorWarning", s.WarningColor) : null,
                s.HasLimits ? Color(ca ? "Out of range" : "Alert", "limitColorAlert", s.AlertColor) : null),
            Ui.Card("Advanced", edit.Slider("Publish rate", "publishHz", s.Rate, 1, 20, 10, "Hz"), edit.Slider("History buffer", "historyMaxSeconds", s.HistorySeconds, 60, 1800, 600, "s", 60),
                Note("The history buffer is kept for exporting and peak hold.")),
        ];
    }

    /// <summary>The scale and the range. The change goes in with the range as it's shown now, so a tile whose input was calibrated since is saved the way it looks.</summary>
    private (Control Scale, Control?[] Range) Levels(string name, ModuleModel module, LevelRange range, string? input)
    {
        double calibration = input is null ? 0 : Gear.Calibration(input) ?? 0, shift = range.Shift(calibration);
        void Save(LevelRange changed, SessionChange kind, string key) => session.Edit($"Change {name} Settings", () => changed.Save(module.Settings), kind, $"{key}-{module.Id}");
        // Limits only move once, with the first change saved.
        double moved = range.Moved;
        Control Slide(string label, double value, double low, double high, double usual, Func<double, LevelRange> set) =>
            Inspector.SliderRow(label, value, low + shift, high + shift, usual + shift, range.Unit, v =>
            {
                Save(set(Math.Round(v)) with { Moved = moved }, SessionChange.Content, label);
                moved = 0;
            });
        var now = range;
        return (Ui.Setting("Scale", Ui.Segments([(false, "dBFS", ""), (true, "dB SPL", "")], range.Calibrated, _ => Save(range.Switched(calibration), All, "scale"))),
        [
            range.Note(calibration) is { } note ? Note(note) : null,
            Slide("Noise floor", range.Low, -120, -20, -90, v => now = now with { Low = Math.Min(v, now.High - 1) }), Slide("Ceiling", range.High, -40, 0, 0, v => now = now with { High = Math.Max(v, now.Low + 1) }),
        ]);
    }

    public Control[] Rta(ModuleModel module)
    {
        var s = RtaSettings.From(module, Gear.Calibration);
        var edit = Inside(module, "RTA");
        var (scale, range) = Levels("RTA", module, s.Range, s.InputId);
        var others = Gear.Connections.AudioInputs.Where(i => !Json.SameId(i.Id, s.InputId)).ToList();
        void Also(string id, bool on) => edit.Set("additionalInputIDs", new JsonArray([.. s.More.Where(m => !Json.SameId(m, id)).Concat(on ? [id] : []).Select(m => (JsonNode)m)]));
        return
        [
            Ui.Card("General", edit.Toggle("Enabled", "isEnabled", s.IsEnabled)),
            Ui.Card("Input", AudioSource(s.InputId, id => session.Edit("Change RTA Settings", () =>
            {
                module.Settings["inputID"] = id;
                if (s.More.Any(m => Json.SameId(m, id))) module.Settings["additionalInputIDs"] = new JsonArray([.. s.More.Where(m => !Json.SameId(m, id)).Select(m => (JsonNode)m)]);
            }))),
            .. s.InputId is null || others.Count == 0 ? (Control[])[] :
            [
                Ui.Card("Additional sources",
                    [.. others.Select(i => Ui.Setting(i.Name, Ui.Switch(i.Name, s.More.Any(m => Json.SameId(m, i.Id)), on => Also(i.Id, on)))), Note("Toggle visibility of active sources from the legend on the RTA in Live Mode.")]),
            ],
            Ui.Card("Resolution", edit.Choice("Resolution", "bandResolution", RtaBands.Resolutions, s.Resolution)),
            Ui.Card("Display", Ui.Setting("Style", Ui.Segments([("bars", "Bars", ""), ("filledCurve", "Filled curve", "")], s.IsCurve ? "filledCurve" : "bars", v => edit.Set("displayMode", v))),
                Ui.Setting("Smoothing", Ui.Segments([("fast", "Fast", ""), ("slow", "Slow", "")], s.Slow ? "slow" : "fast", v => edit.Set("timeSmoothing", v))),
                edit.Toggle("Peak hold", "showPeakHold", s.ShowsPeaks), s.ShowsPeaks ? edit.Slider("Peak fall rate", "peakHoldDecayDbPerSec", s.PeakFall, 2, 60, 20, "dB/s") : null,
                edit.Toggle("Frequency axis", "showFrequencyAxis", s.ShowsFrequencies), edit.Toggle("dB axis", "showDBAxis", s.ShowsLevels), Opacity(edit, s.Opacity)),
            Ui.Card("Levels", scale, Ui.Setting("Weighting", Ui.Segments([("a", "A", ""), ("c", "C", ""), ("z", "Z", "")], s.Weighting, v => edit.Set("weighting", v))), range[0]),
            Ui.Card("Level range", range[1..]),
        ];
    }

    private static Control Opacity(Editor edit, double value) => Inspector.SliderRow("Opacity", value * 100, 10, 100, 100, "%", v => edit.Set("opacity", Math.Round(v) / 100, SessionChange.Content));

    public Control[] Spectrograph(ModuleModel module)
    {
        var s = SpectrographSettings.From(module, session.Tab!, Gear.Calibration);
        var edit = Inside(module, "Spectrograph");
        var rta = SpectrographSettings.Rta(session.Tab!);
        bool follows = s.FollowsRta && rta is not null;
        string source = Gear.Connections.AudioInput(s.InputId)?.Name ?? "no input chosen";
        var (scale, range) = Levels("Spectrograph", module, s.Range, s.InputId);
        var link = Ui.Switch("Link to RTA in this tab", s.FollowsRta, on => edit.Set("linkToRTA", on));
        link.IsEnabled = rta is not null || s.FollowsRta;
        return
        [
            Ui.Card("General", edit.Toggle("Enabled", "isEnabled", s.IsEnabled)),
            Ui.Card("Input", [Ui.Setting("Link to RTA in this tab", link),
                .. rta is null ? [Note("No RTA module found in this tab. Add one to link.")] : follows ? [Note($"Following the RTA's source ({source}) and level range.")] : (Control[])[],
                .. follows ? [] : AudioSource(s.InputId, id => edit.Set("inputID", id))]),
            Ui.Card("Display", edit.Toggle("Frequency axis", "showFrequencyAxis", s.ShowsFrequencies), Opacity(edit, s.Opacity), edit.Slider("Scroll speed", "scrollRate", s.RowsPerSecond, 1, 60, 24, "rows/s")),
            .. follows ? (Control[])[] : [Ui.Card("Level range", [scale, .. range])],
            Ui.Card("Color map", Ui.Setting("Preset", Ui.Choice("Preset", s.Colors == "custom" ? [.. SpectrographSettings.ColorMaps, ("custom", "Custom")] : SpectrographSettings.ColorMaps, s.Colors, v => session.Edit("Change Spectrograph Settings", () =>
            {
                if (module.Settings.Obj("colorMap") is not { } map) module.Settings["colorMap"] = map = new JsonObject { ["customStops"] = new JsonArray() };
                map["preset"] = v;
            })))),
        ];
    }
}
