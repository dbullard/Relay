//
//  YouTubeTokenRefreshTests.swift
//  RelayTests
//
//  YouTube tokens refresh once for everyone, a few minutes early, and a 401 only refreshes
//  if nobody already has. No network: the refresh is a closure.
//

import XCTest
@testable import Relay

@MainActor
final class YouTubeTokenRefreshTests: XCTestCase {
    private final class MemoryStore: YouTubeTokenStore {
        var tokens: YouTubeOAuthTokens?
        init(_ tokens: YouTubeOAuthTokens?) { self.tokens = tokens }
        func loadTokens() -> YouTubeOAuthTokens? { tokens }
        func saveTokens(_ tokens: YouTubeOAuthTokens?) { self.tokens = tokens }
        func clear() { tokens = nil }
    }

    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func tokens(_ access: String, expiresIn: TimeInterval?) -> YouTubeOAuthTokens {
        YouTubeOAuthTokens(accessToken: access, refreshToken: "R", expiresAt: expiresIn.map { now.addingTimeInterval($0) })
    }

    func testAFreshTokenIsUsedAsIs() async throws {
        var calls = 0
        let gate = YouTubeTokenRefreshGate(now: { self.now }) { _ in calls += 1; return self.tokens("new", expiresIn: 3600) }
        let token = try await gate.validAccessToken(store: MemoryStore(tokens("old", expiresIn: 3600)))
        XCTAssertEqual(token, "old")
        XCTAssertEqual(calls, 0)
    }

    func testRefreshesFiveMinutesBeforeExpiry() async throws {
        var calls = 0
        let store = MemoryStore(tokens("old", expiresIn: 4 * 60))
        let gate = YouTubeTokenRefreshGate(now: { self.now }) { _ in calls += 1; return self.tokens("new", expiresIn: 3600) }
        let token = try await gate.validAccessToken(store: store)
        XCTAssertEqual(token, "new")
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.tokens?.accessToken, "new")
    }

    func testConcurrentCallersShareOneRefresh() async throws {
        var calls = 0
        let store = MemoryStore(tokens("old", expiresIn: -10))
        let gate = YouTubeTokenRefreshGate(now: { self.now }) { _ in
            calls += 1
            try await Task.sleep(nanoseconds: 100_000_000)
            return self.tokens("new\(calls)", expiresIn: 3600)
        }
        async let a = gate.validAccessToken(store: store)
        async let b = gate.validAccessToken(store: store)
        async let c = gate.validAccessToken(store: store)
        let results = try await [a, b, c]
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(Set(results), ["new1"])
    }

    func testA401AfterSomeoneElseRefreshedReusesTheirToken() async throws {
        var calls = 0
        let store = MemoryStore(tokens("newer", expiresIn: 3600))
        let gate = YouTubeTokenRefreshGate(now: { self.now }) { _ in calls += 1; return self.tokens("x", expiresIn: 3600) }
        let token = try await gate.accessToken(replacing: "rejected", store: store)
        XCTAssertEqual(token, "newer")
        XCTAssertEqual(calls, 0)
    }

    func testA401ForTheCurrentTokenRefreshes() async throws {
        var calls = 0
        let store = MemoryStore(tokens("current", expiresIn: 3600))
        let gate = YouTubeTokenRefreshGate(now: { self.now }) { _ in calls += 1; return self.tokens("fresh", expiresIn: 3600) }
        let token = try await gate.accessToken(replacing: "current", store: store)
        XCTAssertEqual(token, "fresh")
        XCTAssertEqual(calls, 1)
    }

    func testAFailedEarlyRefreshKeepsTheStillValidToken() async throws {
        struct Down: Error {}
        let store = MemoryStore(tokens("old", expiresIn: 3 * 60))
        let gate = YouTubeTokenRefreshGate(now: { self.now }) { _ in throw Down() }
        let token = try await gate.validAccessToken(store: store)
        XCTAssertEqual(token, "old")
    }

    func testAFailedRefreshOfAnExpiredTokenThrows() async {
        struct Down: Error {}
        let gate = YouTubeTokenRefreshGate(now: { self.now }) { _ in throw Down() }
        do {
            _ = try await gate.validAccessToken(store: MemoryStore(tokens("old", expiresIn: -1)))
            XCTFail("expected an error")
        } catch {}
    }

    func testNoSavedTokensThrows() async {
        let gate = YouTubeTokenRefreshGate { _ in XCTFail("no refresh"); throw YouTubeAPIError.noSavedTokens }
        do {
            _ = try await gate.validAccessToken(store: MemoryStore(nil))
            XCTFail("expected an error")
        } catch {}
    }
}
