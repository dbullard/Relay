//
//  ResolumeEndpoint.swift
//  Relay
//
//  Created by David Bullard on 12/17/25.
//

//
//  ResolumeConnection.swift
//  Relay
//
//  REST API connection + polling wrapper for Resolume Arena/Avenue.
//  This file is intentionally “connection only” (no Dashboard UI).
//

import Foundation
import Combine

// MARK: - Public Types

@preconcurrency public struct ResolumeEndpoint: Hashable, Codable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int = 8080) {
        self.host = host
        self.port = port
    }

    public var baseURL: URL? {
        URL(string: "http://\(host):\(port)")
    }

    public var display: String { "\(host):\(port)" }
}

public enum ResolumeConnectionState: Equatable {
    case idle
    case connecting
    case connected
    case error(String)
}

public enum ResolumeHTTPMethod: String {
    case GET, POST, PUT, PATCH, DELETE
}

/// A lightweight “snapshot” object you can use in your module view.
/// Keep this flexible—Resolume’s JSON varies by endpoint/version.
public struct ResolumeSnapshot: Equatable {
    public var lastUpdated: Date = .init()
    public var compositionName: String?
    public var rawJSONPreview: String?
}

// MARK: - Core Connection (Actor)

public actor ResolumeConnectionCore {
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        return d
    }()

    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        return e
    }()

    public init() {}

    public func requestData(
        endpoint: ResolumeEndpoint,
        path: String,
        method: ResolumeHTTPMethod = .GET,
        query: [URLQueryItem] = [],
        body: Encodable? = nil,
        timeout: TimeInterval = 4.0
    ) async throws -> Data {
        let (host, port) = await MainActor.run { (endpoint.host, endpoint.port) }
        guard let base = URL(string: "http://\(host):\(port)") else {
            throw URLError(.badURL)
        }

        // NOTE: Keep path handling simple/robust.
        // If caller passes "/api/v1/..." we should accept it.
        let cleanPath = path.hasPrefix("/") ? String(path.dropFirst()) : path

        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)
        components?.path = "/" + cleanPath
        if !query.isEmpty { components?.queryItems = query }

        guard let url = components?.url else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = method.rawValue
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let bodyData = try await MainActor.run {
                let encoder = JSONEncoder()
                return try encoder.encode(AnyEncodable(body))
            }
            req.httpBody = bodyData
        }

        let (data, response) = try await URLSession.shared.data(for: req)

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let preview = String(data: data, encoding: .utf8) ?? "<non-utf8>"
            throw ResolumeHTTPError(statusCode: http.statusCode, responsePreview: preview)
        }

        return data
    }

    public func requestJSON<T: Decodable>(
        _ type: T.Type,
        endpoint: ResolumeEndpoint,
        path: String,
        method: ResolumeHTTPMethod = .GET,
        query: [URLQueryItem] = [],
        body: Encodable? = nil
    ) async throws -> T {
        let data = try await requestData(endpoint: endpoint, path: path, method: method, query: query, body: body)
        return try decoder.decode(T.self, from: data)
    }

    public func requestJSONObject(
        endpoint: ResolumeEndpoint,
        path: String,
        method: ResolumeHTTPMethod = .GET,
        query: [URLQueryItem] = [],
        body: Encodable? = nil
    ) async throws -> Any {
        let data = try await requestData(endpoint: endpoint, path: path, method: method, query: query, body: body)
        return try JSONSerialization.jsonObject(with: data, options: [])
    }
}

public struct ResolumeHTTPError: LocalizedError {
    public let statusCode: Int
    public let responsePreview: String

    public var errorDescription: String? {
        "Resolume HTTP \(statusCode): \(responsePreview)"
    }
}


// MARK: - Profiles Store (Shared)

public typealias ResolumeConnectionProfile = ResolumeProfilesStore.Profile

/// Stores multiple Resolume connection profiles (similar to ProPresenter profiles).
/// This is intentionally kept in the connection layer so both Settings + Modules can reuse it.
@MainActor
public final class ResolumeProfilesStore: ObservableObject {
    public static let shared = ResolumeProfilesStore()

