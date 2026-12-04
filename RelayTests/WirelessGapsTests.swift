import XCTest
@testable import Relay

/// Channel details, chargers, the frequency check, and Sennheiser channels in the Overview.
@MainActor
final class WirelessGapsTests: XCTestCase {

    // MARK: Channel status parser

    private func parse(_ lines: [String]) -> [Int: ShureChannelStatus] {
        var statuses: [Int: ShureChannelStatus] = [:]
        for line in lines {
            ShureChannelStatusParser.apply(line.split(separator: " "), to: &statuses)
        }
        return statuses
    }

    func testAxientRSSIPerAntenna() {
        let status = parse(["REP 1 RSSI 1 083", "REP 1 RSSI 2 064"])[1]
        XCTAssertEqual(status?.antennaDBm, ["A": -37, "B": -56])
    }

    func testAxientSampleCarriesBothAntennas() {
        let status = parse(["SAMPLE 2 ALL 05 31 090 080 BB 31 070 15 045"])[2]
        XCTAssertEqual(status?.antennaDBm, ["A": -50, "B": -75])
    }

    func testULXDSampleIsNotMistakenForAxient() {
        XCTAssertTrue(parse(["SAMPLE 1 ALL 05 102 095"]).isEmpty)
    }

    func testULXDRFLevelAndActiveAntenna() {
        let status = parse(["REP 1 RX_RF_LVL 060", "REP 1 RF_ANTENNA AX"])[1]
        XCTAssertEqual(status?.antennaDBm, ["RF": -68])
        XCTAssertEqual(status?.activeAntennas, ["A"])
        XCTAssertEqual(parse(["REP 1 RF_ANTENNA XX"])[1]?.activeAntennas, [])
        XCTAssertEqual(parse(["REP 1 RF_ANTENNA AB"])[1]?.activeAntennas, ["A", "B"])
    }

    func testInterferenceAndEncryptionBothFamilies() {
        XCTAssertEqual(parse(["REP 1 RF_INT_DET CRITICAL"])[1]?.interferenceDetected, true)
        XCTAssertEqual(parse(["REP 1 RF_INT_DET NONE"])[1]?.interferenceDetected, false)
        XCTAssertEqual(parse(["REP 1 INTERFERENCE_STATUS DETECTED"])[1]?.interferenceDetected, true)
        XCTAssertEqual(parse(["REP 1 ENCRYPTION_WARNING ON"])[1]?.encryptionProblem, true)
        XCTAssertEqual(parse(["REP 1 ENCRYPTION_STATUS ERROR"])[1]?.encryptionProblem, true)
        XCTAssertEqual(parse(["REP 1 ENCRYPTION_STATUS OK"])[1]?.encryptionProblem, false)
    }

    func testTransmitterModelLocksGainMute() {
        let ulxd = parse([
            "REP 3 TX_TYPE ULXD2", "REP 3 TX_MENU_LOCK ON", "REP 3 TX_PWR_LOCK OFF",
            "REP 3 AUDIO_GAIN 030", "REP 3 AUDIO_MUTE ON"
        ])[3]
        XCTAssertEqual(ulxd?.transmitterModel, "ULXD2")
        XCTAssertEqual(ulxd?.transmitterDescription, "ULXD2 handheld")
        XCTAssertEqual(ulxd?.lockDescription, "Menu locked")
        XCTAssertEqual(ulxd?.audioGainDB, 12)
        XCTAssertEqual(ulxd?.isMuted, true)

        let axient = parse(["REP 1 TX_MODEL AD1", "REP 1 TX_LOCK ALL", "REP 1 AUDIO_GAIN 018"])[1]
        XCTAssertEqual(axient?.transmitterDescription, "AD1 bodypack")
        XCTAssertEqual(axient?.lockDescription, "Menu and power locked")
        XCTAssertEqual(axient?.audioGainDB, 0)

        XCTAssertNil(parse(["REP 1 TX_TYPE UNKN"])[1]?.transmitterModel)
        XCTAssertNil(parse(["REP 1 TX_MODEL UNKNOWN"])[1]?.transmitterModel)
    }

    func testIgnoresOtherKeysAndDeviceLevel() {
        XCTAssertTrue(parse(["REP 1 CHAN_NAME {Pastor}", "REP 0 AUDIO_GAIN 030", "REP ERR", "REP x TX_TYPE ULXD2"]).isEmpty)
    }

    func testApplyReportsOnlyChanges() {
        var statuses: [Int: ShureChannelStatus] = [:]
        XCTAssertTrue(ShureChannelStatusParser.apply("REP 1 AUDIO_GAIN 030".split(separator: " "), to: &statuses))
        XCTAssertFalse(ShureChannelStatusParser.apply("REP 1 AUDIO_GAIN 030".split(separator: " "), to: &statuses))
    }

