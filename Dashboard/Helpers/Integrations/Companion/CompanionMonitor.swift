//
//  CompanionMonitor.swift
//  Relay
//
//  Reads the values chosen in Settings › Companion about once a second, and how the devices
//  Companion controls are doing every 5 seconds. Companion can't send changes over HTTP, so
//  Relay has to ask.
//

import Combine
import Foundation

/// What one Companion last said.
struct CompanionReading: Equatable {
    enum Link: Equatable {
        case connected
        case failed(CompanionError)
    }

    var link: Link
    /// Each chosen value's last text, kept while Companion isn't answering.
    var values: [CompanionVariable: SharedValuePayload] = [:]
    /// Chosen values Companion says it doesn't have.
    var missing: Set<CompanionVariable> = []
    /// The devices it controls, as it last listed them. Nil until it has.
    var devices: [CompanionDevice]?
    /// False when it answers but is too old to list its devices.
    var listsDevices = true
}

enum CompanionValueParser {
    /// Text becomes a number only when Relay would show that number exactly as Companion wrote
    /// it, so `007`, `1.50` and `00:10` stay as they are.
    static func payload(from text: String) -> SharedValuePayload {
        if text == "true" { return .boolean(true) }
        if text == "false" { return .boolean(false) }
        if text.count <= 15, text.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil,
           let number = Double(text), SharedValuePayload.number(number).displayValue == text {
            return .number(number)
        }
        return .text(text)
    }
}

@MainActor
final class CompanionMonitor: ObservableObject {
    static let shared = CompanionMonitor()
    nonisolated static let maxWatchedValues = 40

    /// From the end of one pass to the start of the next, so passes never overlap.
    private static let interval: Duration = .seconds(1)
    private static let retryInterval: Duration = .seconds(5)
    private static let devicesInterval: Duration = .seconds(5)
    private static let requestsAtOnce = 4

    /// By connection. Nothing here means it hasn't been read yet, or is turned off.
    @Published private(set) var readings: [UUID: CompanionReading] = [:]

    /// The parts of a connection that decide what is read.
    private struct Target: Equatable {
        var endpoint: CompanionEndpoint
        var values: [CompanionVariable]

        init?(_ profile: CompanionProfile) {
            guard profile.isEnabled else { return nil }
            endpoint = profile.endpoint
            values = profile.watchedValues
        }
    }

    private let store: CompanionProfilesStore
    private let client: CompanionClient
    private var loops: [UUID: (target: Target, task: Task<Void, Never>)] = [:]
    private var profilesCancellable: AnyCancellable?

    init(store: CompanionProfilesStore? = nil, client: CompanionClient = CompanionClient()) {
        self.store = store ?? .shared
        self.client = client
    }

    func start() {
        guard profilesCancellable == nil else { return }
        profilesCancellable = store.$profiles.sink { [weak self] in self?.follow($0) }
    }

    func stop() {
        profilesCancellable = nil
        follow([])
    }

    private func follow(_ profiles: [CompanionProfile]) {
        var wanted: [UUID: (target: Target, profile: CompanionProfile)] = [:]
        for profile in profiles {
            if let target = Target(profile) { wanted[profile.id] = (target, profile) }
        }
        for (id, loop) in loops where wanted[id]?.target != loop.target {
            loop.task.cancel()
            loops[id] = nil
            keepReading(of: id, for: wanted[id]?.target, replacing: loop.target)
        }
        for (id, next) in wanted where loops[id] == nil {
            let profile = next.profile
            let readsValues = !profile.watchedValues.isEmpty
            loops[id] = (next.target, Task { [weak self] in
                var devicesDue = ContinuousClock.now
                while !Task.isCancelled {
                    if readsValues { await self?.readOnce(profile) }
                    if !readsValues || (self?.isAnswering(id) == true && .now >= devicesDue) {
                        await self?.readDevices(profile)
                        devicesDue = .now + Self.devicesInterval
                    }
                    guard let self, !Task.isCancelled else { return }
                    if !isAnswering(id) {
                        devicesDue = .now
                        try? await Task.sleep(for: Self.retryInterval)
                    } else {
                        try? await Task.sleep(for: readsValues ? Self.interval : Self.devicesInterval)
                    }
                }
            })
        }
    }

    /// After choosing other values from the same Companion, the ones still chosen keep what
    /// they had. Anything else starts over.
    private func keepReading(of id: UUID, for next: Target?, replacing old: Target) {
        guard var reading = readings[id] else { return }
        guard let next, next.endpoint == old.endpoint else {
            readings[id] = nil
            return
        }
        reading.values = reading.values.filter { next.values.contains($0.key) }
        reading.missing.formIntersection(next.values)
        if reading != readings[id] { readings[id] = reading }
    }

    /// Asks for each chosen value once. Stops at the first sign that Companion isn't answering,
    /// so a dead one costs one timeout rather than ten.
    func readOnce(_ profile: CompanionProfile) async {
        var reading = readings[profile.id] ?? CompanionReading(link: .connected)
        reading.link = .connected
        var remaining = profile.watchedValues[...]
        while !remaining.isEmpty, reading.link == .connected {
            let batch = remaining.prefix(Self.requestsAtOnce)
            remaining = remaining.dropFirst(Self.requestsAtOnce)
            for (variable, answer) in await answers(for: Array(batch), at: profile.endpoint) {
                switch answer {
                case .success(let text):
                    reading.values[variable] = CompanionValueParser.payload(from: text)
                    reading.missing.remove(variable)
                case .failure(.variableNotFound):
                    reading.values[variable] = nil
                    reading.missing.insert(variable)
                case .failure(let error):
                    reading.link = .failed(error)
                }
            }
        }
        publish(reading, for: profile)
    }

    /// Asks which devices it controls and how they're doing. With values chosen, those decide
    /// whether Companion is answering; without, this does.
    func readDevices(_ profile: CompanionProfile) async {
        let answer = await client.devices(at: profile.endpoint)
        var reading = readings[profile.id] ?? CompanionReading(link: .connected)
        let decidesLink = profile.watchedValues.isEmpty
        if decidesLink { reading.link = .connected }
        switch answer {
        case .success(let devices):
            reading.devices = devices
            reading.listsDevices = true
        case .failure(.notSupported):
            reading.devices = nil
            reading.listsDevices = false
        case .failure(let error):
            if decidesLink { reading.link = .failed(error) }
        }
        publish(reading, for: profile)
    }

    private func isAnswering(_ id: UUID) -> Bool { readings[id]?.link == .connected }

    private func publish(_ reading: CompanionReading, for profile: CompanionProfile) {
        // The connection changed while waiting: this answer is about the old one.
        guard !Task.isCancelled, reading != readings[profile.id] else { return }
        if case .failed(let error) = reading.link, readings[profile.id]?.link != reading.link {
            print("[Companion] Couldn't read \(profile.displayName): \(error.readingDescription)")
        }
        readings[profile.id] = reading
    }

    private func answers(
        for variables: [CompanionVariable], at endpoint: CompanionEndpoint
    ) async -> [(CompanionVariable, Result<String, CompanionError>)] {
        let client = client
        return await withTaskGroup(of: (CompanionVariable, Result<String, CompanionError>).self) { group in
            for variable in variables {
                group.addTask { (variable, await client.value(of: variable, at: endpoint)) }
            }
            var all: [(CompanionVariable, Result<String, CompanionError>)] = []
            for await answer in group { all.append(answer) }
            return all
        }
    }
}
