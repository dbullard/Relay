using System.Globalization;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Relay.Core;
using Relay.Core.Gear;
using Relay.Core.Music;
using Relay.Core.Online;

namespace Relay.Desktop;

/// <summary>Settings for the modules that play music and show streams.</summary>
internal sealed partial class ModuleCards
{
    private Button SettingsLink(string page) => Link($"{page} settings…", () => context.OpenSettings(page));

    // Music Player

    public Control[] MusicPlayer(ModuleModel module)
    {
        var s = MusicTileSettings.From(module);
        var edit = Inside(module, "Music Player");
        var apps = new[] { MusicApp.Spotify, MusicApp.AppleMusic, MusicApp.SpotifyAccount };
        return
        [
            Ui.Card("Player", edit.Choice("Player", "app", [.. apps.Select(a => (a.Raw(), a.PickerTitle()))], s.App.Raw()),
                new MusicStatus(context.Online.Music(s.App), context), Note(s.App.Footnote()), SettingsLink("Music")),
            Ui.Card("Show", edit.Toggle("Album art", "showsArtwork", s.ShowsArtwork), edit.Toggle("Volume slider", "showsVolume", s.ShowsVolume),
                edit.Toggle("Fade Out button", "showsFadeOutButton", s.ShowsFadeOut),
                s.App.SupportsPlaylists() ? edit.Toggle("Playlists menu", "showsPlaylists", s.ShowsPlaylists) : null,
                s.ShowsFadeOut ? edit.Slider("Fade length", "fadeOutSeconds", s.FadeSeconds, 1, MusicAction.MaxSeconds, 5, "s") : null,
                s.ShowsFadeOut ? Note("Fades to silence, pauses, then puts the volume back so the next Play isn’t silent.") : null),
            Ui.Card("Controls", edit.Toggle("Allow while editing", "worksWhileEditing", s.WorksWhileEditing)),
        ];
    }

    /// <summary>Whether Relay can control the player, with the button that helps. It follows the player while it shows.</summary>
    internal sealed class MusicStatus(MusicHub hub, ModuleContext context) : GearView(context)
    {
        protected override IDisposable? Hold() => hub.Watch();
        protected override object Shown() => (hub.Snapshot.State, hub.Snapshot.DeviceName);

        protected override Control Draw()
        {
            var setup = MusicSetup.Of(hub);
            var color = setup.IsReady ? Ui.Green : Ui.Secondary;
            var words = Ui.Row(5, Ui.Icon(setup.Icon, 13, color), Ui.Text(setup.Text, 12.5, 400, color));
            var rows = Ui.Column(6, Ui.Setting("Status", words));
            if (setup.Button is not null)
            {
                var button = Ui.Plain(setup.Button, setup.Act!);
                button.HorizontalAlignment = HorizontalAlignment.Right;
                rows.Children.Add(button);
            }
            return rows;
        }
    }

    // YouTube

    private IReadOnlyList<YouTubeBroadcast> broadcasts = [];
    private (bool Asked, bool Loading, string? Channel, string? Error) youTube;

    private async void LoadBroadcasts(ModuleModel module)
    {
        youTube = youTube with { Asked = true, Loading = true, Error = null };
        // The first time this is asked for while the cards are being made.
        await Task.Yield();
        try
        {
            youTube = youTube with { Channel = await context.Online.YouTubeClient.Channel() };
            broadcasts = await context.Online.YouTubeClient.Broadcasts();
            youTube = youTube with { Loading = false };
            // With only one thing it could be, there's nothing to choose.
            var usual = broadcasts.FirstOrDefault(b => b.State == "Live") ?? (broadcasts.Count == 1 ? broadcasts[0] : null);
            if (YouTubeSettings.From(module).Broadcast is null && !module.Settings.ContainsKey("selectedBroadcastID") && usual is not null) Pick(module, usual);
        }
        catch (OnlineException e) { youTube = youTube with { Loading = false, Error = e.Message }; }
        refresh();
    }

    private void Pick(ModuleModel module, YouTubeBroadcast? broadcast) => session.Edit("Change YouTube Stream Monitor Settings", () =>
    {
        var o = module.Settings;
        (o["selectedBroadcastID"], o["selectedBroadcastTitle"], o["selectedStreamID"]) = (broadcast?.Id, broadcast?.Title, broadcast?.StreamId);
    }, All);