    func testStatusStorePublishesOnFlush() {
        let store = ShureChannelStatusStore()
        store.ingest("REP 1 TX_TYPE ULXD1".split(separator: " "))
        XCTAssertNil(store.status(for: 1), "not published until the batch ends")
        store.flush()
        XCTAssertEqual(store.status(for: 1)?.transmitterModel, "ULXD1")
    }

    func testGainAndMuteCommands() {
        XCTAssertEqual(ShureChannelCommands.setGain(channel: 2, dB: 12), "SET 2 AUDIO_GAIN 30")
        XCTAssertEqual(ShureChannelCommands.setGain(channel: 1, dB: -18), "SET 1 AUDIO_GAIN 00")
        XCTAssertEqual(ShureChannelCommands.setGain(channel: 1, dB: 99), "SET 1 AUDIO_GAIN 60")
        XCTAssertEqual(ShureChannelCommands.setMute(channel: 4, muted: true), "SET 4 AUDIO_MUTE ON")
        XCTAssertEqual(ShureChannelCommands.setMute(channel: 4, muted: false), "SET 4 AUDIO_MUTE OFF")
    }

    // MARK: Alerts for interference and encryption

    func testInterferenceAndEncryptionAlert() {
        var config = ShureOverviewModuleConfig()
        config.alertsEnabled = true
        let channel = ShureOverviewChannelSnapshot(
            stableID: "rx-1", deviceID: UUID(), deviceSortIndex: 0, deviceName: "Rack A", channelIndex: 1,
            userAssignedName: nil, discoveredName: "Pastor", fallbackName: "CH 1", displayName: "Pastor",
            normalizedSortName: "pastor", kind: .mic, frequency: "554.125 MHz", batteryPercent: 80,
            rfBars: 5, audioBucket: 0, audioOverload: false, transmitterState: .on, transmitterPresent: true,
            isConnected: true, isReconnecting: false, lastTelemetry: Date(), isSyncing: false, isStale: false,
            isOffline: false, warningReasons: ["Encryption mismatch", "Interference"], severity: .critical,
            assignedPersonName: nil
        )
        XCTAssertTrue(channel.hasCriticalReason)
        XCTAssertTrue(channel.hasWarningReason)
        let alerts = WirelessAlertEvaluator.activeAlerts(channels: [channel], readiness: nil, config: config)
        XCTAssertEqual(alerts.map(\.kind), [.encryption, .interference])
        XCTAssertEqual(alerts.last?.body, "The receiver detects interference on 554.125 MHz. Rack A, channel 1.")

        config.alertOnRF = false
        XCTAssertTrue(WirelessAlertEvaluator.activeAlerts(channels: [channel], readiness: nil, config: config).isEmpty)
    }

    // MARK: Chargers

    private func charger(_ lines: [String]) -> ShureChargerState {
        var state = ShureChargerState()
        for line in lines { ShureChargerParser.apply(line: line, to: &state) }
        return state
    }

    func testChargerModelNameAndBays() {
        let state = charger([
            "< REP 0 MODEL {SBC220                          } >",
            "< REP 0 DEVICE_ID {Stage Charger} >",
            "< REP 1 BATT_DETECTED YES >",
            "< REP 1 BATT_CHARGE 064 >",
            "< REP 1 BATT_STATE NORMAL >",
            "< REP 1 BATT_TIME_TO_FULL 00045 >",
            "< REP 1 BATT_HEALTH 092 >",
            "< REP 1 BATT_CYCLE 00120 >",
            "< REP 1 BATT_TEMP_C 065 >",
            "< REP 2 BATT_DETECTED NO >",
            "< REP 2 BATT_STATE NO_BATT >"
        ])
        XCTAssertEqual(state.model, "SBC220")
        XCTAssertEqual(state.deviceName, "Stage Charger")
        let bay1 = state.bays[1]
        XCTAssertEqual(bay1?.chargePercent, 64)
        XCTAssertEqual(bay1?.healthPercent, 92)
        XCTAssertEqual(bay1?.cycleCount, 120)
        XCTAssertEqual(bay1?.temperatureC, 25)
        XCTAssertEqual(bay1?.summary.text, "Charging · 64% · 45 min to full")
        XCTAssertEqual(bay1?.summary.tone, .charging)
        XCTAssertEqual(state.bays[2]?.summary.text, "Empty")
        XCTAssertEqual(state.chargingCount, 1)
        XCTAssertEqual(state.fullCount, 0)
    }

