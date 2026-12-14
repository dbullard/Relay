//
//  DAWTransportTriggerTests.swift
//  RelayTests
//
//  DAW Transport triggers: which events a transport change fires, that a tile reports its
//  changes (not its first state), how the trigger saves, and the shared values.
//  No MIDI: HUI transport lights are fed straight into the view model.
//

import XCTest
import CoreMIDI
@testable import Relay

@MainActor
final class DAWTransportTriggerTests: XCTestCase {
    private typealias Event = DashboardGraph.DAWTransportTriggerConfig.Event

    // MARK: Events from a change

    func testEventsForEachChange() {
        XCTAssertEqual(DAWTransportPhase.events(from: .stopped, to: .playing), [.playStarted])
        XCTAssertEqual(DAWTransportPhase.events(from: .playing, to: .stopped), [.stopped])
        XCTAssertEqual(DAWTransportPhase.events(from: .playing, to: .recording), [.recordStarted])
        XCTAssertEqual(DAWTransportPhase.events(from: .recording, to: .playing), [.recordStopped])
        XCTAssertEqual(DAWTransportPhase.events(from: .stopped, to: .recording), [.playStarted, .recordStarted])
        XCTAssertEqual(DAWTransportPhase.events(from: .recording, to: .stopped), [.recordStopped, .stopped])
        XCTAssertEqual(DAWTransportPhase.events(from: .playing, to: .playing), [])
    }

    func testArmedButStoppedIsStopped() {
        XCTAssertEqual(DAWTransportPhase(isPlaying: false, recordState: .armed), .stopped)
        XCTAssertEqual(DAWTransportPhase(isPlaying: true, recordState: .recording), .recording)
    }

    // MARK: Matching and saving

    func testNoTileChosenMatchesAnyTile() {
        let id = UUID()
        XCTAssertTrue(GraphAutomationRuntime.dawTransportTriggerMatches(.init(moduleID: nil), moduleId: id))
        XCTAssertTrue(GraphAutomationRuntime.dawTransportTriggerMatches(.init(moduleID: id), moduleId: id))
        XCTAssertFalse(GraphAutomationRuntime.dawTransportTriggerMatches(.init(moduleID: UUID()), moduleId: id))
    }

    func testConfigSavesAndAnUnknownEventReadsAsPlay() throws {
        var graph = DashboardGraph()
        let cfg = DashboardGraph.DAWTransportTriggerConfig(event: .recordStarted, moduleID: UUID(), cooldownSeconds: 2)
        graph.dawTransportTriggerConfigByNodeId["n"] = cfg
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONEncoder().encode(graph))
        XCTAssertEqual(decoded.dawTransportTriggerConfigByNodeId["n"], cfg)

        let future = #"{"id":"6F1D2A40-0000-4000-8000-000000000001","event":"locate","cooldownSeconds":0}"#
        let read = try JSONDecoder().decode(DashboardGraph.DAWTransportTriggerConfig.self, from: Data(future.utf8))
        XCTAssertEqual(read.event, .playStarted)
        XCTAssertNil(read.moduleID)
    }

    // MARK: A tile reports changes

    func testATileReportsChangesButNotItsFirstState() throws {
        let moduleId = UUID()
        let model = DAWTransportViewModel(configuration: .default(), startsMIDI: false)
        model.reportingModuleId = moduleId
        defer { DAWTransportStatusBoard.shared.remove(moduleId) }

        var changes: [(String, String)] = []
        let token = NotificationCenter.default.addObserver(forName: DAWTransportEvents.phaseChanged, object: nil, queue: nil) { note in
            guard note.userInfo?["moduleId"] as? UUID == moduleId else { return }
            changes.append((note.userInfo?["from"] as? String ?? "", note.userInfo?["to"] as? String ?? ""))
        }
        defer { NotificationCenter.default.removeObserver(token) }

        // Already rolling when Relay first hears the DAW: a baseline, not "Starts playing".
        feed(huiTransportLight(port: 0x04, on: true), to: model)
        drainMainQueue()
        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(DAWTransportStatusBoard.shared.statuses[moduleId]?.phase, .playing)

        feed(huiTransportLight(port: 0x04, on: false), to: model)
        drainMainQueue()
        XCTAssertEqual(changes.map(\.0), ["playing"])
        XCTAssertEqual(changes.map(\.1), ["stopped"])
        XCTAssertEqual(DAWTransportStatusBoard.shared.statuses[moduleId]?.phase, .stopped)
    }

    func testEvictingATileForgetsItsStatus() {
        let moduleId = UUID()
        DAWTransportStatusBoard.shared.update(moduleId, status: .init(phase: .playing, counter: nil, connection: .connected, dawName: "Pro Tools"))
        DAWTransportViewModelStore.shared.evict(moduleId)
        XCTAssertNil(DAWTransportStatusBoard.shared.statuses[moduleId])
    }

    // MARK: Shared values

    func testSharedValuesForATile() {
        let id = UUID()
        let observations = SharedValueCatalog.dawTransportObservations([
            id: .init(phase: .recording, counter: "01:00:02:10", connection: .connected, dawName: "Pro Tools"),
            UUID(): .init(phase: nil, counter: nil, connection: .disconnected, dawName: "Logic")
        ])
        let prefix = "daw_\(id.uuidString.prefix(8))"
        let byName = Dictionary(uniqueKeysWithValues: observations.map { ($0.name, $0.payload) })
        XCTAssertEqual(byName.count, 4, "A tile whose DAW hasn't sent its lights publishes nothing")
        XCTAssertEqual(byName[prefix + "_state"], .text("recording"))
        XCTAssertEqual(byName[prefix + "_playing"], .boolean(true))
        XCTAssertEqual(byName[prefix + "_recording"], .boolean(true))
        XCTAssertEqual(byName[prefix + "_counter"], .text("01:00:02:10"))
    }

    // MARK: Helpers

    /// HUI: select the transport zone, then switch one of its lights on or off.
    private func huiTransportLight(port: UInt8, on: Bool) -> [UInt8] {
        [0xB0, 0x0C, 0x0E, 0xB0, 0x2C, on ? (0x40 | port) : port]
    }

    private func feed(_ bytes: [UInt8], to model: DAWTransportViewModel) {
        let size = MemoryLayout<MIDIPacketList>.size + bytes.count
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(list)
        bytes.withUnsafeBufferPointer { buffer in
            _ = MIDIPacketListAdd(list, size, packet, 0, buffer.count, buffer.baseAddress!)
        }
        model.handlePacketList(UnsafePointer(list), sourceID: nil)
    }

    private func drainMainQueue() {
        let done = expectation(description: "main queue drained")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 1)
    }
}
