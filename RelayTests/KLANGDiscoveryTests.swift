import XCTest
@testable import Relay

/// Scan Network's KLANG search. Replies follow what a KLANG:vokal+ on KOS 6.1.3 sends, with
/// made-up names, serials and addresses.
final class KLANGDiscoveryTests: XCTestCase {

    // MARK: Fixtures

    /// One `/KLANGapp/control/UserInfo` (`,ssiFssissiisiiiisss`), as the processor sends per mix.
    private func userInfo(mix: Int32, mixName: String, serial: String = "KLA00001", address: String = "192.0.2.58",
                          product: String = "KLANG:vokal+", kos: String = "6.1.3", unit: String = "Test Unit(2)",
                          mixCount: Int32 = 12) -> Data {
        KLANGOSC.encode(address: "/KLANGapp/control/UserInfo", arguments: [
            .string(mixName), .string("inst_x\(mix)"), .int(mix), .bool(false), .string(serial), .string(address),
            .int(9110), .string(product), .string(kos), .int(0), .int(5000), .string(unit), .int(64), .int(mixCount),
            .int(0), .int(0), .string("0"), .string(""), .string("c0de"),
        ])
    }

    /// An OSC bundle holding `messages`, the way replies arrive.
    private func bundle(_ messages: [Data]) -> Data {
        var data = Data("#bundle\0".utf8)
        data.append(contentsOf: [0, 0, 0, 0, 0, 0, 0, 1])
        for message in messages {
            var size = UInt32(message.count).bigEndian
            data.append(Data(bytes: &size, count: 4))
            data.append(message)
        }
        return data
    }

    private func processor(ip: String, serial: String = "KLA00001", reported: String = "192.0.2.58",
                           unit: String = "Test Unit(2)") -> KLANGDiscoveredProcessor {
        KLANGDiscoveredProcessor(ipAddress: ip, unitName: unit, product: "KLANG:vokal+", kos: "6.1.3",
                                 serial: serial, reportedAddress: reported, mixCount: 12)
    }

    // MARK: Request

    /// The scan sends only KLANG's documented discovery request, which changes nothing.
    func testProbeIsTheReadOnlyConnectRequest() {
        let request = KLANGScanIdentity.probe(replyPort: 50123, uid: "ab12")
        XCTAssertEqual(request, .connect(replyPort: 50123, clientName: "Relay Scan", uid: "ab12"))
        XCTAssertTrue(KLANGProtocol.readOnlyAddresses.contains(request.address))
        XCTAssertFalse(KLANGProtocol.isWriteAddress(request.address))
        XCTAssertEqual(KLANGOSC.decode(request.encoded), [KLANGOSCMessage(
            address: "/KLANGfabrik/control/ConnectRequest",
            arguments: [.int(50123), .int(KLANGProtocol.clientVersion), .int(KLANGProtocol.technicianMode),
                        .string("Relay Scan"), .string("ab12")]
        )])
    }

    func testProbeCountIsSmall() {
        let subnets = [LocalIPv4Subnet(interfaceName: "en8", address: 0x0A0B_3D06, netmask: 0xFFFF_FE00)]
        let targets = KLANGScanIdentity.broadcastTargets(for: subnets)
        XCTAssertEqual(targets, ["10.11.61.255", "255.255.255.255"])
        XCTAssertLessThanOrEqual(targets.count * KLANGScanIdentity.sendRounds, 4)
    }

    func testBroadcastTargetsSkipDuplicatesAndPointToPointLinks() {
        let subnets = [
            LocalIPv4Subnet(interfaceName: "en0", address: 0xC0A8_0105, netmask: 0xFFFF_FF00),
            LocalIPv4Subnet(interfaceName: "en1", address: 0xC0A8_0106, netmask: 0xFFFF_FF00),
            LocalIPv4Subnet(interfaceName: "en2", address: 0xFFFF_FFFF, netmask: 0xFFFF_FFFF),
        ]
        XCTAssertEqual(KLANGScanIdentity.broadcastTargets(for: subnets), ["192.168.1.255", "255.255.255.255"])
        XCTAssertEqual(KLANGScanIdentity.broadcastTargets(for: []), ["255.255.255.255"])
    }

