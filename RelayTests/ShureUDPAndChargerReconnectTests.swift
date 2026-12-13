import Network
import XCTest
@testable import Relay

/// The other long-lived Shure connections: the Axient UDP-only path in
/// `ShureWirelessService` and `ShureChargerConnection`. Like `ShureLiveReconnectTests`, these
/// run the real Network.framework code against fakes on localhost.
@MainActor
final class ShureUDPAndChargerReconnectTests: XCTestCase {
    private var service: ShureWirelessService?
    private var charger: ShureChargerConnection?
    private var tcpDevice: FakeShureTCPDevice?
    private var udpDevice: FakeShureUDPDevice?
    /// ANX4/ADTD/ADTQ are Preview models; the UDP tests switch Preview on and put it back.
    private var savedPreviewSetting: Any??

    override func tearDown() async throws {
        if let saved = savedPreviewSetting {
            if let value = saved {
                UserDefaults.standard.set(value, forKey: RelayBuildConfig.previewFeaturesKey)
            } else {
                UserDefaults.standard.removeObject(forKey: RelayBuildConfig.previewFeaturesKey)
            }
            savedPreviewSetting = nil
        }
        service?.setLiveModeEnabled(false)
        service = nil
        charger?.stop()
        charger = nil
        tcpDevice?.stop()
        tcpDevice = nil
        udpDevice?.stop()
        udpDevice = nil
        try await super.tearDown()
    }

    // MARK: - Axient UDP only

    /// A UDP-only receiver that is off (nothing on its port) keeps being retried. UDP
    /// reports no failure for this, so it relies on the silence watchdog.
    func testUDPOnlyRetriesWhileTheReceiverIsOff() async throws {
        let port = try FakeShureUDPDevice.freePort()
        let service = makeUDPService(port: port, silenceThreshold: 0.6)
        service.setLiveModeEnabled(true)

        try await waitUntil("a reconnect while the receiver is off") { service.isReconnecting }
    }

    /// A UDP receiver that stops answering is replaced: UDP never reports a drop by
    /// itself, so without the silence watchdog the tile sat on its last reading.
    func testUDPOnlyReconnectsWhenTheReceiverGoesSilent() async throws {
        let fake = FakeShureUDPDevice()
        udpDevice = fake
        try fake.start()
        let service = makeUDPService(port: fake.port, silenceThreshold: 0.6)
        service.setLiveModeEnabled(true)

        try await waitUntil("the first UDP flow") { fake.flowCount >= 1 }
        try await waitUntil("a new UDP flow after the receiver went silent") { fake.flowCount >= 2 }
    }

    // MARK: - Chargers

    /// A charger that keeps the connection open but stops answering its periodic full
    /// read is reconnected.
    func testChargerReconnectsWhenItStopsAnswering() async throws {
        let fake = FakeShureTCPDevice { index in index == 1 ? .silent : .streamReports }
        tcpDevice = fake
        try fake.start()

        var states: [ShureChargerState.Connection] = []
        let charger = ShureChargerConnection(
            host: "127.0.0.1",
            port: Int(fake.port.rawValue),
            refreshInterval: 0.3,
            initialRetryDelay: 0.1,
            onLine: { _ in },
            onConnection: { states.append($0) }
        )
        self.charger = charger
        charger.start()

        try await waitUntil("a second connection after the charger went silent") { fake.acceptedCount >= 2 }
        try await waitUntil("the charger connected again") { states.last == .connected }
    }

    /// A charger that closes its end, or refuses and then comes up, is reconnected.
    func testChargerReconnectsAfterCloseAndRefusal() async throws {
        let fake = FakeShureTCPDevice { index in index == 1 ? .closeAfter(seconds: 0.3) : .streamReports }
        tcpDevice = fake
        try fake.start()

        var states: [ShureChargerState.Connection] = []
        let charger = ShureChargerConnection(
            host: "127.0.0.1",
            port: Int(fake.port.rawValue),
            refreshInterval: 60,
            initialRetryDelay: 0.1,
            onLine: { _ in },
            onConnection: { states.append($0) }
        )
        self.charger = charger
        charger.start()

        try await waitUntil("a second connection after the charger closed the first") { fake.acceptedCount >= 2 }
        try await waitUntil("the charger connected again") { states.last == .connected }
    }

    // MARK: - Helpers

    private func makeUDPService(port: NWEndpoint.Port, silenceThreshold: TimeInterval) -> ShureWirelessService {
        if savedPreviewSetting == nil {
            savedPreviewSetting = .some(UserDefaults.standard.object(forKey: RelayBuildConfig.previewFeaturesKey))
        }
        UserDefaults.standard.set(true, forKey: RelayBuildConfig.previewFeaturesKey)
        let service = ShureWirelessService(deviceID: nil)
        var config = ExternalDeviceConfig(name: "Test ANX4", kind: .shureWireless, host: "127.0.0.1", port: 2202)
        config.shureModelIdentifier = "ANX4"
        config.shureTransportMode = .udpPreferred
        config.shureSdtHost = "127.0.0.1"
        config.shureSdtPort = port.rawValue
        service.device = config
        XCTAssertEqual(config.shureNetworkModel, .anx4)
        service.connectionTiming = ShureConnectionTiming(
            silenceThresholdSeconds: silenceThreshold,
            silenceCheckIntervalSeconds: 0.1,
            waitingEscalationSeconds: 0.3,
            reconnectDelayScale: 0.1
        )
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

/// A UDP endpoint on localhost that reads whatever arrives and never answers. Each new
/// source port Relay sends from counts as a new flow.
final class FakeShureUDPDevice: @unchecked Sendable {
    private let queue = DispatchQueue(label: "FakeShureUDPDevice")
    private let lock = NSLock()
    private var listener: NWListener?
    private var flows: [NWConnection] = []
    private var boundPort: NWEndpoint.Port?

    var flowCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return flows.count
    }

    var port: NWEndpoint.Port {
        lock.lock()
        defer { lock.unlock() }
        return boundPort ?? .any
    }

    private static func loopbackParameters() -> NWParameters {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        return parameters
    }

    /// A loopback UDP port nothing is listening on.
    static func freePort() throws -> NWEndpoint.Port {
        let probe = FakeShureUDPDevice()
        try probe.start()
        let port = probe.port
        probe.stop()
        return port
    }

    func start() throws {
        let listener = try NWListener(using: Self.loopbackParameters(), on: .any)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready, .failed: ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] flow in
            guard let self else { return }
            self.lock.lock()
            self.flows.append(flow)
            self.lock.unlock()
            flow.start(queue: self.queue)
            self.drain(flow)
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 2) == .success, let bound = listener.port else {
            listener.cancel()
            throw NWError.posix(.EADDRNOTAVAIL)
        }
        lock.lock()
        boundPort = bound
        lock.unlock()
        self.listener = listener
    }

    func stop() {
        lock.lock()
        let open = flows
        flows.removeAll()
        lock.unlock()
        listener?.cancel()
        listener = nil
        open.forEach { $0.cancel() }
    }

    private func drain(_ flow: NWConnection) {
        flow.receiveMessage { [weak self] _, _, _, error in
            guard error == nil else { return }
            self?.drain(flow)
        }
    }
}
