import Foundation

// MARK: - Spotify account: settings and sign-in
//
// Spotify on another computer (a Windows PC playing hallway music, say) is reached through
// Spotify Connect: every Spotify app signed in to an account shows up as a device of that
// account, and the Web API's Player endpoints control it. Relay signs in to that account
// with the church's own Spotify developer app (Spotify's terms don't allow a client ID
// shipped in Relay), the same bring-your-own pattern as Planning Center. Signing Relay in
// signs no computer out: it's a permission grant, not a Spotify login on this Mac.
//
// Spotify only accepts Player commands for Premium accounts, and the developer app's owner
// needs Premium too.

nonisolated enum SpotifyAccountConfiguration {
    /// Register this exact Redirect URI on the Spotify developer app.
    static let redirectURI = "app.relay.spotify://callback"
    /// Playback, plus reading the account's playlists for the pickers. A sign-in made before
    /// the playlist permissions were added gets `.missingPermission` from the playlist calls.
    static let scope = "user-read-playback-state user-modify-playback-state user-read-currently-playing playlist-read-private playlist-read-collaborative"
    /// The device to control, by its Spotify name ("HALLWAY-PC"). Empty: whichever device
    /// is playing.
    static let deviceNameKey = "relay_spotify_device_name"

    static let provider = OAuthProvider(
        authURL: URL(string: "https://accounts.spotify.com/authorize")!,
        tokenURL: URL(string: "https://accounts.spotify.com/api/token")!,
        redirectURI: redirectURI,
        scope: scope
    )

    static var clientID: String {
        ServiceCredentials.resolved(defaultsKey: ServiceCredentials.Key.spotifyClientID, plistKeys: ["SPOTIFY_OAUTH_CLIENT_ID"])
    }

    static var deviceName: String {
        ServiceCredentials.trimmed(UserDefaults.standard.string(forKey: deviceNameKey))
    }

    static func setDeviceName(_ name: String) {
        ServiceCredentials.set(name, forKey: deviceNameKey)
    }

    static func makeTokenStore() -> TokenStore {
        KeychainTokenStore(service: "app.relay.spotify.oauth", account: "spotify")
    }

    static var isSignedIn: Bool {
        !clientID.isEmpty && makeTokenStore().loadTokens() != nil
    }
}

/// Signing Relay in to and out of the Spotify account.
@MainActor
enum SpotifyAccountSignIn {
    enum Failure: LocalizedError {
        case noClientID

        var errorDescription: String? {
            "Paste the Client ID of your Spotify developer app first."
        }
    }

    /// Opens Spotify's sign-in page in a private browser session, so it asks which account
    /// to use instead of reusing whoever is signed in to Spotify in the browser.
    static func signIn() async throws {
        let clientID = SpotifyAccountConfiguration.clientID
        guard !clientID.isEmpty else { throw Failure.noClientID }
        let oauth = OAuthService(clientID: clientID, tokenStore: SpotifyAccountConfiguration.makeTokenStore(),
                                 provider: SpotifyAccountConfiguration.provider)
        try await oauth.startLogin(forceReauthenticate: true, clearStoredTokens: true)
        await SpotifyAccountBackend.shared.forgetCachedState()
        MusicPlayerHub.account.clearPlaylists()
        MusicPlayerHub.account.refresh()
        MusicPlayerHub.account.loadPlaylists(force: true)
    }

    static func signOut() async {
        SpotifyAccountConfiguration.makeTokenStore().clear()
        await SpotifyAccountBackend.shared.forgetCachedState()
        MusicPlayerHub.account.clearPlaylists()
        MusicPlayerHub.account.refresh()
    }
}

// MARK: - Web API client

/// Sends one request and returns the answer, so tests can stand in for Spotify.
protocol SpotifyHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionSpotifyTransport: SpotifyHTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// Where the access token comes from: the Keychain, refreshed through Spotify when it runs out.
protocol SpotifyTokenSource: Sendable {
    func storedTokens() -> OAuthTokens?
    /// Trades the refresh token for new tokens and saves them.
    func refresh(_ refreshToken: String) async throws -> OAuthTokens
}