    public struct Profile: Identifiable, Hashable, Codable {
        public var id: UUID
        public var name: String
        public var endpoint: ResolumeEndpoint
        public var isEnabled: Bool

        public init(id: UUID = UUID(), name: String, endpoint: ResolumeEndpoint, isEnabled: Bool = true) {
            self.id = id
            self.name = name
            self.endpoint = endpoint
            self.isEnabled = isEnabled
        }

        /// Convenience init used by Settings “Add Profile” sheets.
        public init() {
            self.init(
                id: UUID(),
                name: "",
                endpoint: ResolumeEndpoint(host: "127.0.0.1", port: 8080),
                isEnabled: true
            )
        }

        public var displayHostPort: String { "\(host):\(port)" }

        // Convenience so Settings UI can bind to host/port directly.
        public var host: String {
            get { endpoint.host }
            set { endpoint.host = newValue }
        }

        public var port: Int {
            get { endpoint.port }
            set { endpoint.port = newValue }
        }

        // Backward-compatible decoding (older saved profiles won't have isEnabled).
        private enum CodingKeys: String, CodingKey {
            case id, name, endpoint, isEnabled
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try c.decode(UUID.self, forKey: .id)
            self.name = try c.decode(String.self, forKey: .name)
            self.endpoint = try c.decode(ResolumeEndpoint.self, forKey: .endpoint)
            self.isEnabled = (try c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
            try c.encode(endpoint, forKey: .endpoint)
            try c.encode(isEnabled, forKey: .isEnabled)
        }
    }

    @Published public var profiles: [Profile] = [] {
        didSet { save() }
    }

    /// Selected profile id for modules (Settings can change this, modules can override).
    @Published public var selectedProfileID: UUID? {
        didSet { save() }
    }

    private let storageKey = "Relay.ResolumeProfilesStore.v1"
    /// Set while `load()` assigns, so the didSet saves don't write a half-loaded state.
    private var isLoading = false

    private init() {
        load()
        // If nothing exists, create a safe placeholder (localhost:8080)
        if profiles.isEmpty {
            profiles = [Profile(name: "Localhost", endpoint: ResolumeEndpoint(host: "127.0.0.1", port: 8080), isEnabled: true)]
            selectedProfileID = profiles.first?.id
        } else if selectedProfileID == nil {
            selectedProfileID = profiles.first?.id
        }
    }

    public var selectedProfile: Profile? {
        guard let id = selectedProfileID else { return nil }
        return profiles.first(where: { $0.id == id })
    }

    public func upsert(_ profile: Profile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
    }

    public func remove(id: UUID) {
        profiles.removeAll(where: { $0.id == id })
        if selectedProfileID == id {
            selectedProfileID = profiles.first?.id
        }
    }

    fileprivate func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey) else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let decoded = try JSONDecoder().decode(Persisted.self, from: data)
            // Assign only on change: each assignment publishes and re-saves.
            if self.profiles != decoded.profiles { self.profiles = decoded.profiles }
            if self.selectedProfileID != decoded.selectedProfileID { self.selectedProfileID = decoded.selectedProfileID }
        } catch {
            // If decode fails, start fresh.
            self.profiles = []
            self.selectedProfileID = nil
        }
    }

    fileprivate func save() {
        guard !isLoading else { return }
        do {
            let persisted = Persisted(profiles: profiles, selectedProfileID: selectedProfileID)
            let data = try JSONEncoder.stableKeyOrder().encode(persisted)
            UserDefaults.standard.setIfChanged(data, forKey: storageKey)
        } catch {
            // Ignore save failures.
        }
    }

    private struct Persisted: Codable {
        var profiles: [Profile]
        var selectedProfileID: UUID?
    }

    // MARK: Dashboard files and linked computers

    /// The connections a dashboard file or a linked computer carries. Nil without any, or if
    /// they can't be read.
    static func saved(in data: Data?) -> (profiles: [Profile], selectedProfileID: UUID?)? {
        data.flatMap { try? JSONDecoder().decode(Persisted.self, from: $0) }
            .map { ($0.profiles, $0.selectedProfileID) }
    }

    static func data(profiles: [Profile], selectedProfileID: UUID?) -> Data? {
        try? JSONEncoder.stableKeyOrder().encode(Persisted(profiles: profiles, selectedProfileID: selectedProfileID))
    }

    // MARK: Public Persistence API (used by Settings UI)

    public func loadFromDisk() {
        load()
    }

    public func saveToDisk() {
        save()
    }

    // MARK: Lookup Helpers

    public func endpoint(for id: UUID?) -> ResolumeEndpoint? {
        guard let id else { return nil }
        return profiles.first(where: { $0.id == id })?.endpoint
    }

    public func profileName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return profiles.first(where: { $0.id == id })?.name
    }
}

