using System.Globalization;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;

namespace Relay.Core.Music;

/// <summary>Which player a tile or action drives. The Mac app's names in dashboards are the same words.</summary>
public enum MusicApp { Spotify, SpotifyAccount, AppleMusic }

public static class MusicApps
{
    public static readonly MusicApp[] OnThisPc = [MusicApp.Spotify, MusicApp.AppleMusic];

    public static MusicApp From(string? raw) => raw switch { "spotifyAccount" => MusicApp.SpotifyAccount, "appleMusic" => MusicApp.AppleMusic, _ => MusicApp.Spotify };
    public static string Raw(this MusicApp app) => app switch { MusicApp.SpotifyAccount => "spotifyAccount", MusicApp.AppleMusic => "appleMusic", _ => "spotify" };
    public static bool IsOnThisPc(this MusicApp app) => app != MusicApp.SpotifyAccount;

    /// <summary>The name in commands and logs.</summary>
    public static string Title(this MusicApp app) => app switch { MusicApp.SpotifyAccount => "Spotify account", MusicApp.AppleMusic => "Apple Music", _ => "Spotify" };

    public static string PickerTitle(this MusicApp app) => app switch
    {
        MusicApp.SpotifyAccount => "Spotify account (another computer)", MusicApp.AppleMusic => "Apple Music app on this PC", _ => "Spotify app on this PC",
    };

    /// <summary>The app itself, in help text.</summary>
    public static string AppName(this MusicApp app) => app == MusicApp.AppleMusic ? "Apple Music" : "Spotify";

    /// <summary>Windows gives no way to list an app's playlists.</summary>
    public static bool SupportsPlaylists(this MusicApp app) => app == MusicApp.SpotifyAccount;

    public static string Footnote(this MusicApp app) => app switch
    {
        MusicApp.Spotify => "Controls the Spotify app on this PC (the one running Relay). No sign-in.",
        MusicApp.AppleMusic => "Controls the Apple Music app on this PC (the one running Relay). No sign-in. Apple Music can’t be controlled on another computer.",
        _ => "Controls Spotify on another computer, such as a PC playing hallway music, through the Spotify account Relay is signed in to. Sign in and choose the computer in Settings › Music.",
    };
}

public enum MusicPlayback { Stopped, Paused, Playing }

public enum MusicState
{
    /// <summary>This computer can't drive the app.</summary>
    Unsupported,
    NotRunning,
    SignedOut,
    /// <summary>The chosen computer, or any at all when none is chosen, isn't signed in to Spotify now.</summary>
    DeviceOffline,
    Ready,
}

/// <summary>What the player has loaded. The picture is an address or, from an app on this PC, the image itself.</summary>
public sealed record MusicTrack(string Id, string Title, string Artist = "", string Album = "", double Duration = 0, string? ArtworkUrl = null, byte[]? Artwork = null)
{
    public string Summary => string.Join(" — ", new[] { Title, Artist }.Where(s => s.Length > 0));
}

/// <summary>Everything Relay knows about the player now.</summary>
public sealed record MusicSnapshot(MusicState State)
{
    public MusicPlayback Playback { get; init; }
    public MusicTrack? Track { get; init; }

    /// <summary>0 to 100: the app's own volume, not the computer's. Null when it doesn't take one.</summary>
    public int? Volume { get; init; }

    /// <summary>Seconds into the track when it was read.</summary>
    public double Position { get; init; }
    public DateTimeOffset ReadAt { get; init; }
    public bool Shuffling { get; init; }
    public bool Repeating { get; init; }
    public string? DeviceName { get; init; }

    /// <summary>What it's playing from, such as a playlist, and its name once known.</summary>
    public string? ContextUri { get; init; }
    public string? ContextName { get; init; }

    public bool IsPlaying => State == MusicState.Ready && Playback == MusicPlayback.Playing;

    /// <summary>The position now, counting on while it plays.</summary>
    public double PositionAt(DateTimeOffset now)
    {
        double at = IsPlaying ? Position + Math.Max(0, (now - ReadAt).TotalSeconds) : Position;
        return Track is { Duration: > 0 } t ? Math.Min(at, t.Duration) : at;
    }
}

