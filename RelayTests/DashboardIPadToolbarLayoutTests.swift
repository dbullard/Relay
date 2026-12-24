import XCTest
@testable import Relay

/// The iPad floating toolbar on a narrow screen. In portrait, a status label such as
/// "1 offline" squeezed the tab name away, and "Sending While Editing" pushed the pause and
/// Live buttons off the right edge. The bar now gives other things up until it fits.
@MainActor
final class DashboardIPadToolbarLayoutTests: XCTestCase {
    private typealias Layout = DashboardIPadToolbarLayout

    private let offline = "1 offline", sending = "Sending While Editing"
    private let elevenPortrait: CGFloat = 834, elevenLandscape: CGFloat = 1194
    private let miniPortrait: CGFloat = 744, thirteenPortrait: CGFloat = 1032
    private let openOverview: CGFloat = 220

    func testUnmeasuredWidthKeepsTheFullBar() {
        XCTAssertEqual(Layout.fitting(0, .init(labels: [offline, sending])), Layout())
    }

    func testAWideBarKeepsEverything() {
        XCTAssertEqual(Layout.fitting(thirteenPortrait, .init(hasOtherComputers: true)), Layout())
        XCTAssertEqual(Layout.fitting(elevenLandscape, .init(labels: [offline], hasOtherComputers: true)), Layout())
    }

    func testElevenInchPortraitOnlySwapsWordsForIcons() {
        let layout = Layout.fitting(elevenPortrait, .init(hasOtherComputers: true))
        XCTAssertTrue(layout.showsViewSwitchIcons)
        XCTAssertTrue(layout.showsCommandPaletteButton)
        XCTAssertFalse(layout.hidesAnything)
    }

    func testALabelInPortraitIsShortenedAndTakesTheSearchButtonsPlace() {
        for label in [offline, sending, "A Very Long Computer Name Sends"] {
            let layout = Layout.fitting(elevenPortrait, .init(labels: [label], hasOtherComputers: true))
            XCTAssertTrue(layout.shortensLabels, label)
            XCTAssertFalse(layout.showsCommandPaletteButton, label)
            XCTAssertFalse(layout.hidesAnything, label)
        }
    }

    func testUndoStaysWithBothLabelsInPortrait() {
        let layout = Layout.fitting(elevenPortrait, .init(labels: [offline, sending], hasOtherComputers: true))
        XCTAssertTrue(layout.showsUndoButtons)
        XCTAssertFalse(layout.showsOverviewButton)
    }

    /// Every full-screen iPad, with and without each thing the bar can hold.
    func testPauseAndLiveAlwaysHaveRoomOnAFullScreenIPad() {
        for width in [miniPortrait, 810, 820, elevenPortrait, 1024, thirteenPortrait, 1133, 1180, elevenLandscape, 1366] {
            for contents in everyContents(isOverviewOpen: false) {
                let middle = Layout.fitting(width, contents).middleWidth(in: width, contents)
                XCTAssertGreaterThanOrEqual(middle, Layout.smallestMiddle, "\(width) \(contents)")
            }
        }
    }

    /// The overview takes 220 pt, which on an iPad mini leaves 524.
    func testPauseLiveAndTheTabNameHaveRoomBesideTheOverview() {
        for screen in [miniPortrait, 810, 820, elevenPortrait, 1024, thirteenPortrait] {
            let width = screen - openOverview
            for contents in everyContents(isOverviewOpen: true) {
                let middle = Layout.fitting(width, contents).middleWidth(in: width, contents)
                // An iPad mini with both labels in Automation: the pill has 88 pt.
                XCTAssertGreaterThanOrEqual(middle, contents.isAutomation ? 85 : Layout.smallestMiddle, "\(screen) \(contents)")
            }
        }
    }

    func testNewTabAndOtherComputersMoveToTheMoreMenuOnlyWhenNothingElseIsLeft() {
        let mini = Layout.fitting(miniPortrait - openOverview,
                                  .init(labels: [offline, sending], hasOtherComputers: true, isOverviewOpen: true))
        XCTAssertFalse(mini.showsNewTabButton)
        XCTAssertFalse(mini.showsOtherComputersButton)
        XCTAssertTrue(mini.hidesAnything)

        let eleven = Layout.fitting(elevenPortrait - openOverview,
                                    .init(labels: [offline], hasOtherComputers: true, isOverviewOpen: true))
        XCTAssertTrue(eleven.showsNewTabButton)
        XCTAssertTrue(eleven.showsOtherComputersButton)
    }

