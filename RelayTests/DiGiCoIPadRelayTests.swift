import XCTest
import Darwin
@testable import Relay

/// The DiGiCo iPad relay, tested with local UDP sockets standing in for the console and the
/// iPad. Nothing here leaves 127.0.0.1; 192.0.2.x (TEST-NET) addresses are never contacted.
@MainActor
final class DiGiCoIPadRelayTests: XCTestCase {

    private var hubs: [DiGiCoOSCHub] = []
    private var endpoints: [UDPTestEndpoint] = []

    override func tearDown() async throws {
        hubs.forEach { $0.stop() }
        hubs.removeAll()
        endpoints.forEach { $0.close() }
        endpoints.removeAll()
        try await super.tearDown()
    }

    // MARK: - Hub: forwarding

    func testIPadPacketsReachConsoleByteForByte() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port)

        // A real OSC message plus bytes that aren't valid OSC: the relay must not care.
        let message = oscString("/Input_Channels/3/mute") + oscString(",f") + Data([0x3F, 0x80, 0, 0])
        let junk = Data([0x00, 0xFF, 0x10, 0x80, 0x7F])
        ipad.send(message, toPort: hub.configuration.relayListenPort)
        ipad.send(junk, toPort: hub.configuration.relayListenPort)

        XCTAssertEqual(console.receive(), message)
        XCTAssertEqual(console.receive(), junk)
        XCTAssertEqual(hub.currentStats.packetsFromIPad, 2)
        XCTAssertNotNil(hub.currentStats.lastFromIPadAt)
    }

    func testConsolePacketsReachIPadByteForByte() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port)

        let reply = oscString("/Input_Channels/1/Channel_Input/name") + oscString(",s") + oscString("Kick")
        hub.ingestConsolePacket(reply, fromHost: "127.0.0.1")

        XCTAssertEqual(ipad.receive(), reply)
        XCTAssertEqual(hub.currentStats.packetsFromConsole, 1)
    }

    func testConsoleHostMatchIgnoresMappedPrefixAndScope() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port)

        hub.ingestConsolePacket(Data([1, 2, 3, 4]), fromHost: "::ffff:127.0.0.1%lo0")
        XCTAssertEqual(ipad.receive(), Data([1, 2, 3, 4]))
    }

    func testPacketsFromOtherHostsAreNotSentToTheIPad() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port)

        hub.ingestConsolePacket(Data([9, 9, 9, 9]), fromHost: "192.0.2.9")

        XCTAssertNil(ipad.receive(timeout: 0.3))
        XCTAssertEqual(hub.currentStats.packetsFromConsole, 0)
    }

    func testPacketsFromAnotherAddressThanTheIPadAreDropped() throws {
        let console = try endpoint()
        let sender = try endpoint()
        // The configured iPad is a TEST-NET address; our sender is 127.0.0.1.
        let hub = try startHub(console: console, ipadHost: "192.0.2.50", ipadPort: 8001)

        sender.send(Data([1, 2, 3, 4]), toPort: hub.configuration.relayListenPort)

        XCTAssertNil(console.receive(timeout: 0.3))
        XCTAssertEqual(hub.currentStats.packetsFromIPad, 0)
        XCTAssertEqual(hub.currentStats.packetsFromOtherHosts, 1)
        XCTAssertEqual(hub.currentStats.lastOtherHost, "127.0.0.1")
    }

    // MARK: - Hub: lifecycle

    func testPortInUseIsReported() throws {
        let console = try endpoint()
        let squatter = try endpoint()
        let hub = DiGiCoOSCHub(configuration: .init(
            consoleHost: "127.0.0.1", consolePort: console.port,
            ipadHost: "127.0.0.1", relayListenPort: squatter.port, ipadListenPort: 8001,
            announcesToIPad: false
        ))
        hubs.append(hub)
        hub.start()

        guard case .failed(let reason) = hub.currentStats.state else {
            return XCTFail("Expected a failure, got \(hub.currentStats.state)")
        }
        XCTAssertTrue(reason.contains("already in use"), reason)
    }

    func testHostnamesAreRejected() {
        let hub = DiGiCoOSCHub(configuration: .init(
            consoleHost: "console.local", consolePort: 9000,
            ipadHost: "127.0.0.1", relayListenPort: 9001, ipadListenPort: 8001,
            announcesToIPad: false
        ))
        hubs.append(hub)
        hub.start()

        guard case .failed = hub.currentStats.state else {
            return XCTFail("Expected a failure, got \(hub.currentStats.state)")
        }
    }

    func testStopReleasesThePortAndStopsForwarding() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port)
        let port = hub.configuration.relayListenPort

        hub.stop()
        XCTAssertEqual(hub.currentStats.state, .stopped)

        hub.ingestConsolePacket(Data([5, 5, 5, 5]), fromHost: "127.0.0.1")
        XCTAssertNil(ipad.receive(timeout: 0.2))

        // The socket closes on the relay queue right after stop(); allow a moment.
        var rebound: UDPTestEndpoint?
        for _ in 0..<20 where rebound == nil {
            rebound = try? UDPTestEndpoint(port: port)
            if rebound == nil { usleep(25_000) }
        }
        XCTAssertNotNil(rebound, "Port \(port) should be free after stop()")
        if let rebound { endpoints.append(rebound) }
    }

    // MARK: - OSC listener tap

    /// Relay must keep receiving console replies while the relay taps the same listener:
    /// the tap sees the raw datagram and the usual notification still goes out.
    func testRawTapSeesPacketsAndNotificationStillPosts() throws {
        let port = try UDPTestEndpoint.freePort()
        let owner = "digico-ipad-relay-test-\(UUID().uuidString)"
        OSCManager.shared.setAuxiliaryListeningPorts([port], owner: owner)
        defer { OSCManager.shared.setAuxiliaryListeningPorts([], owner: owner) }

        let packet = oscString("/Console/Name") + oscString(",s") + oscString("SD12")
        let tapped = LockedBox<Data?>(nil)
        let tapID = OSCRawPacketTaps.shared.add { data, host, _, localPort in
            guard localPort == port else { return }
            XCTAssertEqual(OSCRawPacketTaps.normalizedHost(host), "127.0.0.1")
            tapped.set(data)
        }
        defer { OSCRawPacketTaps.shared.remove(tapID) }

        let notified = expectation(forNotification: .oscReceivePacketDidArrive, object: nil) { note in
            (note.userInfo?["localPort"] as? UInt16) == port
                && (note.userInfo?["address"] as? String) == "/Console/Name"
                && (note.userInfo?["payloadText"] as? String) == "SD12"
        }

        // The listener binds asynchronously; resend until the tap sees the packet.
        let sender = try endpoint()
        for _ in 0..<20 where tapped.get() == nil {
            sender.send(packet, toPort: port)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }

        XCTAssertEqual(tapped.get(), packet)
        wait(for: [notified], timeout: 2)
    }

    // MARK: - Client bundle splitting

    func testSplitOSCPacketUnpacksBundles() {
        let a = oscString("/Layout/Layout/Banks") + oscString(",s") + oscString("Bank 1")
        let b = oscString("/Console/Name") + oscString(",s") + oscString("SD12")
        var bundle = oscString("#bundle") + Data(repeating: 0, count: 7) + Data([1])
        for element in [a, b] {
            var size = UInt32(element.count).bigEndian
            bundle += Data(bytes: &size, count: 4) + element
        }

        XCTAssertEqual(DiGiCoOSCClient.splitOSCPacket(bundle), [a, b])
        XCTAssertEqual(DiGiCoOSCClient.splitOSCPacket(a), [a])
    }

    // MARK: - Meters

    private let kickLeft = "/Input_Channels/1/Channel_Input/post_meter/left"
    private let snareLeft = "/Input_Channels/2/Channel_Input/post_meter/left"

    func testRelayMetersAreRequestedOnHighSlotsAtStart() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        _ = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port,
                         meterAddresses: [kickLeft, snareLeft])

        XCTAssertEqual(console.receive(), DiGiCoMeterOSC.encodeRequest(slot: 32, address: kickLeft))
        XCTAssertEqual(console.receive(), DiGiCoMeterOSC.encodeRequest(slot: 33, address: snareLeft))
    }

    func testIPadClearBurstIsPassedOnThenRelayMetersAreRequestedOnce() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port,
                               meterAddresses: [kickLeft])
        XCTAssertEqual(console.receive(), DiGiCoMeterOSC.encodeRequest(slot: 32, address: kickLeft))

        let clear = DiGiCoMeterOSC.paddedString("/Meters/clear")  // the iPad sends no type tags
        for _ in 0..<5 { ipad.send(clear, toPort: hub.configuration.relayListenPort) }

        for _ in 0..<5 { XCTAssertEqual(console.receive(), clear) }
        XCTAssertEqual(console.receive(), DiGiCoMeterOSC.encodeRequest(slot: 32, address: kickLeft))
        XCTAssertNil(console.receive(timeout: 0.3), "one re-request per burst")
    }

    func testIPadRequestOnARelaySlotWinsAndIsPassedOn() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port,
                               meterAddresses: [kickLeft])
        _ = console.receive()

        let request = DiGiCoMeterOSC.encodeRequest(slot: 32, address: snareLeft)
        ipad.send(request, toPort: hub.configuration.relayListenPort)

        XCTAssertEqual(console.receive(), request)
        XCTAssertEqual(hub.relayMeterSlots, [:])
        XCTAssertEqual(hub.currentStats.meterSlotConflicts, 1)

        // The iPad now owns slot 32, so its values go to the iPad.
        let values = DiGiCoMeterOSC.encodeValues([.init(slot: 32, valueTag: UInt8(ascii: "i"), valueBits: 7)])
        hub.ingestConsolePacket(values, fromHost: "127.0.0.1")
        XCTAssertEqual(ipad.receive(), values)
    }

    func testMeterValuesAreSplitBetweenIPadAndRelay() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port,
                               meterAddresses: [kickLeft, snareLeft])
        let received = LockedBox<[[String: Double]]>([])
        hub.setMeterHandler { values in received.set(received.get() + [values]) }

        let i = UInt8(ascii: "i")
        let mixed = DiGiCoMeterOSC.encodeValues([
            .init(slot: 1, valueTag: i, valueBits: 100),
            .init(slot: 32, valueTag: i, valueBits: 555),
            .init(slot: 5, valueTag: i, valueBits: 200),
            .init(slot: 33, valueTag: UInt8(ascii: "f"), valueBits: Float(0.5).bitPattern),
        ])
        hub.ingestConsolePacket(mixed, fromHost: "127.0.0.1")

        XCTAssertEqual(ipad.receive(), DiGiCoMeterOSC.encodeValues([
            .init(slot: 1, valueTag: i, valueBits: 100),
            .init(slot: 5, valueTag: i, valueBits: 200),
        ]))
        XCTAssertEqual(received.get(), [[kickLeft: 555, snareLeft: 0.5]])

        // Only Relay's slots: nothing goes to the iPad.
        hub.ingestConsolePacket(DiGiCoMeterOSC.encodeValues([.init(slot: 32, valueTag: i, valueBits: 1)]), fromHost: "127.0.0.1")
        XCTAssertNil(ipad.receive(timeout: 0.3))
        XCTAssertEqual(received.get().count, 2)

        // Only the iPad's slots: forwarded byte for byte.
        let ipadOnly = DiGiCoMeterOSC.encodeValues([.init(slot: 3, valueTag: i, valueBits: 9)])
        hub.ingestConsolePacket(ipadOnly, fromHost: "127.0.0.1")
        XCTAssertEqual(ipad.receive(), ipadOnly)
    }

    func testMeterParsing() {
        XCTAssertEqual(DiGiCoMeterOSC.parse(DiGiCoMeterOSC.paddedString("/Meters/clear")), .clear)
        XCTAssertEqual(DiGiCoMeterOSC.parse(DiGiCoMeterOSC.encodeClear()), .clear)
        XCTAssertEqual(DiGiCoMeterOSC.parse(DiGiCoMeterOSC.encodeRequest(slot: 16, address: kickLeft)),
                       .request(slot: 16, address: kickLeft))
        XCTAssertNil(DiGiCoMeterOSC.parse(DiGiCoMeterOSC.paddedString("/Input_Channels/1/mute")))
        // Truncated values message: not parsed, so it would be forwarded untouched.
        let values = DiGiCoMeterOSC.encodeValues([.init(slot: 1, valueTag: UInt8(ascii: "i"), valueBits: 1)])
        XCTAssertNil(DiGiCoMeterOSC.parse(values.prefix(values.count - 4)))
    }

    // MARK: - Console announcement

    /// The console's announcement as captured by the console-meters session: 22 bytes with the
    /// console's address (10.11.60.2) near the end.
    private let capturedAnnouncement = Data([
        0x16, 0, 0, 0, 0xFF, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0x0A, 0x0B, 0x3C, 0x02, 0x68, 0x01,
    ])

    func testAnnouncementAddressIsRewritten() throws {
        let console = try XCTUnwrap(DiGiCoOSCHub.ipv4Address(host: "10.11.60.2", port: 0)).sin_addr
        let mac = try XCTUnwrap(DiGiCoOSCHub.ipv4Address(host: "10.11.60.25", port: 0)).sin_addr

        let rewritten = try XCTUnwrap(DiGiCoOSCHub.rewriteAnnouncement(capturedAnnouncement, consoleIP: console, localIP: mac))
        var expected = capturedAnnouncement
        expected[19] = 25
        XCTAssertEqual(rewritten, expected)

        let other = try XCTUnwrap(DiGiCoOSCHub.ipv4Address(host: "10.11.60.9", port: 0)).sin_addr
        XCTAssertNil(DiGiCoOSCHub.rewriteAnnouncement(capturedAnnouncement, consoleIP: other, localIP: mac))
    }

    func testAnnouncementFromTheConsoleReachesOnlyTheIPad() throws {
        let console = try endpoint()
        let ipad = try endpoint()
        let ipadBeacon = try endpoint()
        let beaconPort = try UDPTestEndpoint.freePort()
        let hub = try startHub(console: console, ipadHost: "127.0.0.1", ipadPort: ipad.port,
                               beacon: (listen: beaconPort, ipad: ipadBeacon.port))
        XCTAssertNil(hub.currentStats.announcementProblem)

        // From 127.0.0.1 (the test "console"), holding 127.0.0.1. The local address toward the
        // iPad is also 127.0.0.1 here, so the bytes come out the same; the rewrite itself is
        // covered above.
        var announcement = capturedAnnouncement
        announcement.replaceSubrange(16..<20, with: [127, 0, 0, 1])
        console.send(announcement, toPort: beaconPort)

        XCTAssertEqual(ipadBeacon.receive(), announcement)
        XCTAssertEqual(hub.currentStats.announcementsForwarded, 1)
        XCTAssertNil(ipad.receive(timeout: 0.2), "announcements go to the iPad's announcement port only")
    }

    // MARK: - Settings

    func testSettingsRoundTripAndDefaultsAreNotStored() throws {
        let suite = "DiGiCoIPadRelayTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()

        XCTAssertEqual(DiGiCoIPadShareSettings.load(deviceId: id, defaults: defaults), DiGiCoIPadShareSettings())

        var settings = DiGiCoIPadShareSettings()
        settings.isEnabled = true
        settings.ipadHost = "192.0.2.50"
        settings.relayListenPort = 9101
        DiGiCoIPadShareSettings.save(settings, deviceId: id, defaults: defaults)
        XCTAssertEqual(DiGiCoIPadShareSettings.load(deviceId: id, defaults: defaults), settings)

        DiGiCoIPadShareSettings.save(DiGiCoIPadShareSettings(), deviceId: id, defaults: defaults)
        XCTAssertTrue(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("digico.ipadShare.") }.isEmpty)
    }

    func testSettingsProblems() {
        var settings = DiGiCoIPadShareSettings()
        settings.isEnabled = true
        XCTAssertNotNil(settings.problem(consoleReplyPort: 8000), "empty host")

        settings.ipadHost = "ipad.local"
        XCTAssertNotNil(settings.problem(consoleReplyPort: 8000), "hostname")

        settings.ipadHost = "192.0.2.50"
        XCTAssertNil(settings.problem(consoleReplyPort: 8000))

        settings.relayListenPort = 8000
        XCTAssertNotNil(settings.problem(consoleReplyPort: 8000), "clashes with the console's reply port")
    }

    func testControllerOnlyRelaysEnabledDiGiCoConsolesWithValidSettings() throws {
        let suite = "DiGiCoIPadRelayTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DiGiCoIPadShareController(defaults: defaults)

        var digico = ExternalDeviceConfig(name: "SD12", kind: .audioConsole, host: "192.0.2.10", port: 0)
        digico.consoleModelIdentifier = AudioConsoleModel.digico.rawValue
        var x32 = ExternalDeviceConfig(name: "X32", kind: .audioConsole, host: "192.0.2.11", port: 10023)
        x32.consoleModelIdentifier = AudioConsoleModel.behringerX32.rawValue

        var settings = DiGiCoIPadShareSettings()
        settings.isEnabled = true
        settings.ipadHost = "192.0.2.50"
        DiGiCoIPadShareSettings.save(settings, deviceId: digico.id, defaults: defaults)
        DiGiCoIPadShareSettings.save(settings, deviceId: x32.id, defaults: defaults)

        XCTAssertFalse(controller.isRelaying(digico.id))
        let config = try XCTUnwrap(controller.desiredConfiguration(for: digico))
        XCTAssertEqual(config, .init(
            consoleHost: "192.0.2.10", consolePort: 9000,
            ipadHost: "192.0.2.50", relayListenPort: 9001, ipadListenPort: 8001
        ))
        XCTAssertNil(controller.desiredConfiguration(for: x32), "not a DiGiCo")

        digico.isEnabled = false
        XCTAssertNil(controller.desiredConfiguration(for: digico), "console turned off")
        digico.isEnabled = true

        settings.isEnabled = false
        DiGiCoIPadShareSettings.save(settings, deviceId: digico.id, defaults: defaults)
        XCTAssertNil(controller.desiredConfiguration(for: digico), "sharing off")
    }

    func testQuitWarningOnlyWhileARelayRuns() throws {
        let suite = "DiGiCoIPadRelayTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = DiGiCoIPadShareController(defaults: defaults)
        var digico = ExternalDeviceConfig(name: "SD12", kind: .audioConsole, host: "192.0.2.10", port: 9000)
        digico.consoleModelIdentifier = AudioConsoleModel.digico.rawValue

        // Not started, so no relay runs and quitting needs no warning.
        XCTAssertEqual(controller.relayingConsoleNames(devices: [digico]), [])
        XCTAssertNil(DiGiCoIPadShareController.quitWarning(consoleNames: []))
    }

    func testQuitWarningNamesTheConsoles() throws {
        let one = try XCTUnwrap(DiGiCoIPadShareController.quitWarning(consoleNames: ["Q338"]))
        XCTAssertEqual(one.title, "Quit Relay while sharing Q338 with a DiGiCo iPad?")
        XCTAssertTrue(one.message.hasPrefix("The DiGiCo iPad connects"))

        let two = try XCTUnwrap(DiGiCoIPadShareController.quitWarning(consoleNames: ["FOH", "Monitors"]))
        XCTAssertEqual(two.title, "Quit Relay while sharing FOH and Monitors with a DiGiCo iPad?")
        XCTAssertTrue(two.message.hasPrefix("Each DiGiCo iPad connects"))

        let three = try XCTUnwrap(DiGiCoIPadShareController.quitWarning(consoleNames: ["A", "B", "C"]))
        XCTAssertEqual(three.title, "Quit Relay while sharing A, B, and C with a DiGiCo iPad?")
    }

    func testConsoleReplyPortFollowsReceivePort() {
        var device = ExternalDeviceConfig(name: "SD12", kind: .audioConsole, host: "192.0.2.10", port: 9000)
        XCTAssertEqual(DiGiCoConsoleSyncService.consoleReplyPort(for: device), 8000)
        device.digicoReceivePort = 7000
        XCTAssertEqual(DiGiCoConsoleSyncService.consoleReplyPort(for: device), 7000)
    }

    // MARK: - Helpers

    private func endpoint() throws -> UDPTestEndpoint {
        let e = try UDPTestEndpoint(port: 0)
        endpoints.append(e)
        return e
    }

    private func startHub(
        console: UDPTestEndpoint,
        ipadHost: String,
        ipadPort: UInt16,
        meterAddresses: [String] = [],
        beacon: (listen: UInt16, ipad: UInt16)? = nil
    ) throws -> DiGiCoOSCHub {
        let hub = DiGiCoOSCHub(configuration: .init(
            consoleHost: "127.0.0.1",
            consolePort: console.port,
            ipadHost: ipadHost,
            relayListenPort: try UDPTestEndpoint.freePort(),
            ipadListenPort: ipadPort,
            announcesToIPad: beacon != nil,
            beaconListenPort: beacon?.listen ?? DiGiCoOSCHub.beaconPort,
            ipadBeaconPort: beacon?.ipad ?? DiGiCoOSCHub.beaconPort,
            meterRerequestDelay: 0.1
        ))
        hubs.append(hub)
        hub.setRelayMeterAddresses(meterAddresses)
        hub.start()
        XCTAssertEqual(hub.currentStats.state, .running)
        return hub
    }

    private func oscString(_ s: String) -> Data {
        var bytes = Array(s.utf8)
        bytes.append(0)
        while bytes.count % 4 != 0 { bytes.append(0) }
        return Data(bytes)
    }

    func testLocalAddressTowardHostUsesTheRoutedInterface() {
        XCTAssertEqual(DiGiCoOSCHub.localIPv4String(toward: "127.0.0.1"), "127.0.0.1")
        XCTAssertNil(DiGiCoOSCHub.localIPv4String(toward: "console.local"))
        XCTAssertNil(DiGiCoOSCHub.localIPv4String(toward: ""))
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.withLock { value } }
    func set(_ newValue: T) { lock.withLock { value = newValue } }
}

/// A UDP socket on 127.0.0.1 with blocking, timed receives.
private final class UDPTestEndpoint {
    struct SocketError: Error { let message: String }

    private var fd: Int32
    let port: UInt16

    init(port requested: UInt16) throws {
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { throw SocketError(message: "socket() failed") }
        var addr = Self.loopback(port: requested)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let reason = String(cString: strerror(errno))
            Darwin.close(sock)
            throw SocketError(message: "bind(\(requested)) failed: \(reason)")
        }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &length) }
        }
        fd = sock
        port = UInt16(bigEndian: actual.sin_port)
    }

    /// A port that was free a moment ago.
    static func freePort() throws -> UInt16 {
        let probe = try UDPTestEndpoint(port: 0)
        let port = probe.port
        probe.close()
        return port
    }

    func send(_ data: Data, toPort port: UInt16) {
        var addr = Self.loopback(port: port)
        _ = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    func receive(timeout: TimeInterval = 2) -> Data? {
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        let count = recv(fd, &buffer, buffer.count, 0)
        guard count > 0 else { return nil }
        return Data(buffer[0..<count])
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    deinit { close() }

    private static func loopback(port: UInt16) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return addr
    }
}
