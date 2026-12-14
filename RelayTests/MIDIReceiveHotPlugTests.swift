//
//  MIDIReceiveHotPlugTests.swift
//  RelayTests
//
//  MIDI Receive triggers pick up sources that appear after listening starts, and the
//  message parser keeps system common bytes (MTC quarter frames) out of channel messages.
//

import XCTest
import CoreMIDI
@testable import Relay

final class MIDISourceConnectionPlanTests: XCTestCase {
    private typealias Plan = MIDISourceConnectionPlan

    private func source(_ id: Int32, _ ref: MIDIEndpointRef) -> Plan.Source {
        Plan.Source(uniqueID: id, endpoint: ref)
    }

    func testEnabledConnectsEverySourcePresent() {
        let plan = Plan.make(present: [source(1, 101), source(2, 102)], connected: [:], isEnabled: true, preferredSourceID: nil)
        XCTAssertEqual(plan.connect, [source(1, 101), source(2, 102)])
        XCTAssertTrue(plan.disconnect.isEmpty)
    }

    func testDisabledDropsEverything() {
        let plan = Plan.make(present: [source(1, 101)], connected: [1: 101, 2: 102], isEnabled: false, preferredSourceID: nil)
        XCTAssertTrue(plan.connect.isEmpty)
        XCTAssertEqual(plan.disconnect, [1: 101, 2: 102])
    }

    func testPreferredSourceOnly() {
        let plan = Plan.make(present: [source(1, 101), source(2, 102)], connected: [1: 101], isEnabled: true, preferredSourceID: 2)
        XCTAssertEqual(plan.connect, [source(2, 102)])
        XCTAssertEqual(plan.disconnect, [1: 101])
    }

    /// The hot-plug case: a source that appears later is connected, and the ones already
    /// connected are left alone (no gap in their messages).
    func testNewSourceIsConnectedWithoutTouchingOthers() {
        let plan = Plan.make(present: [source(1, 101), source(3, 103)], connected: [1: 101], isEnabled: true, preferredSourceID: nil)
        XCTAssertEqual(plan.connect, [source(3, 103)])
        XCTAssertTrue(plan.disconnect.isEmpty)
    }

    func testPreferredSourcePluggedInLaterIsConnected() {
        let before = Plan.make(present: [source(1, 101)], connected: [:], isEnabled: true, preferredSourceID: 7)
        XCTAssertTrue(before.connect.isEmpty)
        let after = Plan.make(present: [source(1, 101), source(7, 107)], connected: [:], isEnabled: true, preferredSourceID: 7)
        XCTAssertEqual(after.connect, [source(7, 107)])
    }

    func testRemovedSourceIsForgottenSoAReplugReconnects() {
        let unplugged = Plan.make(present: [source(1, 101)], connected: [1: 101, 2: 102], isEnabled: true, preferredSourceID: nil)
        XCTAssertEqual(unplugged.disconnect, [2: 102])
        XCTAssertTrue(unplugged.connect.isEmpty)
        let replugged = Plan.make(present: [source(1, 101), source(2, 102)], connected: [1: 101], isEnabled: true, preferredSourceID: nil)
        XCTAssertEqual(replugged.connect, [source(2, 102)])
    }

    /// A device can come back with the same unique ID but a new endpoint.
    func testSameIDNewEndpointIsReconnected() {
        let plan = Plan.make(present: [source(1, 201)], connected: [1: 101], isEnabled: true, preferredSourceID: nil)
        XCTAssertEqual(plan.disconnect, [1: 101])
        XCTAssertEqual(plan.connect, [source(1, 201)])
    }

    func testNothingChangesWhenAlreadyInLine() {
        let plan = Plan.make(present: [source(1, 101), source(2, 102)], connected: [1: 101, 2: 102], isEnabled: true, preferredSourceID: nil)
        XCTAssertTrue(plan.connect.isEmpty)
        XCTAssertTrue(plan.disconnect.isEmpty)
    }

    func testDuplicateIDsConnectOnce() {
        let plan = Plan.make(present: [source(1, 101), source(1, 102)], connected: [:], isEnabled: true, preferredSourceID: nil)
        XCTAssertEqual(plan.connect, [source(1, 101)])
    }
}

