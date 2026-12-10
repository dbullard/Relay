import XCTest
@testable import Relay

/// Rundown column resizing (handle sizes, drag and auto-fit widths, reset), the Dots style
/// in the narrow-tile fit, and leader badges that never overlap.
@MainActor
final class PCORundownColumnResizeTests: XCTestCase {
    // MARK: - Handle grab area

    func testHandleIsFortyPointsOnScreenAtFullSize() {
        let width = PCORundownColumnResize.hitWidth(scale: 1, gapWidth: 10, leadingColumnWidth: 140, trailingColumnWidth: 140)
        XCTAssertEqual(width, 40)
    }

    func testHandleGrowsAsTheRundownShrinksToStayFingerSized() {
        // Drawn at half size, 80 rundown points are 40 on screen.
        let width = PCORundownColumnResize.hitWidth(scale: 0.5, gapWidth: 10, leadingColumnWidth: 300, trailingColumnWidth: 300)
        XCTAssertEqual(width, 80)
    }

    func testHandlesBesideANarrowColumnNeverOverlap() {
        // A 40 pt Key column: each handle reaches at most 40% into it, so the two
        // handles on its edges leave a gap between them.
        let width = PCORundownColumnResize.hitWidth(scale: 0.5, gapWidth: 10, leadingColumnWidth: 140, trailingColumnWidth: 40)
        let reachIntoKey = (width - 10) / 2
        XCTAssertEqual(width, 42)
        XCTAssertLessThan(reachIntoKey * 2, 40)
    }

    func testHandleIsNeverNarrowerThanTheGap() {
        XCTAssertEqual(PCORundownColumnResize.hitWidth(scale: 1, gapWidth: 10, leadingColumnWidth: 0, trailingColumnWidth: nil), 10)
    }

    func testHandleHeightCoversTheHeaderAndAFingertip() {
        XCTAssertEqual(PCORundownColumnResize.hitHeight(scale: 1, headerHeight: 18), 30)
        XCTAssertEqual(PCORundownColumnResize.hitHeight(scale: 0.5, headerHeight: 18), 60)
        XCTAssertEqual(PCORundownColumnResize.hitHeight(scale: 1, headerHeight: 44), 44)
    }

    // MARK: - Widths

    func testDraggedWidthStaysWithinTheColumnLimits() {
        XCTAssertEqual(PCORundownColumnResize.draggedWidth(startWidth: 50, delta: 14, column: .key), 64)
        XCTAssertEqual(PCORundownColumnResize.draggedWidth(startWidth: 50, delta: -500, column: .key), PCORundownColumnWidthKey.key.minWidth)
        XCTAssertEqual(PCORundownColumnResize.draggedWidth(startWidth: 50, delta: 500, column: .key), PCORundownColumnWidthKey.key.maxWidth)
    }

    func testAutoFitUsesTheWidestContentPlusPadding() {
        XCTAssertEqual(PCORundownColumnResize.autoFitWidth(contentWidths: [30, 87.2, 61], column: .arrangement), 94)
        // Narrow content still keeps the column's minimum; long notes stop at its maximum.
        XCTAssertEqual(PCORundownColumnResize.autoFitWidth(contentWidths: [12], column: .key), PCORundownColumnWidthKey.key.minWidth)
        XCTAssertEqual(PCORundownColumnResize.autoFitWidth(contentWidths: [2_000], column: .notes), PCORundownColumnWidthKey.notes.maxWidth)
        XCTAssertEqual(PCORundownColumnResize.autoFitWidth(contentWidths: [], column: .bpm), PCORundownColumnWidthKey.bpm.minWidth)
    }

    func testReadout() {
        XCTAssertEqual(PCORundownColumnResize.readout(title: "Key", width: 63.6), "Key 64 pt")
    }

    func testSetAndResetEveryColumnWidth() {
        var config = PCOModuleConfig.rundownDefault()
        XCTAssertFalse(config.hasCustomRundownColumnWidths)

        for column in PCORundownColumnWidthKey.allCases {
            config.setRundownColumnWidth(column.minWidth + 1, for: column)
            XCTAssertEqual(config.rundownColumnWidth(column), Double(column.minWidth + 1), "\(column)")
        }
        XCTAssertTrue(config.hasCustomRundownColumnWidths)

        config.resetRundownColumnWidths()
        for column in PCORundownColumnWidthKey.allCases {
            XCTAssertEqual(config.rundownColumnWidth(column), column.defaultWidth, "\(column)")
        }
        XCTAssertFalse(config.hasCustomRundownColumnWidths)
    }

    func testResetIncludesTheItemColumn() {
        // The inspector's old Reset button left Item at whatever it had been dragged to.
        var config = PCOModuleConfig.rundownDefault()
        config.setRundownColumnWidth(500, for: .item)
        config.resetRundownColumnWidths()
        XCTAssertEqual(config.rundownItemColumnWidth, PCORundownColumnWidthKey.item.defaultWidth)
    }

    func testSetWidthClamps() {
        var config = PCOModuleConfig.rundownDefault()
        config.setRundownColumnWidth(5, for: .leader)
        XCTAssertEqual(config.rundownLeaderColumnWidth, Double(PCORundownColumnWidthKey.leader.minWidth))
        config.setRundownColumnWidth(5_000, for: .item)
        XCTAssertEqual(config.rundownItemColumnWidth, Double(PCORundownColumnWidthKey.item.maxWidth))
    }

    // MARK: - Dots style in the narrow-tile fit

