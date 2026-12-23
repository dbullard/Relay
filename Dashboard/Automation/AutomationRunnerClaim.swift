import Combine
import CryptoKit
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
    /// Whether it can take the triggers heard on a computer that holds (an older Relay can't);
    /// nil until it has said.
    var takesHandOffs: Bool? = nil
    /// The shape of its automations (`AutomationDashboardIdentity.fingerprint`); nil from an
    /// older Relay.
    var fingerprint: String? = nil
    /// Hold Automations is on there, where they run.
    var isHeld = false
}

// MARK: - Which dashboard is open

/// Tells the dashboards open on linked computers apart. Two computers count as having the same
/// dashboard open when the same automation graphs run there: the shared graph (shared
/// automation) and each tab's own graph (per-tab automation). A copy of a dashboard file keeps
/// those, so a copy edited since counts too; the fingerprint shows when the automations differ.
enum AutomationDashboardIdentity {
    /// A graph whose automations run on this computer.
    struct Part: Equatable {
        let graph: DashboardGraph
        /// The shared graph (shared automation), not a tab's own.
        let isShared: Bool
    }

    /// The graphs with automations that run here: the shared graph when a tab uses it, and the
    /// own graph of each tab with per-tab automation, except tabs joined from another computer
    /// that keeps their automation (those run there).
    static func parts(tabs: [DashboardTab], universalGraph: DashboardGraph?) -> [Part] {
        var parts: [Part] = []
        if let universalGraph, !universalGraph.links.isEmpty,
           tabs.contains(where: { $0.automationMode == .universal }) {
            parts.append(Part(graph: universalGraph, isShared: true))
        }
        for tab in tabs where tab.automationMode == .perTab {
            guard let graph = tab.graph, !graph.links.isEmpty else { continue }
            if tab.syncGroupID != nil && !tab.syncIsOwner { continue }
            parts.append(Part(graph: graph, isShared: false))
        }
        return parts
    }

    /// The dashboard's id on the network; nil when nothing runs here. A dashboard with shared
    /// automation only keeps its shared graph's id, as earlier Relays say it.
    static func dashboardID(of parts: [Part]) -> String? {
        guard !parts.isEmpty else { return nil }
        if parts.count == 1, parts[0].isShared { return parts[0].graph.id.uuidString }
        let ids = parts.map { ($0.isShared ? "s:" : "t:") + $0.graph.id.uuidString }.sorted()
        return "d-" + hash(ids.joined(separator: ","), length: 32)
    }

    /// The shape of the automations: which nodes each graph has and how they're linked, not
    /// their settings or where they sit (counters, toggles and sequences store their current
    /// state in their settings, which differ between the computer that runs and one that
    /// holds). Two copies of a dashboard whose automations were added to, removed or rewired
    /// since get different fingerprints. Takes a moment on a big board: call it off the main
    /// thread.
    nonisolated static func fingerprint(of parts: [Part]) -> String? {
        guard !parts.isEmpty else { return nil }
        var lines: [String] = []
        for part in parts {
            let graph = part.graph
            let prefix = graph.id.uuidString + ">"
            for link in graph.links {
                lines.append(prefix + "link:\(link.fromTileId)/\(link.fromPortId)->\(link.toTileId)/\(link.toPortId):\(link.kind):\(link.isEnabled)")
            }
            for node in graph.moduleGroupNodeInstances {
                lines.append(prefix + "node:\(node.groupKey):\(node.id)")
            }
            // Every node with settings, from the graph's "...ByNodeId" tables.
            if let data = try? JSONEncoder().encode(graph),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (table, value) in object where table.hasSuffix("ByNodeId") {
                    guard let rows = value as? [String: Any] else { continue }
                    for nodeId in rows.keys { lines.append(prefix + "\(table):\(nodeId)") }
                }
            }
        }
        return hash(lines.sorted().joined(separator: "\n"), length: 16)
    }

    /// New ids for the graphs that run here, so linked computers with the original dashboard
    /// open see this one as a different dashboard ("Make This a Separate Dashboard").
    static func separate(tabs: inout [DashboardTab], universalGraph: inout DashboardGraph?) {
        for part in parts(tabs: tabs, universalGraph: universalGraph) {
            if part.isShared {
                universalGraph?.id = UUID()
            } else if let index = tabs.firstIndex(where: { $0.graph?.id == part.graph.id }) {
                tabs[index].graph?.id = UUID()
            }
        }
    }

    private nonisolated static func hash(_ text: String, length: Int) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(length).description
    }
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
        case .heldBy(let name): return "\(name) sends instead"
        case .looking: return "Finding linked computers"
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
    /// The shape of the dashboard's automations, to show when copies differ.
    static let fingerprintKey = "af"
    /// "1" while the automations are held (Hold Automations) on the computer that runs them.
    static let heldKey = "ah"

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

