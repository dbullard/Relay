//
//  IntegrationStubCleanupTests.swift
//  RelayTests
//
//  The wireless tiles' "Label" graph ports read the channel the module shows, and the KLANG
//  version-refused message gives the right advice for old and new processors.
//

import XCTest
@testable import Relay

@MainActor
final class WirelessLabelPortTests: XCTestCase {
    private let shure = ExternalDeviceConfig(name: "Rack A", kind: .shureWireless, host: "10.0.0.5", port: 2202)
    private let sennheiser = ExternalDeviceConfig(name: "EW-DX", kind: .sennheiserWireless, host: "10.0.0.6", port: 45)

    private func label(_ device: ExternalDeviceConfig, _ channel: Int) -> String {
        "\(device.name) CH \(channel)"
    }

    private func tile(_ module: DashboardModuleModel) -> DashboardTileModel {
        DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)
    }

    func testShureLabelReadsTheModulesChannel() {
        var config = ShureModuleConfig()
        config.selectedChannel = .init(deviceID: shure.id, channelIndex: 3)
        let tile = tile(DashboardModuleModel(kind: .shureWireless, order: 0, shureConfig: config))

        XCTAssertEqual(GraphRuntime.shureLabel(for: tile, devices: [shure], label: label), "Rack A CH 3")
    }

    func testShureLabelFallsBackToTheTileWideSelection() {
        var tile = tile(DashboardModuleModel(kind: .shureWireless, order: 0, shureConfig: ShureModuleConfig()))
        tile.shureChannelSelection = .init(deviceID: shure.id, channelIndex: 2)

        XCTAssertEqual(GraphRuntime.shureLabel(for: tile, devices: [shure], label: label), "Rack A CH 2")
    }

    func testShureLabelIsNilForAMissingDevice() {
        var config = ShureModuleConfig()
        config.selectedChannel = .init(deviceID: UUID(), channelIndex: 1)
        let tile = tile(DashboardModuleModel(kind: .shureWireless, order: 0, shureConfig: config))

        XCTAssertNil(GraphRuntime.shureLabel(for: tile, devices: [shure], label: label))
    }

    /// The port used to return nil for every tile.
    func testSennheiserLabelReadsTheModulesChannel() {
        let config = SennheiserWirelessModuleConfig(externalDeviceID: sennheiser.id, channelIndex: 2)
        let tile = tile(DashboardModuleModel(kind: .sennheiserWireless, order: 0, sennheiserConfig: config))

        XCTAssertEqual(GraphRuntime.sennheiserLabel(for: tile, devices: [sennheiser], label: label), "EW-DX CH 2")
    }

    func testSennheiserLabelIsNilWithNoDevicePicked() {
        let tile = tile(DashboardModuleModel(kind: .sennheiserWireless, order: 0, sennheiserConfig: SennheiserWirelessModuleConfig()))

        XCTAssertNil(GraphRuntime.sennheiserLabel(for: tile, devices: [sennheiser], label: label))
    }
}

final class KLANGVersionMismatchAdviceTests: XCTestCase {
    func testOldProcessorIsToldToUpdate() {
        let advice = KLANGProtocol.versionMismatchAdvice(kos: "5.8.2")
        XCTAssertTrue(advice.contains("Update the processor to KOS 6.1 or later"), advice)
    }

    func testNewerProcessorPointsAtARelayUpdate() {
        let advice = KLANGProtocol.versionMismatchAdvice(kos: "7.0.1")
        XCTAssertTrue(advice.contains("Check for a Relay update"), advice)
        XCTAssertFalse(advice.contains("Update the processor"), advice)
        XCTAssertTrue(advice.contains("7.0.1"), advice)
    }

    func testUnknownVersionCoversBothCases() {
        for kos in [nil, "", "unknown"] {
            let advice = KLANGProtocol.versionMismatchAdvice(kos: kos)
            XCTAssertTrue(advice.contains("older than 6.1"), advice)
            XCTAssertTrue(advice.contains("Relay update"), advice)
        }
    }

    func testAdviceNamesTheVersionRelaySends() {
        XCTAssertTrue(KLANGProtocol.versionMismatchAdvice(kos: nil).contains("(6.1.3)"))
    }
}
