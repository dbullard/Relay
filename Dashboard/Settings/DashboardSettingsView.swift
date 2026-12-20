//
//  DashboardSettingsView.swift
//  Relay
//
//  Created by David Bullard on 11/17/25.
//


import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import UIKit
#endif

enum DashboardSettingsInitialSelection {
    case general
    case audio(AudioInputsConfigView.Tab)
    /// The Planning Center page (sign-in and app credentials).
    case planningCenter
    /// The External Devices page.
    case externalDevices
    /// The ProPresenter page (connection profiles).
    case proPresenter
    /// The Resolume page (connection profiles).
    case resolume
    /// The Companion page (connections).
    case companion
    /// The Linked Computers page.
    case lan
    /// The Music page (music apps on this Mac; Spotify account sign-in and computer).
    case music

    /// `userInfo` key on `.openSettingsRequested` naming the page to open.
    static let notificationPageKey = "page"
    static let planningCenterPageValue = "planningCenter"
    static let externalDevicesPageValue = "externalDevices"
    static let lanPageValue = "lan"
    static let proPresenterPageValue = "proPresenter"
    static let resolumePageValue = "resolume"
    static let companionPageValue = "companion"
    static let musicPageValue = "music"

    /// The page a `.openSettingsRequested` page value names, if it names one.
    init?(notificationPageValue value: String?) {
        switch value {
        case Self.planningCenterPageValue: self = .planningCenter
        case Self.externalDevicesPageValue: self = .externalDevices
        case Self.lanPageValue: self = .lan
        case Self.proPresenterPageValue: self = .proPresenter
        case Self.resolumePageValue: self = .resolume
        case Self.companionPageValue: self = .companion
        // "spotify" is the page's name before it became Music.
        case Self.musicPageValue, "spotify": self = .music
        default: return nil
        }
    }
}

/// High-level settings container for the Relay Dashboard.
/// The sidebar is grouped into sections; each connected system has its own page.
struct DashboardSettingsView: View {
    fileprivate enum SettingsSection: String, CaseIterable, Identifiable {
        case general = "General"
        case connections = "Connections"
        case network = "Network"
        case advanced = "Advanced"

        var id: String { rawValue }
    }

    fileprivate enum SettingsPage: String, CaseIterable, Identifiable {
        case general = "General"
        case audio = "Audio"
        case screens = "Screens"
        case planningCenter = "Planning Center"
        case proPresenter = "ProPresenter"
        case resolume = "Resolume"
        case companion = "Companion"
        case music = "Music"
        case liveStream = "Live Stream"
        case smartLights = "Smart Lights"
        case devices = "External Devices"
        case controlInputs = "MIDI, OSC & Timecode"
        case lan = "Linked Computers"
        case webBrowser = "Web Browser"
        case access = "Permissions"
        case aiAccess = "AI Access"
        case preview = "Preview Features"
        case help = "Help & Diagnostics"

        var id: String { rawValue }

        var section: SettingsSection {
            switch self {
            case .general, .audio, .screens: return .general
            case .planningCenter, .proPresenter, .resolume, .companion, .music, .liveStream, .smartLights, .devices, .controlInputs:
                return .connections
            case .lan, .webBrowser: return .network
            case .access, .aiAccess, .preview, .help: return .advanced
            }
        }

        var iconName: String {
            switch self {
            case .general: return "gearshape"
            case .audio: return "mic"
            case .screens: return "display.2"
            case .planningCenter: return "calendar"
            case .proPresenter: return "play.rectangle.on.rectangle"
            case .resolume: return "square.grid.3x3.square"
            case .companion: return "square.grid.3x2"
            case .music: return "music.note"
            case .liveStream: return "antenna.radiowaves.left.and.right"
            case .smartLights: return "lightbulb.2"
            case .devices: return "externaldrive.connected.to.line.below"
            case .controlInputs: return "pianokeys"
            case .lan: return "link"
            case .webBrowser: return "globe"
            case .access: return "hand.raised"
            case .aiAccess: return "sparkle.magnifyingglass"
            case .preview: return "testtube.2"
            case .help: return "questionmark.circle"
            }
        }

        /// Extra words the sidebar search matches, so people can find a page by
        /// the setting they're after rather than the page name.
        var searchKeywords: [String] {
            switch self {
            case .general:
                return ["appearance", "theme", "dark", "light", "glass", "grid", "overlap", "tiles",
                        "live mode", "canvas", "window", "autosave", "saving", "headshots",
                        "person images", "folder", "import", "previous relay"]
            case .audio: return ["input", "microphone", "measurement", "spl", "meter", "transcription"]
            case .screens: return ["display", "monitor", "screen", "sidecar", "ipad", "second", "external", "full screen"]
            case .planningCenter:
                return ["pco", "sign in", "account", "client id", "redirect", "credentials", "services", "plans"]
            case .proPresenter: return ["slides", "presentation", "host", "port", "profiles"]
            case .resolume: return ["resolume", "arena", "avenue", "clips", "layers", "vj"]
            case .companion: return ["companion", "bitfocus", "stream deck", "button", "atem", "variables"]
            case .music: return ["spotify", "apple music", "itunes", "music player", "hallway", "walk-in", "connect", "premium", "client id", "sign in", "automation"]
            case .liveStream: return ["youtube", "stream", "google", "client id", "credentials"]
            case .smartLights: return ["hue", "govee", "lights", "scenes"]
            case .devices:
                return ["console", "mixer", "digico", "yamaha", "qu", "allen", "wireless", "shure",
                        "sennheiser", "psm", "receiver", "external devices", "scan"]
            case .controlInputs: return ["midi", "osc", "listen port", "external control", "trigger", "timecode", "mtc", "ltc"]
            case .lan: return ["lan", "network", "pairing", "pair", "sync", "mirror", "link", "unlink",
                               "peers", "computers", "port", "share", "variables", "timecode", "automations"]
            case .webBrowser: return ["browser", "web", "view-only", "url", "link", "safari", "chrome", "viewer"]
            case .access: return ["access", "privacy", "permissions"]
            case .aiAccess: return ["claude", "mcp", "assistant", "ai", "automation history", "clear history"]
            case .preview: return ["beta", "preview", "verbose", "logging", "wireless diagnostics"]
            case .help:
                return ["logs", "export", "bug", "report", "support", "diagnostic", "reset", "debug"]
            }
        }

        var tutorialAnchorID: String {
            switch self {
            case .planningCenter: return "settings.externalConnections"
            case .devices: return "settings.externalDevices"
            case .audio: return "settings.audio"
            default: return "settings.\(id)"
            }
        }

        func matches(_ query: String) -> Bool {
            let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { return true }
            if rawValue.lowercased().contains(needle) { return true }
            return searchKeywords.contains { $0.contains(needle) }
        }

        /// Pages shown on this platform with the current feature flags.
        static var visiblePages: [SettingsPage] {
            allCases.filter { page in
                switch page {
                case .liveStream: return LiveStreamFeatureFlags.isEnabled
                case .smartLights: return SmartLightFeatureFlags.isEnabled
#if os(iOS)
                case .access, .aiAccess, .screens: return false
#endif
                default: return true
                }
            }
        }
    }

