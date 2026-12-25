using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using NAudio.CoreAudioApi;
using Relay.Core.Music;
using Windows.Media;
using Windows.Media.Control;

namespace Relay.Desktop;

/// <summary>
/// The Spotify or Apple Music app on this PC, through the media controls Windows shows beside the volume. The
/// volume is the app's own in Windows' volume mixer, since neither app lets others move the slider inside it.
/// </summary>
[SupportedOSPlatform("windows10.0.17763")]
public sealed class WindowsMusic(MusicApp app, Func<DateTimeOffset> now) : IMusicBackend
{
    private const string AppleMusicId = "AppleInc.AppleMusicWin_nzyj5cx40ttqa!App";

    private GlobalSystemMediaTransportControlsSessionManager? manager;
    private (string Track, byte[]? Data) artwork = ("", null);

    public TimeSpan ReadsEvery => TimeSpan.FromSeconds(1);
    public double FadeStep => 0.1;
    public Task<IReadOnlyList<MusicPlaylist>> Playlists(bool fresh) => Task.FromResult<IReadOnlyList<MusicPlaylist>>([]);

    private string Process => app == MusicApp.AppleMusic ? "AppleMusic" : "Spotify";

    /// <summary>Spotify's own installer and the Store give the same app different ids, so its name has to do.</summary>
    private bool IsOurs(string id) => id.Contains(Process, StringComparison.OrdinalIgnoreCase);

    private bool IsRunning()
    {
        var found = System.Diagnostics.Process.GetProcessesByName(Process);
        foreach (var process in found) process.Dispose();
        return found.Length > 0;
    }

    private async Task<GlobalSystemMediaTransportControlsSession?> Session()
    {
        manager ??= await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
        return manager.GetSessions().FirstOrDefault(s => IsOurs(s.SourceAppUserModelId));
    }

    public async Task<MusicSnapshot> Read(MusicSnapshot previous)
    {
        try
        {
            if (await Session() is not { } session)
                return new(IsRunning() ? MusicState.Ready : MusicState.NotRunning) { Volume = await Volume(), ReadAt = now() };
            var info = session.GetPlaybackInfo();
            var line = session.GetTimelineProperties();
            var media = await session.TryGetMediaPropertiesAsync();
            string id = string.Join('\n', media.Title, media.Artist, media.AlbumTitle);
            if (artwork.Track != id || artwork.Data is null) artwork = (id, await Picture(media));
            bool playing = info.PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing;
            // Windows keeps the position as of the last change, with the time it changed.
            double position = line.Position.TotalSeconds;
            if (playing && line.LastUpdatedTime.Year > 2000) position += Math.Max(0, (DateTimeOffset.UtcNow - line.LastUpdatedTime).TotalSeconds);
            return new(MusicState.Ready)
            {
                Playback = playing ? MusicPlayback.Playing : string.IsNullOrEmpty(media.Title) ? MusicPlayback.Stopped : MusicPlayback.Paused,
                Track = string.IsNullOrEmpty(media.Title) ? null : new(id, media.Title, media.Artist, media.AlbumTitle, (line.EndTime - line.StartTime).TotalSeconds, Artwork: artwork.Data),
                Position = position, ReadAt = now(), Volume = await Volume(), Shuffling = info.IsShuffleActive == true,
                Repeating = info.AutoRepeatMode is MediaPlaybackAutoRepeatMode.List or MediaPlaybackAutoRepeatMode.Track,
            };
        }
        // The app closed in the middle of an answer.
        catch (Exception e) when (e is COMException or InvalidOperationException or IOException)
        {
            manager = null;
            return IsRunning() ? previous : new(MusicState.NotRunning);
        }
    }

    private static async Task<byte[]?> Picture(GlobalSystemMediaTransportControlsSessionMediaProperties media)
    {
        if (media.Thumbnail is not { } thumbnail) return null;
        try
        {
            using var opened = await thumbnail.OpenReadAsync();
            using var copy = new MemoryStream();
            await opened.AsStreamForRead().CopyToAsync(copy);
            return copy.Length > 0 ? copy.ToArray() : null;
        }
        catch (Exception e) when (e is COMException or IOException) { return null; }
    }

    public async Task Send(MusicCommand command)
    {
        if (command.Verb == MusicVerb.SetVolume)
        {
            if (!await Task.Run(() => EachVolume(v => v.Volume = Math.Clamp(command.Volume, 0, 100) / 100f))) throw NoVolume;
            return;
        }
        if (command.Verb == MusicVerb.PlayItem)
            throw new MusicException($"Relay can’t start a link in the {app.AppName()} app on Windows. Use the Spotify account player for that; it can play on this PC too.");
        try
        {
            var session = await Session() ?? throw new MusicException(IsRunning() ? $"Press Play in {app.AppName()} once, so Windows lets Relay control it." : $"{app.Title()} isn’t open.");
            bool done = command.Verb switch
            {
                MusicVerb.Play => await session.TryPlayAsync(), MusicVerb.Pause => await session.TryPauseAsync(), MusicVerb.Toggle => await session.TryTogglePlayPauseAsync(),
                MusicVerb.Next => await session.TrySkipNextAsync(), MusicVerb.Previous => await session.TrySkipPreviousAsync(),
                MusicVerb.SetShuffle => await session.TryChangeShuffleActiveAsync(command.On),
                MusicVerb.SetRepeat => await session.TryChangeAutoRepeatModeAsync(command.On ? MediaPlaybackAutoRepeatMode.List : MediaPlaybackAutoRepeatMode.None),
                _ => false,
            };
            if (!done) throw new MusicException($"{app.AppName()} didn’t take that.");
        }
        catch (Exception e) when (e is COMException or InvalidOperationException)
        {
            manager = null;
            throw new MusicException($"{app.AppName()} didn’t answer.");
        }
    }

    // Volume

    private MusicException NoVolume => new($"{app.AppName()} isn’t making sound yet, so Windows has no volume for it. Press Play first.");

    public async Task<int> ReadVolume() => await Volume() ?? throw NoVolume;

    private Task<int?> Volume() => Task.Run(() =>
    {
        int? found = null;
        EachVolume(v => found ??= (int)Math.Round(v.Volume * 100));
        return found;
    });

    /// <summary>The app's entries in the volume mixer, on every output. False when it has none.</summary>
    private bool EachVolume(Action<SimpleAudioVolume> use)
    {
        bool any = false;
        try
        {
            var ids = new HashSet<uint>();
            foreach (var process in System.Diagnostics.Process.GetProcessesByName(Process))
                using (process) ids.Add((uint)process.Id);
            if (ids.Count == 0) return false;
            using var all = new MMDeviceEnumerator();
            foreach (var device in all.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active))
            {
                using (device)
                {
                    var sessions = device.AudioSessionManager.Sessions;
                    for (int i = 0; i < sessions.Count; i++)
                    {
                        using var session = sessions[i];
                        if (!ids.Contains(session.GetProcessID)) continue;
                        use(session.SimpleAudioVolume);
                        any = true;
                    }
                }
            }
        }
        // An output was unplugged, or the app closed.
        catch (COMException) { }
        return any;
    }

    public void OpenApp()
    {
        try
        {
            Start(app == MusicApp.AppleMusic ? new("explorer.exe", $"shell:AppsFolder\\{AppleMusicId}") : new ProcessStartInfo("spotify:") { UseShellExecute = true });
        }
        catch (System.ComponentModel.Win32Exception) { }

        static void Start(ProcessStartInfo what) => System.Diagnostics.Process.Start(what)?.Dispose();
    }
}
