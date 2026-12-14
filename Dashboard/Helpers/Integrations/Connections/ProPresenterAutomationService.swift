import Foundation

enum ProPresenterAutomationError: LocalizedError {
    case invalidTriggerPath

    var errorDescription: String? {
        switch self {
        case .invalidTriggerPath:
            return "Invalid ProPresenter trigger path."
        }
    }
}

/// A ProPresenter layer the API can clear (`GET /v1/clear/layer/{layer}`).
enum ProPresenterClearLayer: String, CaseIterable, Identifiable {
    case slide, media, audio, props, messages, announcements
    case videoInput = "video_input"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slide: return "Slide"
        case .media: return "Media"
        case .audio: return "Audio"
        case .props: return "Props"
        case .messages: return "Messages"
        case .announcements: return "Announcements"
        case .videoInput: return "Video Input"
        }
    }
}

enum ProPresenterTimerOperation: String, CaseIterable, Identifiable {
    case start, stop, reset

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// What a ProPresenter action node does, read from and written to its saved config. The
/// config keeps the request path (plus method and body where needed), so older dashboards
/// still read and a Relay that predates a command still sends its saved path.
enum ProPresenterControlCommand: Equatable {
    case slideNext, slidePrevious
    case mediaNext, mediaPrevious
    case audioNext, audioPrevious
    /// 0-based, as the API numbers cues and items.
    case activePresentationCue(index: Int)
    case activePlaylistItem(index: Int)
    case clearAllLayers
    case clearLayer(ProPresenterClearLayer)
    case clearGroup(id: String)
    case macro(id: String)
    case look(id: String)
    case timer(id: String, ProPresenterTimerOperation)
    case allTimers(ProPresenterTimerOperation)
    case showMessage(id: String)
    case hideMessage(id: String)
    case showStageMessage(text: String)
    case hideStageMessage

    /// Saved as the path of "Clear all layers": not a ProPresenter route; Relay sends one
    /// clear per layer instead.
    static let clearAllLayersPath = "relay:clear-all-layers"

    struct Request: Equatable {
        var path: String
        var method: String
        /// JSON body: a string (stage message) or an empty token list (messages).
        var body: Body?

        enum Body: Equatable { case string(String), emptyArray }
    }

    enum Failure: LocalizedError, Equatable {
        case missingTarget(String)

        var errorDescription: String? {
            switch self {
            case .missingTarget(let what): return "Choose \(what) in the node\u{2019}s settings."
            }
        }
    }

    // MARK: Reading a saved config

    init?(config: DashboardGraph.ProPresenterTriggerActionConfig) {
        let path = config.triggerPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let method = (config.method ?? "GET").uppercased()
        if path == Self.clearAllLayersPath { self = .clearAllLayers; return }
        let normalized = path.hasPrefix("/") ? path : "/" + path
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard parts.first == "v1" else { return nil }
        let p = Array(parts.dropFirst())
        func id(_ index: Int) -> String { p[index] }

        switch p.count {
        case 2 where p == ["trigger", "next"]: self = .slideNext
        case 2 where p == ["trigger", "previous"]: self = .slidePrevious
        case 2 where p == ["stage", "message"]:
            if method == "DELETE" { self = .hideStageMessage } else { self = .showStageMessage(text: config.bodyText ?? "") }
        case 2 where p[0] == "timers":
            guard let op = ProPresenterTimerOperation(rawValue: p[1]) else { return nil }
            self = .allTimers(op)
        case 3 where p[0] == "trigger" && p[2] == "next" && p[1] == "media": self = .mediaNext
        case 3 where p[0] == "trigger" && p[2] == "previous" && p[1] == "media": self = .mediaPrevious
        case 3 where p[0] == "trigger" && p[2] == "next" && p[1] == "audio": self = .audioNext
        case 3 where p[0] == "trigger" && p[2] == "previous" && p[1] == "audio": self = .audioPrevious
        case 3 where p[0] == "clear" && p[1] == "layer":
            guard let layer = ProPresenterClearLayer(rawValue: p[2]) else { return nil }
            self = .clearLayer(layer)
        case 3 where p[0] == "macro" && p[2] == "trigger": self = .macro(id: id(1))
        case 3 where p[0] == "look" && p[2] == "trigger": self = .look(id: id(1))
        case 3 where p[0] == "message" && p[2] == "trigger": self = .showMessage(id: id(1))
        case 3 where p[0] == "message" && p[2] == "clear": self = .hideMessage(id: id(1))
        case 3 where p[0] == "timer":
            guard let op = ProPresenterTimerOperation(rawValue: p[2]) else { return nil }
            self = .timer(id: id(1), op)
        case 4 where p[0] == "clear" && p[1] == "group" && p[3] == "trigger": self = .clearGroup(id: id(2))
        case 4 where p[0] == "presentation" && p[1] == "active" && p[3] == "trigger":
            guard let index = Int(p[2]) else { return nil }
            self = .activePresentationCue(index: index)
        case 5 where p[0] == "playlist" && p[1] == "active" && p[2] == "presentation" && p[4] == "trigger":
            guard let index = Int(p[3]) else { return nil }
            self = .activePlaylistItem(index: index)
        default:
            return nil
        }
    }

