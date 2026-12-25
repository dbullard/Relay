import SwiftUI

// MARK: - Model

/// Settings for a "Planning Center LIVE" module: what's on now in Services LIVE for the
/// tab's plan, its countdown, what's next and the service clock, and optional buttons to run it.
struct PCOLiveModuleModel: Codable, Equatable {
    var countdownMode: PCOLiveCountdownMode
    var showsNext: Bool
    var showsServiceClock: Bool
    var showsController: Bool
    /// The item's Planning Center description under its title.
    var showsItemDetail: Bool
    /// Next, Back and Take control. Off unless chosen: they move LIVE for everyone.
    var showsControls: Bool
    /// The countdown turns amber this many seconds before zero (0 turns it off).
    var warningSeconds: Int
    /// How often to ask Planning Center while LIVE runs.
    var updateIntervalSeconds: Int

    static let updateIntervalChoices = [2, 3, 5, 10]
    static let warningChoices = [0, 10, 15, 30, 60, 120]

    init(
        countdownMode: PCOLiveCountdownMode = .fullItemLength,
        showsNext: Bool = true,
        showsServiceClock: Bool = true,
        showsController: Bool = true,
        showsItemDetail: Bool = false,
        showsControls: Bool = false,
        warningSeconds: Int = 30,
        updateIntervalSeconds: Int = 5
    ) {
        self.countdownMode = countdownMode
        self.showsNext = showsNext
        self.showsServiceClock = showsServiceClock
        self.showsController = showsController
        self.showsItemDetail = showsItemDetail
        self.showsControls = showsControls
        self.warningSeconds = warningSeconds
        self.updateIntervalSeconds = updateIntervalSeconds
        clamp()
    }

    private enum CodingKeys: String, CodingKey {
        case countdownMode, showsNext, showsServiceClock, showsController, showsItemDetail, showsControls
        case warningSeconds, updateIntervalSeconds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        countdownMode = (try? c.decodeIfPresent(PCOLiveCountdownMode.self, forKey: .countdownMode)) ?? .fullItemLength
        showsNext = (try? c.decodeIfPresent(Bool.self, forKey: .showsNext)) ?? true
        showsServiceClock = (try? c.decodeIfPresent(Bool.self, forKey: .showsServiceClock)) ?? true
        showsController = (try? c.decodeIfPresent(Bool.self, forKey: .showsController)) ?? true
        showsItemDetail = (try? c.decodeIfPresent(Bool.self, forKey: .showsItemDetail)) ?? false
        showsControls = (try? c.decodeIfPresent(Bool.self, forKey: .showsControls)) ?? false
        warningSeconds = (try? c.decodeIfPresent(Int.self, forKey: .warningSeconds)) ?? 30
        updateIntervalSeconds = (try? c.decodeIfPresent(Int.self, forKey: .updateIntervalSeconds)) ?? 5
        clamp()
    }

    mutating func clamp() {
        warningSeconds = min(max(warningSeconds, 0), 600)
        updateIntervalSeconds = min(max(updateIntervalSeconds, Int(PCOLiveStatusService.fastestInterval)), 30)
    }

    /// How the countdown is drawn for a number of seconds left.
    enum Urgency: Equatable { case normal, warning, overrun }

    func urgency(remaining: Int?) -> Urgency {
        guard let remaining else { return .normal }
        if remaining < 0 { return .overrun }
        if warningSeconds > 0 && remaining <= warningSeconds { return .warning }
        return .normal
    }
}

// MARK: - Plugin

struct PCOLiveModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .pcoLive(PCOLiveModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        AnyView(PCOLiveTileView(tab: tab.wrappedValue, module: module.wrappedValue, isLiveMode: isLiveMode))
    }
}

// MARK: - Tile

/// Now / countdown / next / service clock for the tab's plan, from `PCOLiveStatusService`.
/// Drawn in Relay's own style (not Planning Center's), as the Developer Terms ask.
struct PCOLiveTileView: View {
    let tab: DashboardTab
    let module: DashboardModuleModel
    /// Dashboard Live Mode: the buttons do nothing while the dashboard is being edited.
    let isLiveMode: Bool

