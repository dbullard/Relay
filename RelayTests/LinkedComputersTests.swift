import Network
import XCTest
@testable import Relay

/// The Linked Computers page: settings migration, the health check (`GET /peer/v1`), unlinking
/// (`POST /pair/unlink`), and the pure grouping and status helpers the page draws from.
@MainActor
final class LinkedComputersTests: XCTestCase {
    /// This test's own settings store, so nothing here touches Relay's real settings.
    private lazy var defaults: UserDefaults = TestDefaults.make("LinkedComputers", in: self)

    private let clientID = "LINKED-CLIENT"
    private let secret = Data(repeating: 7, count: 32)

    /// A service that trusts `clientID` and holds its pairing key.
    private func host(sharesVariables: Bool = true) -> LANSharedTabsService {
        var devices = DevicePairingStore.setEnabled(true, deviceId: clientID, deviceName: "Booth", deviceKind: nil, in: [:])
        devices = DevicePairingStore.setSharesVariables(sharesVariables, deviceId: clientID, in: devices)
        DevicePairingStore.save(devices, to: defaults)
        let store = InMemoryPairingSecretStore()
        store.setSecret(secret, for: clientID)
        return LANSharedTabsService(pairingSecretStore: store, defaults: defaults)
    }

    private func request(_ method: String, _ target: String, body: Data = Data(), deviceID: String? = nil, sign: Bool = true) -> String {
        var s = "\(method) \(target) HTTP/1.1\r\nHost: relay.local\r\n"
        if let deviceID {
            s += "X-Relay-Device-Id: \(deviceID)\r\n"
            if sign {
                let t = Int(Date().timeIntervalSince1970)
                let nonce = UUID().uuidString
                let sig = LANRequestSigner.signature(secret: secret, method: method, target: target, timestamp: t, nonce: nonce, body: body)
                s += "X-Relay-Timestamp: \(t)\r\nX-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(sig)\r\n"
            }
        }
        return s + "Content-Length: \(body.count)\r\n\r\n" + String(decoding: body, as: UTF8.self)
    }

    private func split(_ data: Data) -> (status: Int, body: Data) {
        let s = String(decoding: data, as: UTF8.self)
        let status = Int(s.split(separator: " ").dropFirst().first ?? "") ?? 0
        guard let r = s.range(of: "\r\n\r\n") else { return (status, Data()) }
        return (status, Data(s[r.upperBound...].utf8))
    }

    // MARK: Migration

    func testMigrationFoldsUnpairedViewingIntoTheWebLinkAndDropsDeadKeys() {
        defaults.set("existing-id", forKey: "prodlink.deviceId")
        defaults.set(true, forKey: "lan_allow_unpaired_read")
        defaults.set(["a", "b"], forKey: "lan.disabledPeers")

        LANSharedTabsService.migrateLANSettingsIfNeeded(defaults)

        XCTAssertTrue(defaults.bool(forKey: "lan_browser_view_only_enabled"))
        XCTAssertNil(defaults.object(forKey: "lan_allow_unpaired_read"))
        XCTAssertNil(defaults.object(forKey: "lan.disabledPeers"))
        XCTAssertNil(defaults.object(forKey: "lan_allow_legacy_unsigned"), "an existing install keeps its default")
        XCTAssertTrue(defaults.bool(forKey: LANSharedTabsService.settingsMigrationKey))
    }

    func testMigrationLeavesTheWebLinkAloneWhenUnpairedViewingWasOff() {
        defaults.set("existing-id", forKey: "prodlink.deviceId")
        defaults.set(false, forKey: "lan_allow_unpaired_read")
        LANSharedTabsService.migrateLANSettingsIfNeeded(defaults)
        XCTAssertNil(defaults.object(forKey: "lan_browser_view_only_enabled"))
        XCTAssertNil(defaults.object(forKey: "lan_allow_unpaired_read"))
    }

    func testFreshInstallStopsAcceptingUnsignedComputers() {
        LANSharedTabsService.migrateLANSettingsIfNeeded(defaults)
        XCTAssertEqual(defaults.object(forKey: "lan_allow_legacy_unsigned") as? Bool, false)
    }

    func testExistingChoiceForUnsignedComputersIsKept() {
        defaults.set(true, forKey: "lan_allow_legacy_unsigned")
        LANSharedTabsService.migrateLANSettingsIfNeeded(defaults)
        XCTAssertEqual(defaults.object(forKey: "lan_allow_legacy_unsigned") as? Bool, true)
    }

