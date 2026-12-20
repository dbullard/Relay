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

    // MARK: Resolume

    private final class QuietSocket: ResolumeSocketing {
        func connect(url: URL, onMessage: @escaping (String) -> Void, onClose: @escaping (Error?) -> Void) {}
        func send(_ text: String) {}
        func close() {}
    }

    private func makePool(_ made: @escaping () -> Void) -> ResolumePlaybackMonitorPool {
        ResolumePlaybackMonitorPool {
            made()
            return ResolumePlaybackMonitor(
                fetchComposition: { _ in throw URLError(.cannotConnectToHost) },
                makeSocket: { QuietSocket() })
        }
    }

    func testSameKeyGivesSameMonitor() {
        var made = 0
        let pool = makePool { made += 1 }
        let arena = ResolumeEndpoint(host: "127.0.0.1")
        let first = pool.acquire(endpoint: arena, pollInterval: 1.5)
        let second = pool.acquire(endpoint: arena, pollInterval: 1.5)
        XCTAssertTrue(first === second)
        XCTAssertEqual(made, 1)
        pool.release(first); pool.release(second)
    }

    func testDifferentEndpointGivesDifferentMonitor() {
        var made = 0
        let pool = makePool { made += 1 }
        let a = pool.acquire(endpoint: ResolumeEndpoint(host: "127.0.0.1"), pollInterval: 1.5)
        let b = pool.acquire(endpoint: ResolumeEndpoint(host: "127.0.0.1", port: 8081), pollInterval: 1.5)
        XCTAssertFalse(a === b)
        XCTAssertEqual(made, 2)
        pool.release(a); pool.release(b)
    }

    func testMonitorStopsOnlyAfterLastRelease() {
        let pool = makePool {}
        let arena = ResolumeEndpoint(host: "127.0.0.1")
        let monitor = pool.acquire(endpoint: arena, pollInterval: 1.5)
        _ = pool.acquire(endpoint: arena, pollInterval: 1.5)
        XCTAssertEqual(monitor.endpoint, arena)
        pool.release(monitor)
        XCTAssertEqual(monitor.endpoint, arena, "still shown in one place")
        pool.release(monitor)
        XCTAssertNil(monitor.endpoint, "stopped once nothing shows it")
        XCTAssertFalse(pool.acquire(endpoint: arena, pollInterval: 1.5) === monitor, "a stopped monitor is not handed out again")
    }

    func testLeaseMovesToANewKey() {
        let pool = makePool {}
        let lease = ResolumeMonitorLease(pool: pool)
        let arena = ResolumeEndpoint(host: "127.0.0.1")
        lease.acquire(endpoint: arena, pollInterval: 1.5)
        let first = lease.monitor
        lease.acquire(endpoint: arena, pollInterval: 1.5)
        XCTAssertTrue(lease.monitor === first, "same key keeps the same monitor")
        lease.acquire(endpoint: ResolumeEndpoint(host: "127.0.0.1", port: 8081), pollInterval: 1.5)
        XCTAssertNil(first.endpoint, "the old monitor was released and stopped")
        lease.release()
        XCTAssertNil(lease.monitor.endpoint)
    }

    // MARK: YouTube

    func testYouTubePoolSharesByModuleID() {
        let pool = YouTubeMonitorPool()
        var model = YouTubeStreamMonitorModuleModel()
        model.selectedBroadcastID = nil
        let first = pool.acquire(model: model)
        let second = pool.acquire(model: model)
        XCTAssertTrue(first === second)
        XCTAssertFalse(pool.acquire(model: YouTubeStreamMonitorModuleModel()) === first)
        pool.release(modelID: model.id)
        XCTAssertEqual(pool.holders(of: model.id), 1)
        pool.release(modelID: model.id)
        XCTAssertEqual(pool.holders(of: model.id), 0)
    }
}
