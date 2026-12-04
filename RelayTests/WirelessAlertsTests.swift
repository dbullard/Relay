import XCTest
@testable import Relay

@MainActor
final class WirelessAlertsTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_040) // on a whole minute

    private func channel(
        _ name: String,
        id: String? = nil,
        device: UUID = UUID(),
        deviceName: String = "Rack A",
        index: Int = 1,
        kind: ShureOverviewChannelKind = .mic,
        battery: Int? = 80,
        minutes: Int? = nil,
        rf: Int? = 5,
        state: ShureTelemetryTransmitterState = .on,
        offline: Bool = false,
        connectionLost: Bool = false,
        syncing: Bool = false,
        reasons: [String] = [],
        person: String? = nil
    ) -> ShureOverviewChannelSnapshot {
        ShureOverviewChannelSnapshot(
            stableID: id ?? "\(device.uuidString)-\(index)",
            deviceID: device,
            deviceSortIndex: 0,
            deviceName: deviceName,
            channelIndex: index,
            userAssignedName: nil,
            discoveredName: name,
            fallbackName: "CH \(index)",
            displayName: name,
            normalizedSortName: name.lowercased(),
            kind: kind,
            frequency: nil,
            batteryPercent: battery,
            batteryMinutesRemaining: minutes,
            rfBars: rf,
            audioBucket: 0,
            audioOverload: false,
            transmitterState: state,
            transmitterPresent: state == .on,
            isConnected: !offline,
            isReconnecting: false,
            lastTelemetry: t0,
            isSyncing: syncing,
            isStale: false,
            isOffline: offline,
            isConnectionLost: connectionLost,
            warningReasons: reasons,
            severity: .healthy,
            assignedPersonName: person
        )
    }

    private func alertsConfig() -> ShureOverviewModuleConfig {
        var config = ShureOverviewModuleConfig()
        config.alertsEnabled = true
        return config
    }

    private func alert(_ kind: WirelessAlertKind, _ subject: String = "ch1") -> WirelessAlert {
        WirelessAlert(kind: kind, subjectID: subject, title: "\(kind)", body: "")
    }

    // MARK: Battery minutes

    func testBatteryMinutesComeOnlyFromRuntimeLabels() {
        XCTAssertEqual(ShureBatteryRuntime.minutes(fromLabel: "1:20"), 80)
        XCTAssertEqual(ShureBatteryRuntime.minutes(fromLabel: "10:05"), 605)
        XCTAssertEqual(ShureBatteryRuntime.minutes(fromLabel: "45m"), 45)
        XCTAssertEqual(ShureBatteryRuntime.minutes(fromLabel: "0m"), 0)
        XCTAssertNil(ShureBatteryRuntime.minutes(fromLabel: "85%"))
        XCTAssertNil(ShureBatteryRuntime.minutes(fromLabel: "60% approx"))
        XCTAssertNil(ShureBatteryRuntime.minutes(fromLabel: "90% (health)"))
        XCTAssertNil(ShureBatteryRuntime.minutes(fromLabel: "1:5"))
        XCTAssertNil(ShureBatteryRuntime.minutes(fromLabel: nil))
        XCTAssertNil(ShureBatteryRuntime.minutes(fromLabel: ""))
    }

    // MARK: Planning Center service windows

    func testServiceEndsWhenItsLastItemEnds() {
        let start = t0
        let windows = PCOServiceWindowBuilder.windows(
            planTimes: [.init(id: "p1", label: "9:00 AM", startsAt: start, endsAt: nil, isService: true)],
            itemTimes: [
                .init(planTimeID: "p1", startsAt: start, lengthSeconds: 600),
                .init(planTimeID: "p1", startsAt: start.addingTimeInterval(3000), lengthSeconds: 1200),
                .init(planTimeID: "other", startsAt: start.addingTimeInterval(9000), lengthSeconds: 600),
            ],
            totalItemLengthSeconds: 99_999,
            selectedLabels: []
        )
        XCTAssertEqual(windows, [PCOServiceWindow(id: "p1", label: "9:00 AM", startsAt: start, endsAt: start.addingTimeInterval(4200))])
    }

    func testServiceEndFallsBackToPlanTimeEndThenTotalLength() {
        let windows = PCOServiceWindowBuilder.windows(
            planTimes: [
                .init(id: "own", label: "A", startsAt: t0, endsAt: t0.addingTimeInterval(5400), isService: true),
                .init(id: "total", label: "B", startsAt: t0.addingTimeInterval(7200), endsAt: nil, isService: true),
            ],
            itemTimes: [],
            totalItemLengthSeconds: 3600,
            selectedLabels: []
        )
        XCTAssertEqual(windows.map(\.endsAt), [t0.addingTimeInterval(5400), t0.addingTimeInterval(10_800)])
    }

    func testRehearsalsUnselectedTimesAndTimesWithoutAnEndAreLeftOut() {
        let windows = PCOServiceWindowBuilder.windows(
            planTimes: [
                .init(id: "r", label: "Rehearsal", startsAt: t0, endsAt: t0.addingTimeInterval(60), isService: false),
                .init(id: "a", label: "9:00 AM", startsAt: t0, endsAt: t0.addingTimeInterval(60), isService: true),
                .init(id: "b", label: "11:00 AM", startsAt: t0, endsAt: t0.addingTimeInterval(60), isService: true),
                .init(id: "c", label: "No start", startsAt: nil, endsAt: t0, isService: true),
            ],
            itemTimes: [],
            totalItemLengthSeconds: 0,
            selectedLabels: PCOServiceWindowBuilder.selectedLabels(from: "11:00 AM || No start")
        )
        XCTAssertEqual(windows.map(\.id), ["b"])
        XCTAssertTrue(PCOServiceWindowBuilder.windows(
            planTimes: [.init(id: "x", label: "X", startsAt: t0, endsAt: nil, isService: true)],
            itemTimes: [], totalItemLengthSeconds: 0, selectedLabels: []
        ).isEmpty)
    }

    func testOldTabsWithoutServiceWindowsStillDecode() throws {
        var tab = DashboardTab(name: "Sunday", tiles: [])
        tab.pcoServiceWindows = [PCOServiceWindow(id: "p", label: "9:00 AM", startsAt: t0, endsAt: t0.addingTimeInterval(60))]
        let data = try JSONEncoder().encode(tab)
        XCTAssertEqual(try JSONDecoder().decode(DashboardTab.self, from: data).pcoServiceWindows, tab.pcoServiceWindows)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "pcoServiceWindows")
        let old = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try JSONDecoder().decode(DashboardTab.self, from: old).pcoServiceWindows, [])
    }

    // MARK: Which service to check against

    func testTargetIsTheServiceUnderWayOrTheNextOne() {
        let first = PCOServiceWindow(id: "1", label: "9:00 AM", startsAt: t0, endsAt: t0.addingTimeInterval(3600))
        let second = PCOServiceWindow(id: "2", label: "11:00 AM", startsAt: t0.addingTimeInterval(7200), endsAt: t0.addingTimeInterval(10_800))

        let during = ShureServiceTargetResolver.planningCenterTarget(windows: [second, first], now: t0.addingTimeInterval(600))
        XCTAssertEqual(during, ShureServiceTarget(endsAt: first.endsAt, source: .planningCenter(label: "9:00 AM")))

        let between = ShureServiceTargetResolver.planningCenterTarget(windows: [first, second], now: t0.addingTimeInterval(4000))
        XCTAssertEqual(between?.endsAt, second.endsAt)

        XCTAssertNil(ShureServiceTargetResolver.planningCenterTarget(windows: [first, second], now: t0.addingTimeInterval(20_000)))
        let farAhead = PCOServiceWindow(id: "3", label: "Next week", startsAt: t0.addingTimeInterval(86_400 * 6), endsAt: t0.addingTimeInterval(86_400 * 6 + 3600))
        XCTAssertNil(ShureServiceTargetResolver.planningCenterTarget(windows: [farAhead], now: t0))
    }

    func testFixedTimeIsTodayUntilItPasses() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let morning = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 9)))

        let target = ShureServiceTargetResolver.fixedTimeTarget(minutesAfterMidnight: 12 * 60 + 15, now: morning, calendar: calendar)
        XCTAssertEqual(target?.endsAt, calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12, minute: 15)))
        XCTAssertEqual(target?.source, .fixedTime)
        XCTAssertNil(ShureServiceTargetResolver.fixedTimeTarget(minutesAfterMidnight: 8 * 60, now: morning, calendar: calendar))
    }

    // MARK: Battery check

    func testCheckComparesTimeLeftWithTheEndPlusSpareTime() {
        let target = ShureServiceTarget(endsAt: t0.addingTimeInterval(90 * 60), source: .fixedTime)
        let report = ShureServiceReadiness.evaluate(
            channels: [
                channel("Plenty", index: 1, minutes: 200),
                channel("Tight", index: 2, minutes: 100),
                channel("Short", index: 3, minutes: 60),
            ],
            target: target, now: t0, reserveMinutes: 15, lowBatteryPercent: 30
        )
        XCTAssertEqual(report.rows.map(\.name), ["Short", "Tight", "Plenty"])
        guard case let .short(_, shortBy) = report.rows[0].status else { return XCTFail("\(report.rows[0].status)") }
        XCTAssertEqual(shortBy, 45)
        guard case let .short(_, tightBy) = report.rows[1].status else { return XCTFail("\(report.rows[1].status)") }
        XCTAssertEqual(tightBy, 5)
        guard case .lasts = report.rows[2].status else { return XCTFail("\(report.rows[2].status)") }
        XCTAssertEqual(report.problemCount, 2)
    }

    func testCheckSkipsSparesAndFlagsAssignedMicsThatAreOff() {
        let target = ShureServiceTarget(endsAt: t0.addingTimeInterval(3600), source: .fixedTime)
        let report = ShureServiceReadiness.evaluate(
            channels: [
                channel("Spare", index: 1, battery: nil, state: .off),
                channel("Pastor", index: 2, battery: nil, state: .off, person: "Pastor"),
                channel("Unplugged rack", index: 3, offline: true),
                channel("Dropped rack", index: 4, offline: true, connectionLost: true),
                channel("IEM", index: 5, kind: .iem, minutes: 1),
                channel("Percent only", index: 6, battery: 20),
                channel("Syncing", index: 7, syncing: true),
            ],
            target: target, now: t0, reserveMinutes: 0, lowBatteryPercent: 30
        )
        XCTAssertEqual(report.rows.map(\.name), ["Dropped rack", "Pastor", "Percent only", "Syncing"])
        XCTAssertEqual(report.rows.map(\.status), [
            .receiverOffline, .assignedButOff, .noEstimate(batteryPercent: 20, isLow: true), .waiting,
        ])
        XCTAssertEqual(report.problemCount, 3)
        XCTAssertEqual(report.waitingCount, 1)
    }

    func testChipSummarisesTheCheck() {
        let target = ShureServiceTarget(endsAt: t0, source: .fixedTime)
        let format: (Date) -> String = { _ in "12:05" }
        func summary(_ rows: [ShureServiceReadinessStatus]) -> ShureServiceCheckSummary {
            ShureServiceCheckSummary(report: ShureServiceReadinessReport(
                target: target, reserveMinutes: 0,
                rows: rows.enumerated().map { .init(id: "\($0.offset)", name: "M", deviceName: "R", channelIndex: 1, status: $0.element) }
            ), formatTime: format)
        }
        XCTAssertEqual(summary([]).chipText, "No mics on")
        XCTAssertEqual(summary([.lasts(runsOutAt: t0)]).chipText, "Lasts to 12:05")
        XCTAssertEqual(summary([.waiting]).chipText, "Checking batteries")
        XCTAssertEqual(summary([.assignedButOff, .lasts(runsOutAt: t0)]).tone, .warning)
        let short = summary([.short(runsOutAt: t0, shortByMinutes: 3), .assignedButOff])
        XCTAssertEqual(short.chipText, "2 to check")
        XCTAssertEqual(short.tone, .bad)
    }

    // MARK: What alerts

    func testNothingAlertsWithAlertsOff() {
        let channels = [channel("Pastor", reasons: ["Battery critical"])]
        XCTAssertTrue(WirelessAlertEvaluator.activeAlerts(channels: channels, readiness: nil, config: ShureOverviewModuleConfig()).isEmpty)
    }

    func testAlertsFollowTheTilesWarningsAndToggles() {
        let rack = UUID()
        let channels = [
            channel("Pastor", device: rack, index: 1, battery: 12, minutes: 25, reasons: ["Battery critical"]),
            channel("Worship", device: rack, index: 2, rf: 1, reasons: ["RF critical"]),
            channel("Keys", device: rack, index: 3, battery: 25, reasons: ["Battery low"]),
        ]
        let alerts = WirelessAlertEvaluator.activeAlerts(channels: channels, readiness: nil, config: alertsConfig())
        XCTAssertEqual(alerts.map(\.kind), [.batteryCritical, .rfCritical, .batteryLow])
        XCTAssertEqual(alerts[0].title, "Pastor: battery critical")
        XCTAssertEqual(alerts[0].body, "12% (about 25 min left). Rack A, channel 1.")
        XCTAssertEqual(alerts[1].body, "Signal is down to 1 bar. Rack A, channel 2.")

        var noRF = alertsConfig()
        noRF.alertOnRF = false
        noRF.alertOnBattery = false
        XCTAssertTrue(WirelessAlertEvaluator.activeAlerts(channels: channels, readiness: nil, config: noRF).isEmpty)
    }

    func testALostReceiverAlertsOnceForAllItsChannels() {
        let rack = UUID()
        let channels = [
            channel("Pastor", device: rack, deviceName: "Rack B", index: 1, offline: true, connectionLost: true, reasons: ["Battery critical"]),
            channel("Worship", device: rack, deviceName: "Rack B", index: 2, offline: true, connectionLost: true),
        ]
        let alerts = WirelessAlertEvaluator.activeAlerts(channels: channels, readiness: nil, config: alertsConfig())
        XCTAssertEqual(alerts.map(\.kind), [.connectionLost])
        XCTAssertEqual(alerts[0].title, "Rack B lost connection")
        XCTAssertEqual(alerts[0].body, "Relay can't reach this receiver. Its channels: Pastor, Worship.")
    }

    func testShortBatteriesAlertOncePerService() {
        let target = ShureServiceTarget(endsAt: t0.addingTimeInterval(3600), source: .planningCenter(label: "9:00 AM"))
        let readiness = ShureServiceReadinessReport(target: target, reserveMinutes: 0, rows: [
            .init(id: "ch1", name: "Pastor", deviceName: "Rack A", channelIndex: 1, status: .short(runsOutAt: t0, shortByMinutes: 60)),
            .init(id: "ch2", name: "Keys", deviceName: "Rack A", channelIndex: 2, status: .lasts(runsOutAt: t0)),
        ])
        let alerts = WirelessAlertEvaluator.activeAlerts(channels: [], readiness: readiness, config: alertsConfig(), formatTime: { $0 == self.t0 ? "8:00" : "9:00" })
        XCTAssertEqual(alerts.map(\.kind), [.wontLast])
        XCTAssertEqual(alerts[0].body, "Runs out about 8:00, before the 9:00 AM service ends at 9:00. Rack A, channel 1.")
        XCTAssertTrue(alerts[0].subjectID.hasPrefix("ch1|"))
    }

    // MARK: When alerts are delivered

    func testAProblemAlertsOnceAndAgainOnlyWhenWorse() {
        var tracker = WirelessAlertTracker()
        XCTAssertEqual(tracker.update(active: [alert(.batteryLow)], now: t0).map(\.kind), [.batteryLow])
        XCTAssertTrue(tracker.update(active: [alert(.batteryLow)], now: t0.addingTimeInterval(5)).isEmpty)
        XCTAssertEqual(tracker.update(active: [alert(.batteryCritical)], now: t0.addingTimeInterval(10)).map(\.kind), [.batteryCritical])
        XCTAssertTrue(tracker.update(active: [alert(.batteryLow), alert(.batteryCritical)], now: t0.addingTimeInterval(15)).isEmpty)
    }

    func testAFlickeringReadingDoesntAlertAgain() {
        var tracker = WirelessAlertTracker(clearAfter: 30, cooldown: 600)
        _ = tracker.update(active: [alert(.rfCritical)], now: t0)
        XCTAssertTrue(tracker.update(active: [], now: t0.addingTimeInterval(10)).isEmpty)
        XCTAssertTrue(tracker.update(active: [alert(.rfCritical)], now: t0.addingTimeInterval(20)).isEmpty)
        // Clear long enough to end the episode, but back within the cooldown: still quiet.
        _ = tracker.update(active: [], now: t0.addingTimeInterval(60))
        XCTAssertTrue(tracker.update(active: [alert(.rfCritical)], now: t0.addingTimeInterval(120)).isEmpty)
    }

    func testAProblemThatReturnsAfterTheCooldownAlertsAgain() {
        var tracker = WirelessAlertTracker(clearAfter: 30, cooldown: 600)
        _ = tracker.update(active: [alert(.connectionLost, "rack")], now: t0)
        _ = tracker.update(active: [], now: t0.addingTimeInterval(40))
        XCTAssertEqual(tracker.update(active: [alert(.connectionLost, "rack")], now: t0.addingTimeInterval(700)).count, 1)
    }

    func testSeparateChannelsAlertSeparately() {
        var tracker = WirelessAlertTracker()
        let fired = tracker.update(active: [alert(.batteryLow, "a"), alert(.batteryLow, "b"), alert(.rfCritical, "a")], now: t0)
        XCTAssertEqual(fired.count, 3)
    }

    func testTheCenterAlertsOnceForAChannelOnTwoTiles() {
        var delivered: [[WirelessAlert]] = []
        var sounds: [Bool] = []
        let center = WirelessAlertCenter(deliver: { alerts, sound in
            delivered.append(alerts)
            sounds.append(sound)
        })
        let tileA = UUID(), tileB = UUID()
        center.report(sourceID: tileA, alerts: [alert(.batteryLow)], playSound: false, now: t0)
        center.report(sourceID: tileB, alerts: [alert(.batteryLow)], playSound: true, now: t0.addingTimeInterval(1))
        XCTAssertEqual(delivered.count, 1)
        XCTAssertEqual(sounds, [false])

        center.removeSource(tileA, now: t0.addingTimeInterval(2))
        center.report(sourceID: tileB, alerts: [alert(.batteryCritical)], playSound: true, now: t0.addingTimeInterval(3))
        XCTAssertEqual(delivered.last?.map(\.kind), [.batteryCritical])
        XCTAssertEqual(sounds.last, true)
    }

    // MARK: Saved settings

    func testOlderOverviewSettingsDecodeWithAlertsOff() throws {
        let old = Data(#"{"lowBatteryWarningPercent": 25}"#.utf8)
        let config = try JSONDecoder().decode(ShureOverviewModuleConfig.self, from: old)
        XCTAssertEqual(config.lowBatteryWarningPercent, 25)
        XCTAssertFalse(config.alertsEnabled)
        XCTAssertEqual(config.serviceCheckSource, .planningCenter)
        XCTAssertEqual(config.batteryReserveMinutes, 15)

        var changed = ShureOverviewModuleConfig()
        changed.alertsEnabled = true
        changed.alertOnRF = false
        changed.serviceCheckSource = .fixedTime
        changed.serviceEndMinutesAfterMidnight = 11 * 60 + 30
        changed.batteryReserveMinutes = 20
        let roundTrip = try JSONDecoder().decode(ShureOverviewModuleConfig.self, from: JSONEncoder().encode(changed))
        XCTAssertEqual(roundTrip, changed)
    }
}
