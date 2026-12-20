//
//  ScreenAssignmentsTests.swift
//  RelayTests
//
//  Screens: which display shows which tab, kept on this Mac. A display is found again by
//  its own identity, then by name and size, never by its number.
//

#if os(macOS)
import XCTest
@testable import Relay

@MainActor
final class ScreenAssignmentsTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("ScreenAssignments", in: self)

    private func display(_ uuid: String, _ name: String = "Dell", _ w: Int = 1920, _ h: Int = 1080) -> ScreenDisplayIdentity {
        ScreenDisplayIdentity(uuid: uuid, name: name, pixelWidth: w, pixelHeight: h)
    }

    // MARK: Matching

    func testMatchesByUUIDBeforeNameAndSize() {
        let saved = display("A")
        let sameNameOtherUUID = display("B")
        let sameUUIDOtherName = display("A", "Other", 800, 480)
        XCTAssertEqual(ScreenDisplayIdentity.match(saved, in: [sameNameOtherUUID, sameUUIDOtherName]), sameUUIDOtherName)
    }

    func testFallsBackToNameAndSizeWhenUUIDChanged() {
        let renumbered = display("B")
        XCTAssertEqual(ScreenDisplayIdentity.match(display("A"), in: [renumbered]), renumbered)
    }

    func testNoMatchWhenNameAndSizeAreAmbiguous() {
        XCTAssertNil(ScreenDisplayIdentity.match(display("A"), in: [display("B"), display("C")]))
    }

    func testNoMatchForADifferentSize() {
        XCTAssertNil(ScreenDisplayIdentity.match(display("A"), in: [display("B", "Dell", 1280, 720)]))
    }

    // MARK: Saved choices

    func testChoicesSurviveANewStore() {
        let tab = UUID()
        ScreenAssignmentStore(defaults: defaults).assign(tabID: tab, to: display("A"))
        XCTAssertEqual(ScreenAssignmentStore(defaults: defaults).assignment(for: display("A"))?.tabID, tab)
    }

    func testAssigningNilRemovesTheChoice() {
        let store = ScreenAssignmentStore(defaults: defaults)
        store.assign(tabID: UUID(), to: display("A"))
        store.assign(tabID: nil, to: display("A"))
        XCTAssertNil(store.assignment(for: display("A")))
        XCTAssertTrue(ScreenAssignmentStore(defaults: defaults).assignments.isEmpty)
    }

    func testOneChoicePerDisplay() {
        let store = ScreenAssignmentStore(defaults: defaults)
        let second = UUID()
        store.assign(tabID: UUID(), to: display("A"))
        store.assign(tabID: second, to: display("A"))
        XCTAssertEqual(store.assignments.count, 1)
        XCTAssertEqual(store.assignment(for: display("A"))?.tabID, second)
    }

    func testSameTabOnTwoDisplays() {
        let store = ScreenAssignmentStore(defaults: defaults)
        let tab = UUID()
        store.assign(tabID: tab, to: display("A"))
        store.assign(tabID: tab, to: display("B", "ASUS", 800, 480))
        XCTAssertEqual(store.assignments.map(\.tabID), [tab, tab])
    }

    func testAReconnectedDisplayFindsItsChoice() {
        let store = ScreenAssignmentStore(defaults: defaults)
        let tab = UUID()
        store.assign(tabID: tab, to: display("A"))
        XCTAssertEqual(store.assignment(for: display("B"))?.tabID, tab)
    }

    func testMarkTabDeletedAndAssignClearsIt() {
        let store = ScreenAssignmentStore(defaults: defaults)
        let tab = UUID()
        store.assign(tabID: tab, to: display("A"))
        store.markTabDeleted(tab)
        XCTAssertEqual(ScreenAssignmentStore(defaults: defaults).assignment(for: display("A"))?.tabDeleted, true)
        store.assign(tabID: tab, to: display("A"))
        XCTAssertEqual(store.assignment(for: display("A"))?.tabDeleted, false)
    }

    // MARK: Resolving what a screen shows

    func testResolverStates() {
        let tab = UUID()
        let dell = display("A")
        var assignment = ScreenAssignment(display: dell, tabID: tab)

        XCTAssertEqual(ScreenResolver.state(for: assignment, connected: [], mainWindowDisplay: nil, tabIDs: [tab]), .displayMissing)
        XCTAssertEqual(ScreenResolver.state(for: assignment, connected: [dell], mainWindowDisplay: dell, tabIDs: [tab]), .blockedByMainWindow)
        XCTAssertEqual(ScreenResolver.state(for: assignment, connected: [dell], mainWindowDisplay: display("M", "Built-in", 3024, 1964), tabIDs: [tab]), .show(tabID: tab))
        XCTAssertEqual(ScreenResolver.state(for: assignment, connected: [dell], mainWindowDisplay: nil, tabIDs: []), .tabNotInDashboard)

        assignment.tabDeleted = true
        XCTAssertEqual(ScreenResolver.state(for: assignment, connected: [dell], mainWindowDisplay: nil, tabIDs: []), .tabDeleted)
        // Undoing the delete brings the tab back, and the screen shows it again.
        XCTAssertEqual(ScreenResolver.state(for: assignment, connected: [dell], mainWindowDisplay: nil, tabIDs: [tab]), .show(tabID: tab))
    }

    func testResolverMatchesARenumberedDisplay() {
        let tab = UUID()
        let assignment = ScreenAssignment(display: display("A"), tabID: tab)
        XCTAssertEqual(ScreenResolver.state(for: assignment, connected: [display("B")], mainWindowDisplay: nil, tabIDs: [tab]), .show(tabID: tab))
    }
}
#endif
