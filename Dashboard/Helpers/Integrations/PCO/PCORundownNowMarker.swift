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

/// `GET …/plans/{id}/live?include=current_item_time,next_item_time,controller`.
struct PCOLiveEnvelope: Decodable {
    struct Resource: Decodable {
        let id: String
        let attributes: [String: PCODynamic]?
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
        self = PCOLiveState(envelope: envelope).currentItem
    }
}

extension Notification.Name {
    /// LIVE moved to another item. userInfo: `PCOLiveStatusService.UserInfoKey`.
    static let pcoLiveItemChanged = Notification.Name("Relay.PCOLive.ItemChanged")
    /// The current LIVE item passed the end of its planned length.
    static let pcoLiveItemOverran = Notification.Name("Relay.PCOLive.ItemOverran")
}

/// Follows Planning Center LIVE for each plan something on this computer shows (a LIVE tile,
/// the rundown's "now" marker, a LIVE automation trigger): one poll per plan however many
/// subscribe, and only while one does. It changes LIVE only through `perform`, for a press on a
/// LIVE tile's buttons.
@MainActor
final class PCOLiveStatusService: ObservableObject {
    static let shared = PCOLiveStatusService()

    /// While LIVE is running, unless a subscriber asks for faster (down to `fastestInterval`).
    static let pollInterval: TimeInterval = 5
    static let fastestInterval: TimeInterval = 2
    /// While nobody is running LIVE for the plan.
    static let idleInterval: TimeInterval = 10
    /// After a failed request (no LIVE for this plan, offline, signed out).
    static let failureInterval: TimeInterval = 30
    /// The plan outline is fetched again after this long while LIVE runs.
    static let outlineMaxAge: TimeInterval = 120
    /// …and no sooner than this after the last fetch when LIVE lands on an unknown item.
    static let outlineMinRefetchInterval: TimeInterval = 20

    enum UserInfoKey {
        static let serviceTypeID = "serviceTypeID"
        static let planID = "planID"
        static let itemID = "itemID"
        static let title = "title"
        static let controllerName = "controllerName"
    }

    @Published private(set) var currentItems: [String: PCOLiveCurrentItem] = [:]
    @Published private(set) var states: [String: PCOLiveState] = [:]
    @Published private(set) var outlines: [String: PCOLivePlanOutline] = [:]
    /// When each plan's last poll succeeded, for the tiles' stale badge.
    @Published private(set) var lastSuccessAt: [String: Date] = [:]
    /// Why each plan's last poll failed, cleared on success.
    @Published private(set) var lastErrors: [String: String] = [:]

    /// The signed-in person, once a tile with LIVE buttons has asked.
    @Published private(set) var myPersonID: String?
    /// Plans with a button press on its way to Planning Center.
    @Published private(set) var busyKeys: Set<String> = []
    /// Why each plan's last button press didn't work; cleared by the next press or item.
    @Published private(set) var commandErrors: [String: String] = [:]

    /// Raised around each press, so a poll that began before it can't put the old item back
    /// (which would fire the automations for both items again).
    private var stateGenerations: [String: Int] = [:]
    /// A press isn't sent after waiting this long.
    static let commandDeadline: TimeInterval = 6
    /// A press trusts what the last check said for this long, and asks again after that.
    static let commandFreshness: TimeInterval = 2.5
    /// Waits before each look at whether a press took effect.
    var confirmDelays: [TimeInterval] = [0, 0.3, 0.7, 1.5]

    /// Subscriber token -> (plan key, wanted interval).
    private var subscriptions: [UUID: (key: String, interval: TimeInterval)] = [:]
    private var pollTasks: [String: Task<Void, Never>] = [:]
    private var overrunTasks: [String: Task<Void, Never>] = [:]
    private var outlineFetchedAt: [String: Date] = [:]