// MARK: - Observable Wrapper (for SwiftUI / modules)

@MainActor
public final class ResolumeConnection: ObservableObject {
    public static let shared = ResolumeConnection()

    /// Shared profiles configured in Settings → Resolume.
    public let profilesStore = ResolumeProfilesStore.shared

    @Published public private(set) var state: ResolumeConnectionState = .idle
    @Published public private(set) var snapshot: ResolumeSnapshot = .init()
    /// When a poll last succeeded for the current endpoint; nil until the first one.
    @Published public private(set) var lastSuccessAt: Date?

    private let core = ResolumeConnectionCore()

    private var pollTask: Task<Void, Never>?
    private var currentEndpoint: ResolumeEndpoint?

    private init() {}

    // MARK: Logging

    public var isLoggingEnabled: Bool = true
    private func log(_ msg: String) {
        guard isLoggingEnabled else { return }
        print("[Resolume] \(msg)")
    }

    // MARK: Public API

    public func connect(endpoint: ResolumeEndpoint) {
        // Already talking to this endpoint (e.g. the tile reappeared on a tab switch):
        // keep the current state and data instead of flashing "Connecting…".
        if currentEndpoint == endpoint, state != .idle { return }
        currentEndpoint = endpoint
        state = .connecting
        lastSuccessAt = nil
        log("Connecting to \(endpoint.display)")
        // We don’t “open a socket” here—REST is stateless—so just mark idle/connected after first successful poll.
    }

    public func disconnect() {
        stopPolling()
        currentEndpoint = nil
        state = .idle
        snapshot = .init()
        lastSuccessAt = nil
        log("Disconnected")
    }

    public func startPolling(intervalSeconds: Double = 0.5, compositionPath: String = "/api/v1/composition") {
        stopPolling()

        pollTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.pollOnce(compositionPath: compositionPath)
                // Convert after multiplying: UInt64(0.5) truncates to 0, which made the default
                // 0.5 s interval a tight loop.
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, intervalSeconds) * 1_000_000_000))
            }
        }
    }

    public func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Generic “fire a control call” helper (useful for triggering clips/params).
    public func send(
        path: String,
        method: ResolumeHTTPMethod = .POST,
        query: [URLQueryItem] = [],
        body: Encodable? = nil
    ) async {
        guard let endpoint = currentEndpoint else {
            log("Send skipped (no endpoint). path=\(path)")
            return
        }

        do {
            _ = try await core.requestData(endpoint: endpoint, path: path, method: method, query: query, body: body)
            log("Send OK \(endpoint.display) \(method.rawValue) \(path)")
        } catch {
            log("Send FAILED \(endpoint.display) \(method.rawValue) \(path) err=\(error.localizedDescription)")
            state = .error(error.localizedDescription)
        }
    }

    // MARK: Poll

    private func pollOnce(compositionPath: String) async {
        guard let endpoint = currentEndpoint else { return }

        do {
            let obj = try await core.requestJSONObject(endpoint: endpoint, path: compositionPath)
            let pretty = Self.prettyJSON(obj) ?? "<json>"
            let name = Self.extractPossibleName(obj)

            snapshot = ResolumeSnapshot(
                lastUpdated: Date(),
                compositionName: name,
                rawJSONPreview: String(pretty.prefix(800))
            )
            lastSuccessAt = snapshot.lastUpdated

            if case .connected = state {
                // ok
            } else {
                state = .connected
                log("Connected ✓ \(endpoint.display)")
            }

        } catch {
            let msg = error.localizedDescription
            // Log and publish only when the failure changes, not on every retry while offline.
            if case .error(let previous) = state, previous == msg { return }
            state = .error(msg)
            log("Poll FAILED \(endpoint.display) path=\(compositionPath) err=\(msg)")
        }
    }

    // MARK: Helpers

    private static func prettyJSON(_ obj: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8)
        else { return nil }
        return str
    }

    /// Resolume’s schema can vary. We try a few common keys without crashing.
    private static func extractPossibleName(_ obj: Any) -> String? {
        guard let dict = obj as? [String: Any] else { return nil }

        // Try common candidates. Adjust as you confirm actual keys.
        let candidates: [String] = [
            "name",
            "title",
            "compositionName",
            "composition",
            "label"
        ]

        for key in candidates {
            if let s = dict[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s
            }
        }

        // Sometimes nested:
        if let comp = dict["composition"] as? [String: Any] {
            for key in candidates {
                if let s = comp[key] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return s
                }
            }
        }

        return nil
    }
}

