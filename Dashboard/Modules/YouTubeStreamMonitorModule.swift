import SwiftUI
import Combine

@MainActor
final class YouTubeStreamMonitorViewModel: ObservableObject {
    @Published private(set) var snapshot: YouTubeMonitorSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var pollingTask: Task<Void, Never>?
    private var currentConfigKey: String?

    func startMonitoring(model: YouTubeStreamMonitorModuleModel) {
        guard LiveStreamFeatureFlags.isEnabled else {
            stopMonitoring()
            return
        }

        let nextKey = configKey(for: model)
        guard nextKey != currentConfigKey else { return }

        let nextBroadcastID = model.selectedBroadcastID?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep the last snapshot across poll-setting changes, but never show another broadcast's numbers.
        stopMonitoring(clearSnapshot: snapshot != nil && snapshot?.broadcastID != nextBroadcastID)
        currentConfigKey = nextKey

        guard let broadcastID = nextBroadcastID,
              !broadcastID.isEmpty else {
            snapshot = nil
            errorMessage = nil
            isLoading = false
            return
        }

        pollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.loadSnapshot(broadcastID: broadcastID)
                do {
                    try await Task.sleep(nanoseconds: UInt64(model.clampedPollIntervalSeconds * 1_000_000_000))
                } catch {
                    break
                }
            }
        }
    }

    func stopMonitoring(clearSnapshot: Bool = true) {
        pollingTask?.cancel()
        pollingTask = nil
        currentConfigKey = nil
        isLoading = false
        errorMessage = nil
        if clearSnapshot {
            snapshot = nil
        }
    }

    private func loadSnapshot(broadcastID: String) async {
        isLoading = snapshot == nil
        do {
            let client = try makeClient()
            let snapshot = try await client.fetchMonitorSnapshot(broadcastID: broadcastID)
            guard !Task.isCancelled else { return }
            self.snapshot = snapshot
            self.errorMessage = nil
            self.isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
            self.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            self.isLoading = false
        }
    }

    private func configKey(for model: YouTubeStreamMonitorModuleModel) -> String {
        [
            model.selectedBroadcastID ?? "",
            String(Int(model.clampedPollIntervalSeconds)),
            String(model.showHealthDetails)
        ].joined(separator: "::")
    }

    private func makeClient() throws -> YouTubeAPIClient {
        let tokenStore = YouTubeKeychainTokenStore()
        let configuration = try YouTubeOAuthConfiguration.load()
        let service = YouTubeOAuthService(configuration: configuration, tokenStore: tokenStore)
        return YouTubeAPIClient(oauthService: service, tokenStore: tokenStore)
    }
}

struct YouTubeStreamMonitorModuleView: View {
    @Binding var model: YouTubeStreamMonitorModuleModel
    let isLiveMode: Bool

