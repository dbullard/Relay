import Foundation

// MARK: - Music player control: shared types
//
// Relay plays nothing itself. It drives a music player in one of two ways:
// - An app on this Mac (Spotify or Apple Music), through Apple Events: the same scripting
//   commands the app's own AppleScript dictionary offers. No account or client ID
//   (`MacMusicScriptingBridge`). Apple Music has no way to be controlled on another
//   computer, so it is only ever this kind.
// - On any computer signed in to a Spotify account, through Spotify Connect and the Web API,
//   after signing Relay in to that account with the church's own client ID
//   (`SpotifyAccountBackend`). This is how a Windows PC in a hallway is reached.
// See `MusicPlayerHub` for the runtime both share.

/// Which player a tile or action drives.
nonisolated enum MusicPlayerApp: String, Codable, CaseIterable, Identifiable {
    /// The Spotify app on this Mac.
    case spotify
    /// Spotify on a device signed in to the Spotify account Relay is signed in to.
    case spotifyAccount
    /// The Music app (Apple Music) on this Mac.
    case appleMusic

    var id: String { rawValue }

    /// Players that are an app on the Mac running Relay, in picker order.
    static let onThisMac: [MusicPlayerApp] = [.spotify, .appleMusic]
    /// Players reached through a signed-in account, on any computer.
    static let throughAccount: [MusicPlayerApp] = [.spotifyAccount]

    /// An app on the Mac running Relay (no sign-in), rather than an account.
    var isOnThisMac: Bool { self != .spotifyAccount }

    /// Name in commands and logs ("Spotify account: Play").
    var title: String {
        switch self {
        case .spotify: return "Spotify"
        case .spotifyAccount: return "Spotify account"
        case .appleMusic: return "Apple Music"
        }
    }

    /// Name in a player picker.
    var pickerTitle: String {
        switch self {
        case .spotify: return "Spotify app on this Mac"
        case .appleMusic: return "Apple Music app on this Mac"
        case .spotifyAccount: return "Spotify account (another computer)"
        }
    }

    /// The app itself, in help text ("Spotify's volume").
    var appName: String {
        switch self {
        case .spotify, .spotifyAccount: return "Spotify"
        case .appleMusic: return "Music"
        }
    }

    /// Start of the player's value names ("spotify_title", "spotify_account_title").
    var valueNamePrefix: String {
        switch self {
        case .spotify: return "spotify"
        case .spotifyAccount: return "spotify_account"
        case .appleMusic: return "apple_music"
        }
    }

    /// The Mac app Apple Events go to.
    var bundleIdentifier: String {
        switch self {
        case .spotify, .spotifyAccount: return "com.spotify.client"
        case .appleMusic: return "com.apple.Music"
        }
    }

    /// Whether Relay can list the player's playlists (for the Playlists menus).
    var supportsPlaylists: Bool { self != .spotify }

    /// What Play Item can play: Spotify links, or playlists picked from a menu.
    var playsLinks: Bool { self != .appleMusic }

    /// What a player choice means, for the footnote under a Player menu.
    static func settingsFootnote(_ app: MusicPlayerApp) -> String {
        switch app {
        case .spotify:
            return "Controls the Spotify app on this Mac (the one running Relay). No sign-in: macOS asks once whether Relay may control Spotify."
        case .appleMusic:
            return "Controls the Music app on this Mac (the one running Relay). No sign-in: macOS asks once whether Relay may control Music. Apple Music can\u{2019}t be controlled on another computer."
        case .spotifyAccount:
            return "Controls Spotify on another computer, such as a PC playing hallway music, through the Spotify account Relay is signed in to. Sign in and choose the computer in Settings \u{203A} Music."
        }
    }
}

/// Spotify's playback state, as its scripting dictionary reports it.
nonisolated enum MusicPlaybackState: String, Codable, Equatable {
    case playing
    case paused
    case stopped

    init(scriptValue: String) {
        switch scriptValue.lowercased() {
        case "playing": self = .playing
        case "paused": self = .paused
        default: self = .stopped
        }
    }
}

