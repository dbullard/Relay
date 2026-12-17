import XCTest
import Combine
@testable import Relay

final class ShureWirelessTelemetryTests: XCTestCase {

    func testCompactSampleFrameParsesRfAndAudioLevels() {
        let parsed = ShureSampleFrameTelemetryParser.parseCompactSamplePayload(
            from: "SAMPLE 1 ALL XX 034 000"
        )

        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.rfLevel, 34)
        XCTAssertEqual(parsed?.audioLevel, 0)
    }

    func testExtendedSampleFrameParsesRfAndAudioLevels() {
        let parsed = ShureSampleFrameTelemetryParser.parseCompactSamplePayload(
            from: "SAMPLE 1 ALL 255 000 005 033 XX 00 019 00 018"
        )

        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.rfLevel, 33)
        XCTAssertEqual(parsed?.audioLevel, 19)
    }

    // MARK: SLX-D (Shure SLX-D command-strings reference)

    func testSLXDSampleFrameParsesPeakRmsAndRssi() {
        // The reference's own example: < SAMPLE 1 ALL 102 102 086 >.
        let parsed = ShureSLXDProtocol.parseSample(from: "SAMPLE 1 ALL 102 090 086")

        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.audioPeakLevel ?? 0, 17.0, accuracy: 0.0001)
        XCTAssertEqual(parsed?.audioRmsLevel ?? 0, 15.0, accuracy: 0.0001)
        XCTAssertEqual(parsed?.rssiDbm ?? 0, -34.0, accuracy: 0.0001)
    }

    func testSLXDSampleFrameRejectsShortOrNonNumericPayloads() {
        XCTAssertNil(ShureSLXDProtocol.parseSample(from: "SAMPLE 1 ALL 102 090"))
        XCTAssertNil(ShureSLXDProtocol.parseSample(from: "SAMPLE 1 ALL XX 034 000"))
        XCTAssertNil(ShureSLXDProtocol.parseSample(from: "REP 1 ALL 102 090 086"))
    }

    func testSLXDMeterLevelClampsToTheDocumentedRange() {
        XCTAssertEqual(ShureSLXDProtocol.meterLevel(fromReported: 0), 0)
        XCTAssertEqual(ShureSLXDProtocol.meterLevel(fromReported: 120), 20)
        XCTAssertEqual(ShureSLXDProtocol.meterLevel(fromReported: 255), 20)
        XCTAssertEqual(ShureSLXDProtocol.meterLevel(fromReported: -5), 0)
    }

    // MARK: ULX-D / QLX-D audio level (Shure's ULX-D command-strings reference)

    func testULXDAudioLevelIsDbfsPlus50OnTheSharedMeterScale() {
        // 050 is 0 dBFS: the top of the meter, the same as SLX-D's 120.
        XCTAssertEqual(ShureULXDProtocol.meterLevel(fromReported: 50), 20)
        XCTAssertEqual(ShureULXDProtocol.meterLevel(fromReported: 50), ShureSLXDProtocol.meterLevel(fromReported: 120))
        // -20 dBFS lands where SLX-D's -20 dBFS does.
        XCTAssertEqual(ShureULXDProtocol.meterLevel(fromReported: 30), ShureSLXDProtocol.meterLevel(fromReported: 100), accuracy: 0.0001)
        // Silence (or no transmitter) stays at nothing.
        XCTAssertEqual(ShureULXDProtocol.meterLevel(fromReported: 0), 0)
        XCTAssertEqual(ShureULXDProtocol.meterLevel(fromReported: -3), 0)
        // The field is three digits wide; anything over full scale is full scale.
        XCTAssertEqual(ShureULXDProtocol.meterLevel(fromReported: 255), 20)
    }

    func testNormalULXDSpeechIsNotAClip() {
        // Found on campus 2026-12-17: Relay took 19.9 on the raw 0–50 field as a clip, which is
        // -30 dBFS, so ordinary speech set off Audio clip.
        for dbfs in [-40.0, -30, -20, -12, -7] {
            let level = ShureULXDProtocol.meterLevel(fromReported: dbfs + 50)
            XCTAssertFalse(ShureMicClipRule.isClipping(averageLevel: level), "\(dbfs) dBFS")
        }
    }

    func testULXDAverageNearFullScaleIsAClip() {
        for dbfs in [-6.0, -3, 0] {
            let level = ShureULXDProtocol.meterLevel(fromReported: dbfs + 50)
            XCTAssertTrue(ShureMicClipRule.isClipping(averageLevel: level), "\(dbfs) dBFS")
        }
    }

    func testClipRuleIgnoresMissingOrBadLevels() {
        XCTAssertFalse(ShureMicClipRule.isClipping(averageLevel: nil))
        XCTAssertFalse(ShureMicClipRule.isClipping(averageLevel: .nan))
        XCTAssertFalse(ShureMicClipRule.isClipping(averageLevel: 0))
    }

    func testSLXDTransmitterPresenceComesFromTxModel() {
        XCTAssertTrue(ShureSLXDProtocol.transmitterPresent(txModel: "SLXD2"))
        XCTAssertTrue(ShureSLXDProtocol.transmitterPresent(txModel: "SLXD1"))
        XCTAssertFalse(ShureSLXDProtocol.transmitterPresent(txModel: "UNKNOWN"))
        XCTAssertFalse(ShureSLXDProtocol.transmitterPresent(txModel: "unknown"))
        XCTAssertFalse(ShureSLXDProtocol.transmitterPresent(txModel: ""))
    }

    func testSLXDIsRecognisedFromNetworkModelOrModelIdentifier() {
        XCTAssertTrue(ShureSLXDProtocol.isSLXD(networkModel: .slxd4d, modelIdentifier: nil))
        XCTAssertTrue(ShureSLXDProtocol.isSLXD(networkModel: .slxd4, modelIdentifier: nil))
        XCTAssertTrue(ShureSLXDProtocol.isSLXD(networkModel: nil, modelIdentifier: "slxd4d"))
        XCTAssertFalse(ShureSLXDProtocol.isSLXD(networkModel: .ulxd4q, modelIdentifier: "ULXD4Q"))
        XCTAssertFalse(ShureSLXDProtocol.isSLXD(networkModel: nil, modelIdentifier: "AD4Q"))
    }

    func testSLXDQueriesOnlyKeysItsReferenceDocuments() {
        let documented: Set<String> = [
            "CHAN_NAME", "FREQUENCY", "AUDIO_GAIN", "METER_RATE", "RSSI",
            "AUDIO_LEVEL_PEAK", "AUDIO_LEVEL_RMS", "TX_MODEL", "TX_BATT_BARS", "TX_BATT_MINS"
        ]
        let commands = ShureSLXDProtocol.startupChannelCommands(channel: 2)
            + [ShureSLXDProtocol.presenceRefreshCommand(channel: 2)]
            + ShureSLXDProtocol.meterRefreshCommands(channel: 2)
            + ShureSLXDProtocol.batteryKeys.map { "GET 2 \($0)" }
        for command in commands {
            let parts = command.split(separator: " ")
            XCTAssertEqual(parts.first, "GET", command)
            XCTAssertEqual(parts.dropFirst().first, "2", command)
            XCTAssertTrue(documented.contains(String(parts[2])), "\(command) isn't in the SLX-D reference")
        }
        XCTAssertTrue(commands.contains("GET 2 TX_MODEL"))
    }

    // MARK: ULX-D (Shure ULX-D command-strings reference)

    func testULXDIsRecognisedFromNetworkModelOrModelIdentifier() {
        XCTAssertTrue(ShureULXDProtocol.isULXD(networkModel: .ulxd4q, modelIdentifier: nil))
        XCTAssertTrue(ShureULXDProtocol.isULXD(networkModel: .ulxd4d, modelIdentifier: nil))
        XCTAssertTrue(ShureULXDProtocol.isULXD(networkModel: .ulxd4, modelIdentifier: nil))
        XCTAssertTrue(ShureULXDProtocol.isULXD(networkModel: nil, modelIdentifier: "ulxd4q"))
        XCTAssertFalse(ShureULXDProtocol.isULXD(networkModel: .qlxd4, modelIdentifier: "QLXD4"))
        XCTAssertFalse(ShureULXDProtocol.isULXD(networkModel: nil, modelIdentifier: "QLXD4"))
        XCTAssertFalse(ShureULXDProtocol.isULXD(networkModel: .slxd4d, modelIdentifier: "SLXD4D"))
        XCTAssertFalse(ShureULXDProtocol.isULXD(networkModel: .ad4q, modelIdentifier: "AD4Q"))
        XCTAssertFalse(ShureULXDProtocol.isULXD(networkModel: .p10t, modelIdentifier: nil))
    }

    func testQLXDIsRecognisedFromNetworkModelOrModelIdentifier() {
        XCTAssertTrue(ShureULXDProtocol.isQLXD(networkModel: .qlxd4, modelIdentifier: nil))
        XCTAssertTrue(ShureULXDProtocol.isQLXD(networkModel: nil, modelIdentifier: "qlxd4"))
        XCTAssertFalse(ShureULXDProtocol.isQLXD(networkModel: .ulxd4, modelIdentifier: "ULXD4"))
        XCTAssertFalse(ShureULXDProtocol.isQLXD(networkModel: .ad4q, modelIdentifier: "AD4Q"))
    }

    func testULXDAndQLXDShareTheULXDKeySetAndNothingElseDoes() {
        for model: ShureNetworkModel in [.ulxd4, .ulxd4d, .ulxd4q, .qlxd4] {
            XCTAssertTrue(ShureULXDProtocol.usesULXDKeys(networkModel: model, modelIdentifier: nil), model.rawValue)
        }
        XCTAssertTrue(ShureULXDProtocol.usesULXDKeys(networkModel: nil, modelIdentifier: "QLXD4"))
        XCTAssertTrue(ShureULXDProtocol.usesULXDKeys(networkModel: nil, modelIdentifier: "ULXD4Q"))
        XCTAssertFalse(ShureULXDProtocol.usesULXDKeys(networkModel: .slxd4d, modelIdentifier: "SLXD4D"))
        XCTAssertFalse(ShureULXDProtocol.usesULXDKeys(networkModel: .ad4q, modelIdentifier: "AD4Q"))
        XCTAssertFalse(ShureULXDProtocol.usesULXDKeys(networkModel: .p10t, modelIdentifier: nil))
    }

    func testULXDKeySetHasOnlyKeysRealReceiversAnswer() {
        // Checked against real ULXD4/ULXD4Q (firmware 2.8.6, 2.9.0) and QLXD4 (2.7.1):
        // RF_TX_LVL, RSSI_LED_BITMAP and BATT_MINS all came back REP ERR.
        let rf = ShureULXDProtocol.rfKeys(usesULXDKeys: true)
        let battery = ShureULXDProtocol.batteryKeys(usesULXDKeys: true)
        XCTAssertFalse(rf.contains("RSSI_LED_BITMAP"))
        XCTAssertFalse(rf.contains("RF_TX_LVL"))
        XCTAssertFalse(battery.contains("BATT_MINS"))
        // Still asks for everything the cards draw from: presence (RF_ANTENNA),
        // RF level, and battery charge, bars and runtime.
        XCTAssertEqual(rf, ["RX_RF_LVL", "RF_ANTENNA"])
        XCTAssertEqual(battery, ["BATT_CHARGE", "BATT_BARS", "BATT_RUN_TIME"])
    }

    func testOtherNonAxientFamiliesKeepTheirQueries() {
        // PSM isn't checked against real hardware or a reference yet, so it's unchanged.
        XCTAssertEqual(
            ShureULXDProtocol.rfKeys(usesULXDKeys: false),
            ["RF_TX_LVL", "RX_RF_LVL", "RF_ANTENNA", "RSSI_LED_BITMAP"]
        )
        XCTAssertEqual(
            ShureULXDProtocol.batteryKeys(usesULXDKeys: false),
            ["BATT_CHARGE", "BATT_BARS", "BATT_MINS", "BATT_RUN_TIME"]
        )
    }

    // MARK: P10T (checked against real PSM1000 P10T transmitters)

    func testP10TIsRecognisedFromNetworkModelOrModelIdentifier() {
        XCTAssertTrue(ShureP10TProtocol.isP10T(networkModel: .p10t, modelIdentifier: nil))
        XCTAssertTrue(ShureP10TProtocol.isP10T(networkModel: nil, modelIdentifier: "p10t"))
        XCTAssertFalse(ShureP10TProtocol.isP10T(networkModel: .psm900, modelIdentifier: "PSM900"))
        XCTAssertFalse(ShureP10TProtocol.isP10T(networkModel: .ulxd4, modelIdentifier: "ULXD4"))
        XCTAssertFalse(ShureP10TProtocol.isP10T(networkModel: nil, modelIdentifier: nil))
    }

    func testP10TIsAskedOnlyForKeysItAnswers() {
        // Every key a real P10T answered with a REPORT.
        let answered: Set<String> = [
            "CHAN_NAME", "FREQUENCY", "GROUP_CHAN", "RF_TX_LVL", "RF_MUTE",
            "AUDIO_IN_LVL", "AUDIO_IN_LINE_LVL", "AUDIO_TX_MODE", "METER_RATE",
        ]
        let commands = ShureP10TProtocol.startupChannelCommands(channel: 2)
            + [ShureP10TProtocol.presenceRefreshCommand(channel: 2)]
            + ShureP10TProtocol.mediumRefreshCommands(channel: 2)
        for command in commands {
            let parts = command.split(separator: " ")
            XCTAssertEqual(parts.count, 3, command)
            XCTAssertEqual(parts.first, "GET", command)
            XCTAssertEqual(parts.dropFirst().first, "2", command)
            XCTAssertTrue(answered.contains(String(parts[2])), "a P10T ignores \(command)")
        }
        // Receiver keys it ignored must not be sent.
        for ignored in ["RF_ANTENNA", "RX_RF_LVL", "RSSI_LED_BITMAP", "AUDIO_LVL", "BATT_CHARGE", "AUDIO_MUTE"] {
            XCTAssertFalse(commands.contains { $0.hasSuffix(" \(ignored)") }, ignored)
        }
    }

    func testP10TPresenceComesFromRFMute() {
        XCTAssertEqual(ShureP10TProtocol.presenceRefreshCommand(channel: 1), "GET 1 RF_MUTE")
        XCTAssertEqual(ShureP10TProtocol.transmitterPresent(rfMute: "0"), true)
        XCTAssertEqual(ShureP10TProtocol.transmitterPresent(rfMute: "1"), false)
        XCTAssertEqual(ShureP10TProtocol.transmitterPresent(rfMute: "off"), true)
        XCTAssertEqual(ShureP10TProtocol.transmitterPresent(rfMute: "ON"), false)
        XCTAssertNil(ShureP10TProtocol.transmitterPresent(rfMute: "UNKNOWN"))
    }

    func testP10TOnAirStateIsUnknownWithoutAFreshRFMuteAnswer() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        let fresh = now.addingTimeInterval(-2)
        let stale = now.addingTimeInterval(-(ShureP10TProtocol.rfMuteStaleAfter + 1))

        XCTAssertEqual(ShureP10TProtocol.transmitterState(onAir: true, lastUpdated: fresh, now: now), .on)
        XCTAssertEqual(ShureP10TProtocol.transmitterState(onAir: false, lastUpdated: fresh, now: now), .off)
        // No answer yet, or one that has gone stale, never reads as "RF muted".
        XCTAssertEqual(ShureP10TProtocol.transmitterState(onAir: nil, lastUpdated: nil, now: now), .unknown)
        XCTAssertEqual(ShureP10TProtocol.transmitterState(onAir: true, lastUpdated: nil, now: now), .unknown)
        XCTAssertEqual(ShureP10TProtocol.transmitterState(onAir: false, lastUpdated: stale, now: now), .unknown)
        XCTAssertEqual(ShureP10TProtocol.transmitterState(onAir: true, lastUpdated: stale, now: now), .unknown)
    }

    func testAxientSampleFrameUsesMeterFieldsInsteadOfTrailingRssiBytes() {
        let parsed = ShureAxientSampleFrameTelemetryParser.parse(
            from: "SAMPLE 2 ALL 255 003 005 033 XX 00 016 00 021"
        )

        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.channelQuality, 255)
        XCTAssertEqual(parsed?.audioBitmap, 3)
        XCTAssertEqual(parsed?.audioPeakLevel, 5)
        XCTAssertEqual(parsed?.audioRmsLevel, 33)
    }

    func testAxientSampleFrameParsesZeroBitmapWithoutTreatingRssiAsAudio() {
        let parsed = ShureAxientSampleFrameTelemetryParser.parse(
            from: "SAMPLE 2 ALL 255 000 005 033 XX 00 016 00 021"
        )

        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.audioBitmap, 0)
        XCTAssertEqual(parsed?.audioRmsLevel, 33)
    }

    func testRecentFalsePresenceWinsOverOlderTruePresence() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let resolved = ShureReceiverPresenceResolver.resolveNonAxientState(
            rfBarCount: 3,
            recentFalseAt: now.addingTimeInterval(-0.2),
            recentTrueAt: now.addingTimeInterval(-0.1),
            rfUpdatedRecently: true
        )

        XCTAssertEqual(resolved, .off)
    }

    func testRecentTruePresenceStillResolvesOnWithoutFalseEvidence() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let resolved = ShureReceiverPresenceResolver.resolveNonAxientState(
            rfBarCount: 3,
            recentFalseAt: nil,
            recentTrueAt: now.addingTimeInterval(-0.1),
            rfUpdatedRecently: true
        )

        XCTAssertEqual(resolved, .on)
    }

    func testAxientZeroBitmapClearsStoredMeterLevel() {
        // The receiver's own LED bitmap saying "no audio" should actively
        // zero the meter, not just leave a stale nonzero reading in place.
        let disposition = ShureAxientAudioDispositionResolver.resolve(
            keyUpper: "AUDIO_LED_BITMAP",
            level: 0,
            shouldAccept: true,
            bitmapAllowsLevel: false
        )

        XCTAssertEqual(disposition.acceptedLevel, 0)
        XCTAssertTrue(disposition.shouldClearStoredLevel)
    }

    func testAxientRmsIsBlockedWhenBitmapBlocksSignal() {
        // Real AD4Q hardware reports a nonzero RMS noise floor even on a
        // channel with no transmitter present; AUDIO_LED_BITMAP is the
        // receiver's own gate on whether that numeric reading is real, so
        // RMS must defer to it rather than being accepted regardless.
        let disposition = ShureAxientAudioDispositionResolver.resolve(
            keyUpper: "AUDIO_LEVEL_RMS",
            level: 5.5,
            shouldAccept: true,
            bitmapAllowsLevel: false
        )

        XCTAssertNil(disposition.acceptedLevel)
        XCTAssertTrue(disposition.shouldClearStoredLevel)
    }

    func testAxientRmsStaysBlockedWhileBitmapZero() {
        let disposition = ShureAxientAudioDispositionResolver.resolve(
            keyUpper: "AUDIO_LEVEL_RMS",
            level: 12.7,
            shouldAccept: true,
            bitmapAllowsLevel: false
        )

        XCTAssertNil(disposition.acceptedLevel)
        XCTAssertTrue(disposition.shouldClearStoredLevel)
    }

    func testAxientRmsIsAcceptedWhenBitmapAllowsSignal() {
        let disposition = ShureAxientAudioDispositionResolver.resolve(
            keyUpper: "AUDIO_LEVEL_RMS",
            level: 12.7,
            shouldAccept: true,
            bitmapAllowsLevel: true
        )

        XCTAssertEqual(disposition.acceptedLevel, 12.7)
        XCTAssertFalse(disposition.shouldClearStoredLevel)
    }

    func testSilenceWatchdogFlagsConnectionWithNoTrafficSinceReady() {
        let readyAt = Date(timeIntervalSinceReferenceDate: 10_000)
        XCTAssertFalse(ShureConnectionSilenceWatchdog.isSilent(
            connectionReadyAt: readyAt, lastHeardAt: nil, now: readyAt.addingTimeInterval(10)))
        XCTAssertTrue(ShureConnectionSilenceWatchdog.isSilent(
            connectionReadyAt: readyAt, lastHeardAt: nil, now: readyAt.addingTimeInterval(16)))
    }

    func testSilenceWatchdogMeasuresFromLastFrameAfterTrafficStops() {
        let readyAt = Date(timeIntervalSinceReferenceDate: 10_000)
        let lastHeard = readyAt.addingTimeInterval(60)
        XCTAssertFalse(ShureConnectionSilenceWatchdog.isSilent(
            connectionReadyAt: readyAt, lastHeardAt: lastHeard, now: lastHeard.addingTimeInterval(10)))
        XCTAssertTrue(ShureConnectionSilenceWatchdog.isSilent(
            connectionReadyAt: readyAt, lastHeardAt: lastHeard, now: lastHeard.addingTimeInterval(16)))
    }

    func testSilenceWatchdogIgnoresStaleHeardTimeFromPreviousConnection() {
        let readyAt = Date(timeIntervalSinceReferenceDate: 10_000)
        let oldHeard = readyAt.addingTimeInterval(-300)
        XCTAssertFalse(ShureConnectionSilenceWatchdog.isSilent(
            connectionReadyAt: readyAt, lastHeardAt: oldHeard, now: readyAt.addingTimeInterval(5)))
    }

    func testAxientRecentPositiveEvidenceWinsOverBriefFalseFrames() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let resolved = ShureAxientPresenceResolver.resolve(
            recentPositiveEvidenceAt: now.addingTimeInterval(-4),
            recentNegativeEvidenceAt: now.addingTimeInterval(-0.2),
            now: now
        )

        XCTAssertEqual(resolved, .on)
    }

    func testAxientFallsOffWhenPositiveEvidenceExpires() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let resolved = ShureAxientPresenceResolver.resolve(
            recentPositiveEvidenceAt: now.addingTimeInterval(-20),
            recentNegativeEvidenceAt: now.addingTimeInterval(-0.2),
            now: now
        )

        XCTAssertEqual(resolved, .off)
    }

    func testAxientSustainedNegativeEvidenceOverridesInProgressPositiveHold() {
        // Reconstructed from a real customer field log: last positive
        // TX_DEVICE_ID reply 1s before the mic was powered off, then
        // continuous negative evidence (empty TX_DEVICE_ID, CHAN_QUALITY
        // 255) every second after. Positive evidence's 12s hold was still
        // in progress the whole time, resolving .on throughout, while RF
        // had already collapsed to 0 -- Overview showed "Critical" instead
        // of "Off" for most of that window.
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let resolved = ShureAxientPresenceResolver.resolve(
            recentPositiveEvidenceAt: now.addingTimeInterval(-3.5),
            recentNegativeEvidenceAt: now.addingTimeInterval(-0.2),
            negativeEvidenceStreakStartAt: now.addingTimeInterval(-2.5),
            now: now
        )

        XCTAssertEqual(resolved, .off)
    }

    func testAxientBriefNegativeStreakStillDoesNotOverridePositiveHold() {
        // Same shape as the sustained case, but the negative streak just
        // started (0.3s old) -- still within the "could be a blip" window,
        // shouldn't flip yet.
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let resolved = ShureAxientPresenceResolver.resolve(
            recentPositiveEvidenceAt: now.addingTimeInterval(-3.5),
            recentNegativeEvidenceAt: now.addingTimeInterval(-0.2),
            negativeEvidenceStreakStartAt: now.addingTimeInterval(-0.3),
            now: now
        )

        XCTAssertEqual(resolved, .on)
    }

    func testAxientSustainedNegativeStreakButStaleLatestSampleDoesNotOverride() {
        // The streak started long enough ago, but the most recent negative
        // sample itself is stale (past the 1.5s freshness window) -- e.g.
        // positive evidence came back moments ago and just hasn't cleared
        // the streak-start bookkeeping yet. Freshness of the latest sample
        // still gates the override.
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let resolved = ShureAxientPresenceResolver.resolve(
            recentPositiveEvidenceAt: now.addingTimeInterval(-3.5),
            recentNegativeEvidenceAt: now.addingTimeInterval(-3.0),
            negativeEvidenceStreakStartAt: now.addingTimeInterval(-5.0),
            now: now
        )

        XCTAssertEqual(resolved, .on)
    }

    func testRfBarHoldAcceptsRiseImmediately() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let previous = ShureAxientRfBarHoldState(acceptedValue: 2, candidateValue: nil, candidateSince: nil)
        let resolved = ShureAxientRfBarHoldResolver.resolve(rawBars: 4, previousState: previous, now: now)

        XCTAssertEqual(resolved.acceptedValue, 4)
        XCTAssertNil(resolved.candidateValue)
    }

    func testRfBarHoldWithholdsDropUntilItPersists() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let previous = ShureAxientRfBarHoldState(acceptedValue: 4, candidateValue: nil, candidateSince: nil)

        // First low sample: candidate opens, but the accepted (displayed)
        // value must not drop yet.
        let firstDrop = ShureAxientRfBarHoldResolver.resolve(rawBars: 1, previousState: previous, now: now)
        XCTAssertEqual(firstDrop.acceptedValue, 4)
        XCTAssertEqual(firstDrop.candidateValue, 1)

        // Same low sample again, but still within the hold window.
        let stillHolding = ShureAxientRfBarHoldResolver.resolve(
            rawBars: 1,
            previousState: firstDrop,
            now: now.addingTimeInterval(0.5)
        )
        XCTAssertEqual(stillHolding.acceptedValue, 4)

        // Same low sample, now past the hold window -- the drop is accepted.
        let afterHold = ShureAxientRfBarHoldResolver.resolve(
            rawBars: 1,
            previousState: firstDrop,
            now: now.addingTimeInterval(1.6)
        )
        XCTAssertEqual(afterHold.acceptedValue, 1)
        XCTAssertNil(afterHold.candidateValue)
    }

    func testRfBarHoldResetsCandidateWhenDropValueChanges() {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let previous = ShureAxientRfBarHoldState(acceptedValue: 4, candidateValue: 1, candidateSince: now)

        // A different (still-lower) candidate value restarts the hold clock
        // rather than accumulating time toward the old candidate's window.
        let resolved = ShureAxientRfBarHoldResolver.resolve(
            rawBars: 2,
            previousState: previous,
            now: now.addingTimeInterval(1.4)
        )

        XCTAssertEqual(resolved.acceptedValue, 4)
        XCTAssertEqual(resolved.candidateValue, 2)
    }

    // The following bit patterns are taken directly from Shure's Axient
    // Digital and ANX4 command-string references (identical wording in
    // both): "00 = b000000 = All LEDs off ... 31 = b011111 = LEDs 1-5 ON
    // ... 32 = b100000 = LED6 ON (top, OL, all others OFF) ... 63 =
    // b111111 = All LEDs on". These prove the parsing matches the
    // documented spec even without hardware capable of triggering a real
    // overload condition.

    func testRssiLedBitmapDecodesAllOff() {
        let decoded = ShureRssiLedBitmapDecoder.decode(0)
        XCTAssertEqual(decoded, ShureRssiLedBitmapDecoded(bars: 0, isOverload: false))
    }

    func testRssiLedBitmapDecodesLaddersOneThroughFiveWithoutOverload() {
        // 1 = b000001, 3 = b000011, 7 = b000111, 15 = b001111, 31 = b011111
        let raws = [1, 3, 7, 15, 31]
        let expectedBars = [1, 2, 3, 4, 5]
        for (raw, expected) in zip(raws, expectedBars) {
            let decoded = ShureRssiLedBitmapDecoder.decode(raw)
            XCTAssertEqual(decoded.bars, expected, "raw=\(raw)")
            XCTAssertFalse(decoded.isOverload, "raw=\(raw)")
        }
    }

    func testRssiLedBitmapDecodesOverloadAloneWithLaddersOff() {
        // 32 = b100000 = LED6 ON (top, OL), all others OFF -- confirms
        // overload is an independent flag, not just "6 bars."
        let decoded = ShureRssiLedBitmapDecoder.decode(32)
        XCTAssertEqual(decoded, ShureRssiLedBitmapDecoded(bars: 0, isOverload: true))
    }

    func testRssiLedBitmapDecodesAllOnIncludingOverload() {
        let decoded = ShureRssiLedBitmapDecoder.decode(63)
        XCTAssertEqual(decoded, ShureRssiLedBitmapDecoded(bars: 5, isOverload: true))
    }

    func testRssiLedBitmapIgnoresBitsAboveTheDocumentedSixBitRegister() {
        // Real device replies never set bits beyond 5, but the decoder
        // should not treat stray high bits as anything meaningful.
        let decoded = ShureRssiLedBitmapDecoder.decode(0xFF)
        XCTAssertEqual(decoded, ShureRssiLedBitmapDecoded(bars: 5, isOverload: true))
    }

    func testMicAudioBucketMapsFullScaleToAllLevelSegments() {
        let bucket = ShureOverviewAudioBucket.bucket(level: 20, isMuted: false, kind: .mic)
        XCTAssertEqual(bucket, ShureOverviewAudioBucket.levelSegmentCount)
        XCTAssertEqual(ShureOverviewAudioBucket.segmentCount, 10)
    }

    func testMicAudioBucketIsZeroAtOrBelowFloor() {
        // 10 on the 0-20 scale is -60 dBFS for Axient: the meter floor.
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: 10, isMuted: false, kind: .mic), 0)
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: 3, isMuted: false, kind: .mic), 0)
    }

    func testMicAudioBucketMapsMidpointOfWindowToHalfTheSegments() {
        // 15 = -30 dBFS, halfway through the -60..0 window (9 * 0.5 rounds to 5).
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: 15, isMuted: false, kind: .mic), 5)
    }

    func testMicAudioBucketIsZeroWhenMuted() {
        let bucket = ShureOverviewAudioBucket.bucket(level: 18, isMuted: true, kind: .mic)
        XCTAssertEqual(bucket, 0)
    }

    func testMicAudioBucketIsZeroForNilOrNonPositiveLevel() {
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: nil, isMuted: false, kind: .mic), 0)
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: 0, isMuted: false, kind: .mic), 0)
    }

    func testIemAudioBucketLogScalesAcrossWideRange() {
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: 100, isMuted: false, kind: .iem), 0)
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: 10_000, isMuted: false, kind: .iem), 5)
        XCTAssertEqual(ShureOverviewAudioBucket.bucket(level: 1_000_000, isMuted: false, kind: .iem), ShureOverviewAudioBucket.levelSegmentCount)
    }

    func testOverviewMeterRateSignalLightTiersScaleWithChannelCount() {
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 1, mode: .signalLight), 300)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 8, mode: .signalLight), 300)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 9, mode: .signalLight), 600)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 16, mode: .signalLight), 600)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 17, mode: .signalLight), 900)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 24, mode: .signalLight), 900)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 25, mode: .signalLight), 1200)
    }

    func testOverviewMeterRateOffModeMatchesSignalLightTiers() {
        XCTAssertEqual(
            ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 12, mode: .off),
            ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 12, mode: .signalLight)
        )
    }

    func testOverviewMeterRateMeterTiersScaleWithChannelCountAndStayUnderOneSecond() {
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 1, mode: .meter), 100)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 8, mode: .meter), 100)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 9, mode: .meter), 200)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 16, mode: .meter), 200)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 17, mode: .meter), 350)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 24, mode: .meter), 350)
        XCTAssertEqual(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 25, mode: .meter), 500)
        XCTAssertLessThan(ShureOverviewRateTier.meterRateMilliseconds(forTotalChannelCount: 1000, mode: .meter), 1000)
    }

    func testOverviewPollingIntervalSignalLightTiersScaleWithChannelCount() {
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 8, mode: .signalLight), 0.4)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 9, mode: .signalLight), 0.6)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 16, mode: .signalLight), 0.6)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 17, mode: .signalLight), 0.9)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 24, mode: .signalLight), 0.9)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 25, mode: .signalLight), 1.2)
    }

    func testOverviewPollingIntervalMeterTiersScaleWithChannelCount() {
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 8, mode: .meter), 0.15)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 9, mode: .meter), 0.3)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 16, mode: .meter), 0.3)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 17, mode: .meter), 0.45)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 24, mode: .meter), 0.45)
        XCTAssertEqual(ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: 25, mode: .meter), 0.6)
    }

    @MainActor
    func testSnapshotPublishIntervalPrioritizesChannelDetailConsumer() {
        let service = ShureWirelessService(deviceID: nil)
        service.setOverviewPollingInterval(1.0)
        service.setLiveModeEnabled(true)

        let overviewConsumer = UUID()
        service.setOverviewConsumerVisible(overviewConsumer, visible: true)
        XCTAssertEqual(service.snapshotPublishInterval(), 1.0)

        let channelConsumer = UUID()
        service.setChannelConsumer(channelConsumer, channelIndex: 1)
        XCTAssertEqual(service.snapshotPublishInterval(), 0.15)

        service.setChannelConsumer(channelConsumer, channelIndex: nil)
        XCTAssertEqual(service.snapshotPublishInterval(), 1.0)
    }

    @MainActor
    func testSnapshotPublishIntervalUsesOverviewPollingIntervalWhenNoChannelConsumer() {
        let service = ShureWirelessService(deviceID: nil)
        service.setLiveModeEnabled(true)
        service.setOverviewPollingInterval(0.75)

        let overviewConsumer = UUID()
        service.setOverviewConsumerVisible(overviewConsumer, visible: true)
        XCTAssertEqual(service.snapshotPublishInterval(), 0.75)
    }

    @MainActor
    func testEffectiveMeterRateFavorsChannelDetailConsumer() {
        let service = ShureWirelessService(deviceID: nil)
        service.setOverviewMeterRateMilliseconds(750)
        XCTAssertEqual(service.effectiveMeterRateMilliseconds(), 750)

        let channelConsumer = UUID()
        service.setChannelConsumer(channelConsumer, channelIndex: 1)
        XCTAssertEqual(service.effectiveMeterRateMilliseconds(), 100)

        service.setChannelConsumer(channelConsumer, channelIndex: nil)
        XCTAssertEqual(service.effectiveMeterRateMilliseconds(), 750)
    }

    @MainActor
    func testEffectiveMeterRateDefaultsTo100MillisecondsBeforeOverviewSetsRate() {
        let service = ShureWirelessService(deviceID: nil)
        XCTAssertEqual(service.effectiveMeterRateMilliseconds(), 100)
    }

    @MainActor
    func testOverviewHubIsSharedSingleton() {
        let first = ShureOverviewHub.shared
        let second = ShureOverviewHub.shared
        XCTAssertTrue(first === second)
        XCTAssertNotNil(first.rawChannels)
    }

    @MainActor
    func testOverviewHubThrottlesRapidRecomputeRequests() async throws {
        let hub = ShureOverviewHub.shared

        // `ExternalDevicesStore` in this test host is backed by real,
        // persisted app data rather than a hermetic fixture, so the Hub's
        // actual throttle interval depends on however many real Shure
        // channels happen to be configured locally (confirmed empirically
        // in this environment: enough real channels to sit in the top,
        // worst-case tier already). The Hub also runs its own 3-second
        // stale-sweep timer that calls `requestRecompute()` on its own,
        // independent of anything this test does, and other tests in this
        // suite that also touch `ShureOverviewHub.shared` can leave the
        // throttle pipeline in a not-quite-idle state depending on test
        // execution order (which Xcode does not guarantee).
        //
        // Given those two sources of nondeterminism, this can't reliably
        // pin down whether Combine's `throttle` forwards our burst via its
        // leading edge (near-instant) or its trailing edge (up to a full
        // `worstCaseInterval` later) — both are legitimate, observed
        // behavior here. So: drain with a single sleep past the worst-case
        // tier's interval to flush any pending emission left by an earlier
        // test, then wait that same worst-case interval again after the
        // burst (long enough to observe the update on either edge), and
        // assert that the 5 rapid calls collapsed to a small handful of
        // updates rather than passing straight through uncoalesced — up to
        // 2 rather than exactly 1, since the wait is also long enough to
        // occasionally pick up one incidental stale-sweep tick.
        let worstCaseInterval = ShureOverviewRateTier.overviewPollingInterval(forTotalChannelCount: .max, mode: .off)
        let settleNanoseconds = UInt64((worstCaseInterval + 0.3) * 1_000_000_000)

        hub.requestRecompute()
        try await Task.sleep(nanoseconds: settleNanoseconds)

        var updateCount = 0
        let token = hub.$lastUpdated
            .dropFirst() // ignore the value already published by init
            .sink { _ in updateCount += 1 }

        // Simulate several rapid telemetry updates within one throttle window.
        for _ in 0..<5 {
            hub.requestRecompute()
        }

        try await Task.sleep(nanoseconds: settleNanoseconds)
        token.cancel()

        XCTAssertGreaterThanOrEqual(updateCount, 1)
        XCTAssertLessThanOrEqual(updateCount, 2, "5 rapid recompute requests should coalesce, not pass straight through")
    }

    @MainActor
    func testOverviewHubInstanceLifecycleTracksLiveState() {
        let hub = ShureOverviewHub.shared
        let instanceA = UUID()
        let instanceB = UUID()

        hub.registerInstance(instanceA)
        hub.registerInstance(instanceB)

        hub.setInstanceLiveMode(instanceA, enabled: true)
        XCTAssertTrue(hub.isHubLive)

        hub.setInstanceLiveMode(instanceA, enabled: false)
        XCTAssertFalse(hub.isHubLive)

        hub.setInstanceLiveMode(instanceB, enabled: true)
        XCTAssertTrue(hub.isHubLive)

        hub.unregisterInstance(instanceB)
        XCTAssertFalse(hub.isHubLive)

        hub.unregisterInstance(instanceA)
    }

    @MainActor
    func testOverviewViewModelStartsEmptyAndTracksHubUpdates() {
        let viewModel = ShureOverviewViewModel(hub: ShureOverviewHub.shared)
        viewModel.updateConfig(.default())

        // With the default config (all Shure devices, nothing hidden), the
        // view model should mirror every channel the hub currently knows
        // about — whether that's none (a clean environment) or some (real
        // devices configured in this environment's persisted store).
        XCTAssertEqual(viewModel.channels.count, ShureOverviewHub.shared.rawChannels.count)
        XCTAssertEqual(viewModel.lastUpdated, ShureOverviewHub.shared.lastUpdated)
    }

    func testTelemetrySnapshotHasSameContentIgnoresNothingForIsReconnecting() {
        let base = ShureTelemetryDeviceSnapshot(
            deviceID: nil,
            deviceName: "Test",
            isConnected: false,
            isReconnecting: false,
            lastHeardAt: nil,
            updatedAt: Date(),
            channels: [],
            diagnostics: .empty
        )
        let reconnecting = ShureTelemetryDeviceSnapshot(
            deviceID: nil,
            deviceName: "Test",
            isConnected: false,
            isReconnecting: true,
            lastHeardAt: nil,
            updatedAt: Date(),
            channels: [],
            diagnostics: .empty
        )

        XCTAssertFalse(base.hasSameContent(as: reconnecting))
    }
}
