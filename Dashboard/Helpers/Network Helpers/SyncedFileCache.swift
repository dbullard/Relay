import Foundation
import Combine

/// Pictures fetched from a linked computer for the tiles of a synced tab, kept on disk.
final class SyncedFileCache: ObservableObject {
    static let shared = SyncedFileCache()

    /// A file to look for: the name it's kept under here, and its path on the other computer.
    struct Candidate {
        let key: String
        let path: String
    }

    /// What the other computer said when asked for a file.
    enum Answer: Sendable {
        case file(Data)
        /// It answered, and doesn't have the file.
        case missing
        /// It didn't answer, or refused.
        case unavailable
    }

    private let cacheDir: URL
    private let retryDelay: (Int) -> Duration
    private let download: (URLRequest) async -> Answer
    private var inFlight: [String: Task<Answer, Never>] = [:]

    init(
        folder: URL? = nil,
        retryDelay: @escaping (Int) -> Duration = SyncedFileCache.retryDelay(afterTries:),
        download: @escaping (URLRequest) async -> Answer = SyncedFileCache.download
    ) {
        cacheDir = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("RelaySync/Files", isDirectory: true)
        self.retryDelay = retryDelay
        self.download = download
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    }

    /// The first of `candidates` found here or on the other computer.
    ///
    /// Keeps trying until it's found or the caller's task is cancelled: the other computer may
    /// not have been discovered yet, be asleep, or still be opening its dashboard. `request`
    /// builds a new request for every try (each signature works once) and is nil while that
    /// computer isn't known. With `retriesMissing` false, "I don't have it" is final.
    func file(
        from candidates: [Candidate],
        retriesMissing: Bool,
        request: (String) -> URLRequest?,
        onWaiting: () -> Void = {}
    ) async -> URL? {
        var tries = 0
        while !Task.isCancelled {
            var shouldRetry = retriesMissing
            for candidate in candidates {
                let destination = cacheDir.appendingPathComponent(candidate.key.replacingOccurrences(of: "/", with: "_"))
                if FileManager.default.fileExists(atPath: destination.path) { return destination }
                guard let request = request(candidate.path) else {
                    shouldRetry = true
                    break
                }
                let answer = await answer(to: request, key: candidate.key)
                if Task.isCancelled { return nil }
                switch answer {
                case .file(let data):
                    do {
                        try data.write(to: destination, options: .atomic)
                        return destination
                    } catch {
                        shouldRetry = true
                    }
                case .missing:
                    break
                case .unavailable:
                    shouldRetry = true
                }
            }
            guard shouldRetry else { return nil }
            onWaiting()
            tries += 1
            do { try await Task.sleep(for: retryDelay(tries)) } catch { return nil }
        }
        return nil
    }

    /// Two tiles that show the same picture share one download.
    private func answer(to request: URLRequest, key: String) async -> Answer {
        if let existing = inFlight[key] { return await existing.value }
        let task = Task { await download(request) }
        inFlight[key] = task
        let answer = await task.value
        inFlight[key] = nil
        return answer
    }

    /// Seconds apart at first, then every half minute.
    static func retryDelay(afterTries tries: Int) -> Duration {
        let seconds = [2, 5, 10]
        return .seconds(tries <= seconds.count ? seconds[max(0, tries - 1)] : 30)
    }

    static func download(_ request: URLRequest) async -> Answer {
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return .unavailable }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return .file(data)
        case 404: return .missing
        default: return .unavailable
        }
    }
}