/// The track the player has loaded.
nonisolated struct MusicTrack: Equatable {
    var id: String
    var title: String
    var artist: String
    var album: String
    /// Seconds; 0 when unknown.
    var duration: Double
    var artworkURL: URL?
    /// `open.spotify.com` link for the track, for an "Open in Spotify" link.
    var webURL: URL? {
        guard let path = SpotifyURI.webPath(for: id) else { return nil }
        return URL(string: "https://open.spotify.com/" + path)
    }

    /// "Title — Artist", the text a trigger passes on.
    var summary: String {
        [title, artist].filter { !$0.isEmpty }.joined(separator: " \u{2014} ")
    }
}

/// Everything Relay knows about the player right now.
nonisolated struct MusicPlayerSnapshot: Equatable {
    nonisolated enum Availability: Equatable {
        /// This device can't drive the app (iPad, or a Mac without it).
        case unsupported
        case notInstalled
        case notRunning
        /// macOS hasn't been asked yet whether Relay may control the app.
        case needsPermission
        /// The user said no in System Settings › Privacy & Security › Automation.
        case permissionDenied
        /// Spotify account: Relay isn't signed in (or has no client ID).
        case signedOut
        /// Spotify account: the chosen device (or, with none chosen, any device) isn't
        /// signed in to Spotify right now.
        case deviceOffline
        case ready
    }

    var availability: Availability = .notRunning
    var playback: MusicPlaybackState = .stopped
    var track: MusicTrack?
    /// 0–100, the app's own volume (not the Mac's).
    var volume: Int?
    /// Seconds into the track when read.
    var position: Double = 0
    var shuffling: Bool = false
    var repeating: Bool = false
    /// When `position` was read, so a tile can move the progress bar between reads.
    var readAt: Date = .distantPast
    /// Spotify account: the device the snapshot describes ("HALLWAY-PC").
    var deviceName: String?
    /// Spotify account: what the track is playing from (a playlist, album, artist or show).
    var contextURI: String?
    /// Its name ("Walk-in"), once Relay knows it.
    var contextName: String?

    var isPlaying: Bool { availability == .ready && playback == .playing }

    /// Position now, counting time since the read while playing.
    func position(at date: Date) -> Double {
        guard isPlaying else { return position }
        let moved = position + max(0, date.timeIntervalSince(readAt))
        if let duration = track?.duration, duration > 0 { return min(moved, duration) }
        return moved
    }
}

/// Something that happened to the player, for automation triggers.
enum MusicPlayerEvent: String, Codable, CaseIterable, Identifiable {
    case trackChanged
    case started
    case paused
    case quit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trackChanged: return "Track Changed"
        case .started: return "Playback Started"
        case .paused: return "Playback Paused or Stopped"
        case .quit: return "Player Closed or Offline"
        }
    }

    /// Events between two snapshots, in the order they should fire.
    static func transitions(from old: MusicPlayerSnapshot, to new: MusicPlayerSnapshot) -> [MusicPlayerEvent] {
        var events: [MusicPlayerEvent] = []
        let running: Set<MusicPlayerSnapshot.Availability> = [.ready, .needsPermission, .permissionDenied]
        if running.contains(old.availability) && (new.availability == .notRunning || new.availability == .deviceOffline) {
            return [.quit]
        }
        // Only compare two real reads: the first read after launch (or after Relay is
        // allowed in) isn't a change.
        guard old.availability == .ready, new.availability == .ready else { return [] }
        let oldID = old.track?.id ?? ""
        let newID = new.track?.id ?? ""
        if !newID.isEmpty && newID != oldID { events.append(.trackChanged) }
        if old.playback != .playing && new.playback == .playing { events.append(.started) }
        if old.playback == .playing && new.playback != .playing { events.append(.paused) }
        return events
    }
}

// MARK: - Commands

