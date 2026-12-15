import Network
import XCTest
@testable import Relay

/// Drives the real live connection in `ShureWirelessService` against a fake P10T on
/// localhost, so each test exercises Network.framework's actual close, stall and refusal
/// behaviour rather than a model of it. Timings are shortened through `connectionTiming`.
@MainActor
final class ShureLiveReconnectTests: XCTestCase {
    private var service: ShureWirelessService?
    private var device: FakeShureTCPDevice?

    override func tearDown() async throws {
        service?.setLiveModeEnabled(false)
        service = nil
        device?.stop()
        device = nil
        try await super.tearDown()
    }

    // MARK: - Remote close

    /// A P10T that closes its end (FIN) while Relay has nothing to send must be reconnected
    /// straight away. The receive loop used to stop reading, mark the tile disconnected and
    /// leave the dead socket in place, with no reconnect scheduled: only a later send (which
    /// draws a reset) or the silence watchdog ever replaced it. The device closes after
    /// Relay's startup commands have gone out, so nothing is sent after the close.
    func testReconnectsWhenTheDeviceClosesTheConnection() async throws {
        let fake = FakeShureTCPDevice { index in index == 1 ? .closeAfter(seconds: 2.5) : .streamReports }
        device = fake
        try fake.start()
        let port = fake.port

        // Silence detection far away, so only the close itself can trigger the reconnect.
        let service = makeService(port: port, timing: ShureConnectionTiming(
            silenceThresholdSeconds: 60,
            silenceCheckIntervalSeconds: 0.1,
            waitingEscalationSeconds: 0.3,
            reconnectDelayScale: 0.1
        ))
        service.setLiveModeEnabled(true)

        try await waitUntil("a second connection after the device closed the first", timeout: 6) { fake.acceptedCount >= 2 }
        try await waitUntil("the service connected again") { service.isConnected }
        try await waitUntil("reports arrive on the new connection") {
            (service.lastHeardAt.map { Date().timeIntervalSince($0) < 0.5 }) ?? false
        }
    }

    // MARK: - Silent stall

    /// A connection that stays open but sends nothing is replaced.
    func testReconnectsWhenTheConnectionGoesSilent() async throws {
        let fake = FakeShureTCPDevice { index in index == 1 ? .silent : .streamReports }
        device = fake
        try fake.start()
        let port = fake.port

        let service = makeService(port: port, timing: ShureConnectionTiming(
            silenceThresholdSeconds: 0.6,
            silenceCheckIntervalSeconds: 0.1,
            waitingEscalationSeconds: 0.3,
            reconnectDelayScale: 0.1
        ))
        service.setLiveModeEnabled(true)

        try await waitUntil("a second connection after the first went silent") { fake.acceptedCount >= 2 }
        try await waitUntil("the service connected again") { service.isConnected }
    }

    /// A P10T can accept the connection and then never send a byte (seen on two units on a
    /// real rig). Each of those used to count as a successful connection and restart the
    /// backoff, so Relay opened a new connection every few seconds for as long as it ran.
    func testBacksOffWhileTheDeviceAcceptsButNeverAnswers() async throws {
        let fake = FakeShureTCPDevice { _ in .silent }
        device = fake
        try fake.start()

        // Retries at 0.2, 0.4, 0.8, 1.6 s when backing off; every 0.2 s when not.
        let service = makeService(port: fake.port, timing: ShureConnectionTiming(
            silenceThresholdSeconds: 0.1,
            silenceCheckIntervalSeconds: 0.05,
            waitingEscalationSeconds: 0.3,
            reconnectDelayScale: 0.2
        ))
        service.setLiveModeEnabled(true)

        try await Task.sleep(nanoseconds: 4_000_000_000)
        XCTAssertGreaterThanOrEqual(fake.acceptedCount, 3, "it keeps retrying")
        XCTAssertLessThanOrEqual(fake.acceptedCount, 6, "retries slow down")
    }

