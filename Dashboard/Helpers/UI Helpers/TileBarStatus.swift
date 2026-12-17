import Foundation

/// What a collapsing tile's bar says next to its name.
enum TileBarStatus: Equatable {
    case none
    case info(String)
    case failure(String)

    /// A failure always wins, so a folded tile never hides one.
    static func make(buttons: [ButtonBarState], music: [MusicBarState]) -> TileBarStatus {
        let failedButtons = buttons.filter(\.failed)
        let failureCount = failedButtons.count + music.filter(\.failed).count
        if failureCount > 1 { return .failure("\(failureCount) commands didn't run") }
        if let failed = failedButtons.first {
            return .failure("\(failed.title.isEmpty ? "A command" : failed.title) didn't run")
        }
        if failureCount == 1 { return .failure("Music command didn't run") }

        let onCount = buttons.filter(\.isOn).count
        let parts = (onCount > 0 ? ["\(onCount) on"] : []) + music.compactMap(\.text)
        return parts.isEmpty ? .none : .info(parts.joined(separator: ", "))
    }
}

/// One button, as the bar sees it.
struct ButtonBarState: Equatable {
    var title: String
    var isOn: Bool
    var failed: Bool

    /// Every button in the tile. Only Toggle and SPL Logging count as on: the other sources
    /// are either always on in Live Mode or last a moment.
    @MainActor
    static func all(in tile: DashboardTileModel, store: ButtonRuntimeStore, isLogging: Bool) -> [ButtonBarState] {
        (tile.modules ?? []).flatMap { module -> [ButtonBarState] in
            guard case .button(let model) = module.kind else { return [] }
            return model.buttons.map { button in
                let state = store.state(moduleNodeId: module.id, buttonId: button.id)
                let isOn: Bool
                switch button.statePresentation.source {
                case .toggle: isOn = state.isToggleOn
                case .splLogging: isOn = isLogging
                default: isOn = false
                }
                return ButtonBarState(
                    title: ButtonItemView.title(for: button, isActive: isOn),
                    isOn: isOn,
                    failed: state.errorMessage != nil
                )
            }
        }
    }
}

/// One music player, as the bar sees it.
struct MusicBarState: Equatable {
    var playback: MusicPlaybackState
    var trackTitle: String?
    var isFading: Bool
    var failed: Bool

    var text: String? {
        if isFading { return "Fading out" }
        switch playback {
        case .playing:
            let title = (trackTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? nil : title
        case .paused: return "Paused"
        case .stopped: return nil
        }
    }
}
