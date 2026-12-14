import XCTest
@testable import Relay

/// The Spotify account player against a stand-in for Spotify's Web API: tokens, errors,
/// device choice and what each command sends.
final class SpotifyAccountTests: XCTestCase {

    // MARK: Stand-ins

    /// Answers requests from a script and remembers what was asked.
    final class FakeSpotify: SpotifyHTTPTransport, @unchecked Sendable {
        struct Answer {
            var status: Int
            var body: String = ""
            var headers: [String: String] = [:]
        }

        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        /// Answers by "METHOD path"; the first of each list is used and removed, the last stays.
        private var answers: [String: [Answer]] = [:]

        var requests: [URLRequest] { lock.withLock { _requests } }

        func on(_ method: String, _ path: String, _ list: Answer...) {
            lock.withLock { answers["\(method) \(path)"] = list }
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let key = "\(request.httpMethod ?? "GET") \(request.url!.path)"
            let answer: Answer = lock.withLock {
                _requests.append(request)
                guard var list = answers[key], !list.isEmpty else { return Answer(status: 599, body: "no answer for \(key)") }
                let first = list.count > 1 ? list.removeFirst() : list[0]
                answers[key] = list
                return first
            }
            let http = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
            return (Data(answer.body.utf8), http)
        }
    }

    final class FakeTokens: SpotifyTokenSource, @unchecked Sendable {
        private let lock = NSLock()
        private var tokens: OAuthTokens?
        private var _refreshes = 0
        var refreshes: Int { lock.withLock { _refreshes } }
        /// Thrown by the next refresh instead of new tokens.
        var refreshError: Error?

        init(_ tokens: OAuthTokens?) { self.tokens = tokens }

        func storedTokens() -> OAuthTokens? { lock.withLock { tokens } }

        func refresh(_ refreshToken: String) async throws -> OAuthTokens {
            if let refreshError { throw refreshError }
            return lock.withLock {
                _refreshes += 1
                let fresh = OAuthTokens(accessToken: "fresh", refreshToken: refreshToken, expiresAt: Date().addingTimeInterval(3600))
                tokens = fresh
                return fresh
            }
        }
    }

    private let validTokens = OAuthTokens(accessToken: "old", refreshToken: "r", expiresAt: Date().addingTimeInterval(3600))

    private func makeBackend(device: String = "", tokens: FakeTokens? = nil) -> (SpotifyAccountBackend, FakeSpotify) {
        let spotify = FakeSpotify()
        let client = SpotifyWebAPIClient(transport: spotify, tokens: tokens ?? FakeTokens(validTokens))
        let backend = SpotifyAccountBackend(client: client, deviceName: { device }, isConfigured: { true })
        return (backend, spotify)
    }

    private static let devicesJSON = """
    {"devices":[
      {"id":"pc1","name":"HALLWAY-PC","type":"Computer","is_active":false,"volume_percent":40},
      {"id":"mac1","name":"FOH Mac","type":"Computer","is_active":true,"volume_percent":80}
    ]}
    """

    private static let playerJSON = """
    {"device":{"id":"pc1","name":"HALLWAY-PC","volume_percent":55},
     "is_playing":true,"progress_ms":61000,"shuffle_state":true,"repeat_state":"context",
     "item":{"uri":"spotify:track:4uLU6hMCjMI75M1A2tKUQC","name":"Song","duration_ms":200000,
       "artists":[{"name":"Band"},{"name":"Guest"}],
       "album":{"name":"Album","images":[
         {"url":"https://i.scdn.co/640","width":640},{"url":"https://i.scdn.co/300","width":300},{"url":"https://i.scdn.co/64","width":64}]}}}
    """

    // MARK: Reading the player

