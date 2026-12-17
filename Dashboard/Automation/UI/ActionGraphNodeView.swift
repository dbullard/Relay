//
//  ActionGraphNodeView.swift
//  Relay
//
//  Created by David Bullard on 1/13/26.
//


import SwiftUI
import Combine

// MARK: - Action Node Metadata

/// Centralized metadata for graph Action nodes.
/// Keeps `GraphDashboardView` from accumulating switch statements.
enum DashboardActionKind: String, CaseIterable {
    case sendAllConsoles = "action.sendAllConsoles"
    case oscSend = "action.oscSend"
    case notify = "action.notify"
    case lanNotify = "action.lanNotify"
    case appControl = "action.appControl"
    case midiSend = "action.midiSend"
    case proPresenterTrigger = "action.proPresenterTrigger"
    case resolumeTrigger = "action.resolumeTrigger"
    case smartLightControl = "action.smartLightControl"
    case shureSend = "action.shureSend"
    case sennheiserSend = "action.sennheiserSend"
    case klang = "action.klang"
    case musicPlayer = "action.musicPlayer"
    case companion = "action.companion"

    init?(key: String) {
        self.init(rawValue: key)
    }

    var title: String {
        switch self {
        case .sendAllConsoles: return "Send to All Consoles"
        case .oscSend: return "OSC Send"
        case .notify: return "Notify"
        case .lanNotify: return "LAN Notification"
        case .appControl: return "In-App Action"
        case .midiSend: return "MIDI Send"
        case .proPresenterTrigger: return "ProPresenter Trigger"
        case .resolumeTrigger: return "Resolume"
        case .smartLightControl: return "Smart Light Control"
        case .shureSend: return "Shure Wireless"
        case .sennheiserSend: return "Sennheiser Wireless"
        case .klang: return "KLANG"
        case .musicPlayer: return "Music Player"
        case .companion: return "Companion"
        }
    }

    var subtitle: String {
        switch self {
        case .sendAllConsoles: return "Send snapshots/assignments to all connected consoles"
        case .oscSend: return "Send a custom OSC message"
        case .notify: return "Post an in-app notification"
        case .lanNotify: return "Send a notification to Relay peers on LAN"
        case .appControl: return "Control Relay UI and document actions"
        case .midiSend: return "Send MIDI note, CC, PC, or SysEx"
        case .proPresenterTrigger: return "Trigger a ProPresenter action"
        case .resolumeTrigger: return "Fire a Resolume clip or column"
        case .smartLightControl: return "Control smart lights, plugs, and scenes"
        case .shureSend: return "Send control commands to a Shure receiver"
        case .sennheiserSend: return "Send control commands to a Sennheiser receiver"
        case .klang: return "Cue, mute, level or snapshot commands for a KLANG processor"
        case .musicPlayer: return "Play, pause, skip, volume or fade Spotify or Apple Music"
        case .companion: return "Press a Companion button or set a Companion variable"
        }
    }

    var systemImage: String {
        switch self {
        case .sendAllConsoles: return "bolt.fill"
        case .oscSend: return "paperplane"
        case .notify: return "bell"
        case .lanNotify: return "wifi"
        case .appControl: return "macwindow.on.rectangle"
        case .midiSend: return "pianokeys"
        case .proPresenterTrigger: return "play.rectangle.on.rectangle"
        case .resolumeTrigger: return "square.grid.3x3.square"
        case .smartLightControl: return "lightbulb.2"
        case .shureSend: return "dot.radiowaves.left.and.right"
        case .sennheiserSend: return "dot.radiowaves.left.and.right"
        case .klang: return "headphones"
        case .musicPlayer: return "music.note"
        case .companion: return "square.grid.3x2"
        }
    }

    /// Shows a Preview badge on the node, matching the Add Node list.
    var isPreview: Bool {
        self == .companion
    }
}

/// Convenience helpers when you only have a raw key string.
struct DashboardActionDescriptor {
    static func kind(for key: String) -> DashboardActionKind? { DashboardActionKind(key: key) }
    static func title(for key: String) -> String { DashboardActionKind(key: key)?.title ?? "Action" }
    static func subtitle(for key: String) -> String { DashboardActionKind(key: key)?.subtitle ?? "" }
    static func systemImage(for key: String) -> String { DashboardActionKind(key: key)?.systemImage ?? "bolt.fill" }
}

/// Backwards-compatible pure helpers (mirrors older GraphDashboardView helpers).
@inline(__always) func actionTitle(for key: String) -> String {
    DashboardActionDescriptor.title(for: key)
}

@inline(__always) func actionSubtitle(for key: String) -> String {
    DashboardActionDescriptor.subtitle(for: key)
}

@inline(__always) func actionSystemImage(for key: String) -> String {
    DashboardActionDescriptor.systemImage(for: key)
}

///// Notification names for action nodes (keeps strings centralized).
//enum ActionNodeNotifications {
//    static let sendAllConsoles = Notification.Name("Relay.ActionNode.SendAllConsoles")
//    static let oscSend = Notification.Name("Relay.ActionNode.OSCSend")
//    static let notify = Notification.Name("Relay.ActionNode.Notify")
//    static let applyGraph = Notification.Name("Relay.ActionNode.ApplyGraph")
//}
//
///// Payload keys for ActionNodeNotifications userInfo dictionaries.
//enum ActionNodeUserInfoKeys {
//    static let nodeId = "nodeId"
//    static let includeAssignments = "includeAssignments"
//    static let includeSnapshots = "includeSnapshots"
//    static let staggerMs = "staggerMs"
//}

// MARK: - Trigger Notifications

/// Posted when a trigger node (ex: OSC Receive) fires and should execute downstream actions.
enum TriggerNodeNotifications {
    static let fired = Notification.Name("Relay.TriggerNode.Fired")
}

enum TriggerNodeUserInfoKeys {
    static let triggerNodeId = "triggerNodeId"
    static let source = "source"
    static let timestamp = "timestamp"
    static let payloadText = "payloadText"
    static let payloadNumber = "payloadNumber"
    static let payloadBoolean = "payloadBoolean"
    static let address = "address"
    static let localPort = "localPort"
}

/// Process-wide store of trigger-node fire stats keyed by node id.
/// Survives view re-mounts so a node's "Pressed: N • Last: …" stays accurate
/// when the user switches between Canvas and Automation views.
final class TriggerFireTracker: ObservableObject {
    static let shared = TriggerFireTracker()

    struct Stats: Equatable {
        var count: Int = 0
        var lastFiredAt: Date? = nil
    }

    @Published private(set) var stats: [UUID: Stats] = [:]

    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: TriggerNodeNotifications.fired,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleFired(note)
        }
    }

    private func handleFired(_ note: Notification) {
        guard let id = note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID else { return }
        var s = stats[id] ?? Stats()
        s.count += 1
        s.lastFiredAt = Date()
        stats[id] = s
    }

    func count(for id: UUID) -> Int { stats[id]?.count ?? 0 }
    func lastFired(for id: UUID) -> Date? { stats[id]?.lastFiredAt }
}

// MARK: - OSC Send Validation

struct OSCSendValidation {

    /// Ensure OSC address is non-empty and begins with a leading "/" without
    /// stripping characters while the user is still typing.
    static func normalizedAddress(_ raw: String) -> String {
        if raw.isEmpty { return "/" }
        return raw.hasPrefix("/") ? raw : "/" + raw
    }

    /// Trim whitespace; allow IPv4, IPv6 literals, or hostnames (lightweight check).
    /// This is intentionally permissive; transport layer should be the source of truth.
    static func normalizedHost(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Port must be non-zero to be useful.
    static func isPortValid(_ port: UInt16) -> Bool {
        port != 0
    }

    /// Minimal "can run" gate for UI.
    static func canRun(host: String, port: UInt16, address: String) -> Bool {
        let h = normalizedHost(host)
        if h.isEmpty { return false }
        if !isPortValid(port) { return false }
        let a = normalizedAddress(address)
        return !a.isEmpty && a.hasPrefix("/")
    }
}

struct NameRefreshDeviceOptionsEditor: View {
    @Binding var options: AppControlRefreshDeviceOptions
    @ObservedObject private var externalDevicesStore = ExternalDevicesStore.shared

