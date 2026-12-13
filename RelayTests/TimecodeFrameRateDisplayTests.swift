import XCTest
@testable import Relay

/// One name per frame rate everywhere (tiles, settings, MTC out), and the DAW reading MIDI
/// timecode through the same reader as the Timecode tile.
@MainActor
final class TimecodeFrameRateDisplayTests: XCTestCase {
    func testEveryRateHasOneName() {
        XCTAssertEqual(TimecodeRate.fps23976.displayName, "23.976 fps")
        XCTAssertEqual(TimecodeRate.fps24.displayName, "24 fps")
        XCTAssertEqual(TimecodeRate.fps25.displayName, "25 fps")
        XCTAssertEqual(TimecodeRate.fps2997NDF.displayName, "29.97 fps NDF")
        XCTAssertEqual(TimecodeRate.fps2997DF.displayName, "29.97 fps DF")
        XCTAssertEqual(TimecodeRate.fps30.displayName, "30 fps")
    }

    func testTimecodeTileCaption() {
        XCTAssertEqual(TimecodeReadoutCaption.text(rate: .fps2997DF, note: nil), "29.97 fps DF")
        XCTAssertEqual(TimecodeReadoutCaption.text(rate: .fps25, note: "Stopped"), "25 fps · Stopped")
        XCTAssertEqual(TimecodeReadoutCaption.text(rate: nil, note: "Freewheel"), "Freewheel")
        XCTAssertNil(TimecodeReadoutCaption.text(rate: nil, note: nil))
    }

    func testInspectorRowSaysWhatWasDetected() {
        XCTAssertEqual(TimecodeFrameRateRow.text(for: .fps2997DF), "29.97 fps DF · detected")
        XCTAssertEqual(TimecodeFrameRateRow.text(for: nil), "Waiting for timecode")
    }

    func testOldDAWFrameRateSettingStillDecodes() throws {
        let json = #"{"dawType":"proToolsHUI","frameRateSetting":"fps2997Drop","displayMode":"timecode","showDebugUI":true}"#
        let config = try JSONDecoder().decode(DAWTransportModuleConfiguration.self, from: Data(json.utf8))
        XCTAssertEqual(config.displayMode, .timecode)
        XCTAssertTrue(config.showDebugUI)
        let encoded = String(decoding: try JSONEncoder().encode(config), as: UTF8.self)
        XCTAssertFalse(encoded.contains("frameRateSetting"))
    }

    // MARK: - DAW counter on the shared MTC reader

    private func timecodeConfig() -> DAWTransportModuleConfiguration {
        var config = DAWTransportModuleConfiguration.default()
        config.displayMode = .timecode
        config.midiInputSourceID = 77
        return config
    }

    /// Feeds `seconds` of MTC quarter frames as MIDI source 77, ending 20 s from now so the run
    /// is still going when the model reads it, however slowly the loop runs on a busy machine.
    /// The model reads before the run starts, so it sees the position about 20 s before `frame`.
    private func play(_ router: TimecodeSourceRouter, rate: TimecodeRate, rateBits: Int, from frame: Int, seconds: Double,
                      endingInNs: Double = 20e9) {
        let frameNs = 1e9 / rate.framesPerSecond
        let quarterNs = frameNs / 4
        let pairs = Int(seconds * rate.framesPerSecond / 2)
        let endNs = Double(TimecodeHostClock.nowNs()) + endingInNs
        let startNs = endNs - Double(pairs) * 2 * frameNs
        for pair in 0..<pairs {
            // MTC counts frame numbers as written, so a drop-frame run skips labels.
            let tc = TimecodeMath.timecode(forFrame: frame + pair * 2, rate: rate)
            let values = [
                tc.frames & 0xF, tc.frames >> 4, tc.seconds & 0xF, tc.seconds >> 4,
                tc.minutes & 0xF, tc.minutes >> 4, tc.hours & 0xF, (tc.hours >> 4) | (rateBits << 1)
            ]
            for (piece, value) in values.enumerated() {
                let t = startNs + Double(pair) * 2 * frameNs + Double(piece) * quarterNs
                router.handle(bytes: [0xF1, UInt8(piece << 4 | value)], sourceID: 77, hostTimeNs: UInt64(t))
            }
        }
    }

    func testDAWCounterUsesDropFrameSeparatorAndNamesTheRate() {
        let router = TimecodeSourceRouter()
        // From about 01:01:00 at 29.97 DF (01:00:00;00 is frame 107_892), read about 20 s earlier.
        play(router, rate: .fps2997DF, rateBits: 2, from: 107_892 + 1_798, seconds: 1)
        let model = DAWTransportViewModel(configuration: timecodeConfig(), mtcStream: router, startsMIDI: false)

        XCTAssertEqual(model.frameRate, .fps2997DF)
        XCTAssertEqual(model.counterCaption, "29.97 fps DF")
        XCTAssertTrue(model.displayedTimecode.hasPrefix("01:00:"), model.displayedTimecode)
        XCTAssertTrue(model.displayedTimecode.contains(";"), "drop-frame uses ; like the Timecode tile: \(model.displayedTimecode)")
    }

    func testDAWCounterDetectsNonDrop2997FromTheSpeed() {
        let router = TimecodeSourceRouter()
        // MTC sends 29.97 non-drop with the 30 fps rate bits; the speed gives it away.
        play(router, rate: .fps2997NDF, rateBits: 3, from: 108_000, seconds: 4)
        let model = DAWTransportViewModel(configuration: timecodeConfig(), mtcStream: router, startsMIDI: false)

        XCTAssertEqual(model.frameRate, .fps2997NDF)
        XCTAssertEqual(model.counterCaption, "29.97 fps NDF")
        XCTAssertFalse(model.displayedTimecode.contains(";"))
    }

    func testDAWCounterSaysStoppedWhenMTCStops() {
        let router = TimecodeSourceRouter()
        // A run that ended a second ago: the transport stopped, it didn't go stale.
        play(router, rate: .fps2997DF, rateBits: 2, from: 107_892, seconds: 1, endingInNs: -1e9)
        let model = DAWTransportViewModel(configuration: timecodeConfig(), mtcStream: router, startsMIDI: false)

        XCTAssertEqual(model.connectionState, .paused)
        XCTAssertEqual(model.counterCaption, "29.97 fps DF · Stopped")
        XCTAssertTrue(model.displayedTimecode.hasPrefix("01:00:00;"), model.displayedTimecode)
    }

    func testDAWCounterShowsNoRateWhileShowingTheDAWDisplay() {
        let router = TimecodeSourceRouter()
        let model = DAWTransportViewModel(configuration: .default(), mtcStream: router, startsMIDI: false)
        XCTAssertNil(model.frameRate)
        XCTAssertNil(model.counterCaption)
    }
}
