import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Settings › Music: the two ways Relay controls music, kept apart so it's clear which needs
/// what.
/// - On This Mac: the Spotify and Apple Music apps on the Mac running Relay, through Apple
///   Events. Nothing to set up beyond macOS's Automation permission: one row per app with
///   its status and the one button that moves it along.
/// - On Another Computer: Spotify through a signed-in account (Spotify Connect). The account
///   row comes first; the church's own Spotify developer app (Client ID, Redirect URI) folds
///   away once it's set, since it's done once. Apple Music has no equivalent: Apple offers
///   no way to control it on another computer.
struct DashboardMusicSettingsView: View {
    @ObservedObject private var accountHub: MusicPlayerHub = .account

    @State private var clientID = ""
    @State private var isSignedIn = false
    @State private var isWorking = false
    @State private var message: String?
    @State private var deviceName = ""
    @State private var devices: [SpotifyAPI.Device] = []
    @State private var isLoadingDevices = false
    @State private var copied = false
    /// Open when the page opens without a Client ID; folded away otherwise.
    @State private var showsDeveloperApp = false

    private var hasClientID: Bool { !ServiceCredentials.trimmed(clientID).isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Music")
                        .font(.title2.bold())
                    Text("Control a music app on this Mac, or Spotify on another computer.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                section("On This Mac",
                        footnote: "No sign-in. macOS asks once whether Relay may control each app.") {
                    MusicAppStatusRow(app: .spotify)
                    rowDivider
                    MusicAppStatusRow(app: .appleMusic)
                }

                section("On Another Computer",
                        footnote: "Through Spotify Connect: Spotify must be open on that computer, signed in to the same account. Needs Spotify Premium. Apple Music can\u{2019}t be controlled on another computer.") {
                    accountRow
                    if isSignedIn {
                        rowDivider
                        computerRow
                    }
                    rowDivider
                    developerApp
                }
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: load)
    }

    // MARK: Layout

    private func section<Content: View>(_ title: String, footnote: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            GroupBox {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .padding(.horizontal, 4)
            }
            ModuleSettingsFootnote(footnote)
                .padding(.horizontal, 4)
        }
    }

    /// Inset to line up with the row titles, so the icons read as one column.
    private var rowDivider: some View {
        Divider().padding(.leading, MusicSettingsMetrics.textInset)
    }

    // MARK: Spotify account

    private var accountRow: some View {
        MusicSettingsRow(
            icon: .symbol("person.crop.circle"),
            title: "Spotify account",
            status: isSignedIn ? "Signed in" : (hasClientID ? "Not signed in" : "Add a Client ID below first"),
            statusSymbol: isSignedIn ? "checkmark.circle.fill" : "exclamationmark.circle",
            isReady: isSignedIn,
            needsAttention: !isSignedIn && !hasClientID
        ) {
            if isSignedIn {
                Button("Sign Out") { signOut() }
                    .disabled(isWorking)
            } else {
                Button("Sign In\u{2026}") { signIn() }
                    .disabled(isWorking || !hasClientID)
                    .help("Opens Spotify\u{2019}s sign-in page. Sign in as the account the music computer uses.")
            }
        } detail: {
            if let message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var computerRow: some View {
        let status = MusicPlayerSetupStatus(app: .spotifyAccount, hub: accountHub)
        return MusicSettingsRow(
            icon: .symbol("desktopcomputer"),
            title: "Computer",
            status: status.text,
            statusSymbol: status.symbol,
            isReady: status.isReady
        ) {
            Picker("Computer", selection: Binding(
                get: { deviceName },
                set: { chooseDevice($0) }
            )) {
                Text("Whichever is playing").tag("")
                ForEach(deviceChoices, id: \.self) { name in
                    Text(name).tag(name)
                }
                if !deviceName.isEmpty && !deviceChoices.contains(deviceName) {
                    Text("\(deviceName) (not open now)").tag(deviceName)
                }
            }
            .labelsHidden()
            .fixedSize()
            Button {
                loadDevices()
                accountHub.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .frame(minWidth: 16, minHeight: 16)
            }
            .disabled(isLoadingDevices)
            .help("Look for computers again")
            .accessibilityLabel("Look for computers again")
        } detail: {
            EmptyView()
        }
    }

    // MARK: Spotify developer app

    private var developerApp: some View {
        DisclosureGroup(isExpanded: $showsDeveloperApp) {
            VStack(alignment: .leading, spacing: 10) {
                ModuleSettingsRow("Client ID") {
                    TextField("Client ID", text: Binding(
                        get: { clientID },
                        set: { value in
                            clientID = value
                            ServiceCredentials.set(value, forKey: ServiceCredentials.Key.spotifyClientID)
                        }
                    ), prompt: Text("Paste from Spotify"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .autocorrectionDisabled()
                    .frame(maxWidth: 300)
                }

                ModuleSettingsRow("Redirect URI") {
                    Text(SpotifyAccountConfiguration.redirectURI)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Button(copied ? "Copied" : "Copy") { copyRedirectURI() }
                        .contentTransition(.opacity)
                }

                VStack(alignment: .leading, spacing: 4) {
                    step(1, "At developer.spotify.com, create an app and tick Web API.")
                    step(2, "Add the Redirect URI above to the app.")
                    step(3, "Under User Management, add the music account\u{2019}s email.")
                    step(4, "Paste the app\u{2019}s Client ID above, then sign in.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.top, 8)
            .padding(.leading, MusicSettingsMetrics.textInset - 20)
        } label: {
            HStack(spacing: 8) {
                Text("Spotify developer app")
                Spacer(minLength: 8)
                Text(hasClientID ? "Client ID added" : "Needed to sign in")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .padding(.vertical, 10)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(number).")
                .monospacedDigit()
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Actions

    private var deviceChoices: [String] {
        var seen = Set<String>()
        return devices.map(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    private func load() {
        clientID = UserDefaults.standard.string(forKey: ServiceCredentials.Key.spotifyClientID) ?? ""
        deviceName = SpotifyAccountConfiguration.deviceName
        isSignedIn = SpotifyAccountConfiguration.isSignedIn
        showsDeveloperApp = !hasClientID
        if isSignedIn {
            accountHub.startMonitoring()
            loadDevices()
        }
    }

    private func signIn() {
        isWorking = true
        message = nil
        Task { @MainActor in
            defer { isWorking = false }
            do {
                try await SpotifyAccountSignIn.signIn()
                isSignedIn = SpotifyAccountConfiguration.isSignedIn
                accountHub.startMonitoring()
                loadDevices()
            } catch OAuthService.OAuthError.cancelled {
                // Closing the sign-in window isn't a problem to report.
            } catch {
                message = "Sign-in didn\u{2019}t finish: \(error.localizedDescription)"
            }
        }
    }

    private func signOut() {
        isWorking = true
        Task { @MainActor in
            await SpotifyAccountSignIn.signOut()
            isSignedIn = false
            devices = []
            isWorking = false
        }
    }

    private func loadDevices() {
        isLoadingDevices = true
        Task { @MainActor in
            defer { isLoadingDevices = false }
            switch await SpotifyAccountBackend.shared.listDevices(fresh: true) {
            case .success(let list):
                devices = list
                message = nil
            case .failure(.signedOut):
                isSignedIn = false
            case .failure(let error):
                message = error.errorDescription
            }
        }
    }

    private func chooseDevice(_ name: String) {
        deviceName = name
        SpotifyAccountConfiguration.setDeviceName(name)
        accountHub.refresh()
    }

    private func copyRedirectURI() {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(SpotifyAccountConfiguration.redirectURI, forType: .string)
        #else
        UIPasteboard.general.string = SpotifyAccountConfiguration.redirectURI
        #endif
        copied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    }
}

// MARK: - Rows

enum MusicSettingsMetrics {
    static let iconSize: CGFloat = 28
    /// Where a row's title starts, for dividers and details that line up with it.
    static let textInset: CGFloat = iconSize + 12
}

/// One player in Settings › Music: an app's own icon (or a symbol), its name with its status
/// underneath, and the one button that moves it along on the right, on the same line.
struct MusicSettingsRow<Trailing: View, Detail: View>: View {
    enum Icon {
        /// A Mac app's own icon, by bundle identifier (a symbol where it can't be found).
        case app(String, fallback: String)
        case symbol(String)
    }


    let icon: Icon
    let title: String
    let status: String
    let statusSymbol: String
    let isReady: Bool
    var needsAttention = false
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                iconView
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    statusLine
                        .font(.callout)
                        .foregroundStyle(isReady ? Color.green : (needsAttention ? Color.orange : Color.secondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    trailing()
                }
            }
            .accessibilityElement(children: .contain)
            detail()
                .padding(.leading, MusicSettingsMetrics.textInset)
        }
        .padding(.vertical, 10)
    }

    /// A symbol only where it adds something (ready, or needs the person); a plain
    /// "Not open" reads fine on its own next to the app's icon.
    @ViewBuilder private var statusLine: some View {
        if isReady || needsAttention {
            Label(status, systemImage: statusSymbol)
        } else {
            Text(status)
        }
    }

    @ViewBuilder private var iconView: some View {
        switch icon {
        case .app(let bundleID, let fallback):
            #if os(macOS)
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: MusicSettingsMetrics.iconSize, height: MusicSettingsMetrics.iconSize)
                    .accessibilityHidden(true)
            } else {
                symbolTile(fallback)
            }
            #else
            symbolTile(fallback)
            #endif
        case .symbol(let name):
            symbolTile(name)
        }
    }

    private func symbolTile(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: MusicSettingsMetrics.iconSize, height: MusicSettingsMetrics.iconSize)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A music app on this Mac, with its live status and setup button.
private struct MusicAppStatusRow: View {
    let app: MusicPlayerApp
    @ObservedObject private var hub: MusicPlayerHub

    init(app: MusicPlayerApp) {
        self.app = app
        _hub = ObservedObject(wrappedValue: .hub(for: app))
    }

    var body: some View {
        let status = MusicPlayerSetupStatus(app: app, hub: hub)
        MusicSettingsRow(
            icon: .app(app.bundleIdentifier, fallback: "music.note"),
            title: app.title,
            status: status.text,
            statusSymbol: status.symbol,
            isReady: status.isReady,
            needsAttention: status.needsAttention
        ) {
            if let button = status.buttonTitle {
                Button(button) { status.perform() }
            }
        } detail: {
            EmptyView()
        }
        .onAppear { hub.startMonitoring() }
    }
}
