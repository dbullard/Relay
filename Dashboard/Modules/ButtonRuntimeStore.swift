import Foundation
import Observation

/// What one Button-module button is doing right now: whether it's on, running, or failed.
/// It lives outside the button's view, so it survives a tab change and a folded tile's bar
/// can read it.
@MainActor
@Observable
final class ButtonRuntimeState {
    var isToggleOn = false
    var cooldownUntil: Date?
    /// Set to nil to dismiss the warning.
    var errorMessage: String?
    private(set) var isRunning = false
    private(set) var succeededRecently = false
    private(set) var failedRecently = false
    /// How long the Done or Failed badge stays. nil keeps it until the next run.
    @ObservationIgnored private(set) var badgeSeconds: Double?
    @ObservationIgnored private var badgeTask: Task<Void, Never>?

    /// A run is starting, so the last result no longer applies.
    func begin(showsRunning: Bool, badgeSeconds: Double?) {
        self.badgeSeconds = badgeSeconds
        badgeTask?.cancel()
        errorMessage = nil
        succeededRecently = false
        failedRecently = false
        isRunning = showsRunning
    }

    /// A run ended. `failure` is what went wrong, or nil when it worked.
    func finish(failure: String?) {
        badgeTask?.cancel()
        isRunning = false
        errorMessage = failure
        succeededRecently = failure == nil
        failedRecently = failure != nil
        guard let badgeSeconds else { return }
        badgeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.2, badgeSeconds)))
            guard !Task.isCancelled else { return }
            self?.succeededRecently = false
            self?.failedRecently = false
        }
    }
}

/// Every button's `ButtonRuntimeState` for the open dashboard. Never saved or synced.
///
/// It listens for the results of Relay's own commands itself, so a result that arrives while
/// the button's tab is away is kept.
@MainActor
@Observable
final class ButtonRuntimeStore {
    static let shared = ButtonRuntimeStore()

    private struct Key: Hashable {
        let moduleNodeId: UUID
        let buttonId: UUID
    }

    /// Goes up on `reset`, so buttons still on screen look their state up again.
    private var generation = 0
    /// Not observed: adding one button's state must not redraw the others.
    @ObservationIgnored private var states: [Key: ButtonRuntimeState] = [:]

    init(center: NotificationCenter = .default) {
        observe(ActionNodeNotifications.appControlStarted, on: center) { state, _ in
            state.begin(showsRunning: true, badgeSeconds: state.badgeSeconds)
        }
        observe(ActionNodeNotifications.appControlSucceeded, on: center) { state, _ in
            state.finish(failure: nil)
        }
        observe(ActionNodeNotifications.appControlFailed, on: center) { state, message in
            state.finish(failure: message ?? "Action failed")
        }
    }

    func state(moduleNodeId: UUID, buttonId: UUID) -> ButtonRuntimeState {
        _ = generation
        let key = Key(moduleNodeId: moduleNodeId, buttonId: buttonId)
        if let state = states[key] { return state }
        let state = ButtonRuntimeState()
        states[key] = state
        return state
    }

    /// Another dashboard is opening. A result still on its way lands on a state nothing reads.
    func reset() {
        states = [:]
        generation += 1
    }

    /// The store lives as long as the app, so its observers are never removed.
    private func observe(
        _ name: Notification.Name,
        on center: NotificationCenter,
        apply: @escaping @MainActor (ButtonRuntimeState, String?) -> Void
    ) {
        center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            guard let module = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID,
                  let button = note.userInfo?["buttonConfigId"] as? UUID else { return }
            let message = note.userInfo?[ActionNodeUserInfoKeys.errorMessage] as? String
            let deliver: @MainActor () -> Void = {
                guard let self else { return }
                apply(self.state(moduleNodeId: module, buttonId: button), message)
            }
            // Dashboard commands post these on the main thread. Anything that doesn't is moved there.
            if Thread.isMainThread {
                MainActor.assumeIsolated(deliver)
            } else {
                Task { @MainActor in deliver() }
            }
        }
    }
}