    /// Once a device answers, the next drop is retried promptly again.
    func testBackoffRestartsOnceTheDeviceAnswers() async throws {
        let fake = FakeShureTCPDevice { index in index <= 3 ? .silent : .streamReports }
        device = fake
        try fake.start()

        let service = makeService(port: fake.port, timing: ShureConnectionTiming(
            silenceThresholdSeconds: 0.3,
            silenceCheckIntervalSeconds: 0.05,
            waitingEscalationSeconds: 0.3,
            reconnectDelayScale: 0.1
        ))
        service.setLiveModeEnabled(true)

        try await waitUntil("the fourth connection answers", timeout: 10) { service.lastHeardAt != nil }
        XCTAssertEqual(service.reconnectAttempt, 0)
        XCTAssertTrue(service.isConnected)
        XCTAssertFalse(service.isReconnecting)
    }

    // MARK: - Refused, then up

    /// While the device refuses connections Relay keeps retrying, and connects once it is up.
    func testKeepsRetryingARefusedConnectionUntilTheDeviceIsUp() async throws {
        let port = try FakeShureTCPDevice.freePort()
        let service = makeService(port: port, timing: ShureConnectionTiming(
            silenceThresholdSeconds: 60,
            silenceCheckIntervalSeconds: 0.1,
            waitingEscalationSeconds: 0.3,
            reconnectDelayScale: 0.1
        ))
        service.setLiveModeEnabled(true)

        try await waitUntil("the refused connection is retried") { service.isReconnecting }
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertFalse(service.isConnected)

        let fake = FakeShureTCPDevice(port: port) { _ in .streamReports }
        device = fake
        try fake.start()

        try await waitUntil("the service connected once the device was up", timeout: 10) { service.isConnected }
        XCTAssertFalse(service.isReconnecting)
    }

    /// Leaving Live Mode while a connection is being refused used to leave its escalation
    /// timer behind; the next refused connection then never escalated and sat in
    /// `.waiting` with no retry, so the tile stayed offline after the device came back.
    func testLiveModeToggleWhileRefusedStillRecovers() async throws {
        let port = try FakeShureTCPDevice.freePort()
        let timing = ShureConnectionTiming(
            silenceThresholdSeconds: 60,
            silenceCheckIntervalSeconds: 0.1,
            waitingEscalationSeconds: 0.5,
            reconnectDelayScale: 0.1
        )
        let service = makeService(port: port, timing: timing)
        service.setLiveModeEnabled(true)

        // Give the refused connection time to reach .waiting and arm its escalation timer.
        try await Task.sleep(nanoseconds: 200_000_000)
        service.setLiveModeEnabled(false)
        // Let the old timer fire while nothing is connected.
        try await Task.sleep(nanoseconds: 700_000_000)
        service.setLiveModeEnabled(true)
        try await Task.sleep(nanoseconds: 300_000_000)

        let fake = FakeShureTCPDevice(port: port) { _ in .streamReports }
        device = fake
        try fake.start()

        try await waitUntil("the service connected once the device was up", timeout: 10) { service.isConnected }
    }

    // MARK: - Helpers

    private func makeService(port: NWEndpoint.Port, timing: ShureConnectionTiming) -> ShureWirelessService {
        let service = ShureWirelessService(deviceID: nil)
        var config = ExternalDeviceConfig(name: "Test P10T", kind: .shureWireless, host: "127.0.0.1", port: port.rawValue)
        config.shureModelIdentifier = "P10T"
        service.device = config
        service.connectionTiming = timing
        self.service = service
        return service
    }

