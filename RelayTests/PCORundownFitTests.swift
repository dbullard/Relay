import XCTest
@testable import Relay

/// How the rundown consolidates to fit narrow tiles.
@MainActor
final class PCORundownFitTests: XCTestCase {
    /// Two services, Leader, Key, Type and Length: the columns a new rundown tile shows
    /// with leaders on. Narrowest widths come from `PCORundownColumnWidthKey.minWidth`.
    private func defaultColumns(
        trailing: [PCORundownColumnWidthKey] = [.leader, .key, .type, .length],
        serviceTimes: Int = 2
    ) -> PCORundownFit.Columns {
        PCORundownFit.Columns(
            serviceTimeCount: serviceTimes,
            trailing: trailing,
            minWidths: Dictionary(uniqueKeysWithValues: PCORundownColumnWidthKey.allCases.map { ($0, $0.minWidth) }),
            compactLeaderWidth: 30,
            dotColumnWidth: 25,
            indentWidth: 30,
            gapWidth: 10
        )
    }

    // MARK: - Steps by width

    func testWideTileKeepsEveryColumn() {
        // 40 indent + 2 × 66 times + 160 item + 10 + 90 leader + 50 key + 64 type + 60 length.
        XCTAssertEqual(PCORundownFit.full.requiredWidth(for: defaultColumns()), 606)
        XCTAssertEqual(PCORundownFit.fitting(defaultColumns(), in: 606).step, .full)
        XCTAssertEqual(PCORundownFit.fitting(defaultColumns(), in: 1200).step, .full)
    }

