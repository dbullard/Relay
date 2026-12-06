import XCTest
@testable import Relay

final class PCOOAuthErrorTests: XCTestCase {
    func testCancelledOAuthErrorHasFriendlyDescription() {
        let error = OAuthService.OAuthError.cancelled
        XCTAssertEqual(error.errorDescription, "Sign-in canceled.")
        XCTAssertFalse(error.localizedDescription.contains("OAuthError error 1"))
    }

    func testMissingCodeOAuthErrorHasFriendlyDescription() {
        let error = OAuthService.OAuthError.missingCode
        XCTAssertEqual(error.errorDescription, "Planning Center did not return an authorization code.")
    }

    /// Points at the Settings page that has the fields, not at developer docs.
    func testNotConfiguredOAuthErrorPointsToTheSettingsPage() {
        let message = OAuthService.OAuthError.notConfigured.errorDescription ?? ""
        XCTAssertTrue(message.contains("Settings > Planning Center"))
        XCTAssertTrue(message.contains("App Registration"))
        XCTAssertFalse(message.contains("docs/"))
    }

    func testMissingYouTubeClientIDPointsToTheSettingsPage() {
        let message = YouTubeConfigurationError.missingClientID("YOUTUBE_OAUTH_CLIENT_ID_MACOS").errorDescription ?? ""
        XCTAssertTrue(message.contains("Settings > Live Stream"))
        XCTAssertTrue(message.contains("App Registration"))
        XCTAssertFalse(message.contains("xcconfig"))
    }

    func testStartLoginWithoutClientIDThrowsNotConfigured() async {
        let service = OAuthService(clientID: "", tokenStore: KeychainTokenStore())
        do {
            try await service.startLogin()
            XCTFail("Expected notConfigured")
        } catch let error as OAuthService.OAuthError {
            XCTAssertEqual(error, .notConfigured)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

final class ServiceCredentialsTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        TestDefaults.make("ServiceCredentialsTests", in: self)
    }

    func test_enteredValueWinsAndIsTrimmed() {
        let defaults = makeDefaults()
        ServiceCredentials.set("  abc123  ", forKey: "k", defaults: defaults)
        XCTAssertEqual(ServiceCredentials.resolved(defaultsKey: "k", plistKeys: ["MISSING"], defaults: defaults), "abc123")
    }

    func test_emptyOrUnsetFallsBackToBlank() {
        let defaults = makeDefaults()
        XCTAssertEqual(ServiceCredentials.resolved(defaultsKey: "k", plistKeys: ["MISSING"], defaults: defaults), "")
        ServiceCredentials.set("x", forKey: "k", defaults: defaults)
        ServiceCredentials.set("   ", forKey: "k", defaults: defaults)
        XCTAssertNil(defaults.string(forKey: "k"))
    }
}
