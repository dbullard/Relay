//
//  ExternalDevicesSettingsView.swift
//  Relay
//
//  Created by David Bullard on 11/19/25.
//

import SwiftUI
import UniformTypeIdentifiers
import Network
import Combine
#if os(macOS)
import CoreMIDI
import AppKit
#endif

private let sennheiserEnabled: Bool = true

struct ExternalDevicesSettingsView: View {
    @StateObject private var store = ExternalDevicesStore.shared
    @StateObject private var discoveryService = ExternalDeviceDiscoveryService()
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var lanService: LANSharedTabsService

    enum EntryMode {
        /// Shows the full External Devices settings experience (device list + editor).
        case full
        /// Legacy alias for `full` (kept so older call sites still compile).
        case list
        /// Opens directly into editing a specific device (hides list UI).
        case editDeviceOnly
    }


    /// If provided, the view will auto-select this device and open the editor when it appears.
    let initialDeviceID: ExternalDeviceConfig.ID?
    let entryMode: EntryMode

    @State private var selectedDeviceID: ExternalDeviceConfig.ID?
    @State private var selectedDeviceIDs: Set<ExternalDeviceConfig.ID> = []
    /// The device whose settings page is open in place of the list. Edits save as they're made.
    @State private var detailDeviceID: ExternalDeviceConfig.ID?
    /// The device whose page shows the Device Type picker: one just added, or one whose
    /// type someone chose to change from the page's More Actions menu.
    @State private var deviceTypePickerID: ExternalDeviceConfig.ID?
    @State private var showsDiscoverySheet: Bool = false
    /// Set by the scan sheet's "Add by IP" button; the editor opens once the sheet is gone.
    @State private var addsDeviceAfterScanSheet: Bool = false
    @State private var isRefreshingShureAfterScan: Bool = false
    /// A refresh running without the progress sheet (after adding devices from a scan).
    @State private var isRefreshingShureInBackground: Bool = false
    @State private var shureRefreshStatus: String = "Refreshing Shure device names…"
    @State private var shureRefreshToken: UUID = UUID()
    /// Edit mode: rows show a checkbox and a drag handle, a tap ticks a row instead of
    /// opening it, and the bottom bar offers Select All and Delete. Works the same by touch.
    @State private var isEditingList: Bool = false

    @State private var searchText: String = ""
    @State private var isShowingHelp: Bool = false
    @State private var isCopyingSetup = false
    /// The last delete, shown in the Undo bar until the user undoes it, deletes something
    /// else, or leaves the page.
    @State private var recentDeletion: RecentExternalDeviceDeletion?
    /// What uses the open device page's device, for the Delete Device section.
    @State private var pageDeviceUsage: ExternalDeviceUsage?
#if os(macOS)
    /// Handle drag in Edit mode (macOS). Rows move by their handle: the row being dragged
    /// and an insertion line follow the pointer, and releasing moves it.
    @State private var draggingDeviceID: ExternalDeviceConfig.ID?
    /// Where the dragged row would land, as a `List.onMove` destination within its group.
    @State private var dragDestination: Int?
    /// Each row's vertical centre on screen while in Edit mode, to find the drop point.
    @State private var rowMidY: [ExternalDeviceConfig.ID: CGFloat] = [:]
    /// When the last handle drag ended. The release can also count as a tap on the row,
    /// which would tick the device just moved.
    @State private var lastHandleDragEnd = Date.distantPast
#endif
    @State private var selectedDiscoveryKeys: Set<String> = []
    @FocusState private var isListFocused: Bool
    private let hiddenKinds: Set<ExternalDeviceKind> = {
        var set: Set<ExternalDeviceKind> = []
        if !RelayBuildConfig.isVistaIntegrationEnabled {
            set.insert(.vistaConsole)
        }
        if !sennheiserEnabled {
            set.insert(.sennheiserWireless)
        }
        return set
    }()

    private var visibleKinds: [ExternalDeviceKind] {
        ExternalDeviceKind.sortedByDisplayName(
            ExternalDeviceKind.allCases.filter { !hiddenKinds.contains($0) }
        )
    }


    private func isX32FamilyModel(_ modelIdentifier: String?) -> Bool {
        X32ModelIdentifier.matches(modelIdentifier)
    }

    init(initialDeviceID: ExternalDeviceConfig.ID? = nil, entryMode: EntryMode = .full) {
        self.initialDeviceID = initialDeviceID
        self.entryMode = entryMode
        _selectedDeviceID = State(initialValue: initialDeviceID)
        _selectedDeviceIDs = State(initialValue: initialDeviceID.map { [$0] } ?? [])
    }

    /// Devices grouped by type. Within a type they keep the saved order, which the user
    /// sets by dragging in Edit mode (and which the Wireless Overview tile and pickers use).
    private var devicesGroupedByKind: [(kind: ExternalDeviceKind, devices: [ExternalDeviceConfig])] {
        let grouped = Dictionary(grouping: filteredDevices) { $0.kind }
        return ExternalDeviceKind.sortedByDisplayName(Array(grouped.keys)).map { kind in
            (kind, grouped[kind] ?? [])
        }
    }

    private var filteredDevices: [ExternalDeviceConfig] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let visibleDevices = store.devices.filter { !hiddenKinds.contains($0.kind) }
        guard !trimmed.isEmpty else { return visibleDevices }
        let query = trimmed.lowercased()
        return visibleDevices.filter { device in
            let hostPort = "\(device.host):\(device.port)".lowercased()
            return device.name.lowercased().contains(query)
                || hostPort.contains(query)
                || device.kind.displayName.lowercased().contains(query)
        }
    }

#if os(iOS)
    private var listEditMode: EditMode {
        isEditingList ? .active : .inactive
    }
#endif

    private var visibleDeviceIDsInListOrder: [ExternalDeviceConfig.ID] {
        devicesGroupedByKind
            .flatMap(\.devices)
            .map(\.id)
    }

    private var visibleDeviceIDs: [ExternalDeviceConfig.ID] {
        store.devices.filter { !hiddenKinds.contains($0.kind) }.map(\.id)
    }

    private func openEditor(for id: ExternalDeviceConfig.ID, proxy: ScrollViewProxy) {
        // Open after the view has mounted (fixes "works second time").
        Task { @MainActor in
            await Task.yield()
            selectedDeviceID = id
            selectedDeviceIDs = [id]
            deviceTypePickerID = nil
            detailDeviceID = id
        }
    }

    // Helper for PSM900 detection
    private func isPSM900(_ device: ExternalDeviceConfig) -> Bool {
        if let code = device.shureModelIdentifier?.uppercased(), code.contains("PSM900") {
            return true
        }
        let upper = device.name.uppercased()
        return upper.contains("PSM 900") || upper.contains("PSM900")
    }

    private func isPSM1000Name(_ name: String) -> Bool {
        let upper = name.uppercased()
        return upper.contains("P10T") || upper.contains("PSM 1000") || upper.contains("PSM1000")
    }

    var body: some View {
        // In deep-link mode we want to land directly on the editor (no underlying list UI).
        Group {
            if entryMode == .editDeviceOnly {
                editDeviceOnlyBody
            } else {
                fullSettingsBody
            }
        }
        .onAppear {
            lanService.setPollingOverrideDisabled(true)
        }
        .onDisappear {
            lanService.setPollingOverrideDisabled(false)
        }
    }

    // MARK: - Full/List Settings Body

    private var fullSettingsBody: some View {
        ScrollViewReader { proxy in
            fullSettingsContent(proxy: proxy)
        }
    }

    private func fullSettingsContent(proxy: ScrollViewProxy) -> some View {
        // The list stays mounted (hidden) while a device page is open, so Back returns to the
        // same scroll position instead of a freshly built list scrolled to the top.
        let isShowingPage = detailDeviceBinding != nil
        let content = ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow(proxy: proxy)
#if os(macOS)
                // Stays in Edit mode so a search can narrow what to select (dragging is
                // off while a search is active; the handles say so).
                searchRow
#endif
                devicesList
                if let recentDeletion {
                    deletionUndoBar(recentDeletion)
                }
                listBottomBar
            }
            .opacity(isShowingPage ? 0 : 1)
            .allowsHitTesting(!isShowingPage)
            .accessibilityHidden(isShowingPage)
            // Keeps the hidden list's keyboard shortcuts (Delete, Return) from acting
            // while the page is open.
            .disabled(isShowingPage)

            if let detailBinding = detailDeviceBinding {
                devicePage(detailBinding, showsBack: true)
            }
        }
        #if os(iOS)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
        .padding(.top, 0)
        #else
        .padding(16)
        #endif
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #if os(iOS)
        let base = AnyView(
            Group {
                if #available(iOS 16.0, *) {
                    content
                        .navigationTitle("External Devices")
                        .searchable(
                            text: $searchText,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "Search devices"
                        )
                } else {
                    content
                        .navigationTitle("External Devices")
                        .searchable(text: $searchText, prompt: "Search devices")
                }
            }
        )
        #else
        let base = AnyView(content)
        #endif

        let withSheet = base
            .sheet(isPresented: $showsDiscoverySheet, onDismiss: {
                guard addsDeviceAfterScanSheet else { return }
                addsDeviceAfterScanSheet = false
                addNewDevice(proxy: nil)
            }) {
                discoverySheet
            }
            .sheet(isPresented: $isRefreshingShureAfterScan) {
                shureRefreshSheet
            }
            .copySetupFromFile(isPresented: $isCopyingSetup)
            .onChange(of: showsDiscoverySheet) { _, isPresented in
                if !isPresented {
                    discoveryService.stopScan()
                }
            }

        // Leaving the page drops the Undo bar: the delete stays done.
        let withAllDialog = withSheet
            .onDisappear {
                recentDeletion = nil
            }

        let withLifecycle = withAllDialog
        .task(id: initialDeviceID) {
            // If we were launched with an initial id, prefer it as selection.
            if let id = initialDeviceID {
                selectedDeviceID = id
                selectedDeviceIDs = [id]
            }

            // Default selection for full/list mode.
            if selectedDeviceID == nil, let first = store.devices.first {
                selectedDeviceID = first.id
                selectedDeviceIDs = [first.id]
            }

            // If initial device exists, open the editor.
            if let id = initialDeviceID,
               store.devices.contains(where: { $0.id == id }) {
                openEditor(for: id, proxy: proxy)
            }
        }
        .onChange(of: selectedDeviceIDs, initial: false) { _, newValue in
            if newValue.count == 1 {
                selectedDeviceID = newValue.first
            } else if newValue.isEmpty {
                selectedDeviceID = nil
            }
        }
        .onChange(of: store.devices.map(\.id)) { _, _ in
            // Re-apply initial selection once devices load.
            if let id = initialDeviceID, store.devices.contains(where: { $0.id == id }) {
                if selectedDeviceID != id {
                    selectedDeviceID = id
                    selectedDeviceIDs = [id]
                }
                return
            }

            // Otherwise ensure we have *some* selection.
            if selectedDeviceID == nil, let first = store.devices.first {
                selectedDeviceID = first.id
                selectedDeviceIDs = [first.id]
            }

            // If current selection was deleted, clear it.
            if let selected = selectedDeviceID,
               !store.devices.contains(where: { $0.id == selected }) {
                selectedDeviceID = nil
            }
            let validIDs = Set(store.devices.map(\.id))
            let pruned = selectedDeviceIDs.intersection(validIDs)
            if pruned != selectedDeviceIDs {
                selectedDeviceIDs = pruned
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .prodlinkOpenExternalDeviceSettings)) { note in
            guard let id = note.object as? ExternalDeviceConfig.ID else { return }
            guard store.devices.contains(where: { $0.id == id }) else { return }
            openEditor(for: id, proxy: proxy)
        }
        .onChange(of: store.devices.map(\.id)) { _, ids in
            // The open device was deleted (here or elsewhere): go back to the list.
            if let id = detailDeviceID, !ids.contains(id) {
                detailDeviceID = nil
            }
        }

#if os(macOS)
        return withLifecycle.toolbar { }
#else
        return withLifecycle.toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                externalDevicesToolbar(proxy: proxy)
            }
        }