    @State private var selection: SettingsPage = .general
    @State private var initialAudioTab: AudioInputsConfigView.Tab
    @State private var searchText = ""
    @Environment(\.dismiss) private var dismiss
#if os(macOS)
    @State private var windowSize = SettingsWindowSize.load()
    @State private var hasSizedWindow = false
#endif
#if os(iOS)
    @State private var phoneNavigationPath: [SettingsPage] = []
    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
#endif

    init(initialSelection: DashboardSettingsInitialSelection = .general) {
        switch initialSelection {
        case .general:
            _selection = State(initialValue: .general)
            _initialAudioTab = State(initialValue: .measurement)
        case .audio(let tab):
            _selection = State(initialValue: .audio)
            _initialAudioTab = State(initialValue: tab)
        case .planningCenter:
            _selection = State(initialValue: .planningCenter)
            _initialAudioTab = State(initialValue: .measurement)
        case .externalDevices:
            _selection = State(initialValue: .devices)
            _initialAudioTab = State(initialValue: .measurement)
        case .lan:
            _selection = State(initialValue: .lan)
            _initialAudioTab = State(initialValue: .measurement)
        case .proPresenter:
            _selection = State(initialValue: .proPresenter)
            _initialAudioTab = State(initialValue: .measurement)
        case .resolume:
            _selection = State(initialValue: .resolume)
            _initialAudioTab = State(initialValue: .measurement)
        case .companion:
            _selection = State(initialValue: .companion)
            _initialAudioTab = State(initialValue: .measurement)
        case .music:
            _selection = State(initialValue: .music)
            _initialAudioTab = State(initialValue: .measurement)
        }
    }

    /// Visible pages that match the search, grouped by section in sidebar order.
    private var filteredSections: [(section: SettingsSection, pages: [SettingsPage])] {
        let pages = SettingsPage.visiblePages.filter { $0.matches(searchText) }
        return SettingsSection.allCases.compactMap { section in
            let inSection = pages.filter { $0.section == section }
            return inSection.isEmpty ? nil : (section, inSection)
        }
    }