    public Control[] YouTube(ModuleModel module)
    {
        var s = YouTubeSettings.From(module);
        var edit = Inside(module, "YouTube Stream Monitor");
        var online = context.Online;
        var source = new List<Control?>();
        if (online.GoogleClientId.Length == 0)
            source.Add(Note("YouTube sign-in needs your own Google OAuth client. Add its client ID under App Registration in Settings › Live Stream."));
        else if (!online.YouTube.IsSignedIn)
        {
            source.Add(OnlineSettingsPage.StatusRow(false, "Not connected"));
            source.Add(Note("Connect YouTube in Settings › Live Stream, then return here to choose a broadcast."));
        }
        else
        {
            if (!youTube.Asked) LoadBroadcasts(module);
            source.Add(OnlineSettingsPage.StatusRow(true, youTube.Channel is { Length: > 0 } channel ? $"Connected as {channel}" : "Connected to YouTube"));
            var choices = new List<(string, string)> { ("", "None") };
            // One that's over, or belongs to another account, stays chosen.
            if (s.Broadcast is { } saved && broadcasts.All(b => b.Id != saved)) choices.Add((saved, s.Title is { Length: > 0 } title ? title : "Selected broadcast"));
            choices.AddRange(broadcasts.Select(b => (b.Id, b.Label(CultureInfo.CurrentCulture))));
            var picker = Ui.Choice("Broadcast", choices, s.Broadcast ?? "", id =>
            {
                if (broadcasts.FirstOrDefault(b => b.Id == id) is { } picked || id.Length == 0) Pick(module, broadcasts.FirstOrDefault(b => b.Id == id));
            });
            picker.MaxWidth = 210;
            source.Add(Ui.Setting("Broadcast", picker));
            var again = Ui.Button(Ui.Row(6, Ui.Icon(Icons.Refresh, 12, Ui.Accent), Ui.Text(youTube.Loading ? "Loading…" : "Refresh broadcasts", 12, 600, Ui.Accent)), () => LoadBroadcasts(module));
            (again.IsEnabled, again.HorizontalAlignment, again.Padding) = (!youTube.Loading, HorizontalAlignment.Left, new(2));
            source.Add(again);
            if (broadcasts.Count == 0 && !youTube.Loading && youTube.Error is null) source.Add(Note("No active or upcoming YouTube broadcasts were found for this account."));
        }
        source.Add(SettingsLink("Live Stream"));
        return
        [
            Ui.Card("Broadcast", [.. source]),
            Ui.Card("Display", edit.Slider("Poll every", "pollIntervalSeconds", s.Seconds, 10, 60, 15, "s", 5), edit.Toggle("Show health details", "showHealthDetails", s.ShowsDetails),
                youTube.Error is { } error ? Ui.Wrapped(error, 11, Ui.Red) : null),
        ];
    }

    // NDI

    private bool findsHelp;

    private async void FindSources(bool fresh)
    {
        var looking = context.Gear.Ndi.Refresh(fresh);
        if (looking.IsCompleted) return;
        await looking;
        refresh();
    }

    public Control[] Ndi(ModuleModel module)
    {
        var s = NdiSettings.From(module);
        var edit = Inside(module, "NDI Feed");
        var video = context.Gear.Ndi;
        var source = new List<Control?>();
        if (video.Problem is { } problem)
        {
            source.Add(Ui.Wrapped(problem, 12, Brushes.Orange));
            source.Add(Note("NDI’s license doesn’t let Relay include it. Install the free runtime from NDI, then start Relay again."));
            source.Add(Link("Get the NDI runtime…", () => context.Online.OpenBrowser(new(NdiRuntime.Installer))));
        }
        else
        {
            FindSources(false);
            var choices = new List<(string, string)> { ("", "Unassigned") };
            choices.AddRange(video.Sources.Select(v => (v.Name, v.Name)));
            // One that's switched off now stays chosen.
            if (choices.All(c => c.Item1 != s.Source)) choices.Add((s.Source, video.IsFinding ? s.Name : $"{s.Name} (not found now)"));
            var picker = Ui.Choice("Source", choices, s.Source, name => session.Edit("Change NDI Feed Settings", () =>
            {
                var o = module.Settings;
                (o["sourceID"], o["sourceName"], o["lastKnownResolution"]) = (name, name, "");
            }, All));
            picker.MaxWidth = 230;
            source.Add(Ui.Setting("Source", picker));
            var again = Link(video.IsFinding ? "Looking…" : "Refresh sources", () =>
            {
                FindSources(true);
                refresh();
            });
            again.IsEnabled = !video.IsFinding;
            source.Add(again);
            source.Add(Link("Can’t find your source?", () =>
            {
                findsHelp = !findsHelp;
                refresh();
            }));
            if (findsHelp)
                source.Add(Note("NDI discovery requires the source to be on the same network segment. Check that the sending device is on the same subnet as this PC, and that Windows Firewall allows Relay on this network."));
        }
        var quality = Ui.Segments([(NdiQuality.Poster, "Poster", ""), (NdiQuality.Preview, "Preview", ""), (NdiQuality.Live, "Live", "")], s.Quality, q => session.Edit("Change NDI Feed Settings", () =>
        {
            var o = module.Settings;
            (o["qualityTier"], o["fpsCap"]) = (q.ToString().ToLowerInvariant(), q.Fps());
        }, All));
        return
        [
            Ui.Card("Source", [.. source]),
            Ui.Card("Video", Ui.Setting("Quality", quality), Ui.Setting("Scale", Ui.Segments([(false, "Fit", ""), (true, "Fill", "")], s.Fills, fills => edit.Set("displayMode", fills ? "fill" : "fit"))),
                edit.Toggle("Show overlay", "showOverlay", s.ShowsOverlay),
                Note(s.Quality switch { NdiQuality.Poster => "1 fps — minimal CPU impact", NdiQuality.Live => "30 fps — full quality", _ => "15 fps — suitable for monitoring" })),
            Ui.Column(4, Note("Powered by NDI®"), Note("NDI® is a registered trademark of Vizrt NDI AB"), Link("Learn more: ndi.video", () => context.Online.OpenBrowser(new("https://ndi.video")))),
        ];
    }
}