/// One thing to tell the player to do. Built from a `MusicActionConfig` (automation node or
/// Button tile) or a press on the Music Player tile.
nonisolated enum MusicPlayerCommand: Equatable {
    case play
    case pause
    case toggle
    case next
    case previous
    /// A `spotify:` URI (a track, album, playlist, artist or show), or an
    /// `applemusic:playlist:` URI for Apple Music.
    case playItem(uri: String)
    case setVolume(Int)
    /// Fade to `volume` over `seconds`. With `pauseAtEnd`, pauses when it gets there and then,
    /// with `restoreVolume`, puts the volume back to where it started (the app is paused, so
    /// nothing is heard) so the next Play isn't silent.
    case fade(to: Int, seconds: Double, pauseAtEnd: Bool, restoreVolume: Bool)
    /// Volume to 0, play, then fade up to `volume` over `seconds`.
    case fadeIn(to: Int, seconds: Double)
    case setShuffle(Bool)
    case setRepeat(Bool)
    case seek(seconds: Double)

    var title: String {
        switch self {
        case .play: return "Play"
        case .pause: return "Pause"
        case .toggle: return "Play/Pause"
        case .next: return "Next Track"
        case .previous: return "Previous Track"
        case .playItem: return "Play Item"
        case .setVolume(let v): return "Volume \(v)%"
        case .fade(let v, let s, let pause, _):
            return pause && v == 0 ? "Fade Out (\(MusicFade.secondsText(s)))" : "Fade to \(v)% (\(MusicFade.secondsText(s)))"
        case .fadeIn(let v, let s): return "Fade In to \(v)% (\(MusicFade.secondsText(s)))"
        case .setShuffle(let on): return on ? "Shuffle On" : "Shuffle Off"
        case .setRepeat(let on): return on ? "Repeat On" : "Repeat Off"
        case .seek(let s): return "Seek to \(MusicFade.clock(s))"
        }
    }
}

/// A music command as saved in an automation node or a Button tile action.
struct MusicActionConfig: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case play, pause, toggle, next, previous
        case playItem
        case setVolume
        case fadeOut
        case fadeIn
        case fadeTo
        case shuffleOn, shuffleOff
        case repeatOn, repeatOff

        var id: String { rawValue }

        var title: String {
            switch self {
            case .play: return "Play"
            case .pause: return "Pause"
            case .toggle: return "Play/Pause"
            case .next: return "Next Track"
            case .previous: return "Previous Track"
            case .playItem: return "Play Playlist, Album or Track"
            case .setVolume: return "Set Volume"
            case .fadeOut: return "Fade Out and Pause"
            case .fadeIn: return "Play and Fade In"
            case .fadeTo: return "Fade to Volume"
            case .shuffleOn: return "Shuffle On"
            case .shuffleOff: return "Shuffle Off"
            case .repeatOn: return "Repeat On"
            case .repeatOff: return "Repeat Off"
            }
        }

        var needsVolume: Bool { self == .setVolume || self == .fadeIn || self == .fadeTo }
        var needsSeconds: Bool { self == .fadeOut || self == .fadeIn || self == .fadeTo }
    }

    var app: MusicPlayerApp = .spotify
    var kind: Kind = .toggle
    /// For `.playItem`: a `spotify:` URI or an `open.spotify.com` link, or for Apple Music
    /// an `applemusic:playlist:` URI.
    var item: String = ""
    /// Target volume, 0–100.
    var volume: Int = 70
    var seconds: Double = 5
    /// For `.fadeOut`: put the volume back after pausing.
    var restoreVolume: Bool = true

    static let maxSeconds: Double = 120

    init(app: MusicPlayerApp = .spotify, kind: Kind = .toggle, item: String = "", volume: Int = 70,
         seconds: Double = 5, restoreVolume: Bool = true) {
        self.app = app
        self.kind = kind
        self.item = item
        self.volume = volume
        self.seconds = seconds
        self.restoreVolume = restoreVolume
        clamp()
    }

    private enum CodingKeys: String, CodingKey { case app, kind, item, volume, seconds, restoreVolume }

    /// Every field is optional so an action saved by another version still loads.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = (try? c.decodeIfPresent(String.self, forKey: .app)).flatMap { $0.flatMap(MusicPlayerApp.init(rawValue:)) } ?? .spotify
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)).flatMap { $0.flatMap(Kind.init(rawValue:)) } ?? .toggle
        item = (try? c.decodeIfPresent(String.self, forKey: .item)) ?? ""
        volume = (try? c.decodeIfPresent(Int.self, forKey: .volume)) ?? 70
        seconds = (try? c.decodeIfPresent(Double.self, forKey: .seconds)) ?? 5
        restoreVolume = (try? c.decodeIfPresent(Bool.self, forKey: .restoreVolume)) ?? true
        clamp()
    }

    mutating func clamp() {
        volume = min(max(volume, 0), 100)
        if !seconds.isFinite { seconds = 5 }
        seconds = min(max(seconds, 0), Self.maxSeconds)
    }

    /// The command to send, or why it can't be sent.
    var command: Result<MusicPlayerCommand, MusicPlayerError> {
        switch kind {
        case .play: return .success(.play)
        case .pause: return .success(.pause)
        case .toggle: return .success(.toggle)
        case .next: return .success(.next)
        case .previous: return .success(.previous)
        case .playItem:
            let uri = app == .appleMusic ? AppleMusicURI.normalize(item) : SpotifyURI.normalize(item)
            guard let uri else {
                return .failure(item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .noItem : .badItem)
            }
            return .success(.playItem(uri: uri))
        case .setVolume: return .success(.setVolume(volume))
        case .fadeOut: return .success(.fade(to: 0, seconds: seconds, pauseAtEnd: true, restoreVolume: restoreVolume))
        case .fadeIn: return .success(.fadeIn(to: volume, seconds: seconds))
        case .fadeTo: return .success(.fade(to: volume, seconds: seconds, pauseAtEnd: false, restoreVolume: false))
        case .shuffleOn: return .success(.setShuffle(true))
        case .shuffleOff: return .success(.setShuffle(false))
        case .repeatOn: return .success(.setRepeat(true))
        case .repeatOff: return .success(.setRepeat(false))
        }
    }

    /// Short label for a Button tile or an action list.
    var summary: String {
        switch kind {
        case .playItem:
            let kindName = app == .appleMusic ? "playlist" : (SpotifyURI.normalize(item).flatMap(SpotifyURI.kindName) ?? "item")
            return "\(app.title): Play \(kindName)"
        case .setVolume: return "\(app.title): Volume \(volume)%"
        case .fadeOut: return "\(app.title): Fade Out (\(MusicFade.secondsText(seconds)))"
        case .fadeIn: return "\(app.title): Fade In to \(volume)%"
        case .fadeTo: return "\(app.title): Fade to \(volume)%"
        default: return "\(app.title): \(kind.title)"
        }
    }
}

