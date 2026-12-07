import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Devices step: scans the network with the same ExternalDeviceDiscoveryService and the
/// same add logic (`ExternalDeviceScanAdding`) as Settings › External Devices, so a device
/// added here is saved exactly as one added there.
///
/// States: scanning (placeholder rows until the first result, then results as they're
/// found, grouped by kind), found, nothing found, Local Network denied, and scan error.
/// Devices the scan can't find are added by IP with the External Devices editor.
struct OnboardingDevicesStepView: View {
    @StateObject private var discoveryService = ExternalDeviceDiscoveryService()
    @ObservedObject private var store = ExternalDevicesStore.shared
    @EnvironmentObject private var lanService: LANSharedTabsService
    /// The device the Add by IP editor is showing (drives the sheet).
    @State private var manualDevice: ManualDevice?
    /// The same device, kept until the sheet's onDismiss has checked it.
    @State private var pendingManualDeviceID: ExternalDeviceConfig.ID?

    private var results: [ExternalDeviceDiscoveryResult] {
        discoveryService.results.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return lhs.kind.displayName.localizedCaseInsensitiveCompare(rhs.kind.displayName) == .orderedAscending
            }
            return displayName(lhs).localizedStandardCompare(displayName(rhs)) == .orderedAscending
        }
    }

    private var addableResults: [ExternalDeviceDiscoveryResult] {
        results.filter { if case .new = match($0) { return true } else { return false } }
    }

    private var isDenied: Bool { ExternalDeviceScanAdding.isLocalNetworkDenied(discoveryService) }

    private var scanError: String? {
        discoveryService.statusText.hasPrefix("Scan error") ? discoveryService.statusText : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isDenied {
                deniedState
            } else {
                statusRow
                if let problem = discoveryService.shureListenerProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let scanError {
                    Label(scanError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if results.isEmpty {
                    if discoveryService.isScanning {
                        OnboardingSkeletonList()
                        Spacer(minLength: 0)
                    } else {
                        emptyState
                    }
                } else {
                    resultsList
                }
            }
            Text(ExternalDeviceScanAdding.cannotFindNote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { discoveryService.startScan() }
        .onDisappear {
            discoveryService.stopScan()
            ExternalDeviceScanAdding.backfillScanIdentities(service: discoveryService, store: store)
        }
        .sheet(item: $manualDevice, onDismiss: removeUntouchedManualDevice) { device in
            ExternalDevicesSettingsView(initialDeviceID: device.id, entryMode: .editDeviceOnly)
                .environmentObject(lanService)
        }
    }

    // MARK: Status

    private var statusRow: some View {
        HStack(spacing: 8) {
            if discoveryService.isScanning {
                ProgressView()
                    .controlSize(.small)
                Text(results.isEmpty ? "Scanning this network…" : "Scanning… found \(results.count) so far")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if !results.isEmpty {
                Text(results.count == 1 ? "Found 1 device" : "Found \(results.count) devices")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !discoveryService.isScanning, addableResults.count > 1 {
                Button("Add All") { add(addableResults) }
            }
            if !results.isEmpty || discoveryService.isScanning {
                Button("Scan Again") { discoveryService.startScan() }
                    .disabled(discoveryService.isScanning)
                Button("Add by IP…", action: addByIP)
            }
        }
        .font(.callout)
        .frame(minHeight: 28)
    }

    // MARK: Results

    /// Results split into the groups people think in: consoles and wireless.
    private var groups: [(title: String, results: [ExternalDeviceDiscoveryResult])] {
        let consoles = results.filter { !OnboardingTint.isWireless($0.kind) }
        let wireless = results.filter { OnboardingTint.isWireless($0.kind) }
        return [("Consoles", consoles), ("Wireless", wireless)].filter { !$0.results.isEmpty }
    }

    private var resultsList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(groups.enumerated()), id: \.element.title) { groupIndex, group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            OnboardingSectionLabel(group.title)
                            Text("\(group.results.count)")
                                .font(.caption.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                        OnboardingGroupedList {
                            ForEach(group.results, id: \.id) { result in
                                resultRow(result)
                            }
                        }
                    }
                    .onboardingStaggerIn(groupIndex)
                }
            }
            .padding(.bottom, 4)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func resultRow(_ result: ExternalDeviceDiscoveryResult) -> some View {
        let match = match(result)
        let name = displayName(result)
        return OnboardingChecklistRow(
            icon: result.kind.systemImage,
            title: name,
            subtitle: subtitle(for: result, match: match),
            tint: OnboardingTint.device(result.kind)
        ) {
            switch match {
            case .alreadyAdded:
                OnboardingStatusPill(text: "Added", isDone: true)
                    .transition(.opacity)
            case .moved:
                Button("Update IP") { add(result) }
                    .controlSize(.small)
                    .accessibilityLabel("Update \(name) to its new IP address")
            case .new:
                Button("Add") { add(result) }
                    .controlSize(.small)
                    .accessibilityLabel("Add \(name)")
            }
        }
    }

    private func subtitle(for result: ExternalDeviceDiscoveryResult, match: ExternalDeviceScanMatch) -> String {
        var line = "\(result.kind.displayName) · \(result.displayHost)"
        if case .moved(_, let previousHost) = match {
            line += " · was \(previousHost)"
        }
        return line
    }

    // MARK: Empty and denied

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No devices found", systemImage: "wifi.exclamationmark")
        } description: {
            Text("Check that this \(DeviceCopy.thisDevice) is on the same network as your mixers and receivers, then scan again.")
        } actions: {
            HStack {
                Button("Scan Again") { discoveryService.startScan() }
                Button("Add by IP…", action: addByIP)
            }
            // Without this the view squeezes the buttons to equal widths and truncates.
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var deniedState: some View {
        ContentUnavailableView {
            Label("Relay can't see your network", systemImage: "network.slash")
        } description: {
            #if os(macOS)
            Text("Turn on Relay under Local Network in System Settings › Privacy & Security, then scan again.")
            #else
            Text("Turn on Local Network for Relay in Settings, then scan again.")
            #endif
        } actions: {
            HStack {
                Button(DeviceCopy.openSettingsTitle, action: openLocalNetworkSettings)
                    .buttonStyle(.borderedProminent)
                Button("Scan Again") { discoveryService.startScan() }
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private enum DeviceCopy {
        #if os(macOS)
        static let thisDevice = "Mac"
        static let openSettingsTitle = "Open System Settings"
        #else
        static let thisDevice = "iPad"
        static let openSettingsTitle = "Open Settings"
        #endif
    }

    private func openLocalNetworkSettings() {
        #if os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
        #else
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #endif
    }

    // MARK: Actions

    private func displayName(_ result: ExternalDeviceDiscoveryResult) -> String {
        ExternalDeviceScanAdding.displayName(for: result, service: discoveryService)
    }

    private func match(_ result: ExternalDeviceDiscoveryResult) -> ExternalDeviceScanMatch {
        ExternalDeviceScanAdding.match(for: result, service: discoveryService, store: store)
    }

    private func add(_ result: ExternalDeviceDiscoveryResult) {
        add([result])
    }

    /// Adds or moves each device, then reads their details (channel names, Shure names) as
    /// one batch, so Add All refreshes Shure devices a few at a time rather than all at once.
    private func add(_ results: [ExternalDeviceDiscoveryResult]) {
        var added: [ExternalDeviceConfig] = []
        var moved: [ExternalDeviceConfig] = []
        withAnimation(.easeOut(duration: 0.15)) {
            for result in results {
                switch match(result) {
                case .alreadyAdded:
                    break
                case .moved(let deviceID, let previousHost):
                    ExternalDeviceScanAdding.updateMovedDevice(deviceID, from: previousHost, to: result, store: store)
                    if let device = store.devices.first(where: { $0.id == deviceID }) {
                        moved.append(device)
                    }
                case .new:
                    added.append(ExternalDeviceScanAdding.add(result, service: discoveryService, store: store))
                }
            }
        }
        ExternalDeviceScanAdding.readDetailsAfterAdding(added: added, moved: moved)
    }

    /// Adds a device with no address and opens the External Devices editor on it.
    private func addByIP() {
        discoveryService.stopScan()
        let id = store.addDevice(name: Self.manualDeviceName, host: "").id
        pendingManualDeviceID = id
        manualDevice = ManualDevice(id: id)
    }

    /// If the editor was closed without entering an address, the blank device is removed
    /// rather than left behind in Settings.
    private func removeUntouchedManualDevice() {
        defer { pendingManualDeviceID = nil }
        guard let id = pendingManualDeviceID,
              let index = store.devices.firstIndex(where: { $0.id == id }) else { return }
        let device = store.devices[index]
        if device.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, device.name == Self.manualDeviceName {
            store.removeDevices(at: IndexSet(integer: index))
        }
    }

    private static let manualDeviceName = "New Device"

    private struct ManualDevice: Identifiable {
        let id: ExternalDeviceConfig.ID
    }
}