    private var availableDevices: [ExternalDeviceConfig] {
        externalDevicesStore.devices
            .filter(\.isNameRefreshTarget)
            .sorted { lhs, rhs in
                if lhs.kind != rhs.kind {
                    return lhs.kind.displayName < rhs.kind.displayName
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Refresh Scope")
                .font(.caption2)
                .foregroundStyle(.secondary)

            GraphPicker("Refresh Scope", selection: $options.targetScope) {
                ForEach(AppControlRefreshDeviceOptions.TargetScope.allCases, id: \.self) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
            .graphPickerStyle(.menu)

            if options.targetScope == .selectedDevices {
                if availableDevices.isEmpty {
                    Text("No supported refresh targets are available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(availableDevices) { device in
                            Toggle(
                                device.nameRefreshTargetLabel,
                                isOn: Binding(
                                    get: { options.selectedDeviceIDs.contains(device.id) },
                                    set: { isSelected in
                                        var ids = options.selectedDeviceIDs.filter { $0 != device.id }
                                        if isSelected {
                                            ids.append(device.id)
                                        }
                                        options.selectedDeviceIDs = ids
                                    }
                                )
                            )
#if os(macOS)
                            .toggleStyle(GraphCheckboxToggleStyle())
#endif
                        }
                    }
                }
            }
        }
    }
}

/// A reusable SwiftUI view for graph-only Action nodes.
/// - Receives links (receiver nub on LEFT)
/// - Shows title/subtitle + Run button
/// - Hosts action-specific settings (Send All / Send OSC, etc.) via injected content.
enum ActionNodeWarningStyle {
    case warning
    case error
}

struct ActionGraphNodeView<Settings: View>: View {

    // Identity / display
    let nodeId: UUID
    let title: String
    let subtitle: String
    let systemImage: String
    let nodeTypeLabel: String
    let nodeTypeAccessibilityLabel: String
    let nodeTypeBadgeColor: Color
    let nodeTintColor: Color
    let isPreview: Bool

    // Selection / linking visuals
    let isSelected: Bool
    let isHoverReceiver: Bool
    let isLinkingTarget: Bool

    // Actions
    let onTapSelect: () -> Void
    let onRun: () -> Void

    // Settings UI (provided by caller)
    @ViewBuilder let settings: () -> Settings

    let warningText: String?
    let warningStyle: ActionNodeWarningStyle
    let isRunning: Bool
    let onDismissWarning: (() -> Void)?
    /// Result of the last run (OSC/HTTP/MIDI/Shure/Sennheiser), shown under the header.
    let runStatus: GraphActionRunStatus?
    let onDismissRunStatus: (() -> Void)?

    init(
        nodeId: UUID,
        title: String,
        subtitle: String,
        systemImage: String = "bolt.fill",
        nodeTypeLabel: String = "ACTION",
        nodeTypeAccessibilityLabel: String = "Action node",
        nodeTypeBadgeColor: Color = Color.green.opacity(0.22),
        nodeTintColor: Color = Color.green.opacity(0.10),
        isPreview: Bool = false,
        warningText: String? = nil,
        warningStyle: ActionNodeWarningStyle = .warning,
        isRunning: Bool = false,
        onDismissWarning: (() -> Void)? = nil,
        runStatus: GraphActionRunStatus? = nil,
        onDismissRunStatus: (() -> Void)? = nil,
        isSelected: Bool,
        isHoverReceiver: Bool,
        isLinkingTarget: Bool,
        onTapSelect: @escaping () -> Void,
        onRun: @escaping () -> Void,
        @ViewBuilder settings: @escaping () -> Settings
    ) {
        self.nodeId = nodeId
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.nodeTypeLabel = nodeTypeLabel
        self.nodeTypeAccessibilityLabel = nodeTypeAccessibilityLabel
        self.nodeTypeBadgeColor = nodeTypeBadgeColor
        self.nodeTintColor = nodeTintColor
        self.isPreview = isPreview
        self.warningText = warningText
        self.warningStyle = warningStyle
        self.isRunning = isRunning
        self.onDismissWarning = onDismissWarning
        self.runStatus = runStatus
        self.onDismissRunStatus = onDismissRunStatus
        self.isSelected = isSelected
        self.isHoverReceiver = isHoverReceiver
        self.isLinkingTarget = isLinkingTarget
        self.onTapSelect = onTapSelect
        self.onRun = onRun
        self.settings = settings
    }

    private var isActionRunning: Bool {
        isRunning || runStatus?.isRunning == true
    }

    var body: some View {
        GraphNodeChromeContainer(
            tint: nodeTintColor,
            border: Color.white.opacity(0.10),
            isSelected: isSelected,
            isHoverReceiver: isHoverReceiver,
            showsError: (warningStyle == .error && warningText != nil) || runStatus?.isFailure == true,
            leadingOverlay: AnyView(receiverNub)
        ) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow
                if let runStatus {
                    GraphActionRunStatusRow(status: runStatus, onDismiss: onDismissRunStatus)
                } else if let warningText {
                    GraphNodeMessageRow(text: warningText, isError: warningStyle == .error)
                }
                settings()
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { onTapSelect() }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(title) \(nodeTypeAccessibilityLabel.lowercased())"))
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .imageScale(.medium)
                .opacity(0.9)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.headline)

                    if let warningText {
                        Group {
                            if warningStyle == .error, let onDismissWarning {
                                Button(action: onDismissWarning) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(Color.red)
                                }
                                .buttonStyle(.plain)
                                .help("\(warningText)\n\nClick to dismiss warning.")
                                .accessibilityLabel("Dismiss warning")
                            } else {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(warningStyle == .error ? Color.red : Color.yellow)
                                    .help(warningText)
                                    .accessibilityLabel(warningText)
                            }
                        }
                    }

                    Text(nodeTypeLabel)
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(nodeTypeBadgeColor)
                        )
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(nodeTypeAccessibilityLabel)

                    if isPreview {
                        PreviewBadgeView(fontSize: 9, backgroundOpacity: 0.08, borderOpacity: 0.12)
                    }

                    Spacer(minLength: 0)
                }

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button(action: {
                #if DEBUG
                print("[ActionNode] Run tapped nodeId=\(nodeId) title=\(title)")
                #endif
                onRun()
            }) {
                HStack(spacing: 6) {
                    if isActionRunning {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(isRunning ? "Refreshing…" : (isActionRunning ? "Running…" : "Run"))
                        .font(.subheadline)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: GraphNodeStyleTokens.runButtonCornerRadius, style: .continuous)
                        .fill(Color.white.opacity(GraphNodeStyleTokens.runButtonFillOpacity))
                )
            }
            .buttonStyle(.plain)
            // Only the app-control refresh blocks re-running; a send in flight can be re-sent.
            .disabled(isLinkingTarget || isRunning)
        }
    }

    private var receiverNub: some View {
        Circle()
            .fill(isHoverReceiver ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.55))
            .frame(width: 10, height: 10)
            .overlay(
                Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
            )
            .offset(x: -5)
            .accessibilityLabel("Link input")
    }
}

// MARK: - Repeater (Utility) Node

struct RepeaterGraphNodeView<Settings: View>: View {
    private let utilityCategory: GraphNodeCategory = .utility

    let nodeId: UUID
    let outputCount: Int
    let connectedOutputCount: Int
    let isSelected: Bool
    let isHoverReceiver: Bool
    let isLinkingTarget: Bool
    let onTapSelect: () -> Void
    let onRun: () -> Void
    let onOutputDragChanged: ((Int, DragGesture.Value) -> Void)?
    let onOutputDragEnded: ((Int, DragGesture.Value) -> Void)?
    /// When set, the node shows a compact summary with this detail line instead of its
    /// settings (zoomed out). Ports and link dragging stay the same.
    let compactDetail: String?
    /// The full form's measured height, so the compact form keeps the same footprint.
    let compactFullHeight: CGFloat?

    @ViewBuilder let settings: () -> Settings

