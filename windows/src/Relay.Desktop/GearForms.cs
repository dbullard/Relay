using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Music;

namespace Relay.Desktop;

/// <summary>Settings for commands that both an automation node and a Button tile can send.</summary>
internal static class GearForms
{
    private const SessionChange Rebuild = SessionChange.Structure;

    /// <summary>Changes the command's settings. The first is what's changing, so typing makes one Undo step.</summary>
    public delegate void Edit(string key, Action<JsonObject> change, SessionChange kind);

    public static Grid Row(string label, Control control)
    {
        Grid.SetColumn(control, 1);
        return new Grid { ColumnDefinitions = new ColumnDefinitions("104,*"), Children = { Ui.Text(label, 12, 400, Ui.Secondary), control } };
    }

    public static ComboBox Pick(string name, IReadOnlyList<(string Value, string Name)> choices, string selected, Action<string> pick)
    {
        var box = Ui.Choice(name, choices.Any(c => c.Value == selected) ? choices : [.. choices, (selected, selected)], selected, pick);
        box.HorizontalAlignment = HorizontalAlignment.Stretch;
        return box;
    }

    private static TextBlock Note(string text, IBrush? color = null) => Ui.Wrapped(text, 11, color);

    private static StackPanel Rows(params Control?[] rows)
    {
        var column = Ui.Column(9);
        foreach (var row in rows) if (row is not null) column.Children.Add(row);
        return column;
    }

    // KLANG

    public static StackPanel Klang(JsonObject settings, ModuleContext context, Edit edit)
    {
        var action = KlangAction.From(settings);
        var devices = context.Gear.Connections.Devices.Where(d => d.Kind == DeviceProfile.Klang).ToList();
        if (devices.Count == 0 && action.DeviceId is null) return Rows(Note("Add a KLANG processor in Settings › External Devices.", NodeCard.Orange));
        var device = devices.FirstOrDefault(d => Json.SameId(d.Id, action.DeviceId));
        (string, string)[] processors = [("", "Choose…"), .. devices.Select(d => (d.Id, d.Name))];
        if (action.DeviceId is { } saved && device is null) processors = [.. processors, (saved, "Not on this computer")];
        (string, string)[] kinds = [.. KlangAction.Kinds.Select(k => (k.Value, k.Value is "cue" or "cueOff" ? k.Name : k.Name + " (not on Windows yet)"))];

        var running = device is null ? null : context.Gear.Klang.Peek(device.Endpoint with { Port = 9110 });
        int count = Math.Clamp(Math.Max(running?.MixCount ?? 0, action.Mix), 16, 128);
        (int, string)[] mixes = [.. Enumerable.Range(1, count).Select(n =>
            (n, (running?.Mixes.GetValueOrDefault(n) is { Length: > 0 } name ? name : n == action.Mix ? action.MixName : "") is { Length: > 0 } shown ? $"{n} · {shown}" : $"{n}"))];
        var mix = Ui.Choice("Mix", mixes, action.Mix, n => edit("mix", s =>
        {
            s["mix"] = n;
            s["mixName"] = running?.Mixes.GetValueOrDefault(n) ?? "";
        }, Rebuild));
        mix.HorizontalAlignment = HorizontalAlignment.Stretch;
        string? problem = device is null ? null : context.Gear.KlangControl(device).Problem(device);
        return Rows(
            Row("Processor", Pick("Processor", processors, device?.Id ?? action.DeviceId ?? "", v => edit("device", s =>
            {
                if (v.Length == 0) s.Remove("deviceId");
                else s["deviceId"] = v;
            }, Rebuild))),
            Row("Command", Pick("Command", kinds, action.Kind, v => edit("kind", s => s["kind"] = v, Rebuild))),
            action.Kind == "cue" ? Row("Mix", mix) : null,
            action.IsOnWindows ? null : Note("This command isn’t on Windows yet. Its settings are kept as they are for Relay for Mac.", NodeCard.Orange),
            problem is null ? null : Note(problem, NodeCard.Orange),
            action.IsOnWindows ? Note("Plays the mix on the processor’s cue output, as KLANG:app’s Engineer Cue does. Musicians’ mixes don’t change.") : null);
    }

    // Companion

