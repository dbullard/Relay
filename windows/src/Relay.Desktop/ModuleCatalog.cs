using System.Text.Json.Nodes;
using Relay.Core;

namespace Relay.Desktop;

/// <summary>A choice in Add Module. The names and descriptions are the Mac app's.</summary>
public sealed record CatalogItem(string Type, string Title, string Subtitle, string Category, string Icon, Func<JsonObject>? Create = null)
{
    /// <summary>New, and not yet proven with real gear or in real services. The Mac app marks the same ones.</summary>
    public bool IsPreview => Type is "sennheiserWireless" or "resolume" or "consoleMeters" or "klangCue" or "musicPlayer" or "shureOverview" or "youtubeStreamMonitor" or "ndi";
}

public static class ModuleCatalog
{
    private const string Audio = "Audio", People = "People & Planning", Utility = "Utility", Video = "Video & Playback", Wireless = "Wireless";

    public static readonly IReadOnlyList<(string Name, string Icon)> Categories =
        [(Audio, Icons.Wave), (People, Icons.People), (Utility, Icons.Tools), (Video, Icons.PlaySquare), (Wireless, Icons.Wireless)];

    /// <summary>Everything the Mac app offers. An item with nothing to create isn't on Windows yet.</summary>
    public static readonly IReadOnlyList<CatalogItem> Items = new CatalogItem[]
    {
        new("text", "Text", "Custom note or label", Utility, Icons.Text, () => ModuleModel.CreateText()),
        new("time", "Time", "Clock/date, timers", Utility, Icons.Clock, () => ModuleModel.CreateTime()),
        new("image", "Image", "Custom logo or image, imported and downsized", Utility, Icons.Image, ModuleModel.CreateImage),
        new("separator", "Separator", "Visual divider between modules", Utility, Icons.Separator, ModuleModel.CreateSeparator),
        new("person", "Person", "Team member tile with role and badge", People, Icons.Person, () => ModuleModel.CreatePerson()),
        new("pcoRundown", "PCO Rundown", "Service rundown and summary", People, Icons.Rundown, ModuleModel.CreatePcoRundown),
        new("pcoTeamAssignments", "PCO Team Assignments", "Assigned positions with avatars and wireless picks", People, Icons.People, ModuleModel.CreatePcoTeam),
        new("pcoLive", "Planning Center LIVE", "Now, countdown, next and service clock from Services LIVE", People, Icons.Wireless, ModuleModel.CreatePcoLive),
        new("rosterTeamAssignments", "Roster Team Assignments", "People-roster positions with avatars and equipment picks", People, Icons.People, ModuleModel.CreateRosterTeam),
        new("shureWireless", "Shure", "Wireless mics + IEMs", Wireless, Icons.Wireless, ModuleModel.CreateShure),
        new("shureOverview", "Shure Overview", "Multi-device wireless status overview for mics and IEMs", Wireless, Icons.Rundown, ModuleModel.CreateShureOverview),
        new("sennheiserWireless", "Sennheiser", "Wireless mics + IEMs", Wireless, Icons.Wireless, ModuleModel.CreateSennheiser),
        new("proPresenter", "ProPresenter", "Current slide + presentation status", Video, Icons.PlaySquare, ModuleModel.CreateProPresenter),
        new("resolume", "Resolume", "What's playing on each layer, and time left", Video, Icons.Grid, ModuleModel.CreateResolume),
        new("ndi", "NDI® Feed", "Live video from an NDI source on the network", Video, Icons.PlaySquare, ModuleModel.CreateNdi),
        new("youtubeStreamMonitor", "YouTube Stream Monitor", "Live status, viewers, and stream health", Video, Icons.PlaySquare, ModuleModel.CreateYouTube),
        new("rosterPicker", "Picker", "Pick one value from a roster column", Utility, Icons.Sort, ModuleModel.CreatePicker),
        new("document", "Document", "PDF document", Utility, Icons.Document, ModuleModel.CreateDocument),
        new("webpage", "Webpage", "Single webpage view with optional auto-refresh", Utility, Icons.Globe, ModuleModel.CreateWebpage),
        new("button", "Button", "Trigger OSC, MIDI, or internal commands", Utility, Icons.PlaySquare, ModuleModel.CreateButton),
        new("timecode", "Timecode", "MIDI timecode display", Utility, Icons.Clock, ModuleModel.CreateTimecode),
        new("dbReader", "SPL Meter", "SPL-style meter with A/C/Z weighting", Audio, Icons.Wave, ModuleModel.CreateSplMeter),
        new("rta", "RTA", "Real-time octave-band frequency analyzer (1-oct to 1/48-oct)", Audio, Icons.Wave, ModuleModel.CreateRta),
        new("spectrograph", "Spectrograph", "Scrolling waterfall frequency display", Audio, Icons.Wave, ModuleModel.CreateSpectrograph),
        new("consoleMeters", "Console Meters", "Live meters from X32, M32, DiGiCo or KLANG", Audio, Icons.Tabs, ModuleModel.CreateConsoleMeters),
        new("klangCue", "KLANG Cue", "One-tap Engineer Cue buttons for each KLANG in-ear mix", Audio, Icons.Wave, ModuleModel.CreateKlangCue),
        new("musicPlayer", "Music Player", "Play, skip, volume and fades for Spotify or Apple Music", Audio, Icons.Music, ModuleModel.CreateMusicPlayer),
        new("dawTransport", "DAW Transport", "Pro Tools HUI and generic HUI transport control", Audio, Icons.Pause, ModuleModel.CreateDawTransport),
        new("liveTranscription", "Live Transcription", "Single-input speech-to-text with triggers", Audio, Icons.Text, ModuleModel.CreateTranscription),
    }.OrderBy(i => i.Title, StringComparer.CurrentCultureIgnoreCase).ToList();

    public static string Icon(string type) => Items.FirstOrDefault(i => i.Type == type)?.Icon ?? Icons.Grid;
}
