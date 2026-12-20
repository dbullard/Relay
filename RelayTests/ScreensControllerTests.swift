//
//  ScreensControllerTests.swift
//  RelayTests
//
//  Which screen windows are open, from the saved choices, the connected displays, the main
//  window's display and the dashboard's tabs. Fakes stand in for real displays and windows.
//

#if os(macOS)
import Combine
import SwiftUI
import XCTest
@testable import Relay

@MainActor
final class ScreensControllerTests: XCTestCase {
    private final class FakeDisplays: ScreenDisplaysProviding {
        var list: [ScreenDisplayIdentity] = []
        func connected() -> [ScreenDisplayIdentity] { list }
    }

    private final class FakePresenter: ScreenWindowPresenting {
        var open: [String: ScreenDisplayIdentity] = [:]
        var opened: [String] = []
        var closed: [String] = []
        func open(display: ScreenDisplayIdentity, makeContent: @escaping () -> AnyView) {
            open[display.uuid] = display
            opened.append(display.uuid)
        }
        func close(display: ScreenDisplayIdentity) {
            open[display.uuid] = nil
            closed.append(display.uuid)
        }
        func identify(display: ScreenDisplayIdentity) {}
    }

    private lazy var defaults: UserDefaults = TestDefaults.make("ScreensController", in: self)
    private let displays = FakeDisplays()
    private let presenter = FakePresenter()
    private var awake: [Bool] = []

    private let dell = ScreenDisplayIdentity(uuid: "DELL", name: "Dell", pixelWidth: 1920, pixelHeight: 1080)
    private let builtIn = ScreenDisplayIdentity(uuid: "MAIN", name: "Built-in", pixelWidth: 3024, pixelHeight: 1964)
    private let spl = DashboardTab(name: "SPL", tiles: [])
    private let stage = DashboardTab(name: "Stage", tiles: [])

    private func makeController() -> ScreensController {
        let controller = ScreensController(
            store: ScreenAssignmentStore(defaults: defaults),
            displays: displays,
            presenter: presenter,
            keepAwake: { [unowned self] in self.awake.append($0) })
        controller.attach(actions: DashboardCanvasActionCoordinator(), isViewOnly: { _ in false })
        return controller
    }

    private func setUpShowingSPL() -> ScreensController {
        displays.list = [builtIn, dell]
        let controller = makeController()
        controller.update(mainWindowDisplay: builtIn)
        controller.update(tabs: [spl, stage])
        controller.assign(tabID: spl.id, to: dell)
        return controller
    }

    func testOpensAssignedTabOnConnectedDisplay() {
        let controller = setUpShowingSPL()
        XCTAssertEqual(presenter.open.keys.sorted(), ["DELL"])
        XCTAssertEqual(controller.state(for: dell), .show(tabID: spl.id))
        XCTAssertEqual(controller.feed(for: dell)?.tab, spl)
        XCTAssertEqual(awake, [true])
    }

    func testNothingOpensBeforeTheDashboardAttaches() {
        displays.list = [builtIn, dell]
        let controller = ScreensController(
            store: ScreenAssignmentStore(defaults: defaults), displays: displays, presenter: presenter, keepAwake: { _ in })
        controller.update(tabs: [spl])
        controller.assign(tabID: spl.id, to: dell)
        XCTAssertTrue(presenter.open.isEmpty)
        controller.attach(actions: DashboardCanvasActionCoordinator(), isViewOnly: { _ in false })
        XCTAssertEqual(presenter.open.keys.sorted(), ["DELL"])
    }

    func testUnplugClosesAndReleasesAwake() {
        let controller = setUpShowingSPL()
        displays.list = [builtIn]
        controller.displaysChanged()
        XCTAssertTrue(presenter.open.isEmpty)
        XCTAssertEqual(controller.state(for: dell), .displayMissing)
        XCTAssertEqual(awake, [true, false])
        XCTAssertNil(controller.feed(for: dell), "a closed screen keeps nothing observing")
    }

