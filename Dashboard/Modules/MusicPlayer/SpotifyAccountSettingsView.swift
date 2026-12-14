import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Setup for the Spotify account player: the church's own Spotify app (its Client ID and
/// Redirect URI), signing Relay in and out, and which computer to control. Shown in a Music
/// Player tile's settings when the tile uses the Spotify account.
struct SpotifyAccountSettingsView: View {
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
        VStack(alignment: .leading, spacing: 10) {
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
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(copied ? "Copied" : "Copy") { copyRedirectURI() }
                    .controlSize(.small)
            }
            ModuleSettingsFootnote("At developer.spotify.com, create an app for the Web API, add this Redirect URI, and paste its Client ID above. The app\u{2019}s owner needs Spotify Premium; add the music account\u{2019}s email under User Management.")

            HStack(spacing: 8) {
                if isSignedIn {
                    Label("Signed in", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer(minLength: 0)
                    Button("Sign Out", role: .destructive) { signOut() }
                        .disabled(isWorking)
                } else {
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

            if isSignedIn {
                ModuleSettingsRow("Computer") {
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
                    Button {
                        loadDevices()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoadingDevices)
                    .help("Look for computers again")
                    .accessibilityLabel("Look for computers again")
                }
                ModuleSettingsFootnote("A computer is listed while Spotify is open on it, signed in to this account. Every Spotify account tile, action and trigger in this Relay uses the computer chosen here.")
            }
        }
        .onAppear(perform: load)
    }

    private var deviceChoices: [String] {
        var seen = Set<String>()
        return devices.map(\.name).filter { seen.insert($0.lowercased()).inserted }
    }

    private func load() {
        clientID = UserDefaults.standard.string(forKey: ServiceCredentials.Key.spotifyClientID) ?? ""
        deviceName = SpotifyAccountConfiguration.deviceName
        isSignedIn = SpotifyAccountConfiguration.isSignedIn
        if isSignedIn { loadDevices() }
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
