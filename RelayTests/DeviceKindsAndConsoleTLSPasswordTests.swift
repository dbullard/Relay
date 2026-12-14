//
//  DeviceKindsAndConsoleTLSPasswordTests.swift
//  RelayTests
//
//  Retired device kinds load as nothing (the rest of the file still loads), and the dLive TLS
//  password moves from the saved settings into the Keychain. Tests run unsigned, so the
//  Keychain here is Relay's in-memory stand-in; nothing touches the real one.
//

import XCTest
@testable import Relay

@MainActor
final class DeviceKindsAndConsoleTLSPasswordTests: XCTestCase {
    private func deviceJSON(kind: String, name: String = "Desk", id: UUID = UUID(), password: String? = nil) -> String {
        var fields = #""id":"\#(id.uuidString)","name":"\#(name)","kind":"\#(kind)","host":"10.0.0.5","port":51328"#
        if let password { fields += #","consoleTLSPassword":"\#(password)""# }
        return "{\(fields)}"
    }

    func testDevicesSavedWithRetiredKindsAreSkippedAndTheRestLoad() throws {
        let json = "{\"devices\":[\(deviceJSON(kind: "audioConsole", name: "FOH")),\(deviceJSON(kind: "lightingConsole")),\(deviceJSON(kind: "genericOsc"))]}"
        let snapshot = try JSONDecoder().decode(ExternalDevicesStore.Snapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.devices.map(\.name), ["FOH"])
    }

    func testTheLegacyArrayFormatSkipsThemToo() throws {
        let json = "[\(deviceJSON(kind: "genericOsc")),\(deviceJSON(kind: "shureWireless", name: "Rack"))]"
        let snapshot = try JSONDecoder().decode(ExternalDevicesStore.Snapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.devices.map(\.name), ["Rack"])
    }

    func testAnUnknownKindThatIsNotRetiredStillFails() {
        let json = "{\"devices\":[\(deviceJSON(kind: "somethingNew"))]}"
        XCTAssertThrowsError(try JSONDecoder().decode(ExternalDevicesStore.Snapshot.self, from: Data(json.utf8)))
    }

    func testRetiredKindsAreGone() {
        XCTAssertFalse(ExternalDeviceKind.allCases.map(\.rawValue).contains { ExternalDeviceKind.retiredRawValues.contains($0) })
    }

    func testThePasswordMovesIntoTheKeychainAndOutOfTheSettings() throws {
        let id = UUID()
        defer { ConsoleTLSPasswordStore.setPassword("", for: id) }
        var device = try JSONDecoder().decode(ExternalDeviceConfig.self, from: Data(deviceJSON(kind: "audioConsole", id: id, password: "s3cret").utf8))
        XCTAssertEqual(device.resolvedConsoleTLSPassword, "s3cret")

        XCTAssertTrue(device.moveConsoleTLSPasswordToKeychain(usesSystemKeychain: true))
        XCTAssertNil(device.consoleTLSPassword)
        XCTAssertEqual(ConsoleTLSPasswordStore.password(for: id), "s3cret")
        XCTAssertEqual(device.resolvedConsoleTLSPassword, "s3cret")

        let saved = String(decoding: try JSONEncoder().encode(device), as: UTF8.self)
        XCTAssertFalse(saved.contains("s3cret"), "The password is no longer written to settings or files")
    }

    func testBuildsWithoutTheRealKeychainLeaveThePasswordWhereItIs() throws {
        let id = UUID()
        var device = try JSONDecoder().decode(ExternalDeviceConfig.self, from: Data(deviceJSON(kind: "audioConsole", id: id, password: "keep").utf8))
        XCTAssertFalse(device.moveConsoleTLSPasswordToKeychain(usesSystemKeychain: false))
        XCTAssertEqual(device.consoleTLSPassword, "keep")
        XCTAssertNil(ConsoleTLSPasswordStore.password(for: id))
    }

    func testAnOlderFileDoesNotOverwriteAPasswordAlreadyInTheKeychain() throws {
        let id = UUID()
        defer { ConsoleTLSPasswordStore.setPassword("", for: id) }
        ConsoleTLSPasswordStore.setPassword("current", for: id)
        var device = try JSONDecoder().decode(ExternalDeviceConfig.self, from: Data(deviceJSON(kind: "audioConsole", id: id, password: "old").utf8))
        device.moveConsoleTLSPasswordToKeychain(usesSystemKeychain: true)
        XCTAssertEqual(ConsoleTLSPasswordStore.password(for: id), "current")
        XCTAssertNil(device.consoleTLSPassword)
    }

    func testAnEmptyPasswordRemovesIt() {
        let id = UUID()
        ConsoleTLSPasswordStore.setPassword("x", for: id)
        ConsoleTLSPasswordStore.setPassword("", for: id)
        XCTAssertNil(ConsoleTLSPasswordStore.password(for: id))
    }
}
