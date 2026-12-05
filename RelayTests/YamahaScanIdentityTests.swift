import XCTest
@testable import Relay

final class YamahaScanIdentityTests: XCTestCase {
    private func data(_ text: String) -> Data { Data(text.utf8) }

    // MARK: - Probe

    func testProbeOnlyAsksReadOnlyDeviceInfo() {
        let lines = String(decoding: YamahaScanIdentity.probe, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines, ["devinfo devicename", "devinfo productname"])
        XCTAssertTrue(String(decoding: YamahaScanIdentity.probe, as: UTF8.self).hasSuffix("\n"))
    }

    // MARK: - Replies

    func testCLReplyWithDeviceName() {
        let identity = YamahaScanIdentity.identity(in: data("OK devinfo devicename \"FOH CL5\"\nOK devinfo productname \"CL5\"\n"))
        XCTAssertEqual(identity?.family, .clql)
        XCTAssertEqual(identity?.productName, "CL5")
        XCTAssertEqual(identity?.displayName, "FOH CL5")
        XCTAssertEqual(identity?.port, YamahaScanIdentity.rcpPort)
    }

    func testDeviceNameErrorFallsBackToTheProductName() {
        let identity = YamahaScanIdentity.identity(in: data("ERROR devinfo devicename UnknownAddress\r\nOK devinfo productname \"DM7\"\r\n"))
        XCTAssertEqual(identity?.family, .dm7)
        XCTAssertNil(identity?.deviceName)
        XCTAssertEqual(identity?.displayName, "Yamaha DM7")
        XCTAssertEqual(identity?.port, YamahaScanIdentity.oscPort)
    }

    func testReplySplitAcrossReadsWaitsForTheNewline() {
        XCTAssertNil(YamahaScanIdentity.identity(in: data("OK devinfo productname \"QL")))
        XCTAssertFalse(YamahaScanIdentity.hasProductNameAnswer(in: data("OK devinfo productname \"QL")))
        XCTAssertEqual(YamahaScanIdentity.identity(in: data("OK devinfo productname \"QL1\"\n"))?.family, .clql)
    }

    func testUnsupportedDevicesAnswerButAreNotConsoles() {
        for product in ["TF5", "DM3", "Rio3224-D2", "MCP1", "PC406-D", "CLASSIC"] {
            let buffer = data("OK devinfo productname \"\(product)\"\n")
            XCTAssertNil(YamahaScanIdentity.identity(in: buffer), product)
            XCTAssertTrue(YamahaScanIdentity.hasProductNameAnswer(in: buffer), product)
        }
    }

    func testProductNameErrorCountsAsAnAnswer() {
        let buffer = data("ERROR devinfo productname InvalidArgument\n")
        XCTAssertNil(YamahaScanIdentity.identity(in: buffer))
        XCTAssertTrue(YamahaScanIdentity.hasProductNameAnswer(in: buffer))
    }

    func testOtherTrafficIsIgnored() {
        let buffer = data("NOTIFY set MIXER:Current/InCh/Fader/Level 0 0 -1000 \"-10.00\"\nOK devinfo productname \"RIVAGE PM10\"\n")
        XCTAssertEqual(YamahaScanIdentity.identity(in: buffer)?.family, .rivage)
    }

    // MARK: - Families

    func testFamilyFromProductName() {
        let expected: [String: YamahaScanIdentity.Family] = [
            "CL1": .clql, "CL3": .clql, "CL5": .clql, "QL1": .clql, "QL5": .clql,
            "DM7": .dm7, "DM7 Compact": .dm7, "DM5": .dm7,
            "RIVAGE PM10": .rivage, "PM7": .rivage, "CS-R10": .rivage, "CS-R5": .rivage,
            "DSP-R10": .rivage, "DSP-RX-EX": .rivage
        ]
        for (product, family) in expected {
            XCTAssertEqual(YamahaScanIdentity.family(forProductName: product), family, product)
        }
        XCTAssertNil(YamahaScanIdentity.family(forProductName: "CLP-785"))
        XCTAssertNil(YamahaScanIdentity.family(forProductName: ""))
    }

    @MainActor
    func testFamiliesMapToRelayConsoleModels() {
        XCTAssertEqual(ExternalDeviceDiscoveryService.consoleModel(for: .dm7), .yamahaDm7)
        XCTAssertEqual(ExternalDeviceDiscoveryService.consoleModel(for: .rivage), .yamahaRivage)
        XCTAssertEqual(ExternalDeviceDiscoveryService.consoleModel(for: .clql), .yamahaClQl)
    }

    // MARK: - Fields

    func testFieldsKeepQuotedSpacesAndEmptyValues() {
        XCTAssertEqual(YamahaScanIdentity.fields(in: "OK devinfo devicename \"Main  Hall\""),
                       ["OK", "devinfo", "devicename", "Main  Hall"])
        XCTAssertEqual(YamahaScanIdentity.fields(in: "OK devinfo devicename \"\""),
                       ["OK", "devinfo", "devicename", ""])
        XCTAssertNil(YamahaScanIdentity.devinfoReplies(in: data("OK devinfo devicename \"\"\n"))["devicename"])
    }
}
