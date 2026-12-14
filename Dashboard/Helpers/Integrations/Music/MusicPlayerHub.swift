import Foundation
import Combine
#if os(macOS)
import AppKit
#endif

// MARK: - Music player hub

/// Keeps track of the music app on this Mac and sends it commands, for the Music Player
/// tile, the Music automation node, Button tile actions and the Music trigger.
///
/// Relay only reads the player after macOS has said it may control it, so opening a
/// dashboard never pops the Automation prompt by itself: the prompt appears when someone
/// presses a control or "Allow Control". Spotify announces each play, pause and track change
/// (`com.spotify.client.PlaybackStateChanged`), which Relay uses as its cue to read the
/// player; a slow poll catches volume changes made in Spotify itself.
@MainActor
final class MusicPlayerHub: ObservableObject {
    static let shared = MusicPlayerHub()

    @Published private(set) var snapshot = MusicPlayerSnapshot()
    /// True while a fade is running.
    @Published private(set) var isFading = false
    /// The last command that failed, for the tile to show.
    @Published private(set) var lastError: String?

    let app: MusicPlayerApp = .spotify

    /// How often to read the player while it's open and Relay may control it.
    static let pollInterval: TimeInterval = 2

    #if os(macOS)
    private let bridge = SpotifyScriptingBridge()
    #endif
    /// Whether a tile, trigger or command has started watching the player.
    private(set) var isMonitoring = false
    private var pollTimer: Timer?
    private var fadeTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshAgain = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        #if !os(macOS)
        snapshot.availability = .unsupported
        #endif
    }

    /// A hub that shows `snapshot` and never reads or controls the player: for SwiftUI
    /// previews and rendering tests.
    init(previewSnapshot: MusicPlayerSnapshot) {
        snapshot = previewSnapshot
        isMonitoring = true
    }

    // MARK: Monitoring

    /// Start watching the player. Safe to call often (each tile and trigger calls it).
    func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        #if os(macOS)
        let workspace = NSWorkspace.shared.notificationCenter
        let bundleID = app.bundleIdentifier
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { note in
                let launched = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard launched?.bundleIdentifier == bundleID else { return }
                Task { @MainActor in MusicPlayerHub.shared.refresh() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil, queue: .main
        ) { _ in
            Task { @MainActor in MusicPlayerHub.shared.refresh() }
        })
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { _ in
            Task { @MainActor in
                let hub = MusicPlayerHub.shared
                // Reading needs the app open and Relay allowed; otherwise the launch and
                // quit notifications are enough.
                guard hub.snapshot.availability == .ready, !hub.isFading else { return }
                hub.refresh()
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        #endif
        refresh()
    }

    /// Read the player now. Calls made while a read is running are folded into one more read.
    func refresh() {
        #if os(macOS)
        guard self === MusicPlayerHub.shared else { return }
        if refreshTask != nil {
            refreshAgain = true
            return
        }
        refreshTask = Task { @MainActor in
            repeat {
                refreshAgain = false
                let next = await bridge.readSnapshot(previous: snapshot)
                apply(next)
            } while refreshAgain
            refreshTask = nil
        }
        #endif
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

    // MARK: Permission and app

    /// Ask macOS whether Relay may control the app, showing the Automation prompt if it
    /// hasn't been answered. Needs the app open.
    func requestPermission() {
        #if os(macOS)
        startMonitoring()
        Task { @MainActor in
            _ = await bridge.permission(ask: true)
            refresh()
        }
        #endif
    }

    /// Open the music app without playing anything.
    func openApp() {
        #if os(macOS)
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier) else {
            lastError = MusicPlayerError.notInstalled(app).errorDescription
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            Task { @MainActor in MusicPlayerHub.shared.refresh() }
        }
        #endif
    }

    // MARK: Commands

    /// Send a command. Returns a short description of what was done, or why it wasn't.
    /// `source` names who asked ("Automation", "Button", "Music tile"), for the log.
    @discardableResult
    func perform(_ command: MusicPlayerCommand, source: String) async -> Result<String, MusicPlayerError> {
        guard self === MusicPlayerHub.shared else { return .failure(.unsupportedDevice) }
        startMonitoring()
        #if os(macOS)
        if let problem = await readinessProblem() {
            lastError = problem.errorDescription
            print("[Music] \(source): \(command.title) refused: \(problem.errorDescription ?? "")")
            return .failure(problem)
        }

        let result: Result<Void, MusicPlayerError>
        switch command {
        case .fade(let target, let seconds, let pauseAtEnd, let restore):
            result = await startFade(to: target, seconds: seconds, pauseAtEnd: pauseAtEnd, restoreVolume: restore, fadeInFrom: nil)
        case .fadeIn(let target, let seconds):
            result = await startFade(to: target, seconds: seconds, pauseAtEnd: false, restoreVolume: false, fadeInFrom: 0)
        default:
            // A direct volume or transport command takes over from a fade; skipping tracks
            // doesn't.
            switch command {
            case .next, .previous, .seek, .setShuffle, .setRepeat: break
            default: cancelFade()
            }
            result = await bridge.send(command)
        }

        switch result {
        case .success:
            lastError = nil
            print("[Music] \(source): \(command.title)")
            refresh()
            return .success(command.title)
        case .failure(let error):
            lastError = error.errorDescription
            print("[Music] \(source): \(command.title) failed: \(error.errorDescription ?? "")")
            refresh()
            return .failure(error)
        }
        #else
        lastError = MusicPlayerError.unsupportedDevice.errorDescription
        return .failure(.unsupportedDevice)
        #endif
    }

    /// A problem known without asking macOS or the app: for callers that must answer at
    /// once (a Button tile press). Nil doesn't promise the command will work.
    var immediateProblem: MusicPlayerError? {
        startMonitoring()
        switch snapshot.availability {
        case .unsupported: return .unsupportedDevice
        case .notInstalled: return .notInstalled(app)
        case .notRunning:
            #if os(macOS)
            // The hub may not have read the player yet; check the app itself.
            return bridge.isRunning ? nil : .notRunning(app)
            #else
            return .unsupportedDevice
            #endif
        case .permissionDenied: return .permissionDenied(app)
        case .needsPermission, .ready: return nil
        }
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

    #if os(macOS)
    /// Why a command can't go to the app now, asking for permission if it was never asked.
    private func readinessProblem() async -> MusicPlayerError? {
        guard bridge.isInstalled else { return .notInstalled(app) }
        guard bridge.isRunning else { return .notRunning(app) }
        switch await bridge.permission(ask: true) {
        case .granted: return nil
        case .denied: return .permissionDenied(app)
        case .notRunning: return .notRunning(app)
        case .undetermined: return .permissionDenied(app)
        }
    }

    private func startFade(to target: Int, seconds: Double, pauseAtEnd: Bool, restoreVolume: Bool, fadeInFrom: Int?) async -> Result<Void, MusicPlayerError> {
        cancelFade()
        let start: Int
        if let fadeInFrom {
            if case .failure(let error) = await bridge.send(.setVolume(fadeInFrom)) { return .failure(error) }
            if case .failure(let error) = await bridge.send(.play) { return .failure(error) }
            start = fadeInFrom
        } else {
            switch await bridge.readVolume() {
            case .success(let volume): start = volume
            case .failure(let error): return .failure(error)
            }
        }
        let steps = MusicFade.steps(from: start, to: target, seconds: seconds)
        isFading = true
        fadeTask = Task { @MainActor [bridge] in
            let began = Date()
            for step in steps {
                let wait = step.delay - Date().timeIntervalSince(began)
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                if Task.isCancelled { return }
                _ = await bridge.send(.setVolume(step.volume))
            }
            if Task.isCancelled { return }
            if pauseAtEnd {
                // The last change can come early (see `MusicFade.steps`); pause on time.
                let rest = seconds - Date().timeIntervalSince(began)
                if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1_000_000_000)) }
                if Task.isCancelled { return }
                _ = await bridge.send(.pause)
                if restoreVolume && start != target {
                    // Give Spotify a moment to stop before the level comes back.
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    _ = await bridge.send(.setVolume(start))
                }
            }
            MusicPlayerHub.shared.fadeFinished()
        }
        return .success(())
    }

    private func fadeFinished() {
        fadeTask = nil
        isFading = false
        refresh()
    }
    #endif
}

