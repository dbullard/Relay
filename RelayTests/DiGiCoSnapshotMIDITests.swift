//
//  DiGiCoSnapshotMIDITests.swift
//  RelayTests
//
//  DiGiCo snapshot Next/Previous/Fire over MIDI, against the SD manual's default map
//  (2.4.15): channel 16, GPC 16-19 (CC16-19); CC19 126 = previous, 127 = next.
//  No MIDI is sent: the sender is a closure.
//

import XCTest
@testable import Relay

@MainActor
final class DiGiCoSnapshotMIDITests: XCTestCase {
    private typealias Action = DashboardGraph.DiGiCoSnapshotMIDIAction

    func testNextAndPrevious() {
        XCTAssertEqual(Action(operation: .next).midiBytes, [0xBF, 19, 127])
        XCTAssertEqual(Action(operation: .previous).midiBytes, [0xBF, 19, 126])
    }

    func testFireByNumberAcrossTheFourControllers() {
        XCTAssertEqual(Action(operation: .fire, snapshotNumber: 1).midiBytes, [0xBF, 16, 1])
        XCTAssertEqual(Action(operation: .fire, snapshotNumber: 127).midiBytes, [0xBF, 16, 127])
        XCTAssertEqual(Action(operation: .fire, snapshotNumber: 128).midiBytes, [0xBF, 17, 0])
        XCTAssertEqual(Action(operation: .fire, snapshotNumber: 255).midiBytes, [0xBF, 17, 127])
        XCTAssertEqual(Action(operation: .fire, snapshotNumber: 256).midiBytes, [0xBF, 18, 0])
        XCTAssertEqual(Action(operation: .fire, snapshotNumber: 384).midiBytes, [0xBF, 19, 0])
        XCTAssertEqual(Action(operation: .fire, snapshotNumber: 509).midiBytes, [0xBF, 19, 125])
    }

    func testNumbersOutsideTheMapSendNothing() {
        XCTAssertNil(Action(operation: .fire, snapshotNumber: 0).midiBytes)
        // 510 and 511 would be CC19 126/127: Previous and Next, not a snapshot.
        XCTAssertNil(Action(operation: .fire, snapshotNumber: 510).midiBytes)
        XCTAssertNil(Action(operation: .fire, snapshotNumber: 511).midiBytes)
    }

    func testSendingReportsProblemsAndSkipsDisabledActions() {
        var sent: [[UInt8]] = []
        let ok = GraphAutomationRuntime.sendDiGiCoSnapshotMIDI(
            [Action(operation: .next), Action(isEnabled: false, operation: .previous), Action(operation: .fire, snapshotNumber: 3)],
            send: { bytes, _ in sent.append(bytes); return true }
        )
        XCTAssertNil(ok)
        XCTAssertEqual(sent, [[0xBF, 19, 127], [0xBF, 16, 3]])

        let failed = GraphAutomationRuntime.sendDiGiCoSnapshotMIDI(
            [Action(operation: .fire, snapshotNumber: 600), Action(operation: .next)],
            send: { _, _ in false }
        )
        XCTAssertNotNil(failed)
        XCTAssertTrue(failed!.contains("600"))
    }

    func testSavesInItsOwnListAndAnUnknownOperationIsDisabled() throws {
        var graph = DashboardGraph()
        graph.digicoSnapshotMIDIActionsByNodeId["n"] = [Action(operation: .fire, snapshotNumber: 42, destinationUniqueID: 7)]
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONEncoder().encode(graph))
        XCTAssertEqual(decoded.digicoSnapshotMIDIActionsByNodeId["n"], graph.digicoSnapshotMIDIActionsByNodeId["n"])
        XCTAssertTrue(decoded.digicoConsoleActionsByNodeId.isEmpty, "Older Relays only see the DiGiCo actions they know")

        let future = #"{"operation":"goToCue","snapshotNumber":3}"#
        let read = try JSONDecoder().decode(Action.self, from: Data(future.utf8))
        XCTAssertFalse(read.isEnabled)
    }
}