    var fetchState: (_ serviceTypeID: String, _ planID: String) async throws -> PCOLiveState = { serviceTypeID, planID in
        try await PCOLiveStatusService.makeDefaultClient().fetchLiveState(serviceTypeID: serviceTypeID, planID: planID)
    }
    var fetchOutline: (_ serviceTypeID: String, _ planID: String) async throws -> PCOLivePlanOutline = { serviceTypeID, planID in
        let itemsAndTimes = try await PCOLiveStatusService.makeDefaultClient().fetchItemsAndTimes(serviceTypeID: serviceTypeID, planID: planID)
        return PCOLivePlanOutline(itemsAndTimes: itemsAndTimes)
    }
    var fetchMyPersonID: () async throws -> String = {
        try await PCOLiveStatusService.makeDefaultClient().fetchMyPersonID()
    }
    var sendCommand: (_ command: PCOLiveCommand, _ serviceTypeID: String, _ planID: String, _ liveID: String, _ deadline: Date) async throws -> Void = {
        command, serviceTypeID, planID, liveID, deadline in
        try await PCOLiveStatusService.makeDefaultClient().sendLiveAction(
            command, serviceTypeID: serviceTypeID, planID: planID, liveID: liveID, deadline: deadline
        )
    }
    var now: () -> Date = Date.init

    static func makeDefaultClient() -> PCOClient {
        let tokenStore = KeychainTokenStore()
        let oauth = OAuthService(clientID: PCOOAuthConfiguration.clientID, tokenStore: tokenStore)
        return PCOClient(oauthService: oauth, tokenStore: tokenStore)
    }

    nonisolated static func key(serviceTypeID: String, planID: String) -> String {
        "\(serviceTypeID)|\(planID)"
    }

    nonisolated static func parts(of key: String) -> (serviceTypeID: String, planID: String)? {
        let parts = key.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    func currentItem(serviceTypeID: String, planID: String) -> PCOLiveCurrentItem? {
        currentItems[Self.key(serviceTypeID: serviceTypeID, planID: planID)]
    }

    func state(for key: String) -> PCOLiveState? { states[key] }
    func outline(for key: String) -> PCOLivePlanOutline? { outlines[key] }

    /// Starts following a plan; keep the token and pass it to `unsubscribe`.
    @discardableResult
    func subscribe(serviceTypeID: String, planID: String, interval: TimeInterval = pollInterval) -> UUID {
        let key = Self.key(serviceTypeID: serviceTypeID, planID: planID)
        let token = UUID()
        subscriptions[token] = (key, max(Self.fastestInterval, interval))
        if pollTasks[key] == nil {
            pollTasks[key] = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let wait = await self.pollOnce(key: key)
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
            }
        }
        return token
    }

    func unsubscribe(_ token: UUID) {
        guard let removed = subscriptions.removeValue(forKey: token) else { return }
        let key = removed.key
        guard !subscriptions.values.contains(where: { $0.key == key }) else { return }
        pollTasks[key]?.cancel()
        pollTasks[key] = nil
        overrunTasks[key]?.cancel()
        overrunTasks[key] = nil
        currentItems[key] = nil
        states[key] = nil
        outlines[key] = nil
        outlineFetchedAt[key] = nil
        lastSuccessAt[key] = nil
        lastErrors[key] = nil
        commandErrors[key] = nil
    }

    var subscribedKeys: Set<String> { Set(subscriptions.values.map(\.key)) }

    /// The fastest interval any subscriber of `key` asked for.
    func requestedInterval(for key: String) -> TimeInterval {
        subscriptions.values.filter { $0.key == key }.map(\.interval).min() ?? Self.pollInterval
    }

    /// One poll; returns how long to wait before the next.
    func pollOnce(key: String) async -> TimeInterval {
        guard let parts = Self.parts(of: key) else { return Self.failureInterval }
        guard !busyKeys.contains(key) else { return Self.fastestInterval }
        let generation = stateGenerations[key, default: 0]
        do {
            let state = try await fetchState(parts.serviceTypeID, parts.planID)
            guard subscribedKeys.contains(key) else { return Self.pollInterval }
            await refreshOutlineIfNeeded(key: key, parts: parts, state: state)
            guard subscribedKeys.contains(key) else { return Self.pollInterval }
            // A button press overtook this check: what it read may be from before the press.
            guard stateGenerations[key, default: 0] == generation else { return Self.fastestInterval }
            apply(state, for: key)
            lastSuccessAt[key] = now()
            if lastErrors[key] != nil { lastErrors[key] = nil }
            return state.isRunning ? requestedInterval(for: key) : max(Self.idleInterval, requestedInterval(for: key))
        } catch is CancellationError {
            return Self.pollInterval
        } catch {
            guard subscribedKeys.contains(key) else { return Self.failureInterval }
            lastErrors[key] = error.localizedDescription
            // Keep the last good state on screen (tiles dim it as stale); the rundown's marker
            // stops trusting it, as before.
            if currentItems[key] != .notRunning { currentItems[key] = .notRunning }
            return Self.failureInterval
        }
    }

