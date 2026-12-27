using System.Text.Json.Nodes;
using Avalonia.Automation;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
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

    public StackPanel Klang(JsonObject settings, ModuleContext context, Edit edit)
    {
        var action = KlangAction.From(settings);
        var devices = context.Gear.Connections.Devices.Where(d => d.Kind == DeviceProfile.Klang).ToList();
        if (devices.Count == 0 && action.DeviceId is null) return Rows(Note("Add a KLANG processor in Settings › External Devices.", ui.Orange));
        var device = devices.FirstOrDefault(d => Json.SameId(d.Id, action.DeviceId));
        (string, string)[] processors = [("", "Choose…"), .. devices.Select(d => (d.Id, d.Name))];
        if (action.DeviceId is { } saved && device is null) processors = [.. processors, (saved, "Not on this computer")];
        (string, string)[] kinds = [.. KlangAction.Kinds.Select(k => (k.Value, k.Value is "cue" or "cueOff" ? k.Name : k.Name + " (not on Windows yet)"))];

        var running = device is null ? null : context.Gear.Klang.Peek(device.Endpoint with { Port = 9110 });
        int count = Math.Clamp(Math.Max(running?.MixCount ?? 0, action.Mix), 16, 128);
        (int, string)[] mixes = [.. Enumerable.Range(1, count).Select(n =>
            (n, (running?.Mixes.GetValueOrDefault(n) is { Length: > 0 } name ? name : n == action.Mix ? action.MixName : "") is { Length: > 0 } shown ? $"{n} · {shown}" : $"{n}"))];
        var mix = ui.Choice("Mix", mixes, action.Mix, n => edit("mix", s =>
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
            action.IsOnWindows ? null : Note("This command isn’t on Windows yet. Its settings are kept as they are for Relay for Mac.", ui.Orange),
            problem is null ? null : Note(problem, ui.Orange),
            action.IsOnWindows ? Note("Plays the mix on the processor’s cue output, as KLANG:app’s Engineer Cue does. Musicians’ mixes don’t change.") : null);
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
