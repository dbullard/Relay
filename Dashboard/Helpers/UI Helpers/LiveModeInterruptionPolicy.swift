//
//  LiveModeInterruptionPolicy.swift
//  Relay
//
//  Decides how interruptions (lost connections, pairing requests) reach the operator.
//  Outside Live Mode a modal is fine. During a live show nothing may block the dashboard:
//  interruptions become non-blocking banners, and anything that needs a decision waits
//  until the operator asks for it or leaves Live Mode. Nothing is ever approved or
//  denied on the operator's behalf.
//

import Foundation

enum LiveModeInterruptionPolicy {
    enum Presentation: Equatable {
        /// A blocking alert or sheet.
        case modal
        /// A non-blocking banner over the dashboard.
        case banner
    }

    /// How long the "Connection Lost" banner stays up in Live Mode.
    static let connectionLostBannerDuration: Double = 8

    /// "Connection Lost" (a mirrored LAN tab went away).
    static func connectionLostPresentation(isLiveMode: Bool) -> Presentation {
        isLiveMode ? .banner : .modal
    }

    /// A synced tab's host went away or stopped sharing. In Live Mode the window with the choices
    /// waits until Live Mode ends.
    static func hostLostPresentation(isLiveMode: Bool) -> Presentation {
        isLiveMode ? .banner : .modal
    }

    static func hostLostBannerMessage(tabNames: [String]) -> String {
        if tabNames.count == 1 {
            return "\u{201C}\(tabNames[0])\u{201D} isn\u{2019}t updating. It stays on screen."
        }
        return "\(tabNames.count) shared tabs aren\u{2019}t updating. They stay on screen."
    }

    /// A synced tab was edited here and on its host while they were apart. The question which
    /// version to keep waits until Live Mode ends.
    static func syncConflictPresentation(isLiveMode: Bool) -> Presentation {
        isLiveMode ? .banner : .modal
    }

    static func syncConflictBannerMessage(tabName: String, hostName: String) -> String {
        "\u{201C}\(tabName)\u{201D} was edited here and on \(hostName). This version stays on screen until you choose, after Live Mode."
    }

    /// Whether the pairing approval sheet may be on screen. In Live Mode a request stays
    /// queued until the operator taps Review; leaving Live Mode presents it.
    static func mayPresentPairingApproval(isLiveMode: Bool, reviewRequested: Bool) -> Bool {
        !isLiveMode || reviewRequested
    }

    /// Whether to show the non-blocking "Review" banner for a queued pairing request.
    static func showsPairingReviewBanner(
        isLiveMode: Bool,
        hasQueuedRequest: Bool,
        reviewRequested: Bool
    ) -> Bool {
        hasQueuedRequest && !mayPresentPairingApproval(isLiveMode: isLiveMode, reviewRequested: reviewRequested)
    }

    static func pairingBannerTitle(queuedCount: Int) -> String {
        queuedCount > 1 ? "\(queuedCount) computers want to link" : "A computer wants to link"
    }

    static func pairingBannerSubtitle(deviceName: String) -> String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "A computer" : "\u{201C}\(trimmed)\u{201D}"
        return "\(name) wants to link with this computer. Nothing is allowed until you review it."
    }
}

/// The synced tabs that lost their host and that nobody has decided about yet, oldest first.
struct SyncHostLostNotices: Equatable {
    private(set) var groupIDs: [String] = []

    /// Adds the ones not listed yet, and returns those.
    @discardableResult
    mutating func add(_ ids: [String]) -> [String] {
        let new = ids.filter { !groupIDs.contains($0) }
        groupIDs += new
        return new
    }

    mutating func remove(_ id: String) {
        groupIDs.removeAll { $0 == id }
    }

    mutating func removeAll() {
        groupIDs = []
    }
}
