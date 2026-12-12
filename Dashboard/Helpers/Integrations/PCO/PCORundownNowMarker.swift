//
//  PCORundownNowMarker.swift
//  Relay
//
//  Which rundown item is happening now: the item Planning Center LIVE is on, or the item
//  a timecode clock falls in. The PCO rundown tile highlights that row.
//

import Foundation
import Combine

/// What moves the rundown's highlighted "now" row.
enum PCORundownNowMarkerSource: String, Codable, CaseIterable, Identifiable {
    case off
    /// The item a Planning Center LIVE controller is on.
    case pcoLive
    /// A timecode stream (MIDI, LTC or another Relay device).
    case timecode
    /// PCO LIVE while someone runs it, otherwise timecode.
    case pcoLiveThenTimecode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .pcoLive: return "PCO Live"
        case .timecode: return "Timecode"
        case .pcoLiveThenTimecode: return "PCO Live, then timecode"
        }
    }

    var usesPCOLive: Bool { self == .pcoLive || self == .pcoLiveThenTimecode }
    var usesTimecode: Bool { self == .timecode || self == .pcoLiveThenTimecode }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PCORundownNowMarkerSource(rawValue: raw) ?? .off
    }
}

/// How a timecode value maps onto the plan.
enum PCORundownTimecodeMode: String, Codable, CaseIterable, Identifiable {
    /// The timecode is a clock (house LTC running time of day): it's compared with each
    /// item's Planning Center start time, in whichever service time it falls.
    case timeOfDay
    /// The offset (00:00:00:00 by default) is the start of the first service time; items
    /// follow at their planned offsets from there.
    case fromServiceStart

    var id: String { rawValue }

    var title: String {
        switch self {
        case .timeOfDay: return "Time of day"
        case .fromServiceStart: return "From service start"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PCORundownTimecodeMode(rawValue: raw) ?? .timeOfDay
    }
}

enum PCORundownNowMarker {
    /// What decided the highlighted row.
    enum Driver: Equatable {
        case pcoLive
        case timecode

        var title: String {
            switch self {
            case .pcoLive: return "PCO Live"
            case .timecode: return "Timecode"
            }
        }
    }

    struct Result: Equatable {
        let itemID: String
        let driver: Driver
    }

    /// One scheduled item in one service time, in seconds (after midnight, or after the
    /// service start).
    struct Slot: Equatable {
        let itemID: String
        let start: Int
        let lengthSeconds: Int
    }

    /// An item with no length is treated as lasting this long when it's the last one.
    static let lastItemMinimumSeconds = 60

    // MARK: Resolving

    /// The row to highlight, or nil for none. PCO LIVE counts only when its item is in
    /// `rows`; timecode only while `timecodeText` is locked.
    static func resolve(
        source: PCORundownNowMarkerSource,
        liveItemID: String?,
        timecodeText: String?,
        timecodeMode: PCORundownTimecodeMode,
        timecodeOffsetSeconds: Int,
        rows: [PCORundownRow],
        calendar: Calendar = .current
    ) -> Result? {
        if source.usesPCOLive,
           let liveItemID,
           rows.contains(where: { !$0.isHeader && $0.id == liveItemID }) {
            return Result(itemID: liveItemID, driver: .pcoLive)
        }
        guard source.usesTimecode,
              let timecodeText,
              let seconds = timecodeSeconds(timecodeText) else { return nil }

        let itemID: String?
        switch timecodeMode {
        case .timeOfDay:
            itemID = currentItemID(atSecondOfDay: seconds, rows: rows, calendar: calendar)
        case .fromServiceStart:
            itemID = currentItemID(elapsedSeconds: seconds - timecodeOffsetSeconds, rows: rows)
        }
        return itemID.map { Result(itemID: $0, driver: .timecode) }
    }

    /// Items before `currentID` in rundown order (headers left out).
    static func pastItemIDs(before currentID: String?, rows: [PCORundownRow]) -> Set<String> {
        guard let currentID else { return [] }
        var past: Set<String> = []
        for row in rows where !row.isHeader {
            if row.id == currentID { return past }
            past.insert(row.id)
        }
        return []
    }

    // MARK: Timecode

