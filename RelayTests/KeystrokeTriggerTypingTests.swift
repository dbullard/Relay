import XCTest
@testable import Relay

/// While a text field is being edited, keys that type text must not fire Keyboard Shortcut
/// triggers: typing a tile name with an "a" trigger would fire it on every "a".
final class KeystrokeTriggerTypingTests: XCTestCase {
    private func shortcut(command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false)
        -> DashboardGraph.KeystrokeTriggerConfig {
        .init(keyEquivalent: "a", requiresCommand: command, requiresShift: shift,
              requiresOption: option, requiresControl: control)
    }

    func testKeysThatTypeTextDontFireWhileTyping() {
        XCTAssertFalse(shortcut().firesWhileTyping, "plain key")
        XCTAssertFalse(shortcut(shift: true).firesWhileTyping, "Shift types a capital")
        XCTAssertFalse(shortcut(option: true).firesWhileTyping, "Option types a special character")
        XCTAssertFalse(shortcut(shift: true, option: true).firesWhileTyping)
    }

    func testCommandAndControlShortcutsStillFireWhileTyping() {
        XCTAssertTrue(shortcut(command: true).firesWhileTyping)
        XCTAssertTrue(shortcut(control: true).firesWhileTyping)
        XCTAssertTrue(shortcut(command: true, shift: true).firesWhileTyping)
    }
}
