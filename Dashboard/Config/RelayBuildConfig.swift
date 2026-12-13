import Foundation

struct RelayBuildConfig {
    static let privacyPolicyURL = URL(string: "https://github.com/dbullard/Relay#privacy-and-optional-services")!
    static let termsURL = URL(string: "https://github.com/dbullard/Relay/blob/main/LICENSE")!
    static let supportURL = URL(string: "https://github.com/dbullard/Relay")!

    static var apiBaseURL: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "RELAY_API_BASE_URL") as? String,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return URL(string: raw)
    }

    /// UserDefaults key for the user's "Preview features" switch (Settings › Preview Features).
    static let previewFeaturesKey = "relay_preview_features_enabled"

    /// True when experimental features are available. Everyone opts in with the Preview switch
    /// (Settings > Preview Features) and must restart Relay; debug and release builds behave the same.
    static var isPreviewEnabled: Bool {
        if let override = previewOverrideForTesting { return override }
        return UserDefaults.standard.bool(forKey: previewFeaturesKey)
    }

    /// Tests only: turns Preview on or off for this process alone, ahead of the user's switch.
    /// The switch lives in the app's defaults domain, which every copy of Relay running tests in
    /// parallel shares, so a test that set it there could have another copy's test clear it
    /// mid-test. Nil (the default) follows the switch.
    static var previewOverrideForTesting: Bool? {
        get {
            previewOverrideLock.lock()
            defer { previewOverrideLock.unlock() }
            return previewOverrideStorage
        }
        set {
            previewOverrideLock.lock()
            previewOverrideStorage = newValue
            previewOverrideLock.unlock()
        }
    }

    private static let previewOverrideLock = NSLock()
    private nonisolated(unsafe) static var previewOverrideStorage: Bool?

    static let whatsNewFeedChannel = "release"

    static var currentAppBuildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
    }

    static var isVistaIntegrationEnabled: Bool {
        true
    }
}
