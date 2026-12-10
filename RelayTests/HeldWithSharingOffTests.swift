import Network
import XCTest
@testable import Relay

/// FOH on 2.2.3, with Linked Computers off and no other computer around, still showed "Held".
/// Nothing was held by another computer: Live Mode was off, so automation sends waited for it,
/// and that badge said "Held" too, like a linked computer holding this one. Edit mode shows no
/// badge now: the Live button already says nothing goes out.
@MainActor
final class HeldWithSharingOffTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 10_000)

    /// What the toolbar badge says on a computer with sharing off and no peers, as the root
    /// view works it out.
    private func badge(isLive: Bool, policy: OutsideActionPolicy = .holdOutsideLiveMode) -> HeldActionsBadgeReason? {
        let defaults = TestDefaults.make("HeldWithSharingOff", in: self)
        defaults.set(false, forKey: "lan_sharing_enabled")
        // FOH's own list of linked computers stays saved while sharing is off.
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: "laptop-id", deviceName: "Laptop", deviceKind: nil, in: [:]),
            to: defaults)
        let service = LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
        let coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = GraphAutomationRuntime.makeForTesting()
        coordinator.schedule = { _, _ in }
        coordinator.connect(to: service)
        // FOH NEW's dashboard id and fingerprint.
        coordinator.update(deviceID: service.localDeviceID, dashboardID: "033CEE0F-5E33-449F-A9E9-7BD55BA36734",
                           fingerprint: "9faec73aa81248cd", peers: service.automationAnnouncements(),
                           discovering: false, browsedAt: service.lastBrowseUpdateAt, now: t0)
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []), "with sharing off this computer runs its automations")
        XCTAssertNil(coordinator.runtime.currentRunnerHold)
        return HeldActionsBadgeReason.make(decision: coordinator.decision, isLive: isLive, policy: policy,
                                           handOffProblem: coordinator.handOffProblem,
                                           differentVersionOn: coordinator.differentVersionOn)
    }

    func testLiveModeOffWithSharingOffShowsNoBadge() {
        XCTAssertNil(badge(isLive: false))
    }

    func testLiveModeOnWithSharingOffShowsNoBadge() {
        XCTAssertNil(badge(isLive: true))
    }

    func testSendingAnywayWhileEditingWithSharingOffSaysSo() {
        XCTAssertEqual(badge(isLive: false, policy: .alwaysSend), .sendingWhileEditing)
    }
}
