#if os(macOS)
import AppKit
import XCTest
@testable import Relay

/// On one Mac, ⌘Z after moving a tile beeped even though Edit ▸ Undo was enabled: the key
/// never reached the menu item and fell through to the canvas's keyDown. The canvas now
/// treats ⌘Z / ⇧⌘Z itself in that case. This pins down which key presses count.
final class CanvasUndoShortcutTests: XCTestCase {

    func testCommandZIsUndo() {
        XCTAssertEqual(CanvasUndoShortcut.action(modifiers: [.command], charactersIgnoringModifiers: "z"), .undo)
    }

    func testShiftCommandZIsRedo() {
        XCTAssertEqual(CanvasUndoShortcut.action(modifiers: [.command, .shift], charactersIgnoringModifiers: "Z"), .redo)
        XCTAssertEqual(CanvasUndoShortcut.action(modifiers: [.command, .shift], charactersIgnoringModifiers: "z"), .redo)
    }

    func testCapsLockAndDeviceBitsDoNotMatter() {
        let flags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue
            | NSEvent.ModifierFlags.capsLock.rawValue
            | 0x8) // device-dependent left-⌘ bit
        XCTAssertEqual(CanvasUndoShortcut.action(modifiers: flags, charactersIgnoringModifiers: "Z"), .undo)
    }

    func testOtherKeysAndChordsAreIgnored() {
        XCTAssertNil(CanvasUndoShortcut.action(modifiers: [], charactersIgnoringModifiers: "z"))
        XCTAssertNil(CanvasUndoShortcut.action(modifiers: [.command], charactersIgnoringModifiers: "a"))
        XCTAssertNil(CanvasUndoShortcut.action(modifiers: [.command, .option], charactersIgnoringModifiers: "z"))
        XCTAssertNil(CanvasUndoShortcut.action(modifiers: [.command, .control], charactersIgnoringModifiers: "z"))
        XCTAssertNil(CanvasUndoShortcut.action(modifiers: [.command], charactersIgnoringModifiers: nil))
    }
}
#endif
