//
//  DbReaderScreenHoldTests.swift
//  RelayTests
//
//  A screen keeps an SPL meter reading while it shows it, even when the main window leaves
//  Live Mode or stops showing the tile. Readings held only by a screen never reach dB
//  triggers or shared values: those still follow Live Mode.
//

import XCTest
@testable import Relay

@MainActor
final class DbReaderScreenHoldTests: XCTestCase {
    private func makeController() -> (DbReaderController, UUID) {
        var model = DbReaderModuleModel()
        model.inputID = UUID()
        model.isArmedByUser = true
        let moduleId = UUID()
        return (DbReaderController(moduleId: moduleId, tileId: UUID(), settings: model), moduleId)
    }

    private func payload(_ level: Double) -> SPLPayload {
        var p = SPLPayload.empty
        p.aFast = level; p.aSlow = level; p.cFast = level; p.cSlow = level; p.zFast = level; p.zSlow = level
        p.isStale = false
        p.timestamp = Date()
        return p
    }

    func testShouldRunTable() {
        typealias C = DbReaderController
        XCTAssertTrue(C.shouldRun(isEnabled: true, isArmed: true, isLive: true, isTileActive: true, isPreviewActive: false, isHeldByScreen: false))
        XCTAssertTrue(C.shouldRun(isEnabled: true, isArmed: false, isLive: false, isTileActive: false, isPreviewActive: true, isHeldByScreen: false))
        XCTAssertFalse(C.shouldRun(isEnabled: true, isArmed: true, isLive: false, isTileActive: true, isPreviewActive: false, isHeldByScreen: false))
        XCTAssertFalse(C.shouldRun(isEnabled: false, isArmed: true, isLive: true, isTileActive: true, isPreviewActive: false, isHeldByScreen: false))
        XCTAssertTrue(C.shouldRun(isEnabled: true, isArmed: false, isLive: false, isTileActive: false, isPreviewActive: false, isHeldByScreen: true))
        XCTAssertFalse(C.shouldRun(isEnabled: false, isArmed: true, isLive: true, isTileActive: false, isPreviewActive: false, isHeldByScreen: true))
    }

    func testScreenHoldKeepsMeterRunningAfterMainViewStops() {
        let (controller, _) = makeController()
        controller.setTileActive(true)
        controller.setLiveMode(true)
        controller.setScreenHold(true, screenID: UUID())
        controller.setLiveMode(false)
        controller.setTileActive(false)
        XCTAssertTrue(controller.isHeldByScreen)
        XCTAssertTrue(controller.wantsToRun)
    }

    func testHeldMeterDoesNotFeedOutputsOutsideLive() {
        let (controller, moduleId) = makeController()
        controller.setScreenHold(true, screenID: UUID())
        controller.lastPublishTime = 0
        controller.handleSPLPayload(payload(90))
        XCTAssertEqual(controller.historyAll.count, 1)
        XCTAssertEqual(controller.frozenHistory.count, 1, "the screen draws this history")
        XCTAssertTrue(DbReaderOutputStore.shared.payload(for: moduleId).isStale)
    }

    func testActiveLiveMeterStillFeedsOutputs() {
        let (controller, moduleId) = makeController()
        controller.setTileActive(true)
        controller.setLiveMode(true)
        controller.setScreenHold(true, screenID: UUID())
        controller.lastPublishTime = 0
        controller.handleSPLPayload(payload(91))
        XCTAssertFalse(DbReaderOutputStore.shared.payload(for: moduleId).isStale)
        XCTAssertEqual(controller.historyAll.count, 1, "held and active together still record once")
    }

    func testReleasingLastHoldStops() {
        let (controller, _) = makeController()
        let a = UUID(), b = UUID()
        controller.setScreenHold(true, screenID: a)
        controller.setScreenHold(true, screenID: b)
        controller.setScreenHold(false, screenID: a)
        XCTAssertTrue(controller.isHeldByScreen)
        controller.setScreenHold(false, screenID: b)
        XCTAssertFalse(controller.isHeldByScreen)
        XCTAssertFalse(controller.wantsToRun)
    }

    func testShutdownIgnoresHolds() {
        let (controller, _) = makeController()
        controller.shutdown()
        controller.setScreenHold(true, screenID: UUID())
        XCTAssertFalse(controller.wantsToRun)
    }
}
