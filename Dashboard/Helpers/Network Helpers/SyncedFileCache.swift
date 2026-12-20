import Combine
import CryptoKit
import Foundation

/// This computer's own copies of the photos and documents on synced tabs, so they show when the
/// computer that added them is asleep, and after the original was moved or deleted.
///
/// A file is kept under its id, the SHA-256 of its contents. The tab carries only that id, and
/// any linked computer that has the file can send it. Copies are never removed: a file the open
/// dashboard doesn't use can still be needed by another one.
final class SyncedFileCache: ObservableObject {
    static let shared = SyncedFileCache()

    /// What another computer said when asked for a file.
    enum Answer: Sendable {
        case file(Data)
        /// The copy named in the request is still the right one.
        case unchanged
        /// It answered, and doesn't have the file.
        case missing
        /// It didn't answer, or refused.
        case unavailable
    }

    /// Goes up when a file arrives, so the tiles that show it look again.
    @Published private(set) var arrivals = 0
    /// Files that no computer could send yet, after at least one try.
    @Published private(set) var waiting: Set<String> = []

    private let folder: URL
    private let retryDelay: (Int) -> Duration
    private let download: (URLRequest) async -> Answer
    private var collecting: [String: Task<Void, Never>] = [:]
    private var known: [String: KnownFile] = [:]

    private struct FileStamp: Equatable {
        let size: Int
        let modified: Date
    }

    private struct KnownFile {
        let stamp: FileStamp
        let id: String
    }

    init(
        folder: URL? = nil,
        retryDelay: @escaping (Int) -> Duration = SyncedFileCache.retryDelay(afterTries:),
        download: @escaping (URLRequest) async -> Answer = SyncedFileCache.download
    ) {
        self.folder = folder ?? URL.applicationSupportDirectory
            .appendingPathComponent("RelaySyncedFiles", isDirectory: true)
        self.retryDelay = retryDelay
        self.download = download
    }

    // MARK: - Files by id

    /// The copy kept under `id`. Anything that isn't an id is refused: this also answers other
    /// computers, which may not reach the rest of the disk.
    func file(id: String) -> URL? {
        guard Self.isID(id) else { return nil }
        let file = folder.appendingPathComponent(id)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// The same copy with a file extension, for viewers that go by it.
    func file(id: String, extension ext: String) -> URL? {
        guard let file = file(id: id) else { return nil }
        guard !ext.isEmpty, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return file }
        let named = file.appendingPathExtension(ext)
        if !FileManager.default.fileExists(atPath: named.path) {
            do { try FileManager.default.linkItem(at: file, to: named) } catch { return nil }
        }
        return named
    }

