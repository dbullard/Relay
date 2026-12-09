// RelayTests/SettingsWindowSizeTests.swift
#if os(macOS)
import XCTest
@testable import Relay

/// The Settings sheet opens at one size for every page: the saved size, or the standard one,
/// kept between the minimum and what fits on screen.
final class SettingsWindowSizeTests: XCTestCase {
    private let bigScreen = CGSize(width: 3440, height: 1400)

    func testOpensAtTheStandardSizeWhenNothingIsSaved() {
        XCTAssertEqual(SettingsWindowSize.resolved(saved: nil, screen: bigScreen), SettingsWindowSize.standard)
        XCTAssertEqual(SettingsWindowSize.resolved(saved: .zero, screen: nil), SettingsWindowSize.standard)
    }

    func testOpensAtTheSavedSize() {
        let saved = CGSize(width: 1100, height: 820)
        XCTAssertEqual(SettingsWindowSize.resolved(saved: saved, screen: bigScreen), saved)
    }

    func testNeverOpensSmallerThanTheMinimum() {
        let saved = CGSize(width: 400, height: 300)
        XCTAssertEqual(SettingsWindowSize.resolved(saved: saved, screen: bigScreen), SettingsWindowSize.minimum)
    }

    func testShrinksToFitASmallerScreen() {
        // Saved on a big display, reopened on a laptop.
        let saved = CGSize(width: 2000, height: 1300)
        let laptop = CGSize(width: 1728, height: 1080)
        let size = SettingsWindowSize.resolved(saved: saved, screen: laptop)
        XCTAssertEqual(size.width, laptop.width - SettingsWindowSize.screenMargin)
        XCTAssertEqual(size.height, laptop.height - SettingsWindowSize.screenMargin)
    }

    func testSaveRoundTripsAndIgnoresSizesBelowTheMinimum() {
        let suite = "SettingsWindowSizeTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        SettingsWindowSize.save(CGSize(width: 1010.4, height: 760.6), defaults: defaults)
        XCTAssertEqual(defaults.double(forKey: SettingsWindowSize.widthKey), 1010)
        XCTAssertEqual(defaults.double(forKey: SettingsWindowSize.heightKey), 761)

        SettingsWindowSize.save(CGSize(width: 100, height: 100), defaults: defaults)
        XCTAssertEqual(defaults.double(forKey: SettingsWindowSize.widthKey), 1010)
    }
}
#endif
