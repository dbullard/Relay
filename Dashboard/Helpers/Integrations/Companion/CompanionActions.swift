//
//  CompanionActions.swift
//  Relay
//
//  Sending commands to Companion from automations and Button tiles.
//

import Foundation

/// Sends commands to each Companion one at a time, in the order they were asked for, so
/// "set a variable, then press" arrives that way round.
///
/// Nothing is retried, and a command that waited `maxWait` behind an unanswered one is
/// dropped: when a frozen Companion comes back, the presses made meanwhile must not all fire.
@MainActor
final class CompanionCommandQueue {
    static let shared = CompanionCommandQueue()
    static let maxWait: TimeInterval = 2
    /// Companion holds a pressed button down for 20 ms. It answers "ok" to anything else
    /// for that button meanwhile, but ignores it, so the next command waits this long.
    static let pressLength: Duration = .milliseconds(60)

    typealias Outcome = Result<Void, CompanionError>

    private struct HeldButton: Hashable {
        let endpoint: CompanionEndpoint
        let location: CompanionLocation
    }

    private let client: CompanionClient
    private let now: () -> Date
    private let pause: (Duration) async -> Void
    private var last: [CompanionEndpoint: Task<Outcome, Never>] = [:]
    /// Buttons Relay holds down, or may (the answer never came).
    private var held: Set<HeldButton> = []
    /// The button each Companion was last asked to press, and when it answered.
    private var lastPress: [CompanionEndpoint: (location: CompanionLocation, at: ContinuousClock.Instant)] = [:]

    init(
        client: CompanionClient = CompanionClient(),
        now: @escaping () -> Date = Date.init,
        pause: @escaping (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.client = client
        self.now = now
        self.pause = pause
    }

    @discardableResult
    func send(_ command: CompanionCommand, to endpoint: CompanionEndpoint) -> Task<Outcome, Never> {
        let askedAt = now()
        let previous = last[endpoint]
        let task = Task { @MainActor () -> Outcome in
            _ = await previous?.value
            guard now().timeIntervalSince(askedAt) < Self.maxWait || releasesHeldButton(command, at: endpoint) else {
                return .failure(.expired)
            }
            await waitForPressToEnd(before: command, at: endpoint)
            let outcome = await client.send(command, to: endpoint)
            if case .press(let location) = command { lastPress[endpoint] = (location, .now) }
            noteHeldButton(command, outcome, at: endpoint)
            return outcome
        }
        last[endpoint] = task
        return task
    }

    private func waitForPressToEnd(before command: CompanionCommand, at endpoint: CompanionEndpoint) async {
        guard let press = lastPress[endpoint], command.location == press.location else { return }
        let left = Self.pressLength - press.at.duration(to: .now)
        if left > .zero { await pause(left) }
    }

    /// A late release is still sent: without it the button would stay held in Companion.
    private func releasesHeldButton(_ command: CompanionCommand, at endpoint: CompanionEndpoint) -> Bool {
        guard case .up(let location) = command else { return false }
        return held.contains(HeldButton(endpoint: endpoint, location: location))
    }

    private func noteHeldButton(_ command: CompanionCommand, _ outcome: Outcome, at endpoint: CompanionEndpoint) {
        switch command {
        case .down(let location):
            switch outcome {
            case .success, .failure(.noAnswer): held.insert(HeldButton(endpoint: endpoint, location: location))
            case .failure: break
            }
        case .up(let location):
            if case .success = outcome { held.remove(HeldButton(endpoint: endpoint, location: location)) }
        default:
            break
        }
    }
}

// MARK: - A saved action

extension CompanionLocation {
    /// Reads "1/0/3" as Companion shows it. Nil for anything else; pages start at 1.
    nonisolated init?(text: String) {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            .map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 3, let page = parts[0], let row = parts[1], let column = parts[2], page >= 1 else { return nil }
        self.init(page: page, row: row, column: column)
    }
}

/// Why an action can't be sent as it's set up. The message is shown as-is.
struct CompanionActionProblem: Error, Equatable {
    let message: String
}

/// One thing to do in Companion: an automation node's or a Button tile command's settings.
struct CompanionActionConfig: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case press, holdDown, release, rotateLeft, rotateRight, setVariable

        var id: String { rawValue }