    // MARK: Writing a config

    /// The config for this command, keeping `base`'s profile and id.
    func config(from base: DashboardGraph.ProPresenterTriggerActionConfig, targetName: String? = nil) -> DashboardGraph.ProPresenterTriggerActionConfig {
        var config = base
        config.triggerPath = savedPath
        let request = try? self.request()
        config.method = (request?.method ?? "GET") == "GET" ? nil : request?.method
        if case .showStageMessage(let text) = self { config.bodyText = text } else { config.bodyText = nil }
        config.targetName = targetName
        return config
    }

    private var savedPath: String {
        switch self {
        case .clearAllLayers: return Self.clearAllLayersPath
        default: return (try? request().path) ?? Self.pathIgnoringMissingTarget(self)
        }
    }

    /// The path even when no item is chosen yet, so a half-set-up node still reads back as
    /// the same kind of command.
    private static func pathIgnoringMissingTarget(_ command: Self) -> String {
        switch command {
        case .clearGroup: return "/v1/clear/group//trigger"
        case .macro: return "/v1/macro//trigger"
        case .look: return "/v1/look//trigger"
        case .timer(_, let op): return "/v1/timer//\(op.rawValue)"
        case .showMessage: return "/v1/message//trigger"
        case .hideMessage: return "/v1/message//clear"
        default: return ""
        }
    }

    // MARK: Sending

    /// The requests that carry out this command: one, or one per layer for "Clear all".
    func requests() throws -> [Request] {
        if case .clearAllLayers = self {
            return ProPresenterClearLayer.allCases.map { Request(path: "/v1/clear/layer/\($0.rawValue)", method: "GET") }
        }
        return [try request()]
    }

    func request() throws -> Request {
        func target(_ id: String, _ what: String) throws -> String {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw Failure.missingTarget(what) }
            // Not escaped here: the HTTP client escapes the path when it builds the URL.
            return trimmed
        }
        switch self {
        case .slideNext: return Request(path: "/v1/trigger/next", method: "GET")
        case .slidePrevious: return Request(path: "/v1/trigger/previous", method: "GET")
        case .mediaNext: return Request(path: "/v1/trigger/media/next", method: "GET")
        case .mediaPrevious: return Request(path: "/v1/trigger/media/previous", method: "GET")
        case .audioNext: return Request(path: "/v1/trigger/audio/next", method: "GET")
        case .audioPrevious: return Request(path: "/v1/trigger/audio/previous", method: "GET")
        case .activePresentationCue(let index):
            return Request(path: "/v1/presentation/active/\(max(0, index))/trigger", method: "GET")
        case .activePlaylistItem(let index):
            return Request(path: "/v1/playlist/active/presentation/\(max(0, index))/trigger", method: "GET")
        case .clearAllLayers: return Request(path: "/v1/clear/layer/slide", method: "GET")
        case .clearLayer(let layer): return Request(path: "/v1/clear/layer/\(layer.rawValue)", method: "GET")
        case .clearGroup(let id): return Request(path: "/v1/clear/group/\(try target(id, "a clear group"))/trigger", method: "GET")
        case .macro(let id): return Request(path: "/v1/macro/\(try target(id, "a macro"))/trigger", method: "GET")
        case .look(let id): return Request(path: "/v1/look/\(try target(id, "a look"))/trigger", method: "GET")
        case .timer(let id, let op): return Request(path: "/v1/timer/\(try target(id, "a timer"))/\(op.rawValue)", method: "GET")
        case .allTimers(let op): return Request(path: "/v1/timers/\(op.rawValue)", method: "GET")
        case .showMessage(let id):
            return Request(path: "/v1/message/\(try target(id, "a message"))/trigger", method: "POST", body: .emptyArray)
        case .hideMessage(let id): return Request(path: "/v1/message/\(try target(id, "a message"))/clear", method: "GET")
        case .showStageMessage(let text): return Request(path: "/v1/stage/message", method: "PUT", body: .string(text))
        case .hideStageMessage: return Request(path: "/v1/stage/message", method: "DELETE")
        }
    }
}

