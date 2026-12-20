//
//  SyncedFileCopiesTests.swift
//  RelayTests
//
//  Every computer with a synced tab keeps its own copy of the tab's photos and documents, so
//  they still show when the computer that added them is asleep or the original is gone.
//
//  Nothing here opens a connection, and all files are in throwaway folders.
//

import CryptoKit
import Network
import XCTest
@testable import Relay

@MainActor
final class SyncedFileCopiesTests: XCTestCase {
    private let secret = Data(repeating: 7, count: 32)
    private let photo = Data("photo".utf8), newer = Data("newer photo".utf8)

    // MARK: - Helpers

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("audit-copies-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func id(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Answers downloads from a script and remembers what was asked.
    private final class Network {
        var answers: [SyncedFileCache.Answer] = []
        var asked: [URLRequest] = []
        func answer(_ request: URLRequest) -> SyncedFileCache.Answer {
            asked.append(request)
            return answers.isEmpty ? .unavailable : answers.removeFirst()
        }
    }

    private func makeStore(_ folder: URL? = nil, answers: [SyncedFileCache.Answer] = []) throws -> (SyncedFileCache, Network) {
        let network = Network()
        network.answers = answers
        let store = SyncedFileCache(folder: try folder ?? makeFolder(), retryDelay: { _ in .milliseconds(1) }) {
            network.answer($0)
        }
        return (store, network)
    }

    private func makeService(files: SyncedFileCache, linkedWith devices: [String] = ["FOH"]) -> LANSharedTabsService {
        let defaults = TestDefaults.make("SyncedFileCopies", in: self)
        let secrets = InMemoryPairingSecretStore()
        var pairs: [String: PairedDevice] = [:]
        for device in devices {
            pairs[device] = PairedDevice(deviceId: device, deviceName: device, deviceKind: nil, isEnabled: true, pairedAt: Date())
            secrets.setSecret(secret, for: device)
        }
        DevicePairingStore.save(pairs, to: defaults)
        return LANSharedTabsService(pairingSecretStore: secrets, defaults: defaults, files: files)
    }

    private func get(_ path: String, from service: LANSharedTabsService, ifNoneMatch: String? = nil) -> (status: String, text: String) {
        let time = Int(Date().timeIntervalSince1970), nonce = UUID().uuidString
        let signature = LANRequestSigner.signature(
            secret: secret, method: "GET", target: path, timestamp: time, nonce: nonce, body: Data())
        var head = "GET \(path) HTTP/1.1\r\nHost: relay.local\r\nX-Relay-Device-Id: FOH\r\nX-Relay-Timestamp: \(time)\r\n"
            + "X-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(signature)\r\n"
        if let ifNoneMatch { head += "If-None-Match: \(ifNoneMatch)\r\n" }
        let text = String(decoding: service.route(request: head + "Content-Length: 0\r\n\r\n"), as: UTF8.self)
        return (text.components(separatedBy: "\r\n").first ?? "", text)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func tab(_ kind: DashboardModuleKind) -> DashboardTab {
        DashboardTab(name: "Stage", tiles: [
            DashboardTileModel(id: UUID(), kind: .empty, modules: [DashboardModuleModel(kind: kind, order: 0, id: UUID())], offset: .zero)
        ])
    }

    // MARK: - This computer's own files

    /// Even after a restart, and with the original gone.
    func testACopyOutlivesTheOriginal() throws {
        let folder = try makeFolder(), original = try makeFolder().appendingPathComponent("Ann.jpg")
        try photo.write(to: original)
        XCTAssertEqual(try makeStore(folder).0.keep(original.path), id(photo))
        try FileManager.default.removeItem(at: original)

        let reopened = try makeStore(folder).0
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(reopened.file(id: id(photo)))), photo)
        let answer = get("/localFile/\(id(photo))", from: makeService(files: reopened))
        XCTAssertTrue(answer.status.contains("200"))
        XCTAssertTrue(answer.text.hasSuffix("photo"))
    }

    func testOnlyIdsCanBeAskedFor() throws {
        let folder = try makeFolder(), secretFile = folder.appendingPathComponent("secret.txt")
        try newer.write(to: secretFile)
        let store = try makeStore(folder.appendingPathComponent("files")).0
        let own = folder.appendingPathComponent("Ann.jpg")
        try photo.write(to: own)
        XCTAssertNotNil(store.keep(own.path)) // so the folder it must not get out of exists
        let service = makeService(files: store)
        XCTAssertTrue(get("/localFile/..%2Fsecret.txt", from: service).status.contains("404"))
        XCTAssertTrue(get("/localFile/secret.txt", from: service).status.contains("404"))
    }