    func testReplugReopens() {
        let controller = setUpShowingSPL()
        displays.list = [builtIn]
        controller.displaysChanged()
        let renumbered = ScreenDisplayIdentity(uuid: "DELL-2", name: "Dell", pixelWidth: 1920, pixelHeight: 1080)
        displays.list = [builtIn, renumbered]
        controller.displaysChanged()
        XCTAssertEqual(presenter.open.keys.sorted(), ["DELL-2"])
        XCTAssertEqual(controller.state(for: renumbered), .show(tabID: spl.id))
        XCTAssertEqual(awake, [true, false, true])
    }

    func testMainWindowOnDisplayBlocksThenReleases() {
        let controller = setUpShowingSPL()
        controller.update(mainWindowDisplay: dell)
        XCTAssertTrue(presenter.open.isEmpty)
        XCTAssertEqual(controller.state(for: dell), .blockedByMainWindow)
        controller.update(mainWindowDisplay: builtIn)
        XCTAssertEqual(presenter.open.keys.sorted(), ["DELL"])
    }

    func testDeletedTabClosesAndSaysSo() {
        let controller = setUpShowingSPL()
        controller.markTabDeleted(spl.id)
        controller.update(tabs: [stage])
        XCTAssertTrue(presenter.open.isEmpty)
        XCTAssertEqual(controller.state(for: dell), .tabDeleted)
        // Undo brings it back.
        controller.update(tabs: [spl, stage])
        XCTAssertEqual(presenter.open.keys.sorted(), ["DELL"])
    }

    func testOtherDashboardSaysNotInThisDashboard() {
        let controller = setUpShowingSPL()
        controller.update(tabs: [DashboardTab(name: "Other", tiles: [])])
        XCTAssertEqual(controller.state(for: dell), .tabNotInDashboard)
        XCTAssertTrue(presenter.open.isEmpty)
    }

    func testFeedOnlyChangesWhenItsTabChanges() {
        let controller = setUpShowingSPL()
        guard let feed = controller.feed(for: dell) else { return XCTFail("no feed") }
        var changes = 0
        let watch = feed.objectWillChange.sink { changes += 1 }
        var renamedStage = stage
        renamedStage.name = "Stage Left"
        controller.update(tabs: [spl, renamedStage])
        XCTAssertEqual(changes, 0)
        var renamedSPL = spl
        renamedSPL.name = "SPL Meters"
        controller.update(tabs: [renamedSPL, renamedStage])
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(feed.tab?.name, "SPL Meters")
        watch.cancel()
    }

    func testEditModeShowsOnTheFeed() {
        let controller = setUpShowingSPL()
        controller.update(mainIsLive: false)
        XCTAssertEqual(controller.feed(for: dell)?.mainIsInEditMode, true)
        controller.update(mainIsLive: true)
        XCTAssertEqual(controller.feed(for: dell)?.mainIsInEditMode, false)
    }

    func testStopShowingCloses() {
        let controller = setUpShowingSPL()
        controller.assign(tabID: nil, to: dell)
        XCTAssertTrue(presenter.open.isEmpty)
        XCTAssertNil(controller.state(for: dell))
    }

    func testChangingTheTabKeepsOneWindow() {
        let controller = setUpShowingSPL()
        controller.assign(tabID: stage.id, to: dell)
        XCTAssertEqual(presenter.open.keys.sorted(), ["DELL"])
        XCTAssertEqual(controller.feed(for: dell)?.tab, stage)
        XCTAssertEqual(presenter.opened, ["DELL"], "the window stays; only its tab changes")
    }

    func testCloseAllClosesEverythingAndStaysClosed() {
        let controller = setUpShowingSPL()
        controller.closeAll()
        XCTAssertTrue(presenter.open.isEmpty)
        XCTAssertEqual(awake.last, false)
        controller.displaysChanged()
        XCTAssertTrue(presenter.open.isEmpty, "quitting: nothing reopens")
    }

    func testReattachingRebuildsOpenScreens() {
        let controller = setUpShowingSPL()
        controller.attach(actions: DashboardCanvasActionCoordinator(), isViewOnly: { _ in false })
        XCTAssertEqual(presenter.opened, ["DELL", "DELL"])
        XCTAssertEqual(presenter.open.keys.sorted(), ["DELL"])
        XCTAssertEqual(awake, [true, false, true])
    }
}
#endif
