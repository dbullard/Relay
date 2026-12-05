//
//  ConsoleAuditRound3Tests.swift
//  RelayTests
//
//  Checks for the third round of console-control fixes (docs/console-control-audit.md):
//  dLive TLS certificate pinning (trust on first use), WING channel and scene limits,
//  console transports, and the Vista Pause/Back address from the Vista 3 R5.0 release notes.
//

import XCTest
@testable import Relay

@MainActor
final class ConsoleAuditRound3Tests: XCTestCase {

    // MARK: - TLS certificate pin

    func testSHA256HexOfEmptyDataMatchesTheKnownDigest() {
        XCTAssertEqual(
            TLSCertificatePin.sha256Hex(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
    }

    func testSHA256HexIsLowercase() {
        let hex = TLSCertificatePin.sha256Hex(Data("abc".utf8))
        XCTAssertEqual(hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(hex, hex.lowercased())
    }

    func testPinAcceptsAnyCertificateWhenNothingIsTrustedYet() {
        XCTAssertTrue(TLSCertificatePin.accepts(observed: "abcd", pinned: nil))
        XCTAssertTrue(TLSCertificatePin.accepts(observed: "abcd", pinned: ""))
    }

    func testPinAcceptsOnlyTheTrustedCertificate() {
        XCTAssertTrue(TLSCertificatePin.accepts(observed: "abcd", pinned: "abcd"))
        XCTAssertTrue(TLSCertificatePin.accepts(observed: "ABCD", pinned: "abcd"))
        XCTAssertFalse(TLSCertificatePin.accepts(observed: "abce", pinned: "abcd"))
    }

    func testPinRefusesWhenNoCertificateWasSeen() {
        XCTAssertFalse(TLSCertificatePin.accepts(observed: nil, pinned: nil))
        XCTAssertFalse(TLSCertificatePin.accepts(observed: nil, pinned: "abcd"))
    }

    func testFingerprintDisplayGroupsOfFour() {
        XCTAssertEqual(TLSCertificatePin.displayString("e3b0c44298fc"), "e3b0 c442 98fc")
        XCTAssertEqual(TLSCertificatePin.displayString("abcdef"), "abcd ef")
    }

    func testTrustedCertificateSurvivesSaveAndLoad() throws {
        var device = ExternalDeviceConfig(name: "dLive", kind: .audioConsole, host: "192.0.2.1", port: 51327)
        device.consoleModelIdentifier = AudioConsoleModel.allenHeathDlive.rawValue
        device.consoleTLSCertificateSHA256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

        let decoded = try JSONDecoder().decode(ExternalDeviceConfig.self, from: JSONEncoder().encode(device))
        XCTAssertEqual(decoded.consoleTLSCertificateSHA256, device.consoleTLSCertificateSHA256)
    }

    func testOlderSavedDevicesLoadWithNoTrustedCertificate() throws {
        let device = ExternalDeviceConfig(name: "dLive", kind: .audioConsole, host: "192.0.2.1", port: 51327)
        let decoded = try JSONDecoder().decode(ExternalDeviceConfig.self, from: JSONEncoder().encode(device))
        XCTAssertNil(decoded.consoleTLSCertificateSHA256)
    }

    // MARK: - WING limits

    func testWingLimits() {
        XCTAssertEqual(WingConsoleService.channelRange, 1...40)
        XCTAssertEqual(WingConsoleService.sceneRange, 1...16384)
    }

    // MARK: - Transports

    func testDigicoAndX32ListOnlyOSC() {
        XCTAssertEqual(AudioConsoleModel.digico.capabilities.transports, [.osc])
        XCTAssertEqual(AudioConsoleModel.behringerX32.capabilities.transports, [.osc])
        XCTAssertEqual(AudioConsoleModel.midasM32.capabilities.transports, [.osc])
    }

    // MARK: - Vista

    func testVistaPauseBackUsesTheDocumentedAddress() {
        XCTAssertEqual(
            VistaOSCCommandSender.address(for: .back, targetPath: "EX/1"),
            "/V3/console/EX/1/spbPauseBack"
        )
        XCTAssertEqual(
            VistaOSCCommandSender.address(for: .play, targetPath: "EX/2"),
            "/V3/console/EX/2/spbPlay"
        )
        XCTAssertEqual(VistaOSCCommandSender.normalizedTargetPath("ex1"), "EX/1")
        XCTAssertEqual(VistaOSCCommandSender.normalizedTargetPath(""), "EX/1")
    }
}