    /// <param name="value">The field for a variable's new value, which takes Relay's variables in it.</param>
    public static StackPanel Companion(JsonObject settings, ModuleContext context, Edit edit, Control value)
    {
        var action = CompanionAction.From(settings);
        var all = context.Gear.Connections.Companions;
        var (profile, problem) = CompanionProfile.Choose(all, action.ProfileId);
        void Set(string key, string text, SessionChange kind = SessionChange.Content) => edit(key, s => s[key] = text, kind);
        List<(string, string)> choices = [("", all.Count == 1 ? "The only one" : "Choose…"), .. all.Select(p => (p.Id, p.IsEnabled ? p.ShownName : $"{p.ShownName} (off)"))];
        string chosen = all.FirstOrDefault(p => Json.SameId(p.Id, action.ProfileId))?.Id ?? action.ProfileId ?? "";
        if (chosen.Length > 0 && all.All(p => p.Id != chosen)) choices.Add((chosen, "Not on this computer"));
        var wrong = Note("", NodeCard.Orange);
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
            action.Kind == "setVariable" ? Row("Variable", Ui.Field("Custom variable name", action.Variable, v => { Set("variableName", v); Check(action with { Variable = v.Trim() }); }, "Custom variable name"))
                : Row("Button", Ui.Field("Page/row/column", action.Button, v => { Set("button", v); Check(action with { Button = v.Trim() }); }, "Page/row/column")),
            action.Kind == "setVariable" ? Row("Value", value) : null,
            wrong,
            Note(action.Kind switch
            {
                "holdDown" => "Add a Release action too, or the button stays held.", "setVariable" => "The custom variable must already exist in Companion.",
                _ => "Type the position as Companion shows it, for example 1/0/3.",
            }));
    }

    // Music

    public static StackPanel Music(JsonObject settings, ModuleContext context, Edit edit)
    {
        var action = MusicAction.From(settings);
        void Set(string key, JsonNode value, SessionChange kind = SessionChange.Content) => edit(key, s => s[key] = value, kind);
        (string, string)[] apps = [.. Players.Select(a => (a.Raw(), a.PickerTitle()))];
        Control? playlists = action.Kind == "playItem" && action.App.SupportsPlaylists() ? new PlaylistPicker(context.Online.Music(action.App), action.Item, v => Set("item", v, Rebuild)) : null;
        Control Amount(string name, string key, double value, double max, string unit, bool whole) => Row(name, Ui.Row(6,
            NodeForm.PlainNumber(name, value, 0, max, whole, v => Set(key, whole ? JsonValue.Create((int)v) : JsonValue.Create(v))), Ui.Text(unit, 11, 400, Ui.Secondary)));
        return Rows(
            Row("Player", Pick("Player", apps, action.App.Raw(), v => Set("app", v, Rebuild))),
            Row("Command", Pick("Command", MusicAction.Kinds, action.Kind, v => Set("kind", v, Rebuild))),
            playlists is null ? null : Row("Playlist", playlists),
            action.Kind == "playItem" ? Row("Link", Ui.Field("Link", action.Item, v => Set("item", v.Trim()), "Spotify link")) : null,
            action.NeedsVolume ? Amount("Volume", "volume", action.Volume, 100, "%", true) : null,
            action.NeedsSeconds ? Amount("Over", "seconds", action.Seconds, MusicAction.MaxSeconds, "sec", false) : null,
            action.Kind == "fadeOut" ? Ui.Split(Ui.Text("Put the volume back after pausing", 12), Ui.Switch("Put the volume back after pausing", action.Restores, on => Set("restoreVolume", on))) : null,
            action.Kind == "playItem" ? Note(action.App == MusicApp.AppleMusic ? "Apple Music playlists can only be started by Relay on a Mac."
                : "In Spotify, choose Share, then Copy link, on a playlist, album or track.") : null,
            Note(action.App.Footnote()));
    }

    public static readonly MusicApp[] Players = [MusicApp.Spotify, MusicApp.AppleMusic, MusicApp.SpotifyAccount];

    /// <summary>Loads the playlists when it's shown.</summary>
    private sealed class PlaylistPicker : ListPicker
    {
        public PlaylistPicker(MusicHub hub, string chosen, Action<string> pick) : base("Playlist", async () =>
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
    private readonly TextBlock note = Ui.Wrapped("", 11);
    private int asked;

    /// <param name="savedName">What to call the saved choice when the list doesn't have it.</param>
    /// <param name="empty">What to say when the list has nothing in it.</param>
    /// <param name="refused">What to say when it can't be read. Null says why.</param>
    public ListPicker(string name, Func<Task<IReadOnlyList<(string Id, string Name)>>> load, string chosen, string? savedName, Action<string> pick, string? empty = null, string? refused = null)
    {
        (this.name, this.load, this.chosen, this.savedName, this.pick, Empty, Refused, Spacing) = (name, load, chosen, savedName, pick, empty, refused, 5);
        note.IsVisible = false;
        Show([]);
        var refresh = Ui.Glyph(Icons.Refresh, $"Reload {name.ToLowerInvariant()} list", () => _ = Load());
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
