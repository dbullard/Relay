//
//  AIAccessController.swift
//  Relay
//
//  AI Access: its switches, and how a question from an AI app gets its answer.
//

import AppKit
import Combine
import Foundation

/// One question, for the list in Settings. Kept in memory, without the answer.
nonisolated struct AIAccessActivity: Identifiable, Equatable, Sendable {
    let id: UUID
    let at: Date
    /// What the AI app calls itself.
    let client: String
    let tool: String
    /// What it asked about: the words it searched for, or a tab's or trigger's name.
    let subject: String?
    /// The size of the answer.
    let bytes: Int
    /// "answered", or what went wrong.
    let outcome: String
}

@MainActor
final class AIAccessController: ObservableObject {
    static let shared = AIAccessController()

    /// These stay on this Mac. They're not part of a dashboard file, so opening someone else's
    /// can't turn them on.
    enum Key {
        static let isOn = "ai_access_enabled"
        static let people = "ai_access_show_people"
        static let addresses = "ai_access_show_addresses"
        static let text = "ai_access_show_text"
    }

    static let mostActivity = 200
    static let perMinute = 120, perMinuteInLiveMode = 30

    @Published var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: Key.isOn)
            isOn ? open() : close()
        }
    }
    @Published var policy: AIAccessPolicy {
        didSet {
            defaults.set(policy.showsPeople, forKey: Key.people)
            defaults.set(policy.showsAddresses, forKey: Key.addresses)
            defaults.set(policy.showsText, forKey: Key.text)
        }
    }
    /// Newest first.
    @Published private(set) var activity: [AIAccessActivity] = []
    /// Why AI apps can't connect even though it's on.
    @Published private(set) var problem: String?

    private let defaults: UserDefaults
    /// Nil where the socket must never be opened.
    private let socketURL: URL?
    private let source: any AIFactsSource
    private let history: AutomationHistory?
    private let clock: () -> Date
    private let isLive: () -> Bool
    private var server: AIAccessServer?
    private var asked: [Date] = []
    private var retry: AnyCancellable?

    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""

    /// Nil in unit tests and tutorial capture runs: they'd take the place of the real Relay.
    nonisolated static func liveSocketURL(
        environment: [String: String] = ProcessInfo.processInfo.environment, arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> URL? {
        guard !FileSharedValueStorage.isTestHost(environment: environment), !FileSharedValueStorage.isTutorialCaptureRun(arguments: arguments)
        else { return nil }
        return AIAccessSocket.url(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    convenience init() {
        self.init(defaults: .standard, socketURL: Self.liveSocketURL(), source: LiveAIFactsSource(), history: .shared)
    }

    init(
        defaults: UserDefaults, socketURL: URL?, source: any AIFactsSource, history: AutomationHistory?,
        clock: @escaping () -> Date = Date.init,
        isLive: @escaping () -> Bool = { UserDefaults.standard.bool(forKey: "dashboard_live_mode_enabled") }
    ) {
        self.defaults = defaults
        self.socketURL = socketURL
        self.source = source
        self.history = history
        self.clock = clock
        self.isLive = isLive
        isOn = defaults.bool(forKey: Key.isOn)
        policy = AIAccessPolicy(
            showsPeople: defaults.bool(forKey: Key.people), showsAddresses: defaults.bool(forKey: Key.addresses),
            showsText: defaults.bool(forKey: Key.text)
        )
    }

    // MARK: The socket

    /// When Relay opens.
    func start() {
        if isOn { open() }
    }

    /// When Relay quits.
    func stop() { close() }

    private func open() {
        guard server == nil, let socketURL else { return }
        let server = AIAccessServer(socketURL: socketURL, relayBuild: Self.build) { [weak self] request in
            await self?.answer(request) ?? AIAccessReply(relayBuild: "", errorCode: "off", errorMessage: "AI Access is off.")
        }
        do {
            try server.start()
            (self.server, problem, retry) = (server, nil, nil)
        } catch {
            switch error {
            case .anotherCopyIsRunning: problem = "Another copy of Relay is open and is answering AI apps. Quit it to use this one."
            case .pathTooLong: problem = "AI Access can't work here, because your home folder's path is too long."
            case .system(let reason): problem = "AI Access couldn't start (\(reason)). Turn it off and on again."
            }
            // The other copy may have quit by the time someone comes back to this one.
            guard error == .anotherCopyIsRunning, retry == nil else { return }
            retry = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.start() } }
        }
    }

    private func close() {
        server?.stop()
        (server, problem, retry) = (nil, nil, nil)
    }

    // MARK: Answering

    func answer(_ request: AIAccessRequest) async -> AIAccessReply {
        let now = clock()
        guard request.version == AIAccessRequest.currentVersion else {
            return reply(to: request, at: now, .failure(.init(code: "version", message: "Relay was updated. Quit and reopen your AI app.")))
        }
        asked.removeAll { now.timeIntervalSince($0) >= 60 }
        let live = isLive()
        guard asked.count < (live ? Self.perMinuteInLiveMode : Self.perMinute) else {
            return reply(to: request, at: now, .failure(.init(code: "too_many", message: live
                ? "Relay is in Live Mode, so it answers more slowly. Try again in a minute."
                : "That's a lot of questions at once. Try again in a minute.")))
        }
        asked.append(now)

        // The only part that takes time from the dashboard.
        let facts = source.facts(policy: policy, parts: AIToolResponder.parts(for: request.tool))
        let arguments = Data(request.argumentsJSON.utf8)
        let result = await Task.detached(priority: .utility) { [history] in
            var facts = facts
            facts.app.historyBegan = history?.began()
            return AIToolResponder.respond(
                tool: request.tool, argumentsJSON: arguments, facts: facts,
                history: { history?.records(from: $0, to: $1) ?? [] }, now: now
            )
        }.value
        return reply(to: request, at: now, result, about: Self.subject(of: arguments, in: facts))
    }

    private func reply(
        to request: AIAccessRequest, at now: Date, _ result: Result<Data, AIToolError>, about subject: String? = nil
    ) -> AIAccessReply {
        var reply = AIAccessReply(relayBuild: Self.build), bytes = 0, outcome = "answered"
        switch result {
        case .success(let data):
            reply.resultJSON = String(decoding: data, as: UTF8.self)
            bytes = data.count
        case .failure(let error):
            (reply.errorCode, reply.errorMessage) = (error.code, error.message)
            outcome = error.message
        }
        let client = String(AIFacts.clean(request.client).prefix(60))
        activity.insert(.init(id: UUID(), at: now, client: client.isEmpty ? "An AI app" : client, tool: AIFacts.clean(request.tool),
                              subject: subject, bytes: bytes, outcome: outcome), at: 0)
        if activity.count > Self.mostActivity { activity.removeLast(activity.count - Self.mostActivity) }
        return reply
    }

    private static func subject(of arguments: Data, in facts: AIFacts) -> String? {
        guard let inputs = (try? JSONSerialization.jsonObject(with: arguments)) as? [String: Any] else { return nil }
        if let text = (inputs["query"] ?? inputs["kind"]) as? String, !text.isEmpty { return AIFacts.clean(text) }
        guard let id = ((inputs["id"] ?? inputs["trigger_id"] ?? inputs["tab_id"]) as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        return facts.nodes.first { $0.id == id }?.name ?? facts.tabs.first { $0.id == id }?.name
            ?? facts.tabs.lazy.flatMap(\.tiles).first { $0.id == id }?.name
    }
}
