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

    typealias Outcome = Result<Void, CompanionError>

    private struct HeldButton: Hashable {
        let endpoint: CompanionEndpoint
        let location: CompanionLocation
    }

    private let client: CompanionClient
    private let now: () -> Date
    private var last: [CompanionEndpoint: Task<Outcome, Never>] = [:]
    /// Buttons Relay holds down, or may (the answer never came).
    private var held: Set<HeldButton> = []

    init(client: CompanionClient = CompanionClient(), now: @escaping () -> Date = Date.init) {
        self.client = client
        self.now = now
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
            let outcome = await client.send(command, to: endpoint)
            noteHeldButton(command, outcome, at: endpoint)
            return outcome
        }
        last[endpoint] = task
        return task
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
