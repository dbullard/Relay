//
//  SharedTabWordingTests.swift
//  RelayTests
//
//  What Relay says about shared tabs: whose a tab is, what stopping does to the others, and
//  why a tab couldn't be opened.
//

import Network
import XCTest
@testable import Relay

@MainActor
final class SharedTabWordingTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("SharedTabWording", in: self)

    // MARK: - The label on a tab

    func testTheTabSaysWhoseItIsAndWhetherItUpdates() {
        func badge(owner: Bool = false, _ state: SyncMirrorPresentation.SyncBadgeState, viewOnly: Bool = false) -> String? {
            SharedTabWording.badge(isOwner: owner, hostName: "FOH", state: state, isViewOnly: viewOnly)
        }
        XCTAssertEqual(badge(.subscriber), "From FOH")
        XCTAssertEqual(badge(.subscriber, viewOnly: true), "View only")
        XCTAssertEqual(badge(.orphaned), "Not connected")
        XCTAssertEqual(badge(.orphaned, viewOnly: true), "Not connected · View only")
        XCTAssertEqual(badge(.stale), "Not updating")
        XCTAssertNil(badge(owner: true, .owner))
        XCTAssertEqual(badge(owner: true, .owner, viewOnly: true), "View only")
        XCTAssertEqual(SharedTabWording.badge(isOwner: false, hostName: " ", state: .subscriber, isViewOnly: false), "From another computer")
    }

    // MARK: - Questions

    func testStoppingSaysWhoHasTheTabOpen() {
        let one = SharedTabWording.stopSharing(tabName: "Stage", openOn: ["BOH"])
        XCTAssertEqual(one.title, "Stop sharing “Stage”?")
        XCTAssertEqual(one.message, "BOH has it open. It keeps a copy but won’t get changes.")
        XCTAssertEqual(
            SharedTabWording.stopSharing(tabName: "Stage", openOn: ["BOH", "Lobby"]).message,
            "BOH and Lobby have it open. They keep a copy but won’t get changes.")
        XCTAssertEqual(
            SharedTabWording.stopSharing(tabName: "Stage", openOn: []).message,
            "No other computer has it open now. One that joined it keeps a copy but won’t get changes.")
    }

    func testDeletingASharedTabWarns() {
        let prompt = SharedTabWording.deleteShared(tabName: "Stage", openOn: ["BOH"])
        XCTAssertEqual(prompt.title, "Delete “Stage”?")
        XCTAssertEqual(prompt.message, "BOH has it open. It keeps a copy but won’t get changes. You can undo this.")
    }

    func testLeavingNamesTheOtherComputer() {
        let prompt = SharedTabWording.leave(tabName: "Stage", hostName: "FOH")
        XCTAssertEqual(prompt.title, "Leave “Stage”?")
        XCTAssertEqual(prompt.message, "It’s FOH’s tab. Keep a copy that no longer updates, or remove it from this computer. Nothing changes on FOH.")
    }

    func testTurningSharingOffWarnsOnlyWhenATabIsOpenElsewhere() {
        XCTAssertNil(SharedTabWording.turnOffSharing(openTabs: []))
        XCTAssertNil(SharedTabWording.turnOffSharing(openTabs: [("Stage", [])]))
        let prompt = SharedTabWording.turnOffSharing(openTabs: [("Stage", ["BOH"]), ("Band", ["BOH", "Lobby"]), ("Quiet", [])])
        XCTAssertEqual(prompt?.title, "Stop working with other computers?")
        XCTAssertEqual(prompt?.message, "BOH and Lobby have “Stage” and “Band” open from this computer. They keep a copy but won’t get changes until you turn this on again.")
    }

    // MARK: - Counts

    func testCountsSayWhatTheTabsAreFor() {
        XCTAssertEqual(SharedTabWording.tabCounts(toEdit: 1, toView: 2), "1 tab to edit together · 2 tabs to view")
        XCTAssertEqual(SharedTabWording.tabCounts(toEdit: 0, toView: 1), "1 tab to view")
        XCTAssertNil(SharedTabWording.tabCounts(toEdit: 0, toView: 0))
    }

    // MARK: - Other Computers

    private func toEdit(_ group: String, _ name: String, from device: String) -> SyncedTabManifest {
        SyncedTabManifest(
            groupID: group, tabName: name, deviceID: device, deviceName: device,
            version: SyncedTabVersion(revision: 1, editedAt: 1, editedByDeviceID: device), summary: .init(tileCount: 0, moduleTypes: []))
    }

    private func toView(_ id: String, _ name: String, from device: String) -> LANSharedTabManifest {
        LANSharedTabManifest(
            shareId: id, deviceId: device, deviceName: device, deviceKind: nil, referenceCanvasWidth: nil,
            referenceCanvasHeight: nil, updatedAt: 0, tabName: name, summary: .init(tileCount: 0, moduleTypes: []), hash: "")
    }

    func testOtherComputersListsEachComputerWithAReasonWhenItHasNothing() throws {
        let menu = OtherComputersMenu.make(
            linked: [("LOBBY", "Lobby"), ("FOH", "FOH"), ("STUDIO", "Studio"), ("KIDS", "Kids")],
            onNetwork: ["FOH", "LOBBY", "KIDS"],
            toEdit: [toEdit("G2", "Stage", from: "FOH"), toEdit("G1", "Band", from: "FOH")],
            toView: [toView("V1", "Stage", from: "FOH"), toView("V2", "Signs", from: "Guest Mac")],
            joinedFrom: ["KIDS"])
        XCTAssertNil(menu.note)
        XCTAssertEqual(menu.computers.map(\.name), ["FOH", "Guest Mac", "Kids", "Lobby", "Studio"])
        let foh = try XCTUnwrap(menu.computers.first)
        XCTAssertEqual(foh.toEdit.map(\.tabName), ["Band", "Stage"])
        XCTAssertEqual(foh.toView.map(\.tabName), ["Stage"])
        XCTAssertEqual(menu.computers.map(\.note), [
            nil, nil, "Its shared tabs are already open here", "Not sharing any tabs", "Not on the network"
        ])
    }

    func testOtherComputersSaysWhatToDoWithoutAnyComputer() {
        let menu = OtherComputersMenu.make(linked: [], onNetwork: [], toEdit: [], toView: [], joinedFrom: [])
        XCTAssertTrue(menu.computers.isEmpty)
        XCTAssertEqual(menu.note, "No linked computers yet. Link one in Settings › Linked Computers.")
    }

    // MARK: - L6: a tab that can't be opened

    func testEachProblemSaysWhatToDo() {
        let expected: [(SyncedTabFetchProblem, String)] = [
            (.notOnNetwork, "FOH isn’t on the network, or Relay isn’t open on it."),
            (.turnedOffHere, "FOH is turned off here in Settings › Linked Computers."),
            (.notLinked, "This computer isn’t linked with FOH. Link them in Settings › Linked Computers."),
            (.notShared, "FOH isn’t sharing it any more."),
            (.noAnswer, "FOH didn’t answer. Try again in a moment."),
            (.unreadable, "Relay couldn’t read it. Check that both computers have the same version of Relay."),
        ]
        for (problem, text) in expected { XCTAssertEqual(problem.message(hostName: "FOH"), text) }
        XCTAssertEqual(SyncedTabFetchProblem.noAnswer.message(hostName: ""), "The other computer didn’t answer. Try again in a moment.")
    }

    func testTheAnswerTellsWhichProblemItIs() {
        XCTAssertEqual(SyncedTabFetchProblem.from(status: 401), .notLinked)
        XCTAssertEqual(SyncedTabFetchProblem.from(status: 403), .notLinked)
        XCTAssertEqual(SyncedTabFetchProblem.from(status: 404), .notShared)
        XCTAssertEqual(SyncedTabFetchProblem.from(status: 500), .noAnswer)
    }

    private func makeService() -> LANSharedTabsService {
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: "BOH", deviceName: "BOH", deviceKind: nil, in: [:]), to: defaults)
        let store = InMemoryPairingSecretStore()
        store.setSecret(Data(repeating: 7, count: 32), for: "BOH")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("audit-files-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let service = LANSharedTabsService(pairingSecretStore: store, defaults: defaults, files: SyncedFileCache(folder: folder))
        service.addPeerForTesting(LANSharedTabsService.Peer(
            endpointKey: "127.0.0.1:40001", deviceId: "BOH", deviceName: "BOH", deviceKind: nil,
            requiresPairing: true, host: .ipv4(.loopback), port: 40001, lastSeen: Date()))
        return service
    }

    private func share(_ groupID: String, from service: LANSharedTabsService) {
        service.setSyncedTabs([(
            groupID: groupID, tabName: "Stage", exportedTabJSON: Data("{}".utf8),
            version: SyncedTabVersion(revision: 1, editedAt: 1, editedByDeviceID: service.localDeviceID),
            lastEditedByDeviceName: service.localDeviceName, tileCount: 0, moduleTypes: [], schemaVersion: 1
        )])
    }

    func testAMissingHostIsToldApartFromOneThatSendsNonsense() async {
        let service = makeService()
        SentRequestRecorder.start()
        defer { SentRequestRecorder.stop() }
        let missing = await service.fetchSyncedTab(groupID: "GROUP", fromHostOnly: true)
        XCTAssertEqual(missing, .failure(.notOnNetwork))

        service.receiveSyncedManifestsForTesting([toEdit("GROUP", "Stage", from: "BOH")], from: "127.0.0.1:40001")
        // `SentRequestRecorder` answers 200 with nothing in it.
        let nonsense = await service.fetchSyncedTab(groupID: "GROUP", fromHostOnly: true)
        XCTAssertEqual(nonsense, .failure(.unreadable))
    }

    /// The red "Not connected" stays until the two computers have really met again, and goes
    /// then, also after the host had stopped sharing.
    func testTheWarningGoesOnlyWhenReconnectingWorked() throws {
        let service = makeService()
        service.markGroupAsJoined("GROUP")
        for _ in 0..<8 { service.updateJoinedGroups(visible: []) }
        XCTAssertTrue(service.orphanedSyncGroupIDs.contains("GROUP"))
        service.finishReconnecting("GROUP", adopted: nil)
        XCTAssertFalse(service.orphanedSyncGroupIDs.contains("GROUP"))
    }

    // MARK: - L4: turning sharing off

    /// The other computers are told, so their tabs don't just stand still.
    func testTurningSharingOffTellsTheComputersThatJoined() async throws {
        let service = makeService()
        share("GROUP", from: service)
        SentRequestRecorder.start()
        defer { SentRequestRecorder.stop() }
        defaults.set(false, forKey: "lan_sharing_enabled")
        service.setSyncedTabs([])
        for _ in 0..<100 where SentRequestRecorder.sent.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(SentRequestRecorder.sent, ["40001/syncedTab/stop"])
    }

    /// A tab that comes back after "stopped sharing" is an ordinary connected tab again.
    func testAHostThatSharesAgainIsNotSaidToHaveStopped() throws {
        let service = makeService()
        service.markGroupAsJoined("GROUP", hostDeviceID: "BOH")
        service.noteHostStopped("GROUP")
        XCTAssertTrue(service.hostStoppedGroupIDs.contains("GROUP"))
        service.finishReconnecting("GROUP", adopted: nil)
        XCTAssertFalse(service.hostStoppedGroupIDs.contains("GROUP"))
    }
}