// MARK: - AnyEncodable

@preconcurrency private struct AnyEncodable: Encodable {
    private let _encode: (Encoder) throws -> Void
    init(_ wrapped: Encodable) { self._encode = wrapped.encode }
    func encode(to encoder: Encoder) throws { try _encode(encoder) }
}

// MARK: - Effective profile (typed)

extension ResolumeProfilesStore {
    /// The profile with `id`; with no id, the first enabled profile; nil otherwise.
    static func effectiveProfile(for id: UUID?, in profiles: [Profile]) -> Profile? {
        guard let id else { return profiles.first(where: \.isEnabled) }
        return profiles.first(where: { $0.id == id })
    }

    func effectiveEndpoint(for id: UUID?) -> ResolumeEndpoint? {
        Self.effectiveProfile(for: id, in: profiles)?.endpoint
    }

    func effectiveProfileName(for id: UUID?) -> String? {
        Self.effectiveProfile(for: id, in: profiles)?.name
    }
}

// MARK: - WebSocket

/// The WebSocket the playback monitor listens on. A protocol so tests can drive it.
protocol ResolumeSocketing: AnyObject {
    func connect(url: URL, onMessage: @escaping (String) -> Void, onClose: @escaping (Error?) -> Void)
    func send(_ text: String)
    func close()
}

/// `URLSessionWebSocketTask` behind `ResolumeSocketing`. Callbacks arrive on the main actor.
final class URLSessionResolumeSocket: ResolumeSocketing {
    private let session: URLSession
    private var task: URLSessionWebSocketTask?
    private var onMessage: ((String) -> Void)?
    private var onClose: ((Error?) -> Void)?

    init(session: URLSession = .shared) {
        self.session = session
    }

    func connect(url: URL, onMessage: @escaping (String) -> Void, onClose: @escaping (Error?) -> Void) {
        close()
        self.onMessage = onMessage
        self.onClose = onClose
        let task = session.webSocketTask(with: url)
        // Resolume sends the whole composition state when a client connects.
        task.maximumMessageSize = 16 * 1024 * 1024
        self.task = task
        task.resume()
        receive(on: task)
    }

    func send(_ text: String) {
        task?.send(.string(text)) { _ in }
    }

    func close() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        onMessage = nil
        onClose = nil
    }

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor [weak self] in
                self?.handle(result, from: task)
            }
        }
    }

    private func handle(_ result: Result<URLSessionWebSocketTask.Message, Error>, from task: URLSessionWebSocketTask) {
        guard task === self.task else { return }
        switch result {
        case .success(let message):
            switch message {
            case .string(let text): onMessage?(text)
            case .data(let data): String(data: data, encoding: .utf8).map { onMessage?($0) }
            @unknown default: break
            }
            receive(on: task)
        case .failure(let error):
            let onClose = self.onClose
            self.task = nil
            onClose?(error)
        }
    }

    deinit {
        task?.cancel(with: .goingAway, reason: nil)
    }
}

