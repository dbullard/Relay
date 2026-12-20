//
//  ScreenSharedTilesTests.swift
//  RelayTests
//
//  A tile shown on the main window and on a screen does its work once, and keeps doing it
//  while either view is still showing.
//

import XCTest
@testable import Relay

@MainActor
final class ScreenSharedTilesTests: XCTestCase {
    // MARK: ProPresenter

    private var service: ProPresenterService!
    private let module = UUID()

    override func setUp() async throws {
        service = ProPresenterService()
    }

    override func tearDown() async throws {
        service.stopAll()
        service = nil
    }

    func testPollingContinuesWhileAnotherOwnerRemains() {
        let a = UUID(), b = UUID()
        service.startPolling(moduleID: module, config: ProPresenterModuleConfig(), ownerID: a)
        service.startPolling(moduleID: module, config: ProPresenterModuleConfig(), ownerID: b)
        service.stopPolling(moduleID: module, ownerID: a)
        XCTAssertTrue(service.isPolling(moduleID: module))
        service.stopPolling(moduleID: module, ownerID: b)
        XCTAssertFalse(service.isPolling(moduleID: module))
    }

    func testStopWithoutOwnerStopsEveryView() {
        service.startPolling(moduleID: module, config: ProPresenterModuleConfig(), ownerID: UUID())
        service.startPolling(moduleID: module, config: ProPresenterModuleConfig(), ownerID: UUID())
        service.stopPolling(moduleID: module)
        XCTAssertFalse(service.isPolling(moduleID: module))
    }

    func testScreenKeepsPollingAfterLiveModeEnds() {
        let screen = UUID()
        service.startPolling(moduleID: module, config: ProPresenterModuleConfig(), ownerID: UUID())
        service.setScreenHold(true, moduleID: module, screenID: screen, config: ProPresenterModuleConfig())
        // Live Mode ends: the off-tab keeper lets go of every view.
        service.stopPolling(moduleID: module)
        XCTAssertTrue(service.isPolling(moduleID: module))
        service.setScreenHold(false, moduleID: module, screenID: screen, config: ProPresenterModuleConfig())
        XCTAssertFalse(service.isPolling(moduleID: module))
    }

    func testScreenStartsPollingWhenNothingElseIs() {
        let screen = UUID()
        service.setScreenHold(true, moduleID: module, screenID: screen, config: ProPresenterModuleConfig())
        XCTAssertTrue(service.isPolling(moduleID: module))
        service.setScreenHold(false, moduleID: module, screenID: screen, config: ProPresenterModuleConfig())
        XCTAssertFalse(service.isPolling(moduleID: module))
    }

    func testReleasingAScreenLeavesAViewPolling() {
        let screen = UUID(), view = UUID()
        service.setScreenHold(true, moduleID: module, screenID: screen, config: ProPresenterModuleConfig())
        service.startPolling(moduleID: module, config: ProPresenterModuleConfig(), ownerID: view)
        service.setScreenHold(false, moduleID: module, screenID: screen, config: ProPresenterModuleConfig())
        XCTAssertTrue(service.isPolling(moduleID: module))
    }
}