    func testPlayerAnswerBecomesASnapshot() throws {
        let player = try JSONDecoder().decode(SpotifyAPI.Player.self, from: Data(Self.playerJSON.utf8))
        let s = SpotifyAPI.snapshot(player: player, device: player.device, readAt: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(s.availability, .ready)
        XCTAssertEqual(s.playback, .playing)
        XCTAssertEqual(s.deviceName, "HALLWAY-PC")
        XCTAssertEqual(s.volume, 55)
        XCTAssertEqual(s.position, 61, accuracy: 0.001)
        XCTAssertTrue(s.shuffling)
        XCTAssertTrue(s.repeating)
        XCTAssertEqual(s.track?.title, "Song")
        XCTAssertEqual(s.track?.artist, "Band, Guest")
        XCTAssertEqual(s.track?.duration ?? 0, 200, accuracy: 0.001)
        // The smallest picture that's still sharp on the tile.
        XCTAssertEqual(s.track?.artworkURL?.absoluteString, "https://i.scdn.co/300")
    }

    func testChosenComputerPlayingIsRead() async {
        let (backend, spotify) = makeBackend(device: "hallway-pc")
        spotify.on("GET", "/v1/me/player", .init(status: 200, body: Self.playerJSON))
        let s = await backend.readSnapshot(previous: MusicPlayerSnapshot())
        XCTAssertEqual(s.availability, .ready)
        XCTAssertEqual(s.track?.title, "Song")
        XCTAssertEqual(spotify.requests.count, 1, "No device list needed when the chosen computer is the one playing")
    }

    func testChosenComputerOpenButIdleShowsItsVolume() async {
        let (backend, spotify) = makeBackend(device: "HALLWAY-PC")
        spotify.on("GET", "/v1/me/player", .init(status: 204))
        spotify.on("GET", "/v1/me/player/devices", .init(status: 200, body: Self.devicesJSON))
        let s = await backend.readSnapshot(previous: MusicPlayerSnapshot())
        XCTAssertEqual(s.availability, .ready)
        XCTAssertEqual(s.playback, .stopped)
        XCTAssertNil(s.track)
        XCTAssertEqual(s.volume, 40)
        XCTAssertEqual(s.deviceName, "HALLWAY-PC")
    }

    func testChosenComputerMissingIsOffline() async {
        let (backend, spotify) = makeBackend(device: "Lobby PC")
        spotify.on("GET", "/v1/me/player", .init(status: 200, body: Self.playerJSON))
        spotify.on("GET", "/v1/me/player/devices", .init(status: 200, body: Self.devicesJSON))
        let s = await backend.readSnapshot(previous: MusicPlayerSnapshot())
        XCTAssertEqual(s.availability, .deviceOffline)
        XCTAssertEqual(s.deviceName, "Lobby PC")
    }

    func testNothingPlayingWithNoChoiceIsOffline() async {
        let (backend, spotify) = makeBackend()
        spotify.on("GET", "/v1/me/player", .init(status: 204))
        let s = await backend.readSnapshot(previous: MusicPlayerSnapshot())
        XCTAssertEqual(s.availability, .deviceOffline)
    }

    func testNetworkTroubleKeepsTheLastRead() async {
        let (backend, spotify) = makeBackend()
        spotify.on("GET", "/v1/me/player", .init(status: 500))
        var previous = MusicPlayerSnapshot()
        previous.availability = .ready
        previous.deviceName = "HALLWAY-PC"
        let s = await backend.readSnapshot(previous: previous)
        XCTAssertEqual(s, previous)
    }

    func testComputerGoingAwayFiresClosed() {
        var before = MusicPlayerSnapshot()
        before.availability = .ready
        before.playback = .playing
        var after = MusicPlayerSnapshot()
        after.availability = .deviceOffline
        XCTAssertEqual(MusicPlayerEvent.transitions(from: before, to: after), [.quit])
    }

    // MARK: Sending

    func testPlaySendsToTheChosenComputer() async throws {
        let (backend, spotify) = makeBackend(device: "HALLWAY-PC")
        spotify.on("GET", "/v1/me/player/devices", .init(status: 200, body: Self.devicesJSON))
        spotify.on("PUT", "/v1/me/player/play", .init(status: 204))
        let result = await backend.send(.play)
        XCTAssertNoThrow(try result.get())
        let play = try XCTUnwrap(spotify.requests.last)
        XCTAssertEqual(play.httpMethod, "PUT")
        XCTAssertEqual(play.url?.query, "device_id=pc1")
        XCTAssertEqual(play.value(forHTTPHeaderField: "Authorization"), "Bearer old")
    }

    func testPlaylistPlaysAsAContextAndATrackOnItsOwn() async throws {
        XCTAssertEqual(SpotifyAccountBackend.playBody(uri: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M") as? [String: String],
                       ["context_uri": "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"])
        XCTAssertEqual(SpotifyAccountBackend.playBody(uri: "spotify:track:4uLU6hMCjMI75M1A2tKUQC") as? [String: [String]],
                       ["uris": ["spotify:track:4uLU6hMCjMI75M1A2tKUQC"]])
        XCTAssertNil(SpotifyAccountBackend.playBody(uri: "not a uri"))

        let (backend, spotify) = makeBackend()
        spotify.on("PUT", "/v1/me/player/play", .init(status: 204))
        _ = await backend.send(.playItem(uri: "spotify:album:1DFixLWuPkv3KT3TnV35m3"))
        let body = try XCTUnwrap(spotify.requests.last?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: String])
        XCTAssertEqual(json, ["context_uri": "spotify:album:1DFixLWuPkv3KT3TnV35m3"])
        XCTAssertNil(spotify.requests.last?.url?.query, "No computer chosen: Spotify uses the active one")
    }

    func testVolumeIsClampedAndCarriesTheComputer() async throws {
        let (backend, spotify) = makeBackend(device: "HALLWAY-PC")
        spotify.on("GET", "/v1/me/player/devices", .init(status: 200, body: Self.devicesJSON))
        spotify.on("PUT", "/v1/me/player/volume", .init(status: 204))
        _ = await backend.send(.setVolume(140))
        XCTAssertEqual(spotify.requests.last?.url?.query, "volume_percent=100&device_id=pc1")
    }

    func testSendingToAMissingComputerNamesIt() async {
        let (backend, spotify) = makeBackend(device: "Lobby PC")
        spotify.on("GET", "/v1/me/player/devices", .init(status: 200, body: Self.devicesJSON))
        let result = await backend.send(.pause)
        XCTAssertEqual(result.failure, .deviceOffline("Lobby PC"))
        XCTAssertFalse(spotify.requests.contains { $0.httpMethod == "PUT" })
    }

    func testFadesReadTheChosenComputersVolume() async {
        let (backend, spotify) = makeBackend(device: "HALLWAY-PC")
        spotify.on("GET", "/v1/me/player/devices", .init(status: 200, body: Self.devicesJSON))
        let volume = await backend.readVolume()
        XCTAssertEqual(try? volume.get(), 40)
    }

    // MARK: Tokens and errors

    func testExpiredTokenIsRefreshedOnceAndRetried() async {
        let tokens = FakeTokens(validTokens)
        let (backend, spotify) = makeBackend(tokens: tokens)
        spotify.on("POST", "/v1/me/player/next", .init(status: 401), .init(status: 204))
        let result = await backend.send(.next)
        XCTAssertNoThrow(try result.get())
        XCTAssertEqual(tokens.refreshes, 1)
        XCTAssertEqual(spotify.requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer old", "Bearer fresh"])
    }

    func testTokenAboutToRunOutIsRefreshedFirst() async {
        let tokens = FakeTokens(OAuthTokens(accessToken: "old", refreshToken: "r", expiresAt: Date().addingTimeInterval(10)))
        let (backend, spotify) = makeBackend(tokens: tokens)
        spotify.on("POST", "/v1/me/player/next", .init(status: 204))
        _ = await backend.send(.next)
        XCTAssertEqual(tokens.refreshes, 1)
        XCTAssertEqual(spotify.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer fresh")
    }

    func testSpotifyTroubleDuringRefreshKeepsTheSignIn() async {
        let tokens = FakeTokens(OAuthTokens(accessToken: "old", refreshToken: "r", expiresAt: Date().addingTimeInterval(10)))
        tokens.refreshError = SpotifyRefreshError.unavailable("Token refresh failed: 503")
        let (backend, spotify) = makeBackend(tokens: tokens)
        var previous = MusicPlayerSnapshot()
        previous.availability = .ready
        previous.deviceName = "HALLWAY-PC"
        let s = await backend.readSnapshot(previous: previous)
        XCTAssertEqual(s, previous, "a passing refresh problem keeps the last read, not Signed Out")
        XCTAssertTrue(spotify.requests.isEmpty)
        XCTAssertNotNil(tokens.storedTokens())
    }

    func testOnlyARefusedRefreshSignsOut() {
        XCTAssertTrue(SpotifyRefreshError.isRefusal(#"Token refresh failed: {"error":"invalid_grant","error_description":"Refresh token revoked"}"#))
        XCTAssertTrue(SpotifyRefreshError.isRefusal(#"Token refresh failed: {"error":"invalid_client","error_description":"Invalid client"}"#))
        XCTAssertFalse(SpotifyRefreshError.isRefusal("Token refresh failed: <html>503 Service Unavailable</html>"))
        XCTAssertEqual(SpotifyWebAPIClient.tokenFailure(SpotifyRefreshError.refused), .signedOut)
        guard case .requestFailed = SpotifyWebAPIClient.tokenFailure(SpotifyRefreshError.unavailable("503")) else {
            return XCTFail("a 503 while refreshing isn't a sign-out")
        }
    }

    func testSignedOutSendsNothing() async {
        let (backend, spotify) = makeBackend(tokens: FakeTokens(nil))
        let result = await backend.send(.play)
        XCTAssertEqual(result.failure, .signedOut)
        XCTAssertTrue(spotify.requests.isEmpty)
    }

    func testPremiumAndNoActiveDeviceAreNamed() async {
        let (backend, spotify) = makeBackend()
        spotify.on("PUT", "/v1/me/player/pause",
                   .init(status: 403, body: #"{"error":{"status":403,"message":"Player command failed: Premium required","reason":"PREMIUM_REQUIRED"}}"#),
                   .init(status: 404, body: #"{"error":{"status":404,"message":"Player command failed: No active device found","reason":"NO_ACTIVE_DEVICE"}}"#))
        let first = await backend.send(.pause)
        XCTAssertEqual(first.failure, .premiumRequired)
        let second = await backend.send(.pause)
        XCTAssertEqual(second.failure, .deviceOffline(""))
    }

    func testRateLimitHoldsRequestsBack() async {
        let (backend, spotify) = makeBackend()
        spotify.on("POST", "/v1/me/player/next", .init(status: 429, headers: ["Retry-After": "7"]))
        let first = await backend.send(.next)
        XCTAssertEqual(first.failure, .rateLimited(7))
        let second = await backend.send(.next)
        guard case .rateLimited = second.failure else { return XCTFail("Expected a rate limit, got \(String(describing: second.failure))") }
        XCTAssertEqual(spotify.requests.count, 1, "Nothing sent while Spotify asked Relay to wait")
    }

    // MARK: Saved settings and values

    func testAccountPlayerIsSavedAndUnknownPlayersFallBack() throws {
        let config = MusicActionConfig(app: .spotifyAccount, kind: .next)
        let decoded = try JSONDecoder().decode(MusicActionConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.app, .spotifyAccount)
        let unknown = try JSONDecoder().decode(MusicActionConfig.self, from: Data(#"{"app":"tidal","kind":"next"}"#.utf8))
        XCTAssertEqual(unknown.app, .spotify)
        let tile = try JSONDecoder().decode(MusicPlayerModuleModel.self, from: Data(#"{"app":"spotifyAccount"}"#.utf8))
        XCTAssertEqual(tile.app, .spotifyAccount)
    }

    func testAccountValuesHaveTheirOwnNames() {
        var s = MusicPlayerSnapshot()
        s.availability = .ready
        s.track = MusicTrack(id: "spotify:track:x", title: "Song", artist: "Band", album: "", duration: 1, artworkURL: nil)
        let values = SharedValueCatalog.musicObservations(app: .spotifyAccount, snapshot: s)
        XCTAssertEqual(values.first { $0.key == "music:spotifyAccount:title" }?.name, "spotify_account_title")
        let both = SharedValueCatalog.liveObservations(now: Date(), music: [(.spotify, s), (.spotifyAccount, s)])
        XCTAssertTrue(both.contains { $0.name == "spotify_title" })
        XCTAssertTrue(both.contains { $0.name == "spotify_account_title" })
    }

    // MARK: Playlists

    private static func playlistPage(_ names: [String], next: Bool) -> String {
        let items = names.map { name in
            #"{"uri":"spotify:playlist:\#(name)","name":"\#(name)","owner":{"display_name":"Church"},"images":[{"url":"https://i.scdn.co/\#(name)","width":300}]}"#
        }
        return #"{"items":[\#(items.joined(separator: ",")),null],"next":\#(next ? "\"more\"" : "null")}"#
    }

    func testPlaylistsAreReadPageByPageAndKept() async throws {
        let (backend, spotify) = makeBackend()
        spotify.on("GET", "/v1/me/playlists",
                   .init(status: 200, body: Self.playlistPage(["Walkin", "Background"], next: true)),
                   .init(status: 200, body: Self.playlistPage(["Christmas"], next: false)))
        let list = try await backend.listPlaylists().get()
        XCTAssertEqual(list.map(\.name), ["Walkin", "Background", "Christmas"], "Null entries are skipped")
        XCTAssertEqual(list.first?.uri, "spotify:playlist:Walkin")
        XCTAssertEqual(list.first?.ownerName, "Church")
        XCTAssertEqual(spotify.requests.count, 2)
        let offsets = spotify.requests.compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "offset" }?.value }
        XCTAssertEqual(offsets, ["0", "3"])

        _ = try await backend.listPlaylists().get()
        XCTAssertEqual(spotify.requests.count, 2, "A fresh list isn't asked for again")
        _ = try await backend.listPlaylists(fresh: true).get()
        XCTAssertEqual(spotify.requests.count, 3, "Reload asks again")
    }

    func testOldSignInWithoutPlaylistPermissionSaysSignInAgain() async {
        let (backend, spotify) = makeBackend()
        spotify.on("GET", "/v1/me/playlists", .init(status: 403, body: #"{"error":{"status":403,"message":"Insufficient client scope"}}"#))
        let result = await backend.listPlaylists()
        XCTAssertEqual(result.failure, .missingPermission)
    }

    func testSnapshotNamesThePlaylistItPlaysFromOnce() async {
        let (backend, spotify) = makeBackend()
        let playing = Self.playerJSON.replacingOccurrences(
            of: #""is_playing":true"#,
            with: #""is_playing":true,"context":{"type":"playlist","uri":"spotify:playlist:abc"}"#)
        spotify.on("GET", "/v1/me/player", .init(status: 200, body: playing))
        spotify.on("GET", "/v1/playlists/abc", .init(status: 200, body: #"{"name":"Walk-in"}"#))
        let first = await backend.readSnapshot(previous: MusicPlayerSnapshot())
        XCTAssertEqual(first.contextURI, "spotify:playlist:abc")
        XCTAssertEqual(first.contextName, "Walk-in")
        let second = await backend.readSnapshot(previous: first)
        XCTAssertEqual(second.contextName, "Walk-in")
        XCTAssertEqual(spotify.requests.filter { $0.url!.path == "/v1/playlists/abc" }.count, 1, "The name is asked for once")
        let values = SharedValueCatalog.musicObservations(app: .spotifyAccount, snapshot: second)
        XCTAssertEqual(values.first { $0.name == "spotify_account_playing_from" }?.payload, .text("Walk-in"))
    }

    func testAlbumContextIsNamedFromTheTrack() async {
        let (backend, spotify) = makeBackend()
        let playing = Self.playerJSON.replacingOccurrences(
            of: #""is_playing":true"#,
            with: #""is_playing":true,"context":{"type":"album","uri":"spotify:album:xyz"}"#)
        spotify.on("GET", "/v1/me/player", .init(status: 200, body: playing))
        let s = await backend.readSnapshot(previous: MusicPlayerSnapshot())
        XCTAssertEqual(s.contextName, "Album")
        XCTAssertEqual(spotify.requests.count, 1)
    }

    func testTileKeepsThePlaylistsMenuSetting() throws {
        let old = try JSONDecoder().decode(MusicPlayerModuleModel.self, from: Data(#"{"app":"spotifyAccount"}"#.utf8))
        XCTAssertTrue(old.showsPlaylists, "Older tiles show the menu")
        var model = MusicPlayerModuleModel(app: .spotifyAccount)
        model.showsPlaylists = false
        let decoded = try JSONDecoder().decode(MusicPlayerModuleModel.self, from: JSONEncoder().encode(model))
        XCTAssertFalse(decoded.showsPlaylists)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