    // MARK: Reply parsing

    func testReplyBundleGivesOneProcessor() throws {
        let reply = bundle([userInfo(mix: 1, mixName: "VOX"), userInfo(mix: 2, mixName: "KEYS"),
                            userInfo(mix: 3, mixName: "WT 1")])
        let found = try XCTUnwrap(KLANGScanIdentity.processor(fromDatagram: reply, sourceIP: "192.0.2.58"))
        XCTAssertEqual(found.ipAddress, "192.0.2.58")
        XCTAssertEqual(found.unitName, "Test Unit(2)")
        XCTAssertEqual(found.product, "KLANG:vokal+")
        XCTAssertEqual(found.kos, "6.1.3")
        XCTAssertEqual(found.serial, "KLA00001")
        XCTAssertEqual(found.reportedAddress, "192.0.2.58")
        XCTAssertEqual(found.mixCount, 12)
        XCTAssertFalse(found.isVersionMismatch)
        XCTAssertEqual(found.displayName, "Test Unit(2)")
        XCTAssertEqual(found.modelDescription, "KLANG:vokal+ · KOS 6.1.3")
    }

    func testSingleUserInfoMessageParses() {
        let found = KLANGScanIdentity.processor(fromDatagram: userInfo(mix: 1, mixName: "VOX"), sourceIP: " 192.0.2.58 ")
        XCTAssertEqual(found?.ipAddress, "192.0.2.58")
        XCTAssertEqual(found?.unitName, "Test Unit(2)")
    }

    func testVersionMismatchStillListsTheProcessor() throws {
        let reply = KLANGOSC.encode(address: "/KLANGapp/control/UserInfo", arguments: [.string("Version Mismatch"), .string("")])
        let found = try XCTUnwrap(KLANGScanIdentity.processor(fromDatagram: reply, sourceIP: "192.0.2.60"))
        XCTAssertTrue(found.isVersionMismatch)
        XCTAssertFalse(found.hasReportedName)
        XCTAssertEqual(found.displayName, KLANGDiscoveredProcessor.fallbackName)
        XCTAssertNil(found.modelDescription)
    }

    func testOtherTrafficIsIgnored() {
        let meters = KLANGOSC.encode(address: "/KLANGfabrik/user/OutputMeters", arguments: [.int(4), .int(0x5050_5050)])
        XCTAssertNil(KLANGScanIdentity.processor(fromDatagram: meters, sourceIP: "192.0.2.58"))
        let xinfo = KLANGOSC.encode(address: "/xinfo", arguments: [.string("192.0.2.9"), .string("X32"), .string("X32"), .string("4.06")])
        XCTAssertNil(KLANGScanIdentity.processor(fromDatagram: xinfo, sourceIP: "192.0.2.9"))
        XCTAssertNil(KLANGScanIdentity.processor(fromDatagram: Data("garbage".utf8), sourceIP: "192.0.2.9"))
        XCTAssertNil(KLANGScanIdentity.processor(fromDatagram: Data(), sourceIP: "192.0.2.9"))
        // A malformed UserInfo (no mix number) isn't a processor either.
        let partial = KLANGOSC.encode(address: "/KLANGapp/control/UserInfo", arguments: [.string("VOX")])
        XCTAssertNil(KLANGScanIdentity.processor(fromDatagram: partial, sourceIP: "192.0.2.58"))
    }

    /// KLANG:app on an iPad answers the scan too (seen live 2026-12-10), as a one-mix "KLANG:app".
    func testKLANGAppReplyIsNotAProcessor() {
        let app = userInfo(mix: 1, mixName: "VOX", serial: "A1B2", address: "192.0.2.35", product: "KLANG:app",
                           unit: "iPad13-ab12", mixCount: 1)
        XCTAssertNil(KLANGScanIdentity.processor(fromDatagram: app, sourceIP: "192.0.2.35"))
        XCTAssertTrue(KLANGScanIdentity.isKLANGApp(product: " klang:app "))
        XCTAssertFalse(KLANGScanIdentity.isKLANGApp(product: "KLANG:vokal+"))
        XCTAssertFalse(KLANGScanIdentity.isKLANGApp(product: "KLANG:konductor"))
    }