    @ObservedObject private var live = PCOLiveStatusService.shared
    @AppStorage("dashboard_pco_connected") private var isSignedIn: Bool = false
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering

    private var model: PCOLiveModuleModel {
        if case .pcoLive(let m) = module.kind { return m }
        return PCOLiveModuleModel()
    }

    private var planKey: String? {
        guard let serviceTypeID = tab.serviceTypeID?.trimmingCharacters(in: .whitespacesAndNewlines), !serviceTypeID.isEmpty,
              let planID = tab.planID?.trimmingCharacters(in: .whitespacesAndNewlines), !planID.isEmpty else { return nil }
        return PCOLiveStatusService.key(serviceTypeID: serviceTypeID, planID: planID)
    }

    /// Changes whenever the subscription should restart.
    private var subscriptionID: String? {
        guard !isLANSnapshotRendering, isSignedIn, let planKey else { return nil }
        return "\(planKey)|\(model.updateIntervalSeconds)"
    }

    var body: some View {
        Group {
            if !isSignedIn && !isLANSnapshotRendering {
                ModuleEmptyState("Sign in to Planning Center", systemImage: "person.crop.circle.badge.exclamationmark",
                                 hint: "Settings › Planning Center. LIVE uses the same sign-in as the rundown.")
            } else if let planKey {
                content(planKey: planKey)
            } else {
                ModuleEmptyState("No plan chosen", systemImage: "calendar.badge.exclamationmark",
                                 hint: "Choose a service type and plan in Tab Settings.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: subscriptionID) {
            guard subscriptionID != nil, let planKey, let parts = PCOLiveStatusService.parts(of: planKey) else { return }
            let token = live.subscribe(
                serviceTypeID: parts.serviceTypeID,
                planID: parts.planID,
                interval: TimeInterval(model.updateIntervalSeconds)
            )
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
            live.unsubscribe(token)
        }
        .task(id: isSignedIn && showsControls) {
            guard !isLANSnapshotRendering else { return }
            if !isSignedIn {
                live.forgetMyPersonID()
            } else if showsControls {
                await live.refreshMyPersonID()
            }
        }
    }

    /// Never on pages sent to browsers: those only show the dashboard.
    private var showsControls: Bool { model.showsControls && !isLANSnapshotRendering }

    @ViewBuilder
    private func content(planKey: String) -> some View {
        if showsControls, let state = live.state(for: planKey) {
            VStack(spacing: 0) {
                status(planKey: planKey)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                PCOLiveControlBar(
                    planKey: planKey, state: state,
                    nextTitle: PCOLiveClock.readout(
                        state: state, outline: live.outline(for: planKey), mode: .fullItemLength, now: Date()
                    )?.next?.title,
                    isLiveMode: isLiveMode
                )
            }
        } else {
            status(planKey: planKey)
        }
    }

    @ViewBuilder
    private func status(planKey: String) -> some View {
        let state = live.state(for: planKey)
        let outline = live.outline(for: planKey)
        let error = live.lastErrors[planKey]
        let staleAfter = TimeInterval(max(model.updateIntervalSeconds, Int(PCOLiveStatusService.idleInterval))) * 3

        Group {
            if let state, state.isRunning {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let serverNow = context.date.addingTimeInterval(PCOClient.serverClockOffset)
                    if let readout = PCOLiveClock.readout(state: state, outline: outline, mode: model.countdownMode, now: serverNow) {
                        PCOLiveRunningView(model: model, state: state, readout: readout, now: context.date)
                    }
                }
            } else if state != nil {
                notRunningView(outline: outline)
            } else if let error {
                ModuleEmptyState("Can't reach Planning Center LIVE", systemImage: "wifi.exclamationmark",
                                 hint: Self.shortError(error))
            } else {
                ModuleEmptyState("Checking LIVE…", systemImage: "dot.radiowaves.left.and.right")
            }
        }
        .liveDataStatus(
            isConnected: error == nil || state == nil,
            lastUpdate: live.lastSuccessAt[planKey],
            staleAfter: state == nil || isLANSnapshotRendering ? nil : staleAfter,
            reason: error.map(Self.shortError)
        )
    }

    private func notRunningView(outline: PCOLivePlanOutline?) -> some View {
        let first = outline?.serviceTimes.first.flatMap { time in time.itemIDs.first.flatMap { outline?.item($0) } }
        return VStack(alignment: .leading, spacing: 6) {
            PCOLiveBadge(isRunning: false)
            Text("LIVE isn't running")
                .font(.headline)
            Text("Shows here when someone runs this plan in Planning Center LIVE.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.showsNext, let first {
                Divider().padding(.vertical, 2)
                PCOLiveNextRow(title: first.title, lengthSeconds: first.lengthSeconds, label: "First")
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The first line of a Planning Center error, without the URL path detail.
    nonisolated static func shortError(_ text: String) -> String {
        let first = text.split(separator: "\n").first.map(String.init) ?? text
        if first.hasPrefix("HTTP 401") || first.hasPrefix("HTTP 403") {
            return "Planning Center refused the request. Sign in again, or check you can view this plan's LIVE."
        }
        if first.hasPrefix("HTTP 404") { return "Planning Center has no LIVE for this plan." }
        if first.hasPrefix("HTTP 429") { return "Planning Center asked Relay to slow down; it'll retry." }
        return first
    }
}

// MARK: - Buttons

/// Back and Next while the signed-in person controls LIVE; otherwise who does, and Take control.
private struct PCOLiveControlBar: View {
    let planKey: String
    let state: PCOLiveState
    let nextTitle: String?
    let isLiveMode: Bool

    @ObservedObject private var live = PCOLiveStatusService.shared
    @State private var confirmsTakeOver = false

    private var isBusy: Bool { live.busyKeys.contains(planKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = live.commandErrors[planKey] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            HStack(spacing: 8) { controls }
                .disabled(!isLiveMode || isBusy)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(isLiveMode ? "" : "Works in Live Mode")
    }

    @ViewBuilder
    private var controls: some View {
        switch PCOLiveControl(state: state, myPersonID: live.myPersonID) {
        case .unknown:
            note("Checking who\u{2019}s signed in\u{2026}")
        case .mine:
            Button { press(.previous) } label: {
                Label("Back", systemImage: "chevron.left").labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(!state.isRunning)
            Button { press(.next) } label: {
                HStack(spacing: 6) {
                    if isBusy { ProgressView().controlSize(.small) }
                    Text(nextTitle.map { "Next: \($0)" } ?? "Next")
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.right")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityLabel(nextTitle.map { "Next: \($0)" } ?? "Next")
            Button { press(.releaseControl) } label: {
                Label("Release control", systemImage: "hand.raised.slash").labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .help("Release control, so someone else can run LIVE")
        case .nobody(let canTake):
            note("Nobody controls LIVE")
            if canTake { takeButton { press(.takeControl) } }
        case .someoneElse(let name, let canTake):
            note("\(name) controls LIVE")
            if canTake {
                takeButton { confirmsTakeOver = true }
                    .confirmationDialog("Take control from \(name)?", isPresented: $confirmsTakeOver, titleVisibility: .visible) {
                        Button("Take control") { press(.takeControl) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("They won\u{2019}t be able to move LIVE until you release control.")
                    }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func takeButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isBusy { ProgressView().controlSize(.small) }
                Text("Take control")
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .fixedSize()
    }

    private func press(_ command: PCOLiveCommand) {
        guard isLiveMode, !isBusy else { return }
        let seen = state
        Task { await live.perform(command, for: planKey, seen: seen) }
    }
}

// MARK: - Pieces

private struct PCOLiveBadge: View {
    let isRunning: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isRunning ? Color.red : Color.secondary)
                .frame(width: 7, height: 7)
            Text("LIVE")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
        }
        .foregroundStyle(isRunning ? Color.primary : Color.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isRunning ? "LIVE running" : "LIVE not running")
    }
}

private struct PCOLiveNextRow: View {
    let title: String
    let lengthSeconds: Int
    var label: String = "Next"

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if lengthSeconds > 0 {
                Text(PCOLiveClock.format(seconds: lengthSeconds))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PCOLiveRunningView: View {
    let model: PCOLiveModuleModel
    let state: PCOLiveState
    let readout: PCOLiveReadout
    let now: Date

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // Drop the extras first when the tile is short.
            let showsDetail = model.showsItemDetail && size.height >= 220 && !(readout.current?.detail.isEmpty ?? true)
            let showsClock = model.showsServiceClock && size.height >= 170
            let showsNext = model.showsNext && size.height >= 120 && readout.next != nil
            let showsHeader = size.height >= 90
            let countdownSize = max(18, min(size.height * (showsNext || showsClock ? 0.30 : 0.45), size.width * 0.24, 160))

            VStack(alignment: .leading, spacing: 6) {
                if showsHeader { header }

                Text(readout.current?.title ?? "")
                    .font(.system(size: max(13, min(countdownSize * 0.38, 34)), weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .accessibilityLabel("Now: \(readout.current?.title ?? "")")

                countdown(size: countdownSize)

                if showsDetail, let detail = readout.current?.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                Spacer(minLength: 0)

                if showsNext, let next = readout.next {
                    Divider()
                    PCOLiveNextRow(title: next.title, lengthSeconds: next.lengthSeconds)
                }
                if showsClock { serviceClock }
            }
            .padding(10)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            PCOLiveBadge(isRunning: true)
            if let name = readout.serviceTimeName {
                Text(name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if model.showsController, let controller = state.controller, !controller.name.isEmpty {
                PCOLeaderAvatar(
                    leader: PCOItemLeaders.Leader(name: controller.name, photoURL: controller.photoURL),
                    size: 16,
                    tint: .secondary
                )
                Text(controller.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel("Run by \(controller.name)")
            }
        }
    }

    @ViewBuilder
    private func countdown(size: CGFloat) -> some View {
        let urgency = model.urgency(remaining: readout.remainingSeconds)
        let color: Color = {
            switch urgency {
            case .normal: return .primary
            case .warning: return .orange
            case .overrun: return .red
            }
        }()
        if let remaining = readout.remainingSeconds {
            Text(PCOLiveClock.format(seconds: remaining, signed: true))
                .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel(remaining < 0
                    ? "Over by \(PCOLiveClock.format(seconds: -remaining))"
                    : "\(PCOLiveClock.format(seconds: remaining)) left")
        } else if let elapsed = readout.itemElapsedSeconds {
            // No planned length: count up instead.
            Text(PCOLiveClock.format(seconds: max(0, elapsed)))
                .font(.system(size: size * 0.8, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel("\(PCOLiveClock.format(seconds: max(0, elapsed))) in, no planned length")
        }
    }

    private var serviceClock: some View {
        HStack(spacing: 10) {
            if let elapsed = readout.serviceElapsedSeconds, elapsed >= 0 {
                clockCell("In", PCOLiveClock.format(seconds: elapsed))
            }
            if let left = readout.serviceRemainingSeconds {
                clockCell(left >= 0 ? "Ends in" : "Past end", PCOLiveClock.format(seconds: abs(left)))
            }
            if let drift = readout.driftSeconds, abs(drift) >= 30 {
                clockCell(drift > 0 ? "Long" : "Short", PCOLiveClock.format(seconds: abs(drift)),
                          tint: drift > 0 ? .orange : .green)
            }
            Spacer(minLength: 0)
        }
    }

    private func clockCell(_ label: String, _ value: String, tint: Color = .secondary) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.monospacedDigit().weight(.medium))
                .foregroundStyle(tint == .secondary ? Color.primary : tint)
        }
        .accessibilityElement(children: .combine)
    }
}