nonisolated enum MusicPlayerError: Error, Equatable, LocalizedError {
    case unsupportedDevice
    case notInstalled(MusicPlayerApp)
    case notRunning(MusicPlayerApp)
    case permissionDenied(MusicPlayerApp)
    case noItem
    case badItem
    case scriptFailed(String)
    /// Spotify account: no client ID, never signed in, or the sign-in ran out.
    case signedOut
    /// Spotify account: the device isn't signed in to Spotify. "" when no device is chosen
    /// and none is active.
    case deviceOffline(String)
    case premiumRequired
    /// Spotify asked Relay to wait this many seconds.
    case rateLimited(Int)
    /// Spotify account: the sign-in predates a permission Relay now asks for (reading
    /// playlists), so Relay has to be signed in again.
    case missingPermission
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedDevice:
            return "Music control runs on a Mac with the music app installed."
        case .notInstalled(let app):
            return "\(app.title) isn\u{2019}t installed on this Mac."
        case .notRunning(let app):
            return "\(app.title) isn\u{2019}t open."
        case .permissionDenied(let app):
            return "Relay isn\u{2019}t allowed to control \(app.title). Turn it on in System Settings \u{203A} Privacy & Security \u{203A} Automation."
        case .noItem:
            return "Choose a playlist, or paste a Spotify link, to play."
        case .badItem:
            return "That isn\u{2019}t a Spotify link or URI."
        case .scriptFailed(let message):
            return message
        case .signedOut:
            return "Relay isn\u{2019}t signed in to Spotify. Sign in under Settings \u{203A} Music."
        case .deviceOffline(let name):
            return name.isEmpty
                ? "No computer is playing Spotify on this account. Open Spotify on the music computer."
                : "\(name) isn\u{2019}t available. Open Spotify on it, signed in to this account."
        case .premiumRequired:
            return "Spotify only lets Relay control playback for Premium accounts."
        case .missingPermission:
            return "Sign in to Spotify again in Settings \u{203A} Music so Relay can read your playlists."
        case .rateLimited(let seconds):
            return "Spotify asked Relay to slow down. Try again in \(seconds) s."
        case .requestFailed(let message):
            return message
        }
    }
}

