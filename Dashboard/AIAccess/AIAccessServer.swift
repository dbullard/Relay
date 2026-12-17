//
//  AIAccessServer.swift
//  Relay
//
//  The socket the relay-mcp helper connects to. It's a file only this Mac user can open, not a
//  network port, and it's only there while AI Access is on.
//

import Darwin
import Foundation

nonisolated enum AIAccessServerError: Error, Equatable {
    case anotherCopyIsRunning
    case pathTooLong
    case system(String)
}

nonisolated final class AIAccessServer: @unchecked Sendable {
    /// One being answered, and eight waiting.
    static let mostConnections = 9

    private let socketURL: URL
    private let timeout: TimeInterval
    private let relayBuild: String
    private let handler: @Sendable (AIAccessRequest) async -> AIAccessReply
    /// Guards everything below.
    private let queue = DispatchQueue(label: "relay.ai-access", qos: .utility)

    private final class Connection {
        let channel: DispatchIO
        var received = Data()
        var request: AIAccessRequest?
        init(channel: DispatchIO) { self.channel = channel }
    }

    private var listener: DispatchSourceRead?
    private var socketID: UInt64?
    private var connections: [Int32: Connection] = [:]
    private var waiting: [Int32] = []
    private var isAnswering = false

    init(
        socketURL: URL, relayBuild: String = "", timeout: TimeInterval = 10,
        handler: @escaping @Sendable (AIAccessRequest) async -> AIAccessReply
    ) {
        self.socketURL = socketURL
        self.relayBuild = relayBuild
        self.timeout = timeout
        self.handler = handler
    }

    deinit { listener?.cancel() }

    // MARK: On and off

    func start() throws(AIAccessServerError) {
        let result = queue.sync { () -> Result<Void, AIAccessServerError> in
            do throws(AIAccessServerError) {
                try open()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        try result.get()
    }

    func stop() {
        queue.sync {
            guard let listener else { return }
            listener.cancel()
            self.listener = nil
            // Only its own: another copy may have put one there since.
            if let socketID, Self.fileID(socketURL.path) == socketID { unlink(socketURL.path) }
            for id in Array(connections.keys) { close(id) }
        }
    }

    private func open() throws(AIAccessServerError) {
        guard listener == nil else { return }
        let path = socketURL.path
        guard path.utf8.count <= AIAccessSocket.maxPathBytes else { throw .pathTooLong }
        let folder = socketURL.deletingLastPathComponent().path
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder, 0o700) == 0 else { throw Self.problem("folder") }

        if Self.fileID(path) != nil {
            if Self.someoneAnswers(path) { throw .anotherCopyIsRunning }
            // Left behind by a crash.
            unlink(path)
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Self.problem("socket") }
        guard AIAccessSocket.withAddress(path, { bind(descriptor, $0, $1) }) == 0 else {
            let problem = Self.problem("bind")
            Darwin.close(descriptor)
            throw problem
        }
        guard chmod(path, 0o600) == 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0, fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
              listen(descriptor, 16) == 0 else {
            let problem = Self.problem("listen")
            Darwin.close(descriptor)
            unlink(path)
            throw problem
        }
        socketID = Self.fileID(path)
        let listener = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        listener.setEventHandler { [weak self] in self?.accept(from: descriptor) }
        listener.setCancelHandler { Darwin.close(descriptor) }
        self.listener = listener
        listener.resume()
    }

    private static func problem(_ step: String) -> AIAccessServerError { .system("\(step): \(String(cString: strerror(errno)))") }

    private static func fileID(_ path: String) -> UInt64? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_ino : nil
    }

    private static func someoneAnswers(_ path: String) -> Bool {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        return AIAccessSocket.withAddress(path) { connect(descriptor, $0, $1) } == 0 || errno == EINPROGRESS
    }

    // MARK: Connections

    private func accept(from listener: Int32) {
        while true {
            let descriptor = Darwin.accept(listener, nil, nil)
            guard descriptor >= 0 else { return }
            var user = uid_t.max, group = gid_t.max, on: Int32 = 1
            guard getpeereid(descriptor, &user, &group) == 0, user == getuid() else {
                Darwin.close(descriptor)
                continue
            }
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
            let channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: queue) { _ in Darwin.close(descriptor) }
            channel.setLimit(lowWater: 1)
            let connection = Connection(channel: channel)
            let isFull = connections.count >= Self.mostConnections
            connections[descriptor] = connection
            // Whatever it's doing then: typing slowly, waiting its turn, or reading the answer.
            queue.asyncAfter(deadline: .now() + timeout) { [weak self, weak connection] in
                guard let self, let connection, self.connections[descriptor] === connection else { return }
                if connection.request == nil { self.close(descriptor) } else { self.finish(descriptor, with: self.busy) }
            }
            if isFull { finish(descriptor, with: busy) } else { read(descriptor, connection) }
        }
    }

    private var busy: AIAccessReply {
        .init(relayBuild: relayBuild, errorCode: "busy", errorMessage: "Relay is busy. Try again in a moment.")
    }

    private func read(_ id: Int32, _ connection: Connection) {
        connection.channel.read(offset: 0, length: AIAccessSocket.maxRequestBytes + 1, queue: queue) { [weak self, weak connection] done, data, _ in
            guard let self, let connection, self.connections[id] === connection, connection.request == nil else { return }
            if let data { connection.received.append(contentsOf: data) }
            guard let end = connection.received.firstIndex(of: 0x0A) else {
                // It hung up, or it's too long.
                if done { self.close(id) }
                return
            }
            guard let request = try? JSONDecoder().decode(AIAccessRequest.self, from: connection.received[..<end]) else { return self.close(id) }
            connection.request = request
            self.waiting.append(id)
            self.answerNext()
        }
    }

    /// One at a time, so a chatty AI app can't take over.
    private func answerNext() {
        guard !isAnswering else { return }
        while !waiting.isEmpty {
            let id = waiting.removeFirst()
            guard let connection = connections[id], let request = connection.request else { continue }
            isAnswering = true
            Task.detached(priority: .utility) { [handler, queue, weak self, weak connection] in
                let reply = await handler(request)
                queue.async {
                    guard let self else { return }
                    self.isAnswering = false
                    if let connection, self.connections[id] === connection { self.finish(id, with: reply) }
                    self.answerNext()
                }
            }
            return
        }
    }

    /// Says one thing, then hangs up. Called twice, it only hangs up.
    private func finish(_ id: Int32, with reply: AIAccessReply) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        var line = (try? JSONEncoder().encode(reply)) ?? Data()
        line.append(0x0A)
        let channel = connection.channel
        channel.write(offset: 0, data: line.withUnsafeBytes { DispatchData(bytes: $0) }, queue: queue) { done, _, _ in
            if done { channel.close(flags: .stop) }
        }
        // For someone who never reads it.
        queue.asyncAfter(deadline: .now() + timeout) { channel.close(flags: .stop) }
    }

    private func close(_ id: Int32) {
        connections.removeValue(forKey: id)?.channel.close(flags: .stop)
    }
}
