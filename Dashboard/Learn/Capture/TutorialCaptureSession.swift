//
//  TutorialCaptureSession.swift
//  Relay
//
//  Plays scripted storyboards on a sample dashboard and records each one as a lesson clip.
//  DEBUG builds on macOS only. Launch with:
//    -RelayTutorialCapture <all | lesson-id[,lesson-id…]> -RelayTutorialCaptureOut <folder>
//  Tools/TutorialCapture/capture-tutorial-media.sh does this in a throwaway copy of the app.
//

import SwiftUI

#if os(macOS) && DEBUG
import AppKit

/// Commands the capture director sends to `DashboardRootView` for set-up no control makes.
enum TutorialCaptureCommand {
    /// Replaces the document with sample tabs (a new, unsaved dashboard), at 100% zoom with the
    /// canvas origin `pan` points from the window's top-left.
    case loadDemo([DashboardTab], pan: CGSize = .zero)
    /// Asks the root view to publish each tile's frame (in the tutorial root's space) to the stage.
    case reportTileFrames
}

extension Notification.Name {
    static let tutorialCaptureCommand = Notification.Name("Relay.TutorialCaptureCommand")
}

/// Geometry the root view reports to the capture director.
@MainActor
final class TutorialCaptureStage {
    static let shared = TutorialCaptureStage()

    /// Whether this launch is a capture run.
    let isActive: Bool = ProcessInfo.processInfo.arguments.contains("-RelayTutorialCapture")

    var anchors: [String: CGRect] = [:]
    /// Every anchor's frame in its own window's content space (top-left origin), including
    /// anchors in sheets, which the root view's preference never sees.
    var windowAnchors: [String: CGRect] = [:]
    var tileFrames: [UUID: CGRect] = [:]
    /// Where the tutorial root's top-left sits in SwiftUI's global (window content) space.
    var rootOriginInGlobal: CGPoint = .zero
}

/// Reports where the tutorial root sits in the window, so anchor frames can be turned into
/// window positions. Draws nothing: the recorder paints the pointer over the finished frame.
struct TutorialCaptureRootReader: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onChange(of: proxy.frame(in: .global).origin, initial: true) { _, origin in
                    TutorialCaptureStage.shared.rootOriginInGlobal = origin
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What the pointer can aim at.
enum TutorialCaptureTarget {
    /// The centre of a `.tutorialAnchor(_:)`, nudged by `offset`.
    case anchor(String, offset: CGPoint = .zero)
    /// A unit point inside an anchor, e.g. (0.5, 0.2) is the middle near the top.
    case anchorUnit(String, CGPoint)
    /// A unit point inside a tile.
    case tile(UUID, unit: CGPoint = CGPoint(x: 0.5, y: 0.5))
    /// A unit point inside an anchor in the sheet over the window.
    case sheetAnchor(String, unit: CGPoint = CGPoint(x: 0.5, y: 0.5))
    /// The `index`th AppKit view of a class (top to bottom), in the front-most of the window and
    /// its sheets that has one. SwiftUI text fields, search fields and segmented pickers are
    /// AppKit views underneath.
    case view(AnyClass, index: Int = 0, unit: CGPoint = CGPoint(x: 0.5, y: 0.5))
    /// A point in window content coordinates (top-left origin).
    case point(CGPoint)
    /// `base` moved by `offset` points.
    indirect case offset(TutorialCaptureTarget, CGPoint)
}

@MainActor
final class TutorialCaptureSession {
    static let shared = TutorialCaptureSession()

    /// Window content size while recording. Clips are this many pixels (1x), which is 2x the
    /// size the lesson pane shows them at.
    static let contentSize = CGSize(width: 1280, height: 800)

    private var started = false
    private weak var window: NSWindow?
    /// The dashboard window. `window` points elsewhere while a storyboard records another
    /// window (Variables).
    private weak var mainWindow: NSWindow?
    private var recorder: TutorialWindowRecorder?
    private let stage = TutorialCaptureStage.shared

    // Pointer, in window content coordinates (top-left origin). Drawn by the recorder.
    private var pointer: CGPoint?
    private var isPressed = false
    private var lastClickTime: CFTimeInterval = -10

    private var lessonFilter: String {
        argument(after: "-RelayTutorialCapture") ?? "all"
    }

    private var outputDirectory: URL {
        if let path = argument(after: "-RelayTutorialCaptureOut") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("RelayTutorialCapture", isDirectory: true)
    }

    /// Called when the dashboard window appears. Starts the run once, on capture launches only.
    func attach(window: NSWindow) {
        guard stage.isActive, !started else { return }
        started = true
        self.window = window
        self.mainWindow = window
        Task { await run() }
    }

