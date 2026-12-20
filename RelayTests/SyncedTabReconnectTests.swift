//
//  SyncedTabReconnectTests.swift
//  RelayTests
//
//  A joined computer lost the host of a synced tab and finds it again. Whichever side was
//  edited meanwhile wins; when both were, Relay asks.
//
//  Nothing here opens a connection: requests are caught by `SentRequestRecorder` or go straight
//  to `route(request:)`, and settings and pairing keys live in throwaway stores.
//

import Network
import XCTest
@testable import Relay

@MainActor
final class SyncedTabReconnectTests: XCTestCase {
    private static let here = "BOH", host = "FOH"
    private static let tabID = UUID()

    /// The tab as it was when the connection dropped, edited by the host before that.
    private func sharedTab() -> DashboardTab {
        var tab = DashboardTab(name: "Stage", tiles: [])
        tab.id = Self.tabID
        tab.syncGroupID = "GROUP"
        tab.syncOwnerDeviceID = Self.host
        tab.syncRevision = 10
        tab.syncLastEditedAt = 1_000
        tab.syncLastEditedByDeviceID = Self.host
        tab.syncEditStamps = [Self.host: 1_000_000, Self.here: 900_000]
        return tab
    }

    private func edited(_ tab: DashboardTab, name: String, by device: String, at seconds: TimeInterval = 2_000) -> DashboardTab {
        var tab = tab
        var ledger = SyncRevisionLedger()
        tab.name = name
        ledger.stampEdit(&tab, deviceID: device, deviceName: device, at: Date(timeIntervalSince1970: seconds))
        return tab
    }

    private func outcome(local: DashboardTab, host: DashboardTab) -> SyncReconnect.Outcome {
        SyncReconnect.outcome(local: local, host: host, thisDeviceID: Self.here, hostDeviceID: Self.host)
    }

    // MARK: - Which side changed

    func testOnlyTheHostChanged() {
        let host = edited(sharedTab(), name: "Stage 2", by: Self.host)
        XCTAssertEqual(outcome(local: sharedTab(), host: host), .takeHost)
    }

    func testOnlyThisComputerChanged() {
        let local = edited(sharedTab(), name: "Stage 2", by: Self.here)
        XCTAssertEqual(outcome(local: local, host: sharedTab()), .keepLocal)
    }

    /// The host making more edits doesn't settle it: a higher version number isn't newer work.
    func testBothChangedAsks() {
        let local = edited(sharedTab(), name: "Mine", by: Self.here)
        let host = edited(edited(sharedTab(), name: "Theirs", by: Self.host), name: "Theirs 2", by: Self.host, at: 3_000)
        XCTAssertEqual(outcome(local: local, host: host), .ask)
    }

    func testTheSameChangeOnBothSidesNeedsNoQuestion() {
        let local = edited(sharedTab(), name: "Stage 2", by: Self.here)
        let host = edited(sharedTab(), name: "Stage 2", by: Self.host, at: 3_000)
        XCTAssertEqual(outcome(local: local, host: host), .takeHost)
    }

    /// A third computer's edit that only this one received still has to reach the host.
    func testAnotherComputersEditIsKept() {
        let local = edited(sharedTab(), name: "From the iPad", by: "IPAD")
        XCTAssertEqual(outcome(local: local, host: sharedTab()), .keepLocal)
    }

    // MARK: - Planning Center

    /// Both computers refresh their Planning Center lists on their own. That isn't an edit.
    func testPlanningCenterRefreshesNeedNoQuestion() {
        func refreshed(_ tab: DashboardTab, _ titles: [String], by device: String) -> DashboardTab {
            var tab = tab
            var ledger = SyncRevisionLedger()
            tab.pcoRundownSnapshotTitles = titles
            tab.pcoAllPositionAssignments = ["Vocals": titles[0]]
            ledger.stampEdit(&tab, deviceID: device, deviceName: device, at: Date(), countsAsEdit: false)
            return tab
        }
        XCTAssertEqual(sharedTab().syncEditHash(), refreshed(sharedTab(), ["Ann"], by: Self.here).syncEditHash())
        XCTAssertNotEqual(sharedTab().syncEditHash(), edited(sharedTab(), name: "Stage 2", by: Self.here).syncEditHash())

        let here = refreshed(sharedTab(), ["Ann"], by: Self.here), there = refreshed(sharedTab(), ["Ben"], by: Self.host)
        XCTAssertEqual(outcome(local: here, host: there), .takeHost)
        let editedThere = edited(there, name: "Stage 2", by: Self.host)
        XCTAssertEqual(outcome(local: here, host: editedThere), .takeHost)
        let editedHere = edited(here, name: "Stage 2", by: Self.here)
        XCTAssertEqual(outcome(local: editedHere, host: there), .keepLocal)
    }

    func testTheQuestionShowsWhenSomeoneLastEdited() {
        var tab = edited(sharedTab(), name: "Stage 2", by: Self.here, at: 2_000)
        tab.syncLastEditedAt = 9_000 // a Planning Center refresh later on
        XCTAssertEqual(tab.syncLastEditByAPerson, Date(timeIntervalSince1970: 2_000))
    }

