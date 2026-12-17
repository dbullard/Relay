import XCTest
@testable import Relay

/// The automation history's files: what survives, what's thrown away and what never gets in.
final class AutomationHistoryFileTests: XCTestCase {
    private var folder: URL!
    /// Midday, so a few hours either way stay on the same day.
    private let noon = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 15, hour: 12))!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AutomationHistory-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func fire(at date: Date, detail: String? = nil) -> AutomationHistoryRecord {
        AutomationHistoryRecord(at: date, kind: .fired, nodeID: UUID(), runID: UUID(), detail: detail)
    }

    private func day(_ offset: Int) -> Date { Calendar.current.date(byAdding: .day, value: offset, to: noon)! }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func testRecordsSurviveReopening() {
        let span = AutomationCheckSpan(state: .notMet, from: noon, to: noon + 60, lowest: 41, highest: 80, limit: 25)
        let records = [
            fire(at: noon),
            AutomationHistoryRecord(at: noon + 60, kind: .check, nodeID: UUID(), nodeKey: "moduleGroup.shure", check: span),
            AutomationHistoryRecord(at: noon + 61, kind: .action, dashboardID: "board", nodeID: UUID(),
                                    nodeKey: "action.oscSend", runID: UUID(), outcome: .failed,
                                    detail: "Connection refused", repeats: 3, until: noon + 90)
        ]
        AutomationHistoryFile(folder: folder).append(records)
        let reopened = AutomationHistoryFile(folder: folder)
        XCTAssertEqual(reopened.records(from: noon, to: noon + 3600), records)
        XCTAssertEqual(reopened.records(from: noon + 61, to: noon + 3600), [records[2]], "only what was asked for")
    }

    func testOnlyThisUserCanReadTheFiles() throws {
        AutomationHistoryFile(folder: folder).append([fire(at: noon)])
        func mode(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try mode(folder), 0o700)
        XCTAssertEqual(try mode(folder.appendingPathComponent("2026-03-15.jsonl")), 0o600)
    }

    func testFilesOlderThanFourteenDaysAreDeleted() throws {
        let history = AutomationHistoryFile(folder: folder)
        history.append([fire(at: day(0))])
        let other = folder.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: other)
        for offset in 1...15 { history.append([fire(at: day(offset))]) }
        let days = files().filter { $0.hasSuffix(".jsonl") }
        XCTAssertEqual(days.count, 14)
        XCTAssertEqual(days.first, "2026-03-17.jsonl")
        XCTAssertTrue(files().contains("notes.txt"), "only history files are deleted")
        XCTAssertEqual(history.began().map(Calendar.current.startOfDay), Calendar.current.startOfDay(for: day(2)))
    }

    private func fillDay(_ history: AutomationHistoryFile) {
        let filler = String(repeating: "x", count: 150)
        for _ in 0..<12 { history.append((0..<1000).map { _ in fire(at: noon, detail: filler) }) }
    }

    func testADayStopsAtItsLimitAndSaysSo() throws {
        let history = AutomationHistoryFile(folder: folder)
        fillDay(history)
        let url = folder.appendingPathComponent("2026-03-15.jsonl")
        let size = try Data(contentsOf: url).count
        XCTAssertLessThan(size, AutomationHistoryFile.maxBytesPerDay + 500)
        AutomationHistoryFile(folder: folder).append([fire(at: noon)])
        XCTAssertEqual(try Data(contentsOf: url).count, size, "a full day stays full after Relay reopens")
        let records = history.records(from: noon - 3600, to: noon + 3600)
        XCTAssertEqual(records.filter { $0.kind == .dayFull }.count, 1)
        XCTAssertEqual(records.last?.kind, .dayFull)
    }

    func testTheNextDayRecordsAgainAfterAFullDay() {
        let history = AutomationHistoryFile(folder: folder)
        fillDay(history)
        let next = fire(at: day(1))
        history.append([next])
        XCTAssertEqual(history.records(from: day(1) - 60, to: day(1) + 60), [next])
    }

    /// A crash can leave half a line. Neither the lines before it nor the next one are lost.
    func testADamagedLineIsSkipped() throws {
        let first = fire(at: noon), second = fire(at: noon + 10)
        AutomationHistoryFile(folder: folder).append([first])
        let handle = try FileHandle(forWritingTo: folder.appendingPathComponent("2026-03-15.jsonl"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"at":"2026-03-15T1"#.utf8))
        try handle.close()
        AutomationHistoryFile(folder: folder).append([second])
        XCTAssertEqual(AutomationHistoryFile(folder: folder).records(from: noon, to: noon + 60), [first, second])
    }

    func testClearRemovesEveryDay() {
        let history = AutomationHistoryFile(folder: folder)
        history.append([fire(at: day(0)), fire(at: day(1))])
        history.clear()
        XCTAssertEqual(files(), [])
        XCTAssertNil(history.began())
        let later = fire(at: noon)
        history.append([later])
        XCTAssertEqual(history.records(from: noon, to: noon), [later], "recording carries on")
    }

    /// Later lines about the same stretch of checks replace earlier ones.
    func testLinesAboutOneStretchAreMerged() {
        let node = UUID(), history = AutomationHistoryFile(folder: folder)
        func line(to seconds: TimeInterval, lowest: Double) -> AutomationHistoryRecord {
            AutomationHistoryRecord(at: noon + seconds, kind: .check, nodeID: node, check: AutomationCheckSpan(
                state: .notMet, from: noon, to: noon + seconds, lowest: lowest, highest: 80, limit: 25))
        }
        history.append([line(to: 600, lowest: 70), line(to: 1200, lowest: 60)])
        XCTAssertEqual(history.records(from: noon, to: noon + 3600), [line(to: 1200, lowest: 60)])
        XCTAssertEqual(history.records(from: noon + 100, to: noon + 200), [line(to: 1200, lowest: 60)],
                       "a stretch counts for any moment inside it")
    }

    // MARK: Scrubbing

    func testScrubberRemovesAddressesAndTokens() {
        let cases: [(String, [String])] = [
            ("http://u:p@192.0.2.5:8080/x?token=abc failed", ["192.0.2.5", "u:p", "abc", "8080"]),
            ("No route to fe80::1%en0", ["fe80"]),
            ("No route to 2001:db8::7334", ["2001", "7334"]),
            ("console.local:51325 refused", ["console", "51325"]),
            ("Couldn't reach foh-desk.example.com", ["foh-desk", "example"]),
            ("Authorization: Bearer abc123 rejected", ["abc123"]),
            ("password=hunter2 is wrong", ["hunter2"]),
            (#"{"api_key": "s3cr3tvalue"}"#, ["s3cr3tvalue"]),
            ("Key 0123456789abcdef0123456789abcdef rejected", ["0123456789abcdef"]),
            ("Couldn't email someone@example.org", ["someone", "example.org"]),
            ("ws://192.0.2.9/socket closed", ["192.0.2.9", "socket"]),
            ("Couldn't open /Users/someone/Show.mov", ["someone"])
        ]
        for (message, secrets) in cases {
            let result = AutomationHistoryScrubber.scrub(message)
            for secret in secrets { XCTAssertFalse(result.contains(secret), "\(secret) is still in: \(result)") }
            XCTAssertFalse(result.isEmpty)
        }
    }

    func testScrubberRemovesNames() {
        let names = ["Rack 1", "Main Processor", "X"]
        XCTAssertEqual(AutomationHistoryScrubber.scrub("Main Processor isn’t connected.", names: names), "[name] isn’t connected.")
        XCTAssertEqual(AutomationHistoryScrubber.scrub("Rack 12 and rack 1 failed", names: names), "Rack 12 and [name] failed")
        XCTAssertEqual(AutomationHistoryScrubber.scrub("Resolume didn't fire Clip ‘Someone’s Song’: timed out"),
                       "Resolume didn't fire Clip [name]: timed out")
    }

    func testScrubberKeepsPlainMessages() {
        for message in ["Connection refused", "HTTP 404 (not found)", "The request timed out.",
                        "Set a target host before sending.", "Add a Resolume profile in Settings › Resolume."] {
            XCTAssertEqual(AutomationHistoryScrubber.scrub(message), message)
        }
        XCTAssertLessThanOrEqual(AutomationHistoryScrubber.scrub(String(repeating: "word ", count: 200)).count, 200)
    }
}