    private static func isID(_ id: String) -> Bool {
        id.count == 64 && id.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    // MARK: - This computer's own files

    /// Keeps a copy of the file at `path` and gives its id, or nil when it isn't here. Read again
    /// only when its size or date has changed.
    func keep(_ path: String) -> String? {
        guard let stamp = Self.stamp(of: path) else { return nil }
        if let known = known[path], known.stamp == stamp, file(id: known.id) != nil { return known.id }
        // Copied before it's read, so a file that's being written can't end up under the wrong id.
        let copy = folder.appendingPathComponent("incoming-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path).resolvingSymlinksInPath(), to: copy)
            let id = Self.id(of: try Data(contentsOf: copy, options: .mappedIfSafe))
            if file(id: id) == nil { try FileManager.default.moveItem(at: copy, to: folder.appendingPathComponent(id)) }
            known[path] = KnownFile(stamp: stamp, id: id)
            return id
        } catch {
            return nil
        }
    }

    /// The id for a file a tab shows, which carries `current` now.
    ///
    /// The path can belong to another computer, and a different file can be at the same place
    /// here. So an id is replaced only if this computer gave it and its file has changed since.
    /// Otherwise two computers would go on correcting each other.
    func id(forFileAt path: String, replacing current: String?) -> String? {
        if let current, known[path] == nil, let stamp = Self.stamp(of: path),
           let copy = file(id: current), Self.stamp(of: copy.path) == stamp {
            known[path] = KnownFile(stamp: stamp, id: current) // copied from here before a restart
            return current
        }
        let given = known[path]?.id
        guard let id = keep(path) else { return current }
        return current == nil || current == given ? id : current
    }

    /// The id of the file at `path`, without keeping a copy.
    func id(ofFileAt path: String) -> String? {
        guard let stamp = Self.stamp(of: path) else { return nil }
        if let known = known[path], known.stamp == stamp { return known.id }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        let id = Self.id(of: data)
        known[path] = KnownFile(stamp: stamp, id: id)
        return id
    }

    private static func stamp(of path: String) -> FileStamp? {
        let path = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int, let modified = attributes[.modificationDate] as? Date else { return nil }
        return FileStamp(size: size, modified: modified)
    }

    nonisolated private static func id(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Collecting from other computers

    /// Collects the files in `ids` that aren't here, and stops looking for any others.
    ///
    /// Each is tried until it arrives: the computer that has it may be asleep, not found yet, or
    /// still opening its dashboard. `sources` builds new requests for every try, since each
    /// signature works once.
    func want(_ ids: Set<String>, from sources: @escaping (String) -> [URLRequest]) {
        for (id, task) in collecting where !ids.contains(id) {
            task.cancel()
            collecting[id] = nil
            setWaiting(id, false)
        }
        for id in ids where collecting[id] == nil && Self.isID(id) && file(id: id) == nil {
            collecting[id] = Task { await collect(id, from: sources) }
        }
    }

    private func collect(_ id: String, from sources: (String) -> [URLRequest]) async {
        var tries = 0
        while !Task.isCancelled {
            for request in sources(id) {
                guard case .file(let data) = await download(request) else { continue }
                let destination = folder.appendingPathComponent(id)
                // Large documents: off the main thread.
                let isSaved = await Task.detached { Self.id(of: data) == id && Self.save(data, to: destination) }.value
                guard isSaved else { continue }
                arrivals += 1
                guard !Task.isCancelled else { return }
                collecting[id] = nil
                setWaiting(id, false)
                return
            }
            guard !Task.isCancelled else { return }
            setWaiting(id, true)
            tries += 1
            do { try await Task.sleep(for: retryDelay(tries)) } catch { return }
        }
    }

    private func setWaiting(_ id: String, _ isWaiting: Bool) {
        guard waiting.contains(id) != isWaiting else { return }
        if isWaiting { waiting.insert(id) } else { waiting.remove(id) }
    }

    nonisolated private static func save(_ data: Data, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Photos from the host's photo folder

    enum PhotoCheck: Equatable {
        /// The host has a photo, and the one kept here is now the same. `askAgain` is false for
        /// an older Relay, which sends the whole photo every time it's asked.
        case found(askAgain: Bool)
        /// The host answered, and has none. Maybe it's still starting, so a copy here stays.
        case missing
        case unavailable
    }

    /// The photo kept here for a person on a tab of `group`. These go by name, and the names
    /// belong to one host's folder: two computers can each have an "Ann.jpg".
    func personPhoto(names: [String], group: String) -> URL? {
        names.lazy.map { self.personPhotoFile($0, group: group) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Asks the host for the photo under one of `names`, unless it's the one kept here.
    func checkPersonPhoto(names: [String], group: String, request: (String) -> URLRequest?) async -> PhotoCheck {
        let kept = names.first { FileManager.default.fileExists(atPath: personPhotoFile($0, group: group).path) }
        for name in [kept].compactMap({ $0 }) + names.filter({ $0 != kept }) {
            guard var request = request("localPersonPhoto/\(name)") else { return .unavailable }
            let file = personPhotoFile(name, group: group)
            let keptID = id(ofFileAt: file.path)
            request.setValue(keptID, forHTTPHeaderField: "If-None-Match")
            switch await download(request) {
            case .unchanged:
                return .found(askAgain: true)
            case .file(let data):
                if Self.id(of: data) == keptID { return .found(askAgain: false) }
                guard Self.save(data, to: file) else { return .unavailable }
                for other in names where other != name {
                    try? FileManager.default.removeItem(at: personPhotoFile(other, group: group))
                }
                return .found(askAgain: true)
            case .missing:
                continue
            case .unavailable:
                return .unavailable
            }
        }
        return .missing
    }

    private func personPhotoFile(_ name: String, group: String) -> URL {
        func safe(_ text: String) -> String { text.replacingOccurrences(of: "/", with: "_") }
        return folder.appendingPathComponent("People/\(safe(group))/\(safe(name))")
    }

    // MARK: - Downloading

    /// Seconds apart at first, then every half minute.
    static func retryDelay(afterTries tries: Int) -> Duration {
        let seconds = [2, 5, 10]
        return .seconds(tries <= seconds.count ? seconds[max(0, tries - 1)] : 30)
    }

    static func download(_ request: URLRequest) async -> Answer {
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return .unavailable }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return .file(data)
        case 304: return .unchanged
        case 404: return .missing
        default: return .unavailable
        }
    }
}
