import SwiftUI
import XCTest
@testable import Relay

@MainActor
final class SharedValueGroupsTests: XCTestCase {
    // MARK: Search terms

    func testSourceWordsFindVariablesWhoseNamesDontSayTheSource() {
        let receiver = SharedValueSearchTerms.keywords(for: .shure(deviceID: UUID(), channel: 1, field: .batteryPercent))
        XCTAssertTrue(SharedValueSearchTerms.matches("shure", keywords: receiver))
        XCTAssertTrue(SharedValueSearchTerms.matches("wire", keywords: receiver))
        XCTAssertTrue(SharedValueSearchTerms.matches("shure batt", keywords: receiver))
        XCTAssertFalse(SharedValueSearchTerms.matches("sennheiser", keywords: receiver))

        let plan = SharedValueSearchTerms.keywords(for: .system(key: "planningcenter:\(UUID()):plan_title"))
        XCTAssertTrue(SharedValueSearchTerms.matches("pco", keywords: plan))
        XCTAssertTrue(SharedValueSearchTerms.matches("planning cen", keywords: plan))
        XCTAssertFalse(SharedValueSearchTerms.matches("roster", keywords: plan))
    }

    func testSearchTermsNeedEveryWordAndIgnoreEmptyQueries() {
        let keywords = SharedValueSearchTerms.keywords(for: .system(key: "propresenter:\(UUID()):slide_text"))
        XCTAssertFalse(SharedValueSearchTerms.matches("", keywords: keywords))
        XCTAssertFalse(SharedValueSearchTerms.matches("   ", keywords: keywords))
        XCTAssertFalse(SharedValueSearchTerms.matches("slide clock", keywords: keywords))
        XCTAssertTrue(SharedValueSearchTerms.matches("PRO7", keywords: keywords))
        XCTAssertEqual(SharedValueSearchTerms.keywords(for: .system(key: "unknownsource:x")), [])
    }

    // MARK: Groups

    func testWirelessGroupsByReceiverThenChannelWithFieldsInOrder() {
        let axient = UUID()
        let values = [
            SharedValue(name: "axient_ch_2_rf", binding: .shure(deviceID: axient, channel: 2, field: .rf)),
            SharedValue(name: "axient_ch_1_audio", binding: .shure(deviceID: axient, channel: 1, field: .audio)),
            SharedValue(name: "axient_ch_1_battery", binding: .shure(deviceID: axient, channel: 1, field: .batteryPercent)),
            SharedValue(name: "note", binding: .manual),
        ]
        let organizer = SharedValueGroupOrganizer(
            deviceName: { $0 == axient ? "Axient" : nil },
            channelName: { id, channel in id == axient && channel == 1 ? "Pastor" : nil }
        )

        let groups = organizer.wireless(values)

        XCTAssertEqual(groups.map(\.title), ["Axient"])
        XCTAssertEqual(groups[0].count, 3)
        XCTAssertEqual(groups[0].subgroups.map(\.title), ["CH 1 · Pastor", "CH 2"])
        XCTAssertEqual(groups[0].subgroups[0].rows.map(\.label), ["Battery %", "Audio"])
    }

    func testWirelessFallsBackToTheMakerWhenTheReceiverIsUnknown() {
        let values = [SharedValue(name: "ew_ch_1_rf", binding: .sennheiser(deviceID: UUID(), channel: 1, field: .rf))]
        XCTAssertEqual(SharedValueGroupOrganizer().wireless(values).map(\.title), ["Sennheiser receiver"])
    }

    func testRostersGroupByTabThenRowWithWholeRowLast() {
        let tab = UUID(), row1 = UUID(), row2 = UUID(), column = UUID()
        let values = [
            SharedValue(name: "roster_weekend_row_2_name", binding: .system(key: "roster:\(tab):\(row2):\(column)")),
            SharedValue(name: "roster_weekend_row_1_data", binding: .system(key: "roster:\(tab):\(row1):json")),
            SharedValue(name: "roster_weekend_row_1_worship_leader", binding: .system(key: "roster:\(tab):\(row1):\(column)")),
        ]
        let organizer = SharedValueGroupOrganizer(tabName: { $0 == tab ? "Weekend" : nil })

        let groups = organizer.rosters(values)

        XCTAssertEqual(groups.map(\.title), ["Weekend"])
        XCTAssertEqual(groups[0].subgroups.map(\.title), ["Row 1", "Row 2"])
        XCTAssertEqual(groups[0].subgroups[0].rows.map(\.label), ["Worship leader", "Whole row (JSON)"])
    }

