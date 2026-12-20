import Network
import SwiftUI
import XCTest
@testable import Relay

/// Proof for `docs/audits/2026-12-20-linked-computers-sync-mirror-audit.md`.
///
/// Each test states how synced and mirrored tabs should behave. One still wrapped in
/// `XCTExpectFailure` is a finding that hasn't been fixed yet.
///
/// Nothing here opens a connection: requests go straight to `route(request:)` or are caught by
/// `SentRequestRecorder`, and settings and pairing keys live in throwaway stores.
@MainActor
final class SyncedTabReliabilityTests: XCTestCase {
    private static let clientID = "AUDIT-CLIENT"
    private let secret = Data(repeating: 7, count: 32)
    private lazy var defaults: UserDefaults = TestDefaults.make("SyncedTabReliability", in: self)

    // MARK: - Helpers

    private func makeService() -> LANSharedTabsService {
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: Self.clientID, deviceName: "Booth", deviceKind: nil, in: [:]),
            to: defaults
        )
        let store = InMemoryPairingSecretStore()
        store.setSecret(secret, for: Self.clientID)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("audit-files-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return LANSharedTabsService(pairingSecretStore: store, defaults: defaults, files: SyncedFileCache(folder: folder))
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
        let hash = try XCTUnwrap(service.files.keep(picture.path))

        XCTAssertTrue(status(service.route(request: request("/localFile/\(hash)", signed: false))).contains("401"))
        XCTAssertTrue(status(service.route(request: request("/localFile/\(hash)", signed: true))).contains("200"))
    }

    /// P1. The request the tiles now use carries this computer's signature.
    func testPictureRequestIsSignedForTheHost() throws {
        let service = makeService()
        advertise("GROUP", by: peer(Self.clientID, port: 38475), to: service)
        let request = try XCTUnwrap(service.syncedFileRequest(groupID: "GROUP", path: "localPersonPhoto/Ann Lee.jpg"))
        XCTAssertEqual(request.url?.absoluteString, "http://127.0.0.1:38475/localPersonPhoto/Ann%20Lee.jpg")
        let header = { (name: String) in request.value(forHTTPHeaderField: name) ?? "" }
        XCTAssertEqual(header("X-Relay-Signature"), LANRequestSigner.signature(
            secret: secret, method: "GET", target: "/localPersonPhoto/Ann%20Lee.jpg",
            timestamp: try XCTUnwrap(Int(header("X-Relay-Timestamp"))), nonce: header("X-Relay-Nonce"), body: Data()
        ))
    }

    /// P4. The path in a synced picture tile belongs to the computer that added it. Another
    /// computer passes the picture's id on; the one that has the file gives it a fresh id.
    func testPictureIdSurvivesAnEditOnAnotherComputer() {
        func tab(hash: String?) -> DashboardTab {
            var image = ImageModuleModel()
            image.cachedFilePath = "/Users/someone-else/logo.png"
            image.relayFileHash = hash
            return DashboardTab(name: "Stage", tiles: [
                DashboardTileModel(id: UUID(), kind: .empty, modules: [
                    DashboardModuleModel(kind: .image(image), order: 0, id: UUID())
                ], offset: .zero)
            ])
        }
        func stampedHash(_ tab: DashboardTab, register: (String) -> String?) -> String? {
            guard case .image(let image)? = SyncedPictureStamp.stamping(tab, id: { path, _ in register(path) }).tiles.first?.modules?.first?.kind
            else { return nil }
            return image.relayFileHash
        }
        XCTAssertEqual(stampedHash(tab(hash: "ID"), register: { _ in nil }), "ID")
        XCTAssertEqual(stampedHash(tab(hash: "OLD"), register: { _ in "NEW" }), "NEW")
    }

    /// Clearing a picture on a joined computer has to drop its id too, or it comes back.
    func testClearingAPictureDropsItsId() {
        var image = ImageModuleModel()
        image.relayFileHash = "ID"
        image.setPicture(displayName: "logo.png", cachedFilePath: "/tmp/logo.png")
        XCTAssertNil(image.relayFileHash, "the new picture has no id yet")
        image.relayFileHash = "ID"
        image.setPicture(displayName: nil, cachedFilePath: nil)
        XCTAssertNil(image.relayFileHash)
        XCTAssertNil(image.cachedFilePath)

        var person = PersonTileModel(name: "Ann", role: "Vocals", initials: "A")
        person.backgroundImageName = "/tmp/ann.png"
        person.relayBackgroundImageHash = "ID"
        person.setPhoto(path: nil)
        XCTAssertNil(person.backgroundImageName)
        XCTAssertNil(person.relayBackgroundImageHash)
    }

    // MARK: - Leaving and losing the host

    /// L3. Any linked computer could end the tab for everyone. Only the host's message counts.
    func testOnlyTheHostCanEndASyncedTab() throws {
        let service = makeService()
        let stop = try JSONEncoder().encode(
            SyncedTabStopPayload(groupID: "GROUP", deviceID: "FOH", deviceName: "Says it's FOH")
        )
        service.markGroupAsJoined("GROUP", hostDeviceID: "FOH")
        _ = service.route(request: request("/syncedTab/stop", method: "POST", body: stop, signed: true))
        XCTAssertFalse(service.hostStoppedGroupIDs.contains("GROUP"), "the sender is who signed it, not who it says it is")

        service.markGroupAsJoined("GROUP", hostDeviceID: Self.clientID)
        _ = service.route(request: request("/syncedTab/stop", method: "POST", body: stop, signed: true))
        XCTAssertTrue(service.hostStoppedGroupIDs.contains("GROUP"))
    }

    /// L1, L2. Every tab that lost its host is remembered, once each, until it's dealt with.
    func testEveryTabThatLostItsHostIsReported() {
        var notices = SyncHostLostNotices()
        XCTAssertEqual(notices.add(["A"]), ["A"])
        XCTAssertEqual(notices.add(["A", "B"]), ["B"])
        XCTAssertEqual(notices.groupIDs, ["A", "B"])
        notices.remove("A")
        XCTAssertEqual(notices.groupIDs, ["B"])
    }

    /// L1. Live Mode gets a banner; the window waits until Live Mode ends.
    func testLostHostNeverOpensAWindowInLiveMode() {
        XCTAssertEqual(LiveModeInterruptionPolicy.hostLostPresentation(isLiveMode: true), .banner)
        XCTAssertEqual(LiveModeInterruptionPolicy.hostLostPresentation(isLiveMode: false), .modal)
        XCTAssertEqual(
            LiveModeInterruptionPolicy.hostLostBannerMessage(tabNames: ["Stage"]),
            "\u{201C}Stage\u{201D} isn\u{2019}t updating. It stays on screen."
        )
        XCTAssertEqual(
            LiveModeInterruptionPolicy.hostLostBannerMessage(tabNames: ["Stage", "Band"]),
            "2 shared tabs aren\u{2019}t updating. They stay on screen."
        )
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
        XCTAssertTrue(status(service.route(request: request("/syncedVariables/v1?groupID=GROUP", signed: true))).contains("200"))
    }

    // MARK: - Edits

    /// E4. Two tabs in one sync group both look edited forever. A copy starts outside it.
    func testACopyOfASyncedTabIsNotSynced() {
        var tab = DashboardTab(name: "Stage", tiles: [])
        tab.syncGroupID = "GROUP"
        tab.syncIsOwner = true
        tab.syncOwnerDeviceID = "FOH"
        tab.syncOwnerDeviceName = "FOH"
        tab.syncRevision = 12
        tab.syncLastEditedAt = 5
        tab.syncLastEditedByDeviceID = "FOH"
        tab.syncLastEditedByDeviceName = "FOH"
        tab.syncEditStamps = ["FOH": 5]
        var plain = DashboardTab(name: "Stage", tiles: [])
        plain.id = tab.id
        XCTAssertEqual(tab.leavingSyncGroup(), plain)
    }

    /// E5. Undo puts back the whole tab, including its old version number. The next version
    /// still has to beat everything the other computer has seen.
    func testSecondUndoInARowStillWins() {
        var ledger = SyncRevisionLedger()
        XCTAssertEqual(ledger.next(after: 10, for: "GROUP"), 11)
        XCTAssertEqual(ledger.next(after: 11, for: "GROUP"), 12)
        XCTAssertEqual(ledger.next(after: 11, for: "GROUP"), 13, "first Undo restores version 11")
        XCTAssertEqual(ledger.next(after: 10, for: "GROUP"), 14, "second Undo restores version 10")
        ledger.note(20, for: "GROUP")
        XCTAssertEqual(ledger.next(after: 10, for: "GROUP"), 21, "Undo after the other computer's edit")
        XCTAssertEqual(ledger.next(after: 3, for: "OTHER"), 4)
    }

    /// E2. Two edits at once get the same number. Both computers have to pick the same one.
    func testSimultaneousEditsSettleOnOneVersion() {
        func snapshot(_ device: String, at time: TimeInterval) -> SyncedTabSnapshot {
            SyncedTabSnapshot(
                groupID: "GROUP", tabName: "Stage", exportedTabJSON: Data(), schemaVersion: 1,
                version: SyncedTabVersion(revision: 11, editedAt: time, editedByDeviceID: device),
                lastEditedByDeviceName: device, hash: ""
            )
        }
        func tab(_ snapshot: SyncedTabSnapshot, isHost: Bool) -> DashboardTab {
            var tab = DashboardTab(name: "Stage", tiles: [])
            tab.syncGroupID = "GROUP"
            tab.syncIsOwner = isHost
            return SyncedTabSnapshotCompatibility.applying(snapshot, to: tab, preserving: tab)
        }
        let foh = snapshot("FOH", at: 101), boh = snapshot("BOH", at: 100)
        XCTAssertTrue(SyncedTabSnapshotCompatibility.replaces(tab(boh, isHost: false), with: foh))
        XCTAssertFalse(SyncedTabSnapshotCompatibility.replaces(tab(foh, isHost: true), with: boh))
    }

    /// E7. The canvas size was left out of the fingerprint that detects edits. On the computer
    /// that shares the tab it counts now; the copy compared between computers still leaves it out.
    func testCanvasSizeChangeCountsAsAnEdit() {
        var tab = DashboardTab(name: "Stage", tiles: [])
        tab.syncGroupID = "GROUP"
        tab.syncIsOwner = true
        tab.canvasSize = CGSize(width: 1920, height: 1080)
        let before = tab.syncChangeHashes().content
        tab.canvasSize = CGSize(width: 1280, height: 720)
        XCTAssertNotEqual(tab.syncChangeHashes().content, before)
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
        XCTAssertEqual(model.sources.first?.deviceUID, "BOH-INPUT")
    }

    /// T3. A console this computer doesn't have never replaces the one chosen here. One it does
    /// have still follows.
    func testConsoleMetersKeepAConsoleThisComputerHas() {
        let tileID = UUID(), moduleID = UUID(), here = UUID(), elsewhere = UUID()
        func tab(_ console: UUID?) -> DashboardTab {
            var meters = ConsoleMetersModuleModel()
            meters.deviceID = console
            return DashboardTab(name: "Stage", tiles: [
                DashboardTileModel(id: tileID, kind: .empty, modules: [
                    DashboardModuleModel(kind: .consoleMeters(meters), order: 0, id: moduleID)
                ], offset: .zero)
            ])
        }
        func result(incoming: UUID?, hasIncoming: Bool) -> UUID? {
            let merged = preservingLocalConnectionConfig(
                incoming: tab(incoming), current: tab(here), hasDevice: { $0 == here || hasIncoming }
            )
            guard case .consoleMeters(let meters)? = merged.tiles.first?.modules?.first?.kind else { return nil }
            return meters.deviceID
        }
        XCTAssertEqual(result(incoming: elsewhere, hasIncoming: false), here)
        XCTAssertEqual(result(incoming: elsewhere, hasIncoming: true), elsewhere)
    }

    // MARK: - Mirror

    /// M1. The host's synced tabs can be watched. A joined copy isn't offered a second time.
    func testHostOffersItsSyncedTabsAsMirrors() {
        var tab = DashboardTab(name: "Stage", tiles: [])
        XCTAssertNotNil(tab.mirrorOffer)
        tab.syncGroupID = "GROUP"
        XCTAssertNil(tab.mirrorOffer)
        tab.syncIsOwner = true
        XCTAssertNotNil(tab.mirrorOffer)
    }

    /// M1. A mirrored tab can be copied to the computer watching it. That copy must not claim to
    /// be the host of the synced tab.
    func testAMirroredSyncedTabDoesNotCarryItsSyncGroup() {
        var tab = DashboardTab(name: "Stage", tiles: [])
        tab.syncGroupID = "GROUP"
        tab.syncIsOwner = true
        XCTAssertNil(tab.mirrorOffer?.syncGroupID)
        XCTAssertEqual(tab.mirrorOffer?.syncIsOwner, false)
        XCTAssertEqual(tab.mirrorOffer?.id, tab.id, "watching computers find it by its id")
    }

    // MARK: - Who is told

    /// X1. A tab's contents, who is editing it and the stop message go to linked computers only.
    func testOnlyLinkedComputersAreSentSyncedTabs() async {
        let service = makeService()
        service.addPeerForTesting(peer(Self.clientID, port: 40001))
        service.addPeerForTesting(peer("STRANGER", port: 40002))
        service.markGroupAsJoined("GROUP")
        SentRequestRecorder.start()
        defer { SentRequestRecorder.stop() }

        await service.pushSyncedSnapshot(
            groupID: "GROUP", tabName: "Stage", exportedTabJSON: Data("{}".utf8),
            version: SyncedTabVersion(revision: 1, editedAt: 1, editedByDeviceID: "A"), lastEditedByDeviceName: "A"
        )
        await service.pushPresence(SyncedPresencePayload(deviceID: "A", deviceName: "A", editingByGroup: [:]))
        await service.pushSyncStop(groupID: "GROUP")

        XCTAssertEqual(SentRequestRecorder.sent, [
            "40001/syncedTab/push", "40001/syncedPresence", "40001/syncedTab/stop"
        ])
    }

    /// X2. Only the host may be asked to link. Any other computer is asked for the tab only if
    /// it's linked already.
    func testReconnectAsksTheHostThenLinkedComputers() {
        let service = makeService()
        service.addPeerForTesting(peer("STRANGER", port: 40001))
        service.addPeerForTesting(peer(Self.clientID, port: 40002))
        XCTAssertEqual(service.snapshotSources(for: "GROUP").map(\.deviceId), [Self.clientID])

        advertise("GROUP", by: peer("NEW-HOST", port: 40003), to: service)
        XCTAssertEqual(service.snapshotSources(for: "GROUP").map(\.deviceId), ["NEW-HOST", Self.clientID])
    }

    // MARK: - Buttons

    /// T1. A press on a joined computer reaches the host, which says what became of it.
    func testAButtonPressFromALinkedComputerReachesTheHost() throws {
        let service = makeService()
        let press = ForwardedButtonPress(groupID: "GROUP", moduleID: UUID(), buttonID: UUID(), fromDeviceName: "Someone else")
        let body = try JSONEncoder().encode(press)
        func send(signed: Bool = true) -> String {
            status(service.route(request: request("/automation/buttonPress/v1", method: "POST", body: body, signed: signed)))
        }
        var received: [ForwardedButtonPress] = []
        for (answer, code) in [(ButtonPressAnswer.ran, "202"), (.nothingLinked, "200"), (.refused, "409")] {
            service.onForwardedButtonPress = { received.append($0); return answer }
            XCTAssertTrue(send().contains(code))
        }
        XCTAssertEqual(received.count, 3)
        XCTAssertEqual(received.first?.buttonID, press.buttonID)
        XCTAssertEqual(received.first?.fromDeviceName, "Booth", "The name this computer knows it by")
        XCTAssertTrue(send(signed: false).contains("401"))
        XCTAssertEqual(received.count, 3)
    }

    func testAButtonPressGoesOnlyToTheHost() async {
        let service = makeService()
        SentRequestRecorder.start()
        defer { SentRequestRecorder.stop() }
        service.addPeerForTesting(peer("FOH", port: 40001))
        service.addPeerForTesting(peer("LOBBY", port: 40002))
        let press = ForwardedButtonPress(groupID: "GROUP", moduleID: UUID(), buttonID: UUID())
        // The recorder answers 200: nothing on this button.
        let answer = await service.sendButtonPress(press, toDeviceID: "FOH", hostName: "FOH")
        XCTAssertEqual(answer, .nothingLinked)
        XCTAssertEqual(SentRequestRecorder.sent, ["40001/automation/buttonPress/v1"])
        let gone = await service.sendButtonPress(press, toDeviceID: "BOH", hostName: "BOH")
        XCTAssertEqual(gone, .notDelivered("BOH isn\u{2019}t on the network."))
        XCTAssertEqual(SentRequestRecorder.sent.count, 1)
    }

    func testLinkedComputersLearnWhichButtonsRunSomething() throws {
        let service = makeService()
        host(service, group: "GROUP")
        let button = UUID()
        service.automatedButtonIDs = { $0 == "GROUP" ? [button] : [] }
        func told(signed: Bool) throws -> [String: Set<UUID>]? {
            let response = String(decoding: service.route(request: request("/syncedTabs", signed: signed)), as: UTF8.self)
            let body = try XCTUnwrap(response.components(separatedBy: "\r\n\r\n").last)
            return try JSONDecoder().decode(SyncedTabsResponse.self, from: Data(body.utf8)).automatedButtonIDsByGroupID
        }
        XCTAssertEqual(try told(signed: true), ["GROUP": [button]])
        XCTAssertNil(try told(signed: false))
    }

    private func peer(_ deviceID: String, port: UInt16) -> LANSharedTabsService.Peer {
        LANSharedTabsService.Peer(
            endpointKey: "127.0.0.1:\(port)", deviceId: deviceID, deviceName: deviceID, deviceKind: nil,
            requiresPairing: true, host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, lastSeen: Date()
        )
    }

    private func advertise(_ groupID: String, by host: LANSharedTabsService.Peer, to service: LANSharedTabsService) {
        service.addPeerForTesting(host)
        service.receiveSyncedManifestsForTesting([SyncedTabManifest(
            groupID: groupID, tabName: "Stage", deviceID: host.deviceId, deviceName: host.deviceId,
            version: SyncedTabVersion(revision: 1, editedAt: 1, editedByDeviceID: host.deviceId),
            summary: SyncedTabManifest.Summary(tileCount: 0, moduleTypes: [])
        )], from: host.endpointKey)
    }
}

/// Catches every `URLSession.shared` request, notes where it was going and answers 200, so
/// nothing leaves this computer.
nonisolated final class SentRequestRecorder: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _sent: [String] = []

    static var sent: [String] { lock.withLock { _sent } }
    static func start() { lock.withLock { _sent = [] }; URLProtocol.registerClass(self) }
    static func stop() { URLProtocol.unregisterClass(self) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.lock.withLock { Self._sent.append("\(url.port ?? 0)\(url.path)") }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