    private func run() async {
        guard let window else { return }
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        log("Capture run: \(lessonFilter) → \(outputDirectory.path)")

        // Settle launch UI (Home, What's New) before resizing, then give layout a moment.
        await wait(1.5)
        post(.dismissHomeRequested)
        await wait(0.6)
        window.setContentSize(Self.contentSize)
        window.center()
        // Real clicks need a key window: in an inactive one the first press only activates it.
        // The capture copy comes to the front for the length of the run.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        await wait(0.8)

        // "all", one id, or several separated by commas.
        let wanted = Set(lessonFilter.split(separator: ",").map(String.init))
        let storyboards = lessonFilter == "all"
            ? TutorialStoryboards.all
            : (TutorialStoryboards.all + TutorialStoryboards.probes).filter { wanted.contains($0.id) }
        if storyboards.isEmpty { log("No storyboard named \(lessonFilter)") }
        for storyboard in storyboards {
            log("Recording \(storyboard.id)")
            await storyboard.prepare(self)
            await wait(0.8)
            await record(storyboard)
            await storyboard.cleanUp(self)
            await wait(0.5)
        }
        log("Capture run finished")
        exit(0)
    }

    private func record(_ storyboard: TutorialStoryboard) async {
        guard let window else { return }
        let movieURL = outputDirectory.appendingPathComponent("learn-\(storyboard.id).mp4")
        let posterURL = outputDirectory.appendingPathComponent("learn-\(storyboard.id)-poster.jpg")
        let recorder = TutorialWindowRecorder(window: window, outputURL: movieURL, pixelSize: Self.contentSize)
        recorder.overlay = { [weak self] context, scale in
            MainActor.assumeIsolated { self?.drawPointer(in: context, scale: scale) }
        }
        self.recorder = recorder
        do {
            try recorder.start()
        } catch {
            log("Could not start recording \(storyboard.id): \(error)")
            return
        }
        await storyboard.perform(self)
        // Poster: the end state, without the pointer, held briefly so the loop ends on it.
        hidePointer()
        await wait(0.6)
        recorder.snapshot()?.writeJPEG(to: posterURL)
        await recorder.stop()
        let averageDraw = recorder.frameCount > 0 ? recorder.totalDrawTime / Double(recorder.frameCount) * 1000 : 0
        log("Wrote \(movieURL.lastPathComponent): \(recorder.frameCount) frames, \(recorder.droppedFrameCount) dropped, \(Int(averageDraw)) ms per frame")
        self.recorder = nil
    }

    // MARK: - Director API (used by storyboards)

    func wait(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    func post(_ name: Notification.Name, object: Any? = nil, userInfo: [AnyHashable: Any]? = nil) {
        NotificationCenter.default.post(name: name, object: object, userInfo: userInfo)
    }

    func command(_ command: TutorialCaptureCommand) {
        NotificationCenter.default.post(name: .tutorialCaptureCommand, object: command)
    }

    /// Where `target` is, in window content coordinates (top-left origin).
    func point(for target: TutorialCaptureTarget) -> CGPoint? {
        switch target {
        case .anchor(let id, let offset):
            guard let rect = anchorRect(id) else { log("Missing anchor \(id)"); return nil }
            return CGPoint(x: rect.midX + offset.x, y: rect.midY + offset.y)
        case .anchorUnit(let id, let unit):
            guard let rect = anchorRect(id) else { log("Missing anchor \(id)"); return nil }
            return CGPoint(x: rect.minX + rect.width * unit.x, y: rect.minY + rect.height * unit.y)
        case .tile(let id, let unit):
            command(.reportTileFrames)
            guard let rect = stage.tileFrames[id] else { log("Missing tile frame \(id)"); return nil }
            return fromRoot(CGPoint(x: rect.minX + rect.width * unit.x, y: rect.minY + rect.height * unit.y))
        case .sheetAnchor(let id, let unit):
            guard let sheet = window?.attachedSheet, let local = stage.windowAnchors[id] else {
                log("Missing sheet anchor \(id)")
                return nil
            }
            let rect = contentRect(fromScreen: screenRect(local, in: sheet))
            return CGPoint(x: rect.minX + rect.width * unit.x, y: rect.minY + rect.height * unit.y)
        case .view(let viewClass, let index, let unit):
            guard let rect = viewFrame(of: viewClass, index: index) else {
                log("Missing \(viewClass) #\(index)")
                return nil
            }
            return CGPoint(x: rect.minX + rect.width * unit.x, y: rect.minY + rect.height * unit.y)
        case .point(let point):
            return point
        case .offset(let base, let offset):
            guard let point = point(for: base) else { return nil }
            return CGPoint(x: point.x + offset.x, y: point.y + offset.y)
        }
    }

    /// An anchor in the dashboard window, in content coordinates. Anchors outside the root's
    /// preference subtree (the Inspector, the layout bar) come from the window-space registry.
    private func anchorRect(_ id: String) -> CGRect? {
        if let rect = stage.anchors[id] {
            return rect.offsetBy(dx: stage.rootOriginInGlobal.x, dy: stage.rootOriginInGlobal.y)
        }
        return stage.windowAnchors[id]
    }

    /// Records and aims at another of the app's windows (e.g. "shared-values" for Variables)
    /// until `useMainWindow()`. Sizes it like the dashboard window. Returns false if it isn't open.
    @discardableResult
    func useWindow(identifierContaining fragment: String) async -> Bool {
        guard let other = NSApp.windows.first(where: {
            $0.isVisible && ($0.identifier?.rawValue.contains(fragment) ?? false)
        }) else {
            log("No window matching \(fragment)")
            return false
        }
        other.setContentSize(Self.contentSize)
        other.center()
        other.makeKeyAndOrderFront(nil)
        window = other
        await wait(0.6)
        return true
    }

    /// Sends one control line to the wireless simulator the capture script started
    /// (127.0.0.1:47999), e.g. `batt ulxd 3 8`. See Tools/WirelessSimulator.
    func simulator(_ line: String, port: UInt16 = 47999) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { log("Simulator not reachable for: \(line)"); return }
        let bytes = Array((line + "\n").utf8)
        _ = bytes.withUnsafeBytes { send(fd, $0.baseAddress, bytes.count, 0) }
    }

