import Foundation

/// Operator-only notes for Planning Center rundown items, saved with the dashboard tab.
///
/// Notes are keyed by plan ID, then plan item ID. Plan item IDs are unique to one
/// plan, so next week's plan starts blank. Notes for plans other than the current
/// one are pruned once they haven't changed for `retention`.
struct PCOItemNotesStore: Codable, Equatable {
    var notesByPlanID: [String: [String: String]] = [:]
    var updatedAtByPlanID: [String: Date] = [:]

    static let retention: TimeInterval = 60 * 24 * 60 * 60

    func note(planID: String, itemID: String) -> String? {
        notesByPlanID[planID]?[itemID]
    }

    /// Trims the text; an empty note removes the entry, and the plan once it has none left.
    /// Stamps the plan's last change, then prunes other plans older than `retention`.
    mutating func setNote(_ text: String, planID: String, itemID: String, now: Date = Date()) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var planNotes = notesByPlanID[planID] ?? [:]
        planNotes[itemID] = trimmed.isEmpty ? nil : trimmed
        if planNotes.isEmpty {
            notesByPlanID[planID] = nil
            updatedAtByPlanID[planID] = nil
        } else {
            notesByPlanID[planID] = planNotes
            updatedAtByPlanID[planID] = now
        }
        prune(keepingPlanID: planID, now: now)
    }

    /// Removes plans other than `currentPlanID` whose last change is older than `retention`.
    /// A plan with notes but no recorded date is treated as old.
    mutating func prune(keepingPlanID currentPlanID: String?, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Self.retention)
        let planIDs = Set(notesByPlanID.keys).union(updatedAtByPlanID.keys)
        for planID in planIDs where planID != currentPlanID {
            if let updatedAt = updatedAtByPlanID[planID], updatedAt >= cutoff { continue }
            notesByPlanID[planID] = nil
            updatedAtByPlanID[planID] = nil
        }
    }

    /// Collapses line breaks to " · " for single-line table cells.
    static func singleLine(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}
