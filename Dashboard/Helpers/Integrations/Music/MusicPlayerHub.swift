import Foundation
import Combine
#if os(macOS)
import AppKit
#endif

// MARK: - Music player hub

/// Keeps track of one player and sends it commands, for the Music Player tile, the Music
/// automation node, Button tile actions and the Music trigger. There is one hub per
/// `MusicPlayerApp`: Spotify on this Mac (`shared`), Apple Music on this Mac (`appleMusic`)
/// and Spotify on the signed-in account's devices (`account`).
///
/// An app on this Mac: Relay only reads the player after macOS has said it may control it,
/// so opening a dashboard never pops the Automation prompt by itself: the prompt appears when
/// someone presses a control or "Allow Control". Both apps announce each play, pause and track
/// change (`com.spotify.client.PlaybackStateChanged`, `com.apple.Music.playerInfo`), which
/// Relay uses as its cue to read the player; a slow poll catches volume changes made in the
/// app itself.
///
/// Spotify account: read every few seconds through the Web API while something watches it.
@MainActor
final class MusicPlayerHub: ObservableObject {
    static let shared = MusicPlayerHub(app: .spotify)
    static let account = MusicPlayerHub(app: .spotifyAccount)
    static let appleMusic = MusicPlayerHub(app: .appleMusic)

    static func hub(for app: MusicPlayerApp) -> MusicPlayerHub {
        switch app {
        case .spotify: return shared
        case .spotifyAccount: return account
        case .appleMusic: return appleMusic
        }
    }

    static var all: [MusicPlayerHub] { [shared, appleMusic, account] }

    @Published private(set) var snapshot = MusicPlayerSnapshot()
    /// True while a fade is running.
    @Published private(set) var isFading = false
    /// The last command that failed, for the tile to show.
    @Published private(set) var lastError: String?
    /// Spotify account or Apple Music: the playlists, once loaded.
    @Published private(set) var playlists: [MusicPlaylist] = []
    /// Why the playlists couldn't be read, if they couldn't.
    @Published private(set) var playlistProblem: String?
    @Published private(set) var isLoadingPlaylists = false

    let app: MusicPlayerApp
    /// Nil where this player can't be reached (an app on this Mac, on an iPad) and in previews.
    private let backend: MusicPlayerBackend?

    /// Whether a tile, trigger or command has started watching the player.
    private(set) var isMonitoring = false
    private var pollTimer: Timer?
    private var fadeTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshAgain = false
    private var observers: [NSObjectProtocol] = []

    private init(app: MusicPlayerApp) {
        self.app = app
        switch app {
        case .spotify, .appleMusic:
            #if os(macOS)
            backend = MacMusicScriptingBridge(app: app)
            #else
            backend = nil
            #endif
        case .spotifyAccount:
            backend = SpotifyAccountBackend.shared
            snapshot.availability = .signedOut
        }
        if backend == nil { snapshot.availability = .unsupported }
    }

    /// A hub that shows `snapshot` and never reads or controls the player: for SwiftUI
    /// previews and rendering tests.
    init(previewSnapshot: MusicPlayerSnapshot, app: MusicPlayerApp = .spotify) {
        self.app = app
        backend = nil
        snapshot = previewSnapshot
        isMonitoring = true
    }

    // MARK: Monitoring

