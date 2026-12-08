import Combine
import Foundation

// MARK: - Which computer runs a dashboard's automations

/// When one dashboard is open on two computers, only one runs its automations: the other holds
/// its sends, like edit mode, so a timer or Word Trigger doesn't send to the console twice.
///
/// Each Relay says on the network (in its Bonjour TXT record) which dashboard it has open and,
/// if it runs it, since when. The computer that was running first keeps running; pressing
/// "Run Automations Here" on another one outranks it. A held computer takes over by itself
/// when the running one leaves the network.
struct AutomationRunnerClaim: Hashable {
    /// Raised by each "Run Automations Here", so a takeover outranks any earlier claim.
    let epoch: Int
    /// When this computer started running the dashboard (seconds since 1970).
    let since: TimeInterval
}

/// What another Relay on the network says about the dashboard it has open.
struct AutomationPeerAnnouncement: Equatable {
    let deviceID: String
    let deviceName: String
    let dashboardID: String
    /// Nil while it holds its sends.
    let claim: AutomationRunnerClaim?
}

enum AutomationRunnerDecision: Equatable {
    /// This computer runs the dashboard's automations; the names have it open and are holding.
    case runs(alsoOpenOn: [String])
    /// The named computer runs them; sends here are held.
    case heldBy(String)

    var heldBy: String? {
        if case .heldBy(let name) = self { return name }
        return nil
    }
}

struct AutomationRunnerState: Equatable {
    let deviceID: String
    private(set) var dashboardID: String?
    private(set) var claim: AutomationRunnerClaim?

    init(deviceID: String) {
        self.deviceID = deviceID
    }

    /// The dashboard now open; nil when it has no automations. Opening another one starts over.
    mutating func setDashboard(_ id: String?) {
        guard id != dashboardID else { return }
        dashboardID = id
        claim = nil
    }

    /// Decides from what the other Relays on the network say, claiming the dashboard when no
    /// one else runs it and letting go when a computer with a stronger claim does.
    mutating func update(peers: [AutomationPeerAnnouncement], now: Date) -> AutomationRunnerDecision {
        guard let dashboardID else {
            claim = nil
            return .runs(alsoOpenOn: [])
        }
        let sameDashboard = peers.filter { $0.dashboardID == dashboardID && $0.deviceID != deviceID }
        let strongest = sameDashboard
            .filter { $0.claim != nil }
            .min { Self.outranks($0.claim!, $0.deviceID, $1.claim!, $1.deviceID) }

        if let strongest, let theirs = strongest.claim {
            if let mine = claim, Self.outranks(mine, deviceID, theirs, strongest.deviceID) {
                return .runs(alsoOpenOn: Self.names(sameDashboard))
            }
            claim = nil
            return .heldBy(strongest.deviceName)
        }
        if claim == nil {
            claim = AutomationRunnerClaim(epoch: 0, since: now.timeIntervalSince1970)
        }
        return .runs(alsoOpenOn: Self.names(sameDashboard))
    }

    /// "Run Automations Here": a claim above every one on the network.
    mutating func runHere(peers: [AutomationPeerAnnouncement], now: Date) -> AutomationRunnerDecision {
        guard let dashboardID else { return update(peers: peers, now: now) }
        let epochs = peers.filter { $0.dashboardID == dashboardID }.compactMap { $0.claim?.epoch }
        let top = (epochs + [claim?.epoch ?? 0]).max() ?? 0
        claim = AutomationRunnerClaim(epoch: top + 1, since: now.timeIntervalSince1970)
        return update(peers: peers, now: now)
    }

    /// Higher epoch wins; then whoever started running first; then the device id, so two
    /// computers always agree.
    static func outranks(_ a: AutomationRunnerClaim, _ aDevice: String, _ b: AutomationRunnerClaim, _ bDevice: String) -> Bool {
        if a.epoch != b.epoch { return a.epoch > b.epoch }
        if a.since != b.since { return a.since < b.since }
        return aDevice < bDevice
    }

    private static func names(_ peers: [AutomationPeerAnnouncement]) -> [String] {
        Array(Set(peers.map(\.deviceName))).sorted()
    }
}

/// How a claim is written in the Bonjour TXT record.
enum AutomationRunnerTXT {
    static let dashboardKey = "ad"
    static let claimKey = "ac"

    static func encode(_ claim: AutomationRunnerClaim) -> String {
        "\(claim.epoch):\(claim.since)"
    }

    static func decodeClaim(_ text: String?) -> AutomationRunnerClaim? {
        guard let parts = text?.split(separator: ":"), parts.count == 2,
              let epoch = Int(parts[0]), let since = TimeInterval(parts[1]) else { return nil }
        return AutomationRunnerClaim(epoch: epoch, since: since)
    }
}

// MARK: - Keeping this computer in step

/// Feeds what the network says into `AutomationRunnerState`, tells the runtime to hold sends
/// while another computer runs the dashboard, and hands back what this computer should say.
@MainActor
final class AutomationRunnerCoordinator: ObservableObject {
    static let shared = AutomationRunnerCoordinator()

    @Published private(set) var decision: AutomationRunnerDecision = .runs(alsoOpenOn: [])

    /// Says on the network which dashboard is open here and this computer's claim to it.
    var announce: ((_ dashboardID: String?, _ claim: AutomationRunnerClaim?) -> Void)?
    var runtime: GraphAutomationRuntime = .shared

    private var state: AutomationRunnerState?
    private var peers: [AutomationPeerAnnouncement] = []
    private var announced: (dashboardID: String?, claim: AutomationRunnerClaim?)?

    /// `dashboardID` is nil when the open dashboard has no automations.
    func update(deviceID: String, dashboardID: String?, peers: [AutomationPeerAnnouncement], now: Date = Date()) {
        if state?.deviceID != deviceID {
            state = AutomationRunnerState(deviceID: deviceID)
        }
        self.peers = peers
        state?.setDashboard(dashboardID)
        guard let decision = state?.update(peers: peers, now: now) else { return }
        apply(decision)
    }

    /// "Run Automations Here".
    func runHere(now: Date = Date()) {
        guard let decision = state?.runHere(peers: peers, now: now) else { return }
        apply(decision)
    }

    private func apply(_ decision: AutomationRunnerDecision) {
        if decision != self.decision {
            self.decision = decision
        }
        runtime.setOtherComputerRunning(decision.heldBy)
        let next = (dashboardID: state?.dashboardID, claim: state?.claim)
        if announced?.dashboardID != next.dashboardID || announced?.claim != next.claim {
            announced = next
            announce?(next.dashboardID, next.claim)
        }
    }
}