    init(
        nodeId: UUID,
        outputCount: Int,
        connectedOutputCount: Int,
        isSelected: Bool,
        isHoverReceiver: Bool,
        isLinkingTarget: Bool,
        onTapSelect: @escaping () -> Void,
        onRun: @escaping () -> Void,
        onOutputDragChanged: ((Int, DragGesture.Value) -> Void)? = nil,
        onOutputDragEnded: ((Int, DragGesture.Value) -> Void)? = nil,
        compactDetail: String? = nil,
        compactFullHeight: CGFloat? = nil,
        @ViewBuilder settings: @escaping () -> Settings
    ) {
        self.nodeId = nodeId
        self.outputCount = outputCount
        self.connectedOutputCount = connectedOutputCount
        self.isSelected = isSelected
        self.isHoverReceiver = isHoverReceiver
        self.isLinkingTarget = isLinkingTarget
        self.onTapSelect = onTapSelect
        self.onRun = onRun
        self.onOutputDragChanged = onOutputDragChanged
        self.onOutputDragEnded = onOutputDragEnded
        self.compactDetail = compactDetail
        self.compactFullHeight = compactFullHeight
        self.settings = settings
    }

    var body: some View {
        GraphNodeChromeContainer(
            contentPadding: compactDetail == nil ? GraphNodeStyleTokens.contentPadding : 12,
            tint: compactDetail == nil ? utilityCategory.tintColor : utilityCategory.compactTintColor,
            border: compactDetail == nil ? utilityCategory.borderColor : utilityCategory.compactBorderColor,
            isSelected: isSelected,
            isHoverReceiver: isHoverReceiver,
            leadingOverlay: AnyView(receiverNub),
            trailingOverlay: AnyView(outputNubs.overlay(outputHitTargets))
        ) {
            if let compactDetail {
                GraphNodeCompactSummary(
                    systemImage: "repeat",
                    title: "Repeater",
                    subtitle: "Utility",
                    detail: compactDetail,
                    accent: utilityCategory.accentColor,
                    minHeight: graphNodeCompactContentHeight(fullHeight: compactFullHeight, padding: 12)
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    headerRow
                    settings()
                }
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { onTapSelect() }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Repeater utility node"))
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "repeat")
                .imageScale(.medium)
                .opacity(0.9)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Repeater")
                        .font(.headline)

                    Text("UTILITY")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(utilityCategory.badgeColor)
                        )
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Utility node")

                    Spacer(minLength: 0)
                }

                Text("Repeat downstream actions with a delay.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button(action: {
                #if DEBUG
                print("[RepeaterNode] Run tapped nodeId=\(nodeId)")
                #endif
                onRun()
            }) {
                Text("Test")
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                            .fill(Color.white.opacity(GraphNodeStyleTokens.runButtonFillOpacity))
                    )
            }
            .buttonStyle(.plain)
            .disabled(isLinkingTarget)
        }
    }

    private var receiverNub: some View {
        Circle()
            .fill(isHoverReceiver ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.55))
            .frame(width: 10, height: 10)
            .overlay(
                Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
            )
            .offset(x: -5)
            .accessibilityLabel("Link input")
    }

    private var outputNubs: some View {
        let total = max(1, outputCount)
        return VStack(spacing: 14) {
            ForEach(0..<total, id: \.self) { index in
                let isFilled = index < connectedOutputCount
                ZStack {
                    Circle()
                        .fill(isFilled ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.70))
                        .frame(width: 10, height: 10)
                        .overlay(
                            Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
                        )

                    Text("\(index + 1)")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.black.opacity(0.75))
                }
            }
        }
        .padding(.trailing, -5)
        .allowsHitTesting(false)
        .accessibilityLabel("Link outputs")
    }

    private var outputHitTargets: some View {
        let total = max(1, outputCount)
        return VStack(spacing: 14) {
            ForEach(0..<total, id: \.self) { index in
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: 56, height: 22)
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2, coordinateSpace: .named("GraphSceneSpace"))
                            .onChanged { value in
                                onOutputDragChanged?(index, value)
                            }
                            .onEnded { value in
                                onOutputDragEnded?(index, value)
                            }
                    )
                    .accessibilityLabel("Link output")
            }
        }
        .padding(.trailing, -14)
        .offset(x: 14)
    }
}

struct DelayGraphNodeView<Settings: View>: View {
    private let utilityCategory: GraphNodeCategory = .utility

    let nodeId: UUID
    let isSelected: Bool
    let isHoverReceiver: Bool
    let isLinkingTarget: Bool
    let onTapSelect: () -> Void
    let onRun: () -> Void
    let onOutputDragChanged: ((DragGesture.Value) -> Void)?
    let onOutputDragEnded: ((DragGesture.Value) -> Void)?
    /// When set, the node shows a compact summary with this detail line instead of its
    /// settings (zoomed out). Ports and link dragging stay the same.
    let compactDetail: String?
    /// The full form's measured height, so the compact form keeps the same footprint.
    let compactFullHeight: CGFloat?
    @ViewBuilder let settings: () -> Settings

    init(
        nodeId: UUID,
        isSelected: Bool,
        isHoverReceiver: Bool,
        isLinkingTarget: Bool,
        onTapSelect: @escaping () -> Void,
        onRun: @escaping () -> Void,
        onOutputDragChanged: ((DragGesture.Value) -> Void)? = nil,
        onOutputDragEnded: ((DragGesture.Value) -> Void)? = nil,
        compactDetail: String? = nil,
        compactFullHeight: CGFloat? = nil,
        @ViewBuilder settings: @escaping () -> Settings
    ) {
        self.nodeId = nodeId
        self.isSelected = isSelected
        self.isHoverReceiver = isHoverReceiver
        self.isLinkingTarget = isLinkingTarget
        self.onTapSelect = onTapSelect
        self.onRun = onRun
        self.onOutputDragChanged = onOutputDragChanged
        self.onOutputDragEnded = onOutputDragEnded
        self.compactDetail = compactDetail
        self.compactFullHeight = compactFullHeight
        self.settings = settings
    }

    var body: some View {
        GraphNodeChromeContainer(
            contentPadding: compactDetail == nil ? GraphNodeStyleTokens.contentPadding : 12,
            tint: compactDetail == nil ? utilityCategory.tintColor : utilityCategory.compactTintColor,
            border: compactDetail == nil ? utilityCategory.borderColor : utilityCategory.compactBorderColor,
            isSelected: isSelected,
            isHoverReceiver: isHoverReceiver,
            leadingOverlay: AnyView(receiverNub),
            trailingOverlay: AnyView(outputNub.overlay(outputHitTarget))
        ) {
            if let compactDetail {
                GraphNodeCompactSummary(
                    systemImage: "clock.arrow.circlepath",
                    title: "Delay",
                    subtitle: "Utility",
                    detail: compactDetail,
                    accent: utilityCategory.accentColor,
                    minHeight: graphNodeCompactContentHeight(fullHeight: compactFullHeight, padding: 12)
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    headerRow
                    settings()
                }
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { onTapSelect() }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Delay utility node"))
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .imageScale(.medium)
                .opacity(0.9)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Delay")
                        .font(.headline)

                    Text("UTILITY")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(utilityCategory.badgeColor)
                        )
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Utility node")

                    Spacer(minLength: 0)
                }

                Text("Wait before passing a trigger downstream.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button(action: {
                #if DEBUG
                print("[DelayNode] Run tapped nodeId=\(nodeId)")
                #endif
                onRun()
            }) {
                Text("Test")
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                            .fill(Color.white.opacity(GraphNodeStyleTokens.runButtonFillOpacity))
                    )
            }
            .buttonStyle(.plain)
            .disabled(isLinkingTarget)
        }
    }

    private var receiverNub: some View {
        Circle()
            .fill(isHoverReceiver ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.55))
            .frame(width: 10, height: 10)
            .overlay(
                Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
            )
            .offset(x: -5)
            .accessibilityLabel("Link input")
    }

    private var outputNub: some View {
        Circle()
            .fill(Color.white.opacity(0.70))
            .frame(width: 10, height: 10)
            .overlay(
                Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
            )
            .padding(.trailing, -5)
            .allowsHitTesting(false)
            .accessibilityLabel("Link output")
    }

    private var outputHitTarget: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 56, height: 22)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("GraphSceneSpace"))
                    .onChanged { value in
                        onOutputDragChanged?(value)
                    }
                    .onEnded { value in
                        onOutputDragEnded?(value)
                    }
            )
            .padding(.trailing, -14)
            .offset(x: 14)
            .accessibilityLabel("Link output")
    }
}