// MARK: - Playback monitor

enum ResolumeStaleness: Equatable {
    case live
    /// Polls are failing; the tile keeps showing what it last saw.
    case stale(secondsAgo: Int)
    /// Nothing from Resolume for 30 s.
    case failed(String)
}

/// One Resolume tile's view of the composition. Polls the structure (layers, clips, what is
/// playing) every few seconds and follows the playing clips' positions over the WebSocket.
/// Without the socket the position is estimated from the last poll.
@MainActor
final class ResolumePlaybackMonitor: ObservableObject {
    static let staleAfterFailures = 3
    static let failAfterSeconds: TimeInterval = 30
    static let socketPublishInterval: TimeInterval = 0.1
    static let maxReconnectDelay: TimeInterval = 30

    @Published private(set) var composition: ResolumeComposition?
    @Published private(set) var lastSuccessAt: Date?
    @Published private(set) var consecutiveFailures = 0
    @Published private(set) var lastError: String?
    @Published private(set) var isSocketLive = false

    private static let runningMonitors = NSHashTable<ResolumePlaybackMonitor>.weakObjects()
    /// The monitors of every Resolume tile on screen.
    static var running: [ResolumePlaybackMonitor] { runningMonitors.allObjects }

    private(set) var subscribedParamIDs: Set<Int64> = []

    private let fetchComposition: (ResolumeEndpoint) async throws -> [String: Any]
    private let makeSocket: () -> ResolumeSocketing
    private let now: () -> Date

    private(set) var endpoint: ResolumeEndpoint?
    private var pollInterval: Double = 1.5
    private var startedAt: Date?
    private var pollTask: Task<Void, Never>?
    private var socket: ResolumeSocketing?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectDelay: TimeInterval = 1
    /// Position values from the socket, by parameter id, with when they arrived.
    private var socketSamples: [Int64: (value: Double, at: Date)] = [:]
    private var lastSocketPublish: Date = .distantPast

    init(
        fetchComposition: @escaping (ResolumeEndpoint) async throws -> [String: Any],
        makeSocket: @escaping () -> ResolumeSocketing,
        now: @escaping () -> Date = Date.init
    ) {
        self.fetchComposition = fetchComposition
        self.makeSocket = makeSocket
        self.now = now
    }

    /// Talks to Resolume over HTTP and its WebSocket.
    convenience init() {
        let core = ResolumeConnectionCore()
        self.init(
            fetchComposition: { endpoint in
                let data = try await core.requestData(endpoint: endpoint, path: "/api/v1/composition", timeout: 3)
                return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            },
            makeSocket: { URLSessionResolumeSocket() }
        )
    }

    var staleness: ResolumeStaleness {
        let current = now()
        let since = lastSuccessAt ?? startedAt ?? current
        if current.timeIntervalSince(since) > Self.failAfterSeconds {
            return .failed(lastError ?? "No answer from Resolume.")
        }
        if consecutiveFailures >= Self.staleAfterFailures {
            return .stale(secondsAgo: Int(current.timeIntervalSince(since)))
        }
        return .live
    }

    /// Starts polling `endpoint`. Calling it again with the same endpoint and interval does nothing.
    func start(endpoint: ResolumeEndpoint, pollInterval: Double) {
        if endpoint == self.endpoint, pollInterval == self.pollInterval, pollTask != nil { return }
        if endpoint != self.endpoint { prepare(endpoint: endpoint) }
        self.pollInterval = pollInterval
        startPolling()
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        socket?.close()
        socket = nil
        endpoint = nil
        Self.runningMonitors.remove(self)
        startedAt = nil
        subscribedParamIDs = []
        socketSamples = [:]
        isSocketLive = false
    }

