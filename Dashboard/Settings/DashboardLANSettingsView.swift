//
//  DashboardLANSettingsView.swift
//  Relay
//
//  Linked Computers settings. Linking a computer is the one decision: once two Relay
//  computers are linked they share tabs, variables, timecode and battery names, and agree
//  on which one runs automations. Each linked computer gets one status line from its
//  health check (`GET /peer/v1`). Rarely needed settings sit under Advanced.
//

import SwiftUI

#if os(iOS)
import UIKit
#endif

#if os(macOS)
import AppKit
#endif

struct DashboardLANSettingsView: View {

    @EnvironmentObject private var lanService: LANSharedTabsService
    @Environment(\.openURL) private var openURL
    @ObservedObject private var runner = AutomationRunnerCoordinator.shared

    @AppStorage("lan_sharing_enabled")
    private var sharingEnabled: Bool = true

    @AppStorage("lan_browser_view_only_enabled")
    private var browserViewOnlyEnabled: Bool = false

    @AppStorage("lan_browser_listen_port")
    private var browserListenPort: Int = 38475

    @AppStorage("lan_allow_legacy_unsigned")
    private var allowLegacyUnsigned: Bool = true

    @AppStorage("lan_pairing_code")
    private var legacyPairingCode: String = ""

    @State private var isAdvancedExpanded = false
    @State private var copiedLink = false

    /// The port as typed. It's committed to `browserListenPort` on Return or focus loss,
    /// never per keystroke (clamping per keystroke turned "5" into 1024 mid-typing).
    @State private var browserPortDraft: String = ""
    @State private var browserPortError: String?
    @FocusState private var isBrowserPortFocused: Bool

    private func commitBrowserPortDraft() {
        switch BrowserPortValidation.validate(browserPortDraft) {
        case .success(let port):
            browserListenPort = port
            browserPortDraft = String(port)
            browserPortError = nil
        case .failure(let error):
            // Keep what was typed so it can be corrected, and say why it wasn't applied.
            browserPortError = error.message
        }
    }

    private var groups: LinkedComputerGroups {
        LinkedComputerGroups(paired: lanService.pairedDevices, peers: lanService.peers)
    }

    /// A linked computer without a pairing key is accepted only through the legacy switch.
    private var linkedComputerNeedsLegacy: Bool {
        groups.linked.contains { !lanService.hasPairingSecret(for: $0.deviceId) }
    }

