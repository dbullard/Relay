using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.VisualTree;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Music;

namespace Relay.Desktop;

/// <summary>Settings for commands that both an automation node and a Button tile can send. A node is on the black board, and a Button tile's settings are in the inspector.</summary>
internal sealed class GearForms(Look ui)
{
    private const SessionChange Rebuild = SessionChange.Structure;

    /// <summary>Changes the command's settings. The first is what's changing, so typing makes one Undo step.</summary>
    public delegate void Edit(string key, Action<JsonObject> change, SessionChange kind);

    public Grid Row(string label, Control control)
    {
        Grid.SetColumn(control, 1);
        return new Grid { ColumnDefinitions = new ColumnDefinitions("104,*"), Children = { ui.Text(label, 12, 400, ui.Secondary), control } };
    }

    public static ComboBox Pick(string name, IReadOnlyList<(string Value, string Name)> choices, string selected, Action<string> pick)
    {
        var box = Ui.Choice(name, choices.Any(c => c.Value == selected) ? choices : [.. choices, (selected, selected)], selected, pick);
        box.HorizontalAlignment = HorizontalAlignment.Stretch;
        return box;
    }

    private TextBlock Note(string text, IBrush? color = null) => ui.Wrapped(text, 11, color);

    private StackPanel Rows(params Control?[] rows)
    {
        var column = ui.Column(9);
        foreach (var row in rows) if (row is not null) column.Children.Add(row);
        return column;
    }

    // KLANG

    /// <summary>Connected while it's on screen, so mixes and inputs can be picked by name.</summary>
    public Control Klang(JsonObject settings, ModuleContext context, Edit edit) => new KlangForm(this, settings, context, edit);

    private sealed class KlangForm : ContentControl
    {
        private readonly GearForms forms;
        private readonly JsonObject settings;
        private readonly ModuleContext context;
        private readonly Edit edit;
        private Shared<Endpoint, KlangProcessor>.Lease? lease;
        private string known;

        public KlangForm(GearForms forms, JsonObject settings, ModuleContext context, Edit edit)
        {
            (this.forms, this.settings, this.context, this.edit) = (forms, settings, context, edit);
            known = Known();
            HorizontalContentAlignment = HorizontalAlignment.Stretch;
            Content = forms.KlangFields(settings, context, edit);
        }

        protected override void OnAttachedToVisualTree(Avalonia.VisualTreeAttachmentEventArgs e)
        {
            base.OnAttachedToVisualTree(e);
            if (context.Gear.Connections.Device(settings.Str("deviceId")) is { Kind: DeviceProfile.Klang } device) lease = context.Gear.HoldKlang(device);
            context.Tick += Match;
        }

        protected override void OnDetachedFromVisualTree(Avalonia.VisualTreeAttachmentEventArgs e)
        {
            context.Tick -= Match;
            lease?.Dispose();
            lease = null;
            base.OnDetachedFromVisualTree(e);
        }

        /// <summary>The names to pick from, and what's allowed.</summary>
        private string Known() => string.Join('\n', (lease?.Value.Mixes.Select(m => $"{m}") ?? []).Concat(lease?.Value.Mix(settings.Int("mix") ?? 1)?.Channels.Values.Select(c => $"{c.Input} {c.Name} {c.IsVisible}") ?? [])
            .Append($"{lease?.Value.MixCount} {context.Gear.Connections.Settings("klangControl")?.Obj(settings.Str("deviceId") ?? "")?.ToJsonString()}"));

        private void Match()
        {
            // Not while something in it is being used.
            if (IsKeyboardFocusWithin && this.GetVisualDescendants().OfType<TextBox>().Any(b => b.IsFocused) || this.GetVisualDescendants().OfType<ComboBox>().Any(b => b.IsDropDownOpen)) return;
            string now = Known();
            if (now == known) return;
            known = now;
            Content = forms.KlangFields(settings, context, edit);
        }
    }

