import Foundation
import SwiftUI

@Observable
final class TranscriptionInputsConfigStore {
    static let shared = TranscriptionInputsConfigStore()

    var inputs: [TranscriptionInputConfig] = [] {
        didSet {
            schedulePersist()
            NotificationCenter.default.post(name: .transcriptionInputsConfigChanged, object: nil)
        }
    }

    private let storageKey = "relay_transcription_inputs_config_v1"
    /// Debounce task — cancelled and replaced on every mutation so rapid edits
    /// (e.g. typing a name character-by-character) only write once per 400 ms.
    private var persistTask: Task<Void, Never>?

    init() { load() }

    func add() {
        inputs.append(TranscriptionInputConfig(name: "Input \(inputs.count + 1)"))
    }

    func remove(at offsets: IndexSet) {
        inputs.remove(atOffsets: offsets)
    }

    func input(for id: UUID) -> TranscriptionInputConfig? {
        inputs.first { $0.id == id }
    }

    /// The input on the same device and channel as `source`, the rule the one-time link
    /// migration uses.
    func inputMatchingDevice(of source: LiveTranscriptionSourceConfig) -> TranscriptionInputConfig? {
        inputs.first { $0.deviceUID == source.deviceUID && $0.channelIndex == source.channelIndex }
    }

    /// The input whose settings (profanity, word filters, gain, engine) apply to `source`: the
    /// linked one, or for an unlinked source (or one whose input was deleted) the input on the
    /// same device and channel. Unlinked sources still transcribe from their own device and
    /// channel, so this is the input the user sees configured for that audio.
    func effectiveInput(for source: LiveTranscriptionSourceConfig) -> TranscriptionInputConfig? {
        if let id = source.transInputID, let linked = input(for: id) {
            return linked
        }
        return inputMatchingDevice(of: source)
    }

    /// Links each source with no `transInputID` to the input on the same device and channel.
    /// Sources with a link are left alone even when it doesn't resolve here: in a synced tab the
    /// link may belong to another computer's inputs, and overwriting it would break that one.
    func linkingUnlinkedSources(in tabs: [DashboardTab]) -> [DashboardTab] {
        guard !inputs.isEmpty else { return tabs }
        var updated = tabs
        for ti in updated.indices {
            for li in updated[ti].tiles.indices {
                guard let modules = updated[ti].tiles[li].modules else { continue }
                for mi in modules.indices {
                    guard case .liveTranscription(var model) = modules[mi].kind else { continue }
                    var changed = false
                    for si in model.sources.indices where model.sources[si].transInputID == nil {
                        if let match = inputMatchingDevice(of: model.sources[si]) {
                            model.sources[si].transInputID = match.id
                            changed = true
                        }
                    }
                    if changed {
                        updated[ti].tiles[li].modules?[mi].kind = .liveTranscription(model)
                    }
                }
            }
        }
        return updated
    }

    func forcePersist() {
        persist()
    }

    // MARK: - Persistence

    private func schedulePersist() {
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.persist()
        }
    }

    private func persist() {
        guard let data = try? JSONEncoder.stableKeyOrder().encode(inputs) else { return }
        UserDefaults.standard.setIfChanged(data, forKey: storageKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([TranscriptionInputConfig].self, from: data) else { return }
        inputs = decoded
    }
}

extension Notification.Name {
    static let showTranscriptionInputsConfigRequested = Notification.Name("Relay.ShowTranscriptionInputsConfig")
    static let transcriptionInputsConfigChanged = Notification.Name("Relay.TranscriptionInputsConfigChanged")
}
