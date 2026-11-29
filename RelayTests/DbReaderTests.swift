import XCTest
@testable import Relay

@MainActor
final class DbReaderTests: XCTestCase {

    func testAveragedValuesRollingWindow() {
        // Samples 1 second apart, SPL values 10, 20, 30, 40, 50
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let samples = (0..<5).map { i in
            DbSample(
                id: UUID(),
                timestamp: now.addingTimeInterval(Double(i)),
                graphTimestamp: now.addingTimeInterval(Double(i)).timeIntervalSinceReferenceDate,
                spl: Double(i + 1) * 10,
                peak: 0,
                rawDbFS: 0,
                rawPeakDbFS: 0
            )
        }

        // 2-second window
        let averaged = DbReaderController.computeAveragedValues(samples: samples, windowSeconds: 2.0)

        XCTAssertEqual(averaged.count, 5)
        XCTAssertEqual(averaged[0], 10.0, accuracy: 0.001)   // only sample[0] = 10
        XCTAssertEqual(averaged[1], 15.0, accuracy: 0.001)   // [10,20]/2 = 15
        // samples are 1s apart; 2s window from sample[2] (t=1002) includes t>=1000: [10,20,30]
        XCTAssertEqual(averaged[2], 20.0, accuracy: 0.001)   // [10,20,30]/3 = 20
        // 2s window from sample[3] (t=1003) includes t>=1001: [20,30,40]
        XCTAssertEqual(averaged[3], 30.0, accuracy: 0.001)
        // 2s window from sample[4] (t=1004) includes t>=1002: [30,40,50]
        XCTAssertEqual(averaged[4], 40.0, accuracy: 0.001)
    }

    func testModelDecodesWithMissingNewFields() throws {
        // JSON from an older saved dashboard — no new fields
        let json = """
        {
          "isEnabled": true,
          "sourceKind": "microphone",
          "weighting": "a",
          "timeWeighting": "fast",
          "averagingEnabled": false,
          "averagingWindowSeconds": 60,
          "showMainValue": true,
          "showGraph": true,
          "graphHeight": 120,
          "graphLineMode": "rawSpl",
          "showGraphUnits": true,
          "publishHz": 10,
          "calibrationOffsetDb": 0,
          "isArmedByUser": false,
          "historyWindowSeconds": 30,
          "historyMaxSeconds": 600,
          "exportIncludeRawDbFS": true,
          "exportIncludePeak": true,
          "autoLogEnabled": false,
          "limitColorEnabled": false,
          "limitWarningDb": 90,
          "limitAlertDb": 100
        }
        """.data(using: .utf8)!

        let model = try JSONDecoder().decode(DbReaderModuleModel.self, from: json)
        XCTAssertEqual(model.showBarMeter, false)
        XCTAssertEqual(model.caUpperLimit, 12.0)
        XCTAssertEqual(model.caLowerLimit, 8.0)
        XCTAssertEqual(model.showsLimitText, true)
    }

    func testShowsLimitTextRoundTrips() throws {
        var model = DbReaderModuleModel()
        model.showsLimitText = false
        let data = try JSONEncoder().encode(model)
        let decoded = try JSONDecoder().decode(DbReaderModuleModel.self, from: data)
        XCTAssertEqual(decoded.showsLimitText, false)
    }

    private func payload(aFast: Double, at time: Date) -> SPLPayload {
        SPLPayload(
            aFast: aFast, aSlow: aFast, cFast: aFast, cSlow: aFast,
            zFast: aFast, zSlow: aFast, caFast: 0, caSlow: 0,
            rawDbFS: -30, rawPeakDbFS: -30,
            aInstantPower: 0, cInstantPower: 0, zInstantPower: 0,
            clippingWarning: false, headroomDb: 10, noiseFloorDbFS: -90,
            sampleRate: 48000, timestamp: time, isStale: false
        )
    }

    func testWindowMaxTracksLoudestLevelAndRestartsEachWindow() {
        var settings = DbReaderModuleModel()
        settings.averagingEnabled = true
        settings.averagingWindowSeconds = 2
        // Not armed, so the controller never opens the microphone.
        let controller = DbReaderController(moduleId: UUID(), tileId: UUID(), settings: settings)
        controller.setLiveMode(true)
        XCTAssertEqual(controller.formattedWindowPeak(isLive: true), "—")

        let start = Date(timeIntervalSinceReferenceDate: 1000)
        // Clearing lastPublishTime lets every payload count as a publish tick.
        for (offset, level) in [(0.0, 70.0), (0.5, 85.0), (1.0, 75.0)] {
            controller.lastPublishTime = 0
            controller.handleSPLPayload(payload(aFast: level, at: start.addingTimeInterval(offset)))
        }
        XCTAssertEqual(controller.formattedWindowPeak(isLive: true), "85.0")

        // Past the 2 s window: the next window starts from this reading.
        controller.lastPublishTime = 0
        controller.handleSPLPayload(payload(aFast: 72, at: start.addingTimeInterval(2.1)))
        XCTAssertEqual(controller.formattedWindowPeak(isLive: true), "72.0")

        controller.lastPublishTime = 0
        controller.handleSPLPayload(payload(aFast: 74, at: start.addingTimeInterval(2.5)))
        XCTAssertEqual(controller.formattedWindowPeak(isLive: true), "74.0")

        // Averaging off: no window, so no window Max.
        settings.averagingEnabled = false
        controller.updateSettings(settings)
        controller.lastPublishTime = 0
        controller.handleSPLPayload(payload(aFast: 90, at: start.addingTimeInterval(3)))
        XCTAssertEqual(controller.formattedWindowPeak(isLive: true), "—")
    }
}
