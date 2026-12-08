import Foundation

/// Counter, Toggle, Latch, Sequence and variable values a running automation changes are part
/// of the dashboard, so they're saved too: within `interval` of the first change, and no more
/// often than that while an automation keeps changing them. Later changes don't push the save
/// back, unlike the half-second debounce after an edit, which a busy automation would starve.
struct AutomationResultSaveThrottle {
    static let interval: TimeInterval = 5

    private(set) var isSavePending = false

    /// A result changed. Returns how long to wait before saving, or nil when a save is already
    /// on its way.
    mutating func resultChanged() -> TimeInterval? {
        guard !isSavePending else { return nil }
        isSavePending = true
        return Self.interval
    }

    mutating func saveRan() {
        isSavePending = false
    }
}
