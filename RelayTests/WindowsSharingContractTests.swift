import CryptoKit
import XCTest
@testable import Relay

/// Relay for Windows (`windows/`) shares tabs with Macs in the same way Macs do with each other. Its
/// tests keep `sharing-from-windows.json` equal to what it sends; these check that the Mac app reads it,
/// and that `sharing-from-mac.json`, which the Windows tests read, is what a Mac sends.
@MainActor
final class WindowsSharingContractTests: XCTestCase {
    /// This test's own settings store, so nothing here touches Relay's real settings.
    private lazy var defaults: UserDefaults = TestDefaults.make("WindowsSharingContract", in: self)

    private func fixture(_ name: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func data(_ part: Any?) throws -> Data {
        try JSONSerialization.data(withJSONObject: XCTUnwrap(part))
    }

    private func read<T: Decodable>(_ type: T.Type, _ part: Any?) throws -> T {
        try JSONDecoder().decode(type, from: data(part))
    }

    private func key(_ base64: String?) throws -> Curve25519.KeyAgreement.PrivateKey {
        try .init(rawRepresentation: XCTUnwrap(Data(base64Encoded: XCTUnwrap(base64))))
    }

    private func body(_ response: Data) throws -> Data {
        try response.suffix(from: XCTUnwrap(response.range(of: Data("\r\n\r\n".utf8))).upperBound)
    }

    private func status(_ response: Data) -> String {
        String(decoding: response, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
    }

    func testMakesTheSameKeysCodeAndSignature() throws {
        let keys = try XCTUnwrap(fixture("sharing-from-windows")["keys"] as? [String: String])
        let joiner = LANPairingKeyAgreement.KeyPair(privateKey: try key(keys["joinerPrivateKey"]))
        let host = LANPairingKeyAgreement.KeyPair(privateKey: try key(keys["hostPrivateKey"]))
        XCTAssertEqual(joiner.publicBase64, keys["joinerPublicKey"])
        XCTAssertEqual(host.publicBase64, keys["hostPublicKey"])

        let secret = try LANPairingKeyAgreement.deriveSecret(
            privateKey: host.privateKey, peerPublicBase64: joiner.publicBase64, requestId: XCTUnwrap(keys["requestId"]))
        XCTAssertEqual(secret.base64EncodedString(), keys["secret"])
        XCTAssertEqual(
            LANPairingKeyAgreement.shortAuthString(
                joinerPublicBase64: joiner.publicBase64, hostPublicBase64: host.publicBase64, secret: secret),
            keys["code"])
        XCTAssertEqual(
            LANRequestSigner.signature(
                secret: secret, method: "POST", target: "/syncedTab/push?a=1%2C2", timestamp: 1_700_000_000, nonce: "nonce-1",
                body: Data(try XCTUnwrap(keys["signedBody"]).utf8)),
            keys["signature"])
    }

    /// A PC asks to link, a person approves it here, and then the PC sends an edited tab and what it has selected.
    func testLinksAWindowsPCAndTakesItsEdits() throws {
        let sent = try fixture("sharing-from-windows")
        let keys = try XCTUnwrap(sent["keys"] as? [String: String])
        let request = try XCTUnwrap(sent["pairRequest"] as? [String: Any])
        let pcID = try XCTUnwrap(request["deviceId"] as? String)
        let store = InMemoryPairingSecretStore()
        let service = LANSharedTabsService(pairingSecretStore: store, defaults: defaults)

        func post(_ path: String, _ part: Any?, signWith secret: Data? = nil) throws -> Data {
            let body = try data(part)
            var text = "POST \(path) HTTP/1.1\r\nHost: relay.local\r\nX-Relay-Device-Id: \(pcID)\r\n"
            if let secret {
                let now = Int(Date().timeIntervalSince1970)
                let nonce = UUID().uuidString
                let signature = LANRequestSigner.signature(
                    secret: secret, method: "POST", target: path, timestamp: now, nonce: nonce, body: body)
                text += "X-Relay-Timestamp: \(now)\r\nX-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(signature)\r\n"
            }
            text += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n" + String(decoding: body, as: UTF8.self)
            return service.route(request: text)
        }

        let answer = try XCTUnwrap(
            JSONSerialization.jsonObject(with: body(post("/pair/request", request))) as? [String: String])
        XCTAssertEqual(answer["status"], "pending")
        let pending = try XCTUnwrap(service.pendingPairingRequests.first)
        XCTAssertEqual(pending.payload.deviceName, "Booth PC")
        let secret = try LANPairingKeyAgreement.deriveSecret(
            privateKey: key(keys["joinerPrivateKey"]), peerPublicBase64: XCTUnwrap(answer["hostPublicKey"]), requestId: "R1")
        service.approvePairingRequest(pending)
        XCTAssertEqual(store.secret(for: pcID), secret)

        let snapshot = try read(SyncedTabSnapshot.self, sent["syncedTab"])
        service.markGroupAsJoined(snapshot.groupID)
        XCTAssertTrue(status(try post("/syncedTab/push", sent["syncedTab"])).contains("401"), "unsigned")
        let pushed = try post("/syncedTab/push", sent["syncedTab"], signWith: secret)
        XCTAssertTrue(status(pushed).contains("200"))
        XCTAssertTrue(String(decoding: pushed, as: UTF8.self).contains("\"applied\":true"))
        XCTAssertEqual(service.pendingSyncedSnapshots.first?.version, snapshot.version)
        XCTAssertTrue(status(try post("/syncedPresence", sent["syncedPresence"], signWith: secret)).contains("200"))
    }

    func testReadsTheTabsAWindowsPCShares() throws {
        let sent = try fixture("sharing-from-windows")
        let snapshot = try read(SyncedTabSnapshot.self, sent["syncedTab"])
        let tab = try JSONDecoder().decode(DashboardTab.self, from: snapshot.exportedTabJSON)
        XCTAssertEqual(tab.name, "Stage")
        XCTAssertEqual(tab.syncGroupID, snapshot.groupID)
        XCTAssertTrue(tab.syncIsOwner)
        XCTAssertEqual(tab.syncOwnerDeviceName, "Booth PC")
        XCTAssertEqual(tab.syncRevision, snapshot.version.revision)
        XCTAssertEqual(tab.tiles.map(\.name), ["Notes"])

        let list = try read(SyncedTabsResponse.self, sent["syncedTabs"])
        let manifest = try XCTUnwrap(list.manifests.first)
        XCTAssertEqual(manifest.groupID, snapshot.groupID)
        XCTAssertEqual(manifest.version, snapshot.version)
        XCTAssertEqual(manifest.summary.tileCount, 1)
        XCTAssertEqual(list.liveSubscribersByGroupID?[snapshot.groupID], ["MAC-1"])

        let presence = try read(SyncedPresencePayload.self, sent["syncedPresence"])
        XCTAssertEqual(presence.deviceName, "Booth PC")
        XCTAssertEqual(presence.editingByGroup[snapshot.groupID], tab.tiles.map(\.id.uuidString))

        guard case .connected = PeerHealth.from(statusCode: 200, body: try data(sent["health"])) else {
            return XCTFail("a linked PC should show as connected")
        }

        let offered = try XCTUnwrap(read([LANSharedTabManifest].self, sent["sharedTabs"]).first)
        XCTAssertEqual(offered.deviceKind, .windowsPC)
        XCTAssertEqual(offered.tabName, "Stage")
        let payload = try read(LANSharedTabPayload.self, sent["sharedTab"])
        XCTAssertEqual(payload.shareId, offered.shareId)
        let bundle = try read(LANSharedTabImportBundle.self, sent["sharedTabBundle"])
        XCTAssertEqual(try JSONDecoder().decode(DashboardTab.self, from: bundle.payload.exportedTabJSON).name, "Stage")
    }

    /// With one dashboard open on both, the PC and the Mac have to agree on which dashboard it is and who runs it.
    func testAgreesWithAWindowsPCOnWhoRunsTheAutomations() throws {
        let sent = try XCTUnwrap(fixture("sharing-from-windows")["automation"] as? [String: Any])
        let id = try XCTUnwrap(sent["dashboardID"] as? String)
        let dashboard = try XCTUnwrap(sent["dashboard"] as? [String: Any])
        let merged = try GlobalAutomationMerge.merged(
            tabs: read([DashboardTab].self, dashboard["tabs"]),
            universalGraph: read(DashboardGraph.self, dashboard["universalGraph"]))
        let parts = AutomationDashboardIdentity.parts(tabs: merged.tabs, universalGraph: merged.universalGraph)
        XCTAssertEqual(AutomationDashboardIdentity.dashboardID(of: parts), id)
        XCTAssertEqual(AutomationDashboardIdentity.fingerprint(of: parts), try XCTUnwrap(sent["fingerprint"] as? String))

        let claim = AutomationRunnerClaim(epoch: 3, since: 1_766_635_200.125)
        XCTAssertEqual(AutomationRunnerTXT.decodeClaim(sent["claim"] as? String), claim)
        XCTAssertEqual(sent["claim"] as? String, AutomationRunnerTXT.encode(claim))

        XCTAssertEqual(try read(AutomationHoldRequest.self, sent["hold"]), AutomationHoldRequest(dashboardID: id, isHeld: true))
        let fire = try read(ForwardedTriggerFire.self, sent["triggerFire"])
        XCTAssertEqual(fire.dashboardID, id)
        XCTAssertEqual(fire.kind, "osc")
        XCTAssertEqual(fire.number, 0.5)
        XCTAssertLessThan(abs(fire.timestamp.timeIntervalSince1970 - 1_798_000_000), 30_000_000, "counted from 2001, as Swift does")
        let word = try read(ForwardedWordTrigger.self, sent["wordTrigger"])
        XCTAssertEqual(word.dashboardID, id)
        XCTAssertEqual([word.phrase, word.sourceId, word.sourceName, word.matchedText], ["amen", "MIC", "Pastor", "Amen"])
        XCTAssertLessThan(abs(word.timestamp.timeIntervalSince1970 - 1_798_000_000), 30_000_000)
        XCTAssertEqual(try read(ForwardedButtonPress.self, sent["buttonPress"]).groupID, "G1")

        guard case .connected(let report) = PeerHealth.from(
            statusCode: 200, body: try data(fixture("sharing-from-windows")["health"])) else {
            return XCTFail("a linked PC should show as connected")
        }
        XCTAssertTrue(Set(LANSharedTabsService.triggerHandOffFeatures).isSubset(of: report.features))
    }

    func testReadsAWindowsPCsVariablesAndBatteryNames() throws {
        let sent = try fixture("sharing-from-windows")
        guard case .connected(let report) = PeerHealth.from(statusCode: 200, body: try data(sent["health"])) else {
            return XCTFail("a linked PC should show as connected")
        }
        XCTAssertTrue(report.sharesVariablesWithYou)
        XCTAssertTrue(Set(["variables", "batteryNames", "timecode"]).isSubset(of: report.features))

        let variable = try XCTUnwrap(read([LinkedDeviceVariable].self, sent["linkedVariables"]).first)
        XCTAssertEqual(variable.name, "song")

        let share = try XCTUnwrap(read([ConsoleBatteryNameShare].self, sent["batteryNames"]).first)
        let console = ExternalDeviceConfig(name: "Desk", kind: .audioConsole, host: "10.0.0.31", port: 10023)
        let receiver = ExternalDeviceConfig(name: "Mics", kind: .shureWireless, host: "10.0.0.20", port: 2202)
        XCTAssertEqual(share.consoleKey, console.batteryShareKey)
        let settings = share.settings(replacing: nil, devices: [console, receiver])
        XCTAssertTrue(settings.isEnabled)
        XCTAssertEqual(settings.nameLengthOverride, 10)
        XCTAssertEqual(settings.mappings.map(\.baseName), ["Wes"])
        XCTAssertEqual(settings.mappings.map(\.consoleChannel), [5])
        XCTAssertEqual(settings.mappings.map(\.shureDeviceID), [receiver.id])
        XCTAssertEqual(settings.mappings.map(\.linkedByName), [true])
        XCTAssertEqual(settings.removedPairs, ["6#\(receiver.id.uuidString)#3"])
        XCTAssertLessThan(abs(share.updatedAt.timeIntervalSince(Date(timeIntervalSince1970: 1_796_569_200))), 1, "counted from 2001")
    }

    func testWhatTheWindowsTestsReadIsWhatAMacSends() throws {
        let sent = try fixture("sharing-from-mac")

        func same<T: Codable>(_ type: T.Type, _ name: String) throws {
            let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(read(type, sent[name])))
            XCTAssertEqual(again as? NSObject, sent[name] as? NSObject, name)
        }
        try same(PeerHealthReport.self, "health")
        try same(SyncedTabsResponse.self, "syncedTabs")
        try same(SyncedTabSnapshot.self, "syncedTab")
        try same([LANSharedTabManifest].self, "sharedTabs")
    }
}
