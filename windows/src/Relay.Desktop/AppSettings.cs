using System.Text.Json;

namespace Relay.Desktop;

/// <summary>What this computer remembers between launches. None of it is saved in dashboards.</summary>
public sealed class AppSettings
{
    public const int RecentLimit = 20;

    public static string Folder { get; } =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Relay");

    /// <summary>"light", "dark" or "system", as the Mac app names them.</summary>
    public string Appearance { get; set; } = "system";

    public List<string> Recents { get; set; } = [];
    public string? StartupFile { get; set; }
    public bool SnapToGrid { get; set; }
    public bool ShowGrid { get; set; } = true;
    public bool ShowGuides { get; set; } = true;
    public bool AutoHideToolbar { get; set; }

    /// <summary>While Live Mode is off, automations run but don't send.</summary>
    public bool HoldsAutomationsWhenNotLive { get; set; } = true;
    public int OscListenPort { get; set; } = Automations.UsualOscPort;
    public bool MidiInput { get; set; } = true;

    /// <summary>Whether network MIDI is on, and the computers it connects to by itself.</summary>
    public bool NetworkMidi { get; set; }
    /// <summary>Other computers may connect to this one's network MIDI.</summary>
    public bool NetworkMidiIsOpen { get; set; }
    public List<string> NetworkMidiComputers { get; set; } = [];

    /// <summary>The timecode linked computers can follow, and the one sent as MIDI timecode, as <see cref="TimecodeSource.Stored"/> reads them. Null for none.</summary>
    public string? TimecodeShared { get; set; }
    public string? TimecodeSharedName { get; set; }
    public string? TimecodeSent { get; set; }
    public string? TimecodeSentName { get; set; }
    public int? TimecodeOutput { get; set; }
    public string? TimecodeOutputName { get; set; }

    /// <summary>The nodes picked last in Add Node, newest first.</summary>
    public List<string> RecentNodes { get; set; } = [];

    /// <summary>The person's own Planning Center app. It isn't a secret; the sign-in itself is kept elsewhere, encrypted.</summary>
    public string? PlanningCenterClientId { get; set; }
    public string? PlanningCenterAccount { get; set; }

    /// <summary>Photos named after people, for tiles that show who's who.</summary>
    public string? PersonImagesFolder { get; set; }

    /// <summary>Web addresses saved from Webpage tiles.</summary>
    public List<string> FavoritePages { get; set; } = [];

    /// <summary>The Learn Relay lessons that were watched, and which of its two offers have been made.</summary>
    public List<string> WatchedLessons { get; set; } = [];
    public bool HasOfferedLessons { get; set; }
    public bool HasOfferedAutomationLesson { get; set; }

    private string? file;

    public static AppSettings Load(string? path = null)
    {
        path ??= Path.Combine(Folder, "settings.json");
        AppSettings? settings = null;
        try { settings = JsonSerializer.Deserialize<AppSettings>(File.ReadAllBytes(path)); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { }
        settings ??= new AppSettings();
        settings.Recents ??= [];
        settings.FavoritePages ??= [];
        settings.RecentNodes ??= [];
        settings.WatchedLessons ??= [];
        if (settings.OscListenPort is < 1 or > 65535) settings.OscListenPort = Automations.UsualOscPort;
        settings.file = path;
        return settings;
    }

    /// <summary>Losing a preference is never worth interrupting the person, so a failed write is dropped.</summary>
    public void Save()
    {
        if (file is null) return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllBytes(file, JsonSerializer.SerializeToUtf8Bytes(this));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    public void AddRecent(string path)
    {
        Recents.RemoveAll(p => string.Equals(p, path, StringComparison.OrdinalIgnoreCase));
        Recents.Insert(0, path);
        if (Recents.Count > RecentLimit) Recents.RemoveRange(RecentLimit, Recents.Count - RecentLimit);
        Save();
    }
}
