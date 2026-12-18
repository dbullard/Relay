//
//  CompanionProfilesStore.swift
//  Relay
//
//  The Companion connections saved in Settings › Companion.
//

import Combine
import Foundation

nonisolated struct CompanionProfile: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var endpoint: CompanionEndpoint
    var isEnabled = true
    /// The values Relay reads from it and offers as variables.
    var watchedValues: [CompanionVariable] = []
    /// Devices it controls whose problems Relay doesn't show. A list rather than a set, so the
    /// same choices are always saved the same way.
    var ignoredDeviceIDs: [String] = []

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Companion" : trimmed
    }
}

extension CompanionProfile {
    /// Adds a variable typed or pasted as Companion shows it. Returns what's wrong, or nil.
    mutating func addWatchedValue(_ input: String) -> String? {
        guard let variable = CompanionVariable(userInput: input) else {
            return "Enter the variable as Companion shows it, for example $(atem:pgm1_input)."
        }
        guard !watchedValues.contains(variable) else { return "Relay already reads \(variable.token)." }
        guard watchedValues.count < CompanionMonitor.maxWatchedValues else {
            return "Relay reads up to \(CompanionMonitor.maxWatchedValues) values from each Companion."
        }
        watchedValues.append(variable)
        return nil
    }

    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        endpoint = try container.decode(CompanionEndpoint.self, forKey: .endpoint)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        // Missing from connections saved before Relay read values and devices.
        watchedValues = (try? container.decodeIfPresent([CompanionVariable].self, forKey: .watchedValues)) ?? []
        ignoredDeviceIDs = (try? container.decodeIfPresent([String].self, forKey: .ignoredDeviceIDs)) ?? []
    }
}

@MainActor
final class CompanionProfilesStore: ObservableObject {
    static let shared = CompanionProfilesStore()
    nonisolated static let storageKey = "Relay.CompanionProfilesStore.v1"

    @Published var profiles: [CompanionProfile] = [] {
        didSet { save() }
    }

    private let defaults: UserDefaults
    /// Set while loading, so reading the saved list doesn't write it back.
    private var isLoading = false

    private nonisolated struct Persisted: Codable {
        var profiles: [CompanionProfile]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadFromDisk()
    }

    // MARK: Choosing one

    /// The chosen connection. With none chosen, the only one that's on; never a guess
    /// between several.
    func profile(for id: UUID?) -> CompanionProfile? {
        if let id { return profiles.first { $0.id == id && $0.isEnabled } }
        let enabled = profiles.filter(\.isEnabled)
        return enabled.count == 1 ? enabled[0] : nil
    }

    /// Why nothing can be sent, or nil when `profile(for:)` finds a connection.
    func problem(for id: UUID?) -> String? {
        guard profile(for: id) == nil else { return nil }
        guard !profiles.isEmpty else { return "Add Companion in Settings › Companion." }
        if let id {
            guard let chosen = profiles.first(where: { $0.id == id }) else {
                return "The chosen Companion connection no longer exists. Pick another one."
            }
            return Self.turnedOff(chosen)
        }
        if profiles.count == 1 { return Self.turnedOff(profiles[0]) }
        return "Choose which Companion to use."
    }

    private static func turnedOff(_ profile: CompanionProfile) -> String {
        "“\(profile.displayName)” is turned off in Settings › Companion."
    }

    // MARK: Saving

    func loadFromDisk() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let saved = try? JSONDecoder().decode(Persisted.self, from: data),
              saved.profiles != profiles else { return }
        isLoading = true
        profiles = saved.profiles
        isLoading = false
    }

    private func save() {
        guard !isLoading, let data = try? JSONEncoder.stableKeyOrder().encode(Persisted(profiles: profiles)) else { return }
        defaults.setIfChanged(data, forKey: Self.storageKey)
    }

    // MARK: Dashboard files and linked computers

    var exportedData: Data? { Self.exportedData(in: defaults) }

    /// What dashboard files and linked computers are given. Nil without any connections, so
    /// taking this Mac's settings never erases another's.
    nonisolated static func exportedData(in defaults: UserDefaults) -> Data? {
        guard let data = defaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(Persisted.self, from: data),
              !saved.profiles.isEmpty else { return nil }
        return data
    }

    /// The connections in what `exportedData` gave. Nil without any, or if it can't be read.
    nonisolated static func profiles(in data: Data?) -> [CompanionProfile]? {
        data.flatMap { try? JSONDecoder().decode(Persisted.self, from: $0) }?.profiles
    }

    nonisolated static func data(profiles: [CompanionProfile]) -> Data? {
        try? JSONEncoder.stableKeyOrder().encode(Persisted(profiles: profiles))
    }

    /// Takes the connections from a dashboard file or a linked computer. Nil (a file or Relay
    /// from before Companion) changes nothing, and neither does data that can't be read.
    func applyImported(_ data: Data?) {
        guard let data, let incoming = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        if profiles != incoming.profiles { profiles = incoming.profiles }
    }
}