    private func waitUntil(
        _ description: String,
        timeout: TimeInterval = 5,
        condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out waiting for \(description)")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}

/// A minimal stand-in for a P10T's TCP 2202 control port.
final class FakeShureTCPDevice: @unchecked Sendable {
    enum Behavior {
        /// Sends a REPORT line every 100 ms.
        case streamReports
        /// Streams REPORTs for `seconds`, then closes its end.
        case closeAfter(seconds: TimeInterval)
        /// Accepts and never sends anything.
        case silent
    }

    private let requestedPort: NWEndpoint.Port
    private var boundPort: NWEndpoint.Port?
    private let behaviorForConnection: (Int) -> Behavior
    private let queue = DispatchQueue(label: "FakeShureTCPDevice")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var accepted = 0
    private var closedByRelay = 0
    private var stopped = false

    var acceptedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return accepted
    }

    /// Connections Relay opened and hasn't closed.
    var openCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return accepted - closedByRelay
    }

    /// The port it listens on (known once started when created with `.any`).
    var port: NWEndpoint.Port {
        lock.lock()
        defer { lock.unlock() }
        return boundPort ?? requestedPort
    }

    /// `behavior` is given the 1-based index of each accepted connection.
    init(port: NWEndpoint.Port = .any, behavior: @escaping (Int) -> Behavior) {
        self.requestedPort = port
        self.behaviorForConnection = behavior
    }

    /// A loopback port nothing is listening on.
    static func freePort() throws -> NWEndpoint.Port {
        let probe = try NWListener(using: loopbackParameters(), on: .any)
        let ready = DispatchSemaphore(value: 0)
        probe.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        probe.newConnectionHandler = { $0.cancel() }
        probe.start(queue: DispatchQueue(label: "FakeShureTCPDevice.freePort"))
        guard ready.wait(timeout: .now() + 2) == .success, let port = probe.port else {
            probe.cancel()
            throw NWError.posix(.EADDRNOTAVAIL)
        }
        probe.cancel()
        return port
    }

    private static func loopbackParameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        return parameters
    }

    /// Starts listening. Rebinding a port that was just released can briefly fail, so
    /// this retries for a few seconds.
    func start() throws {
        let deadline = Date().addingTimeInterval(5)
        while true {
            if let listener = try? startListener(on: requestedPort) {
                self.listener = listener
                return
            }
            if Date() > deadline { throw NWError.posix(.EADDRINUSE) }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func startListener(on port: NWEndpoint.Port) throws -> NWListener {
        let listener = try NWListener(using: Self.loopbackParameters(), on: port)
        let settled = DispatchSemaphore(value: 0)
        final class Outcome: @unchecked Sendable { var ready = false }
        let outcome = Outcome()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                outcome.ready = true
                settled.signal()
            case .failed, .waiting:
                settled.signal()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        guard settled.wait(timeout: .now() + 2) == .success, outcome.ready, let bound = listener.port else {
            listener.stateUpdateHandler = nil
            listener.cancel()
            throw NWError.posix(.EADDRINUSE)
        }
        lock.lock()
        boundPort = bound
        lock.unlock()
        return listener
    }

    func stop() {
        lock.lock()
        stopped = true
        let open = connections
        connections.removeAll()
        lock.unlock()
        listener?.cancel()
        listener = nil
        open.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        accepted += 1
        let index = accepted
        connections.append(connection)
        lock.unlock()

        connection.start(queue: queue)
        drain(connection)
        switch behaviorForConnection(index) {
        case .silent:
            break
        case .closeAfter(let seconds):
            stream(on: connection)
            queue.asyncAfter(deadline: .now() + seconds) { connection.cancel() }
        case .streamReports:
            stream(on: connection)
        }
    }

    private func noteClosed() {
        lock.lock()
        closedByRelay += 1
        lock.unlock()
    }

    private static let report = "< REPORT 1 AUDIO_IN_LVL_L 020 >\r\n"

    private func stream(on connection: NWConnection) {
        lock.lock()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped, connection.state != .cancelled else { return }
        send(Self.report, on: connection)
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.stream(on: connection)
        }
    }

    private func send(_ text: String, on connection: NWConnection) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    /// Reads and discards whatever Relay sends, so its sends never back up.
    private func drain(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] _, _, isComplete, error in
            guard error == nil, !isComplete else {
                self?.noteClosed()
                return
            }
            self?.drain(connection)
        }
    }
}
