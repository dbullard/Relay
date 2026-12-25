using System.Text.Json.Nodes;
using Avalonia.Controls;
using Avalonia.Layout;
using Relay.Core;
using Relay.Core.Gear;

namespace Relay.Desktop;

/// <summary>The sidebar's settings for the modules added after the first few. Gear on the network is here, the rest beside it.</summary>
internal sealed partial class ModuleCards(DashboardSession session, ModuleContext context, Action refresh)
{
    private const SessionChange All = SessionChange.Structure;
    private Gear Gear => context.Gear;

    /// <summary>Edits one group of settings, such as "resolumeConfig".</summary>
    private sealed class Editor(DashboardSession session, ModuleModel module, string name, Func<JsonObject> target)
    {
        public void Set(string key, JsonNode? value, SessionChange kind = All) => session.Edit($"Change {name} Settings", () =>
        {
            if (value is null) target().Remove(key);
            else target()[key] = value;
        }, kind, $"{key}-{module.Id}");

        public Grid Toggle(string label, string key, bool on, bool enabled = true)
        {
            var toggle = Ui.Switch(label, on, v => Set(key, v));
            toggle.IsEnabled = enabled;
            return Ui.Setting(label, toggle);
        }

        public Grid Choice(string label, string key, IReadOnlyList<(string, string)> choices, string value) =>
            Ui.Setting(label, Ui.Choice(label, choices, value, v => Set(key, v)));

        public Grid Slider(string label, string key, double value, double min, double max, double usual, string unit, double step = 1) =>
            Inspector.SliderRow(label, value, min, max, usual, unit, v => Set(key, Math.Round(v / step) * step, SessionChange.Content));
    }

    private Editor Beside(ModuleModel module, string name, string config) => new(session, module, name, () => module.Config(config));

    /// <summary>For modules whose settings are inside the kind.</summary>
    private Editor Inside(ModuleModel module, string name) => new(session, module, name, () => module.Settings);

    private static TextBlock Note(string text) => Ui.Wrapped(text, 11);

    /// <summary>Which saved connection the module reads, and the way to Settings.</summary>
    private Control[] Source(string label, IReadOnlyList<(string Id, string Name)> options, string? chosen, string empty, string page, Action<string> pick)
    {
        var open = Ui.Button(Ui.Text($"{page} settings…", 12, 600, Ui.Accent), () => context.OpenSettings(page));
        (open.Padding, open.HorizontalAlignment) = (new(2), HorizontalAlignment.Left);
        // Nothing picked, or picked on another computer.
        if (options.Count > 0 && options.All(o => !Json.SameId(o.Id, chosen))) options = [("", "Choose…"), .. options];
        return options.Count == 0 ? [Note(empty), open]
            : [Ui.Setting(label, Ui.Choice(label, options, options.FirstOrDefault(o => Json.SameId(o.Id, chosen)).Id ?? "", id => { if (id.Length > 0) pick(id); })), open];
    }

    // ProPresenter

    public Control[] ProPresenter(ModuleModel module)
    {
        var s = ProPresenterSettings.From(module);
        var edit = Beside(module, "ProPresenter", "proPresenterConfig");
        var profiles = Gear.Connections.ProPresenter;
        var cards = new List<Control>
        {
            Ui.Card("Connection", [.. Source("Profile", [.. profiles.OrderBy(p => p.Name, StringComparer.CurrentCultureIgnoreCase).Select(p => (p.Id, p.Name))],
                    Gear.Connections.ProPresenterFor(s.ProfileId)?.Id, "Add a ProPresenter connection profile.", "ProPresenter", id => edit.Set("connectionProfileID", id)),
                profiles.Count > 0 ? edit.Toggle("Show IP and port", "showHostAndPort", s.ShowsAddress) : null]),
        };

        var display = new List<Control?> { edit.Choice("Type", "dataMode", ProPresenterSettings.Modes, s.Mode) };
        if (s.Mode == "timersCurrent")
        {
            var timers = Gear.ProPresenter.Running.SelectMany(m => m.State.Timers).Concat(Gear.Paused.Values.SelectMany(p => p.Timers)).DistinctBy(t => t.Id).ToList();
            var choices = new List<(string, string)> { ("", "All timers") };
            choices.AddRange(timers.Select(t => (t.Id, t.Name ?? "Timer")));
            if (s.Timer is { } saved && timers.All(t => t.Id != saved)) choices.Add((saved, "Chosen timer"));
            display.Add(Ui.Setting("Timer", Ui.Choice("Timer", choices, s.Timer ?? "", v => edit.Set("selectedTimerUUID", v.Length > 0 ? v : null))));
            if (timers.Count == 0) display.Add(Note("No timers detected yet. Go to Live Mode once with this tile connected, and they'll be listed here."));
        }
        if (s.IsSlides)
            display.Add(Ui.Setting("Content", Ui.Segments([("text", "Text", ""), ("notes", "Notes", ""), ("thumbnail", "Thumbnail", "")], s.Content, v => edit.Set("slideContentMode", v))));
        if (s.IsSlides)
        {
            display.Add(edit.Toggle("Show presentation name", "showPresentationName", s.ShowsPresentation));
            display.Add(edit.Toggle("Show slide numbers", "showSlideNumbers", s.ShowsNumbers));
            display.Add(edit.Toggle("Show group name", "showGroupName", s.ShowsGroup));
            display.Add(edit.Toggle("Show group color", "showGroupColor", s.ShowsGroupColor));
            if (s.Content != "thumbnail") display.Add(edit.Slider("Preview lines", "maxPreviewLines", s.Lines, 1, 6, 2, ""));
        }
        cards.Add(Ui.Card("Display", [.. display]));
        if (s.Mode != "stageMessage") return [.. cards];

        string flash = s.Audience ? "audienceMessageFlash" : "stageMessageFlash";
        cards.Add(Ui.Card("Message",
            Ui.Setting("Target", Ui.Segments([("stage", "Stage", ""), ("audience", "Audience", "")], s.Audience ? "audience" : "stage", v => edit.Set("messageTarget", v))),
            edit.Toggle("Flash text", flash + "Enabled", s.Flashes),
            !s.Flashes ? null : Ui.Setting("Flash color", Ui.ColorWell("Flash color", s.FlashColor, false, c => edit.Set(flash + "Color", c.ToJson(), SessionChange.Content))),
            !s.Flashes || s.FlashesOn ? null : edit.Slider("Flash repeats", flash + "RepeatCount", s.FlashCount, 1, 20, 5, ""),
            !s.Flashes ? null : edit.Toggle("Repeat indefinitely", flash + "Indefinite", s.FlashesOn)));
        return [.. cards];
    }

