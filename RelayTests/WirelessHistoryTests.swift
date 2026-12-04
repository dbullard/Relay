import XCTest
@testable import Relay

@MainActor
final class WirelessHistoryTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func state(
        _ id: String = "rx1-1",
        receiver: String = "rx1",
        receiverName: String = "Rack A",
        index: Int = 1,
        name: String = "Pastor",
        connected: Bool = true,
        on: Bool? = true,
        battery: Int? = 80,
        minutes: Int? = 300,
        rf: Int? = 5
    ) -> WirelessHistoryChannelState {
        WirelessHistoryChannelState(
            id: id,
            receiverID: receiver,
            receiverName: receiverName,
            channelIndex: index,
            name: name,
            receiverConnected: connected,
            transmitterOn: on,
            batteryPercent: battery,
            batteryMinutes: minutes,
            rfBars: rf
        )
    }

    func testSamplesAtMostOncePerInterval() {
        var log = WirelessHistoryLog(sampleInterval: 30)
        log.ingest([state()], now: t0)
        log.ingest([state(battery: 79)], now: t0.addingTimeInterval(10))
        log.ingest([state(battery: 78)], now: t0.addingTimeInterval(30))
        XCTAssertEqual(log.samples["rx1-1"]?.map(\.batteryPercent), [80, 78])
    }

    func testNoSamplesWhileTransmitterOffOrReceiverOffline() {
        var log = WirelessHistoryLog(sampleInterval: 30)
        log.ingest([state(on: false)], now: t0)
        log.ingest([state(connected: false)], now: t0.addingTimeInterval(40))
        log.ingest([state(on: nil)], now: t0.addingTimeInterval(80))
        XCTAssertNil(log.samples["rx1-1"])
        XCTAssertEqual(log.channels["rx1-1"]?.name, "Pastor")
    }

    func testTransmitterOnAndOffAreEventsButFirstSightIsNot() {
        var log = WirelessHistoryLog()
        log.ingest([state(on: false)], now: t0)
        XCTAssertTrue(log.events.isEmpty)
        log.ingest([state(on: true, battery: 90, minutes: 420)], now: t0.addingTimeInterval(5))
        log.ingest([state(on: false)], now: t0.addingTimeInterval(10))
        XCTAssertEqual(log.events.map(\.kind), [.transmitterOn, .transmitterOff])
        XCTAssertEqual(log.events.first?.title, "Pastor: transmitter on")
        XCTAssertEqual(log.events.first?.detail, "Battery 90%, about 7:00 left. Rack A, channel 1.")
        XCTAssertEqual(log.events.first?.channelID, "rx1-1")
    }

    func testUnknownStateOrOfflineReceiverDoesNotFlipTransmitter() {
        var log = WirelessHistoryLog()
        log.ingest([state(on: true)], now: t0)
        log.ingest([state(on: nil)], now: t0.addingTimeInterval(5))
        log.ingest([state(connected: false, on: false)], now: t0.addingTimeInterval(10))
        log.ingest([state(on: true)], now: t0.addingTimeInterval(15))
        XCTAssertFalse(log.events.contains { $0.kind == .transmitterOn || $0.kind == .transmitterOff })
    }

    func testReceiverLostAndBack() {
        var log = WirelessHistoryLog()
        let two = [state(), state("rx1-2", index: 2, name: "Vocal 2")]
        log.ingest(two, now: t0)
        log.ingest(two.map { state($0.id, index: $0.channelIndex, name: $0.name, connected: false) }, now: t0.addingTimeInterval(5))
        log.ingest(two, now: t0.addingTimeInterval(20))
        XCTAssertEqual(log.events.map(\.kind), [.receiverLost, .receiverBack])
        XCTAssertEqual(log.events.map(\.title), ["Rack A lost connection", "Rack A back online"])
        XCTAssertEqual(log.events.first?.receiverID, "rx1")
    }

    func testReceiverThatNeverConnectedIsNotLost() {
        var log = WirelessHistoryLog()
        log.ingest([state(connected: false)], now: t0)
        log.ingest([state(connected: false)], now: t0.addingTimeInterval(5))
        XCTAssertTrue(log.events.isEmpty)
        log.ingest([state()], now: t0.addingTimeInterval(10))
        XCTAssertTrue(log.events.isEmpty, "first connection isn't news")
    }

    func testAlertsBecomeEvents() {
        var log = WirelessHistoryLog()
        log.recordAlerts([
            WirelessAlert(kind: .batteryCritical, subjectID: "rx1-1", title: "Pastor: battery critical", body: "5%."),
            WirelessAlert(kind: .connectionLost, subjectID: "rx2", title: "Rack B lost connection", body: "…"),
            WirelessAlert(kind: .wontLast, subjectID: "rx1-2|12345", title: "Vocal 2: battery won't last", body: "…")
        ], now: t0)
        XCTAssertEqual(log.events.map(\.kind), [.criticalAlert, .alert, .alert])
        XCTAssertEqual(log.events.map(\.channelID), ["rx1-1", nil, "rx1-2"])
        XCTAssertEqual(log.events[1].receiverID, "rx2")
    }

    func testPrunesOlderThanRetention() {
        var log = WirelessHistoryLog(sampleInterval: 30, retention: 3_600)
        log.ingest([state(on: false)], now: t0)
        log.ingest([state(on: true)], now: t0.addingTimeInterval(1))
        log.ingest([state(on: true)], now: t0.addingTimeInterval(3_700))
        XCTAssertEqual(log.samples["rx1-1"]?.count, 1)
        XCTAssertTrue(log.events.isEmpty)
    }

    func testEventCap() {
        var log = WirelessHistoryLog(maxEvents: 3)
        for i in 0..<6 {
            log.ingest([state(on: i % 2 == 0)], now: t0.addingTimeInterval(TimeInterval(i)))
        }
        XCTAssertEqual(log.events.count, 3)
        XCTAssertEqual(log.events.last?.at, t0.addingTimeInterval(5))
    }

    func testCSVIncludesEventsAndReadingsInOrderAndEscapes() {
        var log = WirelessHistoryLog(sampleInterval: 30)
        log.ingest([state(name: "Pastor, lapel", on: false)], now: t0)
        log.ingest([state(name: "Pastor, lapel", on: true, battery: 90, minutes: nil, rf: 4)], now: t0.addingTimeInterval(1))
        let csv = log.csv(formatDate: { String(Int($0.timeIntervalSince(self.t0))) })
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], "Time,Type,Receiver,Channel,Name,Battery %,Battery minutes,RF bars,Details")
        XCTAssertEqual(lines[1], "1,Transmitter on,Rack A,1,\"Pastor, lapel\",,,,\"Pastor, lapel: transmitter on. Battery 90%. Rack A, channel 1.\"")
        XCTAssertEqual(lines[2], "1,Reading,Rack A,1,\"Pastor, lapel\",90,,4,")
        XCTAssertEqual(lines.count, 3)
    }

    func testCSVFiltersToChannels() {
        var log = WirelessHistoryLog(sampleInterval: 30)
        log.ingest([state(), state("rx2-1", receiver: "rx2", receiverName: "Rack B", name: "Choir")], now: t0)
        let csv = log.csv(channelIDs: ["rx2-1"])
        XCTAssertTrue(csv.contains("Choir"))
        XCTAssertFalse(csv.contains("Pastor"))
    }

    func testCSVFieldQuoting() {
        XCTAssertEqual(WirelessHistoryLog.csvField("plain"), "plain")
        XCTAssertEqual(WirelessHistoryLog.csvField("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(WirelessHistoryLog.csvField("a\nb"), "\"a\nb\"")
    }

    func testTimeSpan() {
        var log = WirelessHistoryLog(sampleInterval: 30)
        XCTAssertNil(log.timeSpan)
        log.ingest([state()], now: t0)
        log.ingest([state()], now: t0.addingTimeInterval(60))
        XCTAssertEqual(log.timeSpan, t0...t0.addingTimeInterval(60))
    }
}