/// <summary>Something that happened to a player, for automations.</summary>
public enum MusicEvent { TrackChanged, Started, Paused, Quit }

public static class MusicEvents
{
    /// <summary>In the order they should fire. The first read isn't a change.</summary>
    public static IEnumerable<MusicEvent> Between(MusicSnapshot old, MusicSnapshot now)
    {
        if (old.State != MusicState.Ready) yield break;
        if (now.State is MusicState.NotRunning or MusicState.DeviceOffline) yield return MusicEvent.Quit;
        if (now.State != MusicState.Ready) yield break;
        if (now.Track is { Id.Length: > 0 } track && track.Id != old.Track?.Id) yield return MusicEvent.TrackChanged;
        if (!old.IsPlaying && now.IsPlaying) yield return MusicEvent.Started;
        if (old.IsPlaying && !now.IsPlaying) yield return MusicEvent.Paused;
    }
}

public sealed class MusicException(string message, bool signedOut = false) : Exception(message)
{
    public bool IsSignedOut { get; } = signedOut;

    public static MusicException SignedOut => new("Relay isn’t signed in to Spotify. Sign in under Settings › Music.", true);
    public static MusicException BadItem => new("That isn’t a Spotify link or URI.");
    public static MusicException Offline(string name) => new(name.Length == 0
        ? "No computer is playing Spotify on this account. Open Spotify on the music computer." : $"{name} isn’t available. Open Spotify on it, signed in to this account.");
}

public enum MusicVerb { Play, Pause, Toggle, Next, Previous, PlayItem, SetVolume, Fade, FadeIn, SetShuffle, SetRepeat }

/// <summary>One thing to tell the player to do.</summary>
/// <param name="Pauses">For a fade: pause at the end.</param>
/// <param name="Restores">And then put the volume back, so the next Play isn't silent.</param>
public sealed record MusicCommand(MusicVerb Verb, int Volume = 0, double Seconds = 0, bool Pauses = false, bool Restores = false, string Item = "", bool On = false)
{
    public static MusicCommand FadeOut(double seconds, bool restores = true) => new(MusicVerb.Fade, 0, seconds, true, restores);

    public string Title => Verb switch
    {
        MusicVerb.Toggle => "Play/Pause", MusicVerb.Next => "Next Track", MusicVerb.Previous => "Previous Track", MusicVerb.PlayItem => "Play Item",
        MusicVerb.SetVolume => $"Volume {Volume}%",
        MusicVerb.Fade => Pauses && Volume == 0 ? $"Fade Out ({MusicFade.Words(Seconds)})" : $"Fade to {Volume}% ({MusicFade.Words(Seconds)})",
        MusicVerb.FadeIn => $"Fade In to {Volume}% ({MusicFade.Words(Seconds)})",
        MusicVerb.SetShuffle => On ? "Shuffle On" : "Shuffle Off", MusicVerb.SetRepeat => On ? "Repeat On" : "Repeat Off",
        _ => Verb.ToString(),
    };
}

/// <summary>A music command as an automation node or a Button tile saves it.</summary>
public sealed record MusicAction(MusicApp App, string Kind, string Item, int Volume, double Seconds, bool Restores)
{
    public const double MaxSeconds = 120;

    public static readonly IReadOnlyList<(string, string)> Kinds =
    [
        ("play", "Play"), ("pause", "Pause"), ("toggle", "Play/Pause"), ("next", "Next Track"), ("previous", "Previous Track"), ("playItem", "Play Playlist, Album or Track"),
        ("setVolume", "Set Volume"), ("fadeOut", "Fade Out and Pause"), ("fadeIn", "Play and Fade In"), ("fadeTo", "Fade to Volume"),
        ("shuffleOn", "Shuffle On"), ("shuffleOff", "Shuffle Off"), ("repeatOn", "Repeat On"), ("repeatOff", "Repeat Off"),
    ];

    public bool NeedsVolume => Kind is "setVolume" or "fadeIn" or "fadeTo";
    public bool NeedsSeconds => Kind is "fadeOut" or "fadeIn" or "fadeTo";

