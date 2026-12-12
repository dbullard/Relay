import XCTest
@testable import Relay

/// Durations typed into module settings (countdown start, timer alert, history buffer,
/// webpage refresh): "m:ss", "h:mm:ss" or plain minutes.
final class ModuleSettingsDurationTests: XCTestCase {

    func testFormatsMinutesAndSecondsBelowAnHour() {
        XCTAssertEqual(ModuleSettingsDuration.format(0), "0:00")
        XCTAssertEqual(ModuleSettingsDuration.format(15), "0:15")
        XCTAssertEqual(ModuleSettingsDuration.format(330), "5:30")
        XCTAssertEqual(ModuleSettingsDuration.format(3599), "59:59")
    }

    func testFormatsHoursFromAnHourUp() {
        XCTAssertEqual(ModuleSettingsDuration.format(3600), "1:00:00")
        XCTAssertEqual(ModuleSettingsDuration.format(14400), "4:00:00")
    }

    func testPlainNumberIsMinutes() {
        XCTAssertEqual(ModuleSettingsDuration.parse("5"), 300)
        XCTAssertEqual(ModuleSettingsDuration.parse(" 10 "), 600)
        XCTAssertEqual(ModuleSettingsDuration.parse("1.5"), 90)
        XCTAssertEqual(ModuleSettingsDuration.parse("0"), 0)
    }

    func testColonFormsAreMinutesSecondsAndHoursMinutesSeconds() {
        XCTAssertEqual(ModuleSettingsDuration.parse("5:30"), 330)
        XCTAssertEqual(ModuleSettingsDuration.parse("0:15"), 15)
        XCTAssertEqual(ModuleSettingsDuration.parse("90:00"), 5400)
        XCTAssertEqual(ModuleSettingsDuration.parse("1:05:00"), 3900)
    }

    func testRejectsTextItCannotRead() {
        XCTAssertNil(ModuleSettingsDuration.parse(""))
        XCTAssertNil(ModuleSettingsDuration.parse("abc"))
        XCTAssertNil(ModuleSettingsDuration.parse("5:60"))
        XCTAssertNil(ModuleSettingsDuration.parse("5:"))
        XCTAssertNil(ModuleSettingsDuration.parse("-5"))
        XCTAssertNil(ModuleSettingsDuration.parse("1:2:3:4"))
        XCTAssertNil(ModuleSettingsDuration.parse("1:60:00"))
    }

    func testFormatThenParseRoundTrips() {
        for seconds in [0, 1, 59, 60, 330, 3599, 3600, 3661, 14400] {
            XCTAssertEqual(ModuleSettingsDuration.parse(ModuleSettingsDuration.format(seconds)), seconds)
        }
    }
}