/// A trigger only one computer receives (OSC, MIDI, a dB level, a keystroke), fired on a
/// computer that holds and passed to the computer that runs the dashboard's automations so it
/// does the send (`POST /automation/triggerFire/v1`).
struct ForwardedTriggerFire: Codable, Equatable {
    /// The dashboard's automation graph id, so a computer with another dashboard open refuses it.
    var dashboardID: String
    let nodeId: UUID
    /// "osc", "midi", "dbLevel", "keystroke", "timecode" or "dawTransport" (`GraphAutomationRuntime.localInputKind`).
    let kind: String
    /// What the fire carries into the flow (`GraphTriggerPayload`).
    let eventKind: String?
    let text: String?
    let number: Double?
    let boolean: Bool?
    let address: String?
    let localPort: Int?
    let timestamp: Date
    /// Set by the computer that receives it, from its list of linked computers.
    var fromDeviceName: String
}

struct AutomationHoldProblem: Equatable {
    let runnerName: String
    /// What was asked: hold, or resume.
    let wantedHeld: Bool
    let reason: String

    var title: String {
        wantedHeld ? "\(runnerName) Isn\u{2019}t Held" : "\(runnerName) Is Still Held"
    }

    var explanation: String {
        wantedHeld
            ? "\(reason) It runs this dashboard\u{2019}s automations, so they can still send. You can run them on this computer instead, held."
            : "\(reason) It runs this dashboard\u{2019}s automations, so they still don\u{2019}t send."
    }
}

/// Hold Automations pressed (or resumed) on a computer that doesn't run the dashboard's
/// automations, passed to the one that does (`POST /automation/hold/v1`).
struct AutomationHoldRequest: Codable, Equatable {
    /// The dashboard's automation graph id, so a computer with another dashboard open refuses it.
    let dashboardID: String
    let isHeld: Bool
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
    /// Why triggers heard here may not reach the computer that runs the automations, for the
    /// Held badge; nil while nothing is known to be wrong or this computer runs them.
    @Published private(set) var handOffProblem: String?
    /// The last hand-off that failed, until one to the same computer gets through.
    private var lastHandOffFailure: (runnerDeviceID: String, problem: String)?
    /// Linked computers with this dashboard open whose automations differ from this one's
    /// (added to, removed or rewired since the copy), by name.
    @Published private(set) var differentVersionOn: [String] = []
    /// The shape of this computer's automations (`AutomationDashboardIdentity.fingerprint`).
    private(set) var fingerprint: String?
    /// Gives the open dashboard new ids so it no longer counts as the one open on the other
    /// computers; set by the window that talks to the network.
    var makeSeparate: (() -> Void)?

    /// Hold Automations is on: automations send nothing until someone resumes. The computer that
    /// runs the dashboard's automations decides; the others show what it says. Never saved.
    @Published private(set) var isHeld = false
    /// Why holding or resuming didn't reach the computer that runs the automations; nil when it
    /// did, or after the next press.
    @Published private(set) var holdProblem: AutomationHoldProblem?
    /// Asks the computer that runs the dashboard to hold or resume.
    var sendHoldToRunner: ((_ runnerDeviceID: String, _ request: AutomationHoldRequest) -> Void)?

    /// How long this computer keeps showing what was pressed here while the network still says
    /// otherwise. After that it believes the computer that runs the automations.
    static let holdNewsSeconds: TimeInterval = 10
    /// A hold or resume the running computer hasn't announced yet.
    private var awaitedHold: (runnerDeviceID: String, isHeld: Bool, until: Date)?
    private var lastHoldToggle: Date?
    /// When the hold that's on began, as seen here.
    private var heldSince: Date?
    /// A hold this recent goes along when the automations move to another computer. An older one
    /// (a laptop left held yesterday) doesn't stop the computer it joins.
    static let holdMovesWithinSeconds: TimeInterval = 4 * 3600

