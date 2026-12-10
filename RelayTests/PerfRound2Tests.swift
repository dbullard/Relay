import XCTest
import Combine
import Speech
@testable import Relay

/// Checks for the second round of performance fixes: each keeps behaviour and only stops
/// repeated work.
@MainActor
final class PerfRound2Tests: XCTestCase {

    // MARK: - Automation runtime

    /// The Automation view enables the runtime each time it appears. The runtime is published,
    /// so a write that changes nothing redrew the whole dashboard.
    func testEnablingAnEnabledRuntimeDoesntPublish() {
        let runtime = GraphAutomationRuntime.shared
        let wasEnabled = runtime.isEnabled
        defer { runtime.setEnabled(wasEnabled) }
        runtime.setEnabled(true)

        var changes = 0
        let subscription = runtime.objectWillChange.sink { changes += 1 }
        defer { subscription.cancel() }

        runtime.setEnabled(true)
        XCTAssertEqual(changes, 0)
        runtime.setEnabled(false)
        XCTAssertFalse(runtime.isEnabled)
        XCTAssertEqual(changes, 1)
        runtime.setEnabled(true)
        XCTAssertTrue(runtime.isEnabled)
        XCTAssertEqual(changes, 2)
    }

    // MARK: - Device lists for graph nodes

    private func device(_ name: String, _ kind: ExternalDeviceKind) -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: name, kind: kind, host: "192.0.2.1", port: 1)
    }

    func testDevicesByKindKeepsSnapshotOrder() {
        let devices = [
            device("Console A", .audioConsole), device("Mics", .shureWireless),
            device("Console B", .audioConsole), device("IEMs", .sennheiserWireless),
        ]
        let byKind = GraphNodeLookupIndex.devicesByKind(devices)
        XCTAssertEqual(byKind[.audioConsole]?.map(\.name), ["Console A", "Console B"])
        XCTAssertEqual(byKind[.shureWireless]?.map(\.name), ["Mics"])
        XCTAssertEqual(byKind[.sennheiserWireless]?.map(\.name), ["IEMs"])
        XCTAssertNil(byKind[.klangProcessor])
        XCTAssertEqual(byKind[.audioConsole], devices.filter { $0.kind == .audioConsole })
    }

    /// Every node gets the same arrays until the snapshot changes, so SwiftUI's comparison of a
    /// node's old and new lists doesn't walk them.
    func testDeviceListsAreReusedUntilTheSnapshotChanges() {
        let index = GraphNodeLookupIndex()
        var builds = 0
        var devices = [device("Console A", .audioConsole), device("Mics", .shureWireless)]
        func lists() -> [ExternalDeviceKind: [ExternalDeviceConfig]] {
            let snapshot = devices
            return index.devicesByKind.value(sources: [ArrayStorageToken(snapshot)]) {
                builds += 1
                return GraphNodeLookupIndex.devicesByKind(snapshot)
            }
        }
        let first = lists()[.audioConsole] ?? []
        let second = lists()[.audioConsole] ?? []
        XCTAssertEqual(builds, 1)
        first.withUnsafeBufferPointer { a in
            second.withUnsafeBufferPointer { b in XCTAssertEqual(a.baseAddress, b.baseAddress) }
        }

        devices.append(device("Console B", .audioConsole))
        XCTAssertEqual(lists()[.audioConsole]?.count, 2)
        XCTAssertEqual(builds, 2)
    }

    // MARK: - Speech recognizers

    func testLocaleChecksReuseOneRecognizer() throws {
        let first = try XCTUnwrap(SpeechRecognizerPool.probe(localeIdentifier: "en-US"))
        let second = try XCTUnwrap(SpeechRecognizerPool.probe(localeIdentifier: "en-US"))
        XCTAssertTrue(first === second)
        XCTAssertEqual(first.locale.identifier, "en-US")
    }

    func testSessionsNeverShareARunningRecognizer() throws {
        let locale = "en-GB"
        let key = SpeechRecognizerPool.key(for: locale)
        let a = try XCTUnwrap(SpeechRecognizerPool.checkOut(localeIdentifier: locale))
        let b = try XCTUnwrap(SpeechRecognizerPool.checkOut(localeIdentifier: locale))
        XCTAssertFalse(a === b, "two running sessions get their own")

        SpeechRecognizerPool.checkIn(a, key: key)
        SpeechRecognizerPool.checkIn(a, key: key)
        let c = try XCTUnwrap(SpeechRecognizerPool.checkOut(localeIdentifier: locale))
        XCTAssertTrue(c === a, "a stopped session's recognizer is reused")
        let d = try XCTUnwrap(SpeechRecognizerPool.checkOut(localeIdentifier: locale))
        XCTAssertFalse(d === a, "returning it twice doesn't hand it out twice")
        SpeechRecognizerPool.checkIn(b, key: key)
        SpeechRecognizerPool.checkIn(c, key: key)
        SpeechRecognizerPool.checkIn(d, key: key)
    }

    func testSystemLocaleKeyFollowsTheSystemLocale() {
        XCTAssertEqual(SpeechRecognizerPool.key(for: "fr-FR"), "fr-FR")
        XCTAssertEqual(SpeechRecognizerPool.key(for: nil), "system:" + Locale.current.identifier)
    }
}