    public static MusicAction From(JsonObject? json) => new(MusicApps.From(json?.Str("app")), Kinds.Any(k => k.Item1 == json?.Str("kind")) ? json!.Str("kind")! : "toggle",
        json?.Str("item") ?? "", Math.Clamp(json?.Int("volume") ?? 70, 0, 100), json?.Num("seconds") is { } s && double.IsFinite(s) ? Math.Clamp(s, 0, MaxSeconds) : 5, json?.Bool("restoreVolume") ?? true);

    public static JsonObject Create() => new() { ["app"] = "spotify", ["kind"] = "toggle", ["item"] = "", ["volume"] = 70, ["seconds"] = 5.0, ["restoreVolume"] = true };

    /// <summary>Throws when it can't be sent, such as with no playlist chosen.</summary>
    public MusicCommand Command() => Kind switch
    {
        "play" => new(MusicVerb.Play), "pause" => new(MusicVerb.Pause), "next" => new(MusicVerb.Next), "previous" => new(MusicVerb.Previous),
        "playItem" => new(MusicVerb.PlayItem, Item: SpotifyUri.Normalize(Item)
            ?? throw (Item.Trim().Length == 0 ? new MusicException("Choose a playlist, or paste a Spotify link, to play.")
                : Item.Trim().StartsWith("applemusic:", StringComparison.OrdinalIgnoreCase) ? new MusicException("Apple Music playlists can only be started by Relay on a Mac.") : MusicException.BadItem)),
        "setVolume" => new(MusicVerb.SetVolume, Volume), "fadeOut" => MusicCommand.FadeOut(Seconds, Restores), "fadeIn" => new(MusicVerb.FadeIn, Volume, Seconds),
        "fadeTo" => new(MusicVerb.Fade, Volume, Seconds), "shuffleOn" or "shuffleOff" => new(MusicVerb.SetShuffle, On: Kind == "shuffleOn"),
        "repeatOn" or "repeatOff" => new(MusicVerb.SetRepeat, On: Kind == "repeatOn"), _ => new(MusicVerb.Toggle),
    };

    /// <summary>A short label for a Button tile or an action list.</summary>
    public string Summary => $"{App.Title()}: " + Kind switch
    {
        "playItem" => $"Play {SpotifyUri.Normalize(Item)?.Split(':')[1] ?? "item"}", "setVolume" => $"Volume {Volume}%", "fadeOut" => $"Fade Out ({MusicFade.Words(Seconds)})",
        "fadeIn" => $"Fade In to {Volume}%", "fadeTo" => $"Fade to {Volume}%", _ => Kinds.First(k => k.Item1 == Kind).Item2,
    };
}

public static partial class SpotifyUri
{
    [GeneratedRegex("^(track|album|playlist|artist|show|episode)$")] private static partial Regex Kind { get; }
    [GeneratedRegex("^[0-9a-zA-Z]{10,40}$")] private static partial Regex Id { get; }

    /// <summary>"spotify:kind:id" from a URI or a link that Share copies, or null when it's neither.</summary>
    public static string? Normalize(string raw)
    {
        string text = raw.Trim();
        List<string> parts;
        if (text.StartsWith("spotify:", StringComparison.OrdinalIgnoreCase)) parts = [.. text.Split(':', StringSplitOptions.RemoveEmptyEntries).Skip(1)];
        else if (Uri.TryCreate(text.StartsWith("http", StringComparison.OrdinalIgnoreCase) ? text : "https://" + text, UriKind.Absolute, out var url)
            && url.Host.ToLowerInvariant() is "open.spotify.com" or "play.spotify.com")
        {
            parts = [.. url.AbsolutePath.Split('/', StringSplitOptions.RemoveEmptyEntries)];
            if (parts.FirstOrDefault()?.StartsWith("intl-", StringComparison.OrdinalIgnoreCase) == true) parts.RemoveAt(0);
        }
        else return null;
        // An older form, with the person who made the playlist.
        if (parts.Count == 4 && parts[0].Equals("user", StringComparison.OrdinalIgnoreCase)) parts.RemoveRange(0, 2);
        return parts.Count == 2 && Kind.IsMatch(parts[0].ToLowerInvariant()) && Id.IsMatch(parts[1]) ? $"spotify:{parts[0].ToLowerInvariant()}:{parts[1]}" : null;
    }
}