    func useMainWindow() {
        window = mainWindow
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    /// A tile's frame in window content coordinates.
    func tileFrame(_ id: UUID) -> CGRect? {
        command(.reportTileFrames)
        guard let rect = stage.tileFrames[id] else { return nil }
        return rect.offsetBy(dx: stage.rootOriginInGlobal.x, dy: stage.rootOriginInGlobal.y)
    }

    /// Automation node cards on screen, keyed by anchor id, in window content coordinates.
    func graphNodeFrames() -> [String: CGRect] {
        stage.windowAnchors.filter { $0.key.hasPrefix("graphNode.") }
    }

    /// Forgets node cards from earlier storyboards (their anchors outlive the nodes).
    func forgetGraphNodes() {
        stage.windowAnchors = stage.windowAnchors.filter { !$0.key.hasPrefix("graphNode.") }
    }

    /// The ids of the tiles on the selected tab.
    func tileIDs() -> Set<UUID> {
        command(.reportTileFrames)
        return Set(stage.tileFrames.keys)
    }

    /// Glides the pointer to `target`. The first move fades it in where it lands.
    func movePointer(to target: TutorialCaptureTarget, duration: Double = 0.6) async {
        guard let destination = point(for: target) else { return }
        guard let start = pointer else {
            pointer = destination
            await wait(0.25)
            return
        }
        await glide(from: start, to: destination, duration: duration) { _ in }
    }

    /// Moves the pointer to `target` and clicks it for real (`count` 2 for a double-click).
    func tap(_ target: TutorialCaptureTarget, count: Int = 1, modifiers: NSEvent.ModifierFlags = []) async {
        await movePointer(to: target)
        guard let point = pointer else { return }
        await wait(0.12)
        for click in 1...count {
            isPressed = true
            lastClickTime = CACurrentMediaTime()
            postMouse(.leftMouseDown, at: point, clickCount: click, modifiers: modifiers)
            await wait(0.08)
            postMouse(.leftMouseUp, at: point, clickCount: click, modifiers: modifiers)
            isPressed = false
            await wait(count > 1 ? 0.08 : 0.3)
        }
    }

    /// Presses at `start`, drags along an eased path to `end` and lets go, as real events.
    func drag(
        from start: TutorialCaptureTarget,
        to end: TutorialCaptureTarget,
        duration: Double = 0.9,
        modifiers: NSEvent.ModifierFlags = []
    ) async {
        await movePointer(to: start)
        guard let from = pointer, let to = point(for: end) else { return }
        await dragPointer(from: from, to: to, duration: duration, modifiers: modifiers)
    }

    /// Drags by `delta` points from `start`.
    func drag(from start: TutorialCaptureTarget, by delta: CGSize, duration: Double = 0.9,
              modifiers: NSEvent.ModifierFlags = []) async {
        await movePointer(to: start)
        guard let from = pointer else { return }
        await dragPointer(from: from, to: CGPoint(x: from.x + delta.width, y: from.y + delta.height),
                          duration: duration, modifiers: modifiers)
    }

    private func dragPointer(from: CGPoint, to: CGPoint, duration: Double, modifiers: NSEvent.ModifierFlags) async {
        await wait(0.1)
        isPressed = true
        // Like a real mouse, the whole drag goes to the window that got the press, even if
        // another of our windows (a hint, a popover) opens under the pointer on the way.
        let pressed = frontWindow(at: from)
        postMouse(.leftMouseDown, at: from, modifiers: modifiers, to: pressed)
        await wait(0.15)
        await glide(from: from, to: to, duration: duration) { point in
            self.postMouse(.leftMouseDragged, at: point, modifiers: modifiers, to: pressed)
        }
        await wait(0.1)
        postMouse(.leftMouseUp, at: to, modifiers: modifiers, to: pressed)
        isPressed = false
        await wait(0.3)
    }

    /// Types `text` into whatever has keyboard focus, a character at a time.
    func type(_ text: String, interval: Double = 0.1) async {
        for character in text {
            key(String(character))
            await wait(interval)
        }
    }

    /// Sends one key press, e.g. `key("t", modifiers: .command)` for ⌘T.
    func key(_ characters: String, keyCode: UInt16 = 0, modifiers: NSEvent.ModifierFlags = []) {
        guard let window else { return }
        let target = window.attachedSheet ?? window
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: target.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            ) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// Return, Escape and Delete, which need their key codes.
    func pressReturn() { key("\r", keyCode: 36) }
    func pressEscape() { key("\u{1b}", keyCode: 53) }
    func pressDelete() { key("\u{7f}", keyCode: 51) }

    func hidePointer() {
        pointer = nil
        isPressed = false
    }

    /// Logs the AppKit views in the window and its sheets whose class name contains `fragment`,
    /// with their frames. For finding targets while writing a storyboard.
    func logViews(matching fragment: String) {
        guard let window else { return }
        for root in windowsFrontToBack(window) {
            guard let top = root.contentView?.superview ?? root.contentView else { continue }
            var stack: [NSView] = [top]
            while let view = stack.popLast() {
                let name = String(describing: Swift.type(of: view))
                if name.localizedCaseInsensitiveContains(fragment) {
                    let rect = contentRect(fromScreen: root.convertToScreen(view.convert(view.bounds, to: nil)))
                    log("\(root === window ? "window" : "sheet") \(name) \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height))")
                }
                stack.append(contentsOf: view.subviews)
            }
        }
    }

    /// Logs every anchor the stage knows, with its frame.
    func logAnchors() {
        for (id, rect) in stage.windowAnchors.sorted(by: { $0.key < $1.key }) {
            log("anchor \(id) \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height))")
        }
    }

    func log(_ message: String) {
        FileHandle.standardError.write(Data("[TutorialCapture] \(message)\n".utf8))
    }

    // MARK: - Pointer motion and drawing

    /// Moves the pointer along an ease-in-out path at 60 Hz, calling `step` at each point.
    private func glide(from: CGPoint, to: CGPoint, duration: Double, step: (CGPoint) -> Void) async {
        let steps = max(Int(duration * 60), 2)
        for index in 1...steps {
            let t = Double(index) / Double(steps)
            let eased = t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            let point = CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased)
            pointer = point
            step(point)
            await wait(duration / Double(steps))
        }
    }