    /// Start watching the player. Safe to call often (each tile and trigger calls it).
    func startMonitoring() {
        guard !isMonitoring, let backend else { return }
        isMonitoring = true
        #if os(macOS)
        if let bridge = backend as? MacMusicScriptingBridge {
            let workspace = NSWorkspace.shared.notificationCenter
            let bundleID = app.bundleIdentifier
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    let launched = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    guard launched?.bundleIdentifier == bundleID else { return }
                    Task { @MainActor in self?.refresh() }
                })
            }
            observers.append(DistributedNotificationCenter.default().addObserver(
                forName: bridge.changeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        #endif
        let timer = Timer(timeInterval: backend.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let backend = self.backend else { return }
                guard backend.shouldPoll(self.snapshot), !self.isFading else { return }
                self.refresh()
            }
        }
        timer.tolerance = backend.pollInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        refresh()
    }

    /// Read the player now. Calls made while a read is running are folded into one more read.
    func refresh() {
        guard let backend else { return }
        if refreshTask != nil {
            refreshAgain = true
            return
        }
        refreshTask = Task { @MainActor in
            repeat {
                refreshAgain = false
                let next = await backend.readSnapshot(previous: snapshot)
                apply(next)
            } while refreshAgain
            refreshTask = nil
        }
    }

    private func apply(_ next: MusicPlayerSnapshot) {
        let events = MusicPlayerEvent.transitions(from: snapshot, to: next)
        if next != snapshot { snapshot = next }
        if next.availability == .ready { lastError = nil }
        for event in events {
            NotificationCenter.default.post(name: .relayMusicPlayerEvent, object: nil, userInfo: [
                "event": event.rawValue,
                "app": app.rawValue,
                "summary": event == .quit ? "" : (next.track?.summary ?? "")
            ])
        }
    }

    // MARK: Playlists (Spotify account, Apple Music)

    /// Read the player's playlists. Cheap to call often: the list is kept for a minute or two
    /// unless `force`.
    func loadPlaylists(force: Bool = false) {
        guard app.supportsPlaylists, let backend, !isLoadingPlaylists else { return }
        isLoadingPlaylists = true
        Task { @MainActor in
            defer { isLoadingPlaylists = false }
            switch await backend.listPlaylists(fresh: force) {
            case .success(let list):
                if list != playlists { playlists = list }
                playlistProblem = nil
            case .failure(let error):
                playlistProblem = error.errorDescription
            }
        }
    }

    /// Forget playlists read for another sign-in.
    func clearPlaylists() {
        playlists = []
        playlistProblem = nil
    }

    // MARK: Permission and app (an app on this Mac)

    /// Ask macOS whether Relay may control the app, showing the Automation prompt if it
    /// hasn't been answered. Needs the app open.
    func requestPermission() {
        #if os(macOS)
        guard let bridge = backend as? MacMusicScriptingBridge else { return }
        startMonitoring()
        Task { @MainActor in
            _ = await bridge.permission(ask: true)
            refresh()
            loadPlaylists(force: true)
        }
        #endif
    }

    /// Open the music app without playing anything.
    func openApp() {
        #if os(macOS)
        guard app.isOnThisMac else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) else {
            lastError = MusicPlayerError.notInstalled(app).errorDescription
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        #endif
    }

    // MARK: Commands

    /// Send a command. Returns a short description of what was done, or why it wasn't.
    /// `source` names who asked ("Automation", "Button", "Music tile"), for the log.
    @discardableResult
    func perform(_ command: MusicPlayerCommand, source: String) async -> Result<String, MusicPlayerError> {
        guard let backend else {
            lastError = MusicPlayerError.unsupportedDevice.errorDescription
            return .failure(.unsupportedDevice)
        }
        startMonitoring()
        if let problem = await backend.readinessProblem() {
            lastError = problem.errorDescription
            print("[Music] \(source): \(app.title) \(command.title) refused: \(problem.errorDescription ?? "")")
            return .failure(problem)
        }

        let result: Result<Void, MusicPlayerError>
        switch command {
        case .fade(let target, let seconds, let pauseAtEnd, let restore):
            result = await startFade(backend, to: target, seconds: seconds, pauseAtEnd: pauseAtEnd, restoreVolume: restore, fadeInFrom: nil)
        case .fadeIn(let target, let seconds):
            result = await startFade(backend, to: target, seconds: seconds, pauseAtEnd: false, restoreVolume: false, fadeInFrom: 0)
        default:
            // A direct volume or transport command takes over from a fade; skipping tracks
            // doesn't.
            switch command {
            case .next, .previous, .seek, .setShuffle, .setRepeat: break
            default: cancelFade()
            }
            result = await backend.send(command)
        }

        switch result {
        case .success:
            lastError = nil
            print("[Music] \(source): \(app.title) \(command.title)")
            refresh()
            return .success(command.title)
        case .failure(let error):
            lastError = error.errorDescription
            print("[Music] \(source): \(app.title) \(command.title) failed: \(error.errorDescription ?? "")")
            refresh()
            return .failure(error)
        }
    }

    /// A problem known without asking macOS, the app or Spotify: for callers that must answer
    /// at once (a Button tile press). Nil doesn't promise the command will work.
    var immediateProblem: MusicPlayerError? {
        guard let backend else { return .unsupportedDevice }
        startMonitoring()
        return backend.immediateProblem(snapshot)
    }

    /// Convenience for UI buttons: fire and forget, errors land in `lastError`.
    func send(_ command: MusicPlayerCommand, source: String) {
        Task { @MainActor in _ = await perform(command, source: source) }
    }

    func cancelFade() {
        fadeTask?.cancel()
        fadeTask = nil
        isFading = false
    }

    private func startFade(_ backend: MusicPlayerBackend, to target: Int, seconds: Double, pauseAtEnd: Bool, restoreVolume: Bool, fadeInFrom: Int?) async -> Result<Void, MusicPlayerError> {
        cancelFade()
        let start: Int
        if let fadeInFrom {
            if case .failure(let error) = await backend.send(.setVolume(fadeInFrom)) { return .failure(error) }
            if case .failure(let error) = await backend.send(.play) { return .failure(error) }
            start = fadeInFrom
        } else {
            switch await backend.readVolume() {
            case .success(let volume): start = volume
            case .failure(let error): return .failure(error)
            }
        }
        let steps = MusicFade.steps(from: start, to: target, seconds: seconds, interval: backend.fadeStepInterval)
        isFading = true
        fadeTask = Task { @MainActor [weak self] in
            let began = Date()
            for step in steps {
                let wait = step.delay - Date().timeIntervalSince(began)
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                if Task.isCancelled { return }
                _ = await backend.send(.setVolume(step.volume))
            }
            if Task.isCancelled { return }
            if pauseAtEnd {
                // The last change can come early (see `MusicFade.steps`); pause on time.
                let rest = seconds - Date().timeIntervalSince(began)
                if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
                if Task.isCancelled { return }
                _ = await backend.send(.pause)
                if restoreVolume && start != target {
                    // Give Spotify a moment to stop before the level comes back.
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    _ = await backend.send(.setVolume(start))
                }
            }
            self?.fadeFinished()
        }
        return .success(())
    }

    private func fadeFinished() {
        fadeTask = nil
        isFading = false
        refresh()
    }
}