    /// Polls now and reopens the socket if it is down.
    func retryNow() {
        guard let endpoint else { return }
        if !isSocketLive {
            reconnectDelay = 1
            openSocket(to: endpoint)
        }
        startPolling()
    }

    /// Points the monitor at `endpoint` and opens the socket, without the poll loop. `start`
    /// uses it; tests call it and then `pollOnce()` themselves.
    func prepare(endpoint: ResolumeEndpoint) {
        stop()
        self.endpoint = endpoint
        Self.runningMonitors.add(self)
        startedAt = now()
        composition = nil
        lastSuccessAt = nil
        consecutiveFailures = 0
        lastError = nil
        reconnectDelay = 1
        openSocket(to: endpoint)
    }

    func pollOnce() async {
        guard let endpoint else { return }
        do {
            let json = try await fetchComposition(endpoint)
            guard endpoint == self.endpoint else { return }
            let parsed = ResolumeComposition.parse(json)
            composition = parsed
            lastSuccessAt = now()
            consecutiveFailures = 0
            lastError = nil
            updateSubscriptions(for: parsed)
        } catch {
            guard endpoint == self.endpoint, !(error is CancellationError) else { return }
            consecutiveFailures += 1
            lastError = error.localizedDescription
        }
    }

    /// Message types that carry a parameter's value: changes, and the reply to a subscribe.
    static let parameterMessageTypes: Set<String> = ["parameter_update", "parameter_subscribed"]
    /// Parameter messages are a few hundred bytes. Resolume also pushes the whole composition
    /// over the socket when it changes; that is left to the poll rather than parsed here.
    static let maxParameterMessageBytes = 4096

    func handleSocketMessage(_ text: String) {
        isSocketLive = true
        reconnectDelay = 1
        guard text.utf8.count <= Self.maxParameterMessageBytes, text.contains("parameter_"),
              let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let type = object["type"] as? String, Self.parameterMessageTypes.contains(type),
              let id = (object["id"] as? NSNumber)?.int64Value,
              let value = (object["value"] as? NSNumber)?.doubleValue,
              subscribedParamIDs.contains(id) else { return }
        let current = now()
        socketSamples[id] = (value, current)
        if current.timeIntervalSince(lastSocketPublish) >= Self.socketPublishInterval {
            lastSocketPublish = current
            objectWillChange.send()
        }
    }

    /// The clip's position now: from the newest sample (socket or poll), advanced since it was taken.
    func positionMs(for clip: ResolumeClipSlot) -> Double? {
        let current = now()
        if let id = clip.positionParamID, let sample = socketSamples[id],
           sample.at >= (lastSuccessAt ?? .distantPast) {
            var fromSocket = clip
            fromSocket.positionMs = sample.value
            return fromSocket.estimatedPositionMs(sinceSample: current.timeIntervalSince(sample.at))
        }
        guard let lastSuccessAt else { return clip.positionMs }
        return clip.estimatedPositionMs(sinceSample: current.timeIntervalSince(lastSuccessAt))
    }

    // MARK: Private

    private func startPolling() {
        pollTask?.cancel()
        let interval = pollInterval
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollOnce()
                try? await Task.sleep(nanoseconds: UInt64(max(0.25, interval) * 1_000_000_000))
            }
        }
    }

    private func openSocket(to endpoint: ResolumeEndpoint) {
        socket?.close()
        subscribedParamIDs = []
        socketSamples = [:]
        isSocketLive = false
        guard let url = URL(string: "ws://\(endpoint.host):\(endpoint.port)/api/v1") else { return }
        let socket = makeSocket()
        self.socket = socket
        socket.connect(
            url: url,
            onMessage: { [weak self, weak socket] text in
                guard let self, let socket, socket === self.socket else { return }
                self.handleSocketMessage(text)
            },
            onClose: { [weak self, weak socket] _ in
                guard let self, let socket, socket === self.socket else { return }
                self.socketClosed()
            }
        )
        if let composition { updateSubscriptions(for: composition) }
    }

    private func socketClosed() {
        socket = nil
        subscribedParamIDs = []
        socketSamples = [:]
        isSocketLive = false
        guard let endpoint else { return }
        let delay = reconnectDelay
        reconnectDelay = min(reconnectDelay * 2, Self.maxReconnectDelay)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, endpoint == self.endpoint, self.socket == nil else { return }
            self.openSocket(to: endpoint)
        }
    }

    private func updateSubscriptions(for composition: ResolumeComposition) {
        guard let socket else { return }
        let wanted = Set(composition.layers.compactMap { $0.currentClip?.positionParamID })
        for id in subscribedParamIDs.subtracting(wanted).sorted() {
            socket.send(Self.message(action: "unsubscribe", paramID: id))
            socketSamples[id] = nil
        }
        for id in wanted.subtracting(subscribedParamIDs).sorted() {
            socket.send(Self.message(action: "subscribe", paramID: id))
        }
        subscribedParamIDs = wanted
    }

    private static func message(action: String, paramID: Int64) -> String {
        #"{"action":"\#(action)","parameter":"/parameter/by-id/\#(paramID)"}"#
    }
}