    /// Says on the network which dashboard is open here and this computer's claim to it.
    var announce: ((_ dashboardID: String?, _ claim: AutomationRunnerClaim?) -> Void)?
    /// Sends a trigger word heard here to the computer that runs the dashboard.
    var sendToRunner: ((_ runnerDeviceID: String, _ trigger: ForwardedWordTrigger) -> Void)?
    /// Sends a trigger only this computer received to the computer that runs the dashboard.
    var sendFireToRunner: ((_ runnerDeviceID: String, _ fire: ForwardedTriggerFire) -> Void)?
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
    private var announced: (dashboardID: String?, claim: AutomationRunnerClaim?, fingerprint: String?, isHeld: Bool)?
    private var discovering = false
    /// When the open dashboard was opened (or got its first automation).
    private var openedAt: Date?
    /// When the network first answered.
    private var firstBrowseAt: Date?
    /// When the last scheduled wake-up is due, so a changed wait schedules a new one.
    private var wakeupAt: Date?
    /// The open dashboard window's network service, which says this computer's claim and carries
    /// the hand-offs. Weak: a closed window's service goes away with it.
    private weak var lanService: LANSharedTabsService?

    init() {
        connect(runtime)
    }

    private func connect(_ runtime: GraphAutomationRuntime) {
        // The runtime calls these on its own queue.
        runtime.onHeldWordTrigger = { [weak self] trigger in
            Self.onMain { self?.passToRunner(trigger) }
        }
        runtime.onHeldTriggerFire = { [weak self] fire in
            Self.onMain { self?.passFireToRunner(fire) }
        }
    }

