import Network
import XCTest
@testable import Relay

/// Relay only sends on these console connections, but has to keep reading from them too.
@MainActor
final class ConsoleConnectionReadTests: XCTestCase {
    private let localhost = "127.0.0.1"

    // MARK: Consoles that refuse messages

    /// Two consoles that refuse messages used to keep the Mac's shared network queue spinning,
    /// which held up Relay's other connections. Some senders only did it some of the time, so
    /// this tries a few times. Nothing listens on the ports used here.
    private func assertQueueStaysCalm(
        rounds: Int = 2,
        sendToTwoConsoles: (_ round: Int) async -> [() -> Void]
    ) async throws {
        for round in 0..<rounds {
            let stops = await sendToTwoConsoles(round)
            defer { stops.forEach { $0() } }
            try await Task.sleep(nanoseconds: 300_000_000)
            let load = try await ProcessLoad.calmest()
            XCTAssertLessThan(load, 0.5, "cores in use, at the calmest moment")
            if load >= 0.5 { return }
        }
    }

    func testWingConsolesThatRefuseMessagesDontKeepTheNetworkQueueBusy() async throws {
        try await assertQueueStaysCalm { _ in
            (0..<2).map { _ in
                let console = WingConsoleService(host: localhost, externalDeviceId: UUID())
                console.setChannelMute(channel: 1, muted: true)
                return { console.stop() }
            }
        }
    }

    func testYamahaConsolesThatRefuseMessagesDontKeepTheNetworkQueueBusy() async throws {
        try await assertQueueStaysCalm { round in
            (0..<2).map { index in
                let endpoint = YamahaEndpoint(ip: localhost, family: .rivage, oscPort: UInt16(40 + round * 2 + index))
                let console = YamahaConsoleService(endpoint: endpoint, externalDeviceId: UUID())
                console.setChannelMute(channel: 1, muted: true)
                return { console.stop() }
            }
        }
    }

    func testVenueConsolesThatRefuseMessagesDontKeepTheNetworkQueueBusy() async throws {
        try await assertQueueStaysCalm { round in
            var stops: [() -> Void] = []
            for index in 0..<2 {
                let console = VenueConsoleService(
                    host: localhost, port: UInt16(50 + round * 2 + index), transportMode: .udp, externalDeviceId: UUID()
                )
                _ = await console.send(address: "/relay/test", value: .int32(1))
                stops.append { console.stop() }
            }
            return stops
        }
    }

    func testDiGiCoConsolesThatRefuseNamesDontKeepTheNetworkQueueBusy() async throws {
        try await assertQueueStaysCalm(rounds: 8) { round in
            (0..<2).map { index in
                let console = OSCClient()
                console.configure(host: localhost, port: UInt16(60 + round * 2 + index))
                for channel in 1...3 {
                    console.send(address: "/Input_Channels/\(channel)/Channel_Input/name", [.string("Vox")])
                }
                return { console.shutDown() }
            }
        }
    }

    // MARK: VENUE over TCP

    /// After the console closed the connection (a restart, say), Relay kept it and reported the
    /// next command as sent, though it never arrived.
    func testVenueCommandArrivesAfterTheConsoleClosesTheConnection() async throws {
        let console = try TCPConsole()
        defer { console.stop() }
        let port = try await console.start()
        let service = VenueConsoleService(host: localhost, port: port, transportMode: .tcp, externalDeviceId: UUID())
        defer { service.stop() }

        let first = await service.send(address: "/relay/first", value: .int32(1))
        XCTAssertNil(first)
        try await wait("the first command") { console.received.contains("/relay/first") }

        console.closeConnections()
        try await Task.sleep(nanoseconds: 300_000_000)

        let second = await service.send(address: "/relay/second", value: .int32(1))
        XCTAssertNil(second)
        try await wait("the command after the console closed the connection") {
            console.received.contains("/relay/second")
        }
    }

    /// A console that talks back must not get stuck because Relay never takes what it sends.
    func testVenueReadsWhatTheConsoleSends() async throws {
        let console = try TCPConsole()
        defer { console.stop() }
        let port = try await console.start()
        let service = VenueConsoleService(host: localhost, port: port, transportMode: .tcp, externalDeviceId: UUID())
        defer { service.stop() }
        _ = await service.send(address: "/relay/first", value: .int32(1))
        try await wait("the first command") { console.received.contains("/relay/first") }

        console.sendBack(byteCount: 16_000_000)
        try await wait("the console to finish sending") { console.finishedSending }
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<60 {
            if done() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTFail("Timed out waiting for \(what)")
    }
}

/// A stand-in console that listens on this Mac only.
private final class TCPConsole: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "ConsoleConnectionReadTests.console")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var text = ""
    private var sent = false

    var received: String { lock.withLock { text } }
    var finishedSending: Bool { lock.withLock { sent } }

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters, on: .any)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.start(queue: self.queue)
            self.read(connection)
        }
        listener.start(queue: queue)
        for _ in 0..<60 {
            if listener.state == .ready, let port = listener.port { return port.rawValue }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw NSError(domain: "TCPConsole", code: 1, userInfo: [NSLocalizedDescriptionKey: "The listener didn't start"])
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data { self.lock.withLock { self.text += String(decoding: data, as: UTF8.self) } }
            if !isComplete, error == nil { self.read(connection) }
        }
    }

    func closeConnections() {
        let open = lock.withLock { () -> [NWConnection] in
            defer { connections = [] }
            return connections
        }
        open.forEach { $0.cancel() }
    }

    func sendBack(byteCount: Int) {
        let open = lock.withLock { connections }
        open.first?.send(content: Data(count: byteCount), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else { return }
            self.lock.withLock { self.sent = true }
        })
    }

    func stop() {
        listener.cancel()
        closeConnections()
    }
}