// MARK: - Spotify over Apple Events (macOS)

#if os(macOS)
import Carbon

/// Runs Spotify's AppleScript commands on one background queue, with short timeouts so a
/// hung Spotify can't stall Relay. Nothing here launches Spotify: every script checks that
/// it's running first, and the hub checks before sending.
final class SpotifyScriptingBridge: @unchecked Sendable {
    enum Permission { case granted, denied, undetermined, notRunning }

    private let bundleID = MusicPlayerApp.spotify.bundleIdentifier
    private let queue = DispatchQueue(label: "app.relay.music.spotify", qos: .userInitiated)
    /// Compiled scripts by source text; used only on `queue`.
    private var compiled: [String: NSAppleScript] = [:]

    var isInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Whether Relay may send Apple Events to Spotify. With `ask`, macOS shows its prompt if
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

    private static let stateScript = """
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
    return {"ok", ps, vol, pos, sh, rp, tid, tn, ta, tal, td, tu}
    """

    /// The player as it is now. Reads nothing (and so can't prompt) until macOS has said
    /// Relay may control Spotify.
    func readSnapshot(previous: MusicPlayerSnapshot) async -> MusicPlayerSnapshot {
        var next = previous
        guard isInstalled else { return Self.cleared(previous, .notInstalled) }
        guard isRunning else { return Self.cleared(previous, .notRunning) }
        switch await permission(ask: false) {
        case .granted: break
        case .denied: return Self.cleared(previous, .permissionDenied)
        case .undetermined: return Self.cleared(previous, .needsPermission)
        case .notRunning: return Self.cleared(previous, .notRunning)
        }
        switch await run(Self.stateScript) {
        case .failure(let error):
            if case .permissionDenied = error { return Self.cleared(previous, .permissionDenied) }
            return previous
        case .success(let list):
            guard list.numberOfItems >= 1, list.atIndex(1)?.stringValue == "ok", list.numberOfItems >= 12 else {
                return Self.cleared(previous, .notRunning)
            }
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
                next.track = MusicTrack(
                    id: id,
                    title: list.atIndex(8)?.stringValue ?? "",
                    artist: list.atIndex(9)?.stringValue ?? "",
                    album: list.atIndex(10)?.stringValue ?? "",
                    duration: Self.seconds(fromDuration: list.atIndex(11)?.doubleValue ?? 0),
                    artworkURL: (list.atIndex(12)?.stringValue).flatMap { $0.isEmpty ? nil : URL(string: $0) }
                )
            }
            next.readAt = Date()
            return next
        }
    }

    func readVolume() async -> Result<Int, MusicPlayerError> {
        let script = """
        if application id "com.spotify.client" is not running then return -1
        tell application id "com.spotify.client"
            with timeout of 3 seconds
                return sound volume
            end timeout
        end tell
        """
        switch await run(script) {
        case .success(let value):
            let volume = Int(value.int32Value)
            return volume < 0 ? .failure(.notRunning(.spotify)) : .success(volume)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// Spotify's dictionary says seconds, but it reports milliseconds. Anything longer
    /// than ten hours is taken as milliseconds.
    static func seconds(fromDuration raw: Double) -> Double {
        raw > 36_000 ? raw / 1000 : raw
    }

    private static func cleared(_ previous: MusicPlayerSnapshot, _ availability: MusicPlayerSnapshot.Availability) -> MusicPlayerSnapshot {
        var next = MusicPlayerSnapshot()
        next.availability = availability
        return next
    }

    // MARK: Sending

    func send(_ command: MusicPlayerCommand) async -> Result<Void, MusicPlayerError> {
        guard let body = Self.scriptBody(for: command) else { return .failure(.badItem) }
        let script = """
        if application id "com.spotify.client" is not running then return "notRunning"
        tell application id "com.spotify.client"
            with timeout of 3 seconds
                \(body)
            end timeout
        end tell
        return "ok"
        """
        switch await run(script) {
        case .success(let value):
            return value.stringValue == "notRunning" ? .failure(.notRunning(.spotify)) : .success(())
        case .failure(let error):
            return .failure(error)
        }
    }

    /// The AppleScript line for a command. Text that goes into the script is checked first:
    /// a URI must be a normalized `spotify:` URI (letters, digits and colons only).
    static func scriptBody(for command: MusicPlayerCommand) -> String? {
        switch command {
        case .play: return "play"
        case .pause: return "pause"
        case .toggle: return "playpause"
        case .next: return "next track"
        case .previous: return "previous track"
        case .playItem(let uri):
            guard SpotifyURI.normalize(uri) == uri else { return nil }
            return "play track \"\(uri)\""
        case .setVolume(let volume):
            return "set sound volume to \(min(max(volume, 0), 100))"
        case .setShuffle(let on):
            return "set shuffling to \(on)"
        case .setRepeat(let on):
            return "set repeating to \(on)"
        case .seek(let seconds):
            return "set player position to \(max(0, seconds.isFinite ? seconds : 0))"
        case .fade, .fadeIn:
            return nil
        }
    }

    private func run(_ source: String) async -> Result<NSAppleEventDescriptor, MusicPlayerError> {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                let script: NSAppleScript
                if let cached = compiled[source] {
                    script = cached
                } else {
                    guard let made = NSAppleScript(source: source) else {
                        return continuation.resume(returning: .failure(.scriptFailed("Couldn\u{2019}t build the Spotify command.")))
                    }
                    var compileError: NSDictionary?
                    if !made.compileAndReturnError(&compileError) {
                        let message = (compileError?[NSAppleScript.errorMessage] as? String) ?? "Couldn\u{2019}t build the Spotify command."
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
                        return continuation.resume(returning: .failure(.permissionDenied(.spotify)))
                    }
                    if number == -600 || number == -609 {
                        return continuation.resume(returning: .failure(.notRunning(.spotify)))
                    }
                    if number == -1712 {
                        return continuation.resume(returning: .failure(.scriptFailed("Spotify didn\u{2019}t answer in time.")))
                    }
                    let message = (error[NSAppleScript.errorMessage] as? String) ?? "Spotify returned error \(number)."
                    return continuation.resume(returning: .failure(.scriptFailed(message)))
                }
                continuation.resume(returning: .success(result))
            }
        }
    }
}
#endif
