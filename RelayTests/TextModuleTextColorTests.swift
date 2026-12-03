import XCTest
import SwiftUI
import AppKit
@testable import Relay

/// Text module content drawn with SwiftUI `Text` (iPad tiles, Mac browser-view renders)
/// always gets a colour, so text saved without one never turns black on a dark tile.
final class TextModuleTextColorTests: XCTestCase {

    func testTextSavedWithoutAColourIsDrawnWhite() {
        let filled = TextModuleTextColor.fillingMissingColors(in: AttributedString("Edited on iPad"))
        XCTAssertEqual(filled.runs.map(\.swiftUI.foregroundColor), [TextModuleTextColor.defaultColor])
    }

    func testAChosenSwiftUIColourIsKept() {
        var text = AttributedString("Red")
        text.swiftUI.foregroundColor = .red
        let filled = TextModuleTextColor.fillingMissingColors(in: text)
        XCTAssertEqual(filled.runs.map(\.swiftUI.foregroundColor), [.red])
    }

    func testAPlatformColourIsLeftForTextToDraw() {
        var text = AttributedString("Picked in the editor")
        text.appKit.foregroundColor = .systemBlue
        let filled = TextModuleTextColor.fillingMissingColors(in: text)
        XCTAssertNil(filled.runs.first?.swiftUI.foregroundColor, "Text draws the editor's colour itself")
        XCTAssertEqual(filled.runs.first?.appKit.foregroundColor, .systemBlue)
    }

    func testOnlyRunsWithoutAColourAreFilled() {
        var coloured = AttributedString("Blue ")
        coloured.appKit.foregroundColor = .systemBlue
        let text = coloured + AttributedString("plain")
        let filled = TextModuleTextColor.fillingMissingColors(in: text)

        let runs = Array(filled.runs)
        XCTAssertEqual(runs.count, 2)
        XCTAssertNil(runs[0].swiftUI.foregroundColor)
        XCTAssertEqual(runs[1].swiftUI.foregroundColor, TextModuleTextColor.defaultColor)
        XCTAssertEqual(String(filled.characters), "Blue plain")
    }
}