    private StackPanel KlangFields(JsonObject settings, ModuleContext context, Edit edit)
    {
        var action = KlangAction.From(settings);
        var devices = context.Gear.Connections.Devices.Where(d => d.Kind == DeviceProfile.Klang).ToList();
        if (devices.Count == 0 && action.DeviceId is null) return Rows(Note("Add a KLANG processor in Settings › External Devices.", ui.Orange));
        var device = devices.FirstOrDefault(d => Json.SameId(d.Id, action.DeviceId));
        (string, string)[] processors = [("", "Choose…"), .. devices.Select(d => (d.Id, d.Name))];
        if (action.DeviceId is { } saved && device is null) processors = [.. processors, (saved, "Not on this computer")];
        var running = device is null ? null : context.Gear.Klang.Peek(device.Endpoint with { Port = 9110 });
        void Set(string key, JsonNode value, SessionChange kind = SessionChange.Content) => edit(key, s => s[key] = value, kind);
        static string Label(int n, string? name, string kind) => name is { Length: > 0 } ? $"{n} · {name}" : $"{kind} {n}";

        var mixes = Enumerable.Range(1, Math.Clamp(Math.Max(running?.MixCount ?? 0, action.Mix), 1, 128)).Select(n => (n, Label(n, running?.Mixes.GetValueOrDefault(n) ?? (n == action.Mix ? action.MixName : ""), "Mix"))).ToList();
        // Not connected, there's no telling how many it has.
        if (running is not { MixCount: > 0 }) for (int n = mixes.Count + 1; n <= 16; n++) mixes.Add((n, $"Mix {n}"));
        var channels = running?.Mix(action.Mix)?.Channels;
        var inputs = channels?.Values.Where(c => c.IsVisible).Select(c => (c.Input, Label(c.Input, c.Name, "Input"))).ToList() ?? [];
        if (inputs.All(i => i.Input != action.Input)) inputs = [.. inputs.Append((action.Input, Label(action.Input, action.ChannelName, "Input") + (inputs.Count > 0 ? " (not found)" : ""))).OrderBy(i => i.Item1)];

        Control Choose(string name, List<(int, string)> choices, int selected, Action<JsonObject, int> pick)
        {
            var box = ui.Choice(name, choices, selected, n => edit(name, s => pick(s, n), Rebuild));
            box.HorizontalAlignment = HorizontalAlignment.Stretch;
            return box;
        }
        StackPanel Level(double most) => ui.Row(6, NodeForm.PlainNumber(ui, "Level", Math.Min(action.LevelDb, most), KlangWrite.Lowest, most, false, v => Set("levelDB", v)), ui.Text("dB", 11, 400, ui.Secondary));
        StackPanel Nudge()
        {
            var (lowers, amount) = (action.NudgeDb < 0, Math.Abs(action.NudgeDb));
            void Save() => Set("nudgeDB", lowers ? -amount : amount);
            return ui.Row(6, ui.Choice("Direction", [(false, "Raise"), (true, "Lower")], lowers, down => { lowers = down; Save(); }),
                NodeForm.PlainNumber(ui, "Amount", amount, 0, KlangWrite.MostNudge, false, v => { amount = v; Save(); }), ui.Text("dB", 11, 400, ui.Secondary));
        }
        string? problem = device is null ? null : context.Gear.KlangControl(device).Problem(device, action);
        return Rows(
            Row("Processor", Pick("Processor", processors, device?.Id ?? action.DeviceId ?? "", v => edit("device", s =>
            {
                if (v.Length == 0) s.Remove("deviceId");
                else s["deviceId"] = v;
            }, Rebuild))),
            Row("Command", Pick("Command", KlangAction.Kinds, action.Kind, v => Set("kind", v, Rebuild))),
            action.NeedsMix ? Row("Mix", Choose("Mix", mixes, action.Mix, (s, n) => (s["mix"], s["mixName"]) = (n, running?.Mixes.GetValueOrDefault(n) ?? ""))) : null,
            action.NeedsInput ? Row("Input", Choose("Input", inputs, action.Input, (s, n) => (s["input"], s["channelName"]) = (n, channels?.GetValueOrDefault(n)?.Name ?? ""))) : null,
            action.Kind switch
            {
                "mute" => Row("Action", Pick("Action", KlangAction.MuteModes, action.MuteMode, v => Set("muteMode", v))),
                "setLevel" => Row("Level", Level(KlangWrite.Loudest)),
                "setMixLevel" => Row("Level", Level(0)),
                "nudgeLevel" or "nudgeMix" => Row("Change", Nudge()),
                "recallSnapshot" => Row("Snapshot", ui.Row(0, NodeForm.PlainNumber(ui, "Snapshot", action.Snapshot, 1, 999, true, v => Set("snapshotNumber", (int)v)))),
                _ => null,
            },
            action.Kind switch
            {
                "cue" or "cueOff" => Note("Plays the mix on the processor’s cue output, as KLANG:app’s Engineer Cue does. Musicians’ mixes don’t change."),
                "recallSnapshot" or "nextSnapshot" or "previousSnapshot" => Note("Changes every musician’s mix. Snapshot recall hasn’t been tested on a processor yet."),
                "setMixLevel" or "nudgeMix" => Note("Moves the mix’s output level, as KLANG:app’s mix master does. Relay keeps it at 0 dB or below."),
                _ => null,
            },
            problem is not null ? Note(problem, ui.Orange) : action.NeedsInput && channels is not { Count: > 0 } ? Note("Relay lists the inputs once it has read this mix.") : null);
    }