    /// P6. A file is read once, and again only when its size or date changes.
    func testAnUnchangedFileIsNotReadAgain() throws {
        let store = try makeStore().0, file = try makeFolder().appendingPathComponent("Ann.jpg")
        let date = Date(timeIntervalSince1970: 1_000)
        func write(_ data: Data, dated date: Date) throws {
            try data.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        }
        try write(photo, dated: date)
        XCTAssertEqual(store.keep(file.path), id(photo))
        try write(Data("PHOTO".utf8), dated: date) // same size and date: only reading it would tell
        XCTAssertEqual(store.keep(file.path), id(photo))
        try write(newer, dated: date.addingTimeInterval(60))
        XCTAssertEqual(store.keep(file.path), id(newer))
    }

    /// Two computers can have different files at the same place. If each put its own id in the
    /// tab, they'd keep correcting each other for ever.
    func testAnotherComputersFileIsNotReplacedByOneAtTheSamePlace() throws {
        let store = try makeStore().0, file = try makeFolder().appendingPathComponent("Ann.jpg")
        try photo.write(to: file)
        XCTAssertEqual(store.id(forFileAt: file.path, replacing: nil), id(photo), "a new choice")
        XCTAssertEqual(store.id(forFileAt: file.path, replacing: "THEIRS"), "THEIRS")
        try newer.write(to: file)
        XCTAssertEqual(store.id(forFileAt: file.path, replacing: id(photo)), id(newer), "this computer's file was changed")
        XCTAssertEqual(store.id(forFileAt: "/nowhere/Ann.jpg", replacing: "THEIRS"), "THEIRS")
    }

    // MARK: - Collecting from other computers

    /// P2. The host has nobody above it to ask, so it asks every linked computer.
    func testFilesAreAskedFromEveryLinkedComputer() throws {
        let service = makeService(files: try makeStore().0, linkedWith: ["FOH", "IPAD"])
        for (device, port) in [("FOH", UInt16(40001)), ("IPAD", 40002), ("STRANGER", 40003)] {
            service.addPeerForTesting(LANSharedTabsService.Peer(
                endpointKey: "127.0.0.1:\(port)", deviceId: device, deviceName: device, deviceKind: nil,
                requiresPairing: true, host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!, lastSeen: Date()))
        }
        let requests = service.syncedFileRequests(id: "ID")
        XCTAssertEqual(requests.compactMap { $0.url?.absoluteString }.sorted(),
                       ["http://127.0.0.1:40001/localFile/ID", "http://127.0.0.1:40002/localFile/ID"])
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Relay-Signature") != nil })
    }