    /// A window can be as narrow as a phone. The More button is always there, so what matters is
    /// that the rest fits beside it.
    func testAPhoneWidthWindowFitsBesideTheMoreButton() {
        for width in stride(from: CGFloat(270), through: 740, by: 5) {
            for contents in everyContents(isOverviewOpen: false) {
                let layout = Layout.fitting(width, contents)
                if layout.showsTabs {
                    XCTAssertGreaterThanOrEqual(layout.tabNameWidth(in: width, contents), Layout.smallestTabName, "\(width) \(contents)")
                } else {
                    XCTAssertGreaterThanOrEqual(layout.spareWidth(in: width, contents), 0, "\(width) \(contents)")
                }
                XCTAssertTrue(layout.showsLiveText || !layout.showsTabs, "\(width) \(contents)")
            }
        }
    }

    func testTheViewSwitchStaysOnEveryFullScreenIPadAndHalfOfOne() {
        for width in [miniPortrait - openOverview, 507, miniPortrait, elevenPortrait] {
            for contents in everyContents(isOverviewOpen: width == miniPortrait - openOverview) {
                XCTAssertTrue(Layout.fitting(width, contents).showsViewSwitch, "\(width) \(contents)")
            }
        }
    }

    /// The narrowest window iPadOS allows is about 375 pt, less 66 for the window buttons. The
    /// tab name was only "…" there.
    func testTheTabNameIsReadableOrInTheMoreMenuInTheNarrowestWindow() {
        let width: CGFloat = 375 - 66
        let plain = Layout.Contents(hasOtherComputers: true)
        XCTAssertTrue(Layout.fitting(width, plain).showsTabs)
        XCTAssertGreaterThanOrEqual(Layout.fitting(width, plain).tabNameWidth(in: width, plain), Layout.smallestTabName)

        let labeled = Layout.fitting(width, .init(labels: [offline], hasOtherComputers: true))
        XCTAssertFalse(labeled.showsTabs)
        XCTAssertTrue(labeled.showsLiveText)
    }

    func testTheBarMovesOnlyForWindowButtons() {
        // Full screen, and a window's rounded corners alone.
        XCTAssertEqual(Layout.windowButtonsInset(leadingCorner: 0, trailingCorner: 0, barMinX: 0), 0)
        XCTAssertEqual(Layout.windowButtonsInset(leadingCorner: 20, trailingCorner: 20, barMinX: 0), 0)
        XCTAssertEqual(Layout.windowButtonsInset(leadingCorner: 70, trailingCorner: 20, barMinX: 0), 70)
        // The tile overview is under the buttons instead.
        XCTAssertEqual(Layout.windowButtonsInset(leadingCorner: 70, trailingCorner: 20, barMinX: openOverview), 0)
    }

    /// Automation has no New Tab button to give up.
    func testAutomationKeepsNewTabOutOfTheMoreMenu() {
        XCTAssertTrue(Layout.fitting(400, .init(labels: [offline], isAutomation: true)).showsNewTabButton)
    }

    /// The button that closes the overview goes last.
    func testTheOverviewButtonStaysWhileTheOverviewIsOpen() {
        let layout = Layout.fitting(elevenPortrait - openOverview, .init(hasOtherComputers: true, isOverviewOpen: true))
        XCTAssertTrue(layout.showsOverviewButton)
        XCTAssertFalse(layout.showsUndoButtons)
    }

    private func everyContents(isOverviewOpen: Bool) -> [Layout.Contents] {
        [[], [offline], [sending], [offline, sending]].flatMap { labels in
            [false, true].flatMap { hasOtherComputers in
                [(false, false), (true, false), (true, true)].map { isAutomation, hasSendAll in
                    Layout.Contents(labels: labels, hasOtherComputers: hasOtherComputers, isAutomation: isAutomation,
                                    isOverviewOpen: isOverviewOpen, hasSendAll: hasSendAll)
                }
            }
        }
    }
}