    func testChargerSpecialValues() {
        let state = charger([
            "REP 1 BATT_DETECTED YES", "REP 1 BATT_CHARGE 255", "REP 1 BATT_TIME_TO_FULL 65529",
            "REP 1 BATT_CYCLE 65535", "REP 1 BATT_HEALTH 254",
            "REP 2 BATT_DETECTED YES", "REP 2 BATT_TIME_TO_FULL 65533", "REP 2 BATT_CHARGE 040"
        ])
        XCTAssertNil(state.bays[1]?.chargePercent)
        XCTAssertNil(state.bays[1]?.cycleCount)
        XCTAssertNil(state.bays[1]?.healthPercent)
        XCTAssertEqual(state.bays[1]?.summary.text, "Full")
        XCTAssertNil(state.bays[2]?.minutesToFull, "calculating")
        XCTAssertEqual(state.bays[2]?.summary.text, "Charging · 40%")
    }

    func testChargerErrorsAndStates() {
        let state = charger([
            "REP 1 BATT_DETECTED YES", "REP 1 BATT_ERROR 005",
            "REP 2 BATT_DETECTED YES", "REP 2 BATT_STATE HOT",
            "REP 3 BATT_DETECTED YES", "REP 3 BATT_STATE FULL",
            "REP 4 BATT_DETECTED YES", "REP 4 BATT_STATE READY_TO_STORE", "REP 4 BATT_CHARGE 050"
        ])
        XCTAssertEqual(state.bays[1]?.summary.text, "Check battery")
        XCTAssertEqual(state.bays[1]?.summary.tone, .bad)
        XCTAssertEqual(state.bays[2]?.summary.text, "Too hot to charge")
        XCTAssertEqual(state.bays[3]?.summary.text, "Full")
        XCTAssertEqual(state.bays[4]?.summary.text, "Ready to store · 50%")
        XCTAssertEqual(state.problemCount, 2)
        XCTAssertEqual(state.fullCount, 2)
    }

    func testChargerIgnoresNoise() {
        var state = ShureChargerState()
        XCTAssertFalse(ShureChargerParser.apply(line: "< REP ERR >", to: &state))
        XCTAssertFalse(ShureChargerParser.apply(line: "< REP 1 FLASH ON >", to: &state))
        XCTAssertTrue(state.bays.isEmpty)
    }

    func testChargersSummary() {
        let a = ShureChargerConfig(name: "A", host: "10.0.0.5")
        var full = ShureChargerState(connection: .connected)
        full.bays[1] = ShureChargerBay(index: 1, batteryPresent: true, state: "FULL")
        var offline = ShureChargerState()
        offline.connection = .offline("timed out")
        XCTAssertEqual(ShureChargersSummary(configs: [a], states: [a.id: full]).text, "1 full")
        let b = ShureChargerConfig(name: "B", host: "10.0.0.6")
        XCTAssertEqual(ShureChargersSummary(configs: [a, b], states: [a.id: full, b.id: offline]).text, "Charger offline")
    }

    // MARK: Frequency check

    private func freq(_ id: String, _ mhz: Double) -> WirelessFrequencyChannel {
        WirelessFrequencyChannel(id: id, name: id, location: "", kHz: Int((mhz * 1000).rounded()))
    }

    func testParsesFrequencyLabels() {
        XCTAssertEqual(WirelessFrequencyCheck.kHz(fromLabel: "554.125 MHz"), 554_125)
        XCTAssertEqual(WirelessFrequencyCheck.kHz(fromLabel: "554125"), 554_125)
        XCTAssertNil(WirelessFrequencyCheck.kHz(fromLabel: "—"))
        XCTAssertNil(WirelessFrequencyCheck.kHz(fromLabel: nil))
    }

    func testTooClose() {
        let conflicts = WirelessFrequencyCheck.conflicts([freq("A", 550.000), freq("B", 550.200), freq("C", 560.000)])
        XCTAssertEqual(conflicts.count, 1)
        XCTAssertEqual(conflicts.first?.kind, .tooClose(spacingKHz: 200))
        XCTAssertEqual(conflicts.first?.title, "A and B are 200 kHz apart")
    }

    func testThirdOrderIntermod() {
        // 2 × 550.000 − 551.000 = 549.000, right on C.
        let conflicts = WirelessFrequencyCheck.conflicts([freq("A", 550.000), freq("B", 551.000), freq("C", 549.050)])
        let imd = conflicts.filter { if case .intermod = $0.kind { return true } else { return false } }
        // Third-order hits come in pairs: if 2A − B lands on C, then 2A − C lands on B.
        XCTAssertEqual(imd.count, 2)
        let onC = imd.first { $0.victim.id == "C" }
        XCTAssertEqual(onC?.sources.map(\.id), ["A", "B"])
        XCTAssertEqual(onC?.detail, "2 × A (550.000 MHz) − B (551.000 MHz) = 549.000 MHz, next to C at 549.050 MHz.")
        XCTAssertEqual(imd.first { $0.victim.id == "B" }?.sources.map(\.id), ["A", "C"])
    }

