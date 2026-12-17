import XCTest
@testable import Relay

/// What AI Access leaves out of its copy of the dashboard.
@MainActor
final class AIFactsPrivacyTests: XCTestCase {
    private typealias F = AIFactsFixture

    func testTheMarkersAreReallyInTheDashboard() {
        XCTAssertEqual(F.markers(in: [F.tabs(), F.graph(), F.devices(), F.values(), F.health()] as [Any]), Set(F.all))
    }

    func testNothingSensitiveIsInTheFactsByDefault() {
        XCTAssertEqual(F.markers(in: F.facts()), [])
    }

    func testSecretsStayOutWithEverySwitchOn() {
        let facts = F.facts(AIAccessPolicy(showsPeople: true, showsAddresses: true, showsText: true))
        XCTAssertEqual(F.markers(in: facts), Set(F.names + F.namesAndText + F.addresses + F.text))
    }

    func testEachSwitchShowsOnlyItsOwnKind() {
        XCTAssertEqual(F.markers(in: F.facts(AIAccessPolicy(showsPeople: true))), Set(F.names))
        XCTAssertEqual(F.markers(in: F.facts(AIAccessPolicy(showsAddresses: true))), Set(F.addresses))
        XCTAssertEqual(F.markers(in: F.facts(AIAccessPolicy(showsText: true))), Set(F.text))
    }

    func testAnUnknownVariableFamilyIsHidden() {
        let facts = F.facts()
        XCTAssertFalse(facts.variables.contains { $0.name.contains("newthing") })
        XCTAssertEqual(facts.hiddenVariables["other"], 1)
    }

    func testAPersonsNameInAVariableNameIsHidden() {
        let facts = F.facts()
        XCTAssertEqual(facts.hiddenVariables["person"], 1)
        XCTAssertFalse(facts.variables.contains { $0.name.hasPrefix("person_") })
    }

    /// Automatic wireless variables are named after the receiver's channel name, which is
    /// usually whoever wears the mic.
    func testAChannelsNameInAWirelessVariableIsReplaced() {
        let shown = F.facts().variables.first { $0.value == "80" }
        XCTAssertEqual(shown?.name, "rack_a_ch_1_battery")
        XCTAssertEqual(shown?.isNameReplaced, true)
    }

    func testTextAndNumbersInOrdinaryVariables() {
        let variables = F.facts().variables
        XCTAssertEqual(variables.first { $0.name == "cue_count" }?.value, "3")
        XCTAssertEqual(variables.first { $0.name == "sermon_title" }?.value, AIFacts.hidden)
        XCTAssertEqual(variables.first { $0.name == "clock_local_time" }?.value, "09:41:00")
    }

    func testAPersonTileNamedAfterThePersonIsNotNamed() {
        let tiles = F.facts().tabs[0].tiles
        XCTAssertEqual(tiles.first { $0.id == F.personTile }?.name, "Tile 3")
        XCTAssertEqual(tiles.first { $0.id == F.tile }?.name, "Pastor mic")
    }

    func testAnOfflineReasonHasNoAddress() {
        let device = F.facts().devices.first { $0.deviceID == F.shure }
        XCTAssertEqual(device?.health, .offline)
        XCTAssertEqual(device?.reason, "No answer from [address]")
    }
}
