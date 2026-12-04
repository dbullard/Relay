import XCTest
@testable import Relay

/// Inserting a variable from the command palette. None of these copy: a copy would
/// overwrite the clipboard of whoever runs the tests.
@MainActor
final class CommandPaletteVariableTests: XCTestCase {
    private final class FakeEditor: SharedValueInsertionTarget {
        var isFocused: Bool
        var inserted: [String] = []
        var focusRestored = false

        init(isFocused: Bool) { self.isFocused = isFocused }

        func insertSharedValueToken(_ token: String) -> Bool {
            inserted.append(token)
            return true
        }

        var hasInsertionFocus: Bool { isFocused }

        func restoreInsertionFocus() { focusRestored = true }
    }

    private let picker = SharedValuePickerCoordinator.shared

    override func tearDown() {
        picker.target = nil
        picker.capturePaletteTarget()
        super.tearDown()
    }

    func testFocusedEditorGetsTheVariableAndItsFocusBack() {
        let editor = FakeEditor(isFocused: true)
        picker.target = editor
        picker.capturePaletteTarget()
        // The palette's search field takes focus as it appears.
        editor.isFocused = false

        XCTAssertEqual(picker.insertFromPalette(name: "Clock Local Time"), .inserted)
        XCTAssertEqual(editor.inserted, ["#{clock_local_time}"])
        XCTAssertTrue(editor.focusRestored)
    }

    func testEditorWithoutFocusIsNotCaptured() {
        // An editor the user typed in earlier, but isn't typing in now.
        picker.target = FakeEditor(isFocused: false)
        picker.capturePaletteTarget()
        XCTAssertNil(picker.paletteTarget)
    }

    func testCapturedEditorIsUsedOnce() {
        let editor = FakeEditor(isFocused: true)
        picker.target = editor
        picker.capturePaletteTarget()
        _ = picker.insertFromPalette(name: "clock_weekday")
        XCTAssertNil(picker.paletteTarget)
    }

    func testTokenKeepsSourcePrefixes() {
        XCTAssertEqual(SharedValuePickerCoordinator.token(for: "person:Pastor Name"), "#{person:pastor_name}")
        XCTAssertEqual(SharedValuePickerCoordinator.token(for: "clock_local_date"), "#{clock_local_date}")
    }

    func testVariablesAreFoundByNameWords() {
        let items = ["clock_local_time", "clock_timezone", "pco_service_title"].map { name in
            CommandPaletteItem(id: "variable:\(name)", title: name, section: .variables, systemImage: "number.square") {}
        }
        XCTAssertEqual(CommandPaletteSearch.ranked(items, query: "local time").map(\.title), ["clock_local_time"])
    }
}
