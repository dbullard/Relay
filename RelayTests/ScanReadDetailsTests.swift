import XCTest
@testable import Relay

/// Which consoles get their channel names read after they're added from a scan.
final class ScanReadDetailsTests: XCTestCase {
    private func console(_ model: AudioConsoleModel) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: model.displayName, kind: .audioConsole, host: "10.0.0.10", port: 51325)
        device.consoleModelIdentifier = model.rawValue
        return device
    }

    func testX32AndM32ReadThirtyTwoChannelNames() {
        XCTAssertEqual(ExternalDeviceScanAdding.channelNameSyncCount(for: console(.behringerX32)), 32)
        XCTAssertEqual(ExternalDeviceScanAdding.channelNameSyncCount(for: console(.midasM32)), 32)
    }

    func testDLiveAndAvantisReadTheirChannelNames() {
        XCTAssertEqual(ExternalDeviceScanAdding.channelNameSyncCount(for: console(.allenHeathDlive)), 128)
        XCTAssertEqual(ExternalDeviceScanAdding.channelNameSyncCount(for: console(.allenHeathAvantis)), 96)
    }

    func testConsolesWithoutANameReadAreSkipped() {
        for model: AudioConsoleModel in [.allenHeathSq, .allenHeathQu, .behringerWing] {
            XCTAssertNil(ExternalDeviceScanAdding.channelNameSyncCount(for: console(model)), model.rawValue)
        }
    }

    func testOnlyConsolesGetAChannelNameRead() {
        let shure = ExternalDeviceConfig(name: "MIC3.101", kind: .shureWireless, host: "10.0.0.11", port: 2202)
        XCTAssertNil(ExternalDeviceScanAdding.channelNameSyncCount(for: shure))
    }
}
