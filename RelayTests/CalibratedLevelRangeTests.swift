import XCTest
@testable import Relay

/// On the dB SPL scale the range moves with the input's calibration, so the picture stays
/// framed. It used to stay behind, which left every RTA bar pinned at the top.
@MainActor
final class CalibratedLevelRangeTests: XCTestCase {

    private func levels(_ model: RTAModuleModel) -> [Double] {
        [model.dBRangeLow, model.dBRangeHigh, model.limitWarningDb, model.limitAlertDb]
    }

    func testCalibratingAfterChoosingSPLMovesTheRangeAndLimits() {
        let uncalibrated = RTAModuleModel().switching(to: .calibrated, calibration: 0)
        XCTAssertEqual(levels(uncalibrated), [-90, 0, -12, -6])
        let calibrated = uncalibrated.following(calibration: 110)
        XCTAssertEqual(levels(calibrated), [20, 110, 98, 104])
        // Applying it again changes nothing.
        XCTAssertEqual(calibrated.following(calibration: 110), calibrated)
        XCTAssertEqual(levels(calibrated.following(calibration: 105)), [15, 105, 93, 99])
    }

    func testTheSpectrographFollowsToo() {
        let model = SpectrogramModuleModel().switching(to: .calibrated, calibration: 100).following(calibration: 110)
        XCTAssertEqual([model.dBRangeLow, model.dBRangeHigh], [20, 110])
    }

    func testDBFSIgnoresTheCalibration() {
        let model = RTAModuleModel()
        XCTAssertEqual(model.following(calibration: 110), model)
    }

    func testAnInputThisComputerDoesNotHaveLeavesTheRangeAsSaved() {
        let model = RTAModuleModel().switching(to: .calibrated, calibration: 110)
        XCTAssertEqual(model.following(calibration: nil), model)
    }

    func testSwitchingThereAndBackKeepsTheRange() {
        let model = RTAModuleModel()
        let back = model.switching(to: .calibrated, calibration: 100)
            .following(calibration: 110)
            .switching(to: .dbfs, calibration: 110)
        XCTAssertEqual(back, model)
    }

    func testOlderTilesKeepTheirRangeUnlessCalibrationLeftItBehind() throws {
        func saved(low: Double, high: Double) throws -> RTAModuleModel {
            let json = #"{"levelScale":"calibrated","dBRangeLow":\#(low),"dBRangeHigh":\#(high)}"#
            return try JSONDecoder().decode(RTAModuleModel.self, from: Data(json.utf8))
        }
        let fine = try saved(low: 30, high: 115).following(calibration: 110)
        XCTAssertEqual([fine.dBRangeLow, fine.dBRangeHigh], [30, 115])
        let leftBehind = try saved(low: -90, high: 0).following(calibration: 110)
        XCTAssertEqual([leftBehind.dBRangeLow, leftBehind.dBRangeHigh], [20, 110])
    }

    func testTheOffsetIsSaved() throws {
        let rta = RTAModuleModel().switching(to: .calibrated, calibration: 94)
        XCTAssertEqual(try JSONDecoder().decode(RTAModuleModel.self, from: JSONEncoder().encode(rta)), rta)
        let spectrograph = SpectrogramModuleModel().switching(to: .calibrated, calibration: 94)
        XCTAssertEqual(try JSONDecoder().decode(SpectrogramModuleModel.self, from: JSONEncoder().encode(spectrograph)), spectrograph)
    }

    func testTheScaleNoteSaysWhenCalibrationIsIgnored() {
        XCTAssertTrue(AudioLevelScale.note(for: .dbfs, calibration: 110)?.contains("ignores") == true)
        XCTAssertTrue(AudioLevelScale.note(for: .calibrated, calibration: 0)?.contains("isn't calibrated") == true)
        XCTAssertNil(AudioLevelScale.note(for: .calibrated, calibration: 110))
    }
}