// MARK: - Apple Music playlists

/// `applemusic:playlist:<persistent ID>`: an Apple Music playlist on this Mac, by the
/// 16-digit hex ID the Music app gives it (it stays the same when the playlist is renamed).
nonisolated enum AppleMusicURI {
    static let prefix = "applemusic:playlist:"

    static func playlist(persistentID: String) -> String { prefix + persistentID.uppercased() }

    /// The URI with its ID upper-cased, or nil if it isn't one. Only hex IDs pass, so the ID
    /// is safe to put inside an AppleScript string.
    static func normalize(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased().hasPrefix(prefix) else { return nil }
        let id = String(text.dropFirst(prefix.count))
        guard (8...32).contains(id.count), id.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }) else { return nil }
        return playlist(persistentID: id)
    }

    static func persistentID(_ uri: String) -> String? {
        normalize(uri).map { String($0.dropFirst(prefix.count)) }
    }
}

// MARK: - Spotify links and URIs

nonisolated enum SpotifyURI {
    /// Item types Relay will ask Spotify to play.
    static let playableKinds: Set<String> = ["track", "album", "playlist", "artist", "show", "episode"]

    /// A `spotify:<kind>:<id>` URI from a URI or an `open.spotify.com` link (with or without
    /// a locale segment like `intl-de` or a `?si=` query), or nil if it isn't one. Only
    /// base-62 ids pass, so the result is safe to put inside an AppleScript string.
    static func normalize(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        var parts: [String]
        if text.lowercased().hasPrefix("spotify:") {
            parts = text.split(separator: ":").map(String.init)
            guard parts.count >= 3 else { return nil }
            parts.removeFirst()
            // Old playlist URIs: spotify:user:<name>:playlist:<id>
            if parts.count == 4, parts[0].lowercased() == "user", parts[2].lowercased() == "playlist" {
                parts = ["playlist", parts[3]]
            }
        } else if let url = URL(string: text.hasPrefix("http") ? text : "https://" + text),
                  let host = url.host?.lowercased(), host == "open.spotify.com" || host == "play.spotify.com" {
            parts = url.pathComponents.filter { $0 != "/" }
            if let first = parts.first, first.lowercased().hasPrefix("intl-") { parts.removeFirst() }
            if parts.count == 4, parts[0].lowercased() == "user", parts[2].lowercased() == "playlist" {
                parts = ["playlist", parts[3]]
            }
        } else {
            return nil
        }

        guard parts.count == 2 else { return nil }
        let kind = parts[0].lowercased()
        let id = parts[1]
        guard playableKinds.contains(kind), isBase62(id), (10...40).contains(id.count) else { return nil }
        return "spotify:\(kind):\(id)"
    }

    /// "playlist", "album"… for a normalized URI.
    static func kindName(_ uri: String) -> String? {
        let parts = uri.split(separator: ":")
        return parts.count == 3 ? String(parts[1]) : nil
    }

    /// `track/<id>` for an `open.spotify.com` link, from a URI or a bare track id.
    static func webPath(for idOrURI: String) -> String? {
        if let uri = normalize(idOrURI), let kind = kindName(uri) {
            return "\(kind)/\(uri.split(separator: ":")[2])"
        }
        return nil
    }

    private static func isBase62(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
    }
}

/// A playlist of the signed-in Spotify account or of Apple Music on this Mac, for pickers and
/// the tile's Playlists menu.
nonisolated struct MusicPlaylist: Equatable, Identifiable, Hashable {
    /// `spotify:playlist:…` or `applemusic:playlist:…`
    var uri: String
    var name: String
    var ownerName: String
    var imageURL: URL?

    var id: String { uri }
}

// MARK: - Backends

