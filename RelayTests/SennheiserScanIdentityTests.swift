import Network
import XCTest
@testable import Relay

@MainActor
final class SennheiserScanIdentityTests: XCTestCase {
    // MARK: - Replies

    func testReplyWithProductAndName() {
        let reply = Data(#"{"device":{"identity":{"product":"EW-DX EM 4 Dante"},"name":"Stage Left"}}"#.utf8)
        XCTAssertEqual(
            SennheiserScanIdentity.info(fromReply: reply),
            SennheiserScanIdentity.Info(product: "EW-DX EM 4 Dante", name: "Stage Left")
        )
    }

    func testReplyWithOnlyAName() {
        let reply = Data(#"{"device":{"name":" EM2 FOH "}}"#.utf8)
        XCTAssertEqual(SennheiserScanIdentity.info(fromReply: reply)?.name, "EM2 FOH")
        XCTAssertNil(SennheiserScanIdentity.info(fromReply: reply)?.product)
    }

    func testEmptyOrUnrelatedRepliesAreIgnored() {
        XCTAssertNil(SennheiserScanIdentity.info(fromReply: Data(#"{"device":{"identity":{"product":""},"name":null}}"#.utf8)))
        XCTAssertNil(SennheiserScanIdentity.info(fromReply: Data(#"{"osc":{"error":[{"device":[404]}]}}"#.utf8)))
        XCTAssertNil(SennheiserScanIdentity.info(fromReply: Data("not json".utf8)))
    }

    // MARK: - Model

    func testModelComesFromTheReportedProduct() {
        XCTAssertEqual(
            SennheiserScanIdentity.model(serviceName: "Stage Left", port: 45, product: "EW-DX EM 4 Dante"),
            .ewdxEm4Dante
        )
    }

    func testModelFallsBackToTheAdvertisedName() {
        XCTAssertEqual(
            SennheiserScanIdentity.model(serviceName: "EW-DX EM 2-123456", port: 45, product: nil),
            .ewdxEm2
        )
    }

    func testHTTPSOnlyDeviceIsSpectera() {
        XCTAssertEqual(
            SennheiserScanIdentity.model(serviceName: "Base-01", port: 443, product: nil),
            .specteraBaseStation
        )
    }

    func testUnknownDeviceHasNoModel() {
        XCTAssertNil(SennheiserScanIdentity.model(serviceName: "Rack 2", port: 45, product: nil))
    }

    func testOnlySSCv1PortsAreQueried() {
        XCTAssertTrue(SennheiserScanIdentity.isSSCv1(port: 45))
        XCTAssertFalse(SennheiserScanIdentity.isSSCv1(port: 443))
    }

    func testNonWirelessProductsAreLeftOut() {
        XCTAssertTrue(SennheiserScanIdentity.isUnsupportedProduct("TeamConnect Ceiling 2"))
        XCTAssertTrue(SennheiserScanIdentity.isUnsupportedProduct("EW G4 100"))
        XCTAssertFalse(SennheiserScanIdentity.isUnsupportedProduct("EW-DX EM 2 Dante"))
        XCTAssertFalse(SennheiserScanIdentity.isUnsupportedProduct(nil))
    }

    // MARK: - Query over UDP

    func testQueryReadsTheIdentityFromALocalDevice() async throws {
        let device = try await FakeSSCDevice.start(
            reply: #"{"device":{"identity":{"product":"EW-DX EM 2"},"name":"SIM EM2"}}"#
        )
        defer { device.stop() }
        let info = await SennheiserScanIdentity.query(host: "127.0.0.1", port: device.port, timeout: 3)
        XCTAssertEqual(info, SennheiserScanIdentity.Info(product: "EW-DX EM 2", name: "SIM EM2"))
        XCTAssertEqual(device.receivedText(), SennheiserScanIdentity.queryPayload)
    }

    func testQueryGivesUpWhenNothingAnswers() async throws {
        let device = try await FakeSSCDevice.start(reply: nil)
        defer { device.stop() }
        let started = Date()
        let info = await SennheiserScanIdentity.query(host: "127.0.0.1", port: device.port, timeout: 0.5)
        XCTAssertNil(info)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
    }
}

/// A loopback UDP endpoint that answers each datagram with a fixed reply (or never answers).
private final class FakeSSCDevice: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeSSCDevice")
    private let lock = NSLock()
    private var received = Data()
    private var connections: [NWConnection] = []
    let port: UInt16

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start(reply: String?) async throws -> FakeSSCDevice {
        let listener = try NWListener(using: .udp, on: .any)
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let gate = ResumeGate()
            @Sendable func resume(_ result: Result<UInt16, Error>) {
                if gate.claim() { continuation.resume(with: result) }
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: resume(.success(listener.port?.rawValue ?? 0))
                case .failed(let error): resume(.failure(error))
                default: break
                }
            }
            listener.newConnectionHandler = { _ in }
            listener.start(queue: DispatchQueue(label: "FakeSSCDevice.setup"))
        }
        let device = FakeSSCDevice(listener: listener, port: port)
        listener.newConnectionHandler = { [device] connection in
            device.accept(connection, reply: reply)
        }
        return device
    }

    private func accept(_ connection: NWConnection, reply: String?) {
        lock.lock(); connections.append(connection); lock.unlock()
        connection.start(queue: queue)
        connection.receiveMessage { [weak self] data, _, _, _ in
            guard let self else { return }
            if let data {
                self.lock.lock(); self.received.append(data); self.lock.unlock()
            }
            if let reply {
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
            }
        }
    }

    func receivedText() -> String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: received, as: UTF8.self)
    }

    func stop() {
        lock.lock(); let open = connections; lock.unlock()
        open.forEach { $0.cancel() }
        listener.cancel()
    }
}

/// Lets exactly one caller through, from any thread.
private final class ResumeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