    // MARK: Running LIVE

    func control(for key: String) -> PCOLiveControl? {
        states[key].map { PCOLiveControl(state: $0, myPersonID: myPersonID) }
    }

    /// Looks up who is signed in. Asked again whenever a tile with buttons appears, since the
    /// account can change.
    func refreshMyPersonID() async {
        guard let id = try? await fetchMyPersonID(), !Task.isCancelled else { return }
        if myPersonID != id { myPersonID = id }
    }

    /// Forgets who is signed in, after signing out.
    func forgetMyPersonID() {
        if myPersonID != nil { myPersonID = nil }
    }

    /// One press of a LIVE tile's button. `seen` is what the tile showed when it was pressed:
    /// if LIVE has moved or changed hands since, nothing is sent. LIVE's new item is read back
    /// and stored like any check, which is what fires "LIVE item changed" automations, so they
    /// run only for a move Planning Center confirms.
    func perform(_ command: PCOLiveCommand, for key: String, seen: PCOLiveState) async {
        guard let parts = Self.parts(of: key), !busyKeys.contains(key) else { return }
        let deadline = now().addingTimeInterval(Self.commandDeadline)
        busyKeys.insert(key)
        stateGenerations[key, default: 0] += 1
        commandErrors[key] = nil
        defer {
            stateGenerations[key, default: 0] += 1
            busyKeys.remove(key)
        }
        do {
            try await run(command, key: key, parts: parts, seen: seen, deadline: deadline)
        } catch {
            guard subscribedKeys.contains(key) else { return }
            commandErrors[key] = (error as? PCOLiveCommandError)?.errorDescription
                ?? "Couldn\u{2019}t reach Planning Center, so nothing was sent."
        }
    }

    private func run(
        _ command: PCOLiveCommand, key: String, parts: (serviceTypeID: String, planID: String),
        seen: PCOLiveState, deadline: Date
    ) async throws {
        let me: String
        if let myPersonID {
            me = myPersonID
        } else {
            me = try await fetchMyPersonID()
            myPersonID = me
        }

        let before: PCOLiveState
        if command.isMove, lastErrors[key] == nil, let known = states[key], let checkedAt = lastSuccessAt[key],
           now().timeIntervalSince(checkedAt) < Self.commandFreshness {
            before = known
        } else {
            before = try await readState(key: key, parts: parts)
        }

        switch command {
        case .next, .previous:
            guard before.controller?.personID == me else { throw PCOLiveCommandError.notInControl }
            guard before.currentItemID == seen.currentItemID, before.planTimeID == seen.planTimeID else {
                throw PCOLiveCommandError.liveAlreadyMoved
            }
        case .takeControl:
            // Planning Center only has a toggle: sending it now would give control away.
            if before.controller?.personID == me { return }
            guard before.controller?.personID == seen.controller?.personID else { throw PCOLiveCommandError.controllerChanged }
            guard before.canTakeControl || (before.controller == nil && before.canControl) else { throw PCOLiveCommandError.notAllowed }
        case .releaseControl:
            guard before.controller?.personID == me else { return }
        }

        func tookEffect(_ after: PCOLiveState) -> Bool {
            switch command {
            case .next, .previous:
                return after.currentItemID != before.currentItemID || after.planTimeID != before.planTimeID
                    || after.currentStartedAt != before.currentStartedAt
            case .takeControl: return after.controller?.personID == me
            case .releaseControl: return after.controller?.personID != me
            }
        }

        do {
            try await sendCommand(command, parts.serviceTypeID, parts.planID, before.liveID ?? parts.planID, deadline)
        } catch let error as PCOLiveCommandError {
            throw error
        } catch {
            // The connection failed on the way, so it may still have arrived: look, never resend.
        }

        for delay in confirmDelays {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            if let after = try? await readState(key: key, parts: parts), tookEffect(after) { return }
        }
        throw PCOLiveCommandError.unconfirmed
    }