    func testMigrationRunsOnce() {
        defaults.set("existing-id", forKey: "prodlink.deviceId")
        LANSharedTabsService.migrateLANSettingsIfNeeded(defaults)
        defaults.set(true, forKey: "lan_allow_unpaired_read")
        LANSharedTabsService.migrateLANSettingsIfNeeded(defaults)
        XCTAssertEqual(defaults.object(forKey: "lan_allow_unpaired_read") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "lan_browser_view_only_enabled"))
    }

    // MARK: Health check

    func testHealthCheckTellsALinkedComputerItIsTrusted() throws {
        let service = host()
        let (status, body) = split(service.route(request: request("GET", "/peer/v1", deviceID: clientID)))
        XCTAssertEqual(status, 200)
        let report = try JSONDecoder().decode(PeerHealthReport.self, from: body)
        XCTAssertTrue(report.trustsYou)
        XCTAssertTrue(report.sharesVariablesWithYou)
        XCTAssertTrue(report.features.contains("unlink"))
        XCTAssertFalse(report.version.isEmpty)
    }

    func testHealthCheckReportsVariablesOffForThatComputer() throws {
        let service = host(sharesVariables: false)
        let (_, body) = split(service.route(request: request("GET", "/peer/v1", deviceID: clientID)))
        let report = try JSONDecoder().decode(PeerHealthReport.self, from: body)
        XCTAssertTrue(report.trustsYou)
        XCTAssertFalse(report.sharesVariablesWithYou)
    }

    func testHealthCheckTellsAStrangerItIsNotTrusted() throws {
        let service = host()
        let (status, body) = split(service.route(request: request("GET", "/peer/v1", deviceID: "STRANGER", sign: false)))
        XCTAssertEqual(status, 200)
        let report = try JSONDecoder().decode(PeerHealthReport.self, from: body)
        XCTAssertFalse(report.trustsYou)
        XCTAssertFalse(report.sharesVariablesWithYou)
    }

    func testHealthCheckIsClosedWhileSharingIsOff() {
        defaults.set(false, forKey: "lan_sharing_enabled")
        let service = host()
        XCTAssertEqual(split(service.route(request: request("GET", "/peer/v1", deviceID: clientID))).status, 404)
    }

    func testHealthAnswersMapToOneStatus() throws {
        let trusted = try JSONEncoder().encode(PeerHealthReport(version: "2.3.0", features: [], trustsYou: true, sharesVariablesWithYou: true))
        let untrusted = try JSONEncoder().encode(PeerHealthReport(version: "2.3.0", features: [], trustsYou: false, sharesVariablesWithYou: false))
        guard case .connected(let report) = PeerHealth.from(statusCode: 200, body: trusted) else {
            return XCTFail("expected connected")
        }
        XCTAssertEqual(report.version, "2.3.0")
        XCTAssertEqual(PeerHealth.from(statusCode: 200, body: untrusted), .doesNotTrustThisComputer)
        XCTAssertEqual(PeerHealth.from(statusCode: 401, body: nil), .doesNotTrustThisComputer)
        XCTAssertEqual(PeerHealth.from(statusCode: 404, body: nil), .olderRelay)
        XCTAssertEqual(PeerHealth.from(statusCode: 200, body: Data("nope".utf8)), .unreachable)
        XCTAssertEqual(PeerHealth.from(statusCode: nil, body: nil), .unreachable)
        XCTAssertEqual(PeerHealth.from(statusCode: 500, body: nil), .unreachable)
    }

    // MARK: Unlink

    func testUnlinkFromALinkedComputerDropsItsTrustAndSaysWhoDidIt() {
        let service = host()
        let body = Data(#"{"deviceName":"FOH Mac"}"#.utf8)
        let (status, _) = split(service.route(request: request("POST", "/pair/unlink", body: body, deviceID: clientID)))
        XCTAssertEqual(status, 200)
        XCTAssertNil(service.pairedDevices[clientID])
        XCTAssertNil(DevicePairingStore.load(from: defaults)[clientID])
        XCTAssertFalse(service.hasPairingSecret(for: clientID))
        XCTAssertEqual(service.unlinkedByPeer[clientID], "FOH Mac")
    }

    func testUnlinkFromAStrangerChangesNothing() {
        let service = host()
        let body = Data(#"{"deviceName":"Intruder"}"#.utf8)
        let (status, _) = split(service.route(request: request("POST", "/pair/unlink", body: body, deviceID: "STRANGER", sign: false)))
        XCTAssertEqual(status, 401)
        XCTAssertNotNil(service.pairedDevices[clientID])
        XCTAssertTrue(service.unlinkedByPeer.isEmpty)
    }

    func testUnlinkOfAComputerThatIsNotOnTheNetworkForgetsItHere() {
        let service = host()
        service.unlinkDevice(deviceId: clientID)
        XCTAssertNil(service.pairedDevices[clientID])
        XCTAssertFalse(service.hasPairingSecret(for: clientID))
    }

    func testUnblockForgetsABlockedComputerSoItCanAskAgain() {
        let blocked = DevicePairingStore.setEnabled(false, deviceId: "BLOCKED", deviceName: "Lobby", deviceKind: nil, in: [:])
        DevicePairingStore.save(blocked, to: defaults)
        let service = LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
        service.unblockDevice(deviceId: "BLOCKED")
        XCTAssertNil(service.pairedDevices["BLOCKED"])
    }

    func testUnblockLeavesALinkedComputerAlone() {
        let service = host()
        service.unblockDevice(deviceId: clientID)
        XCTAssertNotNil(service.pairedDevices[clientID])
    }

    // MARK: Page helpers

    func testGroupsSplitLinkedOnNetworkAndBlocked() {
        let now = Date()
        var paired = DevicePairingStore.setEnabled(true, deviceId: "B", deviceName: "beta", deviceKind: nil, in: [:])
        paired = DevicePairingStore.setEnabled(true, deviceId: "A", deviceName: "Alpha", deviceKind: nil, in: paired)
        paired = DevicePairingStore.setEnabled(false, deviceId: "X", deviceName: "Blocked", deviceKind: nil, in: paired)
        let peers = [
            peer("A", "Alpha", seen: now),
            peer("N", "New", seen: now),
            peer("N", "New", endpoint: "N-older", seen: now.addingTimeInterval(-30)),
            peer("X", "Blocked", seen: now),
        ]
        let groups = LinkedComputerGroups(paired: paired, peers: peers)
        XCTAssertEqual(groups.linked.map(\.deviceId), ["A", "B"])
        XCTAssertEqual(groups.blocked.map(\.deviceId), ["X"])
        XCTAssertEqual(groups.unlinkedPeers.map(\.endpointKey), ["N"], "one row per computer, the latest seen")
        XCTAssertNotNil(groups.peer(for: "A"))
        XCTAssertNil(groups.peer(for: "B"))
    }

    func testStatusLineCoversEachCase() {
        let report = PeerHealthReport(version: "2.3.0", features: [], trustsYou: true, sharesVariablesWithYou: true)
        func status(online: Bool = true, health: PeerHealth? = .connected(report), reconnect: Bool = false,
                    key: Bool = true, variables: Bool = true, battery: String? = nil, synced: Int = 0) -> LinkedComputerStatus {
            LinkedComputerStatus.make(isOnNetwork: online, health: health, needsReconnect: reconnect, hasPairingKey: key,
                                      sharesVariablesHere: variables, batteryNamesNotShared: battery,
                                      syncedTabCount: synced, mirroredTabCount: 0)
        }
        XCTAssertEqual(status(online: false).text, "Not on the network or sharing is off")
        XCTAssertEqual(status(online: false, key: false).tone, .warning)
        XCTAssertFalse(status(online: false, key: false).offersReconnect)
        XCTAssertEqual(status().text, "Connected · sharing everything")
        XCTAssertEqual(status(synced: 1).text, "Connected · sharing everything · 1 tab to edit together")
        XCTAssertEqual(status(variables: false).text, "Connected · variables off")
        XCTAssertEqual(status(battery: "turned off there").text, "Connected · battery names: turned off there")
        XCTAssertTrue(status(health: .doesNotTrustThisComputer).offersReconnect)
        XCTAssertTrue(status(reconnect: true).offersReconnect)
        XCTAssertEqual(status(key: false).tone, .warning)
        XCTAssertTrue(status(key: false).offersReconnect)
        XCTAssertTrue(status(health: .olderRelay).text.hasPrefix("Runs an older Relay"))
        XCTAssertEqual(status(health: .unreachable).text, "Not answering")
        XCTAssertEqual(status(health: nil).text, "Checking…")
    }

    private func peer(_ id: String, _ name: String, endpoint: String? = nil, seen: Date) -> LANSharedTabsService.Peer {
        LANSharedTabsService.Peer(endpointKey: endpoint ?? id, deviceId: id, deviceName: name, deviceKind: nil,
                                  requiresPairing: true, host: "192.0.2.1", port: 38475, lastSeen: seen)
    }
}