    // Companion

    /// <param name="value">The field for a variable's new value, which takes Relay's variables in it.</param>
    public StackPanel Companion(JsonObject settings, ModuleContext context, Edit edit, Control value)
    {
        var action = CompanionAction.From(settings);
        var all = context.Gear.Connections.Companions;
        var (profile, problem) = CompanionProfile.Choose(all, action.ProfileId);
        void Set(string key, string text, SessionChange kind = SessionChange.Content) => edit(key, s => s[key] = text, kind);
        List<(string, string)> choices = [("", all.Count == 1 ? "The only one" : "Choose…"), .. all.Select(p => (p.Id, p.IsEnabled ? p.ShownName : $"{p.ShownName} (off)"))];
        string chosen = all.FirstOrDefault(p => Json.SameId(p.Id, action.ProfileId))?.Id ?? action.ProfileId ?? "";
        if (chosen.Length > 0 && all.All(p => p.Id != chosen)) choices.Add((chosen, "Not on this computer"));
        var wrong = Note("", ui.Orange);
        void Check(CompanionAction now) => (wrong.Text, wrong.IsVisible) = (problem ?? now.Problem, (problem ?? now.Problem) is not null);
        Check(action);
        // With one connection there's nothing to choose, unless the saved choice is gone.
        return Rows(
            all.Count > 1 || action.ProfileId is not null && profile is null ? Row("Companion", Pick("Companion", choices, chosen, v => edit("profile", s =>
            {
                if (v.Length == 0) s.Remove("profileId");
                else s["profileId"] = v;
            }, Rebuild))) : null,
            Row("Action", Pick("Action", CompanionAction.Kinds, action.Kind, v => Set("kind", v, Rebuild))),
            action.Kind == "setVariable" ? Row("Variable", ui.Field("Custom variable name", action.Variable, v => { Set("variableName", v); Check(action with { Variable = v.Trim() }); }, "Custom variable name"))
                : Row("Button", ui.Field("Page/row/column", action.Button, v => { Set("button", v); Check(action with { Button = v.Trim() }); }, "Page/row/column")),
            action.Kind == "setVariable" ? Row("Value", value) : null,
            wrong,
            Note(action.Kind switch
            {
                "holdDown" => "Add a Release action too, or the button stays held.", "setVariable" => "The custom variable must already exist in Companion.",
                _ => "Type the position as Companion shows it, for example 1/0/3.",
            }));
    }

    // Music

    public StackPanel Music(JsonObject settings, ModuleContext context, Edit edit)
    {
        var action = MusicAction.From(settings);
        void Set(string key, JsonNode value, SessionChange kind = SessionChange.Content) => edit(key, s => s[key] = value, kind);
        (string, string)[] apps = [.. Players.Select(a => (a.Raw(), a.PickerTitle()))];
        Control? playlists = action.Kind == "playItem" && action.App.SupportsPlaylists() ? new PlaylistPicker(ui, context.Online.Music(action.App), action.Item, v => Set("item", v, Rebuild)) : null;
        Control Amount(string name, string key, double value, double max, string unit, bool whole) => Row(name, ui.Row(6,
            NodeForm.PlainNumber(ui, name, value, 0, max, whole, v => Set(key, whole ? JsonValue.Create((int)v) : JsonValue.Create(v))), ui.Text(unit, 11, 400, ui.Secondary)));
        return Rows(
            Row("Player", Pick("Player", apps, action.App.Raw(), v => Set("app", v, Rebuild))),
            Row("Command", Pick("Command", MusicAction.Kinds, action.Kind, v => Set("kind", v, Rebuild))),
            playlists is null ? null : Row("Playlist", playlists),
            action.Kind == "playItem" ? Row("Link", ui.Field("Link", action.Item, v => Set("item", v.Trim()), "Spotify link")) : null,
            action.NeedsVolume ? Amount("Volume", "volume", action.Volume, 100, "%", true) : null,
            action.NeedsSeconds ? Amount("Over", "seconds", action.Seconds, MusicAction.MaxSeconds, "sec", false) : null,
            action.Kind == "fadeOut" ? ui.Split(ui.Text("Put the volume back after pausing", 12), ui.Switch("Put the volume back after pausing", action.Restores, on => Set("restoreVolume", on))) : null,
            action.Kind == "playItem" ? Note(action.App == MusicApp.AppleMusic ? "Apple Music playlists can only be started by Relay on a Mac."
                : "In Spotify, choose Share, then Copy link, on a playlist, album or track.") : null,
            Note(action.App.Footnote()));
    }

