#if os(macOS)
import XCTest
import AppKit
@testable import Relay

/// Closing a tile's settings takes its text box away with the cursor still in it. AppKit
/// then hands the keyboard to the window without saying editing ended, so Relay kept
/// counting it as typing and held back every change to shared tabs. Relay asks the
/// window instead.
@MainActor
final class TypingFocusTests: XCTestCase {
    private var window: NSWindow!
    private var textView: NSTextView!

    override func setUp() {
        super.setUp()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(textView)
        XCTAssertTrue(window.makeFirstResponder(textView))
        textView.insertText("Hi", replacementRange: textView.selectedRange())
    }

    override func tearDown() {
        window = nil
        textView = nil
        super.tearDown()
    }

    func testTheCursorInATextBoxIsTyping() {
        XCTAssertTrue(TypingFocus.isTyping(in: [window]))
    }

    func testATextBoxTakenAwayWithTheCursorInItIsNotTyping() {
        var ended = false
        let observer = NotificationCenter.default.addObserver(
            forName: NSText.didEndEditingNotification, object: nil, queue: nil
        ) { _ in ended = true }
        defer { NotificationCenter.default.removeObserver(observer) }

        textView.removeFromSuperview()

        // What made it stick: AppKit never says editing ended.
        XCTAssertFalse(ended)
        XCTAssertFalse(TypingFocus.isTyping(in: [window]))
    }

    func testTextThatCantBeEditedIsNotTyping() {
        textView.isEditable = false
        XCTAssertFalse(TypingFocus.isTyping(in: [window]))
    }

    func testNoWindowsIsNotTyping() {
        XCTAssertFalse(TypingFocus.isTyping(in: []))
    }
}
#endif
