import Network
import XCTest
@testable import Relay

final class ExternalDeviceScanMatcherTests: XCTestCase {
    private func shure(_ name: String, host: String, cid: UUID? = nil, deviceIDName: String? = nil) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: name, kind: .shureWireless, host: host, port: 2202)
        device.shureDiscoveryCID = cid
        device.shureDeviceIDName = deviceIDName
        return device
    }

    // MARK: - Matching

    func testSameCIDAtSameHostIsAlreadyAdded() {
        let cid = UUID()
        let saved = shure("MIC3.101", host: "192.168.1.101", cid: cid)
        let match = ExternalDeviceScanMatcher.match(
            kind: .shureWireless, host: "192.168.1.101", shureCID: cid, shureDeviceName: nil, in: [saved]
        )
        XCTAssertEqual(match, .alreadyAdded(saved.id))
    }

    func testSameCIDAtNewHostIsMoved() {
        let cid = UUID()
        let saved = shure("MIC3.101", host: "192.168.1.101", cid: cid)
        let match = ExternalDeviceScanMatcher.match(
            kind: .shureWireless, host: "192.168.1.150", shureCID: cid, shureDeviceName: nil, in: [saved]
        )
        XCTAssertEqual(match, .moved(saved.id, previousHost: "192.168.1.101"))
    }

    func testHostMatchIgnoresCaseAndWhitespace() {
        let saved = ExternalDeviceConfig(name: "FOH", kind: .audioConsole, host: " Mixer.local ", port: 10023)
        let match = ExternalDeviceScanMatcher.match(
            kind: .audioConsole, host: "mixer.local", shureCID: nil, shureDeviceName: nil, in: [saved]
        )
        XCTAssertEqual(match, .alreadyAdded(saved.id))
    }

    func testHostMatchRequiresSameKind() {
        let saved = ExternalDeviceConfig(name: "FOH", kind: .audioConsole, host: "192.168.1.20", port: 10023)
        let match = ExternalDeviceScanMatcher.match(
            kind: .shureWireless, host: "192.168.1.20", shureCID: nil, shureDeviceName: nil, in: [saved]
        )
        XCTAssertEqual(match, .new)
    }

    func testSavedDeviceWithoutCIDMatchesByHost() {
        // Devices added before CIDs were saved have none; the IP still identifies them.
        let saved = shure("MIC3.101", host: "192.168.1.101")
        let match = ExternalDeviceScanMatcher.match(
            kind: .shureWireless, host: "192.168.1.101", shureCID: UUID(), shureDeviceName: "MIC3.101", in: [saved]
        )
        XCTAssertEqual(match, .alreadyAdded(saved.id))
    }

    func testUniqueDeviceNameAtNewHostIsMoved() {
        let saved = shure("Lead vocal", host: "192.168.1.101", deviceIDName: "MIC3.101")
        let other = shure("Choir", host: "192.168.1.102", deviceIDName: "MIC3.102")
        let match = ExternalDeviceScanMatcher.match(
            kind: .shureWireless, host: "192.168.1.150", shureCID: nil, shureDeviceName: " mic3.101 ", in: [saved, other]
        )
        XCTAssertEqual(match, .moved(saved.id, previousHost: "192.168.1.101"))
    }

    func testSharedDeviceNameIsNotTrustedForAMove() {
        let first = shure("PSM A", host: "192.168.1.100", deviceIDName: "IEM3.107")
        let second = shure("PSM B", host: "192.168.1.100", deviceIDName: "IEM3.107")
        let match = ExternalDeviceScanMatcher.match(
            kind: .shureWireless, host: "192.168.1.160", shureCID: nil, shureDeviceName: "IEM3.107", in: [first, second]
        )
        XCTAssertEqual(match, .new)
    }

    func testDeviceNameDoesNotMoveNonShureDevices() {
        var saved = ExternalDeviceConfig(name: "SR", kind: .sennheiserWireless, host: "192.168.1.30", port: 45)
        saved.shureDeviceIDName = "SR1"
        let match = ExternalDeviceScanMatcher.match(
            kind: .sennheiserWireless, host: "192.168.1.31", shureCID: nil, shureDeviceName: "SR1", in: [saved]
        )
        XCTAssertEqual(match, .new)
    }

    func testUnknownDeviceIsNew() {
        let saved = shure("MIC3.101", host: "192.168.1.101", cid: UUID(), deviceIDName: "MIC3.101")
        let match = ExternalDeviceScanMatcher.match(
            kind: .shureWireless, host: "192.168.1.120", shureCID: UUID(), shureDeviceName: "MIC3.120", in: [saved]
        )
        XCTAssertEqual(match, .new)
    }

    // MARK: - Name replies

    func testReceiverDeviceIDReplyIsTrimmed() {
        XCTAssertEqual(ShureScanIdentity.name(fromFrame: "< REP DEVICE_ID {MIC3.101    } >"), "MIC3.101")
    }

    func testDeviceIDWithSpacesInsideBraces() {
        XCTAssertEqual(ShureScanIdentity.name(fromFrame: "< REP DEVICE_ID {Lead Vox    } >"), "Lead Vox")
    }

    func testTransmitterDeviceNameReply() {
        XCTAssertEqual(ShureScanIdentity.name(fromFrame: "< REPORT DEVICE_NAME IEM3.101 >"), "IEM3.101")
    }

    func testErrorAndUnrelatedRepliesAreIgnored() {
        XCTAssertNil(ShureScanIdentity.name(fromFrame: "< REP ERR >"))
        XCTAssertNil(ShureScanIdentity.name(fromFrame: "< REP 1 RF_ANTENNA AX >"))
        XCTAssertNil(ShureScanIdentity.name(fromFrame: "< REP DEVICE_ID {        } >"))
    }

    func testFramesSplitAcrossReadsAndInterleaved() {
        let first = ShureScanIdentity.frames(in: "< REP 1 RF_ANTENNA AX >< REP ERR >< REP DEV")
        XCTAssertEqual(first.frames, ["< REP 1 RF_ANTENNA AX >", "< REP ERR >"])
        XCTAssertEqual(first.remainder, "< REP DEV")
        let second = ShureScanIdentity.frames(in: first.remainder + "ICE_ID {MIC3.105    } >\r\n")
        XCTAssertEqual(second.frames.compactMap(ShureScanIdentity.name(fromFrame:)), ["MIC3.105"])
    }

    // MARK: - Query over TCP

    func testQueryNameReadsReplyFromALocalDevice() async throws {
        let device = try await FakeShureDevice.start(reply: "< REP 1 RF_ANTENNA AX >\r\n< REP DEVICE_ID {MIC3.103    } >\r\n")
        defer { device.stop() }
        let name = await ShureScanIdentity.queryName(host: "127.0.0.1", port: device.port, timeout: 3)
        XCTAssertEqual(name, "MIC3.103")
        XCTAssertTrue(device.receivedText().hasPrefix("< GET DEVICE_ID >\r\n"))
    }

    func testQueryNameGivesUpWhenNothingAnswers() async throws {
        let device = try await FakeShureDevice.start(reply: nil)
        defer { device.stop() }
        let started = Date()
        let name = await ShureScanIdentity.queryName(host: "127.0.0.1", port: device.port, timeout: 0.5)
        XCTAssertNil(name)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
    }
}

/// A loopback TCP server that answers the first read with a fixed reply (or never answers).
private final class FakeShureDevice: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "FakeShureDevice")
    private let lock = NSLock()
    private var received = Data()
    private var connections: [NWConnection] = []
    let port: UInt16

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        self.port = port
    }

    static func start(reply: String?) async throws -> FakeShureDevice {
        let listener = try NWListener(using: .tcp, on: .any)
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
            listener.start(queue: DispatchQueue(label: "FakeShureDevice.setup"))
        }
        let device = FakeShureDevice(listener: listener, port: port)
        listener.newConnectionHandler = { [device] connection in
            device.accept(connection, reply: reply)
        }
        return device
    }

    private func accept(_ connection: NWConnection, reply: String?) {
        lock.lock(); connections.append(connection); lock.unlock()
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, _, _ in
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