    /// The first doesn't have it, the second sends something else, and then it arrives.
    func testCollectingGoesOnUntilTheRightFileArrives() async throws {
        let (store, network) = try makeStore(answers: [.missing, .file(Data("half a pho".utf8)), .unavailable, .file(photo)])
        let request = URLRequest(url: URL(string: "http://127.0.0.1/")!)
        store.want([id(photo)]) { _ in [request, request] }
        await waitUntil { store.file(id: id(photo)) != nil }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.file(id: id(photo)))), photo)
        XCTAssertEqual(network.asked.count, 4)
        await waitUntil { store.waiting.isEmpty }
        XCTAssertTrue(store.waiting.isEmpty)
        store.want([id(photo)]) { _ in [request] }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(network.asked.count, 4, "it's here: nobody is asked again")
    }

    func testCollectingStopsWhenTheFileIsNoLongerUsed() async throws {
        let (store, network) = try makeStore()
        let request = URLRequest(url: URL(string: "http://127.0.0.1/")!)
        store.want([id(photo)]) { _ in [request] }
        await waitUntil { store.waiting.contains(id(photo)) }
        XCTAssertTrue(store.waiting.contains(id(photo)), "the tile says it's waiting")
        store.want([]) { _ in [request] }
        XCTAssertTrue(store.waiting.isEmpty)
        try await Task.sleep(for: .milliseconds(20))
        let asked = network.asked.count
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(network.asked.count, asked)
    }

    // MARK: - What a tab needs

    func testATabsPhotosAndDocumentsGetIds() throws {
        var image = ImageModuleModel(), document = DocumentModuleModel()
        var person = PersonTileModel(name: "Ann", role: "Vocals", initials: "A")
        image.cachedFilePath = "/image.png"
        document.cachedFilePath = "/order.pdf"
        person.backgroundImageName = "/ann.jpg"
        for (kind, path) in [(DashboardModuleKind.image(image), "/image.png"), (.document(document), "/order.pdf"), (.person(person), "/ann.jpg")] {
            let stamped = SyncedPictureStamp.stamping(tab(kind)) { asked, _ in "ID OF \(asked)" }
            XCTAssertEqual(SyncedPictureStamp.ids(in: stamped), ["ID OF \(path)"])
            XCTAssertEqual(SyncedPictureStamp.ids(in: tab(kind)), [])
        }
    }

    // MARK: - Documents

    /// P7. A document that came from another computer opens from the copy here, as a file of
    /// its own kind. Until it's here the tile shows the still picture.
    func testADocumentFromAnotherComputerOpensItsCopy() throws {
        let store = try makeStore().0, original = try makeFolder().appendingPathComponent("order.docx")
        try photo.write(to: original)
        var document = DocumentModuleModel()
        document.cachedFilePath = "/Users/someone-else/order.docx"
        document.relayFileHash = id(photo)
        XCTAssertEqual(document.copyToShow(in: store), .notHereYet)
        _ = store.keep(original.path)
        guard case .copy(let file) = document.copyToShow(in: store) else { return XCTFail("the copy is here") }
        XCTAssertEqual(file.pathExtension, "docx")
        XCTAssertEqual(try Data(contentsOf: file), photo)

        document.cachedFilePath = original.path
        XCTAssertEqual(document.copyToShow(in: store), .notNeeded, "this computer has the document itself")
        XCTAssertEqual(DocumentModuleModel().copyToShow(in: store), .notNeeded)

        var fromOlderRelay = DocumentModuleModel()
        fromOlderRelay.cachedFilePath = "/Users/someone-else/order.pdf"
        XCTAssertEqual(fromOlderRelay.copyToShow(in: store), .notHereYet, "the still picture, not a blank page")

        let saved = try JSONDecoder().decode(DocumentModuleModel.self, from: JSONEncoder().encode(document))
        XCTAssertEqual(saved.relayFileHash, id(photo))
    }

    // MARK: - Photos from the host's photo folder

    /// P5. The host says whether its photo is still the one kept here.
    func testTheHostOnlySendsAFolderPhotoThatChanged() throws {
        let folder = try makeFolder()
        try photo.write(to: folder.appendingPathComponent("Ann.jpg"))
        let service = makeService(files: try makeStore().0)
        service.setPersonImageFolderPath(folder.path)
        XCTAssertTrue(get("/localPersonPhoto/Ann.jpg", from: service, ifNoneMatch: id(photo)).status.contains("304"))
        XCTAssertTrue(get("/localPersonPhoto/Ann.jpg", from: service, ifNoneMatch: id(newer)).status.contains("200"))
        XCTAssertTrue(get("/localPersonPhoto/Ann.jpg", from: service).text.hasSuffix("photo"))
    }

    private func check(_ store: SyncedFileCache, _ names: [String] = ["Ann.png", "Ann.jpg"], group: String = "GROUP") async -> SyncedFileCache.PhotoCheck {
        await store.checkPersonPhoto(names: names, group: group) { URLRequest(url: URL(string: "http://127.0.0.1/\($0)")!) }
    }

    func testAReplacedFolderPhotoIsReplacedHere() async throws {
        let (store, network) = try makeStore(answers: [.missing, .file(photo), .unchanged, .file(newer), .unavailable])
        let names = ["Ann.png", "Ann.jpg"]
        XCTAssertNil(store.personPhoto(names: names, group: "GROUP"))
        let first = await check(store)
        XCTAssertEqual(first, .found(askAgain: true))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.personPhoto(names: names, group: "GROUP"))), photo)
        XCTAssertNil(store.personPhoto(names: names, group: "OTHER"), "another host's Ann is someone else")

        let second = await check(store)
        XCTAssertEqual(second, .found(askAgain: true))
        XCTAssertEqual(network.asked.last?.url?.lastPathComponent, "Ann.jpg", "the one it has is asked about first")
        XCTAssertEqual(network.asked.last?.value(forHTTPHeaderField: "If-None-Match"), id(photo))

        _ = await check(store)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.personPhoto(names: names, group: "GROUP"))), newer)
        let asleep = await check(store)
        XCTAssertEqual(asleep, .unavailable)
        XCTAssertNotNil(store.personPhoto(names: names, group: "GROUP"), "kept while the host is away")
    }

    /// Ann.png made way for Ann.jpg. The old one would otherwise be found first.
    func testAFolderPhotoUnderANewNameReplacesTheOldOne() async throws {
        let (store, _) = try makeStore(answers: [.file(photo), .missing, .file(newer), .missing, .missing])
        _ = await check(store)
        _ = await check(store)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.personPhoto(names: ["Ann.png", "Ann.jpg"], group: "GROUP"))), newer)
        let gone = await check(store)
        XCTAssertEqual(gone, .missing)
        XCTAssertNotNil(store.personPhoto(names: ["Ann.png", "Ann.jpg"], group: "GROUP"), "a host that's still starting has no folder yet")
    }

    /// Relay 2.4.0 sends the whole photo every time, so it isn't asked every minute.
    func testAnOlderHostIsNotAskedOverAndOver() async throws {
        let (store, _) = try makeStore(answers: [.file(photo), .file(photo)])
        _ = await check(store, ["Ann.jpg"])
        let second = await check(store, ["Ann.jpg"])
        XCTAssertEqual(second, .found(askAgain: false))
    }
}
