import Combine
import Foundation

// MARK: - Which computer runs a dashboard's automations

/// When one dashboard is open on two computers, only one runs its automations: the other holds
/// its sends, like edit mode, so a timer or Word Trigger doesn't send to the console twice.
///
/// Each Relay says on the network (in its Bonjour TXT record) which dashboard it has open and,
/// if it runs it, since when. The computer that was running first keeps running; pressing
/// "Run Automations Here" on another one outranks it. A held computer takes over by itself
/// when the running one leaves the network. A computer that has just opened the dashboard holds
/// for a moment first, until the network has answered, so it doesn't send before it learns that
/// another computer already runs it.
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
    /// Just opened: holding until the network says whether another computer runs them.
    case looking

    var heldBy: String? {
        if case .heldBy(let name) = self { return name }
        return nil
    }

    /// Shown on the nodes whose sends are held; nil while this computer runs the automations.
    var holdReason: String? {
        switch self {
        case .runs: return nil
        case .heldBy(let name): return "\(name) runs automations"
        case .looking: return "Looking for other computers"
        }
    }
}

struct AutomationRunnerState: Equatable {
    let deviceID: String
    private(set) var dashboardID: String?
    private(set) var claim: AutomationRunnerClaim?
    /// Until then, a computer that hasn't claimed the dashboard holds instead of claiming it,
    /// so it doesn't send before it has heard from one already running it. Nil: claim at once.
    var lookingUntil: Date?
    /// The computer that runs the dashboard while this one holds; nil otherwise.
    private(set) var runnerDeviceID: String?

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
        runnerDeviceID = nil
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
            runnerDeviceID = strongest.deviceID
            return .heldBy(strongest.deviceName)
        }
        if claim == nil, let lookingUntil, now < lookingUntil {
            return .looking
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

/// A trigger word heard on a computer that holds, passed to the computer that runs the
/// dashboard's automations so it does the send (`POST /automation/wordTrigger/v1`). The mic can
/// be on any linked computer, and the running one still sends only once.
struct ForwardedWordTrigger: Codable, Equatable {
    /// The dashboard's automation graph id, so a computer with another dashboard open refuses it.
    var dashboardID: String
    let nodeId: UUID
    let ruleId: UUID
    let phrase: String
    let sourceId: String
    let sourceName: String
    let matchedText: String
    let timestamp: Date
    /// Set by the computer that receives it, from its list of linked computers.
    var fromDeviceName: String
}

// MARK: - Keeping this computer in step

/// Feeds what the network says into `AutomationRunnerState`, tells the runtime to hold sends
/// while another computer runs the dashboard, and hands back what this computer should say.
@MainActor
final class AutomationRunnerCoordinator: ObservableObject {
    static let shared = AutomationRunnerCoordinator()

    /// After the network first answers, how long a just-opened dashboard keeps holding while
    /// the other computers' details arrive.
    static let settleSeconds: TimeInterval = 2
    /// The longest a just-opened dashboard holds when the network doesn't answer.
    static let maxLookSeconds: TimeInterval = 10

    @Published private(set) var decision: AutomationRunnerDecision = .runs(alsoOpenOn: [])

    /// Says on the network which dashboard is open here and this computer's claim to it.
    var announce: ((_ dashboardID: String?, _ claim: AutomationRunnerClaim?) -> Void)?
    /// Sends a trigger word heard here to the computer that runs the dashboard.
    var sendToRunner: ((_ runnerDeviceID: String, _ trigger: ForwardedWordTrigger) -> Void)?
    var runtime: GraphAutomationRuntime = .shared {
        didSet { connect(runtime) }
    }
    /// Replaceable so tests control time.
    var clock: () -> Date = { Date() }
    var schedule: (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> Void = { delay, work in
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            work()
        }
    }

    private var state: AutomationRunnerState?
    private var peers: [AutomationPeerAnnouncement] = []
    private var announced: (dashboardID: String?, claim: AutomationRunnerClaim?)?
    private var discovering = false
    /// When the open dashboard was opened (or got its first automation).
    private var openedAt: Date?
    /// When the network first answered.
    private var firstBrowseAt: Date?
    /// When the last scheduled wake-up is due, so a changed wait schedules a new one.
    private var wakeupAt: Date?

    init() {
        connect(runtime)
    }

    private func connect(_ runtime: GraphAutomationRuntime) {
        runtime.onHeldWordTrigger = { [weak self] trigger in
            self?.passToRunner(trigger)
        }
    }

    /// A word heard here while another computer runs the dashboard: that computer sends it.
    private func passToRunner(_ trigger: ForwardedWordTrigger) {
        guard case .heldBy = decision,
              let runner = state?.runnerDeviceID,
              let dashboardID = state?.dashboardID else { return }
        var trigger = trigger
        trigger.dashboardID = dashboardID
        sendToRunner?(runner, trigger)
    }

    /// A word another computer heard, to send from here. Refused (false) unless this computer
    /// runs that dashboard's automations.
    func receiveForwarded(_ trigger: ForwardedWordTrigger) -> Bool {
        guard case .runs = decision,
              let dashboardID = state?.dashboardID,
              trigger.dashboardID == dashboardID else { return false }
        return runtime.receiveForwardedWordTrigger(trigger)
    }

    /// `dashboardID` is nil when the open dashboard has no automations. `discovering` says this
    /// computer is looking for others on the network; `browsedAt` is when the network last
    /// answered (nil before it has).
    func update(
        deviceID: String,
        dashboardID: String?,
        peers: [AutomationPeerAnnouncement],
        discovering: Bool = false,
        browsedAt: Date? = nil,
        now: Date = Date()
    ) {
        if state?.deviceID != deviceID {
            state = AutomationRunnerState(deviceID: deviceID)
        }
        self.peers = peers
        self.discovering = discovering
        if firstBrowseAt == nil { firstBrowseAt = browsedAt }
        let previous = state?.dashboardID
        state?.setDashboard(dashboardID)
        if state?.dashboardID != previous || openedAt == nil {
            openedAt = dashboardID == nil ? nil : now
        }
        decide(now: now)
    }

    /// "Run Automations Here".
    func runHere(now: Date = Date()) {
        guard let decision = state?.runHere(peers: peers, now: now) else { return }
        apply(decision)
    }

    private func decide(now: Date) {
        state?.lookingUntil = lookingUntil()
        guard let decision = state?.update(peers: peers, now: now) else { return }
        apply(decision)
        // Decide again when the wait ends, even if nothing on the network changes.
        if decision == .looking, let until = state?.lookingUntil, until != wakeupAt {
            wakeupAt = until
            schedule(until.timeIntervalSince(now)) { [weak self] in
                guard let self else { return }
                if self.wakeupAt == until { self.wakeupAt = nil }
                self.decide(now: self.clock())
            }
        }
    }

    /// A moment after the network first answered (no wait if that was well before the dashboard
    /// opened), but never longer than `maxLookSeconds` after it opened. Nil when there's no
    /// network to wait for.
    private func lookingUntil() -> Date? {
        guard discovering, let openedAt else { return nil }
        let latest = openedAt.addingTimeInterval(Self.maxLookSeconds)
        guard let firstBrowseAt else { return latest }
        return min(latest, max(openedAt, firstBrowseAt.addingTimeInterval(Self.settleSeconds)))
    }

    private func apply(_ decision: AutomationRunnerDecision) {
        if decision != self.decision {
            self.decision = decision
        }
        runtime.setRunnerHold(decision.holdReason)
        let next = (dashboardID: state?.dashboardID, claim: state?.claim)
        if announced?.dashboardID != next.dashboardID || announced?.claim != next.claim {
            announced = next
            announce?(next.dashboardID, next.claim)
        }
    }
}
