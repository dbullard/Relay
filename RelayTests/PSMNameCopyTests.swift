import XCTest
@testable import Relay

/// Older builds copied a P10T's read names into its overrides whenever the page opened,
/// which froze them: renaming on the transmitter no longer changed anything in Relay.
/// Loading the device list drops overrides that are only such a copy.
@MainActor
final class PSMNameCopyTests: XCTestCase {
    private func p10t(read: [Int: String], override1: String?, override2: String?) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: "IEM Rack", kind: .shureWireless, host: "192.0.2.10", port: 2202)
        device.shureModelIdentifier = ShureNetworkModel.p10t.rawValue
        device.shureChannelNames = read
        device.psmChannel1Name = override1
        device.psmChannel2Name = override2
        return device
    }

    func testCopiedNamesAreDropped() {
        var device = p10t(read: [1: "Drums", 2: "Keys"], override1: "Drums", override2: " Keys ")
        device.dropPSMNamesCopiedFromReceiver()
        XCTAssertNil(device.psmChannel1Name)
        XCTAssertNil(device.psmChannel2Name)
    }

    func testTypedNamesAreKept() {
        var device = p10t(read: [1: "Drums", 2: "Keys"], override1: "Pastor", override2: "Keys")
        device.dropPSMNamesCopiedFromReceiver()
        XCTAssertEqual(device.psmChannel1Name, "Pastor")
        XCTAssertNil(device.psmChannel2Name)
    }

    func testOverrideWithoutReadNameIsKept() {
        var device = p10t(read: [:], override1: "Drums", override2: nil)
        device.dropPSMNamesCopiedFromReceiver()
        XCTAssertEqual(device.psmChannel1Name, "Drums")
    }

    func testOtherModelsAreUntouched() {
        var device = p10t(read: [1: "Drums"], override1: "Drums", override2: nil)
        device.shureModelIdentifier = ShureNetworkModel.allCases.first { $0 != .p10t && $0 != .psm900 }?.rawValue
        device.name = "Receiver"
        device.dropPSMNamesCopiedFromReceiver()
        XCTAssertEqual(device.psmChannel1Name, "Drums")
    }
}