    private nonisolated static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { work() }
        }
    }

    /// Talks to the network through `service`, a dashboard window's. A window opened while
    /// another is connected waits until that one closes (`disconnect(from:)`), then takes over
    /// on its next call and says at once what the closed one was saying.
    func connect(to service: LANSharedTabsService) {
        guard lanService == nil else { return }
        lanService = service
        announce = { [weak service, weak self] dashboardID, claim in
            service?.setAutomationAnnouncement(dashboardID: dashboardID, claim: claim, fingerprint: self?.fingerprint,
                                              isHeld: self?.isHeld ?? false)
        }
        sendHoldToRunner = { [weak service, weak self] runnerID, request in
            service?.sendAutomationHold(request, toDeviceID: runnerID) { problem in
                self?.holdRequestFinished(runnerDeviceID: runnerID, problem: problem)
            }
        }
        sendToRunner = { [weak service, weak self] runnerID, trigger in
            service?.sendForwardedWordTrigger(trigger, toDeviceID: runnerID) { problem in
                self?.handOffFinished(runnerDeviceID: runnerID, problem: problem)
            }
        }
        sendFireToRunner = { [weak service, weak self] runnerID, fire in
            service?.sendForwardedTriggerFire(fire, toDeviceID: runnerID) { problem in
                self?.handOffFinished(runnerDeviceID: runnerID, problem: problem)
            }
        }
        service.onForwardedWordTrigger = { [weak self] trigger in
            self?.receiveForwarded(trigger) ?? false
        }
        service.onForwardedTriggerFire = { [weak self] fire in
            self?.receiveForwardedFire(fire) ?? false
        }
        service.onAutomationHoldRequest = { [weak self] request in
            self?.receiveHold(request) ?? false
        }
        service.onForwardedButtonPress = { GraphAutomationRuntime.shared.receiveForwardedButtonPress($0) }
        service.automatedButtonIDs = { GraphAutomationRuntime.shared.automatedButtonIDs(onSharedTab: $0) }
        if let state {
            announced = (state.dashboardID, state.claim, fingerprint, isHeld)
            service.setAutomationAnnouncement(dashboardID: state.dashboardID, claim: state.claim, fingerprint: fingerprint,
                                              isHeld: isHeld)
        }
    }

    /// Whether `service` is the one this computer talks to the network through.
    func isConnected(to service: LANSharedTabsService) -> Bool {
        lanService === service
    }

    /// The window that owns `service` closed; a later `connect(to:)` takes over.
    func disconnect(from service: LANSharedTabsService) {
        guard lanService === service else { return }
        service.onForwardedWordTrigger = nil
        service.onForwardedTriggerFire = nil
        service.onAutomationHoldRequest = nil
        service.onForwardedButtonPress = nil
        service.automatedButtonIDs = nil
        lanService = nil
        announce = nil
        sendToRunner = nil
        sendFireToRunner = nil
        sendHoldToRunner = nil
        makeSeparate = nil
    }

    /// Has the host run what a button on `tab` starts, when the tab was joined from it. Nil when
    /// the press is this computer's own; otherwise the answer is what to show on the button, or nil.
    func pressOnHost(_ tab: DashboardTab, moduleID: UUID, button: ButtonConfig) -> Task<String?, Never>? {
        let runsHere = GraphAutomationRuntime.shared.hasAutomation(fromButton: button.id, module: moduleID, on: tab)
        guard SharedTabButtonPress.goesToHost(tab, hasAutomationHere: runsHere),
              let groupID = tab.syncGroupID, let hostID = tab.syncOwnerDeviceID else { return nil }
        let hostName = tab.syncOwnerDeviceName.isEmpty ? "The computer that shares this tab" : tab.syncOwnerDeviceName
        // The host isn't in sandbox mode just because this computer is: it would really send.
        guard !AutomationSandbox.shared.isOn else {
            AutomationSandbox.shared.log(.notSent, title: "Button tile", detail: "The press, to \(hostName)")
            return Task { nil }
        }
        let service = lanService
        return Task {
            let press = ForwardedButtonPress(groupID: groupID, moduleID: moduleID, buttonID: button.id)
            let result = await service?.sendButtonPress(press, toDeviceID: hostID, hostName: hostName)
                ?? .notDelivered("This dashboard isn\u{2019}t connected to other computers.")
            return SharedTabButtonPress.message(
                for: result, hostName: hostName, hasOwnCommands: !button.actions.isEmpty,
                isAutomatedOnHost: service?.automatedButtonIDsByJoinedGroupID[groupID]?.contains(button.id))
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

    /// A trigger only this computer received, while another computer runs the dashboard: that
    /// computer sends it.
    private func passFireToRunner(_ fire: ForwardedTriggerFire) {
        guard case .heldBy = decision,
              let runner = state?.runnerDeviceID,
              let dashboardID = state?.dashboardID else { return }
        var fire = fire
        fire.dashboardID = dashboardID
        sendFireToRunner?(runner, fire)
    }

    /// A hand-off to `runnerDeviceID` ended: nil when it took the trigger, or what went wrong.
    func handOffFinished(runnerDeviceID: String, problem: String?) {
        if let problem {
            lastHandOffFailure = (runnerDeviceID, problem)
        } else if lastHandOffFailure?.runnerDeviceID == runnerDeviceID {
            lastHandOffFailure = nil
        }
        refreshHandOffProblem()
    }

    private func refreshDifferentVersions() {
        var names: [String] = []
        if let dashboardID = state?.dashboardID, let fingerprint {
            names = Array(Set(peers.filter {
                $0.dashboardID == dashboardID && $0.deviceID != state?.deviceID
                    && $0.fingerprint != nil && $0.fingerprint != fingerprint
            }.map(\.deviceName))).sorted()
        }
        if names != differentVersionOn { differentVersionOn = names }
    }

    private func refreshHandOffProblem() {
        var problem: String?
        if case .heldBy(let name) = decision, let runner = state?.runnerDeviceID {
            if peers.first(where: { $0.deviceID == runner })?.takesHandOffs == false {
                problem = "\(name) runs an older Relay that can\u{2019}t take the triggers heard here. Update Relay on \(name)."
            } else if let failure = lastHandOffFailure, failure.runnerDeviceID == runner {
                problem = failure.problem
            }
        } else {
            lastHandOffFailure = nil
        }
        if problem != handOffProblem { handOffProblem = problem }
    }

    /// A trigger another computer received, to send from here. Refused (false) unless this
    /// computer runs that dashboard's automations.
    func receiveForwardedFire(_ fire: ForwardedTriggerFire) -> Bool {
        guard case .runs = decision,
              let dashboardID = state?.dashboardID,
              fire.dashboardID == dashboardID else { return false }
        return runtime.receiveForwardedTriggerFire(fire)
    }

    /// A word another computer heard, to send from here. Refused (false) unless this computer
    /// runs that dashboard's automations.
    func receiveForwarded(_ trigger: ForwardedWordTrigger) -> Bool {
        guard case .runs = decision,
              let dashboardID = state?.dashboardID,
              trigger.dashboardID == dashboardID else { return false }
        return runtime.receiveForwardedWordTrigger(trigger)
    }

    // MARK: Hold Automations

    /// Holds or resumes the automations, here or on the computer that runs them.
    func setHeld(_ held: Bool) {
        holdProblem = nil
        hold(held)
        if case .heldBy = decision { askRunnerToHold(held) }
        announceIfChanged()
    }

    /// The same press can arrive twice: every open dashboard window hears a Button tile's
    /// command. The second one doesn't undo the first.
    func toggleHeld() {
        let now = clock()
        if let lastHoldToggle, abs(now.timeIntervalSince(lastHoldToggle)) < 0.3 { return }
        lastHoldToggle = now
        setHeld(!isHeld)
    }

    /// For when the computer that runs the automations can't be told to hold: they run, held,
    /// here instead, and that computer stops sending once it sees this one's claim.
    func takeOverAndHold(now: Date = Date()) {
        holdProblem = nil
        hold(true)
        runHere(now: now)
    }

    func dismissHoldProblem() {
        holdProblem = nil
    }

    /// A linked computer asks to hold or resume. Refused (false) unless this computer runs that
    /// dashboard's automations.
    func receiveHold(_ request: AutomationHoldRequest) -> Bool {
        guard case .runs = decision,
              let dashboardID = state?.dashboardID,
              request.dashboardID == dashboardID else { return false }
        setHeld(request.isHeld)
        return true
    }

    /// The running computer took the request (nil), or what went wrong.
    func holdRequestFinished(runnerDeviceID: String, problem: String?) {
        guard let awaited = awaitedHold, awaited.runnerDeviceID == runnerDeviceID, let problem else { return }
        awaitedHold = nil
        if case .heldBy(let name) = decision, state?.runnerDeviceID == runnerDeviceID {
            holdProblem = AutomationHoldProblem(runnerName: name, wantedHeld: awaited.isHeld, reason: problem)
        }
        followRunnersHold()
    }

    private func hold(_ held: Bool) {
        if isHeld != held {
            isHeld = held
            heldSince = held ? clock() : nil
        }
        runtime.setAutomationsHeld(held)
    }

    private func askRunnerToHold(_ held: Bool) {
        guard let runner = state?.runnerDeviceID, let dashboardID = state?.dashboardID else { return }
        let until = clock().addingTimeInterval(Self.holdNewsSeconds)
        awaitedHold = (runner, held, until)
        sendHoldToRunner?(runner, AutomationHoldRequest(dashboardID: dashboardID, isHeld: held))
        // Believe the running computer after that, even if nothing on the network changes.
        schedule(Self.holdNewsSeconds) { [weak self] in self?.followRunnersHold() }
    }

    /// Shows what the computer that runs the automations says, except just after a press here.
    private func followRunnersHold() {
        guard case .heldBy = decision,
              let runner = peers.first(where: { $0.deviceID == state?.runnerDeviceID }) else {
            awaitedHold = nil
            return
        }
        if let awaited = awaitedHold, awaited.runnerDeviceID == runner.deviceID,
           awaited.isHeld != runner.isHeld, clock() < awaited.until {
            return
        }
        awaitedHold = nil
        if holdProblem?.wantedHeld == runner.isHeld { holdProblem = nil }
        hold(runner.isHeld)
    }

    /// `dashboardID` is nil when the open dashboard has no automations. `discovering` says this
    /// computer is looking for others on the network; `browsedAt` is when the network last
    /// answered (nil before it has).
    func update(
        deviceID: String,
        dashboardID: String?,
        fingerprint: String? = nil,
        peers: [AutomationPeerAnnouncement],
        discovering: Bool = false,
        browsedAt: Date? = nil,
        now: Date = Date()
    ) {
        self.fingerprint = fingerprint
        if state?.deviceID != deviceID {
            state = AutomationRunnerState(deviceID: deviceID)
        }
        self.peers = peers
        self.discovering = discovering
        if firstBrowseAt == nil { firstBrowseAt = browsedAt }
        let previous = state?.dashboardID
        state?.setDashboard(dashboardID)
        runtime.history?.setDashboard(dashboardID)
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
        let previous = self.decision
        if decision != self.decision {
            self.decision = decision
        }
        runtime.setRunnerHold(decision.holdReason)
        if case .heldBy = decision {
            // Held here, and it turns out another computer runs the automations (now): hold
            // them there too.
            if previous.heldBy == nil, let heldSince,
               clock().timeIntervalSince(heldSince) < Self.holdMovesWithinSeconds {
                askRunnerToHold(true)
            }
        } else if holdProblem != nil {
            holdProblem = nil
        }
        followRunnersHold()
        refreshHandOffProblem()
        refreshDifferentVersions()
        announceIfChanged()
    }

    private func announceIfChanged() {
        let next = (dashboardID: state?.dashboardID, claim: state?.claim, fingerprint: fingerprint, isHeld: isHeld)
        if announced?.dashboardID != next.dashboardID || announced?.claim != next.claim
            || announced?.fingerprint != next.fingerprint || announced?.isHeld != next.isHeld {
            announced = next
            announce?(next.dashboardID, next.claim)
        }
    }
}