    func testStepsTakenAsTheTileNarrows() {
        let columns = defaultColumns()
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 600).step, .hideType)
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 500).step, .compactLeader)
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 470).step, .extraTimesAsDots)
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 400).step, .stackKeyLength)
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 320).step, .dropIndent)
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 280).step, .dropExtraTimes)
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 250).step, .stackStartTime)
    }

    func testTooNarrowForAnythingUsesTheLastStep() {
        XCTAssertEqual(PCORundownFit.fitting(defaultColumns(), in: 50).step, .stackStartTime)
    }

    func testUnmeasuredWidthKeepsEveryColumn() {
        XCTAssertEqual(PCORundownFit.fitting(defaultColumns(), in: 0), .full)
    }

    func testRoundingSlackDoesNotFlipAStep() {
        XCTAssertEqual(PCORundownFit.fitting(defaultColumns(), in: 605.6).step, .full)
    }

    func testEachStepIsNoWiderThanTheOneBefore() {
        let columns = defaultColumns(trailing: [.leader, .key, .type, .length, .arrangement, .bpm, .ccli, .sequence, .notes, .myNotes], serviceTimes: 3)
        var previous = CGFloat.infinity
        for step in PCORundownFitStep.allCases {
            let width = PCORundownFit(step: step).requiredWidth(for: columns)
            XCTAssertLessThanOrEqual(width, previous, "\(step)")
            previous = width
        }
    }

    func testFewColumnsNeverConsolidate() {
        // Item only, no service times: nothing to take away.
        let columns = defaultColumns(trailing: [], serviceTimes: 0)
        XCTAssertEqual(PCORundownFit.fitting(columns, in: 200).step, .full)
    }

    // MARK: - What each step keeps

    func testColumnsKeptByStep() {
        let compact = PCORundownFit(step: .compactLeader)
        XCTAssertFalse(compact.keepsColumn(.type))
        XCTAssertFalse(compact.keepsColumn(.ccli))
        XCTAssertTrue(compact.keepsColumn(.key))
        XCTAssertTrue(compact.keepsColumn(.notes))
        XCTAssertTrue(compact.compactsLeader)
        XCTAssertFalse(compact.showsExtraTimesAsDots)

        let stacked = PCORundownFit(step: .stackDetails)
        XCTAssertFalse(stacked.keepsColumn(.arrangement))
        XCTAssertFalse(stacked.keepsColumn(.notes))
        XCTAssertTrue(stacked.keepsColumn(.length))
        XCTAssertTrue(stacked.keepsColumn(.myNotes))

        let last = PCORundownFit(step: .stackStartTime)
        for column in [PCORundownColumnWidthKey.key, .type, .length, .arrangement, .bpm, .ccli, .sequence, .notes, .myNotes] {
            XCTAssertFalse(last.keepsColumn(column), "\(column)")
        }
        XCTAssertTrue(last.keepsColumn(.leader))
        XCTAssertTrue(last.keepsColumn(.item))

        XCTAssertTrue(PCORundownFit.full.keepsColumn(.type))
        XCTAssertFalse(PCORundownFit.full.compactsLeader)
    }

    func testServiceTimeColumnsByStep() {
        let columns = defaultColumns(serviceTimes: 3)
        XCTAssertEqual(PCORundownFit(step: .stackMyNotes).serviceTimeColumnCount(of: columns), 1)
        XCTAssertEqual(PCORundownFit(step: .dropIndent).serviceTimeColumnCount(of: columns), 3)
        XCTAssertEqual(PCORundownFit(step: .stackStartTime).serviceTimeColumnCount(of: columns), 0)
        XCTAssertEqual(PCORundownFit(step: .dropExtraTimes).serviceTimeColumnCount(of: defaultColumns(serviceTimes: 0)), 0)
    }

    func testCompactServiceTimeLabel() {
        XCTAssertEqual(PCORundownFit.compactServiceTimeLabel("10:30 AM"), "10:30")
        XCTAssertEqual(PCORundownFit.compactServiceTimeLabel("9:00PM"), "9:00")
        XCTAssertEqual(PCORundownFit.compactServiceTimeLabel("11 am"), "11")
        XCTAssertEqual(PCORundownFit.compactServiceTimeLabel("Sunday"), "Sunday")
        XCTAssertEqual(PCORundownFit.compactServiceTimeLabel("Early AM"), "Early AM")
        XCTAssertEqual(PCORundownFit.compactServiceTimeLabel("10:30"), "10:30")
    }

    // MARK: - Squeezing drawn columns

    func testSqueezeFitsDrawnColumnsExactlyWhenOthersAreHidden() {
        // Key and Notes are hidden; their room used to dilute the cut so Leader fell off the tile.
        let upper: [PCORundownColumnWidthKey: CGFloat] = [.time: 80, .item: 320, .leader: 68, .key: 60, .notes: 200]
        let lower: [PCORundownColumnWidthKey: CGFloat] = [.time: 56, .item: 160, .leader: 68, .key: 40, .notes: 100]
        let resolved = PCORundownFit.compress(
            from: upper, to: lower,
            drawnCounts: [.time: 1, .item: 1, .leader: 1],
            deficit: 468 - 333, totalSlack: 468 - 284
        )
        let total = resolved[.time]! + resolved[.item]! + resolved[.leader]!
        XCTAssertEqual(total, 333, accuracy: 0.01)
        XCTAssertEqual(resolved[.leader], 68)
        XCTAssertGreaterThanOrEqual(resolved[.item]!, 160)
        XCTAssertGreaterThanOrEqual(resolved[.time]!, 56)
    }

    func testSqueezeSharesTheCutAcrossSeveralServiceTimes() {
        let resolved = PCORundownFit.compress(
            from: [.time: 80, .item: 320], to: [.time: 56, .item: 160],
            drawnCounts: [.time: 2, .item: 1],
            deficit: 100, totalSlack: 480 - 272
        )
        XCTAssertEqual(2 * resolved[.time]! + resolved[.item]!, 380, accuracy: 0.01)
    }

    func testSqueezeWithNoRoomReturnsTheLowerWidths() {
        let lower: [PCORundownColumnWidthKey: CGFloat] = [.time: 56, .item: 160]
        let resolved = PCORundownFit.compress(
            from: lower, to: lower, drawnCounts: [.time: 1, .item: 1], deficit: 10, totalSlack: 0
        )
        XCTAssertEqual(resolved, lower)
    }

    // MARK: - Line under the title

    private func row(
        key: String = "G", length: String = "4:30", arrangement: String = "radio edit",
        bpm: String = "72", sequence: String = "V1 C V2", times: [String: String] = ["9:00 AM": "9:00 AM", "10:30 AM": "10:31 AM"]
    ) -> PCORundownRow {
        PCORundownRow(
            id: "i", order: 1, title: "Way Maker", keyText: key, type: "song", lengthText: length,
            arrangementText: arrangement, bpmText: bpm, ccliText: "123", sequenceText: sequence, notesText: "",
            noteTextsByCategory: [:], timeTextsByLabel: times, isHeader: false
        )
    }

    private func allColumnsConfig() -> PCOModuleConfig {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownServiceTimeColumn = true
        config.showRundownKeyColumn = true
        config.showRundownLengthColumn = true
        config.showRundownArrangementColumn = true
        config.showRundownBPMColumn = true
        config.showRundownSequenceColumn = true
        config.showRundownNotesColumn = true
        return config
    }

    private let labels = ["9:00 AM", "10:30 AM"]

    func testNothingMovesAtFullWidth() {
        let details = row().stackedDetails(fit: .full, config: allColumnsConfig(), serviceTimeLabels: labels, notesText: "Slow intro")
        XCTAssertEqual(details, [])
    }

    func testDetailsMoveBeforeKeyAndLength() {
        let details = row().stackedDetails(
            fit: PCORundownFit(step: .stackDetails), config: allColumnsConfig(), serviceTimeLabels: labels,
            notesText: "slow intro", capitalize: { $0.uppercased() }
        )
        XCTAssertEqual(details, ["RADIO EDIT", "72 BPM", "V1 C V2", "SLOW INTRO"])
    }

    func testEverythingInReadingOrderAtTheLastStep() {
        let details = row().stackedDetails(
            fit: PCORundownFit(step: .stackStartTime), config: allColumnsConfig(), serviceTimeLabels: labels, notesText: "Slow intro"
        )
        // Only the first service's start time.
        XCTAssertEqual(details, ["9:00 AM", "G", "4:30", "radio edit", "72 BPM", "V1 C V2", "Slow intro"])
    }

    func testStartTimeFallsBackToTheNextServiceWithATime() {
        let details = row(times: ["10:30 AM": "10:31 AM"]).stackedDetails(
            fit: PCORundownFit(step: .stackStartTime), config: allColumnsConfig(), serviceTimeLabels: labels, notesText: ""
        )
        XCTAssertEqual(details.first, "10:31 AM")
    }

    func testEmptyValuesAndHiddenColumnsAreLeftOut() {
        var config = allColumnsConfig()
        config.showRundownSequenceColumn = false
        config.showRundownServiceTimeColumn = false
        let details = row(key: "", arrangement: "  ", bpm: " ").stackedDetails(
            fit: PCORundownFit(step: .stackStartTime), config: config, serviceTimeLabels: labels, notesText: ""
        )
        XCTAssertEqual(details, ["4:30"])
    }
}