    func testCleanPlanHasNoConflicts() {
        // Spaced so no 2·a − b lands within 100 kHz of another channel.
        let plan = [freq("A", 550.000), freq("B", 551.300), freq("C", 553.900), freq("D", 558.100)]
        XCTAssertEqual(WirelessFrequencyCheck.conflicts(plan), [])
    }

    func testSettingsChangeTheResult() {
        let plan = [freq("A", 550.000), freq("B", 550.200)]
        XCTAssertEqual(WirelessFrequencyCheck.conflicts(plan, minimumSpacingKHz: 150).count, 0)
        XCTAssertEqual(WirelessFrequencyCheck.conflicts(plan, minimumSpacingKHz: 250).count, 1)
    }

    // MARK: Sennheiser in the Overview

    func testSennheiserChannelMapping() {
        let device = UUID()
        var snapshot = SennheiserChannelSnapshot(id: "\(device)-1", deviceID: device, deviceName: "EW-DX", channelIndex: 1)
        snapshot.channelName = "  Choir 1 "
        snapshot.frequencyMHz = 554.125
        snapshot.rfLevel01 = 0.62
        snapshot.batteryPercent = 70
        snapshot.warnings = [.audioClip]

        let raw = ShureOverviewHub.sennheiserRawChannel(
            snapshot, deviceName: "EW-DX Rack", kind: .mic, userAssignedName: nil,
            connection: .connected, wasConnectedThisSession: true, now: Date()
        )
        XCTAssertEqual(raw.id, "sennheiser-\(device)-1")
        XCTAssertEqual(raw.displayName, "Choir 1")
        XCTAssertEqual(raw.frequency, "554.125 MHz")
        XCTAssertEqual(raw.rfBars, 3)
        XCTAssertEqual(raw.transmitterState, .on)
        XCTAssertTrue(raw.audioOverload)
        XCTAssertTrue(raw.isConnected)

        snapshot.batteryPercent = nil
        snapshot.rfLevel01 = 0
        let off = ShureOverviewHub.sennheiserRawChannel(
            snapshot, deviceName: "EW-DX Rack", kind: .mic, userAssignedName: nil,
            connection: .connected, wasConnectedThisSession: true, now: Date()
        )
        XCTAssertEqual(off.transmitterState, .off)

        let offline = ShureOverviewHub.sennheiserRawChannel(
            snapshot, deviceName: "EW-DX Rack", kind: .mic, userAssignedName: nil,
            connection: .error, wasConnectedThisSession: true, now: Date()
        )
        XCTAssertEqual(offline.transmitterState, .unknown)
        XCTAssertFalse(offline.isConnected)
    }

    func testOverviewShowsSennheiserOnlyWhenIncluded() {
        XCTAssertTrue(ShureOverviewModuleConfig.shows(kind: .shureWireless, includeSennheiser: false))
        XCTAssertFalse(ShureOverviewModuleConfig.shows(kind: .sennheiserWireless, includeSennheiser: false))
        XCTAssertTrue(ShureOverviewModuleConfig.shows(kind: .sennheiserWireless, includeSennheiser: true))
    }

    func testNewConfigFieldsDecodeFromOldDashboards() throws {
        let decoded = try JSONDecoder().decode(ShureOverviewModuleConfig.self, from: Data("{}".utf8))
        XCTAssertFalse(decoded.includeSennheiser)
        XCTAssertEqual(decoded.chargers, [])
        XCTAssertTrue(decoded.frequencyCheckEnabled)
        XCTAssertEqual(decoded.minimumChannelSpacingKHz, 350)

        var config = ShureOverviewModuleConfig()
        config.includeSennheiser = true
        config.chargers = [ShureChargerConfig(name: "Stage", host: "10.0.0.9")]
        config.minimumChannelSpacingKHz = 200
        let roundTrip = try JSONDecoder().decode(ShureOverviewModuleConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(roundTrip, config)
    }

    func testHistoryStateFromRawChannel() {
        let raw = ShureOverviewHub.sennheiserRawChannel(
            SennheiserChannelSnapshot(id: "x", deviceID: UUID(), deviceName: "R", channelIndex: 2, batteryPercent: 50),
            deviceName: "R", kind: .mic, userAssignedName: nil, connection: .connected,
            wasConnectedThisSession: true, now: Date()
        )
        let state = ShureOverviewHub.historyState(raw)
        XCTAssertEqual(state.transmitterOn, true)
        XCTAssertEqual(state.batteryPercent, 50)
        XCTAssertEqual(state.channelIndex, 2)
    }
}
