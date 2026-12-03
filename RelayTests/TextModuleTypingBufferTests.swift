import XCTest
@testable import Relay

/// Text module typing reaches the document once per pause, and every pending edit is
/// written before a save, a sync push or a document switch.
@MainActor
final class TextModuleTypingBufferTests: XCTestCase {

    func testABurstOfTypingCommitsOnceWithTheLatestText() async {
        let buffer = TextModuleTypingBuffer(delay: 0.05, maximumDelay: 1)
        var committed: [String] = []
        for text in ["H", "He", "Hel", "Hell", "Hello"] {
            buffer.noteChange { committed.append(text) }
        }
        XCTAssertTrue(committed.isEmpty, "Nothing reaches the document while typing")
        XCTAssertTrue(buffer.hasPendingChanges)

        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(committed, ["Hello"])
        XCTAssertFalse(buffer.hasPendingChanges)
    }

    func testFlushAllWritesPendingTypingInEveryEditor() {
        let first = TextModuleTypingBuffer(delay: 10, maximumDelay: 10)
        let second = TextModuleTypingBuffer(delay: 10, maximumDelay: 10)
        var committed: Set<String> = []
        first.noteChange { committed.insert("first") }
        second.noteChange { committed.insert("second") }

        XCTAssertTrue(TextModuleTypingBuffer.flushAll())
        XCTAssertEqual(committed, ["first", "second"])
        XCTAssertFalse(first.hasPendingChanges)
        XCTAssertFalse(second.hasPendingChanges)
        withExtendedLifetime((first, second)) {}
    }

    func testFlushAllReportsWhenNothingWasPending() {
        let buffer = TextModuleTypingBuffer(delay: 10, maximumDelay: 10)
        XCTAssertFalse(TextModuleTypingBuffer.flushAll(), "Callers skip follow-up work when nothing was written")
        withExtendedLifetime(buffer) {}
    }

    func testFlushWritesOnceAndCancelDrops() {
        let buffer = TextModuleTypingBuffer(delay: 10, maximumDelay: 10)
        var commits = 0
        buffer.noteChange { commits += 1 }
        buffer.flush()
        buffer.flush()
        XCTAssertEqual(commits, 1)

        buffer.noteChange { commits += 1 }
        buffer.cancel()
        XCTAssertFalse(buffer.hasPendingChanges)
        buffer.flush()
        XCTAssertEqual(commits, 1, "Cancelled typing is never written")
    }

    func testClosedEditorsAreNotKeptAlive() {
        weak var released: TextModuleTypingBuffer?
        do {
            let buffer = TextModuleTypingBuffer(delay: 10, maximumDelay: 10)
            released = buffer
        }
        XCTAssertNil(released, "The registry holds buffers weakly")
    }
}
