//
//  ScreensController.swift
//  Relay
//
//  Screens: a tab shown full screen on another display (a monitor, or an iPad used as a
//  display with Sidecar). This decides which screen windows are open, from the saved
//  choices, the connected displays, the main window's display and the dashboard's tabs.
//  The main dashboard feeds it; it never makes a second dashboard.
//

#if os(macOS)
import AppKit
import Combine
import SwiftUI

/// The displays connected now.
protocol ScreenDisplaysProviding {
    func connected() -> [ScreenDisplayIdentity]
}

/// Opens and closes the actual windows.
@MainActor
protocol ScreenWindowPresenting: AnyObject {
    func open(display: ScreenDisplayIdentity, makeContent: @escaping () -> AnyView)
    func close(display: ScreenDisplayIdentity)
    /// Shows the display's name on it for a few seconds.
    func identify(display: ScreenDisplayIdentity)
}

/// What the main window uses to draw tiles, passed on so screens draw them the same way.
struct ScreenCanvasContext: Equatable {
    var sharedRosters: [DashboardRoster] = []
    var allowTileOverlap = true
    var gridSize: Double = 20
    var defaultTileSize = CGSize(width: 260, height: 200)
    var defaultCanvasSize = CGSize(width: 1920, height: 1080)
}

/// What one screen window draws. Changes only when its own tab does.
@MainActor
final class ScreenTabFeed: ObservableObject {
    let screenID = UUID()
    @Published var tab: DashboardTab?
    @Published var mainIsInEditMode = false
    @Published var context = ScreenCanvasContext()

    init(tab: DashboardTab?) {
        self.tab = tab
    }
}

@MainActor
final class ScreensController: ObservableObject {
    static let shared = ScreensController(
        store: ScreenAssignmentStore(),
        displays: LiveScreenDisplays(),
        presenter: LiveScreenWindowPresenter(),
        keepAwake: LiveScreenKeepAwake.set)

    let store: ScreenAssignmentStore
    /// The displays connected now.
    @Published private(set) var connectedDisplays: [ScreenDisplayIdentity] = []
    @Published private(set) var mainWindowDisplay: ScreenDisplayIdentity?
    /// What each saved choice shows, keyed by its saved display's UUID.
    @Published private(set) var statesBySavedUUID: [String: ScreenState] = [:]
    /// The open dashboard's tabs a screen can show (not other computers' mirror pictures).
    @Published private(set) var tabChoices: [ScreenTabChoice] = []
    /// Sets a tab's canvas size (in points) so it fills a display. Set by the dashboard.
    var sizeTabToFit: ((UUID, CGSize) -> Void)?

    private let displays: ScreenDisplaysProviding
    private let presenter: ScreenWindowPresenting
    private let keepAwake: (Bool) -> Void

    private var tabs: [DashboardTab] = []
    private var mainIsLive = true
    private var context = ScreenCanvasContext()
    private var screenActions: DashboardCanvasActionCoordinator?
    private var lanService: LANSharedTabsService?
    private var foldState: TileFoldState?
    private var isQuitting = false

    /// Open windows, keyed by the saved display's UUID: the connected display it is on and
    /// what it draws.
    private var open: [String: (display: ScreenDisplayIdentity, feed: ScreenTabFeed)] = [:]

    init(
        store: ScreenAssignmentStore,
        displays: ScreenDisplaysProviding,
        presenter: ScreenWindowPresenting,
        keepAwake: @escaping (Bool) -> Void
    ) {
        self.store = store
        self.displays = displays
        self.presenter = presenter
        self.keepAwake = keepAwake
        connectedDisplays = displays.connected()
    }

    // MARK: Fed by the dashboard

    /// The main dashboard is ready. Screens open only after this.
    func attach(
        actions main: DashboardCanvasActionCoordinator,
        isViewOnly: @escaping (UUID) -> Bool,
        lanService: LANSharedTabsService? = nil,
        foldState: TileFoldState? = nil
    ) {
        // A reopened main window is a new dashboard: rebuild open screens so their taps reach it.
        for (_, entry) in open { presenter.close(display: entry.display) }
        let hadOpen = !open.isEmpty
        open = [:]
        if hadOpen { keepAwake(false) }
        screenActions = DashboardCanvasActionCoordinator.screen(forwardingTo: main, isViewOnly: isViewOnly)
        self.lanService = lanService
        self.foldState = foldState
        isQuitting = false
        refresh()
    }

    var tabIDs: Set<UUID> { Set(tabs.map(\.id)) }

    func update(tabs newTabs: [DashboardTab]) {
        let oldIDs = Set(tabs.map(\.id))
        tabs = newTabs
        let choices = newTabs.filter { $0.lanMirrorShareId == nil }.map { ScreenTabChoice(id: $0.id, name: $0.name) }
        if choices != tabChoices { tabChoices = choices }
        if Set(newTabs.map(\.id)) != oldIDs {
            refresh()
            return
        }
        for (_, entry) in open {
            guard let id = entry.feed.tab?.id, let latest = newTabs.first(where: { $0.id == id }) else { continue }
            if entry.feed.tab != latest { entry.feed.tab = latest }
        }
    }