public sealed record MusicPlaylist(string Uri, string Name);

public static class MusicFade
{
    /// <summary>The volumes to set and when, ending on the target. Steps that would change nothing are left out.</summary>
    public static IReadOnlyList<(double At, int Volume)> Steps(int from, int to, double seconds, double every)
    {
        (from, to) = (Math.Clamp(from, 0, 100), Math.Clamp(to, 0, 100));
        if (!(seconds > 0) || from == to) return [(0, to)];
        int count = Math.Max(1, (int)Math.Round(seconds / every)), last = from;
        var steps = new List<(double, int)>();
        for (int i = 1; i <= count; i++)
        {
            int volume = (int)Math.Round(from + (to - from) * (double)i / count, MidpointRounding.AwayFromZero);
            if (volume != last) steps.Add((i * every, last = volume));
        }
        return steps;
    }

    public static string Words(double seconds) => $"{seconds.ToString("0.#", CultureInfo.InvariantCulture)} s";
    public static string Clock(double seconds) => $"{(int)Math.Max(0, seconds) / 60}:{(int)Math.Max(0, seconds) % 60:00}";
}

/// <summary>One way of reaching a player. The hub does the watching and the fades.</summary>
public interface IMusicBackend
{
    TimeSpan ReadsEvery { get; }

    /// <summary>Seconds between the steps of a fade.</summary>
    double FadeStep { get; }

    /// <summary>The player now, or <paramref name="previous"/> when a passing problem hid it.</summary>
    Task<MusicSnapshot> Read(MusicSnapshot previous);
    Task<int> ReadVolume();
    Task Send(MusicCommand command);
    Task<IReadOnlyList<MusicPlaylist>> Playlists(bool fresh);
    void OpenApp();
}

/// <summary>For computers where the player can't be reached.</summary>
public sealed class NoMusic : IMusicBackend
{
    public TimeSpan ReadsEvery => TimeSpan.FromSeconds(60);
    public double FadeStep => 1;
    public Task<MusicSnapshot> Read(MusicSnapshot previous) => Task.FromResult(new MusicSnapshot(MusicState.Unsupported));
    public Task<int> ReadVolume() => throw new MusicException("This computer can’t control the app.");
    public Task Send(MusicCommand command) => throw new MusicException("This computer can’t control the app.");
    public Task<IReadOnlyList<MusicPlaylist>> Playlists(bool fresh) => Task.FromResult<IReadOnlyList<MusicPlaylist>>([]);
    public void OpenApp() { }
}

/// <summary>One player, shared by tiles, buttons and automations. It's read while something watches it.</summary>
public sealed class MusicHub(MusicApp app, IMusicBackend backend, Func<DateTimeOffset> now, Func<TimeSpan, CancellationToken, Task> wait)
{
    private int watchers;
    private CancellationTokenSource? watching, fading;
    private Task? reading;
    private bool again;

    public MusicApp App => app;
    public MusicSnapshot Snapshot { get; private set; } = new(app == MusicApp.SpotifyAccount ? MusicState.SignedOut : MusicState.NotRunning);
    public bool IsFading => fading is not null;

    /// <summary>Why the last command didn't work, for the tile to show.</summary>
    public string? Error { get; private set; }
    public IReadOnlyList<MusicPlaylist> Playlists { get; private set; } = [];
    public string? PlaylistProblem { get; private set; }

    /// <summary>For automations: what happened, and the song.</summary>
    public event Action<MusicEvent, string>? Happened;

    public IDisposable Watch()
    {
        if (watchers++ == 0) _ = Follow((watching = new()).Token);
        return new Watcher(this);
    }

    private sealed class Watcher(MusicHub hub) : IDisposable
    {
        private bool done;

        public void Dispose()
        {
            if (done) return;
            done = true;
            if (--hub.watchers == 0) hub.watching!.Cancel();
        }
    }

