import XCTest
@testable import Relay

/// The list of the other computers' tabs (Mirror, and Other Computers).
final class RemoteTabListTests: XCTestCase {

    private func tab(_ shareId: String, _ name: String, on device: String = "FOH-ID", at time: TimeInterval = 10) -> LANSharedTabManifest {
        LANSharedTabManifest(
            shareId: shareId, deviceId: device, deviceName: device == "FOH-ID" ? "FOH" : "BOH", deviceKind: nil,
            referenceCanvasWidth: nil, referenceCanvasHeight: nil, updatedAt: time, tabName: name,
            summary: .init(tileCount: 0, moduleTypes: []), hash: "h-\(shareId)-\(time)")
    }

    private func choose(_ manifests: [String: [LANSharedTabManifest]], disabled: Set<String> = [], dismissed: [String: String] = [:])
        -> (tabs: [LANSharedTabManifest], owners: [String: String]) {
        LANSharedTabsService.chooseRemoteTabs(peerManifests: manifests, disabled: disabled, dismissed: dismissed)
    }

    /// Finding M3.
    func testTwoTabsWithTheSameNameAreBothListed() {
        let chosen = choose(["foh:1": [tab("A", "Stage"), tab("B", "Stage")]])
        XCTAssertEqual(chosen.tabs.map(\.shareId), ["A", "B"])
        XCTAssertEqual(chosen.owners, ["A": "foh:1", "B": "foh:1"])
    }

    func testAComputerHeardTwiceListsEachTabOnce() {
        let chosen = choose([
            "foh-wifi": [tab("A", "Stage", at: 10)],
            "foh-cable": [tab("A", "Stage", at: 20)],
        ])
        XCTAssertEqual(chosen.tabs.map(\.shareId), ["A"])
        XCTAssertEqual(chosen.tabs.first?.updatedAt, 20, "The newest wins")
        XCTAssertEqual(chosen.owners, ["A": "foh-cable"])
    }

    func testTabsWithTheSameNameOnTwoComputersAreBothListed() {
        let chosen = choose(["foh": [tab("A", "Stage")], "boh": [tab("C", "Stage", on: "BOH-ID")]])
        XCTAssertEqual(chosen.tabs.map(\.shareId), ["C", "A"], "By computer name, BOH first")
    }

    func testDismissedAndSwitchedOffAreLeftOut() {
        let a = tab("A", "Stage"), b = tab("B", "Lights")
        XCTAssertEqual(choose(["foh": [a, b]], dismissed: ["A": a.hash]).tabs.map(\.shareId), ["B"])
        XCTAssertEqual(choose(["foh": [a, b]], dismissed: ["A": "an older version"]).tabs.count, 2,
                       "A changed tab shows again")
        XCTAssertTrue(choose(["foh": [a, b]], disabled: ["foh"]).tabs.isEmpty)
    }
}