    /// Shared with every other view of this tile (main window, screens), so it polls once.
    @StateObject private var lease = YouTubeMonitorLease()
    private var viewModel: YouTubeStreamMonitorViewModel { lease.viewModel }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.12, green: 0.13, blue: 0.16),
                            Color(red: 0.07, green: 0.08, blue: 0.10)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            content
                .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onAppear { lease.acquire(model: model) }
        .onDisappear { lease.release() }
        .onChange(of: model, initial: false) { _, newValue in
            lease.acquire(model: newValue)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !LiveStreamFeatureFlags.isEnabled {
            placeholder(
                systemImage: "testtube.2",
                title: "Live Stream Is Limited",
                message: "YouTube stream monitoring is a Preview feature. Turn on Preview features in Settings › Preview Features, then restart Relay."
            )
        } else if let message = missingConfigurationMessage {
            placeholder(
                systemImage: "key.slash",
                title: "YouTube OAuth Not Configured",
                message: message
            )
        } else if model.selectedBroadcastID?.isEmpty != false {
            placeholder(
                systemImage: "dot.radiowaves.left.and.right",
                title: "No Broadcast Selected",
                message: "Open module settings, connect YouTube, and choose a live broadcast to monitor."
            )
        } else if let snapshot = viewModel.snapshot {
            // Keep the last good values on screen; dim and badge them when a poll fails or goes quiet.
            liveContent(snapshot: snapshot)
                .liveDataStatus(
                    isConnected: viewModel.errorMessage == nil,
                    lastUpdate: snapshot.lastUpdatedAt,
                    staleAfter: model.clampedPollIntervalSeconds * 3,
                    reason: viewModel.errorMessage,
                    badgeFont: .caption2
                )
        } else if let message = viewModel.errorMessage {
            // Only when nothing has loaded yet.
            placeholder(
                systemImage: "exclamationmark.triangle",
                title: "Unable To Load Stream",
                message: message
            )
        } else {
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                Text(viewModel.isLoading ? "Loading YouTube stream…" : "Waiting for data…")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.78))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func liveContent(snapshot: YouTubeMonitorSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("YouTube", systemImage: "play.rectangle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white.opacity(0.74))
                    Text(snapshot.broadcastTitle)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                statusPill(snapshot.liveState)
            }

            HStack(spacing: 12) {
                let viewerValue = snapshot.viewerCount
                    .flatMap { Self.numberFormatter.string(from: NSNumber(value: $0)) }
                    ?? "Unavailable"

                metricCard(
                    label: "Viewers",
                    value: viewerValue,
                    accent: Color(red: 0.89, green: 0.18, blue: 0.15)
                )
                metricCard(
                    label: "Health",
                    value: snapshot.healthState.title,
                    accent: color(for: snapshot.healthState)
                )
            }

            if model.showHealthDetails, let summary = snapshot.healthSummary, !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.76))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Text("Updated \(snapshot.lastUpdatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.58))

                Spacer(minLength: 8)

                if let url = snapshot.deepLinkURL, !isLiveMode {
                    Button {
                        open(url: url)
                    } label: {
                        Label("Open", systemImage: "safari")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func placeholder(systemImage: String, title: String, message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.72))
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.72))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(12)
    }

    private func statusPill(_ liveState: YouTubeMonitorSnapshot.LiveState) -> some View {
        Text(liveState.title.uppercased())
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(color(for: liveState))
            )
    }

    private func metricCard(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.white.opacity(0.6))
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(accent.opacity(0.45), lineWidth: 1)
        )
    }

    private func color(for liveState: YouTubeMonitorSnapshot.LiveState) -> Color {
        switch liveState {
        case .live:
            return Color(red: 0.90, green: 0.19, blue: 0.16)
        case .starting:
            return Color.orange
        case .offline, .ended:
            return Color.white.opacity(0.18)
        case .error:
            return Color.red.opacity(0.8)
        }
    }

    private func color(for healthState: YouTubeMonitorSnapshot.HealthState) -> Color {
        switch healthState {
        case .good:
            return Color.green
        case .warning:
            return Color.orange
        case .bad:
            return Color.red
        case .unknown:
            return Color.white.opacity(0.22)
        }
    }

    private var missingConfigurationMessage: String? {
        do {
            _ = try YouTubeOAuthConfiguration.load()
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func open(url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()
}

struct YouTubeStreamMonitorSettingsView: View {
    @Binding var model: YouTubeStreamMonitorModuleModel
    let onPersist: () -> Void

    @State private var accountTitle: String = ""
    @State private var broadcastChoices: [YouTubeBroadcastChoice] = []
    @State private var isLoadingChoices = false
    @State private var errorMessage: String?

    private let tokenStore = YouTubeKeychainTokenStore()

    /// The Broadcast section's one footnote, when there is something to explain.
    private var broadcastFootnote: String? {
        if !LiveStreamFeatureFlags.isEnabled {
            return "YouTube stream monitoring is a Preview feature. Turn on Preview features in Settings › Preview Features, then restart Relay."
        }
        if configurationError != nil { return nil }
        if !isConnected {
            return "Connect YouTube in Settings › Live Stream, then return here to choose a broadcast."
        }
        if broadcastChoices.isEmpty && !isLoadingChoices {
            return "No active or upcoming YouTube broadcasts were found for this account."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection("Broadcast", footnote: broadcastFootnote) {
                if !LiveStreamFeatureFlags.isEnabled {
                    EmptyView()
                } else if let configurationError = configurationError {
                    Text(configurationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(isConnected ? Color.green : Color.red)
                            .frame(width: 8, height: 8)

                        Text(connectionLabel)
                            .foregroundStyle(isConnected ? .primary : .secondary)

                        Spacer(minLength: 0)
                    }

                    ModuleSettingsRow("Broadcast") {
                        Picker("Broadcast", selection: Binding(
                            get: { model.selectedBroadcastID ?? "" },
                            set: { newValue in
                                applySelection(broadcastID: newValue.isEmpty ? nil : newValue)
                            }
                        )) {
                            Text("None").tag("")
                            ForEach(availableBroadcastChoices) { choice in
                                Text("\(choice.title) • \(choice.subtitle)").tag(choice.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                    .disabled(!isConnected)

                    Button {
                        loadBroadcastChoices()
                    } label: {
                        if isLoadingChoices {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Label("Refresh broadcasts", systemImage: "arrow.clockwise")
                        }
                    }
                    .dashboardLinkButtonStyle()
                    .disabled(!isConnected || isLoadingChoices)
                }
            }

            ModuleSettingsSection("Display") {
                ModuleSettingsRow("Poll every") {
                    Text("\(Int(model.clampedPollIntervalSeconds)) sec")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("Poll every", value: pollBinding, in: 10...60, step: 5)
                        .labelsHidden()
                }

                Toggle("Show health details", isOn: Binding(
                    get: { model.showHealthDetails },
                    set: { newValue in
                        model.showHealthDetails = newValue
                        onPersist()
                    }
                ))

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .task {
            await refreshConnectionState()
            if isConnected {
                loadBroadcastChoices()
            }
        }
    }

    private var pollBinding: Binding<Double> {
        Binding(
            get: { model.clampedPollIntervalSeconds },
            set: { newValue in
                model.pollIntervalSeconds = min(max(newValue, 10), 60)
                onPersist()
            }
        )
    }

    private var isConnected: Bool {
        tokenStore.loadTokens() != nil
    }

    private var connectionLabel: String {
        if !accountTitle.isEmpty {
            return "Connected as \(accountTitle)"
        }
        return isConnected ? "Connected to YouTube" : "Not connected"
    }

    private var configurationError: String? {
        do {
            _ = try YouTubeOAuthConfiguration.load()
            return nil
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private var availableBroadcastChoices: [YouTubeBroadcastChoice] {
        guard let selectedID = model.selectedBroadcastID,
              !selectedID.isEmpty,
              !broadcastChoices.contains(where: { $0.id == selectedID }) else {
            return broadcastChoices
        }

        let title = model.selectedBroadcastTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = (title?.isEmpty == false) ? title! : "Selected broadcast"
        let preservedChoice = YouTubeBroadcastChoice(
            id: selectedID,
            title: fallbackTitle,
            state: .upcoming,
            scheduledStartTime: nil,
            boundStreamID: model.selectedStreamID
        )

        return [preservedChoice] + broadcastChoices
    }

    private func loadBroadcastChoices() {
        guard isConnected else { return }
        isLoadingChoices = true
        errorMessage = nil

        Task {
            do {
                let client = try makeClient()
                let choices = try await client.fetchBroadcastChoices()
                await MainActor.run {
                    broadcastChoices = choices
                    if model.selectedBroadcastID == nil,
                       let autoChoice = choices.first(where: { $0.state == .live }) ?? (choices.count == 1 ? choices.first : nil) {
                        applySelection(broadcastID: autoChoice.id)
                    }
                    isLoadingChoices = false
                }
            } catch {
                await MainActor.run {
                    isLoadingChoices = false
                    errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
    }

    private func applySelection(broadcastID: String?) {
        model.selectedBroadcastID = broadcastID
        if let broadcastID, let choice = broadcastChoices.first(where: { $0.id == broadcastID }) {
            model.selectedBroadcastTitle = choice.title
            model.selectedStreamID = choice.boundStreamID
        } else {
            model.selectedBroadcastTitle = nil
            model.selectedStreamID = nil
        }
        onPersist()
    }

    private func refreshConnectionState() async {
        guard isConnected else {
            await MainActor.run {
                accountTitle = ""
            }
            return
        }

        do {
            let client = try makeClient()
            let channel = try await client.fetchCurrentChannel()
            await MainActor.run {
                accountTitle = channel?.title ?? ""
            }
        } catch {
            await MainActor.run {
                accountTitle = ""
                errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func makeClient() throws -> YouTubeAPIClient {
        let configuration = try YouTubeOAuthConfiguration.load()
        let service = YouTubeOAuthService(configuration: configuration, tokenStore: tokenStore)
        return YouTubeAPIClient(oauthService: service, tokenStore: tokenStore)
    }
}

enum YouTubeStreamMonitorModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .youtubeStreamMonitor(YouTubeStreamMonitorModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        let modelBinding = Binding<YouTubeStreamMonitorModuleModel>(
            get: {
                if case .youtubeStreamMonitor(let model) = module.wrappedValue.kind {
                    return model
                }
                return YouTubeStreamMonitorModuleModel()
            },
            set: { newValue in
                var updated = module.wrappedValue
                updated.kind = .youtubeStreamMonitor(newValue)
                module.wrappedValue = updated
            }
        )

        return AnyView(YouTubeStreamMonitorModuleView(model: modelBinding, isLiveMode: isLiveMode))
    }
}

// MARK: - Shared monitors

/// One YouTube monitor per tile, shared by every view of it (main window, screens), so a tile
/// shown twice polls once. It stops with its last view.
@MainActor
final class YouTubeMonitorPool {
    static let shared = YouTubeMonitorPool()

    private var entries: [UUID: (viewModel: YouTubeStreamMonitorViewModel, holders: Int)] = [:]

    func acquire(model: YouTubeStreamMonitorModuleModel) -> YouTubeStreamMonitorViewModel {
        let viewModel: YouTubeStreamMonitorViewModel
        if let entry = entries[model.id] {
            entries[model.id] = (entry.viewModel, entry.holders + 1)
            viewModel = entry.viewModel
        } else {
            viewModel = YouTubeStreamMonitorViewModel()
            entries[model.id] = (viewModel, 1)
        }
        viewModel.startMonitoring(model: model)
        return viewModel
    }

    func release(modelID: UUID) {
        guard let entry = entries[modelID] else { return }
        if entry.holders > 1 {
            entries[modelID] = (entry.viewModel, entry.holders - 1)
        } else {
            entries[modelID] = nil
            entry.viewModel.stopMonitoring(clearSnapshot: false)
        }
    }

    func holders(of modelID: UUID) -> Int {
        entries[modelID]?.holders ?? 0
    }
}

/// A tile view's hold on its shared monitor. Republishes the monitor's changes.
@MainActor
final class YouTubeMonitorLease: ObservableObject {
    private let pool: YouTubeMonitorPool
    private var held: YouTubeStreamMonitorViewModel?
    private var modelID: UUID?
    private var forwarding: AnyCancellable?
    private lazy var idle = YouTubeStreamMonitorViewModel()

    init(pool: YouTubeMonitorPool? = nil) {
        self.pool = pool ?? .shared
    }

    var viewModel: YouTubeStreamMonitorViewModel { held ?? idle }

    /// Holds the monitor for `model`, or passes changed settings on to the one already held.
    func acquire(model: YouTubeStreamMonitorModuleModel) {
        if let held, modelID == model.id {
            held.startMonitoring(model: model)
            return
        }
        release()
        let viewModel = pool.acquire(model: model)
        held = viewModel
        modelID = model.id
        forwarding = viewModel.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        objectWillChange.send()
    }

    func release() {
        guard let modelID else { return }
        forwarding = nil
        held = nil
        self.modelID = nil
        pool.release(modelID: modelID)
        objectWillChange.send()
    }
}