    func testReplyWithoutSourceAddressIsIgnored() {
        XCTAssertNil(KLANGScanIdentity.processor(fromDatagram: userInfo(mix: 1, mixName: "VOX"), sourceIP: ""))
    }

    func testNamelessProcessorFallsBackToProduct() {
        let found = KLANGScanIdentity.processor(fromDatagram: userInfo(mix: 1, mixName: "VOX", unit: "  "), sourceIP: "192.0.2.58")
        XCTAssertEqual(found?.displayName, "KLANG:vokal+")
        XCTAssertEqual(found?.hasReportedName, false)
    }

    // MARK: Dedupe

    func testRepeatRepliesFromOneProcessorMergeToOne() {
        var list: [KLANGDiscoveredProcessor] = []
        // One reply per mix, for each of two broadcast addresses and two send rounds.
        for _ in 0..<(12 * 2 * 2) {
            list = KLANGScanIdentity.merging(processor(ip: "192.0.2.58"), into: list)
        }
        XCTAssertEqual(list, [processor(ip: "192.0.2.58")])
    }

    func testTwoProcessorsStaySeparate() {
        var list = KLANGScanIdentity.merging(processor(ip: "192.0.2.58"), into: [])
        list = KLANGScanIdentity.merging(processor(ip: "192.0.2.57", serial: "KLA00002", reported: "192.0.2.57", unit: "Test Unit(1)"), into: list)
        XCTAssertEqual(list.map(\.ipAddress), ["192.0.2.58", "192.0.2.57"])
        XCTAssertEqual(list.map(\.unitName), ["Test Unit(2)", "Test Unit(1)"])
    }

    /// A processor that answers over its self-assigned address and its LAN address is one row,
    /// at the LAN address, whichever reply comes first.
    func testSameSerialOverTwoInterfacesKeepsTheLANAddress() {
        let lan = processor(ip: "192.0.2.58")
        let linkLocal = processor(ip: "169.254.7.13")
        XCTAssertEqual(KLANGScanIdentity.merging(linkLocal, into: [lan]), [lan])
        XCTAssertEqual(KLANGScanIdentity.merging(lan, into: [linkLocal]), [lan])
    }

    func testReportedAddressWinsOverFirstSeen() {
        let other = processor(ip: "10.0.0.58", reported: "192.0.2.58")
        let reported = processor(ip: "192.0.2.58", reported: "192.0.2.58")
        XCTAssertEqual(KLANGScanIdentity.merging(reported, into: [other]).map(\.ipAddress), ["192.0.2.58"])
        XCTAssertEqual(KLANGScanIdentity.merging(other, into: [reported]).map(\.ipAddress), ["192.0.2.58"])
    }

    func testFullReplyReplacesVersionMismatchAtSameAddress() {
        let mismatch = KLANGDiscoveredProcessor(ipAddress: "192.0.2.58", unitName: "", product: "", kos: "",
                                                serial: "", reportedAddress: "", mixCount: 0, isVersionMismatch: true)
        let full = processor(ip: "192.0.2.58")
        XCTAssertEqual(KLANGScanIdentity.merging(full, into: [mismatch]), [full])
        XCTAssertEqual(KLANGScanIdentity.merging(mismatch, into: [full]), [full])
    }

    // MARK: Scan UID

    func testScanUIDIsKeptAndNeverTheConnectionUID() throws {
        let suite = "KLANGDiscoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("ab12", forKey: KLANGClientIdentity.defaultsKey)
        let first = KLANGScanIdentity.uid(defaults: defaults)
        XCTAssertTrue(KLANGClientIdentity.isValid(first))
        XCTAssertNotEqual(first, "ab12")
        XCTAssertEqual(KLANGScanIdentity.uid(defaults: defaults), first)

        // A saved scan UID that clashes with the connection's is replaced.
        defaults.set("ab12", forKey: KLANGScanIdentity.uidDefaultsKey)
        XCTAssertNotEqual(KLANGScanIdentity.uid(defaults: defaults), "ab12")
    }