struct KeychainSpotifyTokenSource: SpotifyTokenSource {
    func storedTokens() -> OAuthTokens? {
        guard !SpotifyAccountConfiguration.clientID.isEmpty else { return nil }
        return SpotifyAccountConfiguration.makeTokenStore().loadTokens()
    }

    func refresh(_ refreshToken: String) async throws -> OAuthTokens {
        let store = SpotifyAccountConfiguration.makeTokenStore()
        let oauth = OAuthService(clientID: SpotifyAccountConfiguration.clientID, tokenStore: store,
                                 provider: SpotifyAccountConfiguration.provider)
        do {
            let tokens = try await oauth.refreshTokens(refreshToken: refreshToken)
            store.saveTokens(tokens)
            return tokens
        } catch let error as URLError {
            throw error
        } catch {
            guard SpotifyRefreshError.isRefusal(error.localizedDescription) else {
                // Spotify had trouble (a 5xx, a garbled answer): keep the sign-in and try
                // again on the next request, rather than signing the church out mid-service.
                throw SpotifyRefreshError.unavailable(error.localizedDescription)
            }
            // Spotify refused the refresh token (access removed, or the app changed):
            // the sign-in is gone, so settings shouldn't still say "Signed in".
            store.clear()
            throw SpotifyRefreshError.refused
        }
    }
}

/// Why a token refresh didn't work. Only a refusal ends the sign-in.
nonisolated enum SpotifyRefreshError: Error, Equatable {
    /// Spotify no longer accepts the refresh token or the app (`invalid_grant`, `invalid_client`).
    case refused
    /// Spotify couldn't answer properly just now; the stored sign-in is still good.
    case unavailable(String)

    /// Whether Spotify's token answer says the sign-in itself is gone.
    static func isRefusal(_ text: String) -> Bool {
        text.contains("invalid_grant") || text.contains("invalid_client")
    }
}