struct ConditionGraphNodeView<Settings: View>: View {
    private let utilityCategory: GraphNodeCategory = .utility

    let nodeId: UUID
    let trueConnected: Bool
    let falseConnected: Bool
    let isSelected: Bool
    let isHoverReceiver: Bool
    let isLinkingTarget: Bool
    let onTapSelect: () -> Void
    let onRun: () -> Void
    let onOutputDragChanged: ((GraphAutomationTraversal.UtilityBranch, DragGesture.Value) -> Void)?
    let onOutputDragEnded: ((GraphAutomationTraversal.UtilityBranch, DragGesture.Value) -> Void)?
    let warningText: String?
    let warningStyle: ActionNodeWarningStyle
    let onDismissWarning: (() -> Void)?
    /// When set, the node shows a compact summary with this detail line instead of its
    /// settings (zoomed out). Ports and link dragging stay the same.
    var compactDetail: String? = nil
    /// The full form's measured height, so the compact form keeps the same footprint.
    var compactFullHeight: CGFloat? = nil
    @ViewBuilder let settings: () -> Settings

    var body: some View {
        GraphNodeChromeContainer(
            contentPadding: compactDetail == nil ? GraphNodeStyleTokens.contentPadding : 12,
            tint: compactDetail == nil ? utilityCategory.tintColor : utilityCategory.compactTintColor,
            border: compactDetail == nil ? utilityCategory.borderColor : utilityCategory.compactBorderColor,
            isSelected: isSelected,
            isHoverReceiver: isHoverReceiver,
            showsError: warningStyle == .error && warningText != nil,
            leadingOverlay: AnyView(receiverNub),
            trailingOverlay: AnyView(outputNubs.overlay(outputHitTargets))
        ) {
            if let compactDetail {
                GraphNodeCompactSummary(
                    systemImage: "arrow.triangle.branch",
                    title: "If / Else",
                    subtitle: "Utility",
                    detail: (warningText?.isEmpty == false) ? warningText : compactDetail,
                    accent: utilityCategory.accentColor,
                    minHeight: graphNodeCompactContentHeight(fullHeight: compactFullHeight, padding: 12)
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    headerRow

                    if let warningText, !warningText.isEmpty {
                        warningPill(text: warningText)
                    }

                    settings()
                }
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { onTapSelect() }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("If Else utility node"))
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .imageScale(.medium)
                .opacity(0.9)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("If / Else")
                        .font(.headline)

                    Text("UTILITY")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(utilityCategory.badgeColor)
                        )
                        .foregroundStyle(.secondary)

                    if isGraphConditionalsFeatureEnabled {
                        PreviewBadgeView(fontSize: 9, backgroundOpacity: 0.08, borderOpacity: 0.12)
                    }

                    Spacer(minLength: 0)
                }

                Text("Branch downstream flow using payload or variable values.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button(action: onRun) {
                Text("Test")
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                            .fill(Color.white.opacity(GraphNodeStyleTokens.runButtonFillOpacity))
                    )
            }
            .buttonStyle(.plain)
            .disabled(isLinkingTarget)
        }
    }

    private var receiverNub: some View {
        Circle()
            .fill(isHoverReceiver ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.55))
            .frame(width: 10, height: 10)
            .overlay(
                Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
            )
            .offset(x: -5)
    }

    private var outputNubs: some View {
        VStack(spacing: 14) {
            branchNub(title: "T", isConnected: trueConnected, tint: .green)
            branchNub(title: "F", isConnected: falseConnected, tint: .red)
        }
        .padding(.trailing, -5)
        .allowsHitTesting(false)
    }

    private func branchNub(title: String, isConnected: Bool, tint: Color) -> some View {
        ZStack {
            Circle()
                .fill(isConnected ? tint.opacity(0.95) : Color.white.opacity(0.70))
                .frame(width: 10, height: 10)
                .overlay(
                    Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
                )

            Text(title)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.black.opacity(0.75))
        }
    }

    private var outputHitTargets: some View {
        VStack(spacing: 14) {
            hitTarget(branch: .`true`)
            hitTarget(branch: .`false`)
        }
        .padding(.trailing, -14)
        .offset(x: 14)
    }

    private func hitTarget(branch: GraphAutomationTraversal.UtilityBranch) -> some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 56, height: 22)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("GraphSceneSpace"))
                    .onChanged { value in
                        onOutputDragChanged?(branch, value)
                    }
                    .onEnded { value in
                        onOutputDragEnded?(branch, value)
                    }
            )
    }

    private func warningPill(text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: warningStyle == .error ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.caption)
                .foregroundStyle(warningStyle == .error ? Color.red.opacity(0.95) : Color.orange.opacity(0.95))

            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)

            Spacer(minLength: 0)

            if let onDismissWarning {
                Button(action: onDismissWarning) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                .stroke(
                    warningStyle == .error ? Color.red.opacity(0.20) : Color.orange.opacity(0.18),
                    lineWidth: GraphNodeStyleTokens.borderStrokeWidth
                )
        )
    }
}

struct SmartLightGraphNodeView<Settings: View>: View {
    private let actionCategory: GraphNodeCategory = .actions

    let nodeId: UUID
    let successConnected: Bool
    let failureConnected: Bool
    let stateConnected: Bool
    let showOutputPorts: Bool
    let isSelected: Bool
    let isHoverReceiver: Bool
    let isLinkingTarget: Bool
    let warningText: String?
    let warningStyle: ActionNodeWarningStyle
    let isRunning: Bool
    let onDismissWarning: (() -> Void)?
    let onTapSelect: () -> Void
    let onRun: () -> Void
    let onOutputDragChanged: ((String, DragGesture.Value) -> Void)?
    let onOutputDragEnded: ((String, DragGesture.Value) -> Void)?
    @ViewBuilder let settings: () -> Settings

    var body: some View {
        GraphNodeChromeContainer(
            tint: actionCategory.tintColor,
            border: actionCategory.borderColor,
            isSelected: isSelected,
            isHoverReceiver: isHoverReceiver,
            leadingOverlay: AnyView(receiverNub),
            trailingOverlay: AnyView(outputNubs.overlay(outputHitTargets))
        ) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow

                if let warningText, !warningText.isEmpty {
                    warningPill(text: warningText)
                }

                settings()
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { onTapSelect() }
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Smart Light action node"))
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb.2")
                .imageScale(.medium)
                .opacity(0.9)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Smart Light Control")
                        .font(.headline)

                    Text("ACTION")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(actionCategory.badgeColor)
                        )
                        .foregroundStyle(.secondary)

                    if SmartLightFeatureFlags.isEnabled {
                        PreviewBadgeView(fontSize: 9, backgroundOpacity: 0.08, borderOpacity: 0.12)
                    }