    private func columns(firstServiceTimeIsDot: Bool) -> PCORundownFit.Columns {
        PCORundownFit.Columns(
            serviceTimeCount: 2,
            trailing: [.leader, .key, .type, .length],
            minWidths: Dictionary(uniqueKeysWithValues: PCORundownColumnWidthKey.allCases.map { ($0, $0.minWidth) }),
            compactLeaderWidth: 30,
            dotColumnWidth: 25,
            firstServiceTimeIsDot: firstServiceTimeIsDot,
            indentWidth: 30,
            gapWidth: 10
        )
    }

    func testDotsStyleNarrowsTheFirstServiceColumnToo() {
        let dotsStep = PCORundownFit(step: .extraTimesAsDots)
        let times = dotsStep.requiredWidth(for: columns(firstServiceTimeIsDot: false))
        let dots = dotsStep.requiredWidth(for: columns(firstServiceTimeIsDot: true))
        // The first column drops from a time's 56 pt to a dot's 25 pt.
        XCTAssertEqual(times - dots, PCORundownColumnWidthKey.time.minWidth - 25)
        // Before that step both styles need the same room.
        XCTAssertEqual(
            PCORundownFit.full.requiredWidth(for: columns(firstServiceTimeIsDot: false)),
            PCORundownFit.full.requiredWidth(for: columns(firstServiceTimeIsDot: true))
        )
    }

    func testDotsStyleMovesNoStartTimeUnderTheTitle() {
        let row = PCORundownRow(
            id: "1", order: 1, title: "Welcome", keyText: "", type: "item",
            lengthText: "", arrangementText: "", bpmText: "", ccliText: "",
            sequenceText: "", notesText: "", noteTextsByCategory: [:],
            timeTextsByLabel: ["9:00 AM": "9:05 AM"],
            isHeader: false
        )
        var config = PCOModuleConfig.rundownDefault()
        let last = PCORundownFit(step: .stackStartTime)

        config.rundownServiceTimeCellStyle = .timeInEveryColumn
        XCTAssertEqual(row.stackedDetails(fit: last, config: config, serviceTimeLabels: ["9:00 AM"], notesText: "").first, "9:05 AM")

        config.rundownServiceTimeCellStyle = .dots
        XCTAssertFalse(row.stackedDetails(fit: last, config: config, serviceTimeLabels: ["9:00 AM"], notesText: "").contains("9:05 AM"))
    }

    // MARK: - Leader badges

    func testBadgesSitSideBySideWithAGap() {
        let size: CGFloat = 20
        let gap = PCOLeaderBadgeLayout.spacing(badgeSize: size)
        XCTAssertGreaterThan(gap, 0)
        XCTAssertEqual(PCOLeaderBadgeLayout.width(count: 1, badgeSize: size, showsOverflow: false), 20)
        // Three badges take three full diameters plus two gaps: no overlap.
        XCTAssertEqual(PCOLeaderBadgeLayout.width(count: 3, badgeSize: size, showsOverflow: false), 60 + 2 * gap)
    }

    func testBadgeSpacingNeverDropsBelowTwoPoints() {
        XCTAssertEqual(PCOLeaderBadgeLayout.spacing(badgeSize: 8), 2)
    }

    func testAllBadgesShowWhenTheyFit() {
        let room = PCOLeaderBadgeLayout.width(count: 3, badgeSize: 20, showsOverflow: false)
        XCTAssertEqual(PCOLeaderBadgeLayout.visibleCount(total: 3, badgeSize: 20, availableWidth: room), 3)
        XCTAssertEqual(PCOLeaderBadgeLayout.visibleCount(total: 2, badgeSize: 20, availableWidth: nil), 2)
    }

    func testFourLeadersShowThreeAndACount() {
        let room = PCOLeaderBadgeLayout.width(count: 3, badgeSize: 20, showsOverflow: true)
        XCTAssertEqual(PCOLeaderBadgeLayout.visibleCount(total: 4, badgeSize: 20, availableWidth: room), 3)
        XCTAssertEqual(PCOLeaderBadgeLayout.visibleCount(total: 7, badgeSize: 20, availableWidth: nil), 3)
    }

    func testTooNarrowShowsFewerBadgesInsteadOfOverlapping() {
        // Room for two badges side by side, not three.
        let twoWide = PCOLeaderBadgeLayout.width(count: 2, badgeSize: 20, showsOverflow: false)
        XCTAssertEqual(PCOLeaderBadgeLayout.visibleCount(total: 3, badgeSize: 20, availableWidth: twoWide, countsOverflow: false), 2)
        // With a "+N" count to fit as well, only one badge has room.
        XCTAssertEqual(PCOLeaderBadgeLayout.visibleCount(total: 3, badgeSize: 20, availableWidth: twoWide), 1)
        // Whatever the width, every badge drawn fits inside it (one is always drawn).
        for available in stride(from: CGFloat(20), through: 120, by: 7) {
            let count = PCOLeaderBadgeLayout.visibleCount(total: 5, badgeSize: 20, availableWidth: available)
            let drawn = PCOLeaderBadgeLayout.width(count: count, badgeSize: 20, showsOverflow: count < 5)
            XCTAssertTrue(count == 1 || drawn <= available + 0.5, "width \(available): \(count) badges need \(drawn)")
        }
    }

    func testNoLeadersNoBadges() {
        XCTAssertEqual(PCOLeaderBadgeLayout.visibleCount(total: 0, badgeSize: 20, availableWidth: 100), 0)
    }
}