    public static readonly MusicApp[] Players = [MusicApp.Spotify, MusicApp.AppleMusic, MusicApp.SpotifyAccount];

    /// <summary>Loads the playlists when it's shown.</summary>
    private sealed class PlaylistPicker : ListPicker
    {
        public PlaylistPicker(Look ui, MusicHub hub, string chosen, Action<string> pick) : base(ui, "Playlist", async () =>
        {
            await hub.LoadPlaylists(true);
            if (hub.PlaylistProblem is { } problem) throw new GearException(problem);
            return [.. hub.Playlists.Select(p => (p.Uri, p.Name))];
        }, SpotifyUri.Normalize(chosen) ?? chosen, null, pick) { }
    }
}

/// <summary>A choice from a list that has to be asked for over the network. The saved choice stays while there's no answer.</summary>
internal class ListPicker : StackPanel
{
    private readonly string name, chosen;
    private readonly string? savedName;
    private readonly Action<string> pick;
    private readonly Func<Task<IReadOnlyList<(string Id, string Name)>>> load;
    private readonly Decorator box = new();
    private readonly TextBlock note;
    private int asked;

    /// <param name="savedName">What to call the saved choice when the list doesn't have it.</param>
    /// <param name="empty">What to say when the list has nothing in it.</param>
    /// <param name="refused">What to say when it can't be read. Null says why.</param>
    public ListPicker(Look ui, string name, Func<Task<IReadOnlyList<(string Id, string Name)>>> load, string chosen, string? savedName, Action<string> pick, string? empty = null, string? refused = null)
    {
        (this.name, this.load, this.chosen, this.savedName, this.pick, Empty, Refused, Spacing) = (name, load, chosen, savedName, pick, empty, refused, 5);
        note = ui.Wrapped("", 11);
        note.IsVisible = false;
        Show([]);
        var refresh = ui.Glyph(Icons.Refresh, $"Reload {name.ToLowerInvariant()} list", () => _ = Load());
        DockPanel.SetDock(refresh, Dock.Right);
        Children.Add(new DockPanel { HorizontalSpacing = 4, Children = { refresh, box } });
        Children.Add(note);
        AttachedToVisualTree += (_, _) => { if (asked == 0) _ = Load(); };
    }

    private string? Empty { get; }
    private string? Refused { get; }

    private void Show(IReadOnlyList<(string Id, string Name)> items)
    {
        List<(string, string)> choices = [("", "Choose…"), .. items];
        string? match = items.FirstOrDefault(i => string.Equals(i.Id, chosen, StringComparison.OrdinalIgnoreCase)).Id;
        if (match is null && chosen.Length > 0) choices.Insert(1, (chosen, savedName is { Length: > 0 } saved ? $"{saved} (saved)" : "Saved item"));
        box.Child = GearForms.Pick(name, choices, match ?? chosen, v => { if (v.Length > 0) pick(v); });
    }

    private async Task Load()
    {
        int mine = ++asked;
        await Task.Yield();
        string? said;
        try
        {
            var items = await load();
            if (mine != asked) return;
            Show(items);
            said = items.Count == 0 ? Empty : null;
        }
        catch (GearException e) { said = Refused ?? e.Message; }
        if (mine == asked) (note.Text, note.IsVisible) = (said ?? "", said is not null);
    }
}
