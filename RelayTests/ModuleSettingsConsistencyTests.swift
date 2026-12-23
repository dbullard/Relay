import XCTest
@testable import Relay

/// Module settings agree with each other: defaults, dead fields and wording
/// (module settings audit, 2026-12-11, group A).
@MainActor
final class ModuleSettingsConsistencyTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func keys<T: Encodable>(_ value: T) throws -> Set<String> {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
        return Set(try XCTUnwrap(object as? [String: Any]).keys)
    }

    // MARK: - Audio defaults

    func testANewRTAStartsAtTheSpectrographsNoiseFloor() {
        XCTAssertEqual(RTAModuleModel().dBRangeLow, SpectrogramModuleModel().dBRangeLow)
    }

    func testAnRTASavedWithoutANoiseFloorKeepsTheOldOne() throws {
        XCTAssertEqual(try decode(RTAModuleModel.self, "{}").dBRangeLow, -60)
    }

    func testANewSPLMeterShowsItsTitle() {
        XCTAssertTrue(DbReaderModuleModel().showsTitle)
    }

    func testAnSPLMeterSavedWithoutTheTitleSettingStaysWithoutIt() throws {
        XCTAssertFalse(try decode(DbReaderModuleModel.self, "{}").showsTitle)
    }

    // MARK: - Dead fields

    func testRTAAndSpectrographNoLongerSaveATitleFlagNothingReads() throws {
        XCTAssertFalse(try keys(RTAModuleModel()).contains("showsTitle"))
        XCTAssertFalse(try keys(SpectrogramModuleModel()).contains("showsTitle"))
    }

    func testRTAAndSpectrographSavedWithTheOldTitleFlagStillLoad() throws {
        let rta = try decode(RTAModuleModel.self, #"{"showsTitle": true, "dBRangeLow": -72}"#)
        XCTAssertEqual(rta.dBRangeLow, -72)
        let spectrograph = try decode(SpectrogramModuleModel.self, #"{"showsTitle": true, "scrollRate": 12}"#)
        XCTAssertEqual(spectrograph.scrollRate, 12)
    }

    // MARK: - Wording

    func testKLANGRefusalsNameTheExternalDevicesPage() {
        let refusals: [KLANGControlRefusal] = [
            .turnedOff("Fabrik"), .controlOff("Fabrik"), .mixNotAllowed(device: "Fabrik", mix: 3),
        ]
        for refusal in refusals {
            let message = refusal.errorDescription ?? ""
            XCTAssertTrue(message.contains("Settings › External Devices"), message)
        }
    }

    func testThePickerDescribesWhatItDoes() {
        let items = DashboardModuleCatalog.all(initialPerson: nil, tileID: UUID())
        XCTAssertEqual(items.first { $0.id == "rosterPicker" }?.subtitle, "Pick one value from a roster column")
    }

    func testTheRostersLinkAsksForTheRostersWindow() {
        XCTAssertEqual(ModuleSourceSettingsPage.rosters.linkTitle, "Open Rosters…")
        let asked = expectation(forNotification: .dashboardShowRostersRequested, object: nil)
        ModuleSourceSettingsPage.rosters.open()
        wait(for: [asked], timeout: 1)
    }
}