/// Calls Spotify's Web API with the signed-in account's token. Refreshes the token once when
/// Spotify says it ran out, and stops sending while Spotify asks Relay to wait.
actor SpotifyWebAPIClient {
    struct Response {
        var status: Int
        var data: Data
    }

    static let baseURL = URL(string: "https://api.spotify.com/v1")!

    private let transport: SpotifyHTTPTransport
    private let tokens: SpotifyTokenSource
    private let now: @Sendable () -> Date
    private var refreshTask: Task<OAuthTokens, Error>?
    /// While set and in the future, requests fail at once with `.rateLimited`.
    private(set) var blockedUntil: Date?

    init(transport: SpotifyHTTPTransport = URLSessionSpotifyTransport(),
         tokens: SpotifyTokenSource = KeychainSpotifyTokenSource(),
         now: @escaping @Sendable () -> Date = Date.init) {
        self.transport = transport
        self.tokens = tokens
        self.now = now
    }

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], json: [String: Any]? = nil) async -> Result<Response, MusicPlayerError> {
        if let blockedUntil, blockedUntil > now() {
            return .failure(.rateLimited(Int(blockedUntil.timeIntervalSince(now()).rounded(.up))))
        }
        var token: String
        do {
            guard let current = try await accessToken(forceRefresh: false) else { return .failure(.signedOut) }
            token = current
        } catch {
            return .failure(Self.tokenFailure(error))
        }

        var components = URLComponents(url: Self.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 8)
        request.httpMethod = method
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        } else if method != "GET" {
            // Spotify wants a length on bodiless PUTs and POSTs.
            request.httpBody = Data()
        }

        for attempt in 0..<2 {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let data: Data
            let http: HTTPURLResponse
            do {
                (data, http) = try await transport.send(request)
            } catch {
                return .failure(.requestFailed("Couldn\u{2019}t reach Spotify: \(error.localizedDescription)"))
            }
            if http.statusCode == 401 && attempt == 0 {
                do {
                    guard let fresh = try await accessToken(forceRefresh: true) else { return .failure(.signedOut) }
                    token = fresh
                    continue
                } catch {
                    return .failure(Self.tokenFailure(error))
                }
            }
            return classify(status: http.statusCode, data: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        }
        return .failure(.signedOut)
    }

    private func classify(status: Int, data: Data, retryAfter: String?) -> Result<Response, MusicPlayerError> {
        switch status {
        case 200..<300:
            return .success(Response(status: status, data: data))
        case 401:
            return .failure(.signedOut)
        case 429:
            let seconds = max(1, Int(retryAfter ?? "") ?? 5)
            blockedUntil = now().addingTimeInterval(TimeInterval(seconds))
            return .failure(.rateLimited(seconds))
        default:
            let error = Self.apiError(data)
            if status == 403 && (error.reason == "PREMIUM_REQUIRED" || error.message.localizedCaseInsensitiveContains("premium")) {
                return .failure(.premiumRequired)
            }
            if status == 403 && error.message.localizedCaseInsensitiveContains("scope") {
                return .failure(.missingPermission)
            }
            if status == 404 && (error.reason == "NO_ACTIVE_DEVICE" || error.message.localizedCaseInsensitiveContains("active device")) {
                return .failure(.deviceOffline(""))
            }
            let text = error.message.isEmpty ? "Spotify answered \(status)." : "Spotify: \(error.message)"
            return .failure(.requestFailed(text))
        }
    }

    /// The access token, refreshed when it's about to run out (or `forceRefresh`). Nil when
    /// signed out. Only one refresh runs at a time, since Spotify may replace the refresh token.
    private func accessToken(forceRefresh: Bool) async throws -> String? {
        if let refreshTask { return try await refreshTask.value.accessToken }
        guard let stored = tokens.storedTokens() else { return nil }
        if !forceRefresh, let expiresAt = stored.expiresAt, expiresAt > now().addingTimeInterval(30) {
            return stored.accessToken
        }
        guard let refreshToken = stored.refreshToken else {
            return forceRefresh ? nil : stored.accessToken
        }
        let source = tokens
        let task = Task { try await source.refresh(refreshToken) }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value.accessToken
    }

    /// A refresh that can't reach Spotify, or that Spotify fumbles, is a passing problem; only
    /// one Spotify refuses means the sign-in is gone.
    static func tokenFailure(_ error: Error) -> MusicPlayerError {
        if error is URLError { return .requestFailed("Couldn\u{2019}t reach Spotify: \(error.localizedDescription)") }
        if case SpotifyRefreshError.unavailable = error {
            return .requestFailed("Spotify couldn\u{2019}t renew the sign-in just now. Relay will try again.")
        }
        return .signedOut
    }

    private static func apiError(_ data: Data) -> (message: String, reason: String) {
        struct Body: Decodable {
            struct Inner: Decodable { var message: String?; var reason: String? }
            var error: Inner?
        }
        let inner = (try? JSONDecoder().decode(Body.self, from: data))?.error
        return (inner?.message ?? "", inner?.reason ?? "")
    }

    func forgetRateLimit() {
        blockedUntil = nil
    }
}

// MARK: - Web API shapes