    private async Task Follow(CancellationToken stop)
    {
        while (!stop.IsCancellationRequested)
        {
            // A fade sends often enough by itself.
            if (!IsFading) await Refresh();
            await wait(backend.ReadsEvery, stop);
        }
    }

    /// <summary>Reads the player now. Asking again while that runs reads once more after it.</summary>
    public Task Refresh()
    {
        if (reading is not null)
        {
            again = true;
            return reading;
        }
        var task = ReadUntilCurrent();
        if (!task.IsCompleted) reading = task;
        return task;
    }

    private async Task ReadUntilCurrent()
    {
        try
        {
            do
            {
                again = false;
                var next = await backend.Read(Snapshot);
                var events = MusicEvents.Between(Snapshot, next).ToList();
                Snapshot = next;
                foreach (var what in events) Happened?.Invoke(what, what == MusicEvent.Quit ? "" : next.Track?.Summary ?? "");
            }
            while (again);
        }
        finally { reading = null; }
    }

    public async Task LoadPlaylists(bool fresh = false)
    {
        if (!app.SupportsPlaylists()) return;
        try { (Playlists, PlaylistProblem) = (await backend.Playlists(fresh), null); }
        catch (MusicException e) { PlaylistProblem = e.Message; }
    }

    /// <summary>Forgets what was read for another sign-in.</summary>
    public void Forget() => (Playlists, PlaylistProblem, Error) = ([], null, null);

    public async void OpenApp()
    {
        backend.OpenApp();
        await wait(TimeSpan.FromSeconds(2), default);
        await Refresh();
    }

    /// <summary>Null once it was sent, or why it wasn't.</summary>
    public async Task<string?> Perform(MusicCommand command)
    {
        // Volume, play and pause take over from a fade. Skipping a track doesn't.
        if (command.Verb is not (MusicVerb.Next or MusicVerb.Previous or MusicVerb.SetShuffle or MusicVerb.SetRepeat)) CancelFade();
        try
        {
            if (command.Verb is MusicVerb.Fade or MusicVerb.FadeIn) await StartFade(command);
            else await backend.Send(command);
            Error = null;
        }
        catch (MusicException e) { Error = e.Message; }
        _ = Refresh();
        return Error;
    }

    public void CancelFade()
    {
        fading?.Cancel();
        fading = null;
    }

    private async Task StartFade(MusicCommand command)
    {
        var fade = fading = new();
        try
        {
            int from = 0;
            if (command.Verb == MusicVerb.FadeIn)
            {
                await backend.Send(new(MusicVerb.SetVolume, 0));
                await backend.Send(new(MusicVerb.Play));
            }
            else from = await backend.ReadVolume();
            _ = Fade(command, from, fade);
        }
        catch (MusicException)
        {
            if (fading == fade) fading = null;
            throw;
        }
    }

    private async Task Fade(MusicCommand command, int from, CancellationTokenSource fade)
    {
        var began = now();
        var stop = fade.Token;
        async Task Until(double seconds)
        {
            while (!stop.IsCancellationRequested && seconds - (now() - began).TotalSeconds is > 0.002 and var left) await wait(TimeSpan.FromSeconds(left), stop);
        }
        try
        {
            foreach (var (at, volume) in MusicFade.Steps(from, command.Volume, command.Seconds, backend.FadeStep))
            {
                await Until(at);
                if (stop.IsCancellationRequested) return;
                // One step Spotify didn't take doesn't end the fade.
                try { await backend.Send(new(MusicVerb.SetVolume, volume)); }
                catch (MusicException) { }
            }
            if (!command.Pauses) return;
            await Until(command.Seconds);
            if (stop.IsCancellationRequested) return;
            await backend.Send(new(MusicVerb.Pause));
            if (!command.Restores || from == command.Volume) return;
            // A moment to stop before the level comes back.
            await wait(TimeSpan.FromMilliseconds(300), default);
            await backend.Send(new(MusicVerb.SetVolume, from));
        }
        catch (MusicException e) { Error = e.Message; }
        finally
        {
            if (fading == fade) fading = null;
            _ = Refresh();
        }
    }
}