/// One entry of a ProPresenter list (macros, looks, timers, messages, clear groups): each
/// carries `id: { uuid, name, index }`.
struct ProPresenterNamedItem: Decodable, Hashable, Identifiable {
    let uuid: String
    let name: String

    var id: String { uuid }

    private struct Identity: Decodable {
        let uuid: String
        let name: String?
    }

    private enum CodingKeys: String, CodingKey { case id }

    init(uuid: String, name: String) {
        self.uuid = uuid
        self.name = name
    }

    init(from decoder: Decoder) throws {
        let identity = try decoder.container(keyedBy: CodingKeys.self).decode(Identity.self, forKey: .id)
        uuid = identity.uuid
        name = identity.name?.isEmpty == false ? identity.name! : identity.uuid
    }

    /// One list entry, or nil when it can't be read (so one odd entry doesn't lose the list).
    struct Lenient: Decodable {
        let item: ProPresenterNamedItem?
        init(from decoder: Decoder) throws { item = try? ProPresenterNamedItem(from: decoder) }
    }

    /// Reads a list, skipping entries it can't read.
    static func list(from data: Data) -> [ProPresenterNamedItem] {
        ((try? JSONDecoder().decode([Lenient].self, from: data)) ?? []).compactMap(\.item)
    }
}

struct ProPresenterAutomationService {
    /// Carries out a ProPresenter action node's command.
    static func send(_ config: DashboardGraph.ProPresenterTriggerActionConfig) async throws {
        guard let command = ProPresenterControlCommand(config: config) else {
            // A path this Relay doesn't model (from a newer Relay, or typed by hand): send it as saved.
            try await sendTrigger(profileId: config.profileId, triggerPath: config.triggerPath)
            return
        }
        let requests = try command.requests()
        let options = ProPresenterRequestOptions(allowTCPFallback: false, preferTCP: false, timeout: 2.0)
        let connection = ProPresenterConnection(profileID: config.profileId, options: options)
        if requests.count == 1, let only = requests.first {
            try await perform(only, on: connection)
            return
        }
        // Clear all: every layer at once. An older ProPresenter without one of the layers
        // still clears the rest, so this fails only when none cleared.
        let errors = await withTaskGroup(of: Error?.self) { group in
            for request in requests {
                group.addTask {
                    do { try await perform(request, on: connection); return nil } catch { return error }
                }
            }
            var collected: [Error] = []
            for await error in group { if let error { collected.append(error) } }
            return collected
        }
        if errors.count == requests.count, let first = errors.first { throw first }
    }

    private static func perform(_ request: ProPresenterControlCommand.Request, on connection: ProPresenterConnection) async throws {
        switch request.body {
        case .string(let text)?:
            try await connection.requestVoid(request.path, method: request.method, body: text)
        case .emptyArray?:
            try await connection.requestVoid(request.path, method: request.method, body: [String]())
        case nil:
            try await connection.requestVoid(request.path, method: request.method)
        }
    }

    /// Reads a list (`/v1/macros`, `/v1/looks`, `/v1/timers`, `/v1/messages`, `/v1/clear/groups`).
    static func fetchList(_ path: String, profileId: UUID?) async throws -> [ProPresenterNamedItem] {
        let options = ProPresenterRequestOptions(allowTCPFallback: false, preferTCP: false, timeout: 3.0)
        let connection = ProPresenterConnection(profileID: profileId, options: options)
        let entries: [ProPresenterNamedItem.Lenient] = try await connection.request(path, method: "GET")
        return entries.compactMap(\.item)
    }

    static func sendTrigger(profileId: UUID?, triggerPath: String) async throws {
        let path = normalizeTriggerPath(triggerPath)
        guard !path.isEmpty else { throw ProPresenterAutomationError.invalidTriggerPath }

        let options = ProPresenterRequestOptions(allowTCPFallback: false, preferTCP: false, timeout: 2.0)
        let connection = ProPresenterConnection(profileID: profileId, options: options)
        try await connection.requestVoid(path, method: "GET")
    }

    private static func normalizeTriggerPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }
}
