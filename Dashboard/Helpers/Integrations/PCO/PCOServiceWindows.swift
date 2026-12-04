//
//  PCOServiceWindows.swift
//  Relay
//
//  When each service time in a Planning Center plan starts and ends, cached on the tab so
//  other tiles (the Shure Overview's pre-service battery check) can use it without a fetch.
//

import Foundation

/// One service time in a plan: when it starts and when its last item ends.
struct PCOServiceWindow: Codable, Equatable, Identifiable {
    /// The Planning Center plan-time ID.
    let id: String
    /// The same label the rundown uses for this time, e.g. "9:00 AM" or "Sunday — 9:00 AM".
    let label: String
    let startsAt: Date
    let endsAt: Date
}

enum PCOServiceWindowBuilder {
    struct PlanTime: Equatable {
        let id: String
        let label: String
        let startsAt: Date?
        /// The plan time's own end, when Planning Center has one.
        let endsAt: Date?
        /// Rehearsals and "other" times aren't services.
        let isService: Bool
    }

    struct ItemTime: Equatable {
        let planTimeID: String
        let startsAt: Date?
        let lengthSeconds: Int?
    }

    /// One window per service time that has a start. The end is the latest item end in that
    /// time (item start + length); without item times it falls back to the plan time's own
    /// end, then to the start plus the plan's total item length. Times with no way to work
    /// out an end are left out. `selectedLabels` limits the result to the tab's chosen
    /// service times; empty means all of them.
    static func windows(
        planTimes: [PlanTime],
        itemTimes: [ItemTime],
        totalItemLengthSeconds: Int,
        selectedLabels: [String]
    ) -> [PCOServiceWindow] {
        let chosen = planTimes.filter { time in
            guard time.isService else { return false }
            return selectedLabels.isEmpty || selectedLabels.contains(time.label)
        }
        let itemTimesByPlanTime = Dictionary(grouping: itemTimes, by: \.planTimeID)

        return chosen.compactMap { time in
            guard let start = time.startsAt else { return nil }
            let itemEnds = (itemTimesByPlanTime[time.id] ?? []).compactMap { item -> Date? in
                guard let itemStart = item.startsAt, let length = item.lengthSeconds, length > 0 else { return nil }
                return itemStart.addingTimeInterval(TimeInterval(length))
            }
            let end: Date?
            if let latest = itemEnds.max(), latest > start {
                end = latest
            } else if let ownEnd = time.endsAt, ownEnd > start {
                end = ownEnd
            } else if totalItemLengthSeconds > 0 {
                end = start.addingTimeInterval(TimeInterval(totalItemLengthSeconds))
            } else {
                end = nil
            }
            guard let end else { return nil }
            return PCOServiceWindow(id: time.id, label: time.label, startsAt: start, endsAt: end)
        }
        .sorted { $0.startsAt < $1.startsAt }
    }

    /// Splits the tab's stored service-time selection ("9:00 AM||10:30 AM") into labels.
    static func selectedLabels(from raw: String?) -> [String] {
        (raw ?? "")
            .components(separatedBy: "||")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
