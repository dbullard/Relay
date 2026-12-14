//
//  X32OSCClientConcurrencyTests.swift
//  RelayTests
//
//  Two automations sending to an X32 at once: every message arrives and nothing races.
//  A local UDP listener stands in for the console. Run under Thread Sanitizer to check
//  the client keeps its state on its own queue.
//

import XCTest
import Network
@testable import Relay

final class X32OSCClientConcurrencyTests: XCTestCase {
    func testConcurrentSendsFromManyThreadsAllArrive() throws {
        let console = try FakeUDPConsole()
        defer { console.stop() }
        let port = try XCTUnwrap(console.waitForPort())

        let client = X32OSCClient()
        defer { client.resetConnection() }

        let senders = 8
        let perSender = 25
        // Every sender configures too, as each automation run does before it sends.
        DispatchQueue.concurrentPerform(iterations: senders) { sender in
            client.configure(host: "127.0.0.1", port: port)
            for index in 0..<perSender {
                client.setChannelName(channel: (index % 32) + 1, name: "S\(sender)-\(index)")
            }
        }

        let expected = senders * perSender
        let deadline = Date().addingTimeInterval(10)
        while console.namesReceived.count < expected, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let names = console.namesReceived
        XCTAssertEqual(names.count, expected, "Every message should reach the console once")
        XCTAssertEqual(Set(names).count, expected)
    }

    func testSendsBeforeAnyConsoleIsSetUpAreDropped() throws {
        let client = X32OSCClient()
        defer { client.resetConnection() }
        // No configure: nothing to send to, and nothing should crash or queue forever.
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            client.setChannelMute(channel: 1, muted: true)
        }
    }
}

/// Listens on a free UDP port on 127.0.0.1 and records the name argument of each
/// `/ch/NN/config/name` message.
private final class FakeUDPConsole: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeUDPConsole")
    private let lock = NSLock()
    private var names: [String] = []
    private var connections: [NWConnection] = []
    private let ready = DispatchSemaphore(value: 0)

    var namesReceived: [String] { lock.withLock { names } }

    init() throws {
        let params = NWParameters.udp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
        listener.stateUpdateHandler = { [ready] state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.start(queue: self.queue)
            self.receive(on: connection)
        }
        listener.start(queue: queue)
    }

    func waitForPort() -> UInt16? {
        guard ready.wait(timeout: .now() + 5) == .success else { return nil }
        return listener.port?.rawValue
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, let name = Self.nameArgument(data) {
                self.lock.withLock { self.names.append(name) }
            }
            if error == nil { self.receive(on: connection) }
        }
    }

    func stop() {
        listener.cancel()
        lock.withLock { connections.forEach { $0.cancel() } }
    }

    /// The first string argument of a `,s` OSC message.
    private static func nameArgument(_ data: Data) -> String? {
        var strings: [String] = []
        var index = data.startIndex
        while index < data.endIndex, strings.count < 3 {
            guard let end = data[index...].firstIndex(of: 0) else { break }
            strings.append(String(decoding: data[index..<end], as: UTF8.self))
            let length = end - index + 1
            index += (length + 3) / 4 * 4
        }
        guard strings.count == 3, strings[0].hasSuffix("/config/name"), strings[1] == ",s" else { return nil }
        return strings[2]
    }
}
