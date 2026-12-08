//
//  DashboardLANSettingsView.swift
//  Relay
//
//  Sync & Mirror settings: device pairing, LAN broadcast (Mirror), and
//  editable cross-device tabs (Sync) share one page now that pairing is
//  trust infrastructure underneath both, rather than something either
//  feature owns on its own.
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
    @Environment(\.joinSyncedTabAction) private var joinSyncedTabAction
    @Environment(\.leaveSyncedTabAction) private var leaveSyncedTabAction
    @Environment(\.openURL) private var openURL

    @AppStorage("lan_sharing_enabled")
    private var sharingEnabled: Bool = true

    @AppStorage("lan_browser_view_only_enabled")
    private var browserViewOnlyEnabled: Bool = false

    @AppStorage("lan_browser_listen_port")
    private var browserListenPort: Int = 38475

    @AppStorage("lan_allow_unpaired_read")
    private var allowUnpairedRead: Bool = false

    @AppStorage("lan_allow_legacy_unsigned")
    private var allowLegacyUnsigned: Bool = true

    @AppStorage("lan_pairing_code")
    private var legacyPairingCode: String = ""

    @State private var isShowingHelp = false
    @State private var copiedToast: String? = nil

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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    Text("Sync & Mirror")
                        .font(.title2.bold())
                    Button {
                        isShowingHelp = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                    }
                    .buttonStyle(.plain)
                    .help("How Sync and Mirror differ")
                    .popover(isPresented: $isShowingHelp) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Sync & Mirror")
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Mirror broadcasts a live, read-only view of a tab. Sync shares an editable canvas everyone can rearrange. Both use the same device pairing below.")
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(16)
                        .frame(width: 340)
                    }
                }

                Text("Mirror broadcasts a live, read-only view. Sync shares an editable canvas. Approve devices below to let them import mirrors or join synced tabs.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GroupBox("Browser View-Only Link") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(isOn: $browserViewOnlyEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Enable browser view-only link")
                                Text("Creates a stable browser link for this device without advertising to Relay peers or allowing imports.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            if browserViewOnlyEnabled {
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Browser port")
                                            .font(.callout.weight(.semibold))
                                        Text("Relay keeps using this port so the browser URL stays stable.")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }

                                    Spacer()

                                    TextField("Port", text: $browserPortDraft)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 110)
                                        .focused($isBrowserPortFocused)
                                        .onSubmit(commitBrowserPortDraft)
                                        .accessibilityLabel("Browser port")
#if os(iOS)
                                        .keyboardType(.numberPad)