    /// Reads and stores LIVE for a press.
    private func readState(key: String, parts: (serviceTypeID: String, planID: String)) async throws -> PCOLiveState {
        let state = try await fetchState(parts.serviceTypeID, parts.planID)
        guard subscribedKeys.contains(key) else { return state }
        await refreshOutlineIfNeeded(key: key, parts: parts, state: state)
        guard subscribedKeys.contains(key) else { return state }
        apply(state, for: key)
        lastSuccessAt[key] = now()
        if lastErrors[key] != nil { lastErrors[key] = nil }
        return state
    }

    private func refreshOutlineIfNeeded(key: String, parts: (serviceTypeID: String, planID: String), state: PCOLiveState) async {
        let current = outlines[key]
        let fetchedAt = outlineFetchedAt[key]
        let age = fetchedAt.map { now().timeIntervalSince($0) } ?? .infinity
        let knowsItems = [state.currentItemID, state.nextItemID].compactMap { $0 }.allSatisfy { current?.item($0) != nil }
        let needed = current == nil
            || (!knowsItems && age >= Self.outlineMinRefetchInterval)
            || (state.isRunning && age >= Self.outlineMaxAge)
        guard needed else { return }
        outlineFetchedAt[key] = now()
        if let outline = try? await fetchOutline(parts.serviceTypeID, parts.planID) {
            if outlines[key] != outline { outlines[key] = outline }
        }
    }

    /// Stores a poll's state and tells automation when LIVE moved.
    func apply(_ state: PCOLiveState, for key: String) {
        let previous = states[key]
        if previous != state { states[key] = state }
        if currentItems[key] != state.currentItem { currentItems[key] = state.currentItem }
        if let previous, previous.currentItemID != state.currentItemID, commandErrors[key] != nil { commandErrors[key] = nil }

        if let previous, previous.currentItemID != state.currentItemID, let itemID = state.currentItemID,
           let parts = Self.parts(of: key) {
            NotificationCenter.default.post(name: .pcoLiveItemChanged, object: nil, userInfo: [
                UserInfoKey.serviceTypeID: parts.serviceTypeID,
                UserInfoKey.planID: parts.planID,
                UserInfoKey.itemID: itemID,
                UserInfoKey.title: outlines[key]?.item(itemID)?.title ?? "",
                UserInfoKey.controllerName: state.controller?.name ?? ""
            ])
        }
        if previous?.currentItemID != state.currentItemID || previous?.currentStartedAt != state.currentStartedAt {
            scheduleOverrun(key: key, state: state)
        }
    }

    /// Posts `.pcoLiveItemOverran` when the current item reaches the end of its full length,
    /// if LIVE is still on it then.
    private func scheduleOverrun(key: String, state: PCOLiveState) {
        overrunTasks[key]?.cancel()
        overrunTasks[key] = nil
        guard let itemID = state.currentItemID, let startedAt = state.currentStartedAt,
              let parts = Self.parts(of: key) else { return }
        let length = outlines[key]?.item(itemID)?.lengthSeconds ?? state.currentItemTimeLength ?? 0
        guard length > 0 else { return }
        let localEnd = startedAt.addingTimeInterval(TimeInterval(length) - PCOClient.serverClockOffset)
        let delay = localEnd.timeIntervalSince(now())
        guard delay > -1 else { return } // Already over when first seen: not a new overrun.
        overrunTasks[key] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, let self, self.states[key]?.currentItemID == itemID else { return }
            NotificationCenter.default.post(name: .pcoLiveItemOverran, object: nil, userInfo: [
                UserInfoKey.serviceTypeID: parts.serviceTypeID,
                UserInfoKey.planID: parts.planID,
                UserInfoKey.itemID: itemID,
                UserInfoKey.title: self.outlines[key]?.item(itemID)?.title ?? ""
            ])
        }
    }
}