/// The parts of Spotify's player answers Relay reads.
nonisolated enum SpotifyAPI {
    nonisolated struct Device: Decodable, Equatable, Identifiable {
        var id: String?
        var name: String
        var type: String?
        var is_active: Bool?
        var is_restricted: Bool?
        var volume_percent: Int?
    }

    nonisolated struct Devices: Decodable {
        var devices: [Device]
    }

    nonisolated struct Image: Decodable { var url: String; var width: Int? }
    nonisolated struct Album: Decodable { var name: String; var images: [Image]? }
    nonisolated struct Show: Decodable { var name: String; var images: [Image]? }

    nonisolated struct Item: Decodable {
        var uri: String?
        var name: String
        var duration_ms: Double?
        var artists: [Named]?
        var album: Album?
        /// Podcast episodes have a show instead of an album and artists.
        var show: Show?
        var images: [Image]?
    }

    nonisolated struct Context: Decodable {
        var uri: String?
        var type: String?
    }

    nonisolated struct Player: Decodable {
        var device: Device?
        var is_playing: Bool?
        var progress_ms: Double?
        var shuffle_state: Bool?
        var repeat_state: String?
        var item: Item?
        var context: Context?
    }

    nonisolated struct Owner: Decodable { var display_name: String? }

    nonisolated struct PlaylistSummary: Decodable {
        var uri: String
        var name: String
        var owner: Owner?
        var images: [Image]?
    }

    /// One page of `GET /me/playlists`. Spotify can send null entries.
    nonisolated struct PlaylistPage: Decodable {
        var items: [PlaylistSummary?]
        var next: String?
    }

    nonisolated struct Named: Decodable { var name: String }

    static func playlist(_ summary: PlaylistSummary) -> MusicPlaylist {
        let images = summary.images ?? []
        let small = images.filter { ($0.width ?? 0) >= 60 }.min { ($0.width ?? 0) < ($1.width ?? 0) } ?? images.last
        return MusicPlaylist(uri: summary.uri, name: summary.name, ownerName: summary.owner?.display_name ?? "",
                             imageURL: small.flatMap { URL(string: $0.url) })
    }

    /// A snapshot of `player`, or of a device that isn't playing.
    static func snapshot(player: Player?, device: Device?, readAt: Date) -> MusicPlayerSnapshot {
        var next = MusicPlayerSnapshot()
        next.availability = .ready
        next.readAt = readAt
        next.deviceName = device?.name ?? player?.device?.name
        next.volume = device?.volume_percent ?? player?.device?.volume_percent
        guard let player else { return next }
        next.playback = player.is_playing == true ? .playing : (player.item == nil ? .stopped : .paused)
        next.position = (player.progress_ms ?? 0) / 1000
        next.shuffling = player.shuffle_state ?? false
        next.repeating = (player.repeat_state ?? "off") != "off"
        next.contextURI = player.context?.uri
        if let item = player.item {
            let images = item.album?.images ?? item.images ?? item.show?.images ?? []
            // The smallest picture that's still sharp on the tile.
            let artwork = images.filter { ($0.width ?? 0) >= 120 }.min { ($0.width ?? 0) < ($1.width ?? 0) } ?? images.first
            next.track = MusicTrack(
                id: item.uri ?? "",
                title: item.name,
                artist: item.artists?.map(\.name).joined(separator: ", ") ?? item.show?.name ?? "",
                album: item.album?.name ?? item.show?.name ?? "",
                duration: (item.duration_ms ?? 0) / 1000,
                artworkURL: artwork.flatMap { URL(string: $0.url) }
            )
        }
        return next
    }

    /// The device with this name, ignoring case and spaces at the ends.
    static func device(named name: String, in devices: [Device]) -> Device? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return devices.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(wanted) == .orderedSame }
    }

    static func sameDevice(_ a: Device?, _ b: Device?) -> Bool {
        guard let a, let b else { return false }
        if let ida = a.id, let idb = b.id { return ida == idb }
        return a.name.caseInsensitiveCompare(b.name) == .orderedSame
    }
}

// MARK: - Backend