// MARK: - Music apps over Apple Events (macOS)

#if os(macOS)
import Carbon

/// Runs a music app's AppleScript commands (Spotify's or the Music app's) on one background
/// queue, with short timeouts so a hung app can't stall Relay. Nothing here launches the
/// app: every script checks that it's running first, and the hub checks before sending.
final class MacMusicScriptingBridge: MusicPlayerBackend, @unchecked Sendable {
    enum Permission { case granted, denied, undetermined, notRunning }

    let app: MusicPlayerApp
    let pollInterval: TimeInterval = 2
    /// Both apps take a volume change in a few milliseconds.
    let fadeStepInterval: Double = MusicFade.stepInterval

    init(app: MusicPlayerApp) {
        precondition(app.isOnThisMac)
        self.app = app
        bundleID = app.bundleIdentifier
        queue = DispatchQueue(label: "app.relay.music.\(app.rawValue)", qos: .userInitiated)
    }

    /// The app's own "something changed" announcement, Relay's cue to read the player.
    var changeNotification: Notification.Name {
        switch app {
        case .appleMusic: return Notification.Name("com.apple.Music.playerInfo")
        default: return Notification.Name("com.spotify.client.PlaybackStateChanged")
        }
    }

    /// Reading needs the app open and Relay allowed; otherwise the launch and quit
    /// notifications are enough.
    func shouldPoll(_ snapshot: MusicPlayerSnapshot) -> Bool { snapshot.availability == .ready }

    /// Why a command can't go to the app now, asking for permission if it was never asked.
    func readinessProblem() async -> MusicPlayerError? {
        guard isInstalled else { return .notInstalled(app) }
        guard isRunning else { return .notRunning(app) }
        switch await permission(ask: true) {
        case .granted: return nil
        case .denied: return .permissionDenied(app)
        case .notRunning: return .notRunning(app)
        case .undetermined: return .permissionDenied(app)
        }
    }

    func immediateProblem(_ snapshot: MusicPlayerSnapshot) -> MusicPlayerError? {
        switch snapshot.availability {
        case .unsupported: return .unsupportedDevice
        case .notInstalled: return .notInstalled(app)
        // The hub may not have read the player yet; check the app itself.
        case .notRunning, .deviceOffline: return isRunning ? nil : .notRunning(app)
        case .permissionDenied: return .permissionDenied(app)
        case .needsPermission, .ready, .signedOut: return nil
        }
    }

    private let bundleID: String
    private let queue: DispatchQueue
    /// Compiled scripts by source text; used only on `queue`.
    private var compiled: [String: NSAppleScript] = [:]
    /// Apple Music: the artwork file for this track id, so it's read once per track.
    private var artwork: (trackID: String, url: URL?)?
    private var playlists: [MusicPlaylist] = []
    private var playlistsReadAt: Date = .distantPast

