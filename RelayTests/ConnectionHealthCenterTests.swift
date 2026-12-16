//
//  ConnectionHealthCenterTests.swift
//  RelayTests
//
//  How the health center reads each service's state, when a connection counts as offline,
//  and the failed-sends list. Uses made-up states only: nothing connects.
//

import SwiftUI
import XCTest
@testable import Relay

@MainActor
final class ConnectionHealthCenterTests: XCTestCase {
    private typealias Center = ConnectionHealthCenter
    private let id = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    func testShure() {
        XCTAssertEqual(Center.shureEntry(id: id, name: "RX1", isBeingRead: true, isConnected: true, lastError: "old")?.state, .online)
        XCTAssertNil(Center.shureEntry(id: id, name: "RX1", isBeingRead: true, isConnected: true, lastError: "old")?.detail)
        XCTAssertEqual(Center.shureEntry(id: id, name: "RX1", isBeingRead: true, isConnected: false, lastError: nil)?.state, .connecting)
        let down = Center.shureEntry(id: id, name: "RX1", isBeingRead: true, isConnected: false, lastError: "Connection refused")
        XCTAssertEqual(down?.state, .offline)
        XCTAssertEqual(down?.detail, "Connection refused")
    }

    /// Edit Mode disconnects receivers on purpose, so that isn't a fault.
    func testShureIsSkippedWhileNotBeingRead() {
        XCTAssertNil(Center.shureEntry(id: id, name: "RX1", isBeingRead: false, isConnected: false, lastError: nil))
        XCTAssertNil(Center.shureEntry(id: id, name: "RX1", isBeingRead: false, isConnected: false, lastError: "Connection refused"))
    }

    /// Relay never connects to a PSM 900, which has no network control.
    func testPSM900IsNeverRead() {
        func device(_ name: String, model: String?) -> ExternalDeviceConfig {
            var device = ExternalDeviceConfig(name: name, kind: .shureWireless, host: "192.0.2.20", port: 2202)
            device.shureModelIdentifier = model
            return device
        }
        XCTAssertTrue(ShureWirelessService.isOfflinePlaceholder(device("IEM", model: "PSM900")))
        XCTAssertTrue(ShureWirelessService.isOfflinePlaceholder(device("PSM 900 rack", model: nil)))
        XCTAssertFalse(ShureWirelessService.isOfflinePlaceholder(device("Vocals", model: "ULXD4Q")))
    }

    func testSennheiserIsSkippedWhileNotBeingRead() {
        XCTAssertNil(Center.sennheiserEntry(id: id, name: "EW", state: .disconnected, lastError: nil))
        XCTAssertEqual(Center.sennheiserEntry(id: id, name: "EW", state: .connected, lastError: nil)?.state, .online)
        XCTAssertEqual(Center.sennheiserEntry(id: id, name: "EW", state: .error, lastError: "Timed out")?.detail, "Timed out")
    }

    func testKLANGGoesStaleWhenQuiet() {
        let fresh = Center.klangEntry(id: id, name: "vokal", phase: .online, lastHeardAt: t0, now: t0.addingTimeInterval(3))
        XCTAssertEqual(fresh.state, .online)
        let quiet = Center.klangEntry(id: id, name: "vokal", phase: .online, lastHeardAt: t0, now: t0.addingTimeInterval(15))
        XCTAssertEqual(quiet.state, .stale)
        XCTAssertEqual(quiet.detail, "Last heard 15 s ago")
        XCTAssertEqual(Center.klangEntry(id: id, name: "vokal", phase: .notAnswering, lastHeardAt: nil, now: t0).state, .offline)
        XCTAssertEqual(Center.klangEntry(id: id, name: "vokal", phase: .failed("Bad port"), lastHeardAt: nil, now: t0).detail, "Bad port")
    }

    func testResolumeOnlyWhenInUse() {
        XCTAssertNil(Center.resolumeEntry(state: .idle))
        XCTAssertEqual(Center.resolumeEntry(state: .error("HTTP 500"))?.state, .offline)
    }

    func testStuckConnectingCountsAsOfflineAndSinceIsKept() throws {
        let connecting = try XCTUnwrap(Center.shureEntry(id: id, name: "RX1", isBeingRead: true, isConnected: false, lastError: nil))
        var list = Center.settle([connecting], previous: [], now: t0)
        XCTAssertEqual(list.first?.state, .connecting)
        XCTAssertEqual(list.first?.since, t0)

        list = Center.settle([connecting], previous: list, now: t0.addingTimeInterval(10))
        XCTAssertEqual(list.first?.state, .connecting)
        XCTAssertEqual(list.first?.since, t0)

        list = Center.settle([connecting], previous: list, now: t0.addingTimeInterval(31))
        XCTAssertEqual(list.first?.state, .offline)
        XCTAssertEqual(list.first?.detail, Center.stillConnectingDetail)

        let online = try XCTUnwrap(Center.shureEntry(id: id, name: "RX1", isBeingRead: true, isConnected: true, lastError: nil))
        list = Center.settle([online], previous: list, now: t0.addingTimeInterval(40))
        XCTAssertEqual(list.first?.state, .online)
        XCTAssertEqual(list.first?.since, t0.addingTimeInterval(40))
        XCTAssertNil(list.first?.connectingSince)
    }

    func testPillText() {
        XCTAssertNil(Center.pillText(problemCount: 0, failureCount: 0))
        XCTAssertEqual(Center.pillText(problemCount: 2, failureCount: 0), "2 offline")
        XCTAssertEqual(Center.pillText(problemCount: 1, failureCount: 3), "1 offline · 3 failed")
    }

    func testFailuresFromNotificationsAndTheListIsCapped() {
        let node = UUID()
        let failed = Notification(name: ActionNodeNotifications.runStatusChanged, object: nil, userInfo: [
            ActionNodeUserInfoKeys.nodeId: node,
            ActionNodeUserInfoKeys.runStatus: GraphActionRunStatus.failed("HTTP 500 (internal server error)")
        ])
        let record = Center.failure(from: failed, at: t0)
        XCTAssertEqual(record?.message, "HTTP 500 (internal server error)")
        XCTAssertEqual(record?.nodeId, node)

        let succeeded = Notification(name: ActionNodeNotifications.runStatusChanged, object: nil, userInfo: [
            ActionNodeUserInfoKeys.runStatus: GraphActionRunStatus.succeeded("HTTP 200")
        ])
        XCTAssertNil(Center.failure(from: succeeded, at: t0))

        let light = Notification(name: ActionNodeNotifications.smartLightFailed, object: nil, userInfo: [SmartLightActionUserInfoKeys.message: "Bridge offline"])
        XCTAssertEqual(Center.failure(from: light, at: t0)?.source, "Smart light")

        var list: [AutomationFailureRecord] = []
        for i in 0..<60 {
            list = Center.appending(AutomationFailureRecord(at: t0, source: "x", message: "\(i)", nodeId: nil), to: list)
        }
        XCTAssertEqual(list.count, Center.failureLimit)
        XCTAssertEqual(list.first?.message, "59", "Newest first")
    }

    func testKLANGTileDotColors() {
        XCTAssertEqual(KLANGCueTileView.dotColor(.offline), .red)
        XCTAssertEqual(KLANGCueTileView.dotColor(.stale), .orange)
    }
}
