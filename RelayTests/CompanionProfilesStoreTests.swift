import XCTest
@testable import Relay

@MainActor
final class CompanionProfilesStoreTests: XCTestCase {
    private lazy var defaults = TestDefaults.make("CompanionProfiles", in: self)
    private lazy var store = CompanionProfilesStore(defaults: defaults)

    private func profile(_ name: String, isEnabled: Bool = true) -> CompanionProfile {
        CompanionProfile(name: name, endpoint: CompanionEndpoint(host: "192.0.2.10"), isEnabled: isEnabled)
    }

    func testStartsEmpty() {
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertNil(store.profile(for: nil))
        XCTAssertEqual(store.problem(for: nil), "Add Companion in Settings › Companion.")
    }

    func testSavesAndLoads() {
        let booth = profile("Booth")
        store.profiles = [booth]
        XCTAssertEqual(CompanionProfilesStore(defaults: defaults).profiles, [booth])
    }

    func testUsesTheOnlyEnabledConnectionWhenNoneIsChosen() {
        let booth = profile("Booth")
        store.profiles = [profile("Old", isEnabled: false), booth]
        XCTAssertEqual(store.profile(for: nil), booth)
        XCTAssertNil(store.problem(for: nil))
    }

    func testNeverGuessesBetweenTwo() {
        store.profiles = [profile("Booth"), profile("Stage")]
        XCTAssertNil(store.profile(for: nil))
        XCTAssertEqual(store.problem(for: nil), "Choose which Companion to use.")
    }

    func testADeletedConnectionDoesNotFallBackToAnother() {
        store.profiles = [profile("Booth")]
        let gone = UUID()
        XCTAssertNil(store.profile(for: gone))
        XCTAssertEqual(store.problem(for: gone), "The chosen Companion connection no longer exists. Pick another one.")
    }

    func testAConnectionTurnedOffIsNotUsed() {
        let booth = profile("Booth", isEnabled: false)
        store.profiles = [booth, profile("Stage")]
        XCTAssertNil(store.profile(for: booth.id))
        XCTAssertEqual(store.problem(for: booth.id), "“Booth” is turned off in Settings › Companion.")
    }

    func testTheOnlyConnectionTurnedOffIsNamed() {
        store.profiles = [profile("Booth", isEnabled: false)]
        XCTAssertEqual(store.problem(for: nil), "“Booth” is turned off in Settings › Companion.")
    }

    func testUnreadableSavedDataIsLeftAloneUntilSomethingChanges() {
        let odd = Data("not json".utf8)
        defaults.set(odd, forKey: CompanionProfilesStore.storageKey)
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertEqual(defaults.data(forKey: CompanionProfilesStore.storageKey), odd)
    }

    // MARK: Files and linked computers

    func testImportingNothingKeepsTheSavedConnections() {
        let booth = profile("Booth")
        store.profiles = [booth]
        store.applyImported(nil)
        store.applyImported(Data("not json".utf8))
        XCTAssertEqual(store.profiles, [booth])
        XCTAssertEqual(CompanionProfilesStore(defaults: defaults).profiles, [booth])
    }

    func testImportingConnectionsReplacesThem() throws {
        let other = CompanionProfilesStore(defaults: TestDefaults.make("CompanionOther", in: self))
        other.profiles = [profile("Stage")]
        store.profiles = [profile("Booth")]
        store.applyImported(try XCTUnwrap(other.exportedData))
        XCTAssertEqual(store.profiles.map(\.name), ["Stage"])
        XCTAssertEqual(CompanionProfilesStore(defaults: defaults).profiles.map(\.name), ["Stage"])
    }

    /// An empty list in a file would erase another Mac's connections.
    func testNothingIsExportedWithoutConnections() {
        store.profiles = [profile("Booth")]
        store.profiles = []
        XCTAssertNil(store.exportedData)
    }

    func testALinkedComputersBundleCarriesCompanion() throws {
        let payload = LANSharedTabPayload(shareId: "s", tabName: "t", exportedTabJSON: Data(), schemaVersion: 1, hash: "")
        let bundle = LANSharedTabImportBundle(
            payload: payload, externalDevicesJSON: nil, proPresenterSettingsJSON: nil, resolumeSettingsJSON: nil,
            companionSettingsJSON: Data("c".utf8), planningCenterServiceJSON: nil
        )
        let decoded = try JSONDecoder().decode(LANSharedTabImportBundle.self, from: JSONEncoder().encode(bundle))
        XCTAssertEqual(decoded.companionSettingsJSON, Data("c".utf8))
    }
}