    var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Whether Relay may send Apple Events to the app. With `ask`, macOS shows its prompt if
    /// the user hasn't answered yet (the call waits for the answer).
    func permission(ask: Bool) async -> Permission {
        await withCheckedContinuation { continuation in
            queue.async { [bundleID] in
                let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
                guard let desc = target.aeDesc else { return continuation.resume(returning: .denied) }
                let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
                switch status {
                case noErr: continuation.resume(returning: .granted)
                case OSStatus(errAEEventNotPermitted): continuation.resume(returning: .denied)
                case OSStatus(procNotFound): continuation.resume(returning: .notRunning)
                default: continuation.resume(returning: .undetermined)
                }
            }
        }
    }

    // MARK: Reading

    /// Both scripts answer {"ok", state, volume, position, shuffle, repeat, track id, title,
    /// artist, album, duration, artwork URL, playlist id, playlist name}.
    static func stateScript(for app: MusicPlayerApp) -> String {
        switch app {
        case .appleMusic:
            return """
            if application id "com.apple.Music" is not running then return {"notRunning"}
            tell application id "com.apple.Music"
                with timeout of 3 seconds
                    set ps to (player state as string)
                    set vol to sound volume
                    set pos to 0
                    try
                        set pos to player position
                    end try
                    set sh to shuffle enabled
                    set rp to ((song repeat as string) is not "off")
                    set tid to ""
                    set tn to ""
                    set ta to ""
                    set tal to ""
                    set td to 0
                    set cpid to ""
                    set cpn to ""
                    try
                        set t to current track
                        set tid to persistent ID of t
                        set tn to name of t
                        set ta to artist of t
                        set tal to album of t
                        set td to duration of t
                    end try
                    try
                        set cp to current playlist
                        set cpid to persistent ID of cp
                        set cpn to name of cp
                    end try
                end timeout
            end tell
            return {"ok", ps, vol, pos, sh, rp, tid, tn, ta, tal, td, "", cpid, cpn}
            """
        default:
            return """
            if application id "com.spotify.client" is not running then return {"notRunning"}
            tell application id "com.spotify.client"
                with timeout of 3 seconds
                    set ps to (player state as string)
                    set vol to sound volume
                    set pos to player position
                    set sh to shuffling
                    set rp to repeating
                    set tid to ""
                    set tn to ""
                    set ta to ""
                    set tal to ""
                    set td to 0
                    set tu to ""
                    try
                        set t to current track
                        set tid to id of t
                        set tn to name of t
                        set ta to artist of t
                        set tal to album of t
                        set td to duration of t
                        set tu to artwork url of t
                    end try
                end timeout
            end tell
            return {"ok", ps, vol, pos, sh, rp, tid, tn, ta, tal, td, tu, "", ""}
            """
        }
    }

    /// The player as it is now. Reads nothing (and so can't prompt) until macOS has said
    /// Relay may control the app.
    func readSnapshot(previous: MusicPlayerSnapshot) async -> MusicPlayerSnapshot {
        guard isInstalled else { return Self.cleared(.notInstalled) }
        guard isRunning else { return Self.cleared(.notRunning) }
        switch await permission(ask: false) {
        case .granted: break
        case .denied: return Self.cleared(.permissionDenied)
        case .undetermined: return Self.cleared(.needsPermission)
        case .notRunning: return Self.cleared(.notRunning)
        }
        switch await run(Self.stateScript(for: app)) {
        case .failure(let error):
            if case .permissionDenied = error { return Self.cleared(.permissionDenied) }
            return previous
        case .success(let list):
            guard var next = Self.snapshot(from: list, app: app, previous: previous) else {
                return Self.cleared(.notRunning)
            }
            if app == .appleMusic, let track = next.track {
                next.track?.artworkURL = await appleMusicArtwork(for: track.id)
            }
            return next
        }
    }

