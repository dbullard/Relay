import XCTest
@testable import Relay

/// Which devices carry the PREVIEW badge: everything not yet confirmed on real hardware.
@MainActor
final class PreviewIntegrationBadgeTests: XCTestCase {
    private func isPreview(_ kind: ExternalDeviceKind,
                           console: AudioConsoleModel? = nil,
                           shure: ShureNetworkModel? = nil) -> Bool {
        ExternalDeviceConfig.isPreviewIntegration(kind: kind, consoleModel: console, shureModel: shure)
    }

    func testConfirmedConsolesHaveNoBadge() {
        for model in [AudioConsoleModel.digico, .behringerX32, .midasM32] {
            XCTAssertFalse(isPreview(.audioConsole, console: model), model.rawValue)
        }
    }

    func testEveryOtherConsoleIsPreview() {
        let confirmed: Set<AudioConsoleModel> = [.digico, .behringerX32, .midasM32]
        for model in AudioConsoleModel.allCases where !confirmed.contains(model) {
            XCTAssertTrue(isPreview(.audioConsole, console: model), model.rawValue)
        }
    }

    func testUnknownConsoleModelHasNoBadge() {
        XCTAssertFalse(isPreview(.audioConsole))
    }

    func testShureOnlyBadgesPreviewOnlyModels() {
        for model in [ShureNetworkModel.anx4, .adtd, .adtq] {
            XCTAssertTrue(isPreview(.shureWireless, shure: model), model.rawValue)
        }
        for model in [ShureNetworkModel.ad4q, .ulxd4q, .slxd4, .p10t] {
            XCTAssertFalse(isPreview(.shureWireless, shure: model), model.rawValue)
        }
        XCTAssertFalse(isPreview(.shureWireless))
    }

    func testSennheiserAndVistaArePreview() {
        XCTAssertTrue(isPreview(.sennheiserWireless))
        XCTAssertTrue(isPreview(.vistaConsole))
    }

    func testConfigUsesItsOwnModels() {
        var device = ExternalDeviceConfig(name: "Rack", kind: .audioConsole, host: "10.0.0.5", port: 51325)
        device.consoleModelIdentifier = AudioConsoleModel.allenHeathSq.rawValue
        XCTAssertTrue(device.isPreviewIntegration)
        device.consoleModelIdentifier = AudioConsoleModel.behringerX32.rawValue
        XCTAssertFalse(device.isPreviewIntegration)
    }
}