    func testRosterNameParsing() {
        XCTAssertEqual(SharedValueGroupOrganizer.rosterRowNumber(in: "roster_weekend_row_12_name"), 12)
        XCTAssertNil(SharedValueGroupOrganizer.rosterRowNumber(in: "manual_note"))
        XCTAssertEqual(SharedValueGroupOrganizer.rosterColumnLabel(in: "roster_weekend_row_3_band_leader"), "Band leader")
        XCTAssertEqual(SharedValueGroupOrganizer.rosterColumnLabel(in: "roster_weekend_row_3"), "roster_weekend_row_3")
    }

    func testProPresenterGroupsTakeTheTileNameOrTabAndKeepFieldOrder() {
        let named = UUID(), unnamed = UUID(), deleted = UUID()
        let values = [
            SharedValue(name: "a_slide_text", binding: .system(key: "propresenter:\(named):slide_text")),
            SharedValue(name: "a_connected", binding: .system(key: "propresenter:\(named):connected")),
            SharedValue(name: "b_connected", binding: .system(key: "propresenter:\(unnamed):connected")),
            SharedValue(name: "c_connected", binding: .system(key: "propresenter:\(deleted):connected")),
        ]
        let organizer = SharedValueGroupOrganizer(tileLocation: { id in
            switch id {
            case named: (tileName: "Lyrics", tabName: "Sunday")
            case unnamed: (tileName: nil, tabName: "Sunday")
            default: nil
            }
        })

        let groups = organizer.proPresenter(values)
        let byTitle = Dictionary(uniqueKeysWithValues: groups.map { ($0.title, $0) })

        XCTAssertEqual(byTitle["Lyrics"]?.rows.map(\.label), ["Connected", "Slide text"])
        XCTAssertNotNil(byTitle["ProPresenter · Sunday"])
        XCTAssertNotNil(byTitle["ProPresenter \(deleted.uuidString.prefix(8))"])
    }

    func testTranscriptionGroupsLabelTheirFields() {
        let tile = UUID()
        let values = [
            SharedValue(name: "t_input_level", binding: .system(key: "transcription:\(tile):input_level")),
            SharedValue(name: "t_latest_text", binding: .system(key: "transcription:\(tile):text")),
        ]
        let groups = SharedValueGroupOrganizer(tileLocation: { _ in (tileName: "Captions", tabName: "Sunday") })
            .transcription(values)
        XCTAssertEqual(groups.map(\.title), ["Captions"])
        XCTAssertEqual(groups[0].rows.map(\.label), ["Latest text", "Input level"])
    }

    // MARK: Inserting into a text field

    func testTokenReplacesTheSelectionAndPutsTheCaretAfterIt() {
        var text = "Hello NAME!"
        let start = text.index(text.startIndex, offsetBy: 6)
        let end = text.index(start, offsetBy: 4)
        let caret = SharedValueTokenInsertion.insert("#{shared:who}", into: &text, selection: TextSelection(range: start..<end))
        XCTAssertEqual(text, "Hello #{shared:who}!")
        XCTAssertEqual(caret.indices, .selection(text.index(text.startIndex, offsetBy: 19)..<text.index(text.startIndex, offsetBy: 19)))
    }

    func testTokenGoesAtTheCaretOrAtTheEndWithoutASelection() {
        var text = "ab"
        let caret = SharedValueTokenInsertion.insert("#{x}", into: &text, selection: TextSelection(insertionPoint: text.index(after: text.startIndex)))
        XCTAssertEqual(text, "a#{x}b")
        XCTAssertEqual(caret.indices, .selection(text.index(text.startIndex, offsetBy: 5)..<text.index(text.startIndex, offsetBy: 5)))

        var untouched = "ab"
        _ = SharedValueTokenInsertion.insert("#{x}", into: &untouched, selection: nil)
        XCTAssertEqual(untouched, "ab#{x}")
    }

    // MARK: Arming a field for the Variables window

    func testArmedTargetTakesPicksUntilDisarmed() {
        let coordinator = SharedValuePickerCoordinator()
        let field = SharedValueTextFieldInsertionTarget()
        var received: [String] = []
        field.insert = { received.append($0) }

        coordinator.arm(field)
        XCTAssertTrue(coordinator.armedTarget === field)
        XCTAssertEqual(coordinator.insertOrCopy(name: "shared:alpha"), .inserted)
        XCTAssertEqual(received, ["#{shared:alpha}"])

        coordinator.disarm()
        XCTAssertNil(coordinator.armedTarget)
    }

    func testFocusedFieldIsCapturedForThePalette() {
        let coordinator = SharedValuePickerCoordinator()
        let field = SharedValueTextFieldInsertionTarget()
        var received: [String] = []
        var focusRestored = false
        field.insert = { received.append($0) }
        field.focus = { focusRestored = true }
        coordinator.target = field

        field.isFocused = true
        coordinator.capturePaletteTarget()
        XCTAssertEqual(coordinator.insertFromPalette(name: "shared:beta"), .inserted)
        XCTAssertEqual(received, ["#{shared:beta}"])
        XCTAssertTrue(focusRestored)
    }
}