    func update(mainIsLive: Bool) {
        self.mainIsLive = mainIsLive
        for (_, entry) in open where entry.feed.mainIsInEditMode == mainIsLive {
            entry.feed.mainIsInEditMode = !mainIsLive
        }
    }

    func update(mainWindowDisplay: ScreenDisplayIdentity?) {
        guard mainWindowDisplay != self.mainWindowDisplay else { return }
        self.mainWindowDisplay = mainWindowDisplay
        refresh()
    }

    func update(context: ScreenCanvasContext) {
        guard context != self.context else { return }
        self.context = context
        for (_, entry) in open { entry.feed.context = context }
    }

    func markTabDeleted(_ tabID: UUID) {
        store.markTabDeleted(tabID)
    }

    // MARK: Choices

    /// Shows `tabID` on `display`, or stops showing anything there when nil.
    func assign(tabID: UUID?, to display: ScreenDisplayIdentity) {
        store.assign(tabID: tabID, to: display)
        refresh()
    }

    /// What `display` (connected or remembered) shows, or nil when nothing is chosen for it.
    func state(for display: ScreenDisplayIdentity) -> ScreenState? {
        store.assignment(for: display).flatMap { statesBySavedUUID[$0.display.uuid] }
    }

    func feed(for display: ScreenDisplayIdentity) -> ScreenTabFeed? {
        store.assignment(for: display).flatMap { open[$0.display.uuid]?.feed }
    }

    func identify(_ display: ScreenDisplayIdentity) {
        presenter.identify(display: display)
    }

    // MARK: Displays and quitting

    func displaysChanged() {
        refresh()
    }

    /// Relay is quitting: close every screen and open none again.
    func closeAll() {
        isQuitting = true
        refresh()
    }

    // MARK: Deciding

    private func refresh() {
        connectedDisplays = displays.connected()
        let tabIDs = Set(tabs.map(\.id))
        let wasOpen = !open.isEmpty
        var states: [String: ScreenState] = [:]
        var wanted: [String: (display: ScreenDisplayIdentity, tabID: UUID)] = [:]

        for assignment in store.assignments {
            let state = ScreenResolver.state(
                for: assignment, connected: connectedDisplays, mainWindowDisplay: mainWindowDisplay, tabIDs: tabIDs)
            states[assignment.display.uuid] = state
            if case .show(let tabID) = state,
               let display = ScreenDisplayIdentity.match(assignment.display, in: connectedDisplays) {
                wanted[assignment.display.uuid] = (display, tabID)
            }
        }
        if statesBySavedUUID != states { statesBySavedUUID = states }
        if isQuitting || screenActions == nil { wanted = [:] }

        for (key, entry) in open {
            guard let want = wanted[key], want.display == entry.display else {
                presenter.close(display: entry.display)
                open[key] = nil
                continue
            }
        }
        for (key, want) in wanted {
            let tab = tabs.first { $0.id == want.tabID }
            if let entry = open[key] {
                if entry.feed.tab != tab { entry.feed.tab = tab }
                continue
            }
            let feed = ScreenTabFeed(tab: tab)
            feed.mainIsInEditMode = !mainIsLive
            feed.context = context
            open[key] = (want.display, feed)
            presenter.open(display: want.display) { [weak self] in
                self?.makeContent(feed: feed) ?? AnyView(Color.black)
            }
        }

        let isOpen = !open.isEmpty
        if isOpen != wasOpen { keepAwake(isOpen) }
    }

    private func makeContent(feed: ScreenTabFeed) -> AnyView {
        guard let screenActions, let lanService else { return AnyView(Color.black) }
        return AnyView(
            ScreenTabView(feed: feed, actions: screenActions, foldState: foldState ?? TileFoldState())
                .environmentObject(DashboardSaveState.shared)
                .environmentObject(lanService)
        )
    }
}

// MARK: - Live displays and sleep

/// The Mac's displays, from `NSScreen`.
struct LiveScreenDisplays: ScreenDisplaysProviding {
    func connected() -> [ScreenDisplayIdentity] {
        NSScreen.screens.compactMap(Self.identity(of:))
    }

    static func identity(of screen: NSScreen) -> ScreenDisplayIdentity? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = CGDirectDisplayID(number.uint32Value)
        let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
            ?? "display-\(id)"
        return ScreenDisplayIdentity(
            uuid: uuid,
            name: screen.localizedName,
            pixelWidth: Int(CGDisplayPixelsWide(id)),
            pixelHeight: Int(CGDisplayPixelsHigh(id)))
    }

    static func screen(for display: ScreenDisplayIdentity) -> NSScreen? {
        NSScreen.screens.first { identity(of: $0) == display }
    }
}

/// Keeps displays awake while any screen is showing, so a meter screen doesn't go dark
/// mid-service.
@MainActor
enum LiveScreenKeepAwake {
    private static var activity: NSObjectProtocol?

    static func set(_ awake: Bool) {
        if awake, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .idleDisplaySleepDisabled,
                reason: "Relay is showing a tab on another screen")
        } else if !awake, let current = activity {
            ProcessInfo.processInfo.endActivity(current)
            activity = nil
        }
    }
}
#endif