        var title: String {
            switch self {
            case .press: return "Press"
            case .holdDown: return "Hold"
            case .release: return "Release"
            case .rotateLeft: return "Turn Left"
            case .rotateRight: return "Turn Right"
            case .setVariable: return "Set Variable"
            }
        }
    }

    /// Nil uses the only connection there is.
    var profileId: UUID?
    var kind: Kind
    /// The button's position as typed, page/row/column. Empty until someone enters it, so a
    /// new action never presses whatever is on Companion's first button.
    var button: String
    var variableName: String
    var variableValue: String

    init(profileId: UUID? = nil, kind: Kind = .press, button: String = "", variableName: String = "", variableValue: String = "") {
        self.profileId = profileId
        self.kind = kind
        self.button = button
        self.variableName = variableName
        self.variableValue = variableValue
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profileId = try c.decodeIfPresent(UUID.self, forKey: .profileId)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .press
        button = try c.decodeIfPresent(String.self, forKey: .button) ?? ""
        variableName = try c.decodeIfPresent(String.self, forKey: .variableName) ?? ""
        variableValue = try c.decodeIfPresent(String.self, forKey: .variableValue) ?? ""
    }

    private var trimmedVariableName: String { variableName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedButton: String { button.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var buttonLabel: String { CompanionLocation(text: button)?.label ?? (trimmedButton.isEmpty ? "a button" : trimmedButton) }

    /// What it does, such as "Press 1/0/3".
    var summary: String {
        switch kind {
        case .press: return "Press \(buttonLabel)"
        case .holdDown: return "Hold \(buttonLabel)"
        case .release: return "Release \(buttonLabel)"
        case .rotateLeft: return "Turn \(buttonLabel) left"
        case .rotateRight: return "Turn \(buttonLabel) right"
        case .setVariable: return "Set \(trimmedVariableName.isEmpty ? "a variable" : trimmedVariableName)"
        }
    }

    /// What it did, such as "Pressed 1/0/3".
    fileprivate var doneSummary: String {
        switch kind {
        case .press: return "Pressed \(buttonLabel)"
        case .holdDown: return "Holding \(buttonLabel)"
        case .release: return "Released \(buttonLabel)"
        case .rotateLeft: return "Turned \(buttonLabel) left"
        case .rotateRight: return "Turned \(buttonLabel) right"
        case .setVariable: return "Set \(trimmedVariableName)"
        }
    }

    /// The command to send. `fill` replaces #{name} in a variable's new value with Relay's
    /// values.
    func command(fill: (String) -> String) -> Result<CompanionCommand, CompanionActionProblem> {
        if kind == .setVariable {
            guard !trimmedVariableName.isEmpty else {
                return .failure(CompanionActionProblem(message: "Enter the name of a Companion custom variable."))
            }
            return .success(.setCustomVariable(name: trimmedVariableName, value: fill(variableValue)))
        }
        guard !trimmedButton.isEmpty else {
            return .failure(CompanionActionProblem(message: "Enter the button's position, such as 1/0/3."))
        }
        guard let location = CompanionLocation(text: button) else {
            return .failure(CompanionActionProblem(
                message: "“\(trimmedButton)” isn't a button position. Use page/row/column, such as 1/0/3."
            ))
        }
        switch kind {
        case .holdDown: return .success(.down(location))
        case .release: return .success(.up(location))
        case .rotateLeft: return .success(.rotateLeft(location))
        case .rotateRight: return .success(.rotateRight(location))
        case .press, .setVariable: return .success(.press(location))
        }
    }

    /// What's missing from the settings, or nil when it can run.
    var problem: String? {
        guard case .failure(let problem) = command(fill: { $0 }) else { return nil }
        return problem.message
    }
}

extension CompanionProfilesStore {
    /// Settings for an action being added. It notes the only connection there is, so adding
    /// another Companion later doesn't stop it.
    func newAction() -> CompanionActionConfig {
        CompanionActionConfig(profileId: profiles.count == 1 ? profiles[0].id : nil)
    }
}

@MainActor
enum CompanionActionRunner {
    /// Sends the action. It joins the queue before this returns, so actions arrive in the
    /// order they were started. The status is what the node or tile shows.
    @discardableResult
    static func run(
        _ config: CompanionActionConfig,
        fill: (String) -> String,
        store: CompanionProfilesStore? = nil,
        queue: CompanionCommandQueue? = nil
    ) -> Task<GraphActionRunStatus, Never> {
        let store = store ?? .shared
        let queue = queue ?? .shared
        guard let profile = store.profile(for: config.profileId) else {
            let problem = store.problem(for: config.profileId) ?? "Choose which Companion to use."
            return Task { .failed(problem) }
        }
        switch config.command(fill: fill) {
        case .failure(let problem):
            return Task { .failed(problem.message) }
        case .success(let command):
            let answer = queue.send(command, to: profile.endpoint)
            return Task {
                switch await answer.value {
                case .success:
                    return .succeeded("\(config.doneSummary) on \(profile.displayName)")
                case .failure(let error):
                    print("[Companion] \(config.summary) failed: \(error.localizedDescription)")
                    return .failed(error.localizedDescription)
                }
            }
        }
    }
}
