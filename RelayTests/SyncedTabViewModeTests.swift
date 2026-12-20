//
//  SyncedTabViewModeTests.swift
//  RelayTests
//
//  Each computer chooses Edit or View for a shared tab. In View nothing done here can change
//  the tab, here or on another computer, and the tab keeps updating.
//

import SwiftUI
import XCTest
@testable import Relay

@MainActor
final class SyncedTabViewModeTests: XCTestCase {
    private static let here = "BOH", host = "FOH"
    private lazy var defaults: UserDefaults = TestDefaults.make("SyncedTabViewMode", in: self)

    private func joinedTab(editedBy device: String = host) -> DashboardTab {
        var tab = DashboardTab(name: "Stage", tiles: [])
        tab.syncGroupID = "GROUP"
        tab.syncOwnerDeviceID = Self.host
        tab.syncRevision = 10
        tab.syncLastEditedAt = 1_000
        tab.syncLastEditedByDeviceID = device
        tab.syncEditStamps = [Self.host: 1_000_000]
        return tab
    }

    private func viewModes(viewOnly: Bool = true) -> SyncedTabViewModes {
        let modes = SyncedTabViewModes(defaults: defaults)
        modes.setViewOnly(viewOnly, groupID: "GROUP")
        return modes
    }

    // MARK: - The choice

    func testTheChoiceIsKeptOnThisComputer() {
        XCTAssertFalse(SyncedTabViewModes(defaults: defaults).isViewOnly(joinedTab()), "Edit until someone chooses View")
        XCTAssertTrue(viewModes().isViewOnly(joinedTab()))
        XCTAssertTrue(SyncedTabViewModes(defaults: defaults).isViewOnly(joinedTab()), "still there after a restart")

        _ = viewModes(viewOnly: false)
        XCTAssertFalse(SyncedTabViewModes(defaults: defaults).isViewOnly(joinedTab()))
    }

    func testTheChoiceIsForOneTab() {
        var other = joinedTab()
        other.syncGroupID = "OTHER"
        XCTAssertFalse(viewModes().isViewOnly(other))
        XCTAssertFalse(viewModes().isViewOnly(joinedTab().leavingSyncGroup()), "a kept copy is an ordinary tab")
    }

    // MARK: - Nothing leaves this computer

    func testAChangeInViewIsNotAnEdit() {
        XCTAssertFalse(viewModes().countsChanges(to: joinedTab()))
        XCTAssertTrue(viewModes(viewOnly: false).countsChanges(to: joinedTab()))
    }

    func testAWatchedTabIsNotSent() {
        XCTAssertFalse(viewModes().sends(joinedTab(), thisDeviceID: Self.here))
        XCTAssertTrue(viewModes(viewOnly: false).sends(joinedTab(), thisDeviceID: Self.here))
    }

    /// An edit made just before choosing View still has to reach the others.
    func testTheLastEditBeforeViewIsStillSent() {
        XCTAssertTrue(viewModes().sends(joinedTab(editedBy: Self.here), thisDeviceID: Self.here))
    }

    /// The other computers get the tab from its host, so a host that only watches keeps
    /// passing on what changes by itself, such as a refreshed Planning Center list.
    func testTheHostKeepsSendingItsOwnTab() {
        var tab = joinedTab()
        tab.syncIsOwner = true
        XCTAssertTrue(viewModes().isViewOnly(tab))
        XCTAssertTrue(viewModes().countsChanges(to: tab))
        XCTAssertTrue(viewModes().sends(tab, thisDeviceID: Self.here))
    }

    // MARK: - After a lost connection

    private func outcome(local: DashboardTab, host: DashboardTab, viewOnly: Bool) -> SyncReconnect.Outcome {
        SyncReconnect.outcome(
            local: local, host: host, thisDeviceID: Self.here, hostDeviceID: Self.host, isViewOnly: viewOnly)
    }

    func testInViewTheHostsVersionIsTaken() {
        var local = joinedTab(editedBy: "IPAD")
        local.name = "From the iPad"
        local.syncRevision = 12
        local.syncEditStamps["IPAD"] = 2_000_000
        XCTAssertEqual(outcome(local: local, host: joinedTab(), viewOnly: false), .keepLocal)
        XCTAssertEqual(outcome(local: local, host: joinedTab(), viewOnly: true), .takeHost)

        // A host with Relay 2.4.0 keeps no edit times.
        local.syncEditStamps = [:]
        XCTAssertEqual(outcome(local: local, host: joinedTab(), viewOnly: false), .ask)
        XCTAssertEqual(outcome(local: local, host: joinedTab(), viewOnly: true), .takeHost)
    }

