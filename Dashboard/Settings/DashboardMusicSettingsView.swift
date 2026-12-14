import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Settings › Music: the two ways Relay controls music, kept apart so it's clear which needs
/// what.
/// - On this Mac: the Spotify and Apple Music apps on the Mac running Relay, through Apple
///   Events. Nothing to set up beyond macOS's Automation permission; shown as status rows.
/// - Spotify account: the church's own Spotify app (its Client ID and Redirect URI), signing
///   Relay in to and out of the account, and which computer to control. Used by every tile,
///   action and trigger set to the Spotify account.
struct DashboardMusicSettingsView: View {
    @ObservedObject private var hub: MusicPlayerHub = .account

    @State private var clientID = ""
    @State private var isSignedIn = false
    @State private var isWorking = false
    @State private var message: String?
    @State private var deviceName = ""
    @State private var devices: [SpotifyAPI.Device] = []
    @State private var isLoadingDevices = false
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Music")
                        .font(.title2.bold())
                    Text("Relay controls music in two ways. Each Music Player tile, Music action and Music trigger picks one in its Player menu.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                sectionHeader("On This Mac",
                              detail: "The Spotify or Apple Music app running on this Mac, controlled the way its AppleScript commands do. Nothing to sign in to: macOS asks once whether Relay may control each app.")

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        MusicPlayerSetupStatusView(app: .spotify, label: "Spotify app")
                        Divider()
                        MusicPlayerSetupStatusView(app: .appleMusic, label: "Apple Music app")
                        ModuleSettingsFootnote("Apple Music can only be controlled on this Mac. For music playing on another computer, use a Spotify account below.")
                    }
                    .padding(4)
                }

                sectionHeader("Spotify Account on Another Computer",
                              detail: "For music playing on another computer, such as a Windows PC in the hallway. Relay signs in to that computer\u{2019}s Spotify account and controls it through Spotify Connect; nothing here or there is signed out. Needs Spotify Premium and internet.")
                    .padding(.top, 8)

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Spotify App")
                            .font(.headline)
                        ModuleSettingsTextFieldRow("Client ID", text: Binding(
                            get: { clientID },
                            set: { value in
                                clientID = value
                                ServiceCredentials.set(value, forKey: ServiceCredentials.Key.spotifyClientID)
                            }
                        ), prompt: "From your Spotify app")
                        .autocorrectionDisabled()

                        ModuleSettingsRow("Redirect URI") {
                            Text(SpotifyAccountConfiguration.redirectURI)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(1)
                            Button(copied ? "Copied" : "Copy") { copyRedirectURI() }
                                .controlSize(.small)
                        }
                        ModuleSettingsFootnote("At developer.spotify.com, create an app for the Web API, add this Redirect URI, and paste its Client ID above. The app\u{2019}s owner needs Spotify Premium. Add the music account\u{2019}s email under the app\u{2019}s User Management.")
                    }
                    .padding(4)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Account")
                            .font(.headline)
                        HStack(spacing: 8) {
                            if isSignedIn {
                                Label("Signed in", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                Spacer(minLength: 0)
                                Button("Sign Out", role: .destructive) { signOut() }
                                    .disabled(isWorking)
                            } else {
                                Text(ServiceCredentials.trimmed(clientID).isEmpty ? "Add the Client ID first." : "Not signed in.")
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                Button("Sign In to Spotify\u{2026}") { signIn() }
                                    .disabled(isWorking || ServiceCredentials.trimmed(clientID).isEmpty)
                            }
                        }
                        if let message {
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ModuleSettingsFootnote("Sign in as the account the music computer uses. Spotify asks which account to use each time.")
                    }
                    .padding(4)
                }

                if isSignedIn {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Computer")
                                .font(.headline)
                            ModuleSettingsRow("Control") {
                                Picker("Control", selection: Binding(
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
                                .frame(maxWidth: 240)
                                Button {
                                    loadDevices()
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .disabled(isLoadingDevices)
                                .help("Look for computers again")
                                .accessibilityLabel("Look for computers again")
                            }
                            MusicPlayerSetupStatusView(app: .spotifyAccount, hub: hub)
                            ModuleSettingsFootnote("A computer is listed while Spotify is open on it, signed in to this account. Every tile, action and trigger set to the Spotify account uses the computer chosen here.")
                        }
                        .padding(4)
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear(perform: load)
    }

    private func sectionHeader(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var deviceChoices: [String] {
        var seen = Set<String>()
        return devices.map(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    private func load() {
        clientID = UserDefaults.standard.string(forKey: ServiceCredentials.Key.spotifyClientID) ?? ""
        deviceName = SpotifyAccountConfiguration.deviceName
        isSignedIn = SpotifyAccountConfiguration.isSignedIn
        if isSignedIn {
            hub.startMonitoring()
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
                hub.startMonitoring()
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
        hub.refresh()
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
