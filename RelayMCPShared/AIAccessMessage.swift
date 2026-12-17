//
//  AIAccessMessage.swift
//  Relay
//
//  What the relay-mcp helper and Relay say to each other, over a socket only this Mac user can
//  open. One line of JSON each way, then the connection closes.
//

import Foundation

nonisolated enum AIAccessSocket {
    /// macOS allows no longer path for a socket.
    static let maxPathBytes = 103
    static let maxRequestBytes = 65_536

    static func url(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Relay/ai-access.sock")
    }

    /// Calls `body` with a socket address for `path`. Nil when the path is too long.
    static func withAddress<Result>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) -> Result? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count <= maxPathBytes else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }
}

nonisolated struct AIAccessRequest: Codable, Sendable {
    /// Goes up when a helper and a Relay of different versions can no longer talk.
    static let currentVersion = 1

    var version = currentVersion
    var helperBuild: String
    /// What the AI app calls itself.
    var client: String
    var tool: String
    var argumentsJSON: String
}

nonisolated struct AIAccessReply: Codable, Sendable {
    var version = AIAccessRequest.currentVersion
    var relayBuild: String
    /// Either this or an error.
    var resultJSON: String?
    var errorCode: String?
    var errorMessage: String?
}