/// Spotify on a device of the signed-in account, through the Web API. Reads every 5 s while
/// watched, since Spotify doesn't publish its request limits; fades step every half second.
actor SpotifyAccountBackend: MusicPlayerBackend {
    static let shared = SpotifyAccountBackend()

    nonisolated let pollInterval: TimeInterval = 5
    nonisolated let fadeStepInterval: Double = 0.5
    /// How long a device list is trusted before asking again.
    static let deviceListLifetime: TimeInterval = 15

    private let client: SpotifyWebAPIClient
    private let deviceName: @Sendable () -> String
    private let isConfigured: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private var devices: [SpotifyAPI.Device] = []
    private var devicesReadAt: Date = .distantPast
    private var playlists: [MusicPlaylist] = []
    private var playlistsReadAt: Date = .distantPast
    /// Names of what tracks played from, by URI. "" when Spotify wouldn't say, so Relay
    /// doesn't ask again every read.
    private var contextNames: [String: String] = [:]
    /// How long the playlist list is trusted before asking again.
    static let playlistListLifetime: TimeInterval = 120
    /// The most playlists read (4 pages of 50).
    static let playlistLimit = 200

    init(client: SpotifyWebAPIClient = SpotifyWebAPIClient(),
         deviceName: @escaping @Sendable () -> String = { SpotifyAccountConfiguration.deviceName },
         isConfigured: @escaping @Sendable () -> Bool = { SpotifyAccountConfiguration.isSignedIn },
         now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client
        self.deviceName = deviceName
        self.isConfigured = isConfigured
        self.now = now
    }

    nonisolated func shouldPoll(_ snapshot: MusicPlayerSnapshot) -> Bool {
        snapshot.availability != .signedOut && snapshot.availability != .unsupported
    }

    nonisolated func immediateProblem(_ snapshot: MusicPlayerSnapshot) -> MusicPlayerError? {
        snapshot.availability == .signedOut && !isConfigured() ? .signedOut : nil
    }

    func readinessProblem() async -> MusicPlayerError? {
        isConfigured() ? nil : .signedOut
    }

    func forgetCachedState() async {
        devices = []
        devicesReadAt = .distantPast
        playlists = []
        playlistsReadAt = .distantPast
        contextNames = [:]
        await client.forgetRateLimit()
    }

    /// The account's devices, from Spotify when the list is old or `fresh`.
    func listDevices(fresh: Bool = false) async -> Result<[SpotifyAPI.Device], MusicPlayerError> {
        if !fresh, now().timeIntervalSince(devicesReadAt) < Self.deviceListLifetime {
            return .success(devices)
        }
        switch await client.request("GET", "me/player/devices") {
        case .failure(let error):
            return .failure(error)
        case .success(let response):
            let list = (try? JSONDecoder().decode(SpotifyAPI.Devices.self, from: response.data))?.devices ?? []
            devices = list
            devicesReadAt = now()
            return .success(list)
        }
    }

    /// The account's playlists (its own and those it follows), from Spotify when the list is
    /// old or `fresh`.
    func listPlaylists(fresh: Bool = false) async -> Result<[MusicPlaylist], MusicPlayerError> {
        if !fresh, now().timeIntervalSince(playlistsReadAt) < Self.playlistListLifetime {
            return .success(playlists)
        }
        var list: [MusicPlaylist] = []
        var offset = 0
        while offset < Self.playlistLimit {
            let query = [URLQueryItem(name: "limit", value: "50"), URLQueryItem(name: "offset", value: String(offset))]
            switch await client.request("GET", "me/playlists", query: query) {
            case .failure(let error):
                return .failure(error)
            case .success(let response):
                guard let page = try? JSONDecoder().decode(SpotifyAPI.PlaylistPage.self, from: response.data) else {
                    return .failure(.requestFailed("Spotify sent a playlist list Relay couldn\u{2019}t read."))
                }
                list.append(contentsOf: page.items.compactMap { $0.map(SpotifyAPI.playlist) })
                guard page.next != nil, !page.items.isEmpty else { offset = Self.playlistLimit; break }
                offset += page.items.count
            }
        }
        playlists = list
        playlistsReadAt = now()
        for playlist in list { contextNames[playlist.uri] = playlist.name }
        return .success(list)
    }

    /// The snapshot with the name of what it's playing from: a playlist (from the list, or
    /// asked once), an album (the track's), or an artist (asked once).
    private func naming(_ snapshot: MusicPlayerSnapshot) async -> MusicPlayerSnapshot {
        guard let uri = snapshot.contextURI else { return snapshot }
        var named = snapshot
        if let known = contextNames[uri] {
            named.contextName = known.isEmpty ? nil : known
            return named
        }
        let parts = uri.split(separator: ":")
        guard parts.count == 3, parts[0] == "spotify" else { return snapshot }
        let kind = String(parts[1]), id = String(parts[2])
        let name: String
        switch kind {
        case "album":
            name = snapshot.track?.album ?? ""
        case "playlist", "artist":
            let path = kind == "playlist" ? "playlists/\(id)" : "artists/\(id)"
            let query = kind == "playlist" ? [URLQueryItem(name: "fields", value: "name")] : []
            switch await client.request("GET", path, query: query) {
            case .success(let response):
                name = (try? JSONDecoder().decode(SpotifyAPI.Named.self, from: response.data))?.name ?? ""
            case .failure(.rateLimited), .failure(.requestFailed):
                // Try again on a later read.
                return snapshot
            case .failure:
                name = ""
            }
        default:
            name = ""
        }
        contextNames[uri] = name
        named.contextName = name.isEmpty ? nil : name
        return named
    }

    // MARK: Reading

    func readSnapshot(previous: MusicPlayerSnapshot) async -> MusicPlayerSnapshot {
        guard isConfigured() else { return Self.state(.signedOut) }
        let target = deviceName()

        let player: SpotifyAPI.Player?
        switch await client.request("GET", "me/player", query: [URLQueryItem(name: "additional_types", value: "episode")]) {
        case .failure(.signedOut):
            return Self.state(.signedOut)
        case .failure:
            // Rate limits and network trouble: keep showing the last read.
            return previous
        case .success(let response):
            // 204: nothing is playing on any device.
            player = response.status == 204 || response.data.isEmpty
                ? nil
                : try? JSONDecoder().decode(SpotifyAPI.Player.self, from: response.data)
        }

        if target.isEmpty {
            // Whichever device Spotify is using.
            guard let player, player.device != nil else { return Self.state(.deviceOffline) }
            return await naming(SpotifyAPI.snapshot(player: player, device: player.device, readAt: now()))
        }
        if let playing = player?.device, playing.name.caseInsensitiveCompare(target) == .orderedSame {
            return await naming(SpotifyAPI.snapshot(player: player, device: playing, readAt: now()))
        }
        // The chosen device isn't the one playing: is it there at all?
        switch await listDevices() {
        case .failure(.signedOut):
            return Self.state(.signedOut)
        case .failure:
            return previous
        case .success(let list):
            guard let device = SpotifyAPI.device(named: target, in: list) else {
                var offline = Self.state(.deviceOffline)
                offline.deviceName = target
                return offline
            }
            return SpotifyAPI.snapshot(player: nil, device: device, readAt: now())
        }
    }

    func readVolume() async -> Result<Int, MusicPlayerError> {
        let target = deviceName()
        if target.isEmpty {
            switch await client.request("GET", "me/player") {
            case .failure(let error): return .failure(error)
            case .success(let response):
                let player = response.data.isEmpty ? nil : try? JSONDecoder().decode(SpotifyAPI.Player.self, from: response.data)
                guard let volume = player?.device?.volume_percent else { return .failure(.deviceOffline("")) }
                return .success(volume)
            }
        }
        switch await listDevices(fresh: true) {
        case .failure(let error): return .failure(error)
        case .success(let list):
            guard let device = SpotifyAPI.device(named: target, in: list) else { return .failure(.deviceOffline(target)) }
            guard let volume = device.volume_percent else {
                return .failure(.requestFailed("Spotify on \(device.name) doesn\u{2019}t take volume changes."))
            }
            return .success(volume)
        }
    }

    // MARK: Sending

    func send(_ command: MusicPlayerCommand) async -> Result<Void, MusicPlayerError> {
        let deviceQuery: [URLQueryItem]
        switch await targetDeviceID() {
        case .failure(let error): return .failure(error)
        case .success(let id): deviceQuery = id.map { [URLQueryItem(name: "device_id", value: $0)] } ?? []
        }

        let result: Result<SpotifyWebAPIClient.Response, MusicPlayerError>
        switch command {
        case .play:
            result = await client.request("PUT", "me/player/play", query: deviceQuery)
        case .pause:
            result = await client.request("PUT", "me/player/pause", query: deviceQuery)
        case .toggle:
            let playing: Bool
            switch await isPlayingOnTarget() {
            case .failure(let error): return .failure(error)
            case .success(let value): playing = value
            }
            result = await client.request("PUT", playing ? "me/player/pause" : "me/player/play", query: deviceQuery)
        case .next:
            result = await client.request("POST", "me/player/next", query: deviceQuery)
        case .previous:
            result = await client.request("POST", "me/player/previous", query: deviceQuery)
        case .playItem(let uri):
            guard let body = Self.playBody(uri: uri) else { return .failure(.badItem) }
            result = await client.request("PUT", "me/player/play", query: deviceQuery, json: body)
        case .setVolume(let volume):
            result = await client.request("PUT", "me/player/volume",
                                          query: [URLQueryItem(name: "volume_percent", value: String(min(max(volume, 0), 100)))] + deviceQuery)
        case .setShuffle(let on):
            result = await client.request("PUT", "me/player/shuffle", query: [URLQueryItem(name: "state", value: on ? "true" : "false")] + deviceQuery)
        case .setRepeat(let on):
            result = await client.request("PUT", "me/player/repeat", query: [URLQueryItem(name: "state", value: on ? "context" : "off")] + deviceQuery)
        case .seek(let seconds):
            let ms = Int((seconds.isFinite ? max(0, seconds) : 0) * 1000)
            result = await client.request("PUT", "me/player/seek", query: [URLQueryItem(name: "position_ms", value: String(ms))] + deviceQuery)
        case .fade, .fadeIn:
            return .failure(.badItem)
        }
        switch result {
        case .success: return .success(())
        case .failure(.deviceOffline):
            // Spotify's own "no active device": name the one Relay was asked to use.
            return .failure(.deviceOffline(deviceName()))
        case .failure(let error): return .failure(error)
        }
    }

    /// A track or episode plays on its own; an album, playlist, artist or show plays as a list.
    static func playBody(uri: String) -> [String: Any]? {
        guard SpotifyURI.normalize(uri) == uri, let kind = SpotifyURI.kindName(uri) else { return nil }
        return kind == "track" || kind == "episode" ? ["uris": [uri]] : ["context_uri": uri]
    }

    /// The chosen device's id, nil to use whichever device is active, or why it can't be used.
    private func targetDeviceID() async -> Result<String?, MusicPlayerError> {
        let target = deviceName()
        guard !target.isEmpty else { return .success(nil) }
        if case .success(let list) = await listDevices(), let id = SpotifyAPI.device(named: target, in: list)?.id {
            return .success(id)
        }
        switch await listDevices(fresh: true) {
        case .failure(let error): return .failure(error)
        case .success(let list):
            guard let device = SpotifyAPI.device(named: target, in: list), let id = device.id else {
                return .failure(.deviceOffline(target))
            }
            return .success(id)
        }
    }

    private func isPlayingOnTarget() async -> Result<Bool, MusicPlayerError> {
        switch await client.request("GET", "me/player") {
        case .failure(let error): return .failure(error)
        case .success(let response):
            guard !response.data.isEmpty,
                  let player = try? JSONDecoder().decode(SpotifyAPI.Player.self, from: response.data) else { return .success(false) }
            let target = deviceName()
            let onTarget = target.isEmpty || (player.device?.name.caseInsensitiveCompare(target) == .orderedSame)
            return .success(onTarget && player.is_playing == true)
        }
    }

    private static func state(_ availability: MusicPlayerSnapshot.Availability) -> MusicPlayerSnapshot {
        var next = MusicPlayerSnapshot()
        next.availability = availability
        return next
    }
}