                    Spacer(minLength: 0)
                }

                Text("Control smart lights, plugs, and scenes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button(action: onRun) {
                Text(isRunning ? "Running..." : "Run")
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                            .fill(Color.white.opacity(GraphNodeStyleTokens.runButtonFillOpacity))
                    )
            }
            .buttonStyle(.plain)
            .disabled(isLinkingTarget || isRunning)
        }
    }

    private var receiverNub: some View {
        Circle()
            .fill(isHoverReceiver ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.55))
            .frame(width: 10, height: 10)
            .overlay(
                Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
            )
            .offset(x: -5)
            .accessibilityLabel("Link input")
    }

    private var outputNubs: some View {
        VStack(spacing: 14) {
            if showOutputPorts || successConnected {
                branchNub(title: "S", isConnected: successConnected, tint: .green)
            }
            if showOutputPorts || failureConnected {
                branchNub(title: "F", isConnected: failureConnected, tint: .red)
            }
            if showOutputPorts || stateConnected {
                branchNub(title: "T", isConnected: stateConnected, tint: .blue)
            }
        }
        .padding(.trailing, -5)
        .allowsHitTesting(false)
        .accessibilityLabel("Action outputs")
    }

    private func branchNub(title: String, isConnected: Bool, tint: Color) -> some View {
        ZStack {
            Circle()
                .fill(isConnected ? tint.opacity(0.95) : Color.white.opacity(0.70))
                .frame(width: 10, height: 10)
                .overlay(
                    Circle().stroke(Color.black.opacity(0.55), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
                )

            Text(title)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.black.opacity(0.75))
        }
    }

    private var outputHitTargets: some View {
        VStack(spacing: 14) {
            if showOutputPorts || successConnected {
                hitTarget(kind: "success")
                    .help("Success — fires when the light command completes without error.")
            }
            if showOutputPorts || failureConnected {
                hitTarget(kind: "failure")
                    .help("Failure — fires when the command fails (unreachable, bad key, etc.).")
            }
            if showOutputPorts || stateConnected {
                hitTarget(kind: "currentState")
                    .help("State — fires after success and carries the device's current state (power, brightness, color).")
            }
        }
        .padding(.trailing, -14)
        .offset(x: 14)
    }

    private func hitTarget(kind: String) -> some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 56, height: 22)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named("GraphSceneSpace"))
                    .onChanged { value in
                        onOutputDragChanged?(kind, value)
                    }
                    .onEnded { value in
                        onOutputDragEnded?(kind, value)
                    }
            )
    }

    private func warningPill(text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: warningStyle == .error ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.caption)
                .foregroundStyle(warningStyle == .error ? Color.red.opacity(0.95) : Color.orange.opacity(0.95))

            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)

            Spacer(minLength: 0)

            if let onDismissWarning {
                Button(action: onDismissWarning) {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                .stroke(
                    warningStyle == .error ? Color.red.opacity(0.20) : Color.orange.opacity(0.18),
                    lineWidth: GraphNodeStyleTokens.borderStrokeWidth
                )
        )
    }
}

struct StableGraphTextField: View {
    let titleKey: LocalizedStringKey
    @Binding var text: String

    @State private var draftText: String = ""
    @State private var isEditing: Bool = false

    init(_ titleKey: LocalizedStringKey, text: Binding<String>) {
        self.titleKey = titleKey
        self._text = text
        self._draftText = State(initialValue: text.wrappedValue)
    }

    var body: some View {
        GraphTextField(
            titleKey,
            text: Binding(
                get: { draftText },
                set: { newValue in
                    draftText = newValue
                    text = newValue
                }
            ),
            onEditingChanged: { editing in
                isEditing = editing
                if !editing, draftText != text {
                    draftText = text
                }
            }
        )
        .textFieldStyle(.roundedBorder)
        .onChange(of: text, initial: true) { _, newValue in
            guard !isEditing else { return }
            if draftText != newValue {
                draftText = newValue
            }
        }
    }
}

struct DelayActionSettingsView: View {
    @Binding var delayMs: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Delay")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)

                GraphStepper(value: $delayMs, in: 0...10000, step: 50) {
                    EmptyView()
                }
                .labelsHidden()

                Text("\(delayMs) ms")
                    .font(.caption)
            }
        }
    }
}

struct RepeaterActionSettingsView: View {
    @Binding var outputCount: Int
    @Binding var repeatCount: Int
    @Binding var delayMs: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Outputs")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)

                GraphStepper(value: $outputCount, in: 1...8, step: 1) {
                    EmptyView()
                }
                .labelsHidden()

                Text("\(outputCount)")
                    .font(.caption)
            }

            HStack(spacing: 10) {
                Text("Repeats")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)

                GraphStepper(value: $repeatCount, in: 1...50, step: 1) {
                    EmptyView()
                }
                .labelsHidden()

                Text("\(repeatCount)x")
                    .font(.caption)
            }

            HStack(spacing: 10) {
                Text("Delay")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)

                GraphStepper(value: $delayMs, in: 0...5000, step: 50) {
                    EmptyView()
                }
                .labelsHidden()

                Text("\(delayMs) ms")
                    .font(.caption)
            }
        }
    }
}

// MARK: - Action Settings Subviews

/// Settings UI for the "Send to All Consoles" action.
/// Caller provides bindings so this view stays decoupled from the graph model.
struct SendAllActionSettingsView: View {
    @Binding var includeAssignments: Bool
    @Binding var includeSnapshots: Bool
    @Binding var staggerMs: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Include assignments", isOn: $includeAssignments)
                .toggleStyle(GraphSwitchToggleStyle())

            Toggle("Include snapshots", isOn: $includeSnapshots)
                .toggleStyle(GraphSwitchToggleStyle())

            HStack {
                Text("Stagger")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                GraphStepper(value: $staggerMs, in: 0...2000, step: 20) {
                    EmptyView()
                }
                .labelsHidden()

                Text("\(Int(staggerMs)) ms")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 6)
    }
}

/// Settings UI for the "Send OSC" action.
/// Caller provides bindings so this view stays decoupled from the graph model.
struct OSCSendActionSettingsView: View {
    private enum ArgumentKind: String, CaseIterable, Identifiable {
        case int32
        case float32
        case string
        case blob
        case `true`
        case `false`
        case null
        case impulse
        case timetag

        var id: String { rawValue }

        var title: String {
            switch self {
            case .int32: return "Int32"
            case .float32: return "Float32"
            case .string: return "String"
            case .blob: return "Blob"
            case .true: return "True"
            case .false: return "False"
            case .null: return "Null"
            case .impulse: return "Impulse"
            case .timetag: return "Timetag"
            }
        }

        init(value: DashboardGraph.OSCSendActionArgument.Value) {
            switch value {
            case .int32: self = .int32
            case .float32: self = .float32
            case .string: self = .string
            case .blobBase64: self = .blob
            case .true: self = .true
            case .false: self = .false
            case .null: self = .null
            case .impulse: self = .impulse
            case .timetag: self = .timetag
            }
        }

        var defaultValue: DashboardGraph.OSCSendActionArgument.Value {
            switch self {
            case .int32: return .int32(0)
            case .float32: return .float32(0)
            case .string: return .string("")
            case .blob: return .blobBase64("")
            case .true: return .true
            case .false: return .false
            case .null: return .null
            case .impulse: return .impulse
            case .timetag: return .timetag(0)
            }
        }
    }

    @Binding var targetIP: String
    @Binding var targetPort: UInt16
    @Binding var address: String
    @Binding var arguments: [DashboardGraph.OSCSendActionArgument]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send OSC")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Text("IP")
                    .font(.caption)
                    .opacity(0.8)
                    .frame(width: 60, alignment: .leading)

                GraphTextField("192.168.1.100", text: Binding(
                    get: { targetIP },
                    set: { targetIP = $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                ))
                .textFieldStyle(.roundedBorder)

                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Text("Port")
                    .font(.caption)
                    .opacity(0.8)
                    .frame(width: 60, alignment: .leading)

                GraphTextField("8000", text: Binding(
                    get: { targetPort == 0 ? "" : String(targetPort) },
                    set: { newValue in
                        let filtered = newValue.filter { $0.isNumber }
                        if filtered.isEmpty {
                            targetPort = 0
                        } else if let n = UInt16(filtered) {
                            targetPort = n
                        }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)

                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Text("Address")
                    .font(.caption)
                    .opacity(0.8)
                    .frame(width: 60, alignment: .leading)

                GraphTextField("/path", text: Binding(
                    get: { address },
                    set: { newValue in
                        address = OSCSendValidation.normalizedAddress(newValue)
                    }
                ))
                .textFieldStyle(.roundedBorder)

                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Arguments")
                    .font(.caption)
                    .opacity(0.8)

                // Keyed by argument id so moving or deleting a row keeps each row's state.
                ForEach(Array(arguments.enumerated()), id: \.element.id) { index, _ in
                    argumentRow(at: index)
                }

                Button {
                    arguments.append(.init(value: .string("")))
                } label: {
                    Label("Add Argument", systemImage: "plus")
                }
                .buttonStyle(GraphBorderlessButtonStyle())
                .font(.caption)
            }
        }
    }