    /// Whole seconds in "HH:MM:SS:FF" (or ";FF" for drop frame); nil for the "--" placeholder
    /// or anything else that isn't timecode. Frames are dropped.
    static func timecodeSeconds(_ text: String) -> Int? {
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == ";" || $0 == "." })
        guard parts.count == 4 else { return nil }
        let numbers = parts.map { Int($0) }
        guard let hours = numbers[0], let minutes = numbers[1], let seconds = numbers[2],
              numbers[3] != nil,
              (0..<24).contains(hours), (0..<60).contains(minutes), (0..<60).contains(seconds) else {
            return nil
        }
        return hours * 3600 + minutes * 60 + seconds
    }

    /// "HH:MM:SS:FF" for an offset in seconds, for the settings field.
    static func timecodeText(seconds: Int) -> String {
        let clamped = max(0, min(seconds, 24 * 3600 - 1))
        return String(format: "%02d:%02d:%02d:00", clamped / 3600, (clamped / 60) % 60, clamped % 60)
    }

    // MARK: Schedule

    /// Time-of-day mode: the service time whose span contains `second`, then the item in it.
    static func currentItemID(atSecondOfDay second: Int, rows: [PCORundownRow], calendar: Calendar) -> String? {
        for slots in serviceSlots(rows: rows, calendar: calendar) {
            if let id = itemID(at: second, in: slots) { return id }
        }
        return nil
    }

    /// From-service-start mode: positions in the first service time, counted from its first item.
    static func currentItemID(elapsedSeconds: Int, rows: [PCORundownRow]) -> String? {
        guard elapsedSeconds >= 0,
              let first = serviceSlots(rows: rows, calendar: .current).first,
              let start = first.first?.start else { return nil }
        let relative = first.map { Slot(itemID: $0.itemID, start: $0.start - start, lengthSeconds: $0.lengthSeconds) }
        return itemID(at: elapsedSeconds, in: relative)
    }

    /// Each service time's items in start order (seconds after midnight), service times in
    /// the order they start.
    static func serviceSlots(rows: [PCORundownRow], calendar: Calendar) -> [[Slot]] {
        var byLabel: [String: [Slot]] = [:]
        for row in rows where !row.isHeader {
            for (label, date) in row.startDatesByLabel {
                let comps = calendar.dateComponents([.hour, .minute, .second], from: date)
                let second = (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)
                byLabel[label, default: []].append(
                    Slot(itemID: row.id, start: second, lengthSeconds: max(0, row.lengthSeconds ?? 0))
                )
            }
        }
        return byLabel.values
            .map { $0.sorted { $0.start < $1.start } }
            .filter { !$0.isEmpty }
            .sorted { ($0.first?.start ?? 0) < ($1.first?.start ?? 0) }
    }

    /// The last item that has started by `second`, while the service is still running (until
    /// the latest item end). Before the first item or after the end: nil.
    static func itemID(at second: Int, in slots: [Slot]) -> String? {
        guard let first = slots.first, let last = slots.last, second >= first.start else { return nil }
        let latestEnd = slots.map { $0.start + $0.lengthSeconds }.max() ?? last.start
        let end = max(latestEnd, last.start + lastItemMinimumSeconds)
        guard second < end else { return nil }
        return slots.last { $0.start <= second }?.itemID
    }
}

// MARK: - Planning Center LIVE

/// `GET …/plans/{id}/live?include=current_item_time`.
struct PCOLiveEnvelope: Decodable {
    struct Resource: Decodable {
        let id: String
        let relationships: [String: PCORelationship]?
    }

    let data: Resource?
    let included: [PCOIncluded]?
}

/// The item a LIVE controller is on, if a session is running.
struct PCOLiveCurrentItem: Equatable {
    let itemID: String?
    let startedAt: Date?

    static let notRunning = PCOLiveCurrentItem(itemID: nil, startedAt: nil)

    init(itemID: String?, startedAt: Date?) {
        self.itemID = itemID
        self.startedAt = startedAt
    }

    init(envelope: PCOLiveEnvelope) {
        guard case .single(let timeRef)? = envelope.data?.relationships?["current_item_time"]?.data,
              let itemTime = envelope.included?.first(where: { $0.type == "ItemTime" && $0.id == timeRef.id }),
              case .single(let itemRef)? = itemTime.relationships?["item"]?.data else {
            self = .notRunning
            return
        }
        var started: Date?
        if case .string(let raw)? = itemTime.attributes["live_start_at"] {
            started = Self.parse(raw)
        }
        self.init(itemID: itemRef.id, startedAt: started)
    }

    private static func parse(_ raw: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}

/// Polls LIVE for each plan a tile shows with a LIVE marker, once per plan however many
/// tiles show it, and only while one does.
@MainActor
final class PCOLiveStatusService: ObservableObject {
    static let shared = PCOLiveStatusService()

    static let pollInterval: TimeInterval = 5
    /// After a failed request (no LIVE for this plan, offline), wait longer.
    static let failureInterval: TimeInterval = 30

    @Published private(set) var currentItems: [String: PCOLiveCurrentItem] = [:]

    private var subscriberCounts: [String: Int] = [:]
    private var pollTasks: [String: Task<Void, Never>] = [:]
    var makeClient: () -> PCOClient = {
        let tokenStore = KeychainTokenStore()
        let oauth = OAuthService(clientID: PCOOAuthConfiguration.clientID, tokenStore: tokenStore)
        return PCOClient(oauthService: oauth, tokenStore: tokenStore)
    }

    static func key(serviceTypeID: String, planID: String) -> String {
        "\(serviceTypeID)|\(planID)"
    }

    func currentItem(serviceTypeID: String, planID: String) -> PCOLiveCurrentItem? {
        currentItems[Self.key(serviceTypeID: serviceTypeID, planID: planID)]
    }

    func subscribe(serviceTypeID: String, planID: String) {
        let key = Self.key(serviceTypeID: serviceTypeID, planID: planID)
        subscriberCounts[key, default: 0] += 1
        guard pollTasks[key] == nil else { return }
        pollTasks[key] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = await self.poll(key: key, serviceTypeID: serviceTypeID, planID: planID)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func unsubscribe(serviceTypeID: String, planID: String) {
        let key = Self.key(serviceTypeID: serviceTypeID, planID: planID)
        let remaining = max(0, (subscriberCounts[key] ?? 0) - 1)
        subscriberCounts[key] = remaining
        guard remaining == 0 else { return }
        subscriberCounts[key] = nil
        pollTasks[key]?.cancel()
        pollTasks[key] = nil
        currentItems[key] = nil
    }

    private func poll(key: String, serviceTypeID: String, planID: String) async -> TimeInterval {
        do {
            let current = try await makeClient().fetchLiveCurrentItem(serviceTypeID: serviceTypeID, planID: planID)
            guard subscriberCounts[key] != nil else { return Self.pollInterval }
            if currentItems[key] != current { currentItems[key] = current }
            return Self.pollInterval
        } catch is CancellationError {
            return Self.pollInterval
        } catch {
            guard subscriberCounts[key] != nil else { return Self.failureInterval }
            if currentItems[key] != .notRunning { currentItems[key] = .notRunning }
            return Self.failureInterval
        }
    }
}
