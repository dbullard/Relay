//
//  RelayConnection.swift
//  relay-mcp
//
//  Asks the open Relay one question over its private socket. Never opens Relay, and never
//  connects to anything else.
//

import AppKit
import Foundation

struct RelayConnection: Sendable {
    /// Read by the AI, so it can tell the person what to do.
    struct Problem: Error { let message: String }

    static let closed = Problem(message: "Relay isn't open on this Mac. Open Relay and try again.")
    static let off = Problem(message: "AI Access is off. Turn it on in Relay > Settings > AI Access.")
    static let updated = Problem(message: "Relay was updated. Quit and reopen your AI app.")
    static let busy = Problem(message: "Relay is busy. Try again in a moment.")

    private static let connectTimeout: TimeInterval = 2
    private static let replyTimeout: TimeInterval = 15

    private let socketPath: String
    private let relayID: String
    /// The build of the Relay this helper came with.
    let build: String
    let version: String

    init() {
        // This file is Relay.app/Contents/Helpers/relay-mcp.
        let app = Bundle.main.executableURL?.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let relay = app.flatMap(Bundle.init(url:))
        var socketPath = AIAccessSocket.url(home: FileManager.default.homeDirectoryForCurrentUser).path
        var relayID = relay?.bundleIdentifier ?? "app.relay.Relay"
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        socketPath = environment["RELAY_MCP_SOCKET"] ?? socketPath
        relayID = environment["RELAY_MCP_RELAY_ID"] ?? relayID
        #endif
        (self.socketPath, self.relayID) = (socketPath, relayID)
        build = relay?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        version = relay?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Relay's answer as JSON.
    func ask(_ tool: String, argumentsJSON: String, client: String) async throws -> String {
        let request = AIAccessRequest(helperBuild: build, client: client, tool: tool, argumentsJSON: argumentsJSON)
        let line = try JSONEncoder().encode(request) + [0x0A]
        // Waiting on a socket blocks, so it gets a thread of its own.
        let answer: Result<Data, any Error> = await withCheckedContinuation { done in
            Thread.detachNewThread { done.resume(returning: Result { try exchange(line) }) }
        }
        return try read(answer.get())
    }

    private func read(_ data: Data) throws -> String {
        struct Version: Decodable { let version: Int }
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(Version.self, from: data).version else { throw Self.busy }
        guard version == AIAccessRequest.currentVersion, let reply = try? decoder.decode(AIAccessReply.self, from: data) else {
            throw Self.updated
        }
        if let result = reply.resultJSON { return result }
        throw Problem(message: reply.errorMessage ?? Self.busy.message)
    }

    // MARK: The socket

    private func exchange(_ line: Data) throws -> Data {
        let descriptor = try connect()
        defer { close(descriptor) }
        let end = Date().addingTimeInterval(Self.replyTimeout)
        var sent = 0
        while sent < line.count {
            try wait(for: POLLOUT, on: descriptor, until: end)
            let count = line.withUnsafeBytes { write(descriptor, $0.baseAddress?.advanced(by: sent), line.count - sent) }
            if count > 0 { sent += count } else if !Self.canRetry { throw Self.busy }
        }
        // Relay hangs up after its answer.
        var reply = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            try wait(for: POLLIN, on: descriptor, until: end)
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 { reply.append(contentsOf: buffer[..<count]) } else if count == 0 { return reply } else if !Self.canRetry { throw Self.busy }
        }
    }

    private func connect() throws -> Int32 {
        let end = Date().addingTimeInterval(Self.connectTimeout)
        while true {
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw Self.busy }
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            let connected = AIAccessSocket.withAddress(socketPath) { Darwin.connect(descriptor, $0, $1) == 0 } ?? false
            if connected {
                _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
                return descriptor
            }
            let isRefused = errno == ECONNREFUSED
            close(descriptor)
            guard !NSRunningApplication.runningApplications(withBundleIdentifier: relayID).isEmpty else { throw Self.closed }
            // Refused can also mean a moment with many questions at once.
            guard isRefused, Date() < end else { throw Self.off }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private static var canRetry: Bool { errno == EAGAIN || errno == EINTR }

    private func wait(for event: Int32, on descriptor: Int32, until end: Date) throws {
        while true {
            let left = end.timeIntervalSinceNow
            guard left > 0 else { throw Self.busy }
            var waiting = pollfd(fd: descriptor, events: Int16(event), revents: 0)
            let ready = poll(&waiting, 1, Int32(left * 1_000) + 1)
            if ready > 0 { return }
            if ready < 0, errno != EINTR { throw Self.busy }
        }
    }
}
