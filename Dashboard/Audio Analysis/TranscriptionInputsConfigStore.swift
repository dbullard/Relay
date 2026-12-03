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

    /// Adds a new input and announces it, so the dashboard can put it on its Live
    /// Transcription module.
    @discardableResult
    func add() -> TranscriptionInputConfig {
        let input = TranscriptionInputConfig(name: "Input \(inputs.count + 1)")
        inputs.append(input)
        NotificationCenter.default.post(
            name: .transcriptionInputAdded,
            object: nil,
            userInfo: [Self.addedInputIDKey: input.id]
        )
        return input
    }

    static let addedInputIDKey = "inputID"

    /// Most Live Transcription sources a dashboard tab can have enabled at once.
    static var dashboardEnabledSourceLimit: Int {
        #if os(macOS)
        4
        #else
        1
        #endif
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

    /// The device and channel `source` captures from. A source linked to an input here follows
    /// that input, so changing the input's device moves the transcript with it. Otherwise
    /// (unlinked, or linked to another computer's input in a synced tab) it keeps its own.
    func captureDevice(for source: LiveTranscriptionSourceConfig) -> (deviceUID: String?, channelIndex: Int) {
        if let id = source.transInputID, let linked = input(for: id) {
            return (linked.deviceUID, linked.channelIndex)
        }
        return (source.deviceUID, source.channelIndex)
    }

    /// The name `source`'s transcript lines carry: its display-name override if set, else the
    /// name of the input it is linked to here (so renaming the input renames the transcript),
    /// else its own stored name.
    func transcriptDisplayName(for source: LiveTranscriptionSourceConfig) -> String {
        let override = source.channelName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if override.isEmpty, let id = source.transInputID, let linked = input(for: id) {
            let name = linked.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        return source.transcriptDisplayName
    }

    /// What a transcription pipeline takes from the inputs for each source. Name, color and
    /// text filters are left out: nothing in a running pipeline depends on them.
    func pipelineBindings(for sources: [LiveTranscriptionSourceConfig]) -> [TranscriptionSourceInputBinding] {
        sources.map { source in
            let input = effectiveInput(for: source)
            let capture = captureDevice(for: source)
            return TranscriptionSourceInputBinding(
                sourceID: source.id,
                inputID: input?.id,
                deviceUID: capture.deviceUID,
                channelIndex: capture.channelIndex,
                autoGainEnabled: input?.autoGainEnabled,
                sensitivity: input?.sensitivity,
                enginePreference: input?.enginePreference
            )
        }
    }

    /// `tab` with `input` put on its first Live Transcription module: an unlinked source on
    /// the same device and channel is linked to it, otherwise a new linked source is added.
    /// Nil when the tab has no such module, the module already uses the input, or adding it
    /// would take the tab past `enabledSourceLimit` enabled sources.
    static func tab(
        _ tab: DashboardTab,
        addingInput input: TranscriptionInputConfig,
        enabledSourceLimit: Int
    ) -> DashboardTab? {
        for ti in tab.tiles.indices {
            guard let modules = tab.tiles[ti].modules,
                  let mi = modules.firstIndex(where: {
                      if case .liveTranscription = $0.kind { return true }
                      return false
                  }),
                  case .liveTranscription(var model) = modules[mi].kind else { continue }

            guard !model.sources.contains(where: { $0.transInputID == input.id }) else { return nil }

            if let si = model.sources.firstIndex(where: {
                $0.transInputID == nil && $0.deviceUID == input.deviceUID && $0.channelIndex == input.channelIndex
            }) {
                model.sources[si].transInputID = input.id
            } else {
                let enabledOnTab = tab.tiles.reduce(0) { count, tile in
                    count + (tile.modules ?? []).reduce(0) { moduleCount, module in
                        guard case .liveTranscription(let m) = module.kind else { return moduleCount }
                        return moduleCount + m.sources.filter(\.isEnabled).count
                    }
                }
                guard enabledOnTab < enabledSourceLimit else { return nil }
                model.sources.append(LiveTranscriptionSourceConfig(
                    kind: .microphone,
                    displayName: input.name,
                    deviceUID: input.deviceUID,
                    channelIndex: input.channelIndex,
                    color: input.color,
                    isEnabled: true,
                    transInputID: input.id
                ))
            }

            var updated = tab
            updated.tiles[ti].modules?[mi].kind = .liveTranscription(model)
            return updated
        }
        return nil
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

nonisolated struct TranscriptionSourceInputBinding: Equatable {
    let sourceID: UUID
    let inputID: UUID?
    let deviceUID: String?
    let channelIndex: Int
    let autoGainEnabled: Bool?
    let sensitivity: Double?
    let enginePreference: TranscriptionEnginePreference?
}

extension Notification.Name {
    static let transcriptionInputAdded = Notification.Name("Relay.TranscriptionInputAdded")
    static let showTranscriptionInputsConfigRequested = Notification.Name("Relay.ShowTranscriptionInputsConfig")
    static let transcriptionInputsConfigChanged = Notification.Name("Relay.TranscriptionInputsConfigChanged")
}