final class MIDIGlobalReceiveHotPlugTests: XCTestCase {
    /// Stands in for a MIDI interface plugged in after listening started. Listening is limited
    /// to the test's own virtual source, and no message is sent, so nothing reaches the
    /// automations of whatever dashboard the test host has open.
    func testSourceAddedAfterListeningStartsIsConnectedAndDroppedWhenRemoved() throws {
        let manager = MIDIGlobalReceiveManager.shared
        let saved = manager.listeningState()
        defer { manager.setGlobalListening(enabled: saved.enabled, preferredSourceID: saved.preferredSourceID) }

        let testID = Int32.random(in: 0x1000_0000...0x3FFF_FFFF)
        manager.setGlobalListening(enabled: true, preferredSourceID: testID)
        XCTAssertFalse(manager.connectedSourceIDs().contains(testID))

        var client = MIDIClientRef()
        XCTAssertEqual(MIDIClientCreate("RelayTestHotPlug" as CFString, nil, nil, &client), noErr)
        defer { MIDIClientDispose(client) }
        var source = MIDIEndpointRef()
        XCTAssertEqual(MIDISourceCreate(client, "Relay Test Hot-plug" as CFString, &source), noErr)
        XCTAssertEqual(MIDIObjectSetIntegerProperty(source, kMIDIPropertyUniqueID, testID), noErr)

        XCTAssertTrue(waitUntil { manager.connectedSourceIDs().contains(testID) },
                      "A source added after listening started was not connected")

        XCTAssertEqual(MIDIEndpointDispose(source), noErr)
        XCTAssertTrue(waitUntil { !manager.connectedSourceIDs().contains(testID) },
                      "A removed source was still listed as connected")
    }

    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }
}

final class MIDIMessageParserTests: XCTestCase {
    private func parse(_ bytes: [UInt8]) -> [MIDIMessageEvent] {
        var events: [MIDIMessageEvent] = []
        MIDIMessageParser.parseMessages(bytes: bytes) { events.append($0) }
        return events
    }

    func testProgramChange() {
        let events = parse([0xC4, 0x0A])
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.kind, .programChange)
        XCTAssertEqual(events.first?.program, 10)
        XCTAssertEqual(events.first?.channel, 5)
    }

    func testControlChangeAndNoteOnWithZeroVelocityIsNoteOff() {
        let events = parse([0xB0, 0x07, 0x64, 0x91, 0x3C, 0x00])
        XCTAssertEqual(events.map(\.kind), [.controlChange, .noteOff])
        XCTAssertEqual(events.first?.control, 7)
        XCTAssertEqual(events.first?.value, 100)
        XCTAssertEqual(events.last?.note, 60)
        XCTAssertEqual(events.last?.channel, 2)
    }

    func testRunningStatus() {
        let events = parse([0xB0, 0x07, 0x64, 0x0A, 0x40])
        XCTAssertEqual(events.map(\.kind), [.controlChange, .controlChange])
        XCTAssertEqual(events.last?.control, 10)
        XCTAssertEqual(events.last?.value, 64)
    }

    /// An MTC quarter frame after a Program Change used to come out as a second Program
    /// Change (its data byte was read with the PC's running status).
    func testMTCQuarterFrameIsNotReadAsAChannelMessage() {
        let events = parse([0xC0, 0x05, 0xF1, 0x23, 0xF1, 0x31])
        XCTAssertEqual(events.map(\.kind), [.programChange])
        XCTAssertEqual(events.first?.program, 5)
    }

    func testSongPositionAndSongSelectDataIsSkipped() {
        let events = parse([0xB0, 0x07, 0x64, 0xF2, 0x10, 0x20, 0xF3, 0x02, 0x0A, 0x40])
        // F2/F3 end running status, so the trailing 0A 40 has no status to belong to.
        XCTAssertEqual(events.map(\.kind), [.controlChange])
    }

    func testRealTimeBytesKeepRunningStatus() {
        // A MIDI clock byte between two running-status CCs doesn't break them.
        let events = parse([0xB0, 0x07, 0x64, 0xF8, 0x0A, 0x40])
        XCTAssertEqual(events.map(\.kind), [.controlChange, .controlChange])
        XCTAssertEqual(events.last?.control, 10)
    }

    func testSysEx() {
        let events = parse([0xF0, 0x7D, 0x01, 0x02, 0xF7, 0xC1, 0x03])
        XCTAssertEqual(events.map(\.kind), [.sysex, .programChange])
        XCTAssertEqual(events.first?.sysex, [0xF0, 0x7D, 0x01, 0x02, 0xF7])
        XCTAssertEqual(events.last?.channel, 2)
    }

    func testTruncatedMessageIsDropped() {
        XCTAssertTrue(parse([0xB0, 0x07]).isEmpty)
        XCTAssertTrue(parse([]).isEmpty)
    }
}