    /// A snapshot from the state script's answer, or nil if the app wasn't running.
    static func snapshot(from list: NSAppleEventDescriptor, app: MusicPlayerApp, previous: MusicPlayerSnapshot, now: Date = Date()) -> MusicPlayerSnapshot? {
        guard list.numberOfItems >= 12, list.atIndex(1)?.stringValue == "ok" else { return nil }
        var next = previous
        next.availability = .ready
        next.playback = MusicPlaybackState(scriptValue: list.atIndex(2)?.stringValue ?? "")
        next.volume = Int(list.atIndex(3)?.int32Value ?? 0)
        next.position = list.atIndex(4)?.doubleValue ?? 0
        next.shuffling = list.atIndex(5)?.booleanValue ?? false
        next.repeating = list.atIndex(6)?.booleanValue ?? false
        let id = list.atIndex(7)?.stringValue ?? ""
        if id.isEmpty {
            next.track = nil
        } else {
            let raw = list.atIndex(11)?.doubleValue ?? 0
            next.track = MusicTrack(
                id: id,
                title: list.atIndex(8)?.stringValue ?? "",
                artist: list.atIndex(9)?.stringValue ?? "",
                album: list.atIndex(10)?.stringValue ?? "",
                duration: app == .spotify ? seconds(fromDuration: raw) : raw,
                artworkURL: (list.atIndex(12)?.stringValue).flatMap { $0.isEmpty ? nil : URL(string: $0) }
            )
        }
        let playlistID = list.numberOfItems >= 13 ? (list.atIndex(13)?.stringValue ?? "") : ""
        let playlistName = list.numberOfItems >= 14 ? (list.atIndex(14)?.stringValue ?? "") : ""
        next.contextURI = playlistID.isEmpty ? nil : AppleMusicURI.playlist(persistentID: playlistID)
        next.contextName = playlistName.isEmpty ? nil : playlistName
        next.readAt = now
        return next
    }

    /// Apple Music gives artwork as picture data, not a link: written once per track to a
    /// file in Caches the tile can show.
    private func appleMusicArtwork(for trackID: String) async -> URL? {
        if let artwork, artwork.trackID == trackID { return artwork.url }
        let script = """
        if application id "com.apple.Music" is not running then return ""
        tell application id "com.apple.Music"
            with timeout of 3 seconds
                try
                    return raw data of artwork 1 of current track
                end try
            end timeout
        end tell
        return ""
        """
        var url: URL?
        if case .success(let value) = await run(script), value.descriptorType != typeUnicodeText, !value.data.isEmpty {
            let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Relay/MusicArtwork", isDirectory: true)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("\(trackID.filter(\.isHexDigit)).artwork")
            if (try? value.data.write(to: file)) != nil { url = file }
        }
        artwork = (trackID, url)
        return url
    }

