//
//  TimecodeTriggerTests.swift
//  RelayTests
//
//  The Timecode trigger: fires when MIDI timecode plays past a set time, starts or stops,
//  and its settings read back safely.
//

import XCTest
@testable import Relay

@MainActor
final class TimecodeTriggerTests: XCTestCase {
    private typealias Reading = LinkTimecodeFollowerClock.Reading
    private typealias Config = DashboardGraph.TimecodeTriggerConfig

    private let rate = TimecodeRate.fps25

    private func frame(_ text: String) -> Int {
        TimecodeMath.frameNumber(of: Config.parse(text)!, rate: rate)
    }

    private func running(_ text: String) -> Reading {
        Reading(frame: frame(text), rate: rate, status: .locked)
    }

    private func stopped(_ text: String) -> Reading {
        Reading(frame: frame(text), rate: rate, status: .stopped)
    }

    private let noSignal = Reading(frame: nil, rate: nil, status: .noSignal)

    // MARK: Reaches a timecode

    func testFiresWhenPlaybackPassesTheCue() {
        let cue = Config(event: .atTimecode, timecode: "01:00:10:00")
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: running("01:00:09:20"), current: running("01:00:09:24")))
        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(cue, previous: running("01:00:09:24"), current: running("01:00:10:01")))
        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(cue, previous: running("01:00:09:24"), current: running("01:00:10:00")),
                      "Landing exactly on the cue fires")
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: running("01:00:10:00"), current: running("01:00:10:01")),
                       "Already past it: no second fire")
    }

    func testALocatePastTheCueDoesNotFire() {
        let cue = Config(event: .atTimecode, timecode: "01:00:10:00")
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: running("01:00:00:00"), current: running("01:00:30:00")))
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: running("01:00:30:00"), current: running("01:00:05:00")),
                       "Rewinding over it doesn't fire")
    }

    func testStartingFromTheCueFires() {
        let cue = Config(event: .atTimecode, timecode: "01:00:10:00")
        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(cue, previous: stopped("01:00:10:00"), current: running("01:00:10:01")))
        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(cue, previous: stopped("01:00:09:22"), current: running("01:00:10:02")))
    }

    func testNoFireWhileStoppedOrWithoutSignalOrBadTimecode() {
        let cue = Config(event: .atTimecode, timecode: "01:00:10:00")
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: stopped("01:00:09:24"), current: stopped("01:00:10:01")))
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: noSignal, current: running("01:00:10:01")))
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: nil, current: running("01:00:10:01")))
        let bad = Config(event: .atTimecode, timecode: "1:00")
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(bad, previous: running("01:00:09:24"), current: running("01:00:10:01")))
    }

    func testRateChangeDoesNotFire() {
        let cue = Config(event: .atTimecode, timecode: "01:00:10:00")
        let previous = Reading(frame: frame("01:00:09:24"), rate: .fps30, status: .locked)
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(cue, previous: previous, current: running("01:00:10:01")))
    }

    // MARK: Starts and stops

    func testStartAndStopFireOnTheChangeOnly() {
        let start = Config(event: .started)
        let stop = Config(event: .stopped)
        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(start, previous: stopped("01:00:00:00"), current: running("01:00:00:02")))
        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(start, previous: noSignal, current: running("01:00:00:02")))
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(start, previous: running("01:00:00:02"), current: running("01:00:00:04")))
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(start, previous: nil, current: running("01:00:00:02")),
                       "Timecode already running when Relay starts isn't a start")

        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(stop, previous: running("01:00:05:00"), current: stopped("01:00:05:01")))
        XCTAssertTrue(TimecodeTriggerEvaluator.shouldFire(stop, previous: running("01:00:05:00"), current: noSignal))
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(stop, previous: stopped("01:00:05:01"), current: stopped("01:00:05:01")))
    }

    func testFreewheelCountsAsRunning() {
        let stop = Config(event: .stopped)
        let freewheel = Reading(frame: frame("01:00:05:03"), rate: rate, status: .freewheel)
        XCTAssertFalse(TimecodeTriggerEvaluator.shouldFire(stop, previous: running("01:00:05:00"), current: freewheel))
    }

    // MARK: Polling a graph

    func testPollFiresOncePerCrossingAndHonoursCooldown() {
        let key = UUID().uuidString
        var graph = DashboardGraph()
        graph.timecodeTriggerConfigByNodeId[key] = Config(event: .started, sourceID: -1, cooldownSeconds: 10)
        let start = Date()
        var current = stopped("01:00:00:00")
        var askedFor: [Int] = []
        func poll(_ at: Date) -> [TriggerEvent] {
            GraphTriggerPoller.pollTimecode(graph: graph, now: at) { askedFor.append($0); return current }
        }
        defer { GraphTriggerPoller.forgetTimecodeTriggers(except: []) }

        XCTAssertTrue(poll(start).isEmpty, "The first reading only sets the baseline")
        current = running("01:00:00:01")
        let fired = poll(start.addingTimeInterval(0.04))
        XCTAssertEqual(fired.map(\.kind), ["timecode.started"])
        XCTAssertEqual(fired.first?.sourceNodeId.uuidString, key)
        XCTAssertEqual(fired.first?.fields["timecode"], .string("01:00:00:01"))
        XCTAssertEqual(askedFor, [-1, -1])

        current = stopped("01:00:00:05")
        XCTAssertTrue(poll(start.addingTimeInterval(1)).isEmpty)
        current = running("01:00:00:06")
        XCTAssertTrue(poll(start.addingTimeInterval(2)).isEmpty, "Within the 10 s cooldown")
        current = stopped("01:00:00:07")
        _ = poll(start.addingTimeInterval(3))
        current = running("01:00:00:08")
        XCTAssertEqual(poll(start.addingTimeInterval(12)).count, 1)
    }

    func testTriggersOnTheSameSourceShareOneReading() {
        var graph = DashboardGraph()
        let keys = [UUID().uuidString, UUID().uuidString]
        for key in keys { graph.timecodeTriggerConfigByNodeId[key] = Config(event: .stopped, sourceID: 42) }
        var calls = 0
        _ = GraphTriggerPoller.pollTimecode(graph: graph) { _ in calls += 1; return self.noSignal }
        GraphTriggerPoller.forgetTimecodeTriggers(except: [])
        XCTAssertEqual(calls, 1)
    }

    // MARK: Settings

    func testParse() {
        XCTAssertEqual(Config.parse("01:02:03:04"), TimecodeValue(hours: 1, minutes: 2, seconds: 3, frames: 4))
        XCTAssertEqual(Config.parse(" 00:59:59;29 "), TimecodeValue(hours: 0, minutes: 59, seconds: 59, frames: 29))
        XCTAssertNil(Config.parse("24:00:00:00"))
        XCTAssertNil(Config.parse("01:00:00"))
        XCTAssertNil(Config.parse("aa:00:00:00"))
    }

    func testGraphRoundTripsAndOldGraphsStillRead() throws {
        var graph = DashboardGraph()
        let key = UUID().uuidString
        graph.timecodeTriggerConfigByNodeId[key] = Config(event: .stopped, timecode: "02:00:00:00", sourceID: 7, cooldownSeconds: 3)
        let data = try JSONEncoder().encode(graph)
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: data)
        XCTAssertEqual(decoded.timecodeTriggerConfigByNodeId, graph.timecodeTriggerConfigByNodeId)

        // A graph saved before this trigger existed has no key at all.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(DashboardGraph())) as? [String: Any])
        old.removeValue(forKey: "timecodeTriggerConfigByNodeId")
        let oldData = try JSONSerialization.data(withJSONObject: old)
        XCTAssertTrue(try JSONDecoder().decode(DashboardGraph.self, from: oldData).timecodeTriggerConfigByNodeId.isEmpty)
    }

    func testAnEventFromANewerRelayReadsAsReachesATimecode() throws {
        let json = #"{"id":"6F1D2A40-0000-4000-8000-000000000001","event":"somethingNew","timecode":"01:00:00:00","sourceID":-1,"cooldownSeconds":0}"#
        let config = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        XCTAssertEqual(config.event, .atTimecode)
    }

    func testTimecodeKeyIsATriggerNotTheTimeTrigger() {
        XCTAssertEqual(GraphNodeCategory(nodeKey: DashboardGraph.timecodeTriggerGroupKey), .triggers)
        XCTAssertNotEqual(DashboardGraph.timecodeTriggerGroupKey, "moduleGroup.time")
    }

    // MARK: Shared values

    func testSharedValuesFollowTheMIDITimecode() {
        let values = SharedValueCatalog.midiTimecodeObservations(
            Reading(frame: frame("01:00:10:00"), rate: rate, status: .locked, position: Double(frame("01:00:10:00")))
        )
        XCTAssertEqual(values.first { $0.key == "timecode:midi:value" }?.payload, .text("01:00:10:00"))
        XCTAssertEqual(values.first { $0.key == "timecode:midi:running" }?.payload, .boolean(true))
        XCTAssertEqual(values.first { $0.key == "timecode:midi:seconds" }?.payload, .number(3610))
        XCTAssertTrue(values.allSatisfy { $0.status == .live })

        let stoppedValues = SharedValueCatalog.midiTimecodeObservations(stopped("01:00:10:00"))
        XCTAssertEqual(stoppedValues.first { $0.key == "timecode:midi:running" }?.payload, .boolean(false))
        XCTAssertTrue(SharedValueCatalog.midiTimecodeObservations(noSignal).isEmpty, "Nothing before timecode arrives")
    }
}