    // Resolume

    private readonly Dictionary<Endpoint, (IReadOnlyList<ResolumeLayer> Layers, string? Error)> layers = [];

    private async void LoadLayers(Endpoint endpoint)
    {
        layers.TryGetValue(endpoint, out var before);
        layers[endpoint] = (before.Layers ?? [], null);
        try { layers[endpoint] = ((await ResolumeMonitor.Read(endpoint, Gear.Network, default)).Layers, null); }
        catch (GearException) { layers[endpoint] = (before.Layers ?? [], $"Couldn't read layers from {endpoint}. Showing the last list."); }
        refresh();
    }

    public Control[] Resolume(ModuleModel module)
    {
        var s = ResolumeSettings.From(module);
        var edit = Beside(module, "Resolume", "resolumeConfig");
        var profile = Gear.Connections.ResolumeFor(s.ProfileId);
        var endpoint = profile?.Endpoint ?? s.Endpoint;
        var source = new List<Control?>(Source("Profile", [.. Gear.Connections.Resolume.Select(p => (p.Id, p.Name.Length > 0 ? p.Name : p.Endpoint.ToString()))], profile?.Id,
            $"No Resolume profiles yet, so this reads {endpoint}.", "Resolume", id => edit.Set("profileID", id)));
        source.Insert(1, Ui.Text(endpoint.ToString(), 11, 400, Ui.Secondary));
        if (!s.AllLayers)
        {
            if (!layers.ContainsKey(endpoint)) LoadLayers(endpoint);
            var (known, error) = layers[endpoint];
            var choices = new List<(int, string)> { (0, "All playing layers") };
            choices.AddRange(known.Select(l => (l.Index, $"{l.Index} · {l.Name}")));
            if (s.Layer is { } saved && known.All(l => l.Index != saved)) choices.Add((saved, known.Count == 0 ? s.LayerName ?? $"Layer {saved}" : $"Layer {saved} (not found)"));
            source.Add(Ui.Setting("Layer", Ui.Row(4, Ui.Choice("Layer", choices, s.Layer ?? 0, index => edit.Set("layerSelection", index == 0
                    ? new JsonObject { ["all"] = new JsonObject() }
                    : new JsonObject { ["layer"] = LayerJson(index, known.FirstOrDefault(l => l.Index == index)?.Name) })),
                Ui.Glyph(Icons.Refresh, "Reload layers", () => LoadLayers(endpoint)))));
            if (error is not null) source.Add(Note(error));
        }

        var view = new List<Control?>
        {
            Ui.Setting("View", Ui.Segments([("nowPlaying", "Now playing", ""), ("allLayers", "All layers", "")], s.AllLayers ? "allLayers" : "nowPlaying", v => edit.Set("view", v))),
        };
        if (s.AllLayers)
        {
            view.Add(edit.Toggle("Show empty layers", "showsEmptyLayers", s.ShowsEmpty));
            view.Add(Ui.Setting("Warn before end", Ui.Choice("Warn before end", [.. new[] { 0, 10, 30, 60, s.Warning }.Distinct().Order()
                .Select(n => (n, n <= 0 ? "Off" : n == 60 ? "1 minute" : $"{n} seconds"))], s.Warning, n => edit.Set("endWarningSeconds", n))));
        }
        view.Add(Note(s.AllLayers ? "Shows every layer, including ones that are empty, faded or bypassed." : "Shows only the layers with something playing, or one layer you pick."));

        return
        [
            Ui.Card("Source", [.. source]), Ui.Card("Layers", [.. view]),
            Ui.Card("Display", edit.Toggle("Show title", "showTitle", s.ShowsTitle), edit.Toggle("Show thumbnails", "showThumbnails", s.ShowsThumbnails),
                s.ShowsThumbnails ? edit.Slider("Thumbnail size", "thumbnailSize", s.ThumbnailSize, 24, 96, 44, "pt", 2) : null),
            Ui.Card("Refresh", edit.Slider("Every", "pollIntervalSeconds", s.Interval, 1, 10, 1.5, "s", 0.5),
                Note("How often clip names and lengths are re-read. Time counters update live in between.")),
        ];

        static JsonObject LayerJson(int index, string? name)
        {
            var layer = new JsonObject { ["index"] = index };
            if (name is not null) layer["name"] = name;
            return layer;
        }
    }
}