    private var olderRelaySeen: Bool {
        lanService.peerHealth.values.contains(.olderRelay)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Linked Computers")
                        .font(.title2.bold())
                    Text("Link Relay computers on this network to share tabs, variables, timecode and battery names, and to agree on which one runs automations.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: $sharingEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Work with other Relay computers")
                                Text(sharingEnabled
                                     ? "This computer is visible as “\(lanService.localDeviceName)” and can link with others."
                                     : "Other Relay computers can't see or link with this one. If another computer opens the same dashboard, both will run its automations.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if sharingEnabled {
                            computersList
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                }

                if sharingEnabled {
                    sharedFeatures
                }

                webBrowserBox

                advancedBox

                Spacer()
            }
            .padding(24)
            .toggleStyle(.switch)
        }
        .alert("Could Not Connect", isPresented: Binding(
            get: { lanService.lastPairingFailureMessage != nil },
            set: { if !$0 { lanService.clearPairingFailure() } }
        )) {
            Button("OK", role: .cancel) { lanService.clearPairingFailure() }
        } message: {
            Text(lanService.lastPairingFailureMessage ?? "Try connecting again.")
        }
    }

    // MARK: Computers

    @ViewBuilder
    private var computersList: some View {
        let groups = self.groups
        Divider()
        sectionHeader("Linked", count: groups.linked.count)
        if groups.linked.isEmpty {
            Text("No linked computers yet. Link one from the list below.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(groups.linked, id: \.deviceId) { device in
                LinkedComputerRow(device: device, peer: groups.peer(for: device.deviceId), lanService: lanService)
            }
        }

        sectionHeader("On this network", count: groups.unlinkedPeers.count)
            .padding(.top, 4)
        if groups.unlinkedPeers.isEmpty {
            Text("No other Relay computers found. Make sure they're on the same network, have Work with other Relay computers on, and are allowed Local Network access.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ForEach(groups.unlinkedPeers) { peer in
                UnlinkedComputerRow(peer: peer, lanService: lanService)
            }
        }

        if !groups.blocked.isEmpty {
            sectionHeader("Blocked", count: groups.blocked.count)
                .padding(.top, 4)
            ForEach(groups.blocked, id: \.deviceId) { device in
                HStack(spacing: 8) {
                    Image(systemName: LANDeviceKind.iconName(for: device.deviceKind, fallbackDeviceName: device.deviceName))
                        .foregroundStyle(.secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.deviceName)
                        Text("Can't ask to link.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Unblock") { lanService.unblockDevice(deviceId: device.deviceId) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Lets \(device.deviceName) ask to link again")
                }
            }
        }
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.callout.weight(.semibold))
            Spacer()
            if count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Shared features

    private var sharedFeatures: some View {
        GroupBox("Shared with linked computers") {
            VStack(alignment: .leading, spacing: 12) {
                featureRow(
                    "Tabs",
                    icon: "rectangle.on.rectangle",
                    detail: "Open, join or copy their tabs from the tab bar. Synced tabs can be edited together."
                )
                featureRow("Automations", icon: "bolt", detail: automationsDetail)
                LinkTimecodeShareSettings(relaySharingEnabled: sharingEnabled)
                featureRow(
                    "Variables and battery names",
                    icon: "batteryblock",
                    detail: "Shared automatically. Turn variables off for one computer from its ⋯ menu."
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
        }
    }

    private var automationsDetail: String {
        switch runner.decision {
        case .runs(let others) where !others.isEmpty:
            return "This computer runs the open dashboard's automations. \(ListFormatter.localizedString(byJoining: others)) \(others.count == 1 ? "has" : "have") it open and \(others.count == 1 ? "holds" : "hold")."
        case .runs:
            return "When the same dashboard is open on several linked computers, one runs its automations and the others hold."
        case .heldBy(let name):
            return "\(name) runs the open dashboard's automations. This computer holds."
        case .looking:
            return "Checking whether another computer already runs the open dashboard's automations."
        }
    }

    private func featureRow(_ title: String, icon: String, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Web browser

    private var webBrowserBox: some View {
        GroupBox("Web browser") {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: $browserViewOnlyEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("View in a web browser")
                        Text("Anyone on this network can open the link and see the tab open here. Relay computers that aren't linked can also view your tabs.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if browserViewOnlyEnabled {
                    if let baseURL = lanService.browserBaseURL() {
                        HStack(spacing: 10) {
                            Text(baseURL.absoluteString)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 8)
                            Button(copiedLink ? "Copied" : "Copy Link") {
                                copyToPasteboard(baseURL.absoluteString)
                                copiedLink = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copiedLink = false }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Button("Open") { openURL(baseURL) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    } else {
                        Text("Waiting for a network address…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
        }
    }

    // MARK: Advanced

    private var advancedBox: some View {
        DisclosureGroup("Advanced", isExpanded: $isAdvancedExpanded) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Network port")
                        Text("Used for every Relay connection and the web link.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    TextField("Port", text: $browserPortDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .monospacedDigit()
                        .focused($isBrowserPortFocused)
                        .onSubmit(commitBrowserPortDraft)
                        .accessibilityLabel("Network port")
#if os(iOS)
                        .keyboardType(.numberPad)
#endif
                    Button("Reset") {
                        browserListenPort = BrowserPortValidation.defaultPort
                        browserPortDraft = String(BrowserPortValidation.defaultPort)
                        browserPortError = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(browserListenPort == BrowserPortValidation.defaultPort && browserPortError == nil)
                }

                if let browserPortError {
                    Label(browserPortError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if allowLegacyUnsigned || linkedComputerNeedsLegacy {
                    Toggle(isOn: $allowLegacyUnsigned) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Accept older Relay computers without re-pairing")
                            Text(linkedComputerNeedsLegacy
                                 ? "A linked computer was paired by an older Relay and can't prove who it is. Reconnect it, then turn this off."
                                 : "No linked computer needs this. Turn it off to accept only computers that can prove who they are.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(!sharingEnabled)
                }

                if !legacyPairingCode.isEmpty || olderRelaySeen {
                    VStack(alignment: .leading, spacing: 4) {
                        SecureField("Older Relay pairing code", text: $legacyPairingCode)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 260)
                        Text("For Relay versions before device approval. Set the same code on those computers.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        }
        .onChange(of: browserListenPort, initial: true) { _, newValue in
            let clamped = min(max(newValue, BrowserPortValidation.range.lowerBound), BrowserPortValidation.range.upperBound)
            if clamped != newValue { browserListenPort = clamped }
            if !isBrowserPortFocused {
                browserPortDraft = String(clamped)
            }
        }
        .onChange(of: isBrowserPortFocused) { _, focused in
            if !focused { commitBrowserPortDraft() }
        }
        .onChange(of: browserPortDraft) { _, _ in
            // Clear a stale error as soon as the user edits the value.
            if browserPortError != nil,
               case .success = BrowserPortValidation.validate(browserPortDraft) {
                browserPortError = nil
            }
        }
        .onDisappear {
            if case .success(let port) = BrowserPortValidation.validate(browserPortDraft) {
                browserListenPort = port
            }
        }
    }

    private func copyToPasteboard(_ value: String) {
        #if os(iOS)
        UIPasteboard.general.string = value
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}

/// Splits the trust list and the computers on the network into the page's three groups.
/// Pure, so it can be tested.
struct LinkedComputerGroups {
    /// Trusted computers, on the network or not, by name.
    let linked: [PairedDevice]
    /// Computers on the network this one hasn't linked with or blocked.
    let unlinkedPeers: [LANSharedTabsService.Peer]
    /// Blocked computers, by name.
    let blocked: [PairedDevice]
    private let peersByDeviceID: [String: LANSharedTabsService.Peer]

    init(paired: [String: PairedDevice], peers: [LANSharedTabsService.Peer]) {
        let byName: (PairedDevice, PairedDevice) -> Bool = {
            $0.deviceName.localizedStandardCompare($1.deviceName) == .orderedAscending
        }
        linked = paired.values.filter(\.isEnabled).sorted(by: byName)
        blocked = paired.values.filter { !$0.isEnabled }.sorted(by: byName)
        var latest: [String: LANSharedTabsService.Peer] = [:]
        for peer in peers where latest[peer.deviceId].map({ peer.lastSeen > $0.lastSeen }) ?? true {
            latest[peer.deviceId] = peer
        }
        peersByDeviceID = latest
        unlinkedPeers = latest.values
            .filter { paired[$0.deviceId] == nil }
            .sorted { ($0.deviceName ?? "").localizedStandardCompare($1.deviceName ?? "") == .orderedAscending }
    }

    func peer(for deviceID: String) -> LANSharedTabsService.Peer? { peersByDeviceID[deviceID] }
}

/// The one status line under a linked computer. Pure, so it can be tested.
struct LinkedComputerStatus: Equatable {
    enum Tone: Equatable { case normal, warning }
    let text: String
    let tone: Tone
    /// Show Reconnect next to the line.
    let offersReconnect: Bool

    static func make(
        isOnNetwork: Bool,
        health: PeerHealth?,
        needsReconnect: Bool,
        hasPairingKey: Bool,
        sharesVariablesHere: Bool,
        batteryNamesNotShared: String?,
        syncedTabCount: Int,
        mirroredTabCount: Int
    ) -> LinkedComputerStatus {
        guard isOnNetwork else {
            if !hasPairingKey {
                return .init(text: "Not on the network · linked by an older Relay and not secured", tone: .warning, offersReconnect: false)
            }
            return .init(text: "Not on the network", tone: .normal, offersReconnect: false)
        }
        if needsReconnect || health == .doesNotTrustThisComputer {
            return .init(text: "Doesn't trust this computer any more. Reconnect to link again.", tone: .warning, offersReconnect: true)
        }
        if !hasPairingKey {
            return .init(text: "Linked by an older Relay and not secured. Reconnect to secure it.", tone: .warning, offersReconnect: true)
        }
        switch health {
        case .olderRelay:
            return .init(text: "Runs an older Relay. Tabs work; update it to share variables and battery names.", tone: .warning, offersReconnect: false)
        case .unreachable:
            return .init(text: "Not answering", tone: .warning, offersReconnect: false)
        case .connected(let report):
            var parts = ["Connected"]
            if !sharesVariablesHere || !report.sharesVariablesWithYou {
                parts.append("variables off")
            } else if batteryNamesNotShared == nil {
                parts.append("sharing everything")
            }
            if let batteryNamesNotShared { parts.append("battery names: \(batteryNamesNotShared)") }
            if syncedTabCount > 0 { parts.append("\(syncedTabCount) synced \(syncedTabCount == 1 ? "tab" : "tabs")") }
            if mirroredTabCount > 0 { parts.append("\(mirroredTabCount) shared \(mirroredTabCount == 1 ? "tab" : "tabs")") }
            return .init(text: parts.joined(separator: " · "), tone: .normal, offersReconnect: false)
        case .doesNotTrustThisComputer, nil:
            return .init(text: "Checking…", tone: .normal, offersReconnect: false)
        }
    }
}

/// A linked computer: its status line and a ⋯ menu with Share Variables, Reconnect and Unlink.
private struct LinkedComputerRow: View {
    let device: PairedDevice
    let peer: LANSharedTabsService.Peer?
    @ObservedObject var lanService: LANSharedTabsService
    @ObservedObject private var batteryNames = ConsoleBatteryNameService.shared

    @State private var isConnecting = false
    @State private var confirmingUnlink = false

    private var needsReconnect: Bool {
        guard let peer else { return false }
        let syncAuthFailed = lanService.joinedSyncedManifests
            .filter { $0.deviceID == device.deviceId }
            .contains { lanService.isSyncGroupAuthFailed($0.groupID) }
        return syncAuthFailed || lanService.peerNeedsReconnect(peer)
    }

    private var status: LinkedComputerStatus {
        LinkedComputerStatus.make(
            isOnNetwork: peer != nil,
            health: lanService.peerHealth[device.deviceId],
            needsReconnect: needsReconnect,
            hasPairingKey: lanService.hasPairingSecret(for: device.deviceId),
            sharesVariablesHere: device.sharesVariables,
            batteryNamesNotShared: batteryNames.peersNotSharing[device.deviceId]?.reason,
            syncedTabCount: lanService.joinedSyncedManifests.filter { $0.deviceID == device.deviceId }.count,
            mirroredTabCount: lanService.remoteTabs.filter { $0.deviceId == device.deviceId }.count
        )
    }

    private func reconnect() {
        guard let peer else { return }
        isConnecting = true
        Task {
            _ = await lanService.reconnectDevice(peer)
            isConnecting = false
        }
    }

    var body: some View {
        let status = self.status
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: LANDeviceKind.iconName(for: device.deviceKind, fallbackDeviceName: device.deviceName))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer?.deviceName ?? device.deviceName)
                Label {
                    Text(status.text)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    if status.tone == .warning {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .labelStyle(StatusLabelStyle())
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if status.offersReconnect {
                Button {
                    reconnect()
                } label: {
                    if isConnecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Reconnect").fixedSize()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isConnecting)
            }
            Menu {
                Toggle("Share Variables", isOn: Binding(
                    get: { lanService.pairedDevices[device.deviceId]?.sharesVariables == true },
                    set: { newValue in
                        if let peer { lanService.setVariableSharing(newValue, for: peer) }
                        else { lanService.setVariableSharing(newValue, deviceId: device.deviceId) }
                    }
                ))
                Button("Reconnect") { reconnect() }
                    .disabled(peer == nil || isConnecting)
                Divider()
                Button("Unlink…", role: .destructive) { confirmingUnlink = true }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Options for \(device.deviceName)")
            .accessibilityLabel("Options for \(device.deviceName)")
        }
        .confirmationDialog("Unlink \(device.deviceName)?", isPresented: $confirmingUnlink, titleVisibility: .visible) {
            Button("Unlink", role: .destructive) {
                Task { await lanService.unlinkDevice(deviceId: device.deviceId) }
            }
        } message: {
            Text("\(device.deviceName) stops sharing with this computer. Linking again needs approval on both computers.")
        }
    }
}

/// A Relay computer on the network that isn't linked: a Link… button, and who unlinked it if
/// that's why.
private struct UnlinkedComputerRow: View {
    let peer: LANSharedTabsService.Peer
    @ObservedObject var lanService: LANSharedTabsService

    @State private var isConnecting = false
    @State private var showingLinkedNotice = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: LANDeviceKind.iconName(for: peer.deviceKind, fallbackDeviceName: peer.deviceName ?? ""))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.deviceName ?? "Relay computer")
                Text(lanService.unlinkedByPeer[peer.deviceId] != nil ? "Unlinked this computer" : "Not linked")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                isConnecting = true
                Task {
                    let linked = await lanService.connectToDevice(peer)
                    isConnecting = false
                    showingLinkedNotice = linked
                }
            } label: {
                if isConnecting {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Link…").fixedSize()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isConnecting)
            .help("Asks \(peer.deviceName ?? "this computer") to approve linking")
        }
        .alert("Computers Linked", isPresented: $showingLinkedNotice) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("\(peer.deviceName ?? "The computer") and this computer now share tabs, variables, timecode and battery names.")
        }
    }
}

/// Icon (if any) before the text, aligned to the first line.
private struct StatusLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}

/// Validation for the network port field. Ports below 1024 need root on macOS,
/// so the field accepts 1024...65535.
enum BrowserPortValidation {
    static let defaultPort = 38475
    static let range = 1024...65_535

    enum ValidationError: Error, Equatable {
        case empty
        case notANumber
        case outOfRange

        var message: String {
            switch self {
            case .empty: return "Enter a port number from 1024 to 65535."
            case .notANumber: return "Use digits only, from 1024 to 65535."
            case .outOfRange: return "Use a port from 1024 to 65535."
            }
        }
    }

    static func validate(_ text: String) -> Result<Int, ValidationError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else { return .failure(.notANumber) }
        guard let port = Int(trimmed), range.contains(port) else { return .failure(.outOfRange) }
        return .success(port)
    }
}

/// Which timecode input this computer shares with linked computers over the Relay link.
private struct LinkTimecodeShareSettings: View {
    let relaySharingEnabled: Bool

    @ObservedObject private var hub = LinkTimecodeHub.shared
    @ObservedObject private var timecode = TimecodeService.shared
    #if os(macOS)
    @ObservedObject private var ltcInputs = LTCInputService.shared
    #endif

    /// Tags are the stored values, except an LTC input is "ltcdev:<device UID>" (the channel
    /// has its own picker).
    private var selection: Binding<String> {
        Binding(
            get: {
                if case .ltc(let ref) = hub.shareSelection { return "ltcdev:\(ref.deviceUID)" }
                return hub.shareSelection.storedValue
            },
            set: { tag in
                if tag.hasPrefix("ltcdev:") {
                    let uid = String(tag.dropFirst("ltcdev:".count))
                    if case .ltc(let current) = hub.shareSelection, current.deviceUID == uid { return }
                    hub.setShareSelection(.ltc(LTCInputRef(deviceUID: uid, channel: 0, deviceName: ltcDeviceName(uid))))
                } else {
                    hub.setShareSelection(TimecodeShareSelection(storedValue: tag))
                }
            }
        )
    }

    private func ltcDeviceName(_ uid: String) -> String? {
        #if os(macOS)
        return ltcInputs.devices.first { $0.uid == uid }?.name
        #else
        return nil
        #endif
    }

    /// A shared MIDI source that isn't plugged in right now, so the picker still names it.
    private var missingSharedSourceID: Int32? {
        guard case .midi(let id) = hub.shareSelection else { return nil }
        return timecode.sources.contains { $0.id == id } ? nil : id
    }

    /// A shared LTC input that isn't plugged in right now.
    private var missingLTCDeviceUID: String? {
        guard case .ltc(let ref) = hub.shareSelection else { return nil }
        return ltcDeviceName(ref.deviceUID) == nil ? ref.deviceUID : nil
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "timer")
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 6) {
                Picker("Timecode", selection: selection) {
                    Text("Off").tag("off")
                    Section("MIDI") {
                        Text("Automatic (all MIDI sources)").tag("auto")
                        ForEach(timecode.sources) { source in
                            Text(source.name).tag(TimecodeShareSelection.midi(source.id).storedValue)
                        }
                        if let missing = missingSharedSourceID {
                            Text("Saved source (not connected)").tag(TimecodeShareSelection.midi(missing).storedValue)
                        }
                    }
                    #if os(macOS)
                    Section("Audio (LTC)") {
                        ForEach(ltcInputs.devices) { device in
                            Text(device.name).tag("ltcdev:\(device.uid)")
                        }
                        if let missing = missingLTCDeviceUID {
                            Text("Saved input (not connected)").tag("ltcdev:\(missing)")
                        }
                    }
                    #endif
                }
                #if os(macOS)
                if case .ltc(let ref) = hub.shareSelection {
                    LTCChannelPicker(deviceUID: ref.deviceUID, channel: Binding(
                        get: { ref.channel },
                        set: { channel in
                            var updated = ref
                            updated.channel = channel
                            hub.setShareSelection(.ltc(updated))
                        }
                    ))
                }
                #endif
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        #if os(macOS)
        .onAppear { ltcInputs.refreshDevices() }
        #endif
    }

    private var caption: String {
        if hub.shareSelection == .off {
            #if os(macOS)
            return "Linked computers can follow this computer's MIDI or LTC timecode in a Timecode tile, without a Network MIDI session."
            #else
            return "Linked computers can follow this computer's MIDI timecode in a Timecode tile, without a Network MIDI session."
            #endif
        }
        if !relaySharingEnabled {
            return "Turn on Work with other Relay computers so linked computers can see this computer's timecode."
        }
        if !hub.isSharing {
            return "Starting timecode sharing…"
        }
        return "Sharing with linked computers. In their Timecode tile, choose this computer under Relay link."
    }
}
