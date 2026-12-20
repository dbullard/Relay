import SwiftUI
import XCTest
@testable import Relay

/// Proof for `docs/audits/2026-12-20-linked-computers-sync-mirror-audit.md`.
///
/// Each test states how synced and mirrored tabs SHOULD behave. The ones wrapped in
/// `XCTExpectFailure` fail today: that is the finding. When a finding is fixed its test
/// reports an unexpected pass, and the wrapper comes off.
///
/// Nothing here opens a connection: requests go straight to `route(request:)`, and settings
/// and pairing keys live in throwaway stores.
@MainActor
final class SyncMirrorAuditTests: XCTestCase {
    private static let clientID = "AUDIT-CLIENT"
    private let secret = Data(repeating: 7, count: 32)
    private lazy var defaults: UserDefaults = TestDefaults.make("SyncMirrorAudit", in: self)

    // MARK: - Helpers

    private func makeService() -> LANSharedTabsService {
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: Self.clientID, deviceName: "Booth", deviceKind: nil, in: [:]),
            to: defaults
        )
        let store = InMemoryPairingSecretStore()
        store.setSecret(secret, for: Self.clientID)
        return LANSharedTabsService(pairingSecretStore: store, defaults: defaults)
    }

    private func request(_ target: String, method: String = "GET", body: Data = Data(), signed: Bool) -> String {
        var text = "\(method) \(target) HTTP/1.1\r\nHost: relay.local\r\n"
        if signed {
            let time = Int(Date().timeIntervalSince1970)
            let nonce = UUID().uuidString
            let signature = LANRequestSigner.signature(
                secret: secret, method: method, target: target, timestamp: time, nonce: nonce, body: body
            )
            text += "X-Relay-Device-Id: \(Self.clientID)\r\nX-Relay-Timestamp: \(time)\r\n"
            text += "X-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(signature)\r\n"
        }
        return text + "Content-Length: \(body.count)\r\n\r\n" + String(decoding: body, as: UTF8.self)
    }

    private func status(_ response: Data) -> String {
        String(decoding: response, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
    }

    private func host(_ service: LANSharedTabsService, group: String) {
        service.setSyncedTabs([(
            groupID: group, tabName: "Stage", exportedTabJSON: Data("{}".utf8),
            version: SyncedTabVersion(revision: 1, editedAt: 1, editedByDeviceID: service.localDeviceID),
            lastEditedByDeviceName: service.localDeviceName, tileCount: 0, moduleTypes: [], schemaVersion: 1
        )])
    }

    // MARK: - Photos

    /// P1. `SyncedFileCache` downloads with a bare `URLSession.data(from:)`, which is the
    /// unsigned request here. The same request signed is answered.
    func testPictureDownloadIsRefusedUnlessSigned() throws {
        let service = makeService()
        let picture = FileManager.default.temporaryDirectory.appendingPathComponent("audit-\(UUID().uuidString).jpg")
        try Data("picture".utf8).write(to: picture)
        defer { try? FileManager.default.removeItem(at: picture) }
        let hash = try XCTUnwrap(service.registerLocalFile(at: picture.path))

        XCTAssertTrue(status(service.route(request: request("/localFile/\(hash)", signed: false))).contains("401"))
        XCTAssertTrue(status(service.route(request: request("/localFile/\(hash)", signed: true))).contains("200"))
    }

    /// P4. The path in a synced picture tile belongs to the computer that added it. Asking any
    /// other computer to register it gives nothing, and that nothing replaces the picture's id.
    func testPicturePathFromAnotherComputerRegistersNothing() {
        XCTAssertNil(makeService().registerLocalFile(at: "/Users/someone-else/Pictures/logo.png"))
    }

    // MARK: - Leaving and losing the host

    /// L3. Any linked computer that stops syncing sends the stop message to everyone. Only the
    /// host's should count.
    func testOnlyTheHostCanEndASyncedTab() throws {
        let service = makeService()
        service.markGroupAsJoined("GROUP")
        let stop = try JSONEncoder().encode(
            SyncedTabStopPayload(groupID: "GROUP", deviceID: Self.clientID, deviceName: "iPad that only joined")
        )
        _ = service.route(request: request("/syncedTab/stop", method: "POST", body: stop, signed: true))
        XCTExpectFailure("L3: a computer that only joined can end the tab for everyone else")
        XCTAssertFalse(service.hostStoppedGroupIDs.contains("GROUP"))
    }

    /// L5. Opening tile settings pauses polling; after four seconds the host forgets the joined
    /// computer and answers 404, which makes it clear every value that came with the tab.
    func testValuesKeepComingWhileAJoinedComputerHasSettingsOpen() async throws {
        let service = makeService()
        service.liveSubscriberLifetime = .milliseconds(50)
        host(service, group: "GROUP")
        _ = service.route(request: request("/syncedTabs?joined=GROUP", signed: true))
        XCTAssertTrue(status(service.route(request: request("/syncedVariables/v1?groupID=GROUP", signed: true))).contains("200"))

        try await Task.sleep(for: .milliseconds(400))
        XCTExpectFailure("L5: the host stops answering once the joined computer pauses its tab polling")
        XCTAssertTrue(status(service.route(request: request("/syncedVariables/v1?groupID=GROUP", signed: true))).contains("200"))
    }

    // MARK: - Edits

    /// E4. Duplicate Tab copies the sync identity (`var newTab = sourceTab`, with a new id and
    /// name). The two copies share one entry in the "last content" table, so each pass sees
    /// both as edited. This repeats that bookkeeping on the real hash.
    func testTwoTabsInOneGroupNeverSettle() {
        var original = DashboardTab(name: "Stage", tiles: [])
        original.syncGroupID = "GROUP"
        original.syncIsOwner = true
        var copy = original
        copy.id = UUID()
        copy.name = "Stage Copy"
        var tabs = [original, copy]
        var lastHash = ["GROUP": original.syncContentHash()]

        for _ in 0..<5 {
            for index in tabs.indices {
                let hash = tabs[index].syncContentHash()
                if lastHash["GROUP"] != hash { tabs[index].syncRevision += 1 }
                lastHash["GROUP"] = hash
            }
        }
        XCTAssertEqual(tabs[0].syncRevision, 4, "bumped on every pass after the first, with no edit")
        XCTAssertEqual(tabs[1].syncRevision, 5, "bumped on every pass, with no edit")
    }

    /// E5. Undo puts back the whole tab, including its old version number. The second Undo in a
    /// row therefore offers the other computer an older version than it already has.
    func testSecondUndoInARowStillWins() {
        func version(_ revision: Int, at time: TimeInterval) -> SyncedTabVersion {
            SyncedTabVersion(revision: revision, editedAt: time, editedByDeviceID: "FOH")
        }
        // Version 10, then two edits (11, 12). Undo restores the stored version, then adds one.
        let firstUndo = version(11 + 1, at: 103)
        XCTAssertGreaterThan(firstUndo, version(12, at: 102))
        let secondUndo = version(10 + 1, at: 104)
        XCTExpectFailure("E5: the other computer keeps the first undo and sends it back")
        XCTAssertGreaterThan(secondUndo, firstUndo)
    }

    /// E7. The canvas size is left out of the fingerprint that detects edits.
    func testCanvasSizeChangeCountsAsAnEdit() {
        var tab = DashboardTab(name: "Stage", tiles: [])
        tab.canvasSize = CGSize(width: 1920, height: 1080)
        let before = tab.syncContentHash()
        tab.canvasSize = CGSize(width: 1280, height: 720)
        XCTExpectFailure("E7: a new canvas size isn't sent until something else changes")
        XCTAssertNotEqual(tab.syncContentHash(), before)
    }

    /// T3. Other tiles that use an audio input (RTA, spectrograph, dB reader) keep the input
    /// chosen on this computer. Live Transcription takes the other computer's.
    func testTranscriptionKeepsThisComputersMicrophone() {
        let tileID = UUID(), moduleID = UUID(), sourceID = UUID()
        func tab(microphone: String) -> DashboardTab {
            let source = LiveTranscriptionSourceConfig(
                id: sourceID, kind: .microphone, displayName: "Mic", deviceUID: microphone, color: CodableColor(.cyan)
            )
            let module = DashboardModuleModel(
                kind: .liveTranscription(LiveTranscriptionModuleModel(sources: [source])), order: 0, id: moduleID
            )
            return DashboardTab(name: "Stage", tiles: [
                DashboardTileModel(id: tileID, kind: .empty, modules: [module], offset: .zero)
            ])
        }
        let result = preservingLocalConnectionConfig(incoming: tab(microphone: "FOH-INPUT"), current: tab(microphone: "BOH-INPUT"))
        guard case .liveTranscription(let model)? = result.tiles.first?.modules?.first?.kind else {
            return XCTFail("the tile kept its kind")
        }
        XCTExpectFailure("T3: an edit on another computer changes which microphone this one listens to")
        XCTAssertEqual(model.sources.first?.deviceUID, "BOH-INPUT")
    }
}