    @ViewBuilder
    private func detail(for page: SettingsPage) -> some View {
        switch page {
        case .general:
            GeneralDashboardSettingsPane()
        case .audio:
            AudioInputsConfigView(initialTab: initialAudioTab, presentationStyle: .embedded)
        case .planningCenter:
            DashboardPCOSettingsView(showsCredentials: true)
        case .proPresenter:
            DashboardProPresenterSettingsView()
        case .resolume:
            DashboardResolumeSettingsView()
        case .companion:
            DashboardCompanionSettingsView()
        case .music:
            DashboardMusicSettingsView()
        case .liveStream:
            DashboardLiveStreamSettingsView(showsCredentials: true)
        case .smartLights:
            DashboardSmartLightsSettingsView()
                .padding(24)
        case .devices:
            ExternalDevicesSettingsView()
        case .lan:
            DashboardLANSettingsView()
        case .webBrowser:
            DashboardWebBrowserSettingsView()
        case .controlInputs:
            ControlInputsSettingsView()
        case .access:
            DashboardAccessSettingsView()
        case .screens:
#if os(macOS)
            DashboardScreensSettingsView()
#else
            EmptyView()
#endif
        case .aiAccess:
#if os(macOS)
            DashboardAIAccessSettingsView()
#else
            EmptyView()
#endif
        case .help:
            DashboardHelpSettingsView()
        case .preview:
            DashboardPreviewSettingsView()
        }
    }

    @ViewBuilder
    private func sidebarLabel(for page: SettingsPage) -> some View {
        HStack(spacing: 8) {
            Image(systemName: page.iconName)
                .frame(width: 18)
            Text(page.rawValue)
            Spacer(minLength: 4)
            SettingsSidebarStatus(page: page)
        }
    }