/// One way of reaching a player. The hub owns the state, monitoring and fades; a backend
/// only reads and sends.
protocol MusicPlayerBackend: AnyObject, Sendable {
    /// How often to read the player while watching it.
    var pollInterval: TimeInterval { get }
    /// Time between volume steps in a fade.
    var fadeStepInterval: Double { get }
    /// Whether the regular read should run in this state (other cues cover the rest).
    func shouldPoll(_ snapshot: MusicPlayerSnapshot) -> Bool
    func readSnapshot(previous: MusicPlayerSnapshot) async -> MusicPlayerSnapshot
    func readVolume() async -> Result<Int, MusicPlayerError>
    func send(_ command: MusicPlayerCommand) async -> Result<Void, MusicPlayerError>
    /// Why a command can't be sent now. May ask macOS for permission.
    func readinessProblem() async -> MusicPlayerError?
    /// A problem known at once from the last read, for a Button tile press.
    func immediateProblem(_ snapshot: MusicPlayerSnapshot) -> MusicPlayerError?
    /// The player's playlists, from the player when the kept list is old or `fresh`.
    func listPlaylists(fresh: Bool) async -> Result<[MusicPlaylist], MusicPlayerError>
}

extension MusicPlayerBackend {
    func listPlaylists(fresh: Bool) async -> Result<[MusicPlaylist], MusicPlayerError> { .success([]) }
}

// MARK: - Fades

nonisolated enum MusicFade {
    /// Time between volume steps. Spotify takes a volume change in a few milliseconds.
    static let stepInterval: Double = 0.1

    /// The volumes to set, one per step, ending on `target`. Repeated values are dropped, so
    /// a small change over a long time sends only the steps that change anything (and the
    /// last one can come before `seconds`).
    static func steps(from start: Int, to target: Int, seconds: Double, interval: Double = stepInterval) -> [(delay: Double, volume: Int)] {
        let start = min(max(start, 0), 100)
        let target = min(max(target, 0), 100)
        guard seconds > 0, interval > 0, start != target else { return [(0, target)] }
        let count = max(1, Int((seconds / interval).rounded()))
        var result: [(Double, Int)] = []
        var last = start
        for i in 1...count {
            let fraction = Double(i) / Double(count)
            let value = Int((Double(start) + Double(target - start) * fraction).rounded())
            if value != last {
                result.append((Double(i) * interval, value))
                last = value
            }
        }
        if result.last?.1 != target { result.append((Double(count) * interval, target)) }
        return result
    }

    static func secondsText(_ seconds: Double) -> String {
        seconds == seconds.rounded() ? "\(Int(seconds)) s" : String(format: "%.1f s", seconds)
    }

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

extension Notification.Name {
    /// Posted on the main thread when the music player changes in a way automations care
    /// about. userInfo: "event" (`MusicPlayerEvent.rawValue`), "app", "summary".
    static let relayMusicPlayerEvent = Notification.Name("relay.musicPlayer.event")
}

// MARK: - Trigger

/// Settings for the Music Player automation trigger: which player event fires it.
struct MusicPlayerTriggerConfig: Codable, Equatable {
    var app: MusicPlayerApp = .spotify
    var event: MusicPlayerEvent = .trackChanged
    /// Least time between two fires, so a burst of changes (skipping through tracks) fires once.
    var cooldownSeconds: Double = 1

    init(app: MusicPlayerApp = .spotify, event: MusicPlayerEvent = .trackChanged, cooldownSeconds: Double = 1) {
        self.app = app
        self.event = event
        self.cooldownSeconds = cooldownSeconds
    }

    private enum CodingKeys: String, CodingKey { case app, event, cooldownSeconds }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = (try? c.decodeIfPresent(String.self, forKey: .app)).flatMap { $0.flatMap(MusicPlayerApp.init(rawValue:)) } ?? .spotify
        event = (try? c.decodeIfPresent(String.self, forKey: .event)).flatMap { $0.flatMap(MusicPlayerEvent.init(rawValue:)) } ?? .trackChanged
        let cooldown = (try? c.decodeIfPresent(Double.self, forKey: .cooldownSeconds)) ?? 1
        cooldownSeconds = cooldown.isFinite ? min(max(cooldown, 0), 60) : 1
    }
}