    // MARK: - Tabs without edit times (Relay 2.4.0 and older)

    func testWithoutEditTimesTheLastEditorDecides() {
        func old(_ name: String, revision: Int, by device: String) -> DashboardTab {
            var tab = sharedTab()
            tab.name = name
            tab.syncEditStamps = [:]
            tab.syncRevision = revision
            tab.syncLastEditedByDeviceID = device
            return tab
        }
        XCTAssertEqual(outcome(local: old("A", revision: 10, by: Self.host), host: old("B", revision: 12, by: Self.host)), .takeHost,
                       "last edited on the host: nothing was changed here")
        XCTAssertEqual(outcome(local: old("B", revision: 12, by: Self.here), host: old("A", revision: 10, by: Self.here)), .keepLocal,
                       "the host still has an older edit made here")
        XCTAssertEqual(outcome(local: old("B", revision: 12, by: Self.here), host: old("C", revision: 11, by: Self.host)), .ask)
    }

    /// Sending a tab adds details to it, like its photos' ids, so the same version can look
    /// different on the two computers.
    func testTheSameVersionNeedsNoQuestion() {
        var local = sharedTab()
        local.tiles = [DashboardTileModel(id: UUID(), kind: .empty, modules: [
            DashboardModuleModel(kind: .image(ImageModuleModel()), order: 0, id: UUID())
        ], offset: .zero)]
        local.syncEditStamps = [:]
        local.syncLastEditedByDeviceID = Self.here
        var host = local
        var image = ImageModuleModel()
        image.relayFileHash = "ID"
        host.tiles[0].modules?[0].kind = .image(image)
        XCTAssertNotEqual(local.syncEditHash(), host.syncEditHash())
        XCTAssertEqual(outcome(local: local, host: host), .takeHost)
    }

    // MARK: - Edit times

    func testEditTimesAreSavedButAreNotContent() throws {
        let tab = sharedTab()
        let copy = try JSONDecoder().decode(DashboardTab.self, from: JSONEncoder().encode(tab))
        XCTAssertEqual(copy.syncEditStamps, tab.syncEditStamps)
        var other = tab
        other.syncEditStamps = [:]
        XCTAssertEqual(tab.syncContentHash(), other.syncContentHash())
        XCTAssertEqual(tab.leavingSyncGroup().syncEditStamps, [:])
    }

    /// "Use FOH's Version", then Undo: the restored tab has to win over the one it replaced.
    func testUndoAfterTakingTheHostsVersionIsKept() {
        var ledger = SyncRevisionLedger()
        var mine = edited(sharedTab(), name: "Mine", by: Self.here)
        ledger.hold(mine)
        let theirs = edited(edited(sharedTab(), name: "A", by: Self.host), name: "B", by: Self.host, at: 3_000)
        ledger.hold(theirs)
        ledger.stampEdit(&mine, deviceID: Self.here, deviceName: Self.here, at: Date(timeIntervalSince1970: 4_000))
        XCTAssertGreaterThan(mine.syncRevision, theirs.syncRevision)
        XCTAssertEqual(outcome(local: mine, host: theirs), .keepLocal)
    }

    /// The same when this computer's clock was set back in between.
    func testEditTimesOnlyGoUp() {
        var tab = sharedTab()
        var ledger = SyncRevisionLedger()
        ledger.stampEdit(&tab, deviceID: Self.here, deviceName: Self.here, at: Date(timeIntervalSince1970: 1))
        XCTAssertGreaterThan(tab.syncEditStamps[Self.here] ?? 0, 900_000)
    }

    // MARK: - Between losing the host and settling

    private func makeService() -> LANSharedTabsService {
        let defaults = TestDefaults.make("SyncedTabReconnect", in: self)
        let secrets = InMemoryPairingSecretStore()
        var pairs: [String: PairedDevice] = [:]
        for device in [Self.host, "IPAD"] {
            pairs[device] = PairedDevice(deviceId: device, deviceName: device, deviceKind: nil, isEnabled: true, pairedAt: Date())
            secrets.setSecret(secret, for: device)
        }
        DevicePairingStore.save(pairs, to: defaults)
        let service = LANSharedTabsService(pairingSecretStore: secrets, defaults: defaults)
        for (device, port) in [(Self.host, UInt16(40001)), ("IPAD", 40002)] {
            service.addPeerForTesting(LANSharedTabsService.Peer(
                endpointKey: "127.0.0.1:\(port)", deviceId: device, deviceName: device, deviceKind: nil,
                requiresPairing: true, host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, lastSeen: Date()
            ))
        }
        service.markGroupAsJoined("GROUP", hostDeviceID: Self.host)
        return service
    }

    private let secret = Data(repeating: 7, count: 32)

    private func snapshot(revision: Int) -> SyncedTabSnapshot {
        SyncedTabSnapshot(
            groupID: "GROUP", tabName: "Stage", exportedTabJSON: Data("{}".utf8), schemaVersion: 1,
            version: SyncedTabVersion(revision: revision, editedAt: 1, editedByDeviceID: "X"),
            lastEditedByDeviceName: "X", hash: ""
        )
    }

