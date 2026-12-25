namespace Relay.Core;

/// <summary>What this app knows about each kind of module Relay can save.</summary>
public sealed record ModuleKindInfo(string Type, string Title, double MinHeight, double MinWidth, bool OnWindows = false);

public static class ModuleKinds
{
    // Sizes match DashboardModuleSizing in Relay for Mac, so a tile's modules land in the same places.
    private static readonly Dictionary<string, ModuleKindInfo> All = new ModuleKindInfo[]
    {
        new("time", "Time", 60, 120, true),
        new("text", "Text", 72, 60, true),
        new("person", "Person", 84, 120, true),
        new("image", "Image", 120, 80, true),
        new("separator", "Separator", 6, 6, true),
        new("pcoRundown", "PCO Rundown", 96, 220, true),
        new("pcoTeamAssignments", "PCO Team Assignments", 96, 180, true),
        new("rosterTeamAssignments", "Roster Team Assignments", 96, 180, true),
        new("pcoLive", "Planning Center LIVE", 110, 160, true),
        new("shureWireless", "Shure", 110, 150, true),
        new("shureOverview", "Shure Overview", 110, 200, true),
        new("sennheiserWireless", "Sennheiser", 110, 150, true),
        new("proPresenter", "ProPresenter", 88, 190, true),
        new("resolume", "Resolume", 72, 160, true),
        new("timecode", "Timecode", 60, 140, true),
        new("dawTransport", "DAW Transport", 60, 210, true),
        new("proToolsTransport", "DAW Transport", 60, 210, true),
        new("rosterPicker", "Picker", 72, 160, true),
        new("document", "Document", 120, 80, true),
        new("ndi", "NDI Feed", 120, 80, true),
        new("webpage", "Webpage", 120, 80, true),
        new("youtubeStreamMonitor", "YouTube Stream Monitor", 96, 160, true),
        new("liveTranscription", "Live Transcription", 160, 180, true),
        new("dbReader", "SPL Meter", 180, 140, true),
        new("button", "Button", 64, 60, true),
        new("rta", "RTA", 120, 160, true),
        new("spectrograph", "Spectrograph", 120, 160, true),
        new("consoleMeters", "Console Meters", 140, 120, true),
        new("klangCue", "KLANG Cue", 120, 160, true),
        new("musicPlayer", "Music Player", 200, 220, true),
    }.ToDictionary(k => k.Type);

    public static ModuleKindInfo Info(string type) =>
        All.TryGetValue(type, out var info) ? info : new(type, "Newer module", 72, 120);
}