#endif
    }

    private func headerRow(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
#if os(macOS)
                Text("External Devices")
                    .font(.title2.bold())

                Button {
                    isShowingHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Help")
                .help("About External Devices")
                .popover(isPresented: $isShowingHelp, arrowEdge: .bottom) {
                    externalDevicesHelp
                }
#endif

                Spacer()

#if os(macOS)
                if isEditingList {
                    Button("Done") {
                        stopEditingList()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Scan Network\u{2026}") {
                        showsDiscoverySheet = true
                    }
                    .controlSize(.large)
                    .help("Find consoles and wireless receivers on this network")

                    Button {
                        addNewDevice(proxy: proxy)
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .controlSize(.large)
                    .help("Add a Device by IP Address")
                    .accessibilityLabel("Add Device")

                    Button("Edit") {
                        startEditingList()
                    }
                    .controlSize(.large)
                    .disabled(visibleDeviceIDs.isEmpty)
                    .help("Select devices to delete, or drag them into a new order")
                }
#endif
            }

            if !store.devices.isEmpty {
                Text(isEditingList ? editingHelpText : listHelpText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var editingHelpText: String {
#if os(iOS)
        return "Tap devices to select them. Drag a handle to change the order within a type."
#else
        return "Click devices to select them. Drag a row by its handle to change the order within a type."
#endif
    }

    private var listHelpText: String {
#if os(iOS)
        return "Consoles and wireless receivers Relay can show and control. Tap one to change its settings."
#else
        return "Consoles and wireless receivers Relay can show and control. Click one to change its settings."
#endif
    }

    private var externalDevicesHelp: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("External Devices")
                .font(.headline)
            Text("Add the mixers and wireless receivers Relay should talk to. Modules show their status, and Automation nodes control them.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Scan Network finds most of them. Add the rest by IP address with +.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 280)
    }

#if os(macOS)
    private var searchRow: some View {
        HStack {
            TextField("Search devices", text: $searchText, prompt: Text("Search by name, model or IP"))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 280)
            Spacer()
        }
    }
#endif

    private func externalDevicesToolbar(proxy: ScrollViewProxy) -> some View {
        Group {
            if isEditingList {
                Button("Done") {
                    stopEditingList()
                }
                .fontWeight(.semibold)
            } else {
                Button {
                    isShowingHelp = true
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .help("External Devices Help")
                .accessibilityLabel("Help")
#if os(iOS)
                .popover(isPresented: $isShowingHelp, arrowEdge: .top) {
                    externalDevicesHelp
                }
#endif

                Button {
                    showsDiscoverySheet = true
                } label: {
                    Image(systemName: "dot.radiowaves.left.and.right")
                }
                .help("Scan Network")
                .accessibilityLabel("Scan Network")

                Button {
                    addNewDevice(proxy: proxy)
                } label: {
                    Image(systemName: "plus")
                }
                .help("Add Device")
                .accessibilityLabel("Add Device")

                Button("Edit") {
                    startEditingList()
                }
                .disabled(visibleDeviceIDs.isEmpty)
            }
        }
    }

    private var discoverySheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Network Scan")
                        .font(.headline)
                    Spacer()
                    Button(allDiscoverySelected ? "Unselect All" : "Select All") {
                        if allDiscoverySelected {
                            clearAllDiscoverySelections()
                        } else {
                            selectAllDiscoverySelections()
                        }
                    }
                    .buttonStyle(.bordered)
                    Button {
                        if discoveryService.isScanning {
                            discoveryService.stopScan()
                        } else {
                            discoveryService.startScan()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if discoveryService.isScanning {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                            }
                            Text(discoveryService.isScanning ? "Stop" : "Scan")
                        }
                    }
                    .buttonStyle(.bordered)
                }

                Text(discoveryService.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let problem = discoveryService.shureListenerProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if ExternalDeviceScanAdding.isLocalNetworkDenied(discoveryService) {
#if os(macOS)
                    Button("Open Local Network Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)
#endif
                    Text("Bundle ID: \(Bundle.main.bundleIdentifier ?? "Unknown")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                List {
                    ForEach(discoveryResultsByKind, id: \.0) { kind, results in
                        Section(kind.displayName) {
                            ForEach(results) { result in
                                discoveryRow(result)
                            }
                        }
                    }

                    if discoveryService.results.isEmpty {
                        Section {
                            Text("No devices discovered yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
#if os(iOS)
            .listStyle(.insetGrouped)
#else
            .listStyle(.inset)
#endif
            missingDeviceHintRow
            HStack {
                Button("Cancel") {
                    selectedDiscoveryKeys.removeAll()
                    discoveryService.stopScan()
                    showsDiscoverySheet = false
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                if !discoveryService.results.isEmpty, selectableDiscoveryResults.isEmpty {
                    Text("Everything found is already added")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if actionableDiscoverySelection.isEmpty && !discoveryService.results.isEmpty {
                    Text("Select devices to add")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Button(action: {
                    backfillScanIdentities()
                    let outcome = applySelectedDiscoveryResults()
                    ExternalDeviceScanAdding.syncConsoleChannelNames(outcome.added)
                    selectedDiscoveryKeys.removeAll()
                    discoveryService.stopScan()
                    showsDiscoverySheet = false
                    // Read only the new and moved Shure devices, in the background: the
                    // rest are already connected, and the list stays usable meanwhile.
                    let touchedIDs = Set((outcome.added + outcome.updated).map(\.id))
                    let shureDevices = store.devices.filter {
                        $0.kind == .shureWireless && touchedIDs.contains($0.id)
                    }
                    startShureRefresh(devices: shureDevices, presentsProgress: false)
                }) {
                    Text(discoveryAddButtonTitle)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(actionableDiscoverySelection.isEmpty)
            }
            }
            .padding(16)
            .onAppear {
                selectedDiscoveryKeys.removeAll()
                discoveryService.startScan()
            }
            .onDisappear {
                discoveryService.stopScan()
                backfillScanIdentities()
            }

        .frame(minWidth: 520, minHeight: 520)
    }

    }

    /// Pinned under the scan list (not in it), so it stays in view however long the list gets.
    private var missingDeviceHintRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "questionmark.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Don't see a device?")
                    .font(.callout.weight(.medium))
                Text(ExternalDeviceScanAdding.missingDeviceHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Add by IP…") {
                selectedDiscoveryKeys.removeAll()
                discoveryService.stopScan()
                addsDeviceAfterScanSheet = true
                showsDiscoverySheet = false
            }
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    private func discoveryRow(_ result: ExternalDeviceDiscoveryResult) -> some View {
        let match = scanMatch(for: result)
        let name = scannedDisplayName(for: result)
        let isAdded = match.isAlreadyAdded
        let isSelected = !isAdded && selectedDiscoveryKeys.contains(discoveryKey(for: result))
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.body)
                        .foregroundStyle(isAdded ? HierarchicalShapeStyle.secondary : .primary)
                    if isPreviewScanResult(result) {
                        PreviewBadgeView(fontSize: 9)
                    }
                    if result.isProvisional {
                        discoveryTag("Provisional", tint: .secondary)
                    }
                    switch match {
                    case .alreadyAdded:
                        discoveryTag("Added", tint: .secondary)
                    case .moved:
                        discoveryTag("New IP", tint: .orange)
                    case .new:
                        EmptyView()
                    }
                }
                Text(detailLine(for: result, match: match))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isAdded {
                Image(systemName: "checkmark.circle")
                    .imageScale(.large)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("\(name) is already added")
            } else {
                Button {
                    toggleDiscoverySelection(result)
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .imageScale(.large)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isSelected ? "Deselect \(name)" : "Select \(name)")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isAdded else { return }
            toggleDiscoverySelection(result)
        }
    }

    /// Same rule as the saved device list, applied to what the scan identified.
    private func isPreviewScanResult(_ result: ExternalDeviceDiscoveryResult) -> Bool {
        ExternalDeviceConfig.isPreviewIntegration(
            kind: result.kind,
            consoleModel: result.consoleModelIdentifier.flatMap(AudioConsoleModel.from(identifier:)),
            shureModel: resolvedShureModelIdentifier(for: result).flatMap(ShureNetworkModel.init(rawValue:))
        )
    }

    private func discoveryTag(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.2)))
    }

    /// How a scan row relates to the saved devices: by SLP device ID, then IP, then (Shure)
    /// the device name read during the scan.
    private func scanMatch(for result: ExternalDeviceDiscoveryResult) -> ExternalDeviceScanMatch {
        ExternalDeviceScanAdding.match(for: result, service: discoveryService, store: store)
    }

    /// The name the device reported (MIC3.101) when the scan read one; otherwise the
    /// advertised name, which for Shure is only the factory model string.
    private func scannedDisplayName(for result: ExternalDeviceDiscoveryResult) -> String {
        ExternalDeviceScanAdding.displayName(for: result, service: discoveryService)
    }

    private var selectableDiscoveryResults: [ExternalDeviceDiscoveryResult] {
        discoveryService.results.filter { !scanMatch(for: $0).isAlreadyAdded }
    }

    /// Selected rows that Add would act on, paired with what it would do to each.
    private var actionableDiscoverySelection: [(result: ExternalDeviceDiscoveryResult, match: ExternalDeviceScanMatch)] {
        discoveryService.results.compactMap { result in
            guard selectedDiscoveryKeys.contains(discoveryKey(for: result)) else { return nil }
            let match = scanMatch(for: result)
            return match.isAlreadyAdded ? nil : (result, match)
        }
    }

    /// Records what the scan learned about devices already added: the SLP device ID, so a
    /// later scan still recognises them after an IP change, and the device name when none
    /// is saved. Leaves values that are already set alone.
    private func backfillScanIdentities() {
        ExternalDeviceScanAdding.backfillScanIdentities(service: discoveryService, store: store)
    }

    private var shureRefreshSheet: some View {
        VStack(spacing: 16) {
            ProgressView()
                .progressViewStyle(.circular)
            Text("Refreshing Devices")
                .font(.headline)
            Text(shureRefreshStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(minWidth: 320, minHeight: 200)
    }

    private var discoveryResultsByKind: [(ExternalDeviceKind, [ExternalDeviceDiscoveryResult])] {
        let grouped = Dictionary(grouping: discoveryService.results) { $0.kind }
        return grouped
            .sorted { $0.key.displayName.localizedCaseInsensitiveCompare($1.key.displayName) == .orderedAscending }
            .map { group in
                // Sort by the name shown: for Shure that's the name the device reported, not
                // the factory model string the results arrive sorted by.
                let sorted = group.value.sorted {
                    scannedDisplayName(for: $0).localizedStandardCompare(scannedDisplayName(for: $1)) == .orderedAscending
                }
                return (kind: group.key, results: sorted)
            }
    }

    private func detailLine(for result: ExternalDeviceDiscoveryResult, match: ExternalDeviceScanMatch) -> String {
        var line = "\(result.displayHost):\(result.port)"
        if result.kind == .sennheiserWireless {
            let model = discoveryService.sennheiserModel(for: result)?.rawValue ?? "Model unknown"
            line = "\(model) - \(line)"
        } else if let model = normalizedShureModelName(result.model), !model.isEmpty {
            line = "\(model) - \(line)"
        }
        if case .moved(_, let previousHost) = match {
            line += " · was \(previousHost)"
        }
        return line
    }

    private func discoveryKey(for result: ExternalDeviceDiscoveryResult) -> String {
        ExternalDeviceScanAdding.key(for: result)
    }

    private func resolvedDiscoveryPort(for result: ExternalDeviceDiscoveryResult) -> UInt16 {
        ExternalDeviceScanAdding.port(for: result)
    }

    private func resolvedShureDeviceIDName(for result: ExternalDeviceDiscoveryResult) -> String? {
        ExternalDeviceScanAdding.shureDeviceIDName(for: result, service: discoveryService)
    }

    private func resolvedShureModelIdentifier(for result: ExternalDeviceDiscoveryResult) -> String? {
        ExternalDeviceScanAdding.shureModelIdentifier(for: result, service: discoveryService)
    }

    private func normalizedShureModelName(_ raw: String?) -> String? {
        ExternalDeviceScanAdding.normalizedShureModelName(raw)
    }

    private func startResyncDevices() {
        let shureDevices = store.devices.filter { $0.kind == .shureWireless }
        let x32Devices = store.devices.filter { device in
            device.kind == .audioConsole && device.isEnabled && isX32FamilyModel(device.consoleModelIdentifier)
        }
        guard !shureDevices.isEmpty || !x32Devices.isEmpty else { return }

        isRefreshingShureInBackground = false
        isRefreshingShureAfterScan = true
        let refreshToken = UUID()
        shureRefreshToken = refreshToken
        shureRefreshStatus = "Resyncing devices…"

        Task.detached(priority: .utility) {
            // Hard stop so the modal can't hang forever.
            Task.detached(priority: .background) {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                await MainActor.run {
                    guard isRefreshingShureAfterScan, shureRefreshToken == refreshToken else { return }
                    shureRefreshStatus = "Timed out refreshing devices."
                    isRefreshingShureAfterScan = false
                }
            }

            if !shureDevices.isEmpty {
                await runShureRefresh(devices: shureDevices, refreshToken: refreshToken)
            }

            if !x32Devices.isEmpty {
                await runX32Resync(devices: x32Devices, refreshToken: refreshToken)
            }

            await MainActor.run {
                if shureRefreshToken == refreshToken {
                    isRefreshingShureAfterScan = false
                }
            }
        }
    }

    /// Reads names and channels from `devices`. With `presentsProgress` false it runs without
    /// the blocking progress sheet.
    private func startShureRefresh(devices: [ExternalDeviceConfig], presentsProgress: Bool = true) {
        guard !devices.isEmpty else { return }

        if presentsProgress {
            isRefreshingShureAfterScan = true
        } else {
            isRefreshingShureInBackground = true
        }
        let refreshToken = UUID()
        shureRefreshToken = refreshToken
        shureRefreshStatus = "Refreshing Shure devices…"

        Task.detached(priority: .utility) {
            // Hard stop so the refresh can't hang forever.
            Task.detached(priority: .background) {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                await MainActor.run {
                    guard isShureRefreshCurrent(refreshToken) else { return }
                    shureRefreshStatus = "Timed out refreshing Shure devices."
                    isRefreshingShureAfterScan = false
                    isRefreshingShureInBackground = false
                }
            }

            await runShureRefresh(devices: devices, refreshToken: refreshToken)

            await MainActor.run {
                if shureRefreshToken == refreshToken {
                    isRefreshingShureAfterScan = false
                    isRefreshingShureInBackground = false
                }
            }
        }
    }

    private func isShureRefreshCurrent(_ refreshToken: UUID) -> Bool {
        (isRefreshingShureAfterScan || isRefreshingShureInBackground) && shureRefreshToken == refreshToken
    }

    private func runShureRefresh(devices: [ExternalDeviceConfig], refreshToken: UUID) async {
        await ExternalDeviceScanAdding.refreshShureDevices(
            devices,
            status: { message in await MainActor.run { shureRefreshStatus = message } },
            shouldContinue: { await MainActor.run { isShureRefreshCurrent(refreshToken) } }
        )
    }

    private func runX32Resync(devices: [ExternalDeviceConfig], refreshToken: UUID) async {
        let total = devices.count
        for (index, device) in devices.enumerated() {
            let shouldContinue = await MainActor.run {
                isRefreshingShureAfterScan && shureRefreshToken == refreshToken
            }
            guard shouldContinue else { return }

            let label = "(\(index + 1)/\(total)) \(device.name) \(device.host)"
            await MainActor.run {
                shureRefreshStatus = "Syncing X32 \(label)…"
            }

            let map = await ConsoleConnectorRegistry.shared
                .syncX32ChannelNames(externalDeviceId: device.id, channelCount: 32, timeout: 2.0)

            if map.isEmpty {
                await MainActor.run {
                    shureRefreshStatus = "No channel names returned for \(device.name)."
                }
            } else {
                let now = Date()
                await MainActor.run {
                    store.updateDevice(id: device.id) { device in
                        device.lastChannelSyncAt = now
                    }
                }
                persistX32Sync(map: map, at: now, deviceID: device.id)
            }

            try? await Task.sleep(nanoseconds: 150_000_000)
        }
    }

    private func persistX32Sync(map: [Int: String], at: Date, deviceID: UUID) {
        ExternalDeviceScanAdding.persistX32ChannelNames(map, at: at, deviceID: deviceID)
    }

    private func toggleDiscoverySelection(_ result: ExternalDeviceDiscoveryResult) {
        let key = discoveryKey(for: result)
        if selectedDiscoveryKeys.contains(key) {
            selectedDiscoveryKeys.remove(key)
        } else {
            selectedDiscoveryKeys.insert(key)
        }
    }

    /// Adds the selected new devices and moves selected known devices to their new IP.
    /// Re-checks each row against the store as it goes, so nothing is added twice.
    private func applySelectedDiscoveryResults() -> (added: [ExternalDeviceConfig], updated: [ExternalDeviceConfig]) {
        var added: [ExternalDeviceConfig] = []
        var updated: [ExternalDeviceConfig] = []
        for (result, _) in actionableDiscoverySelection {
            switch scanMatch(for: result) {
            case .alreadyAdded:
                continue
            case .moved(let deviceID, let previousHost):
                updateMovedDevice(deviceID, from: previousHost, to: result)
                if let device = store.devices.first(where: { $0.id == deviceID }) {
                    updated.append(device)
                }
            case .new:
                added.append(addDiscoveredDevice(result))
            }
        }
        return (added, updated)
    }

    private func updateMovedDevice(_ deviceID: UUID, from previousHost: String, to result: ExternalDeviceDiscoveryResult) {
        ExternalDeviceScanAdding.updateMovedDevice(deviceID, from: previousHost, to: result, store: store)
    }

    private func addDiscoveredDevice(_ result: ExternalDeviceDiscoveryResult) -> ExternalDeviceConfig {
        ExternalDeviceScanAdding.add(result, service: discoveryService, store: store)
    }

    private var allDiscoverySelected: Bool {
        let allKeys = Set(selectableDiscoveryResults.map { discoveryKey(for: $0) })
        return !allKeys.isEmpty && allKeys.isSubset(of: selectedDiscoveryKeys)
    }

    private func selectAllDiscoverySelections() {
        selectedDiscoveryKeys = Set(selectableDiscoveryResults.map { discoveryKey(for: $0) })
    }

    private func clearAllDiscoverySelections() {
        selectedDiscoveryKeys.removeAll()
    }

    /// The scan sheet's primary action names what it does ("Add 2 Devices", "Update 1
    /// Device") rather than a disabled "Done", so it's clear the user needs to select first.
    private var discoveryAddButtonTitle: String {
        let selection = actionableDiscoverySelection
        let movedCount = selection.filter {
            if case .moved = $0.match { return true }
            return false
        }.count
        let newCount = selection.count - movedCount
        func devices(_ count: Int) -> String { count == 1 ? "1 Device" : "\(count) Devices" }
        switch (newCount, movedCount) {
        case (0, 0): return "Add Selected"
        case (_, 0): return "Add \(devices(newCount))"
        case (0, _): return "Update \(devices(movedCount))"
        default: return "Add \(newCount), Update \(movedCount)"
        }
    }

    @ViewBuilder
    private var devicesList: some View {
#if os(macOS)
        // Edit mode draws a plain stack over the List. Inside a List the table claims a
        // press on a row to select a range of rows, whatever its selection is set to, so
        // a drag handle there never gets its drop. The List stays mounted underneath and
        // keeps its scroll position for when Edit mode ends.
        ZStack {
            devicesTableList
                .opacity(isEditingList ? 0 : 1)
                .allowsHitTesting(!isEditingList)
                .disabled(isEditingList)
                .accessibilityHidden(isEditingList)
            if isEditingList {
                editingDevicesList
            }
        }
#else
        devicesTableList
#endif
    }

#if os(macOS)
    private var editingDevicesList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if devicesGroupedByKind.isEmpty {
                    emptyDevicesView
                } else {
                    ForEach(devicesGroupedByKind, id: \.kind) { group in
                        groupHeader(group)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                        ForEach(group.devices) { device in
                            deviceRow(device)
                                .onGeometryChange(for: CGFloat.self) { proxy in
                                    proxy.frame(in: .global).midY
                                } action: { midY in
                                    rowMidY[device.id] = midY
                                }
                            if device.id != group.devices.last?.id {
                                // Lines up with the device name: tick 28 + icon 30 + gaps.
                                Divider().padding(.leading, 78)
                            }
                        }
                    }
                    if !isEditingList {
                        copySetupButton
                            .controlSize(.small)
                            .padding(.top, 16)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .focusable(true)
        .focusEffectDisabled()
        .focused($isListFocused)
        .onDeleteCommand {
            guard detailDeviceID == nil else { return }
            deleteDevices(withIDs: Array(selectedDeviceIDs))
        }
    }
#endif

    private var devicesTableList: some View {
        List(selection: $selectedDeviceIDs) {
            if devicesGroupedByKind.isEmpty {
                emptyDevicesView
            } else {
                ForEach(devicesGroupedByKind, id: \.kind) { group in
                    Section {
                        ForEach(group.devices) { device in
                            deviceRow(device)
                        }
                        // Dragging only rearranges in Edit mode, so a stray drag while
                        // scrolling by touch can never reorder devices.
#if os(iOS)
                        .onMove(perform: moveHandler(forKind: group.kind))
#endif
                    } header: {
                        groupHeader(group)
                    }
                }
                if !isEditingList {
                    Section { copySetupButton }
                }
            }
        }
        .listStyle(.inset)
        .focused($isListFocused)
        .focusable(true)
        #if os(macOS)
        .onKeyPress(.return) {
            guard !isEditingList, detailDeviceID == nil, selectedDeviceIDs.count == 1,
                  let id = selectedDeviceIDs.first else { return .ignored }
            openDevicePage(id)
            return .handled
        }
        #endif
        #if os(iOS)
        .environment(\.editMode, .constant(listEditMode))
        #endif
#if os(macOS)
        .onDeleteCommand {
            guard detailDeviceID == nil else { return }
            deleteDevices(withIDs: Array(selectedDeviceIDs))
        }
#endif
    }

    private func moveHandler(forKind kind: ExternalDeviceKind) -> ((IndexSet, Int) -> Void)? {
        // A filtered group has gaps, so offsets would not map onto the saved order.
        guard isEditingList, isSearchEmpty else { return nil }
        return { offsets, destination in
            moveDevices(ofKind: kind, fromOffsets: offsets, toOffset: destination)
        }
    }

    private var isSearchEmpty: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Under the list: Resync normally; Select All and Delete in Edit mode. Buttons are
    /// large so they work on the FOH touchscreen.
    @ViewBuilder
    private var listBottomBar: some View {
        if isEditingList {
            let selectedCount = selectedDeviceIDs.count
            // With a search active, Select All picks only the devices that match.
            let shownIDs = Set(visibleDeviceIDsInListOrder)
            let allSelected = !shownIDs.isEmpty && shownIDs.isSubset(of: selectedDeviceIDs)
            HStack(spacing: 10) {
                Button(allSelected ? "Deselect All" : "Select All") {
                    if allSelected {
                        selectedDeviceIDs.subtract(shownIDs)
                    } else {
                        selectedDeviceIDs.formUnion(shownIDs)
                    }
                }
                .controlSize(.large)

                Spacer(minLength: 8)

                Text(selectedCount == 0 ? "None selected" : "\(selectedCount) selected")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button(role: .destructive) {
                    deleteDevices(withIDs: Array(selectedDeviceIDs))
                } label: {
                    Text(selectedCount <= 1 ? "Delete Device" : "Delete \(selectedCount) Devices")
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.large)
                .disabled(selectedCount == 0)
            }
        } else if !visibleDeviceIDs.isEmpty {
            HStack(spacing: 10) {
                Button {
                    startResyncDevices()
                } label: {
                    Label("Resync Devices", systemImage: "arrow.triangle.2.circlepath")
                }
                .controlSize(.large)
                .help("Read channel names and device details again from every device")

                Spacer(minLength: 8)
#if os(macOS)
                Text("Right-click a device for more options.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
#endif
            }
        }
    }

    /// Shown after a delete until it is undone, another delete replaces it, or the page closes.
    private func deletionUndoBar(_ deletion: RecentExternalDeviceDeletion) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(deletion.title)
                if let warning = deletion.usageWarning {
                    Text(warning)
                        .foregroundStyle(.orange)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Undo") {
                undoRecentDeletion()
            }
            .controlSize(.large)
            Button {
                recentDeletion = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .controlSize(.large)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// True when the list is empty because nothing has been added yet (as opposed to a
    /// search that matches nothing).
    private var hasNoDevicesAndNoQuery: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !store.devices.contains(where: { !hiddenKinds.contains($0.kind) })
    }

    @ViewBuilder
    private var emptyDevicesView: some View {
        if hasNoDevicesAndNoQuery {
            ContentUnavailableView {
                Label("No Devices Yet", systemImage: "dot.radiowaves.left.and.right")
            } description: {
                Text("Scan your network to find mixers and wireless receivers, or add a device by IP address.")
            } actions: {
                Button("Scan Network") {
                    showsDiscoverySheet = true
                }
                .buttonStyle(.borderedProminent)
                Button("Add Device") {
                    addNewDevice(proxy: nil)
                }
                .buttonStyle(.bordered)
                copySetupButton
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("No devices match your search.")
                    .font(.subheadline)
                Text("Try a different name, model, or IP address.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        }
    }

    /// For setting up a second Mac like this one. Under the list, since it's rarely needed.
    private var copySetupButton: some View {
        Button("Copy Setup from a Dashboard File…") {
            isCopyingSetup = true
        }
        .help("Make the devices and connections on \(RelayDeviceWording.thisDevice) match a saved dashboard’s")
    }

    /// Adds a blank device and opens its settings page (shared by the toolbar "+" and the
    /// empty-state "Add Device" action).
    private func addNewDevice(proxy: ScrollViewProxy?) {
        store.addDevice()
        guard let last = store.devices.last else { return }
        selectedDeviceID = last.id
        selectedDeviceIDs = [last.id]
        deviceTypePickerID = last.id
        detailDeviceID = last.id
    }

    private func groupHeader(_ group: (kind: ExternalDeviceKind, devices: [ExternalDeviceConfig])) -> some View {
        HStack(spacing: 6) {
            Text(group.kind.displayName)
                .font(.headline)
                .foregroundStyle(.primary)
            Text("\(group.devices.count)")
                .font(.headline.weight(.regular).monospacedDigit())
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func deviceSupportsChannelSync(_ device: ExternalDeviceConfig) -> Bool {
        switch device.kind {
        case .shureWireless:
            return !isPSM900(device)
        case .audioConsole:
            guard let model = device.audioConsoleModel else { return false }
            switch model {
            case .behringerX32, .midasM32:
                return true
            case .allenHeathDlive, .allenHeathAvantis:
                return true
            case .allenHeathSq:
                return false  // SQ's MIDI protocol has no channel-name message
            case .digico:
                return true  // DiGiCo supports OSC channel sync
            case .allenHeathQu:
                return false
            default:
                return false
            }
        default:
            return false
        }
    }

    private func loadX32SyncTimestamp(for deviceID: UUID) -> Date? {
        let key = "prodlink.x32sync.ts.\(deviceID.uuidString)"
        guard UserDefaults.standard.object(forKey: key) != nil else { return nil }
        let ts = UserDefaults.standard.double(forKey: key)
        guard ts > 0 else { return nil }
        return Date(timeIntervalSince1970: ts)
    }

    private func deviceRow(_ device: ExternalDeviceConfig) -> some View {
        let isChecked = selectedDeviceIDs.contains(device.id)
        return HStack(spacing: 10) {
#if os(macOS)
            // iPad draws its own selection circles and drag handles in edit mode.
            if isEditingList {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                    .frame(width: 28)
                    .accessibilityHidden(true)
            }
#endif

            DeviceIconTile(systemImage: device.kind.systemImage, size: 30)

            VStack(alignment: .leading, spacing: 2) {
                Text(rowTitle(for: device))
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(rowSubtitle(for: device))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

#if os(macOS)
            if isEditingList {
                Image(systemName: "line.3.horizontal")
                    .font(.title3)
                    .foregroundStyle(isSearchEmpty ? .secondary : .quaternary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
#if os(macOS)
                    .overlay {
                        RowReorderDragHandle(
                            isEnabled: isSearchEmpty,
                            onChanged: { translation in dragChanged(device, translation: translation) },
                            onEnded: { dragEnded(device) }
                        )
                    }
#endif
                    .help(isSearchEmpty ? "Drag to change the order" : "Clear the search to change the order")
                    .accessibilityHidden(true)
            } else {
                deviceRowTrailing(device)
            }
#else
            if !isEditingList {
                deviceRowTrailing(device)
            }
#endif
        }
        .padding(.vertical, 6)
        .frame(minHeight: 54)
        .contentShape(Rectangle())
#if os(macOS)
        .overlay(alignment: .top) { insertionLine(for: device, edge: .top) }
        .overlay(alignment: .bottom) { insertionLine(for: device, edge: .bottom) }
        .opacity(draggingDeviceID == device.id ? 0.55 : 1)
#endif
        .onTapGesture {
            handleDeviceTap(device)
            isListFocused = true
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isEditingList ? (isChecked ? [.isButton, .isSelected] : .isButton) : .isButton)
        .accessibilityHint(isEditingList ? "Selects this device" : "Opens this device\u{2019}s settings")
        .accessibilityAction {
            handleDeviceTap(device)
        }
        .accessibilityAction(named: "Delete") {
            deleteDevices(withIDs: [device.id])
        }
        .accessibilityAction(named: "Move Up") {
            store.devices = ExternalDeviceListEditing.step(store.devices, id: device.id, by: -1)
        }
        .accessibilityAction(named: "Move Down") {
            store.devices = ExternalDeviceListEditing.step(store.devices, id: device.id, by: 1)
        }
        .contextMenu {
            deviceContextMenu(device)
        }
        .id(device.id)
        .tag(device.id)
    }

#if os(macOS)
    /// A handle drag moved by `translation` points (down is positive). The drop point is
    /// the dragged row's centre plus that, among the other rows' centres.
    private func dragChanged(_ device: ExternalDeviceConfig, translation: CGFloat) {
        guard let startMidY = rowMidY[device.id] else { return }
        draggingDeviceID = device.id
        let group = store.devices.filter { $0.kind == device.kind }
        dragDestination = RowReorder.dropDestination(
            pointerY: startMidY + translation,
            rowMidYs: group.map { rowMidY[$0.id] }
        )
    }

    private func dragEnded(_ device: ExternalDeviceConfig) {
        defer {
            draggingDeviceID = nil
            dragDestination = nil
            lastHandleDragEnd = Date()
        }
        let group = store.devices.filter { $0.kind == device.kind }
        guard let destination = dragDestination,
              let from = group.firstIndex(where: { $0.id == device.id }),
              !RowReorder.isNoOp(from: from, destination: destination) else { return }
        moveDevices(ofKind: device.kind, fromOffsets: [from], toOffset: destination)
    }

    /// The accent line where a dragged row would land: above the row at the destination,
    /// or below the last row when it goes to the end.
    @ViewBuilder
    private func insertionLine(for device: ExternalDeviceConfig, edge: VerticalEdge) -> some View {
        if let draggingID = draggingDeviceID, let destination = dragDestination,
           let dragged = store.devices.first(where: { $0.id == draggingID }), dragged.kind == device.kind {
            let group = store.devices.filter { $0.kind == device.kind }
            let from = group.firstIndex(where: { $0.id == draggingID }) ?? -1
            let index = group.firstIndex(where: { $0.id == device.id }) ?? -1
            let isNoOp = RowReorder.isNoOp(from: from, destination: destination)
            let shows = !isNoOp && (edge == .top
                ? destination == index
                : destination == group.count && index == group.count - 1)
            if shows {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 3)
                    .offset(y: edge == .top ? -4 : 4)
                    .allowsHitTesting(false)
            }
        }
    }
#endif

    @ViewBuilder
    private func deviceContextMenu(_ device: ExternalDeviceConfig) -> some View {
        let actsOnSelection = selectedDeviceIDs.count > 1 && selectedDeviceIDs.contains(device.id)
        if actsOnSelection {
            Button("Delete \(selectedDeviceIDs.count) Devices", role: .destructive) {
                deleteDevices(withIDs: Array(selectedDeviceIDs))
            }
        } else {
            Button("Open Settings") {
                openDevicePage(device.id)
            }
            Divider()
            Button("Move Up") {
                store.devices = ExternalDeviceListEditing.step(store.devices, id: device.id, by: -1)
            }
            .disabled(!ExternalDeviceListEditing.canStep(store.devices, id: device.id, by: -1))
            Button("Move Down") {
                store.devices = ExternalDeviceListEditing.step(store.devices, id: device.id, by: 1)
            }
            .disabled(!ExternalDeviceListEditing.canStep(store.devices, id: device.id, by: 1))
            Divider()
            Button("Delete Device", role: .destructive) {
                deleteDevices(withIDs: [device.id])
            }
        }
    }

    /// Status at the end of a row: a missing address, Off, or when channel names last synced.
    @ViewBuilder
    private func deviceRowTrailing(_ device: ExternalDeviceConfig) -> some View {
        HStack(spacing: 6) {
            if device.isPreviewIntegration {
                PreviewBadgeView(fontSize: 9)
            }
            if device.needsNetworkAddress {
                Label("No IP address", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if !device.isEnabled {
                Text("Off")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let syncText = rowSyncText(for: device) {
                Text(syncText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    private func rowTitle(for device: ExternalDeviceConfig) -> String {
        if device.kind == .shureWireless,
           let deviceIDName = device.shureDeviceIDName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !deviceIDName.isEmpty {
            return deviceIDName
        }
        let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Unnamed Device" : name
    }

    /// "Allen & Heath Qu-5/6/7 · 192.168.1.40", "ULXD4Q · 192.168.1.60", "PSM 900 · No network control".
    private func rowSubtitle(for device: ExternalDeviceConfig) -> String {
        deviceModelText(for: device, includeHost: true)
    }

    private func deviceModelText(for device: ExternalDeviceConfig, includeHost: Bool) -> String {
        let host = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        switch device.kind {
        case .audioConsole:
            parts.append(device.audioConsoleModel?.displayName ?? "Audio Console")
        case .shureWireless:
            if isPSM900(device) {
                return "PSM 900 · No network control"
            }
            let model = (device.shureModelIdentifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            parts.append(model.isEmpty ? "Shure Wireless" : model)
        default:
            parts.append(device.kind.displayName)
        }
        if includeHost, !host.isEmpty {
            parts.append(device.port > 0 && device.kind != .audioConsole && device.kind != .shureWireless
                         ? "\(host):\(device.port)" : host)
        }
        return parts.joined(separator: " · ")
    }

    /// "Synced Dec 4" or "Not synced" for devices whose channel names Relay syncs, else nil.
    private func rowSyncText(for device: ExternalDeviceConfig) -> String? {
        guard deviceSupportsChannelSync(device) else { return nil }
        let timestamp: Date?
        switch device.kind {
        case .shureWireless:
            timestamp = device.lastChannelSyncAt
        case .audioConsole:
            timestamp = device.lastChannelSyncAt ?? loadX32SyncTimestamp(for: device.id)
        default:
            timestamp = nil
        }
        guard let timestamp else { return "Not synced" }
        return "Synced \(timestamp.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private func openDevicePage(_ id: ExternalDeviceConfig.ID) {
        selectedDeviceID = id
        selectedDeviceIDs = [id]
        deviceTypePickerID = nil
        detailDeviceID = id
    }

    private var detailDeviceBinding: Binding<ExternalDeviceConfig>? {
        guard let id = detailDeviceID else { return nil }
        return deviceBinding(for: id)
    }

    private func deviceBinding(for id: ExternalDeviceConfig.ID) -> Binding<ExternalDeviceConfig>? {
        guard store.devices.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { store.devices.first(where: { $0.id == id }) ?? ExternalDeviceConfig(name: "", kind: .audioConsole, host: "", port: 0) },
            set: { newValue in
                guard let index = store.devices.firstIndex(where: { $0.id == id }) else { return }
                store.devices[index] = newValue
            }
        )
    }

    // MARK: - Device page

    /// One device's settings, in place of the list. Changes save as they're made.
    private func devicePage(_ binding: Binding<ExternalDeviceConfig>, showsBack: Bool) -> some View {
        let device = binding.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            if showsBack {
                Button {
                    detailDeviceID = nil
                } label: {
                    Label("External Devices", systemImage: "chevron.left")
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .controlSize(.large)
                .keyboardShortcut("[", modifiers: .command)
                .help("Back to External Devices (\u{2318}[)")
            }

            HStack(spacing: 10) {
                DeviceIconTile(systemImage: device.kind.systemImage, size: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text(rowTitle(for: device))
                        .font(.title2.bold())
                        .lineLimit(1)
                    Text(deviceModelText(for: device, includeHost: false))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Change Type\u{2026}") {
                    deviceTypePickerID = device.id
                }
                .controlSize(.large)
                .disabled(deviceTypePickerID == device.id)
                .help("Pick a different kind of device for this entry")
            }

            if device.needsNetworkAddress {
                Label(device.hasKnownModel
                      ? "Add the device\u{2019}s IP address under Network so Relay can reach it."
                      : "Choose the model, then add the device\u{2019}s IP address under Network so Relay can reach it.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            ExternalDeviceDetailEditor(
                device: binding,
                showsDeviceTypePicker: deviceTypePickerID == device.id,
                footer: AnyView(deleteDeviceSection(device))
            ) {
                store.updateDevice(binding.wrappedValue)
            }
        }
        .task(id: device.id) {
            pageDeviceUsage = currentUsage(of: [device.id])
        }
    }

    /// The end of a device page: Delete Device, with what uses the device. Deleting goes
    /// back to the list (or, from the Setup Wizard, shows the deleted state) with Undo.
    private func deleteDeviceSection(_ device: ExternalDeviceConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
                .padding(.bottom, 4)
            Button(role: .destructive) {
                deleteDevices(withIDs: [device.id])
            } label: {
                // macOS draws a destructive bordered button in the normal text colour.
                Label("Delete Device", systemImage: "trash")
                    .foregroundStyle(.red)
            }
            .controlSize(.large)
            Text(deleteDeviceCaption)
                .font(.caption)
                .foregroundStyle(pageDeviceUsage?.isEmpty == false ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 8)
    }

    private var deleteDeviceCaption: String {
        if let summary = pageDeviceUsage?.summary {
            return "Used by \(summary). They show it as missing until you undo or add it again."
        }
        return "Nothing on this dashboard uses this device. You can undo a delete straight away."
    }

    // MARK: - Edit-Only Body

    private var editDeviceOnlyBody: some View {
        VStack(spacing: 0) {
            Group {
                if let id = selectedDeviceID, let binding = deviceBinding(for: id) {
                    devicePage(binding, showsBack: false)
                        .padding()
                } else if let recentDeletion {
                    VStack(alignment: .leading, spacing: 12) {
                        Spacer()
                        deletionUndoBar(recentDeletion)
                        Spacer()
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView()
                        Text("Loading device\u{2026}")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }

            Divider()

            HStack {
                Text("Changes save as you make them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(minWidth: 520, minHeight: 420)
        .task(id: initialDeviceID) {
            if let id = initialDeviceID {
                selectedDeviceID = id
            }
        }
        .onChange(of: store.devices.map(\.id)) { _, ids in
            // Re-apply the deep-linked selection once devices load (or after Undo).
            if let id = initialDeviceID, ids.contains(id), selectedDeviceID != id {
                selectedDeviceID = id
            } else if let id = initialDeviceID, !ids.contains(id), selectedDeviceID == id {
                // Deleted here: stay open so the Undo bar can bring it back. Removed some
                // other way: close.
                if recentDeletion == nil {
                    dismiss()
                } else {
                    selectedDeviceID = nil
                }
            }
        }
    }

    // MARK: - Helpers

    private func moveDevices(ofKind kind: ExternalDeviceKind, fromOffsets offsets: IndexSet, toOffset destination: Int) {
        store.devices = ExternalDeviceListEditing.move(store.devices, kind: kind, fromOffsets: offsets, toOffset: destination)
    }

    /// What in the open dashboard uses these devices.
    private func currentUsage(of ids: Set<ExternalDeviceConfig.ID>) -> ExternalDeviceUsage {
        SharedValueSourceCoordinator.shared.externalDeviceUsage(deviceIDs: ids, devices: store.devices)
    }

    /// Deletes straight away and offers Undo (no "Are you sure?"). Undo restores the same
    /// devices with the same IDs, so whatever used them reconnects.
    private func deleteDevices(withIDs ids: [ExternalDeviceConfig.ID]) {
        let idSet = Set(ids)
        guard !idSet.isEmpty else { return }
        let usage = currentUsage(of: idSet)
        let result = ExternalDeviceListEditing.remove(idSet, from: store.devices)
        guard !result.removed.isEmpty else { return }
        store.devices = result.remaining
        DeletedDevices.note(result.removed.map(\.device.id))
        if let selected = selectedDeviceID, idSet.contains(selected) {
            selectedDeviceID = nil
        }
        selectedDeviceIDs.subtract(idSet)
        if let id = detailDeviceID, idSet.contains(id) {
            detailDeviceID = nil
            isListFocused = true
        }
        let deletion = RecentExternalDeviceDeletion(removed: result.removed, usage: usage)
        recentDeletion = deletion
        if visibleDeviceIDs.isEmpty {
            isEditingList = false
        }
        AccessibilityNotification.Announcement(
            [deletion.title, deletion.usageWarning].compactMap { $0 }.joined(separator: " ")
        ).post()
    }

    private func undoRecentDeletion() {
        guard let deletion = recentDeletion else { return }
        store.devices = ExternalDeviceListEditing.restore(deletion.removed, into: store.devices)
        recentDeletion = nil
        let restoredIDs = Set(deletion.removed.map(\.device.id))
        if !isEditingList {
            selectedDeviceIDs = restoredIDs
            selectedDeviceID = restoredIDs.count == 1 ? restoredIDs.first : nil
        }
    }

    private func startEditingList() {
        isEditingList = true
        // Start with nothing ticked: the highlighted row is just the last one opened.
        selectedDeviceIDs = []
        selectedDeviceID = nil
    }

    private func stopEditingList() {
        isEditingList = false
#if os(macOS)
        rowMidY = [:]
#endif
        selectedDeviceIDs = []
        selectedDeviceID = nil
    }

    private func handleDeviceTap(_ device: ExternalDeviceConfig) {
#if os(macOS)
        if draggingDeviceID != nil || Date().timeIntervalSince(lastHandleDragEnd) < 0.4 { return }
        let modifierFlags = NSEvent.modifierFlags
        if modifierFlags.contains(.shift) {
            selectDeviceRange(endingAt: device.id, extendingExistingSelection: modifierFlags.contains(.command) || isEditingList)
            return
        }
        if modifierFlags.contains(.command) {
            toggleDeviceSelection(device.id)
            return
        }
#endif
        // In Edit mode a plain tap ticks the row, so selecting works by touch too.
        if isEditingList {
            toggleDeviceSelection(device.id)
        } else {
            openDevicePage(device.id)
        }
    }

    private func toggleDeviceSelection(_ deviceID: ExternalDeviceConfig.ID) {
        if selectedDeviceIDs.contains(deviceID) {
            selectedDeviceIDs.remove(deviceID)
        } else {
            selectedDeviceIDs.insert(deviceID)
        }

        if selectedDeviceIDs.count == 1 {
            selectedDeviceID = selectedDeviceIDs.first
        } else {
            selectedDeviceID = deviceID
        }
    }

    private func selectDeviceRange(
        endingAt deviceID: ExternalDeviceConfig.ID,
        extendingExistingSelection: Bool
    ) {
        let orderedIDs = visibleDeviceIDsInListOrder
        guard let endIndex = orderedIDs.firstIndex(of: deviceID) else {
            selectedDeviceID = deviceID
            selectedDeviceIDs = [deviceID]
            return
        }

        let anchorID = selectedDeviceID ?? selectedDeviceIDs.first ?? deviceID
        guard let startIndex = orderedIDs.firstIndex(of: anchorID) else {
            selectedDeviceID = deviceID
            selectedDeviceIDs = [deviceID]
            return
        }

        let lowerBound = min(startIndex, endIndex)
        let upperBound = max(startIndex, endIndex)
        let rangeSelection = Set(orderedIDs[lowerBound...upperBound])

        if extendingExistingSelection {
            selectedDeviceIDs.formUnion(rangeSelection)
        } else {
            selectedDeviceIDs = rangeSelection
        }

        selectedDeviceID = deviceID
    }
}

/// A device's icon on a tinted rounded square, as in the device list and page header.
private struct DeviceIconTile: View {
    let systemImage: String
    let size: CGFloat

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.48, weight: .medium))
            .foregroundStyle(Color.accentColor)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
            )
            .accessibilityHidden(true)
    }
}

// MARK: - Detail Editor

private struct ExternalDeviceDetailEditor: View {
    /// Port formatter: non-grouping, decimal, 0-65535, no commas.
    private static let portFormatter: NumberFormatter = {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.usesGroupingSeparator = false
        nf.minimum = 0
        nf.maximum = 65535
        return nf
    }()
    /// MIDI Program Change formatter: 0-127.
    private static let midiProgramFormatter: NumberFormatter = {
        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.usesGroupingSeparator = false
        nf.minimum = 0
        nf.maximum = 127
        return nf
    }()

    private static func plainNumberString<T: BinaryInteger>(_ value: T) -> String {
        portFormatter.string(from: NSNumber(value: Int(value))) ?? String(value)
    }

    @Binding var device: ExternalDeviceConfig
    /// The type is chosen when a device is added; afterwards it only shows when asked for
    /// with the page's Change Type button.
    var showsDeviceTypePicker: Bool = false
    /// Shown at the end of the page's scrolling content (the Delete Device section).
    var footer: AnyView? = nil
    let onChange: () -> Void

    @StateObject private var shureService = ShureConnectionService()
    @StateObject private var sennheiserService = SennheiserConnectionService()
    @StateObject private var quTestService = QuConnectionTestService()
    @StateObject private var digicoSyncService = DiGiCoConsoleSyncService()
    @State private var localAnx4Mode: ShureAnx4Mode = .axient
    @State private var isReadingShureNames = false
    @StateObject private var statusCheck = DeviceStatusCheck()
    @State private var quStatusToken: UUID?
    private let visibleKinds: [ExternalDeviceKind] = ExternalDeviceKind.sortedByDisplayName(
        ExternalDeviceKind.allCases.filter { kind in
            if kind == .sennheiserWireless && !sennheiserEnabled {
                return false
            }
            if kind == .vistaConsole && !RelayBuildConfig.isVistaIntegrationEnabled {
                return false
            }
            return true
        }
    )

    private func capabilityIndicatorSection(device: ExternalDeviceConfig) -> some View {
        let capabilities = device.consoleCapabilities
        let sceneSupport = consolidatedSceneSupport(capabilities)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                capabilityIndicator(label: "Channel Names", support: capabilities.channelNameChange)
                capabilityIndicator(label: "Scenes/Snapshots", support: sceneSupport)
            }
        }
        .padding(.vertical, 2)
    }

    private func orderedUniqueTransports(_ transports: [ConsoleTransport]) -> [ConsoleTransport] {
        var seen = Set<ConsoleTransport>()
        var result: [ConsoleTransport] = []
        for transport in transports {
            if seen.contains(transport) { continue }
            seen.insert(transport)
            result.append(transport)
        }
        return result
    }

    private func shouldShowNetworkSection(for device: ExternalDeviceConfig) -> Bool {
        guard device.kind == .audioConsole else { return true }
        let transports = orderedUniqueTransports(device.consoleCapabilities.transports)
        if transports.contains(.osc) || transports.contains(.tcp) { return true }
        if transports.count == 1, transports.first == .midi { return false }
        return true
    }

    private func consolidatedSceneSupport(_ capabilities: ConsoleCapabilities) -> ConsoleCapabilitySupport {
        if capabilities.sceneRecall == .supported || capabilities.sceneStore == .supported {
            return .supported
        }
        if capabilities.sceneRecall == .unknown || capabilities.sceneStore == .unknown {
            return .unknown
        }
        return .unsupported
    }

    private func capabilityIndicator(label: String, support: ConsoleCapabilitySupport) -> some View {
        let (systemImage, color): (String, Color) = {
            switch support {
            case .supported:
                return ("checkmark.circle.fill", .green)
            case .unsupported:
                return ("xmark.circle", .secondary)
            case .unknown:
                return ("questionmark.circle", .secondary)
            }
        }()
        return HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
            Text(label)
                .font(.callout)
        }
    }

#if os(macOS)
    private struct MIDIDeviceOption: Identifiable, Hashable {
        let id: Int32
        let name: String
    }

    private enum MIDIEndpointDiscovery {
        static func currentSources() -> [MIDIDeviceOption] {
            let count = MIDIGetNumberOfSources()
            var result: [MIDIDeviceOption] = []
            result.reserveCapacity(Int(count))

            for i in 0..<count {
                let endpoint = MIDIGetSource(i)
                guard endpoint != 0, !RelayOwnMIDIEndpoint.isOwn(endpoint) else { continue }

                var uniqueID: Int32 = 0
                MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)

                var nameRef: Unmanaged<CFString>?
                MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &nameRef)
                let name = (nameRef?.takeRetainedValue() as String?) ?? "MIDI Source \(i)"

                result.append(MIDIDeviceOption(id: uniqueID, name: name))
            }

            return result
        }

        static func currentDestinations() -> [MIDIDeviceOption] {
            let count = MIDIGetNumberOfDestinations()
            var result: [MIDIDeviceOption] = []
            result.reserveCapacity(Int(count))

            for i in 0..<count {
                let endpoint = MIDIGetDestination(i)
                guard endpoint != 0, !RelayOwnMIDIEndpoint.isOwn(endpoint) else { continue }

                var uniqueID: Int32 = 0
                MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)

                var nameRef: Unmanaged<CFString>?
                MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &nameRef)
                let name = (nameRef?.takeRetainedValue() as String?) ?? "MIDI Destination \(i)"

                result.append(MIDIDeviceOption(id: uniqueID, name: name))
            }

            return result
        }
    }
#endif

    /// Shure/Sennheiser model enums are defined in ExternalDevices.swift for reuse.

    @State private var selectedShureModel: ShureNetworkModel?
    @State private var selectedSennheiserModel: SennheiserNetworkModel?
    @State private var specteraPassword: String = ""
    @State private var isTestingSpecteraConnection = false
    @State private var specteraConnectionSucceeded = false
    @State private var specteraConnectionError: String?
    @State private var specteraCertificateFingerprint: String?
    @State private var specteraConnectionClient = SpecteraClient()

    @State private var showingDiGiCoRTFImporter: Bool = false
    @State private var showingDiGiCoPadHelp: Bool = false
    @State private var showingDiGiCoSyncedChannels: Bool = false
    @State private var showingDLiveHelp: Bool = false
    @State private var showingVistaOSCHelp: Bool = false
    @State private var digicoRTFImportError: String?

    // MARK: X32 / M32 Send Mode (Cues vs Snippets)

    private enum X32ShowSendMode: String, CaseIterable, Identifiable {
        case cues
        case snippets
        var id: String { rawValue }
        var displayName: String {
            switch self {
            case .cues: return "Cues"
            case .snippets: return "Snippets"
            }
        }
    }

    @State private var x32ShowSendMode: X32ShowSendMode = .cues

    // MARK: X32 / M32 Sync (channel name pull)
    @State private var isSyncingX32: Bool = false
    @State private var x32SyncError: String?
    @State private var x32LastSyncAt: Date?
    @State private var x32SyncedChannels: [(ch: Int, name: String)] = []
    @State private var showsX32SyncedChannels: Bool = false

    // MARK: Allen & Heath Sync (channel name pull)
    @State private var isSyncingDLive: Bool = false
    @State private var dLiveSyncError: String?
    @State private var dLiveLastSyncAt: Date?
    @State private var dLiveSyncedChannels: [(ch: Int, name: String)] = []
    @State private var showsDLiveSyncedChannels: Bool = false
    @State private var dLiveTargetSelection: String = "dlive_mixrack"

    private var normalizedDLiveTargetIdentifier: String {
        switch device.consoleSubmodelIdentifier {
        case "dlive_surface":
            return "dlive_surface"
        default:
            return "dlive_mixrack"
        }
    }

    private func syncDLiveTargetSelectionFromDevice() {
        let normalized = normalizedDLiveTargetIdentifier
        if dLiveTargetSelection != normalized {
            dLiveTargetSelection = normalized
        }
    }

    /// "Keep the first N snapshots": 0 turns the offset off, any other number turns it on.
    private var keptSnapshotCountBinding: Binding<Int> {
        Binding(
            get: { device.consoleExistingSnapshots ? device.consoleExistingSnapshotCount : 0 },
            set: { newValue in
                let count = max(0, newValue)
                device.consoleExistingSnapshotCount = count
                device.consoleExistingSnapshots = count > 0
                onChange()
            }
        )
    }

    private var showsRundownSnapshotSettings: Bool {
        guard let model = device.audioConsoleModel else { return false }
        switch model {
        case .digico, .behringerX32, .midasM32:
            return true
        default:
            return false
        }
    }

#if os(macOS)
    @State private var midiSources: [MIDIDeviceOption] = MIDIEndpointDiscovery.currentSources()
    @State private var midiDestinations: [MIDIDeviceOption] = MIDIEndpointDiscovery.currentDestinations()
#endif

    /// Helper to convert a stored map into the preview array.
    private func setSyncedPreview(from map: [Int: String]) {
        x32SyncedChannels = map.keys.sorted().map { ch in (ch: ch, name: map[ch] ?? "") }
    }

    private func setAllenHeathSyncedPreview(from map: [Int: String]) {
        dLiveSyncedChannels = map.keys.sorted().map { ch in (ch: ch, name: map[ch] ?? "") }
    }

    // MARK: - X32 Sync Persistence (stored outside ExternalDeviceConfig)

    private var x32SyncMapDefaultsKey: String {
        "prodlink.x32sync.map.\(device.id.uuidString)"
    }

    private var x32SyncTimestampDefaultsKey: String {
        "prodlink.x32sync.ts.\(device.id.uuidString)"
    }

    private var x32ShowSendModeDefaultsKey: String {
        "prodlink.x32show.sendmode.\(device.id.uuidString)"
    }

    private var allenHeathSyncMapDefaultsKey: String {
        "prodlink.ah.sync.map.\(device.id.uuidString)"
    }

    private var allenHeathSyncTimestampDefaultsKey: String {
        "prodlink.ah.sync.ts.\(device.id.uuidString)"
    }

    private var legacyDLiveSyncMapDefaultsKey: String {
        "prodlink.dlive.sync.map.\(device.id.uuidString)"
    }

    private var legacyDLiveSyncTimestampDefaultsKey: String {
        "prodlink.dlive.sync.ts.\(device.id.uuidString)"
    }

    private var allenHeathSyncChannelCount: Int {
        switch device.audioConsoleModel {
        case .allenHeathDlive:
            return 128
        case .allenHeathAvantis:
            return 96  // Avantis V2.0+ firmware
        default:
            return 0  // SQ has no channel-name message
        }
    }

    private var allenHeathSyncFailureHint: String {
        switch device.audioConsoleModel {
        case .allenHeathDlive:
            if device.consoleUseTLS {
                return "No channel names returned. Verify host/IP, endpoint selection, and dLive TLS credentials. Relay uses TLS profile 1 by default, and a blank password is allowed when that profile has no password."
            }
            return "No channel names returned. Verify host/IP, endpoint selection, TLS settings, and that the MixRack is reachable."
        case .allenHeathAvantis:
            return "No channel names returned. Verify host/IP, MIDI channel, and that the Avantis console is reachable on the network."
        case .allenHeathSq:
            return "No channel names returned. Verify host/IP, MIDI channel, and that the SQ console is reachable on the network."
        default:
            return "No channel names returned. Verify host/IP and that the console is reachable."
        }
    }

    private func persistX32Sync(map: [Int: String], at: Date?) {
        do {
            let data = try JSONEncoder().encode(map)
            UserDefaults.standard.set(data, forKey: x32SyncMapDefaultsKey)
        } catch {
            // If encoding fails, clear saved map so we don't keep stale/partial state.
            UserDefaults.standard.removeObject(forKey: x32SyncMapDefaultsKey)
        }

        if let at {
            UserDefaults.standard.set(at.timeIntervalSince1970, forKey: x32SyncTimestampDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: x32SyncTimestampDefaultsKey)
        }
    }

    private func persistX32ShowSendMode(_ mode: X32ShowSendMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: x32ShowSendModeDefaultsKey)
    }

    private func loadPersistedX32ShowSendMode() -> X32ShowSendMode {
        if let raw = UserDefaults.standard.string(forKey: x32ShowSendModeDefaultsKey),
           let mode = X32ShowSendMode(rawValue: raw) {
            return mode
        }
        return .cues
    }

    private func loadPersistedX32Sync() -> (map: [Int: String], at: Date?) {
        var map: [Int: String] = [:]
        if let data = UserDefaults.standard.data(forKey: x32SyncMapDefaultsKey) {
            if let decoded = try? JSONDecoder().decode([Int: String].self, from: data) {
                map = decoded
            }
        }

        var at: Date? = nil
        if UserDefaults.standard.object(forKey: x32SyncTimestampDefaultsKey) != nil {
            let ts = UserDefaults.standard.double(forKey: x32SyncTimestampDefaultsKey)
            if ts > 0 { at = Date(timeIntervalSince1970: ts) }
        }

        return (map, at)
    }

    private func clearPersistedX32Sync() {
        UserDefaults.standard.removeObject(forKey: x32SyncMapDefaultsKey)
        UserDefaults.standard.removeObject(forKey: x32SyncTimestampDefaultsKey)
    }

    private func persistDLiveSync(map: [Int: String], at: Date?) {
        do {
            let data = try JSONEncoder().encode(map)
            UserDefaults.standard.set(data, forKey: allenHeathSyncMapDefaultsKey)
        } catch {
            UserDefaults.standard.removeObject(forKey: allenHeathSyncMapDefaultsKey)
        }

        if let at {
            UserDefaults.standard.set(at.timeIntervalSince1970, forKey: allenHeathSyncTimestampDefaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: allenHeathSyncTimestampDefaultsKey)
        }
    }

    private func loadPersistedDLiveSync() -> (map: [Int: String], at: Date?) {
        var map: [Int: String] = [:]
        if let data = UserDefaults.standard.data(forKey: allenHeathSyncMapDefaultsKey),
           let decoded = try? JSONDecoder().decode([Int: String].self, from: data) {
            map = decoded
        } else if let data = UserDefaults.standard.data(forKey: legacyDLiveSyncMapDefaultsKey),
                  let decoded = try? JSONDecoder().decode([Int: String].self, from: data) {
            map = decoded
        }

        var at: Date? = nil
        if UserDefaults.standard.object(forKey: allenHeathSyncTimestampDefaultsKey) != nil {
            let ts = UserDefaults.standard.double(forKey: allenHeathSyncTimestampDefaultsKey)
            if ts > 0 { at = Date(timeIntervalSince1970: ts) }
        } else if UserDefaults.standard.object(forKey: legacyDLiveSyncTimestampDefaultsKey) != nil {
            let ts = UserDefaults.standard.double(forKey: legacyDLiveSyncTimestampDefaultsKey)
            if ts > 0 { at = Date(timeIntervalSince1970: ts) }
        }

        return (map, at)
    }

    private func clearPersistedDLiveSync() {
        UserDefaults.standard.removeObject(forKey: allenHeathSyncMapDefaultsKey)
        UserDefaults.standard.removeObject(forKey: allenHeathSyncTimestampDefaultsKey)
        UserDefaults.standard.removeObject(forKey: legacyDLiveSyncMapDefaultsKey)
        UserDefaults.standard.removeObject(forKey: legacyDLiveSyncTimestampDefaultsKey)
    }

    /// Resolve the effective Shure model for this device, preferring an explicit
    /// selection in this editor session, then a persisted identifier, then an
    /// inference from the device name.
    private var resolvedShureModel: ShureNetworkModel? {
        if let explicit = selectedShureModel {
            return explicit
        }
        if let inferred = ShureNetworkModel.mostSpecific(from: [
            device.shureModelIdentifier,
            device.name,
            device.shureDeviceIDName
        ]) {
            return inferred
        }
        return nil
    }

    private var supportsShureUdpTelemetryOverride: Bool {
        guard device.kind == .shureWireless, let model = resolvedShureModel else { return false }
        switch model {
        // Only ANX4/ADTD/ADTQ get this picker. Every other model
        // (AD4/AD4D/AD4Q, ULX-D4Q/D4D, and anything else) always uses TCP
        // -- their UDP sidecars are disabled at the connection level (see
        // isFastUdpTelemetryDisabledByDefault in ShureWirelessModule.swift)
        // rather than left as a user-facing choice that wouldn't actually
        // do anything -- a Transport picker with an inert option is more
        // confusing than no picker at all. ANX4/ADTD/ADTQ genuinely need
        // the choice: some receivers in the field don't have TCP command
        // strings enabled, and UDP is their only working fallback.
        case .anx4, .adtd, .adtq:
            return true
        default:
            return false
        }
    }

    private var usesShureUdpTelemetryOverride: Bool {
        let host = device.shureSdtHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !host.isEmpty || device.shureSdtPort != nil
    }

    private var effectiveShureTransportMode: ShureTransportMode {
        device.shureTransportMode ?? .auto
    }

    private var shouldShowShureUdpTelemetryControls: Bool {
#if DEBUG
        return supportsShureUdpTelemetryOverride
#else
        return false
#endif
    }

    private func syncPrimaryShurePortIfNeeded() {
        guard device.kind == .shureWireless, device.port != 2202 else { return }
        device.port = 2202
        onChange()
    }

    private func setShureUdpTelemetryOverrideEnabled(_ isEnabled: Bool) {
        if isEnabled {
            let trimmedHost = device.shureSdtHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmedHost.isEmpty {
                let fallbackHost = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
                device.shureSdtHost = fallbackHost.isEmpty ? "127.0.0.1" : fallbackHost
            }
            if device.shureSdtPort == nil || device.shureSdtPort == 0 {
                device.shureSdtPort = 57383
            }
        } else {
            device.shureSdtHost = nil
            device.shureSdtPort = nil
        }
        onChange()
    }

    private func setShureTransportMode(_ mode: ShureTransportMode) {
        device.shureTransportMode = mode
        if mode == .tcpOnly {
            device.shureSdtHost = nil
            device.shureSdtPort = nil
        } else {
            let trimmedHost = device.shureSdtHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmedHost.isEmpty {
                let fallbackHost = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
                device.shureSdtHost = fallbackHost.isEmpty ? "127.0.0.1" : fallbackHost
            }
            if device.shureSdtPort == nil || device.shureSdtPort == 0 {
                device.shureSdtPort = 57383
            }
        }
        onChange()
    }

    private var shureManualChannelCountOptions: [Int] {
        guard let model = resolvedShureModel else { return [] }
        switch model {
        case .anx4:
            let mode = device.shureAnx4Mode ?? .axient
            return Array(1...mode.maxChannels)
        case .adtq:
            return Array(1...16)
        case .adtd:
            return Array(1...8)
        default:
            return []
        }
    }

    private var effectiveShureChannelCount: Int {
        device.effectiveShureChannelCount
    }

    /// Resolve the effective Sennheiser model for this device, preferring an explicit
    /// selection in this editor session, then a persisted identifier, then an
    /// inference from the device name.
    private var resolvedSennheiserModel: SennheiserNetworkModel? {
        if let explicit = selectedSennheiserModel {
            return explicit
        }
        if let code = device.sennheiserModelIdentifier,
           let model = SennheiserNetworkModel(rawValue: code) {
            return model
        }
        return SennheiserNetworkModel.from(deviceName: device.name)
    }

    private var sennheiserPickerModels: [SennheiserNetworkModel] {
        SennheiserNetworkModel.supportedCases
    }

    @ViewBuilder
    private var yamahaMidiSection: some View {
        GroupBox("Yamaha MIDI") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Select MIDI input for scene recall feedback and MIDI output for Program Change recall (CL/QL).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

#if os(macOS)
                Picker("MIDI Input", selection: Binding<Int32>(
                    get: { device.yamahaMidiInputSourceID ?? -1 },
                    set: { newValue in
                        device.yamahaMidiInputSourceID = (newValue == -1) ? nil : newValue
                        onChange()
                    }
                )) {
                    Text("Automatic").tag(Int32(-1))
                    ForEach(midiSources) { src in
                        Text(src.name).tag(src.id)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!device.isEnabled)

                Picker("MIDI Output", selection: Binding<Int32>(
                    get: { device.yamahaMidiOutputDestinationID ?? -1 },
                    set: { newValue in
                        device.yamahaMidiOutputDestinationID = (newValue == -1) ? nil : newValue
                        onChange()
                    }
                )) {
                    Text("Automatic").tag(Int32(-1))
                    ForEach(midiDestinations) { dest in
                        Text(dest.name).tag(dest.id)
                    }
                }
                .pickerStyle(.menu)
                .disabled(!device.isEnabled)

                Button("Refresh MIDI devices") {
                    midiSources = MIDIEndpointDiscovery.currentSources()
                    midiDestinations = MIDIEndpointDiscovery.currentDestinations()
                }
                .dashboardLinkButtonStyle()
#else
                Text("MIDI device selection is available on macOS.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
#endif
            }
        }
        .disabled(!device.isEnabled)
    }

    @ViewBuilder
    private var yamahaSceneMappingSection: some View {
        GroupBox("Scene Recall Mapping") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Map MIDI Program Change values to Yamaha scene numbers (format: 4.00).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if device.yamahaProgramChangeMappings.isEmpty {
                    Text("No mappings yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                ForEach($device.yamahaProgramChangeMappings) { $mapping in
                    HStack(spacing: 10) {
                        DeferredNumberField("PC", value: $mapping.program, formatter: Self.midiProgramFormatter)
                            .frame(width: 60)
                            .onChange(of: mapping.program) { _, newValue in
                                let clamped = max(0, min(127, newValue))
                                if mapping.program != clamped {
                                    $mapping.program.wrappedValue = clamped
                                }
                                onChange()
                            }

                        TextField("Scene (e.g. 4.00)", text: $mapping.sceneNumber)
                            .onChange(of: mapping.sceneNumber) { _, _ in
                                onChange()
                            }

                        Spacer()

                        Button(role: .destructive) {
                            device.yamahaProgramChangeMappings.removeAll { $0.id == mapping.id }
                            onChange()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove Mapping")
                    }
                }

                Button("Add Mapping") {
                    device.yamahaProgramChangeMappings.append(
                        YamahaProgramChangeMapping(program: 0, sceneNumber: "1.00")
                    )
                    onChange()
                }
                .buttonStyle(.borderless)
            }
        }
        .disabled(!device.isEnabled)
    }

    @MainActor
    private func runX32Sync(deviceId: UUID) {
        // Avoid overlapping syncs.
        if isSyncingX32 { return }
        isSyncingX32 = true
        x32SyncError = nil

        Task { @MainActor in
            defer { isSyncingX32 = false }

            let map = await ConsoleConnectorRegistry.shared
                .syncX32ChannelNames(externalDeviceId: deviceId, channelCount: 32, timeout: 2.0)

            if map.isEmpty {
                x32SyncedChannels = []
                x32SyncError = "No channel names returned. Verify host/IP, that UDP listen port is allowed, and that the console is reachable."
                return
            }

            // Update local preview UI
            x32LastSyncAt = Date()
            device.lastChannelSyncAt = x32LastSyncAt
            setSyncedPreview(from: map)

            // Persist sync results per-device so they survive reopening settings / app relaunch.
            persistX32Sync(map: map, at: x32LastSyncAt)
            onChange()
        }
    }

    @MainActor
    private func runDLiveSync(deviceId: UUID) {
        if isSyncingDLive { return }
        isSyncingDLive = true
        dLiveSyncError = nil

        Task { @MainActor in
            defer { isSyncingDLive = false }

            let channelCount = allenHeathSyncChannelCount
            let map = await ConsoleConnectorRegistry.shared
                .syncAllenHeathChannelNames(externalDeviceId: deviceId, channelCount: channelCount, timeout: 1.0)

            if map.isEmpty {
                dLiveSyncedChannels = []
                dLiveSyncError = allenHeathSyncFailureHint
                return
            }

            dLiveLastSyncAt = Date()
            device.lastChannelSyncAt = dLiveLastSyncAt
            setAllenHeathSyncedPreview(from: map)
            persistDLiveSync(map: map, at: dLiveLastSyncAt)
            onChange()
        }
    }

    private var basicsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Name", text: $device.name)
                    .onChange(of: device.name) { _, _ in onChange() }

                if showsDeviceTypePicker {
                Picker("Device Type", selection: $device.kind) {
                    ForEach(visibleKinds) { kind in
                        Label(kind.displayName, systemImage: kind.systemImage)
                            .tag(kind)
                    }
                }
                .onChange(of: device.kind) { _, newKind in
                    if newKind == .shureWireless {
                        syncPrimaryShurePortIfNeeded()
                    } else if newKind == .vistaConsole {
                        if device.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || device.name == "New Device" {
                            device.name = "Vista 3"
                        }
                        if device.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || device.host == "192.168.1.100" {
                            device.host = "127.0.0.1"
                        }
                        if device.port == 0 {
                            device.port = 8000
                        }
                        if device.vistaConsoleTarget?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                            device.vistaConsoleTarget = "EX1"
                        }
                    } else if newKind == .klangProcessor {
                        if device.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || device.name == "New Device" {
                            device.name = "KLANG"
                        }
                        device.port = KLANGProtocol.processorPort
                    }
                    onChange()
                }
                }

                // Only consoles check this before sending, so other devices don't show it.
                if device.kind == .audioConsole {
                    Toggle("Relay can send to this console", isOn: $device.isEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: device.isEnabled) { _, _ in onChange() }
                } else if device.kind == .klangProcessor {
                    Toggle("Relay reads this processor", isOn: $device.isEnabled)
                        .toggleStyle(.switch)
                        .onChange(of: device.isEnabled) { _, _ in onChange() }
                }
            }
        } label: {
            Label("Device", systemImage: "info.circle")
        }
    }

    @ViewBuilder
    private var networkSection: some View {
        if shouldShowNetworkSection(for: device) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    // For Shure Wireless devices, hide IP/Port when configured as PSM 900 placeholder.
                    if device.kind == .shureWireless, resolvedShureModel == .psm900 {
                        Text("Network settings are not used for PSM 900 placeholders. No IP address or port is required for this device.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Group {
                            let isQuConsole: Bool = {
                                guard device.kind == .audioConsole,
                                      let modelId = device.consoleModelIdentifier,
                                      let model = AudioConsoleModel.from(identifier: modelId) else {
                                    return false
                                }
                                return model == .allenHeathQu
                            }()
                            let allenHeathConsoleModel: AudioConsoleModel? = {
                                guard device.kind == .audioConsole,
                                      let modelId = device.consoleModelIdentifier,
                                      let model = AudioConsoleModel.from(identifier: modelId) else {
                                    return nil
                                }
                                switch model {
                                case .allenHeathDlive, .allenHeathAvantis, .allenHeathSq:
                                    return model
                                default:
                                    return nil
                                }
                            }()
                            let isDigiCoConsole: Bool = {
                                guard device.kind == .audioConsole,
                                      let modelId = device.consoleModelIdentifier,
                                      AudioConsoleModel.from(identifier: modelId) == .digico else {
                                    return false
                                }
                                return true
                            }()
                            // X32/M32 and WING connectors always send to a fixed OSC port and
                            // never read device.port, so the field is shown read-only here (same
                            // treatment as Allen & Heath below) rather than an editable-but-ignored field.
                            let fixedOSCPort: UInt16? = {
                                if device.kind == .klangProcessor { return KLANGProtocol.processorPort }
                                guard device.kind == .audioConsole,
                                      let modelId = device.consoleModelIdentifier,
                                      let model = AudioConsoleModel.from(identifier: modelId) else {
                                    return nil
                                }
                                switch model {
                                case .behringerX32, .midasM32:
                                    return 10023
                                case .behringerWing:
                                    return 2223
                                default:
                                    return nil
                                }
                            }()
                            let fixedSennheiserPort: UInt16? = {
                                guard device.kind == .sennheiserWireless,
                                      resolvedSennheiserModel == .specteraBaseStation else {
                                    return nil
                                }
                                return 443
                            }()
                            let fixedAllenHeathPort: UInt16? = {
                                guard let model = allenHeathConsoleModel else { return nil }
                                switch model {
                                case .allenHeathDlive:
                                    let target = normalizedDLiveTargetIdentifier
                                    if target == "dlive_surface" {
                                        return device.consoleUseTLS ? 51329 : 51328
                                    }
                                    return device.consoleUseTLS ? 51327 : 51325
                                case .allenHeathAvantis, .allenHeathSq:
                                    return 51325
                                default:
                                    return nil
                                }
                            }()

                            TextField("Host / IP Address", text: $device.host)
                                .onChange(of: device.host) { _, _ in onChange() }
                                .onSubmit { runStatusCheck() }
                                .onAppear {
                                    if device.kind == .shureWireless {
                                        syncPrimaryShurePortIfNeeded()
                                    }
                                }

                            if device.kind == .shureWireless {
                                if shouldShowShureUdpTelemetryControls {
                                    Picker(
                                        "Transport",
                                        selection: Binding(
                                            get: { effectiveShureTransportMode },
                                            set: { setShureTransportMode($0) }
                                        )
                                    ) {
                                        ForEach(ShureTransportMode.allCases) { mode in
                                            Text(mode.displayName).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.menu)

                                    Text(effectiveShureTransportMode.helpText)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)

                                    if effectiveShureTransportMode == .udpPreferred {
                                        DisclosureGroup("Advanced UDP Endpoint") {
                                            VStack(alignment: .leading, spacing: 8) {
                                                HStack(spacing: 8) {
                                                    TextField(
                                                        "UDP Host / IP Address",
                                                        text: Binding(
                                                            get: { device.shureSdtHost ?? "" },
                                                            set: {
                                                                device.shureSdtHost = $0
                                                                onChange()
                                                            }
                                                        )
                                                    )

                                                    TextField(
                                                        "57383",
                                                        value: Binding(
                                                            get: { Int(device.shureSdtPort ?? 57383) },
                                                            set: {
                                                                let clamped = UInt16(max(0, min(65535, $0)))
                                                                device.shureSdtPort = clamped == 0 ? nil : clamped
                                                                onChange()
                                                            }
                                                        ),
                                                        formatter: Self.portFormatter
                                                    )
                                                    .frame(width: 96)
                                                }

                                                Text("TCP 2202 stays enabled for control and detailed device data. This endpoint is only the UDP meter source override.")
                                                    .font(.footnote)
                                                    .foregroundStyle(.secondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            .padding(.top, 4)
                                        }
                                    }
                                }
                            } else if isQuConsole {
                                HStack {
                                    Text("Port")
                                    Spacer()
                                    Text("51325")
                                        .foregroundStyle(.secondary)
                                }
                                .onAppear {
                                    if device.port != 51325 {
                                        device.port = 51325
                                        onChange()
                                    }
                                }
                            } else if let fixedAllenHeathPort {
                                HStack {
                                    Text("Port")
                                    Spacer()
                                    Text(Self.plainNumberString(fixedAllenHeathPort))
                                        .foregroundStyle(.secondary)
                                }
                                .onAppear {
                                    if device.port != fixedAllenHeathPort {
                                        device.port = fixedAllenHeathPort
                                        onChange()
                                    }
                                }
                                .onChange(of: device.consoleUseTLS) { _, _ in
                                    if device.port != fixedAllenHeathPort {
                                        device.port = fixedAllenHeathPort
                                        onChange()
                                    }
                                }
                                .onChange(of: device.consoleSubmodelIdentifier) { _, _ in
                                    if device.port != fixedAllenHeathPort {
                                        device.port = fixedAllenHeathPort
                                        onChange()
                                    }
                                }
                            } else if let fixedSennheiserPort {
                                HStack {
                                    Text("Port")
                                    Spacer()
                                    Text(Self.plainNumberString(fixedSennheiserPort))
                                        .foregroundStyle(.secondary)
                                }
                                .onAppear {
                                    if device.port != fixedSennheiserPort {
                                        device.port = fixedSennheiserPort
                                        onChange()
                                    }
                                }
                            } else if let fixedOSCPort {
                                HStack {
                                    Text("Port")
                                    Spacer()
                                    Text(Self.plainNumberString(fixedOSCPort))
                                        .foregroundStyle(.secondary)
                                }
                                .onAppear {
                                    if device.port != fixedOSCPort {
                                        device.port = fixedOSCPort
                                        onChange()
                                    }
                                }
                            } else {
                                HStack {
                                    Text(isDigiCoConsole ? "Relay sends to port" : "Port")
                                    Spacer()
                                    DeferredNumberField("Port", value: Binding<Int>(
                                        get: { Int(device.port) },
                                        set: { device.port = UInt16(max(0, min(65535, $0))) }
                                    ), formatter: Self.portFormatter)
                                        .frame(width: 80)
                                        .onChange(of: device.port) { _, _ in onChange() }
                                }
                                if isDigiCoConsole {
                                    HStack {
                                        Text("Relay listens on port")
                                        Spacer()
                                        TextField(
                                            "8000",
                                            value: Binding(
                                                get: { device.digicoReceivePort ?? 0 },
                                                set: { device.digicoReceivePort = $0 == 0 ? nil : $0 }
                                            ),
                                            formatter: Self.portFormatter
                                        )
                                        .frame(width: 80)
                                        .onChange(of: device.digicoReceivePort) { _, _ in onChange() }
                                    }
                                }
                            }
                            let fixedPort: UInt16? = isQuConsole ? 51325 : (fixedAllenHeathPort ?? fixedSennheiserPort ?? fixedOSCPort)
                            if let hint = portHint(fixedPort: fixedPort) {
                                DeviceCardNote(hint)
                            }

                            if device.kind == .audioConsole,
                               let modelId = device.consoleModelIdentifier,
                               AudioConsoleModel.from(identifier: modelId) == .digico {
                                Button {
                                    showingDiGiCoPadHelp = true
                                } label: {
                                    Label("DiGiCo Pad Help", systemImage: "questionmark.circle")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .disabled(isTurnedOff)
                    }
                }
            } label: {
                Label("Network", systemImage: "network")
            }
        }
    }

    @ViewBuilder
    private var audioConsoleSection: some View {
                // Audio Console settings (mimics legacy panes by console family)
                if device.kind == .audioConsole {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            Picker("Model", selection: $device.consoleModelIdentifier) {
                                Text("Not Set").tag(String?.none)
                                ForEach(AudioConsoleModel.selectionCases) { model in
                                    HStack(spacing: 6) {
                                        Text(model.displayName)
                                        if model.isPreview {
                                            PreviewBadgeView(fontSize: 9)
                                        }
                                    }
                                    .tag(Optional(model.rawValue))
                                }
                            }
                            .pickerStyle(.menu)
                            .onChange(of: device.consoleModelIdentifier) { _, newValue in
                                // Apply per-model defaults when selecting a model.
                                let selectedModel: AudioConsoleModel? = {
                                    guard let code = newValue, !code.isEmpty else { return nil }
                                    return AudioConsoleModel.from(identifier: code)
                                }()

                                switch selectedModel {
                                case .some(.behringerX32), .some(.midasM32):
                                    // X32 / M32: OSC destination port is fixed at 10023.
                                    // We store it in `device.port` so connector routing sends to the right port.
                                    if device.port != 10023 { device.port = 10023 }
                                    // Local listen port (if you use it elsewhere) defaults to 8000.
                                    if device.consoleListenPort == nil { device.consoleListenPort = 8000 }
                                    device.consoleSubmodelIdentifier = nil

                                case .some(.allenHeathDlive):
                                    if device.consoleSubmodelIdentifier == nil || device.consoleSubmodelIdentifier == "dlive_avantis" {
                                        device.consoleSubmodelIdentifier = "dlive_mixrack"
                                    }
                                    if device.consoleSubmodelIdentifier == "dlive_surface" {
                                        if device.port == 0 || device.port == 51325 || device.port == 51327 {
                                            device.port = device.consoleUseTLS ? 51329 : 51328
                                        }
                                    } else if device.port == 0 {
                                        device.port = device.consoleUseTLS ? 51327 : 51325
                                    }

                                case .some(.allenHeathAvantis):
                                    if device.port != 51325 { device.port = 51325 }
                                    device.consoleUseTLS = false
                                    device.consoleSubmodelIdentifier = "avantis"

                                case .some(.allenHeathSq):
                                    if device.port != 51325 { device.port = 51325 }
                                    device.consoleUseTLS = false
                                    device.consoleSubmodelIdentifier = "sq"

                                case .some(.allenHeathQu):
                                    if device.port != 51325 { device.port = 51325 }
                                    device.consoleSubmodelIdentifier = "qu"

                                case .some(.digico):
                                    if device.port == 0 { device.port = 9000 }
                                    device.consoleSubmodelIdentifier = nil

                                case .some(.yamahaDm7), .some(.yamahaRivage):
                                    if device.port != 49900 { device.port = 49900 }
                                    if device.yamahaDm7SceneBank.isEmpty { device.yamahaDm7SceneBank = "scene_a" }
                                    device.consoleSubmodelIdentifier = nil

                                case .some(.yamahaClQl):
                                    if device.yamahaDm7SceneBank.isEmpty { device.yamahaDm7SceneBank = "scene_a" }
                                    device.consoleSubmodelIdentifier = nil

                                case .some(.behringerWing):
                                    // WING: OSC destination port is fixed at 2223.
                                    if device.port != 2223 { device.port = 2223 }
                                    device.consoleSubmodelIdentifier = nil

                                case .some(.avidVenueS6L):
                                    // VENUE has no documented default port — seed a starting
                                    // value only if unset; both host and port stay editable
                                    // since the operator assigns them to a connection slot.
                                    if device.port == 0 { device.port = 8000 }
                                    if device.venueTransportMode == nil { device.venueTransportMode = .tcp }
                                    device.consoleSubmodelIdentifier = nil

                                default:
                                    device.consoleSubmodelIdentifier = nil
                                }
                                onChange()
                            }

                            if device.consoleModelIdentifier == nil {
                                DeviceCardNote("Choose the closest model. It decides which commands Relay can send.")
                            }

                            if let modelCode = device.consoleModelIdentifier,
                               let model = AudioConsoleModel.from(identifier: modelCode) {

                                capabilityIndicatorSection(device: device)

                                // Model-specific controls
                                switch model {
                                case .digico:
                                    Picker("DiGiCo model", selection: Binding(
                                        get: { device.digicoConsoleModel },
                                        set: { newModel in
                                            device.digicoConsoleModel = newModel
                                            // Fill the scan limits in when a model is first chosen.
                                            if let m = newModel, device.digicoMaxScanCounts.isEmpty {
                                                device.digicoMaxScanCounts = m.maxScanCounts
                                            }
                                            onChange()
                                        }
                                    )) {
                                        Text("Not specified").tag(Optional<ExternalDeviceConfig.DiGiCoConsoleModel>.none)
                                        ForEach(ExternalDeviceConfig.DiGiCoConsoleModel.allCases) { m in
                                            Text(m.rawValue).tag(Optional(m))
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .fixedSize()

                                    digicoChannelNamesCard

                                    digicoScanLimits

                                case .allenHeathQu:
                                    Divider().padding(.vertical, 4)

                                    let quMidiChannelBinding = Binding<Int>(
                                        get: { Int(device.consoleBaseMidiChannel ?? 0) + 1 },
                                        set: { newValue in
                                            let clamped = max(1, min(16, newValue))
                                            device.consoleBaseMidiChannel = UInt8(clamped - 1)
                                            onChange()
                                        }
                                    )

                                    HStack {
                                        Text("MIDI Channel")
                                        Spacer()
                                        Text("\(quMidiChannelBinding.wrappedValue)")
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                        Stepper("MIDI Channel", value: quMidiChannelBinding, in: 1...16)
                                            .labelsHidden()
                                    }
                                    .disabled(!device.isEnabled)

                                    DeviceCardNote("Works with Qu-5, Qu-6 and Qu-7. Qu-16, Qu-24 and Qu-32 aren't supported yet. Match the MIDI channel set on the console.")


                                case .behringerX32, .midasM32:
                                    GroupBox("Rundown") {
                                        VStack(alignment: .leading, spacing: 8) {
                                            Picker("Send the rundown as", selection: $x32ShowSendMode) {
                                                ForEach(X32ShowSendMode.allCases) { mode in
                                                    Text(mode.displayName).tag(mode)
                                                }
                                            }
                                            .pickerStyle(.segmented)
                                            .fixedSize()
                                            DeviceCardNote("Relay creates or renames these on the console when you send the rundown.")
                                            // The two-value form passes (old, new): persist the new one.
                                            .onChange(of: x32ShowSendMode) { _, newValue in
                                                persistX32ShowSendMode(newValue)
                                                onChange()
                                            }
                                        }
                                        .onAppear {
                                            x32ShowSendMode = loadPersistedX32ShowSendMode()
                                        }
                                    }
                                    .disabled(!device.isEnabled)

                                    GroupBox {
                                        VStack(alignment: .leading, spacing: 12) {
                                            HStack(spacing: 10) {
                                                Button {
                                                    runX32Sync(deviceId: device.id)
                                                } label: {
                                                    Label(isSyncingX32 ? "Reading…" : "Read Names", systemImage: "arrow.down.circle")
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .disabled(!device.isEnabled || isSyncingX32)

                                                if isSyncingX32 {
                                                    ProgressView()
                                                        .controlSize(.small)
                                                }

                                                Spacer()

                                                if let ts = x32LastSyncAt {
                                                    Text("Read \(DeviceReadTime.string(ts))")
                                                        .font(.footnote)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }

                                            if let err = x32SyncError {
                                                Label(err, systemImage: "exclamationmark.triangle.fill")
                                                    .font(.footnote)
                                                    .foregroundStyle(.orange)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }

                                            if !x32SyncedChannels.isEmpty {
                                                ChannelNameGrid(names: x32SyncedChannels.map { (channel: $0.ch, name: $0.name) })

                                                HStack {
                                                    Spacer()
                                                    Button("Clear Names", role: .destructive) {
                                                        x32LastSyncAt = nil
                                                        device.lastChannelSyncAt = nil
                                                        x32SyncedChannels = []
                                                        x32SyncError = nil
                                                        clearPersistedX32Sync()
                                                        onChange()
                                                    }
                                                    .buttonStyle(.borderless)
                                                    .font(.footnote)
                                                }
                                            } else {
                                                DeviceCardNote("No names read yet. Relay uses them to label people and channels.")
                                            }
                                        }
                                        .onAppear {
                                            // Restore persisted sync results into the preview UI.
                                            if x32SyncedChannels.isEmpty {
                                                let saved = loadPersistedX32Sync()
                                                if !saved.map.isEmpty {
                                                    if x32LastSyncAt == nil { x32LastSyncAt = saved.at }
                                                    setSyncedPreview(from: saved.map)
                                                }
                                            }
                                        }
                                    } label: {
                                        Label("Channel Names", systemImage: "character.textbox")
                                    }
                                    .disabled(!device.isEnabled)

                                case .allenHeathDlive, .allenHeathAvantis, .allenHeathSq:
                                    Divider().padding(.vertical, 4)

                                    if model == .allenHeathDlive {
                                        HStack(alignment: .center, spacing: 8) {
                                            Text("Connection Target")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)

                                            Button {
                                                showingDLiveHelp = true
                                            } label: {
                                                Image(systemName: "questionmark.circle")
                                                    .foregroundStyle(.secondary)
                                            }
                                            .buttonStyle(.borderless)
                                            .help("dLive connection help")

                                            Spacer()
                                        }

                                        Picker("Connection Target", selection: $dLiveTargetSelection) {
                                            Text("MixRack").tag("dlive_mixrack")
                                            Text("Surface").tag("dlive_surface")
                                        }
                                        .pickerStyle(.segmented)
                                        .frame(maxWidth: 320, alignment: .leading)
                                        .disabled(!device.isEnabled)
                                        .onAppear {
                                            syncDLiveTargetSelectionFromDevice()
                                        }
                                        .onChange(of: device.consoleSubmodelIdentifier) { _, _ in
                                            syncDLiveTargetSelectionFromDevice()
                                        }
                                        .onChange(of: dLiveTargetSelection) { _, newValue in
                                            guard device.consoleSubmodelIdentifier != newValue else { return }
                                            device.consoleSubmodelIdentifier = newValue
                                            switch newValue {
                                            case "dlive_surface":
                                                device.port = device.consoleUseTLS ? 51329 : 51328
                                            default:
                                                device.port = device.consoleUseTLS ? 51327 : 51325
                                            }
                                            onChange()
                                        }

                                        Text("Use MixRack for channel-name sync and scene recall. Surface uses ports 51328/51329, which aren't in Allen & Heath's document, so check it on your system before relying on it.")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text(model == .allenHeathAvantis
                                             ? "Avantis uses Allen & Heath TCP external control."
                                             : "SQ uses Allen & Heath TCP external control.")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }

                                    if model == .allenHeathDlive {
                                        Toggle("Use TLS", isOn: Binding<Bool>(
                                            get: { device.consoleUseTLS },
                                            set: { newValue in
                                                device.consoleUseTLS = newValue
                                                if (device.consoleSubmodelIdentifier ?? "dlive_mixrack") == "dlive_surface" {
                                                    device.port = newValue ? 51329 : 51328
                                                } else {
                                                    device.port = newValue ? 51327 : 51325
                                                }
                                                onChange()
                                            }
                                        ))
                                        .toggleStyle(.switch)
                                        .disabled(!device.isEnabled)

                                        let tlsProfileBinding = Binding<Int>(
                                            get: { Int(device.consoleTLSUserProfile ?? 1) },
                                            set: { newValue in
                                                let clamped = max(1, min(16, newValue))
                                                device.consoleTLSUserProfile = UInt8(clamped)
                                                onChange()
                                            }
                                        )

                                        HStack {
                                            Text("TLS User Profile")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            Stepper("", value: tlsProfileBinding, in: 1...16)
                                                .labelsHidden()
                                                .disabled(!device.isEnabled || !device.consoleUseTLS)
                                            Text("\(tlsProfileBinding.wrappedValue)")
                                                .font(.caption)
                                        }

                                        SecureField("TLS Password", text: Binding<String>(
                                            get: { device.resolvedConsoleTLSPassword ?? "" },
                                            set: {
                                                if Keychain.usesSystemKeychain {
                                                    ConsoleTLSPasswordStore.setPassword($0, for: device.id)
                                                    device.consoleTLSPassword = nil
                                                } else {
                                                    device.consoleTLSPassword = $0
                                                }
                                                onChange()
                                            }
                                        ))
                                        .disabled(!device.isEnabled || !device.consoleUseTLS)

                                        Text("Relay uses dLive TLS profile 1 unless you choose another profile. Leave the password blank if that dLive user profile has no password.")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)

                                        if device.consoleUseTLS {
                                            if let fingerprint = device.consoleTLSCertificateSHA256 {
                                                VStack(alignment: .leading, spacing: 4) {
                                                    Text("Trusted certificate (SHA-256)")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                    Text(TLSCertificatePin.displayString(fingerprint))
                                                        .font(.caption2.monospaced())
                                                        .textSelection(.enabled)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                    Button("Forget Certificate") {
                                                        device.consoleTLSCertificateSHA256 = nil
                                                        onChange()
                                                    }
                                                    .controlSize(.small)
                                                    .disabled(!device.isEnabled)
                                                    Text("Relay only accepts this certificate. If the console was replaced or reset, forget it and Relay will trust the next one it sees.")
                                                        .font(.footnote)
                                                        .foregroundStyle(.secondary)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                }
                                            } else {
                                                Text("Relay will trust the console's certificate the first time it connects over TLS, then refuse any other certificate.")
                                                    .font(.footnote)
                                                    .foregroundStyle(.secondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                        }
                                    }

                                    let midiChannelBinding = Binding<Int>(
                                        get: { Int(device.consoleBaseMidiChannel ?? 0x0B) + 1 },
                                        set: { newValue in
                                            let clamped = max(1, min(16, newValue))
                                            device.consoleBaseMidiChannel = UInt8(clamped - 1)
                                            onChange()
                                        }
                                    )

                                    HStack {
                                        Text("MIDI Channel")
                                        Spacer()
                                        Text("\(midiChannelBinding.wrappedValue)")
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                        Stepper("MIDI Channel", value: midiChannelBinding, in: 1...16)
                                            .labelsHidden()
                                    }
                                    .disabled(!device.isEnabled)

                                    // SQ has no channel-name message, so there's nothing to sync.
                                    if model == .allenHeathDlive || model == .allenHeathAvantis {
                                        GroupBox {
                                            VStack(alignment: .leading, spacing: 12) {
                                                HStack(spacing: 10) {
                                                    Button {
                                                        runDLiveSync(deviceId: device.id)
                                                    } label: {
                                                        Label(isSyncingDLive ? "Reading…" : "Read Names", systemImage: "arrow.down.circle")
                                                    }
                                                    .buttonStyle(.borderedProminent)
                                                    .disabled(!device.isEnabled || isSyncingDLive)

                                                    if isSyncingDLive {
                                                        ProgressView()
                                                            .controlSize(.small)
                                                    }

                                                    Spacer()

                                                    if let ts = dLiveLastSyncAt {
                                                        Text("Read \(DeviceReadTime.string(ts))")
                                                            .font(.footnote)
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }

                                                if let err = dLiveSyncError {
                                                    Label(err, systemImage: "exclamationmark.triangle.fill")
                                                        .font(.footnote)
                                                        .foregroundStyle(.orange)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                }

                                                if !dLiveSyncedChannels.isEmpty {
                                                    ChannelNameGrid(names: dLiveSyncedChannels.map { (channel: $0.ch, name: $0.name) })

                                                    HStack {
                                                        Spacer()
                                                        Button("Clear Names", role: .destructive) {
                                                            dLiveLastSyncAt = nil
                                                            device.lastChannelSyncAt = nil
                                                            dLiveSyncedChannels = []
                                                            dLiveSyncError = nil
                                                            clearPersistedDLiveSync()
                                                            onChange()
                                                        }
                                                        .buttonStyle(.borderless)
                                                        .font(.footnote)
                                                    }
                                                } else {
                                                    DeviceCardNote("No names read yet. Relay uses them to label people and channels.")
                                                }
                                            }
                                            .onAppear {
                                                if dLiveSyncedChannels.isEmpty {
                                                    let saved = loadPersistedDLiveSync()
                                                    if !saved.map.isEmpty {
                                                        if dLiveLastSyncAt == nil { dLiveLastSyncAt = saved.at }
                                                        setAllenHeathSyncedPreview(from: saved.map)
                                                    }
                                                }
                                            }
                                        } label: {
                                            Label("Channel Names", systemImage: "character.textbox")
                                        }
                                        .disabled(!device.isEnabled)
                                    }

                                case .yamahaDm7, .yamahaRivage:
                                    if model == .yamahaDm7 {
                                        Picker("Scene Bank", selection: Binding<String>(
                                            get: { device.yamahaDm7SceneBank },
                                            set: { device.yamahaDm7SceneBank = $0; onChange() }
                                        )) {
                                            Text("Scene A").tag("scene_a")
                                            Text("Scene B").tag("scene_b")
                                        }
                                        .pickerStyle(.segmented)
                                        .disabled(!device.isEnabled)
                                    }

                                    yamahaMidiSection
                                    yamahaSceneMappingSection

                                case .yamahaClQl:
                                    Text("MIDI-only Yamaha console. Scene recall uses Program Change mapping.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)

                                    yamahaMidiSection
                                    yamahaSceneMappingSection

                                case .behringerWing:
                                    Text("OSC-based console (UDP port 2223). Channel mute, level, pan, and scene recall are available via Standard Console Actions once linked to a trigger.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)

                                case .avidVenueS6L:
                                    Text("VENUE's OSC (software 8.2+) is routed through its own Events system — there's no fixed address scheme. Enter the address template each action should send; it must match an Event you've configured on the console (Control → OSC). Use {channel} for mute/level/pan and {scene} for scene recall.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)

                                    Picker(
                                        "Transport",
                                        selection: Binding(
                                            get: { device.venueTransportMode ?? .tcp },
                                            set: {
                                                device.venueTransportMode = $0
                                                onChange()
                                            }
                                        )
                                    ) {
                                        ForEach(VenueOSCTransportMode.allCases) { mode in
                                            Text(mode.displayName).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.menu)

                                    Text((device.venueTransportMode ?? .tcp).helpText)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)

                                    if (device.venueTransportMode ?? .tcp) == .tcp {
                                        Picker(
                                            "OSC version",
                                            selection: Binding(
                                                get: { device.venueOSCFraming ?? .slip },
                                                set: {
                                                    device.venueOSCFraming = $0
                                                    onChange()
                                                }
                                            )
                                        ) {
                                            ForEach(VenueOSCFraming.allCases) { framing in
                                                Text(framing.displayName).tag(framing)
                                            }
                                        }
                                        .pickerStyle(.menu)

                                        Text("Match the OSC version set for this slot on the S6L (1.1, or 1.0/Auto).")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }

                                    Text("Mute sends true or false, for a Boolean trigger. Level sends whole dB (for example -10) and pan sends -100 (left) to 100 (right), for an Integer trigger. Scene recall sends true, for a Message Received trigger.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)

                                    venueAddressField(
                                        "Mute address",
                                        placeholder: "/relay/ch/{channel}/mute",
                                        text: Binding(
                                            get: { device.venueMuteAddressTemplate ?? "" },
                                            set: {
                                                device.venueMuteAddressTemplate = $0
                                                onChange()
                                            }
                                        )
                                    )

                                    venueAddressField(
                                        "Level address",
                                        placeholder: "/relay/ch/{channel}/level",
                                        text: Binding(
                                            get: { device.venueLevelAddressTemplate ?? "" },
                                            set: {
                                                device.venueLevelAddressTemplate = $0
                                                onChange()
                                            }
                                        )
                                    )

                                    venueAddressField(
                                        "Pan address",
                                        placeholder: "/relay/ch/{channel}/pan",
                                        text: Binding(
                                            get: { device.venuePanAddressTemplate ?? "" },
                                            set: {
                                                device.venuePanAddressTemplate = $0
                                                onChange()
                                            }
                                        )
                                    )

                                    venueAddressField(
                                        "Scene recall address",
                                        placeholder: "/relay/scene/{scene}/recall",
                                        text: Binding(
                                            get: { device.venueSceneRecallAddressTemplate ?? "" },
                                            set: {
                                                device.venueSceneRecallAddressTemplate = $0
                                                onChange()
                                            }
                                        )
                                    )

                                }

                                if showsRundownSnapshotSettings {
                                    // Shared snapshot-offset controls (legacy parity)
                                    Divider().padding(.vertical, 4)

                                    HStack {
                                        Text("Keep snapshots already on the console")
                                        Spacer()
                                        DeferredNumberField("0", value: keptSnapshotCountBinding, formatter: Self.portFormatter)
                                            .frame(width: 64)
                                        Stepper("", value: keptSnapshotCountBinding, in: 0...999)
                                            .labelsHidden()
                                    }
                                    .disabled(!device.isEnabled)

                                    DeviceCardNote(device.consoleExistingSnapshotCount > 0 && device.consoleExistingSnapshots
                                        ? "Relay writes rundown snapshots after the first \(device.consoleExistingSnapshotCount)."
                                        : "Relay writes rundown snapshots from the first one. Raise this to keep snapshots you've already made.")
                                }

                            }

                            if consoleTakesAutomationActions {
                                Label("To control it, add this console to an Automation tab, link a Trigger node to it, then add actions.", systemImage: "point.3.connected.trianglepath.dotted")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Label("Console", systemImage: "slider.horizontal.3")
                        }
                    }
                }
    }

    /// Qu, DiGiCo and consoles with standard actions take trigger-driven actions in Automation.
    private var consoleTakesAutomationActions: Bool {
        let model = device.audioConsoleModel
        return model == .allenHeathQu || model == .digico || device.supportsStandardConsoleActions
    }

    /// A VENUE address template field with a label that stays visible once it's filled in.
    private func venueAddressField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .accessibilityLabel(label)
        }
    }

    @ViewBuilder
    private var vistaSection: some View {
        if device.kind == .vistaConsole, RelayBuildConfig.isVistaIntegrationEnabled {
            GroupBox("Vista") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("OSC Console Target")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Button {
                            showingVistaOSCHelp = true
                        } label: {
                            Image(systemName: "info.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Vista OSC setup")
                        .popover(isPresented: $showingVistaOSCHelp, arrowEdge: .top) {
                            vistaOSCHelpPopover
                        }
                    }

                    TextField(
                        "EX1",
                        text: Binding(
                            get: { device.vistaConsoleTarget ?? "EX1" },
                            set: { newValue in
                                device.vistaConsoleTarget = newValue
                                onChange()
                            }
                        )
                    )

                    Text("Enable Vista OSC in Preferences > OSC, set the receive port to match this device, and use the External IO Reference target name shown in braces, such as EX1.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var vistaOSCHelpPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Vista OSC Setup")
                .font(.headline)

            Text("In Vista, open Preferences > OSC.")
                .font(.subheadline)

            VStack(alignment: .leading, spacing: 8) {
                Text("1. Enable the OSC Server.")
                Text("2. Set Vista Receive Port Number to the same port configured for this Relay device.")
                Text("3. Open External IO Reference and confirm the console target shown in braces, such as EX1.")
                Text("4. Use that exact target in Relay so commands match Vista paths like /v3/console/{EX1}/spbPlay.")
                Text("5. OSC Clients are optional for Relay's outbound control; the server receive port is the important part for this integration.")
            }
            .font(.caption)

            Text("Current commands supported in Relay: Play, Back, Skip Forward, Skip Back, and GM Fader.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 360)
    }

    @ViewBuilder
    private var sennheiserSection: some View {
        if device.kind == .sennheiserWireless {
            GroupBox("Sennheiser Model") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Model")
                            .font(.subheadline)
                        PreviewBadgeView(fontSize: 9)
                        Spacer()
                    }
                    Picker("Model", selection: Binding<SennheiserNetworkModel?>(
                        get: {
                            if let explicit = selectedSennheiserModel {
                                return explicit.isSupportedNow ? explicit : nil
                            }
                            if let code = device.sennheiserModelIdentifier,
                               let model = SennheiserNetworkModel(rawValue: code) {
                                return model.isSupportedNow ? model : nil
                            }
                            if let inferred = SennheiserNetworkModel.from(deviceName: device.name),
                               inferred.isSupportedNow {
                                return inferred
                            }
                            return nil
                        },
                        set: { newValue in
                            selectedSennheiserModel = newValue
                            device.sennheiserModelIdentifier = newValue?.rawValue
                            if newValue == .specteraBaseStation, device.port != 443 {
                                device.port = 443
                            }
                            onChange()
                        }
                    )) {
                        ForEach(sennheiserPickerModels) { model in
                            let suffix = model.isSupportedNow ? "" : " (Unsupported)"
                            Text(model.displayName + suffix).tag(Optional(model))
                        }
                    }
                    .pickerStyle(.menu)

                    if let resolved = resolvedSennheiserModel {
                        if resolved == .specteraBaseStation {
                            Text("Uses the Spectera SSCv2 API over HTTPS on port 443. Enter the password configured in LinkDesk or the Spectera WebUI.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            SecureField("Spectera password", text: $specteraPassword)
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: specteraPassword) { _, value in
                                    SpecteraKeychainStore.shared.setPassword(value, for: device.id)
                                }
                                .onAppear {
                                    specteraPassword = SpecteraKeychainStore.shared.password(for: device.id) ?? ""
                                }
                        } else {
                            let typeLabel = resolved.category == .iem ? "IEM" : "Mic"
                            Text("Selected type: \(typeLabel). Exposes \(resolved.channelCount) channel(s). \(resolved.supportsNetwork ? "Network monitoring supported." : "Network monitoring may not be available; selection can be used for module assignment.")")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Select the closest Sennheiser family. The selected model is used to determine how many channels this device exposes and whether the module should treat it as a Mic or IEM.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if resolvedSennheiserModel?.supportsNetwork ?? true {
                GroupBox("Sennheiser Connection") {
                    VStack(alignment: .leading, spacing: 8) {
                        if resolvedSennheiserModel == .specteraBaseStation {
                            HStack {
                                Button(isTestingSpecteraConnection ? "Testing…" : "Test Connection") {
                                    testSpecteraConnection()
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(isTestingSpecteraConnection)

                                Spacer()

                                if isTestingSpecteraConnection {
                                    ProgressView()
                                        .controlSize(.small)
                                } else if specteraConnectionSucceeded {
                                    Label("Authenticated", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                } else {
                                    Text("Not Tested")
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Text("Tests the Spectera SSCv2 API over HTTPS using the password above.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)

                            if let error = specteraConnectionError {
                                Text("Error: \(error)")
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }

                            if let fingerprint = specteraCertificateFingerprint {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Spectera uses a self-signed certificate. Verify this fingerprint with the Base Station owner before trusting it. You will need to trust a new certificate after a factory reset or Base Station replacement.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                    Text(fingerprint)
                                        .font(.system(.caption2, design: .monospaced))
                                        .textSelection(.enabled)
                                    Button("Trust Certificate and Test Again") {
                                        trustSpecteraCertificate()
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        } else {
                            HStack {
                                Button(sennheiserService.isConnected ? "Disconnect" : "Connect") {
                                    if sennheiserService.isConnected {
                                        sennheiserService.disconnect()
                                    } else {
                                        sennheiserService.connect(to: device.host, port: device.port)
                                    }
                                }
                                .buttonStyle(.borderedProminent)

                                Spacer()

                                Text(sennheiserService.isConnected ? "Connected" : "Not Connected")
                                    .foregroundStyle(sennheiserService.isConnected ? Color.green : Color.secondary)
                            }

                            if let last = sennheiserService.lastHeardAt {
                                Text("Last activity: \(last.formatted(date: .omitted, time: .standard))")
                                    .font(.footnote)
                            } else {
                                Text("Last activity: —")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }

                            if let error = sennheiserService.lastError {
                                Text("Error: \(error)")
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }

                            Divider()

                            HStack {
                                Text("Check every")
                                Spacer()
                                Picker("Check every", selection: Binding<Double>(
                                    get: { device.sennheiserPollIntervalSeconds },
                                    set: { newValue in
                                        device.sennheiserPollInterval =
                                            newValue == ExternalDeviceConfig.defaultSennheiserPollIntervalSeconds ? nil : newValue
                                        onChange()
                                    }
                                )) {
                                    ForEach(sennheiserPollIntervalOptions, id: \.self) { seconds in
                                        Text(Self.sennheiserPollIntervalLabel(seconds)).tag(seconds)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .fixedSize()
                            }

                            Text("How often Relay asks this receiver for battery, RF and audio levels in Live mode. Every tile showing it uses this rate.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    /// The polling choices, plus the receiver's current value if it is none of them.
    private var sennheiserPollIntervalOptions: [Double] {
        let choices = ExternalDeviceConfig.sennheiserPollIntervalChoices
        let current = device.sennheiserPollIntervalSeconds
        return choices.contains(current) ? choices : (choices + [current]).sorted()
    }

    private static func sennheiserPollIntervalLabel(_ seconds: Double) -> String {
        let number = seconds == seconds.rounded() ? String(Int(seconds)) : String(format: "%.1f", seconds)
        let label = seconds == 1 ? "1 second" : "\(number) seconds"
        return seconds == ExternalDeviceConfig.defaultSennheiserPollIntervalSeconds ? "\(label) (default)" : label
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if statusProbe != nil || isTurnedOff {
                    DeviceStatusCard(
                        check: statusCheck,
                        address: statusAddress,
                        namesSummary: statusNamesSummary,
                        isTurnedOff: isTurnedOff,
                        onCheck: runStatusCheck
                    )
                }

                basicsSection

                audioConsoleSection

                if device.supportsBatteryNames {
                    ConsoleBatteryNamesSection(deviceID: device.id)
                }

                vistaSection

                sennheiserSection

                if device.kind == .klangProcessor {
                    KLANGProcessorSettingsSection(deviceID: device.id, isEnabled: device.isEnabled)
                }

                // Shure-specific configuration and connection controls
                if device.kind == .shureWireless {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 8) {
                            if resolvedShureModel?.isPreviewOnly == true {
                                PreviewBadgeView(fontSize: 9)
                            }
                            Picker("Model", selection: Binding<ShureNetworkModel?>(
                                get: {
                                    if let explicit = selectedShureModel {
                                        return explicit
                                    }
                                    if let code = device.shureModelIdentifier {
                                        let upper = code.uppercased()
                                        if upper.contains("UXLD1") || upper.contains("ULXD1") {
                                            return .ulxd4
                                        }
                                        if let model = ShureNetworkModel(rawValue: upper) {
                                            return model
                                        }
                                    }
                                    return ShureNetworkModel.from(deviceName: device.name)
                                },
                                set: { newValue in
                                    selectedShureModel = newValue
                                    device.shureModelIdentifier = newValue?.rawValue
                                    onChange()
                                }
                            )) {
                                ForEach(ShureNetworkModel.selectionCases) { model in
                                    HStack(spacing: 6) {
                                        Text(model.displayName)
                                        if model.isPreviewOnly {
                                            PreviewBadgeView(fontSize: 9)
                                        }
                                    }
                                    .tag(Optional(model))
                                }
                            }
                            .pickerStyle(.menu)

                            DeviceCardNote(resolvedShureModel == .psm900
                                ? "A PSM 900 isn't on the network. Relay uses it only so a tile can show its channel name."
                                : "Sets how many channels Relay shows for this device.")
                        }
                    } label: {
                        Label("Model", systemImage: "dot.radiowaves.left.and.right")
                    }

                    if let model = resolvedShureModel,
                       model == .anx4 || model == .adtd || model == .adtq {
                        GroupBox("Shure Channel Capacity") {
                            VStack(alignment: .leading, spacing: 8) {
                                if model == .anx4 {
                                    Picker("ANX4 Mode", selection: $localAnx4Mode) {
                                        ForEach(ShureAnx4Mode.allCases) { mode in
                                            Text(mode.displayName).tag(mode)
                                        }
                                    }
                                    .pickerStyle(.segmented)
                                    .onAppear {
                                        let effective = device.shureAnx4Mode ?? .axient
                                        if device.shureAnx4Mode == nil {
                                            device.shureAnx4Mode = effective
                                            onChange()
                                        }
                                        localAnx4Mode = effective
                                    }
                                    .onChange(of: device.shureAnx4Mode) { _, newValue in
                                        if let newValue {
                                            localAnx4Mode = newValue
                                        }
                                    }
                                    .onChange(of: localAnx4Mode) { _, newValue in
                                        device.shureAnx4Mode = newValue
                                        if let current = device.shureChannelCountOverride, current > newValue.maxChannels {
                                            device.shureChannelCountOverride = newValue.maxChannels
                                        }
                                        onChange()
                                    }
                                }
                                Picker("Channel Count", selection: Binding<Int?>(
                                    get: { device.shureChannelCountOverride },
                                    set: { newValue in
                                        device.shureChannelCountOverride = newValue
                                        onChange()
                                    }
                                )) {
                                    let defaultLabel: String = {
                                        if let detected = device.shureDetectedChannelCount, detected > 0 {
                                            return "Auto (Detected: \(detected))"
                                        }
                                        return "Auto (Default: \(model.channelCount))"
                                    }()
                                    Text(defaultLabel).tag(Optional<Int>.none)
                                    ForEach(shureManualChannelCountOptions, id: \.self) { count in
                                        Text("\(count) Channels").tag(Optional(count))
                                    }
                                }
                                .pickerStyle(.menu)

                                Text("Use the licensed channel count for \(model.rawValue). This controls how many channels Relay shows and which channel names are editable.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)

                                HStack {
                                    Button("Detect Channels") {
                                        ExternalDevicesStore.shared.refreshShureDetectedChannelCount(for: device)
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(effectiveShureTransportMode == .udpPreferred || device.shureChannelCountOverride != nil)

                                    Spacer()

                                    if device.shureChannelCountOverride != nil {
                                        Text("Manual override in effect — detection is skipped.")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    } else if let detected = device.shureDetectedChannelCount, detected > 0 {
                                        Text("Auto-detected \(detected) licensed channels.")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("Not yet detected.")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                if effectiveShureTransportMode == .udpPreferred {
                                    Text("Switch off \"UDP Preferred\" below to enable channel detection (requires TCP command strings enabled on the device).")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }

                    if isManualShureModel {
                        GroupBox("Connection Test") {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Button(shureService.isConnected ? "Disconnect" : "Connect") {
                                        if shureService.isConnected {
                                            shureService.disconnect()
                                        } else {
                                            shureService.connect(device: device) {
                                                guard resolvedShureModel != .psm900 else { return }
                                                ExternalDevicesStore.shared.refreshShureChannelNames(for: device)
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)

                                    Spacer()

                                    Text(
                                        shureService.isConnected
                                            ? "Connected"
                                            : (shureService.lastConnectedAt != nil ? "Last test succeeded" : "Not Connected")
                                    )
                                    .foregroundStyle(
                                        shureService.isConnected || shureService.lastConnectedAt != nil
                                            ? Color.green
                                            : Color.secondary
                                    )
                                }

                                if let last = shureService.lastHeardAt {
                                    Text("Last activity: \(last.formatted(date: .omitted, time: .standard))")
                                        .font(.footnote)
                                } else {
                                    Text("Last activity: —")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }

                                if let lastConnected = shureService.lastConnectedAt {
                                    Text("Last successful connection: \(lastConnected.formatted(date: .abbreviated, time: .standard))")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }

                                if let error = shureService.lastError {
                                    Text("Error: \(error)")
                                        .font(.footnote)
                                        .foregroundStyle(.red)
                                }

                                if let model = resolvedShureModel,
                                   model == .anx4 || model == .adtd || model == .adtq {
                                    HStack {
                                        Button("Send Test Command") {
                                            shureService.sendTestCommand()
                                        }
                                        .buttonStyle(.bordered)
                                        .disabled(!shureService.isConnected)

                                        Spacer()

                                        if let lastCommand = shureService.lastTestCommand {
                                            Text("Last: \(lastCommand)")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    if let packet = shureService.lastRawPacket, !packet.isEmpty {
                                        Text("Last response: \(packet)")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .onAppear {
                            shureService.loadCachedStatus(for: device)
                        }
                    }

                    shureChannelNamesSection
                }

                if hasSelectedModel {
                    networkSection

                    if DiGiCoIPadShareController.isDiGiCoConsole(device) {
                        DiGiCoIPadShareCard(device: device)
                    }

                    GroupBox {
                        TextEditor(text: Binding(
                            get: { device.notes ?? "" },
                            set: { device.notes = $0.isEmpty ? nil : $0 }
                        ))
                        .font(.callout)
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(minHeight: 80)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        )
                        .onChange(of: device.notes) { _, _ in onChange() }
                    } label: {
                        Label("Notes", systemImage: "note.text")
                    }
                }

                if let footer {
                    footer
                }
            }
            .padding(.vertical)
            .groupBoxStyle(DeviceCardGroupBoxStyle())
        }
        // Check the device when the page opens, and again once the address stops changing.
        // The Qu-5/6/7 serves one client at a time, so it's only checked on request.
        .task(id: statusKey) {
            statusCheck.show(rememberedFor: statusKey)
            guard let probe = statusProbe, !isTurnedOff else { return }
            if case .quTest = probe { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            runStatusCheck()
        }
        .onChange(of: quTestService.isTesting) { _, isTesting in
            guard !isTesting, let token = quStatusToken else { return }
            quStatusToken = nil
            let details = [quTestService.lastError.map { "Error: \($0)" }, quTestService.lastDebugLog]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: "\n\n")
            statusCheck.finish(online: quTestService.lastResult == true, details: details, token: token)
        }
        .onDisappear {
            // Ensure we drop any test connections when the editor is closed.
            shureService.disconnect()
            sennheiserService.disconnect()
        }
        .fileImporter(
            isPresented: $showingDiGiCoRTFImporter,
            allowedContentTypes: [UTType.rtf],
            allowsMultipleSelection: false
        ) { result in
            do {
                let urls = try result.get()
                guard let url = urls.first else { return }

                // macOS sandbox: fileImporter returns a security-scoped URL.
                let didStart = url.startAccessingSecurityScopedResource()
                defer {
                    if didStart {
                        url.stopAccessingSecurityScopedResource()
                    }
                }

                let parsed = try DiGiCoRTFParser.parseRTFFile(at: url)
                let mapped = parsed.map { ExternalDeviceConfig.DiGiCoInputChannel(channel: $0.channel, stereo: $0.stereo, name: $0.name) }

                device.digicoRTFFileName = url.lastPathComponent
                device.digicoRTFImportedAt = Date()
                device.digicoInputChannels = mapped
                digicoRTFImportError = nil
                onChange()
            } catch {
                digicoRTFImportError = "RTF import failed: \(error.localizedDescription)"
            }
        }
        .sheet(isPresented: $showingDiGiCoPadHelp) {
            DigicoPadHelpView()
        }
        .sheet(isPresented: $showingDLiveHelp) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Allen & Heath dLive")
                            .font(.title3.weight(.semibold))

                        Text("Relay connects to dLive over Allen & Heath TCP external control. For most users, the right target is the MixRack.")
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Recommended Setup")
                                .font(.headline)
                            Text("1. Put Relay and the dLive system on the same network.")
                            Text("2. Enter the dLive MixRack IP address in Host / IP Address.")
                            Text("3. Set Connection Target to MixRack.")
                            Text("4. Leave TLS off unless the console is configured for TLS-only remote control.")
                            Text("5. If TLS is required, enter the dLive user profile number and password.")
                            Text("6. Run Sync From Console before assigning people nodes.")
                        }
                        .font(.callout)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Ports")
                                .font(.headline)
                            Text("MixRack: 51325 plain TCP, 51327 TLS")
                            Text("Surface: 51328 plain TCP, 51329 TLS")
                        }
                        .font(.callout)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("What Relay Uses")
                                .font(.headline)
                            Text("MixRack is the endpoint Relay expects for channel-name sync, channel renaming, and scene recall.")
                            Text("Surface can be selected for testing a surface-side endpoint, but scene recall should still go through the MixRack.")
                        }
                        .font(.callout)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("Troubleshooting")
                                .font(.headline)
                            Text("If the console does not respond, switch back to MixRack and confirm Sync From Console works first.")
                            Text("If sync returns no names, verify the IP address, port, TLS settings, and that external control is enabled on the desk.")
                            Text("If this device was created in an older build, re-save the connection target once so Relay can normalize the endpoint setting.")
                        }
                        .font(.callout)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
                .navigationTitle("dLive Help")
#if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
#endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            showingDLiveHelp = false
                        }
                    }
                }
            }
            .frame(minWidth: 420, minHeight: 420)
        }
    }

    private func portHint(fixedPort: UInt16?) -> String? {
        if device.kind == .klangProcessor {
            return "Relay sends to port 9110 and listens on a free port of its own, so KLANG:app can run on this Mac too."
        }
        if device.kind == .audioConsole, device.audioConsoleModel == .digico {
            return "On the console, under External Control, set this Mac's Rcv to \(digicoConsolePort) and Send to \(DiGiCoConsoleSyncService.consoleReplyPort(for: device))."
        }
        if let fixedPort {
            let what = device.kind == .audioConsole ? "this console" : "this device"
            return "Relay always uses port \(Self.plainNumberString(fixedPort)) for \(what)."
        }
        switch device.kind {
        case .audioConsole:
            return "Use the console's OSC or remote control port."
        case .vistaConsole:
            return "Use the Vista OSC host and port reserved for future Relay control."
        case .shureWireless:
            if resolvedShureModel == .psm900 {
                return "Network is not used for PSM 900 placeholders; no IP address or transport settings are required."
            } else if shouldShowShureUdpTelemetryControls {
                return "Relay keeps Shure command/control on TCP and can use UDP fast telemetry for supported ULX-D and AD4 receivers based on the selected transport mode."
            } else {
                return nil
            }
        case .sennheiserWireless:
            return "Use the host/IP and control port for your Sennheiser monitoring/control endpoint (e.g., Control Cockpit or receiver API)."
        case .klangProcessor:
            return nil
        }
    }

    private func testSpecteraConnection() {
        let password = SpecteraKeychainStore.shared.password(for: device.id) ?? specteraPassword
        guard !password.isEmpty else {
            specteraConnectionSucceeded = false
            specteraConnectionError = "Enter the Spectera password first."
            return
        }

        isTestingSpecteraConnection = true
        specteraConnectionSucceeded = false
        specteraConnectionError = nil
        specteraCertificateFingerprint = nil
        let deviceID = device.id
        let deviceName = device.name
        let host = device.host

        Task {
            defer { isTestingSpecteraConnection = false }
            do {
                _ = try await specteraConnectionClient.refresh(
                    deviceID: deviceID,
                    deviceName: deviceName,
                    host: host,
                    password: password
                )
                specteraConnectionSucceeded = true
            } catch {
                if let specteraError = error as? SpecteraClientError,
                   case let .certificateTrustRequired(fingerprint) = specteraError {
                    specteraCertificateFingerprint = fingerprint
                }
                specteraConnectionError = error.localizedDescription
            }
        }
    }

    private func trustSpecteraCertificate() {
        guard specteraConnectionClient.trustPendingCertificate(for: device.id) else {
            specteraConnectionError = "The certificate is no longer available. Test the connection again."
            specteraCertificateFingerprint = nil
            return
        }
        specteraCertificateFingerprint = nil
        testSpecteraConnection()
    }

    // MARK: Status card

    private enum StatusProbe: Equatable {
        case tcp(host: String, port: UInt16)
        case osc(host: String, port: UInt16)
        case quTest(host: String, port: UInt16)
        case digico(host: String, port: UInt16, replyPort: UInt16)
    }

    /// The port the DiGiCo console receives on (its Rcv port for this Mac).
    private var digicoConsolePort: UInt16 {
        device.port > 0 ? device.port : 9000
    }

    private var trimmedHost: String {
        device.host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How to tell whether this device is answering, or nil when Relay has no safe way to ask.
    private var statusProbe: StatusProbe? {
        let host = trimmedHost
        guard !host.isEmpty, hasSelectedModel else { return nil }
        switch device.kind {
        case .shureWireless:
            guard !isManualShureModel, resolvedShureModel?.supportsNetwork ?? true else { return nil }
            return .tcp(host: host, port: 2202)
        case .audioConsole:
            switch device.audioConsoleModel {
            case .behringerX32, .midasM32:
                return .osc(host: host, port: 10023)
            case .allenHeathDlive, .allenHeathAvantis, .allenHeathSq:
                return .tcp(host: host, port: device.port)
            case .allenHeathQu:
                return .quTest(host: host, port: 51325)
            case .digico:
                return .digico(
                    host: host,
                    port: digicoConsolePort,
                    replyPort: DiGiCoConsoleSyncService.consoleReplyPort(for: device)
                )
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private var statusAddress: String {
        switch statusProbe {
        case .tcp(let host, let port), .osc(let host, let port), .quTest(let host, let port),
             .digico(let host, let port, _):
            return "\(host) · port \(port)"
        case nil:
            return trimmedHost
        }
    }

    private var statusKey: String {
        "\(device.id.uuidString)|\(statusAddress)"
    }

    /// Only consoles honour the Enabled switch, so only they can be turned off. (KLANG
    /// processors honour it too; their section says so instead of this card.)
    private var isTurnedOff: Bool {
        device.kind == .audioConsole && !device.isEnabled
    }

    private var statusNamesSummary: String? {
        func summary(_ count: Int, _ at: Date?) -> String? {
            guard count > 0 else { return nil }
            let channels = count == 1 ? "1 channel" : "\(count) channels"
            guard let at else { return "Names for \(channels) read" }
            return "Names for \(channels) read \(DeviceReadTime.string(at))"
        }
        switch device.kind {
        case .shureWireless:
            guard !isManualShureModel else { return nil }
            let count = device.shureChannelNames.values
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .count
            return summary(count, device.lastChannelSyncAt)
        case .audioConsole:
            switch device.audioConsoleModel {
            case .behringerX32, .midasM32:
                return summary(x32SyncedChannels.count, x32LastSyncAt)
            case .allenHeathDlive, .allenHeathAvantis:
                return summary(dLiveSyncedChannels.count, dLiveLastSyncAt)
            case .allenHeathQu:
                return "Qu consoles talk to one app at a time, so Relay only checks when you ask."
            case .digico:
                return summary(device.digicoInputChannels.count, device.digicoOSCSyncedAt ?? device.digicoRTFImportedAt)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private func runStatusCheck() {
        guard let probe = statusProbe, !isTurnedOff else { return }
        statusCheck.show(rememberedFor: statusKey)
        switch probe {
        case .tcp(let host, let port):
            statusCheck.checkTCP(host: host, port: port)
        case .osc(let host, let port):
            statusCheck.checkOSC(host: host, port: port, address: "/xinfo")
        case .quTest(let host, let port):
            quStatusToken = statusCheck.begin()
            quTestService.test(host: host, port: port)
        case .digico(let host, let port, let replyPort):
            statusCheck.checkDiGiCo(
                host: host,
                consolePort: port,
                replyPort: replyPort,
                listenerOwner: "digico-status-\(device.id.uuidString)"
            )
        }
    }

    // MARK: DiGiCo channel names

    /// Aux, group, matrix and control-group counts from the last read, e.g. "19 aux · 15 grp".
    private var digicoOtherChannelsText: String {
        let grouped = Dictionary(grouping: device.digicoDiscoveredChannels, by: \.channelType)
        let parts: [(DashboardGraph.DiGiCoChannelType, String)] = [
            (.auxOutput, "aux"), (.groupOutput, "grp"), (.matrixOutput, "mtx"), (.controlGroup, "CG"),
        ]
        return parts.compactMap { type, label in
            let count = grouped[type]?.count ?? 0
            return count > 0 ? "\(count) \(label)" : nil
        }
        .joined(separator: " · ")
    }

    private struct DiGiCoReadProblem {
        let message: String
        var checks: [String] = []
    }

    private var digicoReadProblem: DiGiCoReadProblem? {
        let replyPort = DiGiCoConsoleSyncService.consoleReplyPort(for: device)
        switch digicoSyncService.state {
        case .noChannelsFound:
            return DiGiCoReadProblem(message: "The console answered but listed no channels.")
        case .portUnavailable(let port):
            return DiGiCoReadProblem(message: "Another app is using port \(port). Quit it, or change the port Relay listens on.")
        case .consoleNotResponding:
            return DiGiCoReadProblem(message: "The console didn't answer.", checks: [
                "The console's IP address is right.",
                "This Mac is set up under External Control on the console, with Rcv \(digicoConsolePort) and Send \(replyPort).",
                "Relay has Local Network access (System Settings › Privacy & Security › Local Network).",
            ])
        case .networkPermissionDenied:
            return DiGiCoReadProblem(message: "Relay needs Local Network access. Turn it on in System Settings › Privacy & Security › Local Network.")
        case .failed(let message):
            return DiGiCoReadProblem(message: message, checks: [
                "The console's IP address and ports are right.",
                "No other app is using port \(replyPort).",
            ])
        case .idle, .syncing, .succeeded:
            return nil
        }
    }

    private func clearDiGiCoNames() {
        device.digicoInputChannels = []
        device.digicoDiscoveredChannels = []
        device.digicoRTFFileName = nil
        device.digicoRTFImportedAt = nil
        device.digicoOSCSyncedAt = nil
        device.lastChannelSyncAt = nil
        digicoRTFImportError = nil
        onChange()
    }

    private var digicoChannelNamesCard: some View {
        let isReading = digicoSyncService.isCancellable
        let otherChannels = digicoOtherChannelsText
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        digicoSyncService.sync(deviceId: device.id)
                    } label: {
                        Label(isReading ? "Reading…" : "Read Names", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!device.isEnabled || trimmedHost.isEmpty || isReading)

                    if case .syncing(let progress) = digicoSyncService.state {
                        ProgressView()
                            .controlSize(.small)
                        Text(progress)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button("Cancel") { digicoSyncService.cancel() }
                            .buttonStyle(.borderless)
                            .font(.footnote)
                    }

                    Spacer()

                    if !isReading, let readAt = device.digicoOSCSyncedAt {
                        Text("Read \(DeviceReadTime.string(readAt))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let problem = digicoReadProblem {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(problem.message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        ForEach(problem.checks, id: \.self) { check in
                            Text("• \(check)")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                }

                if let error = digicoRTFImportError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if device.digicoInputChannels.isEmpty {
                    DeviceCardNote("No names yet. Read them from the console, or import a show file exported from it (RTF).")
                } else {
                    ChannelNameGrid(names: device.digicoInputChannels.map { (channel: $0.channel, name: $0.name) })
                }

                HStack(spacing: 16) {
                    if !otherChannels.isEmpty {
                        Button {
                            showingDiGiCoSyncedChannels = true
                        } label: {
                            Label(otherChannels, systemImage: "list.bullet")
                        }
                        .help("Show aux, group, matrix and control group names")
                    }

                    Button("Import Show File…") {
                        showingDiGiCoRTFImporter = true
                    }
                    .disabled(!device.isEnabled)

                    Spacer()

                    if !device.digicoInputChannels.isEmpty || !device.digicoDiscoveredChannels.isEmpty {
                        Button("Clear Names", role: .destructive) {
                            clearDiGiCoNames()
                        }
                    }
                }
                .buttonStyle(.borderless)
                .font(.footnote)

                if let fileName = device.digicoRTFFileName {
                    let imported = device.digicoRTFImportedAt.map { ", imported \(DeviceReadTime.string($0))" } ?? ""
                    DeviceCardNote("Names from \(fileName)\(imported).")
                }
            }
        } label: {
            Label("Channel Names", systemImage: "character.textbox")
        }
        .sheet(isPresented: $showingDiGiCoSyncedChannels) {
            DiGiCoSyncedChannelsSheet(device: device)
        }
    }

    private var digicoScanLimits: some View {
        DisclosureGroup("Scan limits") {
            VStack(alignment: .leading, spacing: 8) {
                DeviceCardNote("How many of each channel type Relay asks the console about when it reads names.")
                ForEach(DashboardGraph.DiGiCoChannelType.allCases, id: \.self) { type in
                    let count = Binding(
                        get: { device.digicoMaxScanCounts[type.rawValue] ?? type.defaultMaxScanCount },
                        set: { device.digicoMaxScanCounts[type.rawValue] = $0; onChange() }
                    )
                    HStack {
                        Text(type.displayName)
                        Spacer()
                        Text("\(count.wrappedValue)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Stepper(type.displayName, value: count, in: 1...512, step: 8)
                            .labelsHidden()
                    }
                }
                if let model = device.digicoConsoleModel {
                    Button("Reset to \(model.rawValue) Defaults") {
                        device.digicoMaxScanCounts = model.maxScanCounts
                        onChange()
                    }
                    .buttonStyle(.borderless)
                    .font(.footnote)
                }
            }
            .padding(.top, 6)
        }
    }

    // MARK: Shure channel names

    /// ANX4/ADTD/ADTQ don't report channel names (and may answer on UDP only), so their
    /// names are typed in and they keep a manual connection test instead of a status card.
    private var isManualShureModel: Bool {
        switch resolvedShureModel {
        case .anx4, .adtd, .adtq: return true
        default: return false
        }
    }

    /// PSM 1000 (P10T) and PSM 900 names are overrides: blank means "use the transmitter's name".
    private var usesShureNameOverrides: Bool {
        resolvedShureModel == .p10t || resolvedShureModel == .psm900
    }

    private var shureNameChannelCount: Int {
        switch resolvedShureModel {
        case .psm900: return 1
        case .p10t: return 2
        default:
            if isManualShureModel { return effectiveShureChannelCount }
            return max(effectiveShureChannelCount, device.shureChannelNames.keys.max() ?? 0)
        }
    }

    private func readShureName(_ channel: Int) -> String? {
        let name = device.shureChannelNames[channel]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    private func shureNameOverrideBinding(channel: Int) -> Binding<String> {
        Binding(
            get: { (channel == 1 ? device.psmChannel1Name : device.psmChannel2Name) ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if channel == 1 {
                    device.psmChannel1Name = trimmed.isEmpty ? nil : trimmed
                } else {
                    device.psmChannel2Name = trimmed.isEmpty ? nil : trimmed
                }
                onChange()
            }
        )
    }

    private func manualShureNameBinding(channel: Int) -> Binding<String> {
        Binding(
            get: { device.shureChannelNames[channel] ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                device.shureChannelNames[channel] = trimmed.isEmpty ? nil : trimmed
                onChange()
            }
        )
    }

    private func readShureNamesNow() {
        isReadingShureNames = true
        ExternalDevicesStore.shared.refreshShureChannelNames(for: device)
        Task {
            try? await Task.sleep(for: .seconds(3))
            isReadingShureNames = false
        }
    }

    private static let channelFieldColumns = [GridItem(.adaptive(minimum: 200), spacing: 8)]

    /// One card for every Shure model: names read from the receiver, overrides for PSM
    /// transmitters, typed names for receivers that don't report them.
    @ViewBuilder
    private var shureChannelNamesSection: some View {
        let count = shureNameChannelCount
        let canRead = !isManualShureModel && (resolvedShureModel?.supportsNetwork ?? true)
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if canRead {
                    HStack(spacing: 10) {
                        Button(action: readShureNamesNow) {
                            Label(isReadingShureNames ? "Reading…" : "Read Names", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isReadingShureNames || device.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        if isReadingShureNames {
                            ProgressView().controlSize(.small)
                        }

                        Spacer()

                        if let at = device.lastChannelSyncAt {
                            Text("Read \(DeviceReadTime.string(at))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if usesShureNameOverrides {
                    LazyVGrid(columns: Self.channelFieldColumns, alignment: .leading, spacing: 8) {
                        ForEach(1...max(1, count), id: \.self) { channel in
                            ChannelNameField(
                                channel: channel,
                                text: shureNameOverrideBinding(channel: channel),
                                prompt: readShureName(channel) ?? "Channel \(channel)"
                            )
                        }
                    }
                    DeviceCardNote(resolvedShureModel == .psm900
                        ? "A PSM 900 isn't on the network, so type its channel name here."
                        : "Leave a name blank to use the one on the transmitter. A name you type replaces it everywhere in Relay.")
                } else if isManualShureModel {
                    if count == 0 {
                        DeviceCardNote("Choose a channel count above, then name the channels here.")
                    } else {
                        LazyVGrid(columns: Self.channelFieldColumns, alignment: .leading, spacing: 8) {
                            ForEach(1...count, id: \.self) { channel in
                                ChannelNameField(
                                    channel: channel,
                                    text: manualShureNameBinding(channel: channel),
                                    prompt: "Channel \(channel)"
                                )
                            }
                        }
                        DeviceCardNote("This receiver doesn't report channel names, so type them here.")
                    }
                } else if device.shureChannelNames.isEmpty {
                    DeviceCardNote("No names read yet. Relay reads them when it connects, or press Read Names.")
                } else {
                    ChannelNameGrid(names: (1...max(1, count)).map { (channel: $0, name: readShureName($0) ?? "") })
                    DeviceCardNote("Names come from the receiver. To rename a channel, rename it on the receiver, then read the names again.")
                }
            }
        } label: {
            Label("Channel Names", systemImage: "character.textbox")
        }
    }

    private var hasSelectedModel: Bool {
        switch device.kind {
        case .audioConsole:
            return device.consoleModelIdentifier?.isEmpty == false
        case .shureWireless:
            return resolvedShureModel != nil
        case .sennheiserWireless:
            return resolvedSennheiserModel != nil
        default:
            return true
        }
    }
}

private struct DigicoPadHelpView: View {
    @Environment(\.dismiss) private var dismiss

    private let steps: [String] = [
        "Open Setup > External Control on the console.",
        "Enable External Control.",
        "Add a new device and choose DiGiCo Pad.",
        "Enter this computer's IP address in the iPad IP field.",
        "Set Receive Port and Send Port (use unique ports per device; example 8000/9000).",
        "Load the command set that matches your console model and save."
    ]

    private let fallbackSteps: [String] = [
        "On the console, open Setup > External Control.",
        "Disable the Relay device and enable \"iPad direct\".",
        "In the DiGiCo app, change the console IP from the Mac's address to the console's. The ports stay the same."
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("DiGiCo Pad Setup")
                .font(.title2.bold())

            Text("Follow these steps on the console so Relay can connect:")
                .foregroundStyle(.secondary)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1).")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .leading)
                            Text(step)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Text("Tip: The console enables only one DiGiCo Pad device at a time. To use a DiGiCo iPad alongside Relay, turn on DiGiCo iPad Sharing on this console's page in Relay, and connect the iPad to the computer running Relay instead of the console.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)

                    Text("If Relay stops while the iPad is shared")
                        .font(.headline)
                        .padding(.top, 8)

                    Text("Before the service, add a second DiGiCo Pad device on the console named \"iPad direct\": the iPad's IP address, with Rcv set to the port the iPad sends to and Send set to the port it listens on (the ports shown under DiGiCo iPad Sharing). Leave it disabled.")
                        .frame(maxWidth: .infinity, alignment: .leading)

                    ForEach(Array(fallbackSteps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1).")
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .frame(width: 24, alignment: .leading)
                            Text(step)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }

            HStack {
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(maxWidth: 520, maxHeight: 520)
    }
}

// MARK: - Shure Connection Helper

/// Lightweight connection tester for Shure wireless devices so you can
/// connect and see basic status directly from the External Devices settings.
final class ShureConnectionService: ObservableObject {
    private struct CachedStatus {
        var lastConnectedAt: Date?
        var lastHeardAt: Date?
        var lastError: String?
        var lastRawPacket: String?
    }

    @Published var isConnected: Bool = false
    @Published var lastError: String?
    @Published var lastConnectedAt: Date?
    @Published var lastHeardAt: Date?
    @Published var lastRawPacket: String?
    @Published var lastTestCommand: String?
    static let shared = ShureConnectionService()

    deinit { connection?.cancel() }

    private static var cachedStatusByEndpoint: [String: CachedStatus] = [:]

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "ExternalDevices.ShureConnection")
    private var pendingNoResponseWorkItem: DispatchWorkItem?
    private var currentDeviceName: String = ""
    private var currentModel: String = ""
    private var currentHost: String = ""
    private var currentPort: UInt16 = 0
    private var isIntentionalDisconnect = false

    private var currentEndpointKey: String {
        "\(currentModel)|\(currentHost):\(currentPort)"
    }

    func connect(device: ExternalDeviceConfig, onConnected: (() -> Void)? = nil) {
        disconnect()

        currentDeviceName = device.name
        currentModel = device.shureModelIdentifier?.uppercased() ?? ""
        currentHost = device.host
        currentPort = device.port
        let shouldProbeHTTP = isLicensedShureDevice()

        let host = device.host
        let port = device.port

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            lastError = "Invalid port \(port)"
            logDiagnostic("Invalid port \(port)", event: "invalid_port")
            return
        }

        let nwHost = NWEndpoint.Host(host)
        let params = NWParameters.tcp
        let conn = NWConnection(host: nwHost, port: nwPort, using: params)
        connection = conn
        isIntentionalDisconnect = false
        loadCachedStatus(for: device)
        lastError = nil
        lastRawPacket = nil
        lastTestCommand = nil

        conn.stateUpdateHandler = { [weak self] newState in
            guard let self else { return }
            DispatchQueue.main.async {
                guard self.connection === conn else { return }
                switch newState {
                case .ready:
                    print("[Shure] Connection ready to \(host):\(port) model=\(self.currentModel.isEmpty ? "unknown" : self.currentModel)")
                    self.isConnected = true
                    self.lastError = nil
                    self.lastConnectedAt = Date()
                    if self.lastHeardAt == nil {
                        self.lastHeardAt = self.lastConnectedAt
                    }
                    self.persistCachedStatus()
                    self.startReceiveLoop()
                    self.scheduleNoResponseWarning(host: host, port: port)
                    onConnected?()
                case .failed(let error):
                    print("[Shure] Connection failed to \(host):\(port) model=\(self.currentModel.isEmpty ? "unknown" : self.currentModel) error=\(error.localizedDescription)")
                    self.isConnected = false
                    self.lastError = error.localizedDescription
                    self.persistCachedStatus()
                    self.logDiagnostic("Connection failed: \(error.localizedDescription)", event: "connect_failed")
                    if shouldProbeHTTP {
                        ShureHTTPProbe().probe(ip: host)
                    }
                case .cancelled:
                    let wasIntentional = self.isIntentionalDisconnect
                    self.isIntentionalDisconnect = false
                    print("[Shure] Connection cancelled to \(host):\(port) model=\(self.currentModel.isEmpty ? "unknown" : self.currentModel)")
                    self.isConnected = false
                    self.persistCachedStatus()
                    if !wasIntentional {
                        self.logDiagnostic("Connection cancelled", event: "cancelled")
                    }
                default:
                    print("[Shure] Connection state updated: \(newState) to \(host):\(port) model=\(self.currentModel.isEmpty ? "unknown" : self.currentModel)")
                }
            }
        }

        print("[Shure] Starting connection to \(host):\(port) model=\(currentModel.isEmpty ? "unknown" : currentModel)")
        conn.start(queue: queue)
    }

    func disconnect() {
        pendingNoResponseWorkItem?.cancel()
        pendingNoResponseWorkItem = nil
        if let connection {
            isIntentionalDisconnect = true
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        connection = nil
        DispatchQueue.main.async {
            self.isConnected = false
            self.persistCachedStatus()
        }
    }

    private func startReceiveLoop() {
        guard let connection else { return }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data {
                if data.isEmpty {
                    print("[Shure] Received empty packet from \(self.currentHost):\(self.currentPort)")
                } else {
                    let byteCount = data.count
                    let asString = String(data: data, encoding: .utf8)
                    if let asString {
                        print("[Shure] Received \(byteCount) bytes from \(self.currentHost):\(self.currentPort): \"\(asString)\"")

                        DispatchQueue.main.async {
                            self.lastHeardAt = Date()
                            self.lastRawPacket = asString    // 👈 new
                            self.persistCachedStatus()
                        }
                    } else {
                        print("[Shure] Received \(byteCount) bytes (non-UTF8) from \(self.currentHost):\(self.currentPort): \(data as NSData)")
                        DispatchQueue.main.async {
                            self.lastHeardAt = Date()
                            self.persistCachedStatus()
                        }
                    }
                }
            }

            if let error {
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.lastError = error.localizedDescription
                    self.persistCachedStatus()
                }
                print("[Shure] Receive error from \(self.currentHost):\(self.currentPort): \(error.localizedDescription)")
                logDiagnostic("Receive error: \(error.localizedDescription)", event: "receive_error")
                return
            }

            if isComplete {
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.persistCachedStatus()
                }
                print("[Shure] Connection marked complete by remote \(self.currentHost):\(self.currentPort)")
                return
            }

            // Continue listening
            self.startReceiveLoop()
        }
    }

    func sendTestCommand() {
        guard let connection else {
            lastError = "Not connected"
            logDiagnostic("Test command failed: not connected", event: "test_not_connected")
            return
        }
        let command = "GET 0 ALL"
        let payload = "< \(command) >\r\n"
        lastTestCommand = command
        print("[Shure] Sending test command to \(currentHost):\(currentPort): \(command)")
        connection.send(content: payload.data(using: .utf8), completion: .contentProcessed { [weak self] error in
            if let error {
                DispatchQueue.main.async {
                    self?.lastError = error.localizedDescription
                }
                self?.logDiagnostic("Test command send failed: \(error.localizedDescription)", event: "test_send_failed")
            }
        })
    }

    private func scheduleNoResponseWarning(host: String, port: UInt16) {
        pendingNoResponseWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isConnected, self.lastHeardAt == nil {
                print("[Shure] No response yet from \(host):\(port) after 2s model=\(self.currentModel.isEmpty ? "unknown" : self.currentModel)")
                self.logDiagnostic("No response after 2s", event: "no_response")
                if self.isLicensedShureDevice() {
                    ShureHTTPProbe().probe(ip: host)
                }
            }
        }
        pendingNoResponseWorkItem = workItem
        queue.asyncAfter(deadline: .now() + 2.0, execute: workItem)
    }

    private func logDiagnostic(_ message: String, event: String) {
        guard isLicensedShureDevice() else { return }
        let model = currentModel.isEmpty ? "unknown" : currentModel
        let key = "shure_connection_\(model)_\(currentHost):\(currentPort)_\(event)"
        RelayDiagnosticsStore.shared.recordShureTrace("settings \(event) \(currentHost):\(currentPort) model=\(model) message=\(message)")
        RelayDiagnosticsStore.shared.recordThrottledError(
            "Shure \(model) \(currentHost):\(currentPort) — \(message)",
            tag: "Shure",
            key: key,
            minInterval: 30
        )
    }

    private func isLicensedShureDevice() -> Bool {
        let upper = currentModel.uppercased()
        return upper.contains("ANX4") || upper.contains("ADTD") || upper.contains("ADTQ")
    }

    func loadCachedStatus(for device: ExternalDeviceConfig) {
        let model = device.shureModelIdentifier?.uppercased() ?? ""
        let key = "\(model)|\(device.host):\(device.port)"
        let cached = Self.cachedStatusByEndpoint[key]
        lastConnectedAt = cached?.lastConnectedAt
        lastHeardAt = cached?.lastHeardAt
        lastError = cached?.lastError
        lastRawPacket = cached?.lastRawPacket
        isConnected = false
    }

    private func persistCachedStatus() {
        guard !currentHost.isEmpty else { return }
        Self.cachedStatusByEndpoint[currentEndpointKey] = CachedStatus(
            lastConnectedAt: lastConnectedAt,
            lastHeardAt: lastHeardAt,
            lastError: lastError,
            lastRawPacket: lastRawPacket
        )
    }
}


// MARK: - Sennheiser Connection Helper

/// Lightweight connection tester for Sennheiser devices/endpoints so you can
/// connect and see basic status directly from the External Devices settings.
final class SennheiserConnectionService: ObservableObject {
    @Published var isConnected: Bool = false
    @Published var lastError: String?
    @Published var lastHeardAt: Date?
    @Published var lastRawPacket: String?

    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "ExternalDevices.SennheiserConnection")

    func connect(to host: String, port: UInt16) {
        disconnect()

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            lastError = "Invalid port \(port)"
            return
        }

        let nwHost = NWEndpoint.Host(host)
        let params = NWParameters.tcp
        let conn = NWConnection(host: nwHost, port: nwPort, using: params)
        connection = conn
        lastError = nil

        conn.stateUpdateHandler = { [weak self] newState in
            guard let self else { return }
            DispatchQueue.main.async {
                switch newState {
                case .ready:
                    print("[SennheiserConnectionService] Connection ready to \(host):\(port)")
                    self.isConnected = true
                    self.lastError = nil
                    self.startReceiveLoop()
                case .failed(let error):
                    print("[SennheiserConnectionService] Connection failed: \(error)")
                    self.isConnected = false
                    self.lastError = error.localizedDescription
                case .cancelled:
                    print("[SennheiserConnectionService] Connection cancelled")
                    self.isConnected = false
                default:
                    print("[SennheiserConnectionService] Connection state updated: \(newState)")
                }
            }
        }

        print("[SennheiserConnectionService] Starting connection to \(host):\(port)")
        conn.start(queue: queue)
    }

    func disconnect() {
        connection?.cancel()
        connection = nil
        DispatchQueue.main.async {
            self.isConnected = false
        }
    }

    private func startReceiveLoop() {
        guard let connection else { return }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data {
                if data.isEmpty {
                    print("[SennheiserConnectionService] Received empty packet")
                } else {
                    let byteCount = data.count
                    let asString = String(data: data, encoding: .utf8)
                    if let asString {
                        print("[SennheiserConnectionService] Received \(byteCount) bytes: \"\(asString)\"")
                        DispatchQueue.main.async {
                            self.lastHeardAt = Date()
                            self.lastRawPacket = asString
                        }
                    } else {
                        print("[SennheiserConnectionService] Received \(byteCount) bytes (non-UTF8): \(data as NSData)")
                        DispatchQueue.main.async {
                            self.lastHeardAt = Date()
                        }
                    }
                }
            }

            if let error {
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.lastError = error.localizedDescription
                }
                print("[SennheiserConnectionService] Receive error: \(error)")
                return
            }

            if isComplete {
                DispatchQueue.main.async {
                    self.isConnected = false
                }
                print("[SennheiserConnectionService] Connection marked complete by remote")
                return
            }

            // Continue listening
            self.startReceiveLoop()
        }
    }
}


// MARK: - Qu Connection Test Helper

/// Sends a MIDI NRPN "get" request over RTP-MIDI and waits for any response bytes.
final class QuConnectionTestService: ObservableObject {
    @Published var isTesting: Bool = false
    @Published var lastResult: Bool? = nil
    @Published var lastResponseAt: Date? = nil
    @Published var lastError: String? = nil
    @Published var lastDebugLog: String? = nil

    private let queue = DispatchQueue(label: "ExternalDevices.QuConnectionTest")
    private var timeoutWorkItem: DispatchWorkItem?
    private var tcpConnection: NWConnection?
    private var didFinish: Bool = false

    private func appendDebug(_ message: String) {
        let line = "[QuTest] \(message)"
        DispatchQueue.main.async {
            if let existing = self.lastDebugLog, !existing.isEmpty {
                self.lastDebugLog = existing + "\n" + line
            } else {
                self.lastDebugLog = line
            }
        }
        #if DEBUG
        print(line)
        #endif
    }

    func test(host: String, port: UInt16) {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            finishFailure("Missing host")
            return
        }
        guard port > 0 else {
            finishFailure("Invalid port")
            return
        }

        isTesting = true
        didFinish = false
        lastResult = nil
        lastError = nil
        lastDebugLog = nil
        appendDebug("Starting test for \(trimmedHost):\(port)")

        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil

        tcpConnection?.cancel()
        tcpConnection = nil

        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            finishFailure("Invalid port \(port)")
            return
        }

        let connection = NWConnection(host: NWEndpoint.Host(trimmedHost), port: nwPort, using: .tcp)
        tcpConnection = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            DispatchQueue.main.async {
                if self.didFinish { return }
                switch state {
                case .setup:
                    self.appendDebug("TCP setup")
                case .preparing:
                    self.appendDebug("TCP preparing")
                case .ready:
                    self.appendDebug("TCP ready")
                    self.sendGetRequest(over: connection)
                    self.startReceive(on: connection)
                case .waiting(let error):
                    self.appendDebug("TCP waiting: \(error.localizedDescription)")
                case .failed(let error):
                    self.finishFailure("TCP failed: \(error.localizedDescription)")
                case .cancelled:
                    self.appendDebug("TCP cancelled")
                @unknown default:
                    self.appendDebug("TCP state: unknown")
                }
            }
        }
        connection.start(queue: queue)

        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.didFinish { return }
            self.finishFailure("No response")
        }
        timeoutWorkItem = timeout
        queue.asyncAfter(deadline: .now() + 2.0, execute: timeout)
    }

    private func sendGetRequest(over connection: NWConnection) {
        let bytes: [UInt8] = [0xB0, 0x63, 0x00, 0xB0, 0x62, 0x00, 0xB0, 0x60, 0x7F]
        let data = Data(bytes)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if self.didFinish { return }
            if let error {
                self.finishFailure("Send failed: \(error.localizedDescription)")
            } else {
                self.appendDebug("Sent \(bytes.count) bytes")
            }
        })
    }

    private func startReceive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if self.didFinish { return }
            if let error {
                self.finishFailure("Receive failed: \(error.localizedDescription)")
                return
            }
            if let data, !data.isEmpty {
                self.appendDebug("Received \(data.count) bytes")
                self.finishSuccess()
                return
            }
            if isComplete {
                self.finishFailure("Connection closed by peer")
                return
            }
            self.startReceive(on: connection)
        }
    }

    private func finishSuccess() {
        if didFinish { return }
        didFinish = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        tcpConnection?.cancel()
        tcpConnection = nil
        appendDebug("Response received")

        DispatchQueue.main.async {
            self.isTesting = false
            self.lastResult = true
            self.lastResponseAt = Date()
            self.lastError = nil
        }
    }

    private func finishFailure(_ message: String) {
        if didFinish { return }
        didFinish = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        tcpConnection?.cancel()
        tcpConnection = nil
        appendDebug("Failure: \(message)")

        DispatchQueue.main.async {
            self.isTesting = false
            self.lastResult = false
            self.lastError = message
        }
    }
}


// MARK: - DiGiCo synced channels sheet

private struct DiGiCoSyncedChannelRow: View {
    let channel: ExternalDeviceConfig.DiGiCoDiscoveredChannel

    private var channelLabel: String {
        "#\(channel.index)"
    }

    var body: some View {
        HStack {
            Text(channelLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
            Text(channel.name)
                .font(.body)
        }
    }
}

private extension View {
    @ViewBuilder
    func conditionalNavigationSubtitle(_ subtitle: String) -> some View {
        if #available(iOS 26.0, *) {
            self.navigationSubtitle(subtitle)
        } else {
            self
        }
    }
}

private struct DiGiCoSyncedChannelsSheet: View {
    let device: ExternalDeviceConfig
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let consoleName = device.digicoOSCConsoleName {
                    Section("Console") {
                        LabeledContent("Name", value: consoleName)
                        if let session = device.digicoOSCSessionFilename {
                            LabeledContent("Session", value: session)
                        }
                        if let date = device.digicoOSCSyncedAt {
                            LabeledContent("Synced", value: date.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }

                if !device.digicoInputChannels.isEmpty {
                    Section("Input Channels (\(device.digicoInputChannels.count))") {
                        ForEach(device.digicoInputChannels) { ch in
                            HStack {
                                Text("#\(ch.channel)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 36, alignment: .trailing)
                                Text(ch.name)
                                    .font(.body)
                                if ch.stereo {
                                    Text("Stereo")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                                }
                            }
                        }
                    }
                }

                let grouped = Dictionary(grouping: device.digicoDiscoveredChannels, by: \.channelType)
                ForEach(DashboardGraph.DiGiCoChannelType.allCases.filter { $0 != .inputChannel }, id: \.self) { type in
                    if let channels = grouped[type], !channels.isEmpty {
                        let sortedChannels = channels.sorted { $0.index < $1.index }
                        Section("\(type.displayName)s (\(sortedChannels.count))") {
                            ForEach(sortedChannels) { ch in
                                DiGiCoSyncedChannelRow(channel: ch)
                            }
                        }
                    }
                }

                if device.digicoInputChannels.isEmpty && device.digicoDiscoveredChannels.isEmpty {
                    ContentUnavailableView(
                        "No synced channels",
                        systemImage: "waveform.slash",
                        description: Text("Tap \"Sync from DiGiCo\" to discover channels from the console.")
                    )
                }
            }
            .navigationTitle("Synced Channels")
            .conditionalNavigationSubtitle(device.name)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 500)
    }
}
