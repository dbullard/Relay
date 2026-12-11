import XCTest
@testable import Relay

/// The PCO rundown's current-item marker: PCO LIVE, timecode as time of day, timecode from
/// the service start, and the settings that choose between them.
@MainActor
final class PCORundownNowMarkerTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private func row(_ id: String, starts: [String: String] = [:], length: Int? = nil, header: Bool = false) -> PCORundownRow {
        PCORundownRow(
            id: id, order: header ? nil : 1, title: id, keyText: "", type: header ? "header" : "item",
            lengthText: "", arrangementText: "", bpmText: "", ccliText: "",
            sequenceText: "", notesText: "", noteTextsByCategory: [:],
            timeTextsByLabel: [:], isHeader: header,
            startDatesByLabel: starts.mapValues { date($0) },
            lengthSeconds: length
        )
    }

    /// Two services, 9:00 and 10:30, with a header and three items (5, 4 and 30 minutes).
    private var rows: [PCORundownRow] {
        [
            row("H", header: true),
            row("welcome", starts: ["9:00 AM": "2026-12-13T09:00:00Z", "10:30 AM": "2026-12-13T10:30:00Z"], length: 300),
            row("song", starts: ["9:00 AM": "2026-12-13T09:05:00Z", "10:30 AM": "2026-12-13T10:35:00Z"], length: 240),
            row("message", starts: ["9:00 AM": "2026-12-13T09:09:00Z", "10:30 AM": "2026-12-13T10:39:00Z"], length: 1800),
        ]
    }

    // MARK: Timecode text

    func testTimecodeSeconds() {
        XCTAssertEqual(PCORundownNowMarker.timecodeSeconds("09:04:30:12"), 9 * 3600 + 4 * 60 + 30)
        XCTAssertEqual(PCORundownNowMarker.timecodeSeconds("01:00:00;29"), 3600)
        XCTAssertEqual(PCORundownNowMarker.timecodeSeconds("00:00:00:00"), 0)
        XCTAssertNil(PCORundownNowMarker.timecodeSeconds("--:--:--:--"))
        XCTAssertNil(PCORundownNowMarker.timecodeSeconds("25:00:00:00"))
        XCTAssertNil(PCORundownNowMarker.timecodeSeconds("10:61:00:00"))
        XCTAssertNil(PCORundownNowMarker.timecodeSeconds("10:00:00"))
        XCTAssertEqual(PCORundownNowMarker.timecodeText(seconds: 3725), "01:02:05:00")
        XCTAssertEqual(PCORundownNowMarker.timecodeText(seconds: -5), "00:00:00:00")
    }

    // MARK: Schedule

    func testItemInOneService() {
        let slots = [
            PCORundownNowMarker.Slot(itemID: "a", start: 100, lengthSeconds: 50),
            PCORundownNowMarker.Slot(itemID: "b", start: 150, lengthSeconds: 0),
        ]
        XCTAssertNil(PCORundownNowMarker.itemID(at: 99, in: slots), "before the first item")
        XCTAssertEqual(PCORundownNowMarker.itemID(at: 100, in: slots), "a")
        XCTAssertEqual(PCORundownNowMarker.itemID(at: 149, in: slots), "a")
        XCTAssertEqual(PCORundownNowMarker.itemID(at: 150, in: slots), "b")
        // A last item without a length still counts for a minute.
        XCTAssertEqual(PCORundownNowMarker.itemID(at: 209, in: slots), "b")
        XCTAssertNil(PCORundownNowMarker.itemID(at: 210, in: slots), "after the service")
        XCTAssertNil(PCORundownNowMarker.itemID(at: 10, in: []))
    }

    func testTimeOfDayPicksTheServiceThatIsOn() {
        func at(_ h: Int, _ m: Int) -> String? {
            PCORundownNowMarker.currentItemID(atSecondOfDay: h * 3600 + m * 60, rows: rows, calendar: utc)
        }
        XCTAssertNil(at(8, 59))
        XCTAssertEqual(at(9, 0), "welcome")
        XCTAssertEqual(at(9, 7), "song")
        XCTAssertEqual(at(9, 38), "message")
        XCTAssertNil(at(10, 0), "between services")
        XCTAssertEqual(at(10, 36), "song")
        XCTAssertEqual(at(11, 8), "message")
        XCTAssertNil(at(11, 9), "after the last service")
    }

    func testFromServiceStartUsesPlannedOffsets() {
        XCTAssertNil(PCORundownNowMarker.currentItemID(elapsedSeconds: -1, rows: rows))
        XCTAssertEqual(PCORundownNowMarker.currentItemID(elapsedSeconds: 0, rows: rows), "welcome")
        XCTAssertEqual(PCORundownNowMarker.currentItemID(elapsedSeconds: 5 * 60, rows: rows), "song")
        XCTAssertEqual(PCORundownNowMarker.currentItemID(elapsedSeconds: 20 * 60, rows: rows), "message")
        XCTAssertNil(PCORundownNowMarker.currentItemID(elapsedSeconds: 39 * 60, rows: rows))
    }

    func testRowsWithoutStartTimesHaveNoMarker() {
        let untimed = [row("a", length: 60), row("b", length: 60)]
        XCTAssertNil(PCORundownNowMarker.currentItemID(atSecondOfDay: 0, rows: untimed, calendar: utc))
        XCTAssertNil(PCORundownNowMarker.currentItemID(elapsedSeconds: 0, rows: untimed))
    }

    // MARK: Resolving sources

    private func resolve(
        _ source: PCORundownNowMarkerSource,
        live: String? = nil,
        timecode: String? = nil,
        mode: PCORundownTimecodeMode = .timeOfDay,
        offset: Int = 0
    ) -> PCORundownNowMarker.Result? {
        PCORundownNowMarker.resolve(
            source: source, liveItemID: live, timecodeText: timecode,
            timecodeMode: mode, timecodeOffsetSeconds: offset, rows: rows, calendar: utc
        )
    }

    func testSources() {
        XCTAssertNil(resolve(.off, live: "song", timecode: "09:07:00:00"))

        XCTAssertEqual(resolve(.pcoLive, live: "song"), .init(itemID: "song", driver: .pcoLive))
        XCTAssertNil(resolve(.pcoLive, live: "not-in-this-rundown"))
        XCTAssertNil(resolve(.pcoLive, live: "H"), "headers are never current")
        XCTAssertNil(resolve(.pcoLive, timecode: "09:07:00:00"), "PCO Live alone ignores timecode")

        XCTAssertEqual(resolve(.timecode, live: "message", timecode: "09:07:00:00"), .init(itemID: "song", driver: .timecode))
        XCTAssertNil(resolve(.timecode, timecode: nil), "no lock, no marker")

        XCTAssertEqual(resolve(.pcoLiveThenTimecode, live: "message", timecode: "09:07:00:00"), .init(itemID: "message", driver: .pcoLive))
        XCTAssertEqual(resolve(.pcoLiveThenTimecode, live: nil, timecode: "09:07:00:00"), .init(itemID: "song", driver: .timecode))

        // From service start with a one-hour offset: 01:05:30 is 5½ minutes in.
        XCTAssertEqual(resolve(.timecode, timecode: "01:05:30:00", mode: .fromServiceStart, offset: 3600), .init(itemID: "song", driver: .timecode))
        XCTAssertNil(resolve(.timecode, timecode: "00:59:59:00", mode: .fromServiceStart, offset: 3600))
    }

    func testPastItems() {
        XCTAssertEqual(PCORundownNowMarker.pastItemIDs(before: "message", rows: rows), ["welcome", "song"])
        XCTAssertEqual(PCORundownNowMarker.pastItemIDs(before: "welcome", rows: rows), [])
        XCTAssertEqual(PCORundownNowMarker.pastItemIDs(before: nil, rows: rows), [])
        XCTAssertEqual(PCORundownNowMarker.pastItemIDs(before: "missing", rows: rows), [])
    }

    // MARK: Planning Center LIVE

    func testLiveCurrentItemIsRead() throws {
        // Shaped like `GET .../plans/{id}/live?include=current_item_time`.
        let json = """
        {"data":{"type":"Live","id":"77","attributes":{"title":"Sunday"},
          "relationships":{"current_item_time":{"data":{"type":"ItemTime","id":"501"}},
                           "next_item_time":{"data":{"type":"ItemTime","id":"502"}}}},
         "included":[{"type":"ItemTime","id":"501",
           "attributes":{"live_start_at":"2026-12-13T15:05:12Z","live_end_at":null,"length":240,"exclude":false},
           "relationships":{"item":{"data":{"type":"Item","id":"song"}},"plan_time":{"data":{"type":"PlanTime","id":"9"}}}}]}
        """
        let envelope = try JSONDecoder().decode(PCOLiveEnvelope.self, from: Data(json.utf8))
        let current = PCOLiveCurrentItem(envelope: envelope)
        XCTAssertEqual(current.itemID, "song")
        XCTAssertEqual(current.startedAt, date("2026-12-13T15:05:12Z"))
    }

    func testLiveWithNoCurrentItemIsNotRunning() throws {
        let json = """
        {"data":{"type":"Live","id":"77","attributes":{},
          "relationships":{"current_item_time":{"data":null}}},"included":[]}
        """
        let envelope = try JSONDecoder().decode(PCOLiveEnvelope.self, from: Data(json.utf8))
        XCTAssertEqual(PCOLiveCurrentItem(envelope: envelope), .notRunning)
    }

    // MARK: Planned starts

    func testPlannedStartsFollowPlanningCenter() {
        let start = date("2026-12-06T14:30:00Z")
        let starts = PCOItemSchedule.plannedStarts([
            .init(itemID: "countdown", position: "pre", lengthSeconds: 300),
            .init(itemID: "header", position: "during", lengthSeconds: 0),
            .init(itemID: "song", position: "during", lengthSeconds: 301),
            .init(itemID: "welcome", position: nil, lengthSeconds: 240),
            .init(itemID: "outro", position: "post", lengthSeconds: 120),
            .init(itemID: "message", position: "during", lengthSeconds: 600),
        ], serviceStart: start)
        XCTAssertEqual(starts["countdown"], date("2026-12-06T14:25:00Z"), "pre items count back from the start")
        XCTAssertEqual(starts["header"], start)
        XCTAssertEqual(starts["song"], start)
        XCTAssertEqual(starts["welcome"], date("2026-12-06T14:35:01Z"))
        XCTAssertEqual(starts["message"], date("2026-12-06T14:39:01Z"))
        XCTAssertEqual(starts["outro"], date("2026-12-06T14:49:01Z"), "post items follow the last during item")
    }

    /// Shaped like the real Sunday plan: item times carry only `exclude` and `length` (no
    /// clock time, LIVE never run), so starts come from the service start and item lengths.
    func testSnapshotRowsGetPlannedStartsWithoutLive() throws {
        let itemsJSON = """
        {"data":[
          {"type":"Item","id":"cd","attributes":{"title":"Countdown","item_type":"item","length":300,"service_position":"pre"},
           "relationships":{"item_times":{"data":[{"type":"ItemTime","id":"t1"}]}}},
          {"type":"Item","id":"h","attributes":{"title":"Worship","item_type":"header","length":0,"service_position":"during"},
           "relationships":{"item_times":{"data":[]}}},
          {"type":"Item","id":"s1","attributes":{"title":"The Joy","item_type":"song","length":301,"service_position":"during"},
           "relationships":{"item_times":{"data":[{"type":"ItemTime","id":"t2"}]}}},
          {"type":"Item","id":"skip","attributes":{"title":"Baptism","item_type":"item","length":60,"service_position":"during"},
           "relationships":{"item_times":{"data":[{"type":"ItemTime","id":"t3"}]}}},
          {"type":"Item","id":"w","attributes":{"title":"Welcome","item_type":"item","length":240,"service_position":"during"},
           "relationships":{"item_times":{"data":[{"type":"ItemTime","id":"t4"}]}}}
        ],
        "included":[
          {"type":"ItemTime","id":"t1","attributes":{"exclude":false,"length":0},"relationships":{"item":{"data":{"type":"Item","id":"cd"}},"plan_time":{"data":{"type":"PlanTime","id":"pt"}}}},
          {"type":"ItemTime","id":"t2","attributes":{"exclude":false,"length":0},"relationships":{"item":{"data":{"type":"Item","id":"s1"}},"plan_time":{"data":{"type":"PlanTime","id":"pt"}}}},
          {"type":"ItemTime","id":"t3","attributes":{"exclude":true,"length":0},"relationships":{"item":{"data":{"type":"Item","id":"skip"}},"plan_time":{"data":{"type":"PlanTime","id":"pt"}}}},
          {"type":"ItemTime","id":"t4","attributes":{"exclude":false,"length":0,"live_start_at":null},"relationships":{"item":{"data":{"type":"Item","id":"w"}},"plan_time":{"data":{"type":"PlanTime","id":"pt"}}}}
        ]}
        """
        let timesJSON = """
        {"data":[{"type":"PlanTime","id":"pt","attributes":{"name":null,"starts_at":"2026-12-06T14:30:00Z","ends_at":"2026-12-06T15:30:00Z","time_type":"service"}}]}
        """
        let items = try JSONDecoder().decode(PCOCollection<ItemAttr>.self, from: Data(itemsJSON.utf8))
        let times = try JSONDecoder().decode(PCOCollection<PlanTimeAttr>.self, from: Data(timesJSON.utf8))
        let rows = PCOTileView.makeTabSnapshotRundownRows(
            itemsAndTimes: PCOClient.ItemsAndTimes(items: items, planTimes: times),
            rawSelectedLabels: nil
        )
        func start(_ id: String) -> Date? { rows.first { $0.id == id }?.startDatesByLabel.values.first }
        XCTAssertEqual(start("cd"), date("2026-12-06T14:25:00Z"))
        XCTAssertEqual(start("s1"), date("2026-12-06T14:30:00Z"))
        XCTAssertEqual(start("w"), date("2026-12-06T14:35:01Z"), "the excluded item takes no time")
        XCTAssertNil(rows.first { $0.id == "skip" }, "excluded from the only service time")
        XCTAssertEqual(rows.first { $0.id == "w" }?.lengthSeconds, 240)

        // And the marker follows them: 08:36 local is Welcome.
        let local = Calendar.current.dateComponents([.hour, .minute], from: date("2026-12-06T14:36:00Z"))
        let tc = String(format: "%02d:%02d:00:00", local.hour ?? 0, local.minute ?? 0)
        XCTAssertEqual(
            PCORundownNowMarker.resolve(source: .timecode, liveItemID: nil, timecodeText: tc,
                                        timecodeMode: .timeOfDay, timecodeOffsetSeconds: 0, rows: rows)?.itemID,
            "w"
        )
    }

    // MARK: Settings and cached rows

    func testMarkerSettingsDefaultOffAndRoundTrip() throws {
        let original = PCOModuleConfig.rundownDefault()
        XCTAssertEqual(original.rundownNowMarkerSource, .off)

        // Saved before the marker existed.
        let data = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["rundownNowMarkerSource", "rundownNowMarkerTimecode", "rundownNowMarkerTimecodeMode", "rundownNowMarkerTimecodeOffsetSeconds"] {
            object.removeValue(forKey: key)
        }
        let legacy = try JSONDecoder().decode(PCOModuleConfig.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy, original)

        var config = original
        config.rundownNowMarkerSource = .pcoLiveThenTimecode
        config.rundownNowMarkerTimecode.ltcDeviceUID = "AppleUSBAudioEngine:1"
        config.rundownNowMarkerTimecode.ltcChannel = 2
        config.rundownNowMarkerTimecodeMode = .fromServiceStart
        config.rundownNowMarkerTimecodeOffsetSeconds = 3600
        XCTAssertEqual(try JSONDecoder().decode(PCOModuleConfig.self, from: JSONEncoder().encode(config)), config)

        // A value from a newer Relay reads as Off rather than failing the whole tile.
        object["rundownNowMarkerSource"] = "somethingNew"
        let future = try JSONDecoder().decode(PCOModuleConfig.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(future.rundownNowMarkerSource, .off)
    }

    func testCachedRowsKeepStartTimes() throws {
        let original = rows[1]
        let decoded = try JSONDecoder().decode(PCORundownRow.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded.startDatesByLabel, original.startDatesByLabel)
        XCTAssertEqual(decoded.lengthSeconds, 300)

        // Rows cached before start times were kept.
        let data = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "startDatesByLabel")
        object.removeValue(forKey: "lengthSeconds")
        let old = try JSONDecoder().decode(PCORundownRow.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(old.startDatesByLabel, [:])
        XCTAssertNil(old.lengthSeconds)
    }
}