    /// A soft disc, like a click highlight in a screen recording, so the clip reads the same on
    /// a Mac (pointer) and on iPad (finger). Each click sends out one ring.
    private func drawPointer(in context: CGContext, scale: CGFloat) {
        guard let pointer else { return }
        let height = Self.contentSize.height
        let center = CGPoint(x: pointer.x * scale, y: (height - pointer.y) * scale)

        let sinceClick = CACurrentMediaTime() - lastClickTime
        if sinceClick < 0.45 {
            let progress = sinceClick / 0.45
            let radius = (12 + 22 * progress) * scale
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.9 * (1 - progress)).cgColor)
            context.setLineWidth(2 * scale)
            context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }

        let radius = (isPressed ? 10.5 : 13) * scale
        let disc = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -2 * scale), blur: 6 * scale,
                          color: NSColor.black.withAlphaComponent(0.35).cgColor)
        context.setFillColor(NSColor.white.withAlphaComponent(isPressed ? 0.6 : 0.42).cgColor)
        context.fillEllipse(in: disc)
        context.restoreGState()
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.setLineWidth(1 * scale)
        context.strokeEllipse(in: disc.insetBy(dx: 0.5 * scale, dy: 0.5 * scale))
    }

    // MARK: - Coordinates and events
    //
    // Mouse and key events are posted to this app's own windows, so the real controls respond
    // the way they do to a person: buttons press, wires follow the drag, fields take typing.
    // In-process only; nothing is sent to other apps and no permission is involved.

    private var eventNumber = 0

    /// Tutorial root space → window content coordinates (top-left origin).
    private func fromRoot(_ point: CGPoint) -> CGPoint {
        let origin = stage.rootOriginInGlobal
        return CGPoint(x: point.x + origin.x, y: point.y + origin.y)
    }

    /// Window content coordinates → screen coordinates (bottom-left origin).
    private func screenPoint(_ point: CGPoint) -> NSPoint {
        guard let window, let content = window.contentView else { return point }
        let base = NSPoint(x: content.frame.minX + point.x, y: content.frame.maxY - point.y)
        return window.convertPoint(toScreen: base)
    }

    /// A screen rect (bottom-left origin) → window content coordinates (top-left origin).
    private func contentRect(fromScreen rect: CGRect) -> CGRect {
        guard let window, let content = window.contentView else { return rect }
        let base = window.convertFromScreen(rect)
        return CGRect(x: base.minX - content.frame.minX, y: content.frame.maxY - base.maxY,
                      width: base.width, height: base.height)
    }

    /// The window, sheets and child windows, front-most first.
    private func windowsFrontToBack(_ window: NSWindow) -> [NSWindow] {
        var sheets: [NSWindow] = []
        var sheet = window.attachedSheet
        while let current = sheet { sheets.append(current); sheet = current.attachedSheet }
        let children = (window.childWindows ?? []).filter(\.isVisible)
        return children.reversed() + sheets.reversed() + [window]
    }

    private func postMouse(
        _ type: NSEvent.EventType,
        at point: CGPoint,
        clickCount: Int = 1,
        modifiers: NSEvent.ModifierFlags = [],
        to fixedTarget: NSWindow? = nil
    ) {
        guard let window else { return }
        let screen = screenPoint(point)
        let target = fixedTarget ?? frontWindow(at: point) ?? window
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: target.convertPoint(fromScreen: screen),
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: target.windowNumber,
            context: nil,
            eventNumber: eventNumber,
            clickCount: clickCount,
            pressure: type == .leftMouseUp ? 0 : 1
        ) else { return }
        eventNumber += 1
        NSApp.postEvent(event, atStart: false)
    }

    /// Whichever of our windows is on top at `point` (a sheet, a popover, or the window).
    private func frontWindow(at point: CGPoint) -> NSWindow? {
        guard let window else { return nil }
        let screen = screenPoint(point)
        return windowsFrontToBack(window).first { $0.frame.contains(screen) } ?? window
    }

    // MARK: - View lookup

    /// A rect in `window`'s content space (top-left origin) → screen coordinates.
    private func screenRect(_ rect: CGRect, in window: NSWindow) -> CGRect {
        guard let content = window.contentView else { return rect }
        let base = CGRect(x: content.frame.minX + rect.minX, y: content.frame.maxY - rect.maxY,
                          width: rect.width, height: rect.height)
        return window.convertToScreen(base)
    }

    private func viewFrame(of viewClass: AnyClass, index: Int) -> CGRect? {
        guard let window else { return nil }
        for root in windowsFrontToBack(window) {
            // From the frame view, so toolbar items (a sheet's search field) are included.
            guard let top = root.contentView?.superview ?? root.contentView else { continue }
            var matches: [CGRect] = []
            var stack: [NSView] = [top]
            while let view = stack.popLast() {
                if view.isKind(of: viewClass), !view.isHiddenOrHasHiddenAncestor, view.bounds.width > 0 {
                    let inWindow = view.convert(view.bounds, to: nil)
                    matches.append(contentRect(fromScreen: root.convertToScreen(inWindow)))
                }
                stack.append(contentsOf: view.subviews)
            }
            matches.sort { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
            if matches.indices.contains(index) { return matches[index] }
        }
        return nil
    }

    private func argument(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), args.indices.contains(index + 1) else { return nil }
        let value = args[index + 1]
        return value.hasPrefix("-") ? nil : value
    }
}

/// One lesson clip: `prepare` sets the scene off camera, `perform` is what gets recorded and
/// `cleanUp` closes whatever it left open before the next storyboard.
struct TutorialStoryboard {
    let id: String
    let prepare: @MainActor (TutorialCaptureSession) async -> Void
    let perform: @MainActor (TutorialCaptureSession) async -> Void
    var cleanUp: @MainActor (TutorialCaptureSession) async -> Void = { _ in }
}
#endif