    func testScanUIDDoesNotCreateTheConnectionUID() throws {
        let suite = "KLANGDiscoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        _ = KLANGScanIdentity.uid(defaults: defaults)
        XCTAssertNil(defaults.string(forKey: KLANGClientIdentity.defaultsKey))
    }

    // MARK: Scan rows and saved devices

    @MainActor
    func testScanRowAddsAProcessorOnPort9110() {
        let row = ExternalDeviceDiscoveryService.klangResult(for: processor(ip: "192.0.2.58"))
        XCTAssertEqual(row.kind, .klangProcessor)
        XCTAssertEqual(row.name, "Test Unit(2)")
        XCTAssertEqual(row.model, "KLANG:vokal+ · KOS 6.1.3")
        XCTAssertEqual(row.storedHost, "192.0.2.58")
        XCTAssertEqual(row.port, KLANGProtocol.processorPort)
        XCTAssertEqual(ExternalDeviceScanAdding.port(for: row), 9110)
        XCTAssertNil(ExternalDeviceScanAdding.shureModelIdentifier(for: row, service: ExternalDeviceDiscoveryService()))
        XCTAssertEqual(ExternalDeviceScanAdding.klangUnitName(for: row), "Test Unit(2)")
    }

    @MainActor
    func testFallbackNameIsNotUsedToMatch() {
        let mismatch = KLANGDiscoveredProcessor(ipAddress: "192.0.2.60", unitName: "", product: "", kos: "",
                                                serial: "", reportedAddress: "", mixCount: 0, isVersionMismatch: true)
        let row = ExternalDeviceDiscoveryService.klangResult(for: mismatch)
        XCTAssertNil(ExternalDeviceScanAdding.klangUnitName(for: row))
    }

    private func savedKLANG(_ name: String, host: String) -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: name, kind: .klangProcessor, host: host, port: 9110)
    }

    func testProcessorAtSavedAddressIsAlreadyAdded() {
        let saved = savedKLANG("KLANG", host: "192.0.2.58")
        let match = ExternalDeviceScanMatcher.match(
            kind: .klangProcessor, host: "192.0.2.58", shureCID: nil, shureDeviceName: nil,
            klangUnitName: "Test Unit(2)", in: [saved]
        )
        XCTAssertEqual(match, .alreadyAdded(saved.id))
    }

    func testProcessorWithSavedNameAtNewAddressIsMoved() {
        let saved = savedKLANG("Test Unit(2)", host: "192.0.2.58")
        let other = savedKLANG("Test Unit(1)", host: "192.0.2.57")
        let match = ExternalDeviceScanMatcher.match(
            kind: .klangProcessor, host: "192.0.2.80", shureCID: nil, shureDeviceName: nil,
            klangUnitName: "test unit(2) ", in: [other, saved]
        )
        XCTAssertEqual(match, .moved(saved.id, previousHost: "192.0.2.58"))
    }

    func testAmbiguousOrMissingNameIsNew() {
        let a = savedKLANG("Test Unit", host: "192.0.2.58")
        let b = savedKLANG("Test Unit", host: "192.0.2.57")
        XCTAssertEqual(ExternalDeviceScanMatcher.match(
            kind: .klangProcessor, host: "192.0.2.80", shureCID: nil, shureDeviceName: nil,
            klangUnitName: "Test Unit", in: [a, b]
        ), .new)
        XCTAssertEqual(ExternalDeviceScanMatcher.match(
            kind: .klangProcessor, host: "192.0.2.80", shureCID: nil, shureDeviceName: nil,
            klangUnitName: nil, in: [a]
        ), .new)
    }

    /// A console that happens to share the processor's name isn't a match.
    func testNameMatchStaysWithinKLANGDevices() {
        let console = ExternalDeviceConfig(name: "Test Unit(2)", kind: .audioConsole, host: "192.0.2.58", port: 10023)
        XCTAssertEqual(ExternalDeviceScanMatcher.match(
            kind: .klangProcessor, host: "192.0.2.80", shureCID: nil, shureDeviceName: nil,
            klangUnitName: "Test Unit(2)", in: [console]
        ), .new)
    }
}