    @ViewBuilder
    private var noMatchesRow: some View {
        Text("No settings match \u{201C}\(searchText)\u{201D}.")
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    var body: some View {
#if os(macOS)
        HStack(spacing: 0) {
            // Sidebar
            VStack(spacing: 0) {
                SettingsSearchField(text: $searchText)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, 4)

                List(selection: $selection) {
                    if filteredSections.isEmpty {
                        noMatchesRow
                    }
                    ForEach(filteredSections, id: \.section) { group in
                        Section(group.section.rawValue) {
                            ForEach(group.pages) { page in
                                sidebarLabel(for: page)
                                    .tag(page)
                                    .tutorialAnchor(page.tutorialAnchorID)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            .frame(minWidth: 210, idealWidth: 230, maxWidth: 270)
            .onSubmit(of: .text) {
                // Return in the search field opens the first match.
                if let first = filteredSections.first?.pages.first { selection = first }
            }

            Divider()

            // Content area
            VStack(alignment: .leading, spacing: 0) {
                detail(for: selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                Divider()

                HStack {
                    Spacer()
                    Button("Close") {
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
                .frame(minWidth: 520, minHeight: 520)
        }
        // The sheet used to size itself to whichever page was showing, so it changed size on
        // every page switch. Now it keeps one size: it opens at the saved size, the ideal size
        // follows the window so a page switch never re-fits it, and pages scroll inside it.
        .frame(
            minWidth: SettingsWindowSize.minimum.width,
            idealWidth: windowSize.width,
            maxWidth: .infinity,
            minHeight: SettingsWindowSize.minimum.height,
            idealHeight: windowSize.height,
            maxHeight: .infinity
        )
        // Makes the sheet resizable; the default sizing gives it a fixed size.
        .presentationSizing(.fitted)
        .background(HostingWindowReader { window in
            guard let window, !hasSizedWindow else { return }
            hasSizedWindow = true
            SettingsWindowSize.apply(windowSize, to: window)
        })
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            // Before the window is sized this is the minimum the sheet opened at: don't save it.
            guard hasSizedWindow,
                  abs(newSize.width - windowSize.width) >= 1
                    || abs(newSize.height - windowSize.height) >= 1 else { return }
            windowSize = newSize
            SettingsWindowSize.save(newSize)
        }
#else
        if isIPad {
            // iPad: two-column layout
            NavigationSplitView {
                List {
                    if filteredSections.isEmpty {
                        noMatchesRow
                    }
                    ForEach(filteredSections, id: \.section) { group in
                        Section(group.section.rawValue) {
                            ForEach(group.pages) { page in
                                Button { selection = page } label: {
                                    sidebarLabel(for: page)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(
                                    selection == page
                                        ? RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.15))
                                        : nil
                                )
                                .tutorialAnchor(page.tutorialAnchorID)
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
                .searchable(text: $searchText, placement: .sidebar, prompt: "Search")
                .navigationTitle("Settings")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
            } detail: {
                detail(for: selection)
                    .navigationTitle(selection.rawValue)
                    .navigationBarTitleDisplayMode(.inline)
            }
        } else {
            // iPhone: NavigationStack
            NavigationStack(path: $phoneNavigationPath) {
                List {
                    if filteredSections.isEmpty {
                        noMatchesRow
                    }
                    ForEach(filteredSections, id: \.section) { group in
                        Section(group.section.rawValue) {
                            ForEach(group.pages) { page in
                                NavigationLink(value: page) {
                                    sidebarLabel(for: page)
                                }
                                .tutorialAnchor(page.tutorialAnchorID)
                            }
                        }
                    }
                }
                .searchable(text: $searchText, prompt: "Search")
                .navigationTitle("Settings")
                .navigationDestination(for: SettingsPage.self) { page in
                    detail(for: page)
                        .navigationTitle(page.rawValue)
                        .navigationBarTitleDisplayMode(.inline)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                            .keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
#endif
    }
}

#if os(macOS)
/// The macOS Settings sheet's size: one size for every page, remembered across launches.
enum SettingsWindowSize {
    static let widthKey = "relay.settings.windowWidth"
    static let heightKey = "relay.settings.windowHeight"
    /// Smallest size the sidebar and every page lay out in.
    static let minimum = CGSize(width: 840, height: 560)
    /// First-open size: roomy enough for the busiest pages without scrolling much.
    static let standard = CGSize(width: 960, height: 700)
    /// Space left around the sheet so it never covers the whole screen.
    static let screenMargin: CGFloat = 80

    /// The size to open at: the saved size (or the standard one), kept between the minimum
    /// and what fits on screen.
    static func resolved(saved: CGSize?, screen: CGSize?) -> CGSize {
        var size = standard
        if let saved, saved.width > 0, saved.height > 0 { size = saved }
        if let screen, screen.width > 0, screen.height > 0 {
            size.width = min(size.width, screen.width - screenMargin)
            size.height = min(size.height, screen.height - screenMargin)
        }
        size.width = max(size.width, minimum.width)
        size.height = max(size.height, minimum.height)
        return CGSize(width: size.width.rounded(), height: size.height.rounded())
    }

    static func load(defaults: UserDefaults = .standard) -> CGSize {
        let width = defaults.double(forKey: widthKey)
        let height = defaults.double(forKey: heightKey)
        let saved = width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
        return resolved(saved: saved, screen: NSScreen.main?.visibleFrame.size)
    }

    /// Resizes the sheet window to `size`, keeping its top edge and horizontal centre on the
    /// window it is attached to.
    static func apply(_ size: CGSize, to window: NSWindow) {
        let current = window.frame
        let content = window.contentRect(forFrameRect: current)
        let frameSize = CGSize(width: current.width - content.width + size.width,
                               height: current.height - content.height + size.height)
        let midX = window.sheetParent?.frame.midX ?? current.midX
        let frame = CGRect(x: (midX - frameSize.width / 2).rounded(),
                           y: current.maxY - frameSize.height,
                           width: frameSize.width, height: frameSize.height)
        window.setFrame(frame, display: true)
    }

    static func save(_ size: CGSize, defaults: UserDefaults = .standard) {
        guard size.width >= minimum.width, size.height >= minimum.height else { return }
        defaults.set(Double(size.width.rounded()), forKey: widthKey)
        defaults.set(Double(size.height.rounded()), forKey: heightKey)
    }
}

/// Search field at the top of the macOS settings sidebar.
private struct SettingsSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
#endif

/// Trailing status for a sidebar row: a dot for connections with a known state,
/// or a device count. Reads only stored state, never probes the network.
private struct SettingsSidebarStatus: View {
    let page: DashboardSettingsView.SettingsPage

    @ObservedObject private var devicesStore = ExternalDevicesStore.shared

    var body: some View {
        switch page {
        case .companion, .aiAccess, .screens:
            PreviewBadgeView(fontSize: 8, backgroundOpacity: 0.08, borderOpacity: 0.12)
                .accessibilityLabel("Preview")
        case .planningCenter:
            IntegrationStatusDot(integration: .planningCenter)
        case .liveStream:
            IntegrationStatusDot(integration: .liveStream)
        case .proPresenter:
            IntegrationStatusDot(integration: .proPresenter)
        case .lan:
            IntegrationStatusDot(integration: .lanSharing)
        case .webBrowser:
            IntegrationStatusDot(integration: .webBrowser)
        case .devices:
            let count = devicesStore.devices.count
            let needsAttention = devicesStore.devices.contains { $0.isEnabled && $0.needsNetworkAddress }
            if needsAttention {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 7, height: 7)
                    .help("A device has no IP address")
                    .accessibilityLabel("A device has no IP address")
            }
            if count > 0 {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .help(count == 1 ? "1 device" : "\(count) devices")
                    .accessibilityLabel(count == 1 ? "1 device" : "\(count) devices")
            }
        default:
            EmptyView()
        }
    }
}

/// Whether an integration is set up, from stored state only (never probes the network).
/// Shared by the Settings sidebar and the Setup Wizard's Services step.
struct IntegrationStatusDot: View {
    enum Integration {
        case planningCenter, liveStream, proPresenter, lanSharing, webBrowser
    }

    let integration: Integration
    /// Shows the state as a caption beside the dot, not only as a tooltip.
    var showsLabel = false

    @AppStorage("dashboard_pco_connected") private var pcoConnected = false
    @AppStorage("dashboard_youtube_connected") private var youTubeConnected = false
    @AppStorage("propresenter_host") private var proPresenterHost = ""
    @AppStorage("lan_sharing_enabled") private var lanSharingEnabled = true
    @AppStorage("lan_browser_view_only_enabled") private var webBrowserEnabled = false

    private var state: (isOn: Bool, on: String, off: String) {
        switch integration {
        case .planningCenter:
            return (pcoConnected, "Signed in", "Not signed in")
        case .liveStream:
            return (youTubeConnected, "Signed in", "Not signed in")
        case .proPresenter:
            return (!proPresenterHost.trimmingCharacters(in: .whitespaces).isEmpty, "Host set", "Not set up")
        case .lanSharing:
            return (lanSharingEnabled, "Sharing on", "Sharing off")
        case .webBrowser:
            return (webBrowserEnabled, "Web link on", "Web link off")
        }
    }

    var body: some View {
        let state = state
        let text = state.isOn ? state.on : state.off
        HStack(spacing: 6) {
            Circle()
                .fill(state.isOn ? Color.green : Color.secondary.opacity(0.35))
                .frame(width: 7, height: 7)
            if showsLabel {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .help(text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

struct DashboardHelpSettingsView: View {
    @State private var showCopiedToast = false
    @State private var showingReport = false
    @StateObject private var diagnostics = RelayDiagnosticsStore.shared
#if DEBUG
    @State private var isShowingFactoryResetConfirmation = false
#if os(iOS)
    @State private var isShowingFactoryResetCompleteIOS = false
#endif
#endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Help & Diagnostics")
                .font(.title2.bold())

            Text("Export logs for support and debugging. This includes connection details, LAN activity, and OSC events.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button("Export Logs…") {
                        NotificationCenter.default.post(name: .prodLinkExportLogsRequested, object: nil)
                    }

                    Button("Copy Diagnostic Summary") {
                        let summary = buildDiagnosticSummary()
                        copyToPasteboard(summary)
                        showCopiedToast = true
                    }
                }

                HStack(spacing: 12) {
                    Button("Report a Bug…") {
                        showingReport = true
                    }

                    Button("Contact Support") {
                        RelaySupportContact.openSupportEmail()
                    }

                    Button("Help Center") {
                        RelaySupportContact.openHelpCenter()
                    }
                    .dashboardLinkButtonStyle()
                }
            }
            .padding(.top, 4)

            if showCopiedToast {
                Text("Copied to clipboard.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showCopiedToast = false
                            }
                        }
                    }
            }

            Text("Logs may include connection endpoints, device names, and OSC paths. Please review before sharing.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

#if DEBUG
            debugSection
                .padding(.top, 8)
#endif

            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: $showingReport) {
            RelayBugReportSheet()
        }
    }

#if DEBUG
    /// Debug-build-only tools, kept apart from everyday settings.
    private var debugSection: some View {
        GroupBox("Debug") {
            VStack(alignment: .leading, spacing: 8) {
                Button("Reset Auto-Save Announcement") {
                    UserDefaults.standard.removeObject(forKey: "autosave_announcement_shown_v1")
                }
                .buttonStyle(.bordered)

                Divider()
                    .padding(.vertical, 4)

                Button("Factory Reset…") {
                    isShowingFactoryResetConfirmation = true
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Factory Reset?", isPresented: $isShowingFactoryResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                DebugFactoryReset.perform()
#if os(iOS)
                isShowingFactoryResetCompleteIOS = true
#endif
            }
        } message: {
            Text("Wipes all local app configuration — devices, audio inputs, connections, onboarding state, window/UI prefs, cached feeds — back to a fresh install. Your Pro license (Keychain-based) is not affected.\n\nOn macOS the app relaunches automatically.")
        }
#if os(iOS)
        .alert("Reset Complete", isPresented: $isShowingFactoryResetCompleteIOS) {
            Button("OK") {}
        } message: {
            Text("Force-quit and reopen Relay to finish applying the reset.")
        }
#endif
    }
#endif

    private func buildDiagnosticSummary() -> String {
        diagnostics.diagnosticSummary()
    }

    private func copyToPasteboard(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #else
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

private struct RelayBugReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var message = ""
    @State private var includeDiagnostics = false
    @State private var diagnosticSummary = RelayDiagnosticsStore.shared.diagnosticSummary()
    @State private var openedOnGitHub = false
    @State private var copiedDiagnostics = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Report a Bug").font(.title2.bold())
                Text("Describe what happened, what you expected, and how to reproduce it. Relay opens a prefilled GitHub issue in your browser. Nothing is sent until you submit it there, and you need a free GitHub account.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Text("Your report").font(.headline)
                TextEditor(text: $message)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Bug report description")

                Toggle("Include diagnostic summary", isOn: $includeDiagnostics)
                if includeDiagnostics {
                    Text("Review or edit the summary first. It may contain device names, connection addresses, file paths, and recent errors. GitHub issues are public.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $diagnosticSummary)
                        .font(.system(.caption, design: .monospaced))
                        .frame(minHeight: 140)
                        .accessibilityLabel("Diagnostic summary to include")
                }

                if openedOnGitHub {
                    Text(copiedDiagnostics
                         ? "Opened GitHub. The full diagnostic summary is on your clipboard; paste it into the issue."
                         : "Opened GitHub. Review the issue there and submit it.")
                        .font(.callout)
                }
                HStack {
                    Button(openedOnGitHub ? "Done" : "Cancel") { dismiss() }
                    Spacer()
                    Button("Open on GitHub") { openIssue() }
                        .buttonStyle(.borderedProminent)
                        .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding()
        }
        #if os(macOS)
        .frame(width: 520, height: 560)
        #endif
    }

    private func openIssue() {
        guard let report = GitHubIssueReport.make(
            message: message,
            diagnostics: includeDiagnostics ? diagnosticSummary : nil
        ) else { return }
        copiedDiagnostics = report.diagnosticsNeedPasting
        if report.diagnosticsNeedPasting {
            #if os(iOS)
            UIPasteboard.general.string = diagnosticSummary
            #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(diagnosticSummary, forType: .string)
            #endif
        }
        openURL(report.url)
        openedOnGitHub = true
    }
}

struct DashboardPreviewSettingsView: View {
    @StateObject private var loggingPrefs = WirelessLoggingPreferences.shared
    @AppStorage(RelayBuildConfig.previewFeaturesKey) private var previewFeaturesOn: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Preview Features")
                    .font(.title2.bold())

                GroupBox("Preview features") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Enable preview features", isOn: $previewFeaturesOn)

                        Text("Preview features are still being tested and may change. They include newer automation triggers, smart lights, extra DAW protocols, and newer device models. Restart Relay after changing this setting.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)
                }

                if RelayBuildConfig.isPreviewEnabled {
                    wirelessLoggingSection
                }
            }
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var wirelessLoggingSection: some View {
        GroupBox("Wireless Diagnostics Logging") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Verbose wireless tracing is only active when preview features are on (or in debug builds), after restarting Relay.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle("Verbose Shure logging", isOn: $loggingPrefs.shureMasterEnabled)

                if loggingPrefs.shureMasterEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(WirelessLoggingPreferences.ShureFamily.allCases) { family in
                            Toggle(family.rawValue, isOn: shureFamilyBinding(for: family))
                        }

                        Button("Reset Shure Defaults") {
                            loggingPrefs.resetShureToDefaults()
                        }
                        .font(.caption)
                    }
                    .padding(.leading, 16)
                }

                Divider()

                Toggle("Verbose Sennheiser logging", isOn: $loggingPrefs.sennheiserMasterEnabled)

                if loggingPrefs.sennheiserMasterEnabled {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(WirelessLoggingPreferences.SennheiserFamily.allCases) { family in
                            Toggle(family.rawValue, isOn: sennheiserFamilyBinding(for: family))
                        }

                        Button("Reset Sennheiser Defaults") {
                            loggingPrefs.resetSennheiserToDefaults()
                        }
                        .font(.caption)
                    }
                    .padding(.leading, 16)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func shureFamilyBinding(for family: WirelessLoggingPreferences.ShureFamily) -> Binding<Bool> {
        Binding(
            get: { loggingPrefs.isFamilyEnabled(family) },
            set: { loggingPrefs.setFamilyEnabled(family, $0) }
        )
    }

    private func sennheiserFamilyBinding(for family: WirelessLoggingPreferences.SennheiserFamily) -> Binding<Bool> {
        Binding(
            get: { loggingPrefs.isFamilyEnabled(family) },
            set: { loggingPrefs.setFamilyEnabled(family, $0) }
        )
    }

}

/// Global appearance, layout, Live Mode, saving, and headshot settings.
struct GeneralDashboardSettingsPane: View {
    @AppStorage("dashboard_personImageFolder") private var personImageFolder: String = ""
    @State private var previousImport: (entries: [String: Any], summary: PreviousRelayImporter.Summary)?
    @State private var showingPreviousImportSheet = false
    @AppStorage("dashboard_personImageFolderBookmark") private var personImageFolderBookmarkData: Data?
    @AppStorage("dashboard_gridSize") private var gridSizeSetting: Double = 20.0
    @AppStorage("gridBackgroundOpacity") private var gridBackgroundOpacity: Double = 0.35
    @AppStorage("dashboard_file_autosave_enabled") private var fileAutosaveEnabled: Bool = false
    @AppStorage("dashboard_live_mode_canvas_behavior") private var liveModeCanvasBehaviorRaw: String = LiveModeCanvasBehavior.fitToScreen.rawValue
    @AppStorage("dashboard_live_mode_window_behavior") private var liveModeWindowBehaviorRaw: String = LiveModeWindowBehavior.keepCurrentSize.rawValue
    @AppStorage(OutsideActionPolicy.storageKey) private var outsideActionPolicyRaw: String = OutsideActionPolicy.holdOutsideLiveMode.rawValue

    /// Global setting controlling whether tiles are allowed to overlap
    /// in Z-space on the dashboard.
    @AppStorage("dashboard_allowTileOverlap") private var allowTileOverlap: Bool = true

    @AppStorage("dashboard_colorSchemePreference") private var colorSchemePreferenceRaw: String = ColorSchemePreference.system.rawValue

    @AppStorage(ButtonModuleBackgroundStyle.reduceGlassKey)
    private var reduceButtonGlass: Bool = ButtonModuleBackgroundStyle.reducesGlassByDefault

    private var colorSchemePreference: Binding<ColorSchemePreference> {
        Binding(
            get: { ColorSchemePreference(rawValue: colorSchemePreferenceRaw) ?? .system },
            set: { colorSchemePreferenceRaw = $0.rawValue }
        )
    }

    private var liveModeCanvasBehavior: Binding<LiveModeCanvasBehavior> {
        Binding(
            get: { LiveModeCanvasBehavior(rawValue: liveModeCanvasBehaviorRaw) ?? .fitToScreen },
            set: { liveModeCanvasBehaviorRaw = $0.rawValue }
        )
    }

    private var outsideActionPolicy: Binding<OutsideActionPolicy> {
        Binding(
            get: { OutsideActionPolicy(rawValue: outsideActionPolicyRaw) ?? .holdOutsideLiveMode },
            set: { outsideActionPolicyRaw = $0.rawValue }
        )
    }

    private var liveModeWindowBehavior: Binding<LiveModeWindowBehavior> {
        Binding(
            get: { LiveModeWindowBehavior(rawValue: liveModeWindowBehaviorRaw) ?? .keepCurrentSize },
            set: { liveModeWindowBehaviorRaw = $0.rawValue }
        )
    }

    @State private var showingPersonFolderPicker: Bool = false


    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 12) {
                Text("General Settings")
                    .font(.title2.bold())

                Text("Configure global dashboard appearance and layout behavior.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                GroupBox("Appearance") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Choose how Relay looks.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Picker("Appearance", selection: colorSchemePreference) {
                            ForEach(ColorSchemePreference.allCases, id: \.self) { preference in
                                Text(preference.label).tag(preference)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Divider()
                            .padding(.vertical, 4)

                        Toggle(isOn: $reduceButtonGlass) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Reduce glass effects on buttons")
                                Text("Draws Button modules with a flat fill instead of Liquid Glass, which is faster on older Macs. On by default on Intel Macs. Turning on Reduce Transparency in your accessibility settings also turns glass off.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                GroupBox("Layout & Grid") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Grid")
                            .font(.headline)

                        Text("Controls snap-to-grid and background visibility.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Grid(horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                Text("Grid size")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .leading)

                                Slider(
                                    value: $gridSizeSetting,
                                    in: 8...160,
                                    onEditingChanged: { editing in
                                        // Snap to 2pt increments when the user releases the knob.
                                        if !editing {
                                            gridSizeSetting = (gridSizeSetting / 2.0).rounded() * 2.0
                                        }
                                    }
                                )
                                .frame(maxWidth: .infinity)

                                Text("\(Int(gridSizeSetting)) pt")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 50, alignment: .trailing)
                            }

                            GridRow {
                                Text("Grid opacity")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 90, alignment: .leading)

                                Slider(
                                    value: $gridBackgroundOpacity,
                                    in: 0.0...1.0,
                                    onEditingChanged: { editing in
                                        // Snap to 1% increments when the user releases the knob.
                                        if !editing {
                                            gridBackgroundOpacity = (gridBackgroundOpacity * 100.0).rounded() / 100.0
                                        }
                                    }
                                )
                                .frame(maxWidth: .infinity)

                                Text("\(Int(gridBackgroundOpacity * 100))%")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 50, alignment: .trailing)
                            }
                        }

                        Divider()
                            .padding(.vertical, 4)

                        Toggle(isOn: $allowTileOverlap) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Allow tiles to overlap")
                                Text("When off, dropping a tile on another reverts the move.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                GroupBox("Live Mode") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Configure what happens when entering Live Mode.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Grid(horizontalSpacing: 12, verticalSpacing: 10) {
                            GridRow {
                                Text("Canvas")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 104, alignment: .leading)

                                Picker("Canvas", selection: liveModeCanvasBehavior) {
                                    ForEach(LiveModeCanvasBehavior.allCases, id: \.self) { behavior in
                                        Text(behavior.label).tag(behavior)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }

#if os(macOS)
                            GridRow {
                                Text("Window")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 104, alignment: .leading)

                                Picker("Window", selection: liveModeWindowBehavior) {
                                    ForEach(LiveModeWindowBehavior.allCases, id: \.self) { behavior in
                                        Text(behavior.label).tag(behavior)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
#endif

                            GridRow(alignment: .firstTextBaseline) {
                                Text("When Not Live")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 104, alignment: .leading)

                                VStack(alignment: .leading, spacing: 4) {
                                    Picker("When Not Live", selection: outsideActionPolicy) {
                                        ForEach(OutsideActionPolicy.allCases, id: \.self) { policy in
                                            Text(policy.label).tag(policy)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.menu)
                                    Text(outsideActionPolicy.wrappedValue == .holdOutsideLiveMode
                                         ? "While Live Mode is off, automations still run, but sends to consoles, wireless, OSC, MIDI, lights and other apps wait. Fire buttons and Button tiles still send."
                                         : "Automations send to consoles, wireless, OSC, MIDI, lights and other apps whether or not Live Mode is on.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }

                GroupBox("Saving") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(isOn: $fileAutosaveEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Autosave saved dashboards")
                                Text("When enabled, changes to dashboards that already have a file location are written back automatically.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                GroupBox("Person Images Folder") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Choose a folder of headshots. Images are matched by name (e.g. \"First Last.png\").")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            Text(personImageFolder.isEmpty ? "No folder selected" : personImageFolder)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        HStack {
                            Button("Choose Folder…") {
                                choosePersonImageFolder()
                            }
#if os(iOS)
                            .fileImporter(
                                isPresented: $showingPersonFolderPicker,
                                allowedContentTypes: [.folder],
                                allowsMultipleSelection: false
                            ) { result in
                                switch result {
                                case .success(let urls):
                                    guard let url = urls.first else { return }
                                    // For iCloud Drive / provider-backed URLs, create the bookmark while coordinating
                                    // access and while the security scope is active. Otherwise `bookmarkData(...)`
                                    // can fail with "doesn't exist" even though the folder is real.
                                    let didStart = url.startAccessingSecurityScopedResource()
                                    defer {
                                        if didStart {
                                            url.stopAccessingSecurityScopedResource()
                                        }
                                    }

                                    var coordinatorError: NSError?
                                    let coordinator = NSFileCoordinator()

                                    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
                                        do {
                                            let bookmark = try coordinatedURL.bookmarkData(
                                                options: [.minimalBookmark],
                                                includingResourceValuesForKeys: nil,
                                                relativeTo: nil
                                            )
                                            personImageFolderBookmarkData = bookmark

                                            // Store a friendly label for the UI.
                                            personImageFolder = coordinatedURL.lastPathComponent
                                        } catch {
                                            print("[GeneralDashboardSettingsPane] Failed to create bookmark for person image folder (iOS):", error.localizedDescription)
                                            personImageFolderBookmarkData = nil
                                            personImageFolder = ""
                                        }
                                    }

                                    if let coordinatorError {
                                        print("[GeneralDashboardSettingsPane] Folder coordination error (iOS):", coordinatorError.localizedDescription)
                                    }
                                case .failure(let error):
                                    print("[GeneralDashboardSettingsPane] Folder pick cancelled/failed:", error.localizedDescription)
                                }
                            }
#endif

                            if !personImageFolder.isEmpty {
                                Button("Clear") {
                                    personImageFolder = ""
                                    personImageFolderBookmarkData = nil
                                }
                            }

                            Spacer()
                        }
                    }
                }

#if os(macOS)
                if let previousImport {
                    GroupBox("Previous Relay") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Settings from your earlier Relay (the version before 2.0) are available to import.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Import from Previous Relay…") { showingPreviousImportSheet = true }
                                .buttonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .sheet(isPresented: $showingPreviousImportSheet) {
                        PreviousRelayImportSheet(summary: previousImport.summary, isFirstLaunchOffer: false) {
                            showingPreviousImportSheet = false
                        }
                    }
                }
#endif


                Color.clear
                    .frame(height: 1)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(24)
        }
        .toggleStyle(.switch)
        .onAppear {
            #if os(macOS)
            previousImport = PreviousRelayImporter.availableImport()
            #endif
        }
    }

    /// Folder picker. On macOS uses NSOpenPanel; on iOS uses a Document Picker via `.fileImporter`.
    private func choosePersonImageFolder() {
#if os(macOS)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"

        if panel.runModal() == .OK, let url = panel.url {
            do {
                let bookmark = try url.bookmarkData(
                    options: [.withSecurityScope],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                personImageFolderBookmarkData = bookmark
                personImageFolder = url.path
            } catch {
                print("[GeneralDashboardSettingsPane] Failed to create bookmark for person image folder:", error.localizedDescription)
                personImageFolderBookmarkData = nil
                personImageFolder = ""
            }
        }
#else
        // iOS: present the Document Picker (handled by `.fileImporter` attached to the button).
        showingPersonFolderPicker = true
#endif
    }
}