#endif

                                    Button("Reset") {
                                        browserListenPort = BrowserPortValidation.defaultPort
                                        browserPortDraft = String(BrowserPortValidation.defaultPort)
                                        browserPortError = nil
                                    }
                                    .buttonStyle(.bordered)
                                }

                                if let browserPortError {
                                    Label(browserPortError, systemImage: "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Divider().padding(.vertical, 2)
                            }

                            if browserViewOnlyEnabled, let baseURL = lanService.browserBaseURL() {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Viewer link")
                                        .font(.callout.weight(.semibold))
                                    Text(baseURL.absoluteString)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    HStack(spacing: 10) {
                                        Button("Open") {
                                            openURL(baseURL)
                                        }
                                        .buttonStyle(.bordered)

                                        Button("Copy Link") {
                                            copyToPasteboard(baseURL.absoluteString)
                                            copiedToast = "Copied browser viewer link."
                                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                                if copiedToast == "Copied browser viewer link." {
                                                    copiedToast = nil
                                                }
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                    Text("This URL always shows the tab currently open on the source Relay device.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            } else {
                                Text(browserViewOnlyEnabled ? "Waiting for a local LAN address and server port…" : "Turn on browser view-only to generate a link you can paste into Safari or Chrome.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .padding(12)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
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
                    .padding(.top, 2)
                }

                LinkTimecodeShareSettings(relaySharingEnabled: sharingEnabled)

                GroupBox("Devices") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(isOn: $sharingEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Enable LAN sharing")
                                Text("Makes this device visible to other Relay clients for Sync and Mirror.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        Toggle(isOn: $allowUnpairedRead) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Allow view-only without pairing")
                                Text("Relay mirrors can open shared tabs without approval, but importing or joining a Synced Tab still requires pairing.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .disabled(!sharingEnabled)

                        Toggle(isOn: $allowLegacyUnsigned) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Allow computers that haven't been re-paired")
                                Text("Computers paired by older versions of Relay can't prove who they are. Turn this off once every computer has been re-paired.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .disabled(!sharingEnabled)

                        VStack(alignment: .leading, spacing: 5) {
                            SecureField("Legacy pairing code", text: $legacyPairingCode)
                                .textFieldStyle(.roundedBorder)
                            Text("Set the same code on older Relay computers to keep them connected. Newer versions use device approval.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Divider().padding(.vertical, 4)

                        HStack {
                            Text("Devices on this network")
                                .font(.callout.weight(.semibold))
                            Spacer()
                            if !lanService.peers.isEmpty {
                                Text("\(lanService.peers.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if lanService.peers.isEmpty {
                            Text("No devices discovered yet.")
                                .font(.callout)
                            Text("Make sure both Relay devices are on the same network and that Local Network access is allowed.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            ForEach(lanService.peers.sorted(by: { $0.lastSeen > $1.lastSeen })) { peer in
                                DevicesTableRow(peer: peer, lanService: lanService)
                            }
                        }
                    
                    }
                    .padding(.top, 2)
                }

                if let copiedToast {
                    Text(copiedToast)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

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

    private func copyToPasteboard(_ value: String) {
        #if os(iOS)
        UIPasteboard.general.string = value
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}

/// One row of the Devices table: identity, pairing status, per-feature tab
/// counts, and the enable/disable switch (approves/pre-blocks an unpaired
/// device, or revokes/restores trust for a paired one).
private struct DevicesTableRow: View {
    let peer: LANSharedTabsService.Peer
    @ObservedObject var lanService: LANSharedTabsService

    @State private var isConnecting = false
    @State private var showingConnectedNotice = false

    private var status: DevicePairingStatus {
        DevicePairingStore.status(for: peer.deviceId, in: lanService.pairedDevices)
    }

    private var mirroredTabCount: Int {
        lanService.remoteTabs.filter { $0.deviceId == peer.deviceId }.count
    }

    // Only counts tabs actually joined from this device — syncedRemoteManifests holds
    // discoverable-but-not-yet-joined tabs, which aren't "synced" yet and would also
    // double-count an orphaned-then-rediscovered group that reappears there while still
    // sitting in joinedSyncedManifests.
    private var syncedTabCount: Int {
        lanService.joinedSyncedManifests.filter { $0.deviceID == peer.deviceId }.count
    }

    // A synced tab can be joined but no longer actually authorized (e.g. this device's
    // trust with the host was revoked after joining) — every request to the host then
    // silently fails with 401. Surface that here since nothing else in the app does
    // after the old per-tab "Pairing code mismatch" warning was removed along with the
    // settings page it lived on.
    private var hasAuthFailedSyncedTab: Bool {
        lanService.joinedSyncedManifests
            .filter { $0.deviceID == peer.deviceId }
            .contains { lanService.isSyncGroupAuthFailed($0.groupID) }
    }

    // Also covers a paired computer that rejects us without any joined tab involved — e.g. an
    // older Relay build that started pairing and saved this device under its name.
    private var needsReconnect: Bool {
        hasAuthFailedSyncedTab || lanService.peerNeedsReconnect(peer)
    }

    private var statusText: String {
        switch status {
        case .notPaired: return "Not Paired"
        case .paired: return "Paired"
        case .blocked: return "Blocked"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: LANDeviceKind.iconName(for: peer.deviceKind, fallbackDeviceName: peer.deviceName ?? ""))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.deviceName ?? "Device")
                HStack(spacing: 6) {
                    Text(statusText)
                    if mirroredTabCount > 0 {
                        Text("· \(mirroredTabCount) mirrored")
                    }
                    if syncedTabCount > 0 {
                        Text("· \(syncedTabCount) synced")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                // Warnings get their own lines: squeezed into the status row beside the
                // date and buttons, they wrapped every few letters ("Not au-tho-rize-d").
                if needsReconnect {
                    Label("Not authorized", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if status == .paired, !lanService.hasPairingSecret(for: peer.deviceId) {
                    Label("Not secured — re-pair to fix", systemImage: "lock.open.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if status == .paired {
                    Toggle("Share variables across devices", isOn: Binding(
                        get: { lanService.pairedDevices[peer.deviceId]?.sharesVariables == true },
                        set: { lanService.setVariableSharing($0, for: peer) }
                    ))
                    .font(.caption)
                    .controlSize(.small)
                    .help("Share this computer's variables with this linked device and show its variables here. Synced tabs work independently.")
                }
            }
            Spacer()
            // The date and buttons keep their natural width; the name/status column
            // (whose warnings sit on their own lines) wraps by word instead.
            Text(peer.lastSeen.formatted(date: .numeric, time: .shortened))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize()
            // A Not Paired device gets an explicit Connect button rather than the old bare
            // toggle, which looked like a way to "enable" a connection but only ever granted
            // one-sided local trust on whichever device's Settings you used it from — no
            // request was ever sent to the peer. Connect triggers the real live handshake
            // (same approval sheet on the host, same waiting overlay here) that Join/Import
            // already used; a device only gets the disable/forget controls once that
            // handshake has actually succeeded.
            if status == .notPaired {
                Button {
                    isConnecting = true
                    Task {
                        let connected = await lanService.connectToDevice(peer)
                        isConnecting = false
                        showingConnectedNotice = connected
                    }
                } label: {
                    if isConnecting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Connect")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isConnecting)
            } else {
                // A synced tab's group-level authorization can be revoked on the host
                // after joining even though this device's own pairing still looks fine
                // locally (see hasAuthFailedSyncedTab above). connectToDevice would
                // short-circuit on that already-.paired local state without ever
                // contacting the host, so use reconnectDevice, which always performs a
                // fresh handshake, instead of making the user forget-and-rejoin the
                // whole device over one broken sync group.
                if needsReconnect {
                    Button {
                        isConnecting = true
                        Task {
                            _ = await lanService.reconnectDevice(peer)
                            isConnecting = false
                        }
                    } label: {
                        if isConnecting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Reconnect")
                                .fixedSize()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isConnecting)
                }

                Toggle(
                    "",
                    isOn: Binding(
                        get: { status == .paired },
                        set: { newValue in
                            lanService.setDeviceEnabled(newValue, for: peer)
                        }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()

                Menu {
                    Button(role: .destructive) {
                        lanService.forgetDevice(peer)
                    } label: {
                        Label("Forget This Device", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
                .fixedSize()
                .help("Disconnect and forget this device")
            }
        }
        .opacity(status == .blocked ? 0.6 : 1.0)
        .alert("Computer Connected", isPresented: $showingConnectedNotice) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Pairing is ready. To share an editable tab, choose Join next to that tab in Synced Tabs.")
        }
    }
}

/// Validation for the browser view-only port field. Ports below 1024 need root on macOS,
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

/// Which timecode input this device shares with paired devices over the Relay link.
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
        GroupBox("Timecode") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Share timecode", selection: selection) {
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
                #if os(macOS)
                Divider()
                    .padding(.vertical, 4)
                MTCOutSettings()
                #endif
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
            return "Paired devices can follow this device's MIDI or LTC timecode in a Timecode tile, without a Network MIDI session."
            #else
            return "Paired devices can follow this device's MIDI timecode in a Timecode tile, without a Network MIDI session."
            #endif
        }
        if !relaySharingEnabled {
            return "Turn on Enable LAN sharing below so paired devices can see this device's timecode."
        }
        if !hub.isSharing {
            return "Starting timecode sharing…"
        }
        return "Sharing with paired devices. In their Timecode tile, choose this device under Relay link."
    }
}

#if os(macOS)
/// MTC out: send timecode this Mac receives (another Relay device, or LTC) as MIDI timecode.
private struct MTCOutSettings: View {
    @ObservedObject private var output = MTCOutputService.shared
    @ObservedObject private var hub = LinkTimecodeHub.shared
    @ObservedObject private var ltcInputs = LTCInputService.shared

    /// Tags: "off", "link:<device ID>", "ltcdev:<input UID>" (the channel has its own picker).
    private var sourceSelection: Binding<String> {
        Binding(
            get: {
                switch output.source {
                case .off: return "off"
                case .link(let id): return "link:\(id)"
                case .ltc(let ref): return "ltcdev:\(ref.deviceUID)"
                }
            },
            set: { tag in
                if tag.hasPrefix("link:") {
                    let id = String(tag.dropFirst("link:".count))
                    let name = hub.availableSources.first { $0.deviceID == id }?.name ?? output.sourceName
                    output.setSource(.link(deviceID: id), name: name)
                } else if tag.hasPrefix("ltcdev:") {
                    let uid = String(tag.dropFirst("ltcdev:".count))
                    if case .ltc(let current) = output.source, current.deviceUID == uid { return }
                    let name = ltcInputs.devices.first { $0.uid == uid }?.name
                    output.setSource(.ltc(LTCInputRef(deviceUID: uid, channel: 0, deviceName: name)), name: name)
                } else {
                    output.setSource(.off, name: nil)
                }
            }
        )
    }

    private var destinationSelection: Binding<String> {
        Binding(
            get: { output.destination.storedValue },
            set: { output.setDestination(MTCOutDestination(storedValue: $0)) }
        )
    }

    private var missingLinkID: String? {
        guard case .link(let id) = output.source else { return nil }
        return hub.availableSources.contains { $0.deviceID == id } ? nil : id
    }

    private var missingLTCUID: String? {
        guard case .ltc(let ref) = output.source else { return nil }
        return ltcInputs.devices.contains { $0.uid == ref.deviceUID } ? nil : ref.deviceUID
    }

    private var missingDestinationID: Int32? {
        guard case .midi(let id) = output.destination else { return nil }
        return output.destinations.contains { $0.id == id } ? nil : id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Send MIDI timecode", selection: sourceSelection) {
                Text("Off").tag("off")
                if !hub.availableSources.isEmpty || missingLinkID != nil {
                    Section("Relay link") {
                        ForEach(hub.availableSources) { source in
                            Text(source.name).tag("link:\(source.deviceID)")
                        }
                        if let missing = missingLinkID {
                            Text("\(output.sourceName ?? "Saved device") (not sharing)").tag("link:\(missing)")
                        }
                    }
                }
                Section("Audio (LTC)") {
                    ForEach(ltcInputs.devices) { device in
                        Text(device.name).tag("ltcdev:\(device.uid)")
                    }
                    if let missing = missingLTCUID {
                        Text("\(output.sourceName ?? "Saved input") (not connected)").tag("ltcdev:\(missing)")
                    }
                }
            }
            if case .ltc(let ref) = output.source {
                LTCChannelPicker(deviceUID: ref.deviceUID, channel: Binding(
                    get: { ref.channel },
                    set: { channel in
                        var updated = ref
                        updated.channel = channel
                        output.setSource(.ltc(updated), name: output.sourceName)
                    }
                ))
            }
            if output.source != .off {
                Picker("MIDI output", selection: destinationSelection) {
                    Text("Relay Timecode (virtual port)").tag(MTCOutDestination.virtualPort.storedValue)
                    ForEach(output.destinations) { destination in
                        Text(destination.name).tag(MTCOutDestination.midi(destination.id).storedValue)
                    }
                    if let missing = missingDestinationID {
                        Text("Saved output (not connected)").tag(MTCOutDestination.midi(missing).storedValue)
                    }
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    if let status = output.statusLine() {
                        Text(status)
                            .font(.caption)
                    }
                }
            }
            Text("Sends timecode this Mac receives as MIDI timecode, for lighting, video and DAW apps. Other apps on this Mac can pick Relay Timecode as a MIDI input.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            output.refreshDestinations()
            ltcInputs.refreshDevices()
        }
    }
}
#endif