    /// Work done here before View was chosen, that the host never got, isn't thrown away.
    func testOwnWorkFromBeforeViewIsNotLost() {
        var local = joinedTab(editedBy: Self.here)
        local.name = "Mine"
        local.syncRevision = 12
        local.syncEditStamps[Self.here] = 2_000_000
        XCTAssertEqual(outcome(local: local, host: joinedTab(), viewOnly: true), .keepLocal)

        var host = joinedTab()
        host.name = "Theirs"
        host.syncRevision = 11
        host.syncEditStamps[Self.host] = 3_000_000
        XCTAssertEqual(outcome(local: local, host: host, viewOnly: true), .ask)

        // A host with Relay 2.4.0 keeps no edit times: as in Edit, only a person can tell.
        local.syncEditStamps = [:]
        XCTAssertEqual(outcome(local: local, host: joinedTab(), viewOnly: true), .ask)
    }

    // MARK: - Undo

    /// Undo puts back every tab as it was. A watched tab stays as its host has it.
    func testUndoLeavesAWatchedTabAlone() {
        var watched = joinedTab()
        var mine = DashboardTab(name: "Mine", tiles: [])
        var tabs = [watched, mine]
        var selected = 0, graph: DashboardGraph?, unsaved = false
        let bridge = DashboardCanvasUndoBridge()
        bridge.bind(
            tabs: Binding(get: { tabs }, set: { tabs = $0 }), selectedTabIndex: Binding(get: { selected }, set: { selected = $0 }),
            universalGraph: Binding(get: { graph }, set: { graph = $0 }), hasUnsavedChanges: Binding(get: { unsaved }, set: { unsaved = $0 }))
        let modes = viewModes()
        bridge.leavesAlone = { modes.isViewOnly($0) }
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        undoManager.beginUndoGrouping()
        bridge.registerUndo(actionName: "Rename", undoManager: undoManager)
        undoManager.endUndoGrouping()

        mine.name = "Renamed"
        watched.name = "Changed on FOH"
        tabs = [watched, mine]
        undoManager.undo()
        XCTAssertEqual(tabs.map(\.name), ["Changed on FOH", "Mine"])
        undoManager.redo()
        XCTAssertEqual(tabs.map(\.name), ["Changed on FOH", "Renamed"])
    }

    // MARK: - The shield

    /// Real views: a button and a list under the shield, in a window that is never shown.
    func testTheShieldStopsClicksButNotScrolling() throws {
        let hosting = NSHostingView(rootView: ScrollView {
            ForEach(0..<50, id: \.self) { Text("Row \($0)") }
        }
        .frame(width: 200, height: 200)
        .overlay { ViewOnlyShield() })
        hosting.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let shield = try XCTUnwrap(all(hosting).compactMap { $0 as? ViewOnlyShield.ShieldView }.first)
        let middle = CGPoint(x: 100, y: 100)

        for click in [NSEvent.EventType.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged] {
            shield.currentEventType = { click }
            XCTAssertTrue(hosting.hitTest(middle) === shield, "\(click.rawValue) reached the tiles")
        }
        shield.currentEventType = { nil }
        XCTAssertTrue(hosting.hitTest(middle) === shield)

        shield.currentEventType = { .scrollWheel }
        let hit = try XCTUnwrap(hosting.hitTest(middle))
        XCTAssertFalse(hit === shield)
        XCTAssertNotNil(hit.enclosingScrollView ?? hit as? NSScrollView, "the list gets the scroll")
    }

    func testAListStaysInsideItsContent() {
        func offset(_ y: CGFloat, by finger: CGFloat, content: CGFloat = 500) -> CGFloat {
            ViewOnlyScroll.offset(
                from: CGPoint(x: 0, y: y), translation: CGPoint(x: 30, y: finger),
                content: CGSize(width: 100, height: content), visible: CGSize(width: 100, height: 200)).y
        }
        XCTAssertEqual(offset(100, by: -50), 150, "the content follows the finger")
        XCTAssertEqual(offset(100, by: 150), 0)
        XCTAssertEqual(offset(100, by: -900), 300)
        XCTAssertEqual(offset(0, by: -50, content: 80), 0, "a short list doesn't move")
        XCTAssertEqual(ViewOnlyScroll.offset(
            from: .zero, translation: CGPoint(x: -30, y: 0),
            content: CGSize(width: 100, height: 500), visible: CGSize(width: 100, height: 200)).x, 0)
    }
}