    func readVolume() async -> Result<Int, MusicPlayerError> {
        let script = """
        if application id "\(bundleID)" is not running then return -1
        tell application id "\(bundleID)"
            with timeout of 3 seconds
                return sound volume
            end timeout
        end tell
        """
        switch await run(script) {
        case .success(let value):
            let volume = Int(value.int32Value)
            return volume < 0 ? .failure(.notRunning(app)) : .success(volume)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Spotify's dictionary says seconds, but it reports milliseconds. Anything longer
    /// than ten hours is taken as milliseconds.
    static func seconds(fromDuration raw: Double) -> Double {
        raw > 36_000 ? raw / 1000 : raw
    }

    private static func cleared(_ availability: MusicPlayerSnapshot.Availability) -> MusicPlayerSnapshot {
        var next = MusicPlayerSnapshot()
        next.availability = availability
        return next
    }

    // MARK: Playlists (Apple Music)

    /// The Music app's own playlists (not folders or the library), kept for a minute.
    func listPlaylists(fresh: Bool) async -> Result<[MusicPlaylist], MusicPlayerError> {
        guard app == .appleMusic else { return .success([]) }
        if !fresh, Date().timeIntervalSince(playlistsReadAt) < 60 { return .success(playlists) }
        guard isRunning else { return .failure(.notRunning(app)) }
        switch await permission(ask: false) {
        case .granted: break
        case .notRunning: return .failure(.notRunning(app))
        default: return .failure(.permissionDenied(app))
        }
        let script = """
        if application id "com.apple.Music" is not running then return {"notRunning"}
        tell application id "com.apple.Music"
            with timeout of 10 seconds
                set ids to persistent ID of every user playlist whose special kind is none
                set ns to name of every user playlist whose special kind is none
            end timeout
        end tell
        return {"ok", ids, ns}
        """
        switch await run(script) {
        case .failure(let error):
            return .failure(error)
        case .success(let list):
            guard list.numberOfItems == 3, list.atIndex(1)?.stringValue == "ok",
                  let ids = list.atIndex(2), let names = list.atIndex(3) else {
                return .failure(.notRunning(app))
            }
            var result: [MusicPlaylist] = []
            let count = min(ids.numberOfItems, names.numberOfItems)
            if count > 0 {
                for i in 1...count {
                    guard let id = ids.atIndex(i)?.stringValue, let uri = AppleMusicURI.normalize(AppleMusicURI.prefix + id) else { continue }
                    result.append(MusicPlaylist(uri: uri, name: names.atIndex(i)?.stringValue ?? "", ownerName: "", imageURL: nil))
                }
            }
            playlists = result
            playlistsReadAt = Date()
            return .success(result)
        }
    }

    // MARK: Sending

    func send(_ command: MusicPlayerCommand) async -> Result<Void, MusicPlayerError> {
        guard let body = Self.scriptBody(for: command, app: app) else { return .failure(.badItem) }
        let script = """
        if application id "\(bundleID)" is not running then return "notRunning"
        tell application id "\(bundleID)"
            with timeout of 3 seconds
                \(body)
            end timeout
        end tell
        return "ok"
        """
        switch await run(script) {
        case .success(let value):
            return value.stringValue == "notRunning" ? .failure(.notRunning(app)) : .success(())
        case .failure(let error):
            return .failure(error)
        }
    }

    /// The AppleScript line for a command. Text that goes into the script is checked first:
    /// a URI must be a normalized `spotify:` URI (letters, digits and colons only) or, for
    /// Apple Music, a normalized `applemusic:playlist:` URI (hex ID).
    static func scriptBody(for command: MusicPlayerCommand, app: MusicPlayerApp = .spotify) -> String? {
        let music = app == .appleMusic
        switch command {
        case .play: return "play"
        case .pause: return "pause"
        case .toggle: return "playpause"
        case .next: return "next track"
        case .previous: return "previous track"
        case .playItem(let uri):
            if music {
                guard AppleMusicURI.normalize(uri) == uri, let id = AppleMusicURI.persistentID(uri) else { return nil }
                return "play (first user playlist whose persistent ID is \"\(id)\")"
            }
            guard SpotifyURI.normalize(uri) == uri else { return nil }
            return "play track \"\(uri)\""
        case .setVolume(let volume):
            return "set sound volume to \(min(max(volume, 0), 100))"
        case .setShuffle(let on):
            return music ? "set shuffle enabled to \(on)" : "set shuffling to \(on)"
        case .setRepeat(let on):
            return music ? "set song repeat to \(on ? "all" : "off")" : "set repeating to \(on)"
        case .seek(let seconds):
            return "set player position to \(max(0, seconds.isFinite ? seconds : 0))"
        case .fade, .fadeIn:
            return nil
        }
    }

    private func run(_ source: String) async -> Result<NSAppleEventDescriptor, MusicPlayerError> {
        let app = app
        return await withCheckedContinuation { continuation in
            queue.async { [self] in
                let script: NSAppleScript
                if let cached = compiled[source] {
                    script = cached
                } else {
                    guard let made = NSAppleScript(source: source) else {
                        return continuation.resume(returning: .failure(.scriptFailed("Couldn\u{2019}t build the \(app.title) command.")))
                    }
                    var compileError: NSDictionary?
                    if !made.compileAndReturnError(&compileError) {
                        let message = (compileError?[NSAppleScript.errorMessage] as? String) ?? "Couldn\u{2019}t build the \(app.title) command."
                        return continuation.resume(returning: .failure(.scriptFailed(message)))
                    }
                    compiled[source] = made
                    script = made
                }
                var error: NSDictionary?
                let result = script.executeAndReturnError(&error)
                if let error {
                    let number = (error[NSAppleScript.errorNumber] as? Int) ?? 0
                    if number == -1743 || number == -1744 {
                        return continuation.resume(returning: .failure(.permissionDenied(app)))
                    }
                    if number == -600 || number == -609 {
                        return continuation.resume(returning: .failure(.notRunning(app)))
                    }
                    if number == -1712 {
                        return continuation.resume(returning: .failure(.scriptFailed("\(app.title) didn\u{2019}t answer in time.")))
                    }
                    let message = (error[NSAppleScript.errorMessage] as? String) ?? "\(app.title) returned error \(number)."
                    return continuation.resume(returning: .failure(.scriptFailed(message)))
                }
                continuation.resume(returning: .success(result))
            }
        }
    }
}
#endif