    private func push(_ snapshot: SyncedTabSnapshot, from device: String, to service: LANSharedTabsService) throws {
        let body = try JSONEncoder().encode(snapshot)
        let path = "/syncedTab/push", timestamp = Int(Date().timeIntervalSince1970), nonce = UUID().uuidString
        let signature = LANRequestSigner.signature(
            secret: secret, method: "POST", target: path, timestamp: timestamp, nonce: nonce, body: body)
        let head = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: \(body.count)\r\n"
            + "X-Relay-Device-ID: \(device)\r\nX-Relay-Timestamp: \(timestamp)\r\n"
            + "X-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(signature)\r\n\r\n"
        _ = service.route(request: head + String(decoding: body, as: UTF8.self))
    }

    private func loseHost(_ service: LANSharedTabsService) {
        for _ in 0..<8 { service.updateJoinedGroups(visible: []) }
    }

    private func sendEdit(_ service: LANSharedTabsService, revision: Int) async -> [String] {
        SentRequestRecorder.start()
        defer { SentRequestRecorder.stop() }
        await service.pushSyncedSnapshot(
            groupID: "GROUP", tabName: "Stage", exportedTabJSON: Data("{}".utf8),
            version: SyncedTabVersion(revision: revision, editedAt: 1, editedByDeviceID: Self.here),
            lastEditedByDeviceName: Self.here
        )
        return SentRequestRecorder.sent.sorted()
    }

    /// Neither side's version may replace the other's before Relay has compared them.
    func testNothingPassesBetweenHostAndHereUntilCompared() async throws {
        let service = makeService()
        loseHost(service)
        service.updateJoinedGroups(visible: ["GROUP"])

        let sentBefore = await sendEdit(service, revision: 11)
        XCTAssertEqual(sentBefore, ["40002/syncedTab/push"], "other joined computers still get it")
        try push(snapshot(revision: 20), from: Self.host, to: service)
        XCTAssertTrue(service.consumePendingSyncedSnapshots().isEmpty)
        try push(snapshot(revision: 21), from: "IPAD", to: service)
        XCTAssertEqual(service.consumePendingSyncedSnapshots().map(\.version.revision), [21])

        service.finishReconnecting("GROUP", adopted: nil)
        let sentAfter = await sendEdit(service, revision: 22)
        XCTAssertEqual(sentAfter, ["40001/syncedTab/push", "40002/syncedTab/push"])
        try push(snapshot(revision: 23), from: Self.host, to: service)
        XCTAssertEqual(service.consumePendingSyncedSnapshots().map(\.version.revision), [23])
    }

    /// The same after Relay restarts or opens a dashboard, before the host has been seen.
    func testARestoredTabWaitsToBeCompared() async {
        let service = makeService()
        service.markGroupAsRestoredJoined("GROUP", hostDeviceID: Self.host)
        let sent = await sendEdit(service, revision: 11)
        XCTAssertEqual(sent, ["40002/syncedTab/push"])
        service.updateJoinedGroups(visible: ["GROUP"])
        XCTAssertTrue(service.reconnectedSyncGroupIDs.contains("GROUP"))
    }

    /// The host's version can have a lower number than the one it replaced here.
    func testTheHostsNextEditArrivesAfterTakingItsVersion() async throws {
        let service = makeService()
        loseHost(service)
        _ = await sendEdit(service, revision: 30)
        service.finishReconnecting("GROUP", adopted: snapshot(revision: 25))
        try push(snapshot(revision: 26), from: Self.host, to: service)
        XCTAssertEqual(service.consumePendingSyncedSnapshots().map(\.version.revision), [26])
    }

    /// A fetch that failed is tried again, until the versions have been compared.
    func testReconnectingIsTriedAgainUntilItWorks() {
        let service = makeService()
        loseHost(service)
        service.updateJoinedGroups(visible: ["GROUP"])
        service.clearReconnectSignal(for: "GROUP")
        service.updateJoinedGroups(visible: ["GROUP"])
        XCTAssertTrue(service.reconnectedSyncGroupIDs.contains("GROUP"))
        service.finishReconnecting("GROUP", adopted: nil)
        service.updateJoinedGroups(visible: ["GROUP"])
        XCTAssertFalse(service.reconnectedSyncGroupIDs.contains("GROUP"))
    }

    // MARK: - Asking

    func testTheQuestionWaitsForLiveModeToEnd() {
        XCTAssertEqual(LiveModeInterruptionPolicy.syncConflictPresentation(isLiveMode: true), .banner)
        XCTAssertEqual(LiveModeInterruptionPolicy.syncConflictPresentation(isLiveMode: false), .modal)
        XCTAssertEqual(
            LiveModeInterruptionPolicy.syncConflictBannerMessage(tabName: "Stage", hostName: "FOH"),
            "\u{201C}Stage\u{201D} was edited here and on FOH. This version stays on screen until you choose, after Live Mode."
        )
    }
}
