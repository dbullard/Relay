import XCTest
@testable import Relay

/// Opening a .relay file must not overwrite this Mac's External Devices or its
/// connection settings (ProPresenter, OSC, MIDI, Resolume, NDI, X32) by itself.
/// When the file's config differs, it is held so the person can choose Replace,
/// Merge or Skip.
final class DocumentImportedConfigurationTests: XCTestCase {

    // What this Mac has: OSC on, ProPresenter at 10.0.0.20:50001.
    private let local = DocumentImportedConfigurationTests.settings(oscEnabled: true, host: "10.0.0.20", port: 50001)
    // What an older or another machine's file carries: OSC off, no host, default port.
    private let fromFile = DocumentImportedConfigurationTests.settings(oscEnabled: false, host: "", port: 1025)

    func test_fileWithDifferentConnectionSettings_isHeldForTheUser() {
        let pending = PendingImportedConfiguration.forOpenedDocument(
            externalDevices: nil,
            settings: fromFile,
            devicesDiffer: { _ in false },
            settingsDiffer: { $0 != self.local }
        )

        XCTAssertEqual(pending?.settings, fromFile, "Differing settings must wait for Replace/Merge/Skip, not apply on open")
        XCTAssertNil(pending?.externalDevices)
    }

    func test_fileWithDifferentDevices_holdsDevicesAndSettingsTogether() {
        let devices = ExternalDevicesStore.Snapshot(
            devices: [ExternalDeviceConfig(name: "Shure Rack", kind: .shureWireless, host: "192.168.1.50", port: 2202)],
            shureSelectedChannel: nil
        )

        let pending = PendingImportedConfiguration.forOpenedDocument(
            externalDevices: devices,
            settings: local,
            devicesDiffer: { _ in true },
            settingsDiffer: { $0 != self.local }
        )

        XCTAssertEqual(pending?.externalDevices?.devices.map(\.host), ["192.168.1.50"])
        XCTAssertEqual(pending?.settings, local, "Replace applies the file's settings with its devices")
    }

    func test_fileMatchingThisMac_asksNothing() {
        let devices = ExternalDevicesStore.Snapshot(
            devices: [ExternalDeviceConfig(name: "Shure Rack", kind: .shureWireless, host: "192.168.1.50", port: 2202)],
            shureSelectedChannel: nil
        )

        let pending = PendingImportedConfiguration.forOpenedDocument(
            externalDevices: devices,
            settings: local,
            devicesDiffer: { _ in false },
            settingsDiffer: { $0 != self.local }
        )

        XCTAssertNil(pending, "Reopening your own unchanged file must not prompt")
    }

    func test_fileWithNoDevices_neverOffersToReplaceThisMacsDevices() {
        let empty = ExternalDevicesStore.Snapshot(devices: [], shureSelectedChannel: nil)

        let sameSettings = PendingImportedConfiguration.forOpenedDocument(
            externalDevices: empty,
            settings: local,
            devicesDiffer: { _ in true },
            settingsDiffer: { $0 != self.local }
        )
        XCTAssertNil(sameSettings, "An empty device list carries no device config to ask about")

        let differentSettings = PendingImportedConfiguration.forOpenedDocument(
            externalDevices: empty,
            settings: fromFile,
            devicesDiffer: { _ in true },
            settingsDiffer: { $0 != self.local }
        )
        XCTAssertNil(differentSettings?.externalDevices, "Replace must not wipe this Mac's devices with an empty list")
        XCTAssertEqual(differentSettings?.settings, fromFile)
    }

    func test_anOlderFileWithoutCompanion_isNotAChange() {
        var mine = local
        mine.companionProfilesData = Data("booth".utf8)
        XCTAssertFalse(local.differs(from: mine), "A file saved before Companion must not prompt")
    }

    func test_aFileWithADifferentCompanion_isAChange() {
        var mine = local
        mine.companionProfilesData = Data("booth".utf8)
        var file = local
        file.companionProfilesData = Data("stage".utf8)
        XCTAssertTrue(file.differs(from: mine))
        XCTAssertFalse(mine.differs(from: mine))
        XCTAssertTrue(fromFile.differs(from: local), "Other settings still count")
    }

    private static func settings(oscEnabled: Bool, host: String, port: Int) -> DashboardSettingsSnapshot {
        DashboardSettingsSnapshot(
            oscEnabled: oscEnabled,
            oscPort: 8000,
            midiEnabled: false,
            midiSourceId: -1,
            proPresenterHost: host,
            proPresenterPort: port,
            proPresenterPassword: "",
            proPresenterTransport: "auto",
            proPresenterPollInterval: 0.5,
            proPresenterProfilesData: nil,
            proPresenterActiveProfileID: nil,
            resolumeProfilesData: nil,
            ndiPreferredInterfaceID: nil,
            ndiAllowAutoFallback: nil,
            x32DeviceSettingsByKey: nil
        )
    }
}