// MARK: - Shared monitors

/// One `ResolumePlaybackMonitor` per Resolume address and poll interval, shared by every tile
/// view showing it (the main window and screens), so showing a tile twice polls once. The
/// monitor starts with its first view and stops with its last.
@MainActor
final class ResolumePlaybackMonitorPool {
    static let shared = ResolumePlaybackMonitorPool()

    private struct Key: Hashable {
        var endpoint: ResolumeEndpoint
        var interval: Double
    }

    private let makeMonitor: @MainActor () -> ResolumePlaybackMonitor
    private var entries: [Key: (monitor: ResolumePlaybackMonitor, holders: Int)] = [:]

    init(makeMonitor: (@MainActor () -> ResolumePlaybackMonitor)? = nil) {
        self.makeMonitor = makeMonitor ?? { ResolumePlaybackMonitor() }
    }

    func acquire(endpoint: ResolumeEndpoint, pollInterval: Double) -> ResolumePlaybackMonitor {
        let key = Key(endpoint: endpoint, interval: pollInterval)
        if let entry = entries[key] {
            entries[key] = (entry.monitor, entry.holders + 1)
            return entry.monitor
        }
        let monitor = makeMonitor()
        entries[key] = (monitor, 1)
        monitor.start(endpoint: endpoint, pollInterval: pollInterval)
        return monitor
    }

    func release(_ monitor: ResolumePlaybackMonitor) {
        guard let key = entries.first(where: { $0.value.monitor === monitor })?.key,
              let entry = entries[key] else { return }
        if entry.holders > 1 {
            entries[key] = (monitor, entry.holders - 1)
        } else {
            entries[key] = nil
            monitor.stop()
        }
    }
}

/// A tile view's hold on a shared monitor. Republishes the monitor's changes so the view can
/// observe the lease as it would the monitor.
@MainActor
final class ResolumeMonitorLease: ObservableObject {
    private let pool: ResolumePlaybackMonitorPool
    private var held: ResolumePlaybackMonitor?
    private var key: (endpoint: ResolumeEndpoint, interval: Double)?
    private var forwarding: AnyCancellable?
    /// Stands in before the first acquire and after release; never started.
    private lazy var idle = ResolumePlaybackMonitor()

    init(pool: ResolumePlaybackMonitorPool? = nil) {
        self.pool = pool ?? .shared
    }

    var monitor: ResolumePlaybackMonitor { held ?? idle }

    func acquire(endpoint: ResolumeEndpoint, pollInterval: Double) {
        if let key, key.endpoint == endpoint, key.interval == pollInterval, held != nil { return }
        release()
        let monitor = pool.acquire(endpoint: endpoint, pollInterval: pollInterval)
        held = monitor
        key = (endpoint, pollInterval)
        forwarding = monitor.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        objectWillChange.send()
    }

    func release() {
        guard let monitor = held else { return }
        forwarding = nil
        held = nil
        key = nil
        pool.release(monitor)
        objectWillChange.send()
    }
}