    @ViewBuilder
    private func argumentRow(at index: Int) -> some View {
        HStack(spacing: 6) {
            GraphPicker("Argument type", selection: Binding(
                get: { ArgumentKind(value: arguments[index].value) },
                set: { arguments[index].value = $0.defaultValue }
            )) {
                ForEach(ArgumentKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .labelsHidden()
            .frame(width: 108)

            argumentValueEditor(at: index)

            Button {
                arguments.swapAt(index, index - 1)
            } label: {
                Image(systemName: "arrow.up")
                    .frame(minWidth: graphMinimumHitTarget, minHeight: graphMinimumHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(GraphBorderlessButtonStyle())
            .disabled(index == arguments.startIndex)
            .help("Move Up")
            .accessibilityLabel("Move argument \(index + 1) up")

            Button {
                arguments.swapAt(index, index + 1)
            } label: {
                Image(systemName: "arrow.down")
                    .frame(minWidth: graphMinimumHitTarget, minHeight: graphMinimumHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(GraphBorderlessButtonStyle())
            .disabled(index == arguments.index(before: arguments.endIndex))
            .help("Move Down")
            .accessibilityLabel("Move argument \(index + 1) down")

            Button(role: .destructive) {
                arguments.remove(at: index)
            } label: {
                Image(systemName: "trash")
                    .frame(minWidth: graphMinimumHitTarget, minHeight: graphMinimumHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(GraphBorderlessButtonStyle())
            .help("Delete Argument")
            .accessibilityLabel("Delete argument \(index + 1)")
        }
    }

    @ViewBuilder
    private func argumentValueEditor(at index: Int) -> some View {
        switch arguments[index].value {
        case .int32(let value):
            GraphTextField("Value", text: Binding(
                get: { String(value) },
                set: { if let parsed = Int32($0) { arguments[index].value = .int32(parsed) } }
            ))
            .textFieldStyle(.roundedBorder)
        case .float32(let value):
            GraphTextField("Value", text: Binding(
                get: { String(value) },
                set: { if let parsed = Float($0) { arguments[index].value = .float32(parsed) } }
            ))
            .textFieldStyle(.roundedBorder)
        case .string(let value):
            GraphTextField("Value", text: Binding(
                get: { value },
                set: { arguments[index].value = .string($0) }
            ))
            .textFieldStyle(.roundedBorder)
        case .blobBase64(let value):
            GraphTextField("Base64", text: Binding(
                get: { value },
                set: { arguments[index].value = .blobBase64($0) }
            ))
            .textFieldStyle(.roundedBorder)
        case .timetag(let value):
            GraphTextField("Timetag", text: Binding(
                get: { String(value) },
                set: { if let parsed = UInt64($0) { arguments[index].value = .timetag(parsed) } }
            ))
            .textFieldStyle(.roundedBorder)
        case .true, .false, .null, .impulse:
            Text("No value")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The choices in the ProPresenter node's Action menu. Each maps to a
/// `ProPresenterControlCommand`; the item, layer, number or text comes from the rows below it.
private enum ProPresenterActionKind: String, CaseIterable, Identifiable {
    case slideNext, slidePrevious, goToCue, goToPlaylistItem
    case mediaNext, mediaPrevious, audioNext, audioPrevious
    case clearAll, clearLayer, clearGroup
    case macro, look
    case timer, allTimers
    case showMessage, hideMessage, showStageMessage, hideStageMessage
    /// A saved path this Relay doesn't model; kept as is until another action is chosen.
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slideNext: return "Slide Next"
        case .slidePrevious: return "Slide Previous"
        case .goToCue: return "Go to Slide (active presentation)"
        case .goToPlaylistItem: return "Go to Playlist Item"
        case .mediaNext: return "Media Bin Next"
        case .mediaPrevious: return "Media Bin Previous"
        case .audioNext: return "Audio Next"
        case .audioPrevious: return "Audio Previous"
        case .clearAll: return "Clear All"
        case .clearLayer: return "Clear Layer"
        case .clearGroup: return "Clear Group"
        case .macro: return "Macro"
        case .look: return "Look"
        case .timer: return "Timer"
        case .allTimers: return "All Timers"
        case .showMessage: return "Show Message"
        case .hideMessage: return "Hide Message"
        case .showStageMessage: return "Show Stage Message"
        case .hideStageMessage: return "Hide Stage Message"
        case .custom: return "Custom request"
        }
    }

    static let sections: [(title: String, kinds: [ProPresenterActionKind])] = [
        ("Slides", [.slideNext, .slidePrevious, .goToCue, .goToPlaylistItem]),
        ("Media & Audio", [.mediaNext, .mediaPrevious, .audioNext, .audioPrevious]),
        ("Clear", [.clearAll, .clearLayer, .clearGroup]),
        ("Macros & Looks", [.macro, .look]),
        ("Timers", [.timer, .allTimers]),
        ("Messages", [.showMessage, .hideMessage, .showStageMessage, .hideStageMessage])
    ]

    init(_ command: ProPresenterControlCommand?) {
        switch command {
        case .slideNext?: self = .slideNext
        case .slidePrevious?: self = .slidePrevious
        case .activePresentationCue?: self = .goToCue
        case .activePlaylistItem?: self = .goToPlaylistItem
        case .mediaNext?: self = .mediaNext
        case .mediaPrevious?: self = .mediaPrevious
        case .audioNext?: self = .audioNext
        case .audioPrevious?: self = .audioPrevious
        case .clearAllLayers?: self = .clearAll
        case .clearLayer?: self = .clearLayer
        case .clearGroup?: self = .clearGroup
        case .macro?: self = .macro
        case .look?: self = .look
        case .timer?: self = .timer
        case .allTimers?: self = .allTimers
        case .showMessage?: self = .showMessage
        case .hideMessage?: self = .hideMessage
        case .showStageMessage?: self = .showStageMessage
        case .hideStageMessage?: self = .hideStageMessage
        case nil: self = .custom
        }
    }

    /// Where ProPresenter lists the items this action picks from.
    var listPath: String? {
        switch self {
        case .clearGroup: return "/v1/clear/groups"
        case .macro: return "/v1/macros"
        case .look: return "/v1/looks"
        case .timer: return "/v1/timers"
        case .showMessage, .hideMessage: return "/v1/messages"
        default: return nil
        }
    }

    /// The command for this action, carrying over what still fits from `current`.
    func command(from current: ProPresenterControlCommand?) -> ProPresenterControlCommand? {
        let item = current?.targetID ?? ""
        switch self {
        case .slideNext: return .slideNext
        case .slidePrevious: return .slidePrevious
        case .goToCue: return .activePresentationCue(index: 0)
        case .goToPlaylistItem: return .activePlaylistItem(index: 0)
        case .mediaNext: return .mediaNext
        case .mediaPrevious: return .mediaPrevious
        case .audioNext: return .audioNext
        case .audioPrevious: return .audioPrevious
        case .clearAll: return .clearAllLayers
        case .clearLayer: return .clearLayer(.slide)
        case .clearGroup: return .clearGroup(id: "")
        case .macro: return .macro(id: "")
        case .look: return .look(id: "")
        case .timer: return .timer(id: "", .start)
        case .allTimers: return .allTimers(.start)
        // Show and Hide pick from the same list, so the chosen message carries over.
        case .showMessage: return .showMessage(id: item)
        case .hideMessage: return .hideMessage(id: item)
        case .showStageMessage: return .showStageMessage(text: "")
        case .hideStageMessage: return .hideStageMessage
        case .custom: return nil
        }
    }
}

extension ProPresenterControlCommand {
    /// The chosen macro, look, timer, message or clear group, if this command picks one.
    var targetID: String? {
        switch self {
        case .clearGroup(let id), .macro(let id), .look(let id), .timer(let id, _),
             .showMessage(let id), .hideMessage(let id):
            return id
        default:
            return nil
        }
    }

    /// The same command aimed at another item.
    func withTarget(_ id: String) -> ProPresenterControlCommand {
        switch self {
        case .clearGroup: return .clearGroup(id: id)
        case .macro: return .macro(id: id)
        case .look: return .look(id: id)
        case .timer(_, let op): return .timer(id: id, op)
        case .showMessage: return .showMessage(id: id)
        case .hideMessage: return .hideMessage(id: id)
        default: return self
        }
    }
}

/// Settings for the ProPresenter node: which connection, and what to do there. Lists of
/// macros, looks, timers, messages and clear groups are read from ProPresenter when shown
/// (and on Refresh); if it can't be reached the saved choice stays, with its name.
struct ProPresenterTriggerActionSettingsView: View {
    @Binding var config: DashboardGraph.ProPresenterTriggerActionConfig
    let profiles: [ProPresenterConnectionProfile]
    let showMissingProfilesWarning: Bool

    @State private var items: [ProPresenterNamedItem] = []
    @State private var loadError: String?
    @State private var isLoading = false
    @State private var refreshToken = 0

    private var command: ProPresenterControlCommand? { ProPresenterControlCommand(config: config) }
    private var kind: ProPresenterActionKind { ProPresenterActionKind(command) }

    private func apply(_ command: ProPresenterControlCommand, targetName: String? = nil) {
        config = command.config(from: config, targetName: targetName)
    }

    private var kindBinding: Binding<ProPresenterActionKind> {
        Binding(
            get: { kind },
            set: { newKind in
                guard newKind != kind, let next = newKind.command(from: command) else { return }
                let keepsItem = next.targetID != nil && next.targetID == command?.targetID && !(next.targetID ?? "").isEmpty
                apply(next, targetName: keepsItem ? config.targetName : nil)
            }
        )
    }

    private var listKey: String {
        "\(kind.listPath ?? "")|\(config.profileId?.uuidString ?? "")|\(refreshToken)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ProPresenter")
                .font(.caption2)
                .foregroundStyle(.secondary)

            row("Profile") {
                GraphPicker("Profile", selection: $config.profileId) {
                    Text("Active / Global").tag(UUID?.none)
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(Optional(profile.id))
                    }
                }
                .labelsHidden()
            }

            row("Action") {
                GraphPicker("Action", selection: kindBinding) {
                    ForEach(ProPresenterActionKind.sections, id: \.title) { section in
                        Section(section.title) {
                            ForEach(section.kinds) { Text($0.title).tag($0) }
                        }
                    }
                    if kind == .custom {
                        Text(ProPresenterActionKind.custom.title).tag(ProPresenterActionKind.custom)
                    }
                }
                .labelsHidden()
            }

            details

            if showMissingProfilesWarning {
                Label("No ProPresenter connections configured.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            }
        }
        .task(id: listKey) { await loadList() }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.caption)
                .opacity(0.8)
                .frame(width: 60, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var details: some View {
        switch command {
        case .activePresentationCue(let index)?:
            numberRow("Slide", index: index) { .activePresentationCue(index: $0) }
        case .activePlaylistItem(let index)?:
            numberRow("Item", index: index) { .activePlaylistItem(index: $0) }
        case .clearLayer(let layer)?:
            row("Layer") {
                GraphPicker("Layer", selection: Binding(get: { layer }, set: { apply(.clearLayer($0)) })) {
                    ForEach(ProPresenterClearLayer.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
        case .clearAllLayers?:
            Text("Clears slides, media, audio, props, messages, announcements and video input.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .timer(_, let op)?:
            itemPicker
            operationRow(op) { command?.timerWithOperation($0) ?? .allTimers($0) }
        case .allTimers(let op)?:
            operationRow(op) { .allTimers($0) }
        case .clearGroup?, .macro?, .look?, .showMessage?, .hideMessage?:
            itemPicker
        case .showStageMessage(let text)?:
            row("Text") {
                GraphTextField("Message for the stage screens", text: Binding(
                    get: { text },
                    set: { apply(.showStageMessage(text: $0)) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        case nil:
            Text("Sends \(config.method ?? "GET") \(config.triggerPath)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    private func numberRow(_ label: String, index: Int, make: @escaping (Int) -> ProPresenterControlCommand) -> some View {
        row(label) {
            HStack(spacing: 6) {
                GraphTextField("1", value: Binding(
                    get: { index + 1 },
                    set: { apply(make(max(1, $0) - 1)) }
                ), format: .number)
                .textFieldStyle(.roundedBorder)
                .frame(width: 60)
                Text("counting from 1")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func operationRow(_ op: ProPresenterTimerOperation, make: @escaping (ProPresenterTimerOperation) -> ProPresenterControlCommand) -> some View {
        row("Do") {
            GraphPicker("Operation", selection: Binding(get: { op }, set: { apply(make($0), targetName: config.targetName) })) {
                ForEach(ProPresenterTimerOperation.allCases) { Text($0.title).tag($0) }
            }
            .graphPickerStyle(.segmented)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private var itemPicker: some View {
        let selected = command?.targetID ?? ""
        row(kind == .timer ? "Timer" : (kind == .look ? "Look" : (kind == .macro ? "Macro" : (kind == .clearGroup ? "Group" : "Message")))) {
            HStack(spacing: 6) {
                GraphPicker("Item", selection: Binding(
                    get: { selected },
                    set: { id in
                        guard let command else { return }
                        apply(command.withTarget(id), targetName: items.first { $0.uuid == id }?.name)
                    }
                )) {
                    Text("Choose\u{2026}").tag("")
                    ForEach(items) { Text($0.name).tag($0.uuid) }
                    if !selected.isEmpty, !items.contains(where: { $0.uuid == selected }) {
                        Text(config.targetName.map { "\($0) (saved)" } ?? "Saved item").tag(selected)
                    }
                }
                .labelsHidden()
                Button {
                    refreshToken += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isLoading)
                .help("Reload the list from ProPresenter")
            }
        }
        if let loadError {
            Text(loadError)
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if !isLoading, items.isEmpty, kind.listPath != nil {
            Text("ProPresenter has none set up yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func loadList() async {
        guard let path = kind.listPath else {
            items = []
            loadError = nil
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let list = try await ProPresenterAutomationService.fetchList(path, profileId: config.profileId)
            guard !Task.isCancelled else { return }
            items = list
            loadError = nil
        } catch {
            guard !Task.isCancelled else { return }
            items = []
            loadError = "Couldn\u{2019}t read the list from ProPresenter. The saved choice still runs."
        }
    }
}

private extension ProPresenterControlCommand {
    func timerWithOperation(_ op: ProPresenterTimerOperation) -> ProPresenterControlCommand {
        if case .timer(let id, _) = self { return .timer(id: id, op) }
        return self
    }
}

/// Settings for the Resolume node: which profile, and the one clip or column it fires.
/// The list is read from Resolume once when shown (and on Refresh). If Resolume can't be
/// reached the saved choice stays, with a note.
struct ResolumeTriggerActionSettingsView: View {
    @Binding var config: DashboardGraph.ResolumeTriggerActionConfig

    @ObservedObject private var profilesStore = ResolumeProfilesStore.shared
    @State private var composition: ResolumeComposition?
    @State private var loadError: String?
    @State private var isLoading = false

    /// One entry in the clip/column list. Equal when it points at the same slot with the same
    /// name; the layer's name is carried along but doesn't count.
    private struct Choice: Hashable {
        var layerIndex: Int?
        var clipIndex: Int?
        var columnIndex: Int?
        var name: String
        var layerName: String = ""
        var label: String

        static func == (a: Choice, b: Choice) -> Bool {
            a.layerIndex == b.layerIndex && a.clipIndex == b.clipIndex
                && a.columnIndex == b.columnIndex && a.name == b.name
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(layerIndex)
            hasher.combine(clipIndex)
            hasher.combine(columnIndex)
            hasher.combine(name)
        }
    }

    private var endpoint: ResolumeEndpoint? {
        profilesStore.effectiveEndpoint(for: config.profileId)
    }

    private var choices: [Choice] {
        guard let composition else { return [] }
        switch config.target {
        case .clip:
            return composition.layers.flatMap { layer in
                layer.clips.filter { !$0.isEmpty }.map { clip in
                    let name = clip.name.isEmpty ? "Clip \(clip.clipIndex)" : clip.name
                    return Choice(layerIndex: layer.index, clipIndex: clip.clipIndex, name: clip.name,
                                  layerName: layer.name, label: "\(layer.name) › \(name)")
                }
            }
        case .column:
            return composition.columns.map {
                Choice(columnIndex: $0.index, name: $0.name, label: "\($0.index) · \($0.name)")
            }
        }
    }

    /// The saved target as a list entry, or nil when nothing is chosen for this kind.
    private var savedChoice: Choice? {
        switch config.target {
        case .clip:
            guard config.layerIndex != nil || !config.targetName.isEmpty else { return nil }
            return Choice(layerIndex: config.layerIndex, clipIndex: config.clipIndex, name: config.targetName,
                          layerName: config.layerName, label: savedLabel)
        case .column:
            guard config.columnIndex != nil || !config.targetName.isEmpty else { return nil }
            return Choice(columnIndex: config.columnIndex, name: config.targetName, label: savedLabel)
        }
    }

    private var savedLabel: String {
        let base: String
        if config.target == .clip, !config.layerName.isEmpty, !config.targetName.isEmpty {
            base = "\(config.layerName) › \(config.targetName)"
        } else {
            base = ResolumeTriggerResolver.label(for: config)
        }
        return composition == nil ? base : "\(base) (not found)"
    }

    private var selection: Binding<Choice?> {
        Binding(
            get: { savedChoice },
            set: { choice in
                var v = config
                v.layerIndex = choice?.layerIndex
                v.clipIndex = choice?.clipIndex
                v.columnIndex = choice?.columnIndex
                v.targetName = choice?.name ?? ""
                v.layerName = choice?.layerName ?? ""
                config = v
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Resolume")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if profilesStore.profiles.isEmpty {
                Label("Add a Resolume profile in Settings › Resolume.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            } else {
                row("Profile") {
                    GraphPicker("Profile", selection: $config.profileId) {
                        Text("First enabled").tag(UUID?.none)
                        ForEach(profilesStore.profiles) { profile in
                            Text(profile.name.isEmpty ? profile.displayHostPort : profile.name).tag(Optional(profile.id))
                        }
                    }
                    .labelsHidden()
                }

                row("Fire") {
                    GraphPicker("Fire", selection: $config.target) {
                        Text("Clip").tag(DashboardGraph.ResolumeTriggerActionConfig.Target.clip)
                        Text("Column").tag(DashboardGraph.ResolumeTriggerActionConfig.Target.column)
                    }
                    .graphPickerStyle(.segmented)
                    .labelsHidden()
                }

                row(config.target == .clip ? "Clip" : "Column") {
                    HStack(spacing: 6) {
                        GraphPicker(config.target == .clip ? "Clip" : "Column", selection: selection) {
                            Text("Choose…").tag(Choice?.none)
                            ForEach(choices, id: \.self) { choice in
                                Text(choice.label).tag(Optional(choice))
                            }
                            if let saved = savedChoice, !choices.contains(saved) {
                                Text(saved.label).tag(Optional(saved))
                            }
                        }
                        .labelsHidden()
                        Button {
                            Task { await load() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(isLoading || endpoint == nil)
                        .help("Read clips and columns from Resolume again")
                        .accessibilityLabel("Refresh clips and columns")
                    }
                }

                if let loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                }
            }
        }
        .task(id: endpoint) { await load() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .opacity(0.8)
                .frame(width: 60, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func load() async {
        guard let endpoint else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let data = try await ResolumeConnectionCore().requestData(endpoint: endpoint, path: "/api/v1/composition", timeout: 3)
            let json = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard endpoint == self.endpoint else { return }
            composition = ResolumeComposition.parse(json)
            loadError = nil
        } catch is CancellationError {
            return
        } catch {
            guard endpoint == self.endpoint else { return }
            loadError = "Can't reach Resolume at \(endpoint.display). The saved choice is kept."
        }
    }
}

struct MIDISendActionSettingsView: View {
    @Binding var destinationUniqueID: Int32?
    @Binding var messageKind: MIDIMessageKind
    @Binding var channel: Int
    @Binding var note: Int
    @Binding var velocity: Int
    @Binding var program: Int
    @Binding var control: Int
    @Binding var value: Int
    @Binding var sysexHex: String

    @State private var destinations: [MIDIDestinationOption] = MIDIDestinationDiscovery.currentDestinations()

    private func refreshDestinationsList() {
        MIDISendManager.shared.refreshDestinations()
        destinations = MIDIDestinationDiscovery.currentDestinations()
        if let selected = destinationUniqueID, !destinations.contains(where: { $0.id == selected }) {
            destinationUniqueID = nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send MIDI")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Text("Device")
                    .font(.caption)
                    .opacity(0.8)
                    .frame(width: 60, alignment: .leading)

                GraphPicker("MIDI Destination", selection: $destinationUniqueID) {
                    Text("Default").tag(Int32?.none)
                    ForEach(destinations) { option in
                        Text(option.name).tag(Optional(option.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)

                Button("Refresh") {
                    refreshDestinationsList()
                }
                .buttonStyle(GraphPushButtonStyle())
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                Text("Type")
                    .font(.caption)
                    .opacity(0.8)
                    .frame(width: 60, alignment: .leading)

                GraphPicker("Message Type", selection: $messageKind) {
                    Text("Note On").tag(MIDIMessageKind.noteOn)
                    Text("Note Off").tag(MIDIMessageKind.noteOff)
                    Text("Program Change").tag(MIDIMessageKind.programChange)
                    Text("Control Change").tag(MIDIMessageKind.controlChange)
                    Text("SysEx").tag(MIDIMessageKind.sysex)
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Text("Channel")
                    .font(.caption)
                    .opacity(0.8)
                    .frame(width: 60, alignment: .leading)

                GraphMenu {
                    ForEach(1...16, id: \.self) { value in
                        Button("Ch \(value)") {
                            channel = value
                        }
                    }
                } label: {
                    Text("Ch \(channel)")
                        .font(.caption)
                        .frame(width: 70, alignment: .leading)
                }

                Spacer(minLength: 0)
            }

            if messageKind == .noteOn || messageKind == .noteOff {
                HStack(spacing: 10) {
                    Text("Note")
                        .font(.caption)
                        .opacity(0.8)
                        .frame(width: 60, alignment: .leading)

                    GraphTextField("60", value: $note, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)

                    Text("Velocity")
                        .font(.caption)
                        .opacity(0.8)

                    GraphTextField("100", value: $velocity, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)

                    Spacer(minLength: 0)
                }
            }

            if messageKind == .programChange {
                HStack(spacing: 10) {
                    Text("Program")
                        .font(.caption)
                        .opacity(0.8)
                        .frame(width: 60, alignment: .leading)

                    GraphTextField("0", value: $program, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)

                    Spacer(minLength: 0)
                }
            }

            if messageKind == .controlChange {
                HStack(spacing: 10) {
                    Text("CC")
                        .font(.caption)
                        .opacity(0.8)
                        .frame(width: 60, alignment: .leading)

                    GraphTextField("1", value: $control, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)

                    Text("Value")
                        .font(.caption)
                        .opacity(0.8)

                    GraphTextField("0", value: $value, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 80)

                    Spacer(minLength: 0)
                }
            }

            if messageKind == .sysex {
                HStack(spacing: 10) {
                    Text("SysEx")
                        .font(.caption)
                        .opacity(0.8)
                        .frame(width: 60, alignment: .leading)

                    GraphTextField("F0 7E 7F 09 01 F7", text: $sysexHex)
                        .textFieldStyle(.roundedBorder)

                    Spacer(minLength: 0)
                }
            }
        }
        .onChange(of: note) { _, newValue in
            note = max(0, min(127, newValue))
        }
        .onChange(of: velocity) { _, newValue in
            velocity = max(0, min(127, newValue))
        }
        .onChange(of: program) { _, newValue in
            program = max(0, min(127, newValue))
        }
        .onChange(of: control) { _, newValue in
            control = max(0, min(127, newValue))
        }
        .onChange(of: value) { _, newValue in
            value = max(0, min(127, newValue))
        }
        .onAppear {
            refreshDestinationsList()
        }
    }
}
