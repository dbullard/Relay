//
//  PCOLiveSession.swift
//  Relay
//
//  Planning Center Services LIVE read through the documented API: which item a LIVE
//  controller is on, what's next, who's running it, and the timing maths a LIVE tile shows.
//  Relay moves LIVE on or takes control only when someone presses a LIVE tile's buttons
//  (`PCOLiveStatusService.perform`).
//

import Foundation

// MARK: - LIVE state

/// One poll of `GET …/plans/{id}/live?include=current_item_time,next_item_time,controller`.
struct PCOLiveState: Equatable {
    struct Controller: Equatable {
        let personID: String
        let name: String
        let photoURL: String?
    }

    /// The item the controller is on; nil when no session is running.
    let currentItemID: String?
    /// When the current item started (LIVE's recorded start, server time).
    let currentStartedAt: Date?
    /// The service time LIVE is running.
    let planTimeID: String?
    /// The item time's own length, used when the plan's item has none.
    let currentItemTimeLength: Int?
    let nextItemID: String?
    let controller: Controller?
    /// What the signed-in person is allowed to do in LIVE. True while nobody controls it too,
    /// so it doesn't say who's in control: `controller` does.
    let canControl: Bool
    let canTakeControl: Bool
    /// The LIVE resource's own id, for its actions.
    let liveID: String?

    var isRunning: Bool { currentItemID != nil }

    static let notRunning = PCOLiveState(
        currentItemID: nil, currentStartedAt: nil, planTimeID: nil, currentItemTimeLength: nil,
        nextItemID: nil, controller: nil, canControl: false, canTakeControl: false
    )

    /// The older, smaller view the rundown's "now" marker uses.
    var currentItem: PCOLiveCurrentItem {
        PCOLiveCurrentItem(itemID: currentItemID, startedAt: currentStartedAt)
    }

    init(
        currentItemID: String?, currentStartedAt: Date?, planTimeID: String?, currentItemTimeLength: Int?,
        nextItemID: String?, controller: Controller?, canControl: Bool, canTakeControl: Bool, liveID: String? = nil
    ) {
        self.currentItemID = currentItemID
        self.currentStartedAt = currentStartedAt
        self.planTimeID = planTimeID
        self.currentItemTimeLength = currentItemTimeLength
        self.nextItemID = nextItemID
        self.controller = controller
        self.canControl = canControl
        self.canTakeControl = canTakeControl
        self.liveID = liveID
    }

    /// Missing pieces read as "not there", never as an error: the response shape isn't
    /// pinned down for every case (a plan nobody has run, a finished session).
    init(envelope: PCOLiveEnvelope) {
        let attributes = envelope.data?.attributes ?? [:]
        let included = envelope.included ?? []

        func includedResource(_ relationship: String, type: String) -> PCOIncluded? {
            guard case .single(let ref)? = envelope.data?.relationships?[relationship]?.data else { return nil }
            return included.first { $0.type == type && $0.id == ref.id }
        }
        func singleID(_ resource: PCOIncluded?, _ relationship: String) -> String? {
            guard case .single(let ref)? = resource?.relationships?[relationship]?.data else { return nil }
            return ref.id
        }

        let currentTime = includedResource("current_item_time", type: "ItemTime")
        let nextTime = includedResource("next_item_time", type: "ItemTime")
        let currentItemID = singleID(currentTime, "item")

        var controller: Controller?
        if let person = includedResource("controller", type: "Person") {
            let name = PCOLiveState.text(person.attributes["full_name"])
                ?? [PCOLiveState.text(person.attributes["first_name"]), PCOLiveState.text(person.attributes["last_name"])]
                    .compactMap { $0 }.joined(separator: " ")
            let photo = PCOLiveState.text(person.attributes["photo_thumbnail_url"])
                ?? PCOLiveState.text(person.attributes["photo_url"])
            controller = Controller(
                personID: person.id,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                photoURL: photo
            )
        }

        self.init(
            currentItemID: currentItemID,
            currentStartedAt: currentItemID == nil ? nil : PCOLiveState.date(currentTime?.attributes["live_start_at"]),
            planTimeID: currentItemID == nil ? nil : singleID(currentTime, "plan_time"),
            currentItemTimeLength: PCOLiveState.int(currentTime?.attributes["length"]),
            nextItemID: currentItemID == nil ? nil : singleID(nextTime, "item"),
            controller: controller,
            canControl: PCOLiveState.bool(attributes["can_control"]),
            canTakeControl: PCOLiveState.bool(attributes["can_take_control"]),
            liveID: envelope.data?.id
        )
    }

    // MARK: Attribute helpers

    static func text(_ value: PCODynamic?) -> String? {
        guard case .string(let raw)? = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func int(_ value: PCODynamic?) -> Int? {
        switch value {
        case .int(let number)?: return number
        case .double(let number)?: return Int(number)
        case .string(let raw)?: return Int(raw)
        default: return nil
        }
    }

    static func bool(_ value: PCODynamic?) -> Bool {
        if case .bool(let flag)? = value { return flag }
        return false
    }

    static func date(_ value: PCODynamic?) -> Date? {
        guard let raw = text(value) else { return nil }
        return parseDate(raw)
    }

    static func parseDate(_ raw: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }
}

// MARK: - Running LIVE

/// What a LIVE tile's buttons ask Planning Center to do.
enum PCOLiveCommand: Equatable {
    case next, previous, takeControl, releaseControl

    var isMove: Bool { self == .next || self == .previous }

    /// The documented action under `…/live/{id}/`. Control has only a toggle, so `perform`
    /// reads who has it first.
    var action: String {
        switch self {
        case .next: return "go_to_next_item"
        case .previous: return "go_to_previous_item"
        case .takeControl, .releaseControl: return "toggle_control"
        }
    }
}

/// Who controls LIVE, as the signed-in person sees it.
enum PCOLiveControl: Equatable {
    /// Relay hasn't learned who is signed in yet.
    case unknown
    case mine
    case nobody(canTake: Bool)
    case someoneElse(name: String, canTake: Bool)

    init(state: PCOLiveState, myPersonID: String?) {
        guard let myPersonID else {
            self = .unknown
            return
        }
        guard let controller = state.controller else {
            self = .nobody(canTake: state.canControl || state.canTakeControl)
            return
        }
        if controller.personID == myPersonID {
            self = .mine
        } else {
            self = .someoneElse(name: controller.name.isEmpty ? "Someone else" : controller.name,
                                canTake: state.canTakeControl)
        }
    }
}

enum PCOLiveCommandError: LocalizedError, Equatable {
    case notInControl
    case notAllowed
    case liveAlreadyMoved
    case controllerChanged
    /// Planning Center was slow, so the press was dropped before it was sent.
    case tooLate
    case refused(status: Int)
    /// Sent, but LIVE doesn't show it: it may or may not have worked.
    case unconfirmed

    var errorDescription: String? {
        switch self {
        case .notInControl: return "You don\u{2019}t control LIVE any more, so nothing was moved."
        case .notAllowed: return "Your Planning Center account can\u{2019}t take control of this LIVE."
        case .liveAlreadyMoved: return "LIVE had already moved, so this press was ignored."
        case .controllerChanged: return "Someone else took control first. Check who\u{2019}s running LIVE."
        case .tooLate: return "Planning Center was too slow, so this press wasn\u{2019}t sent."
        case .refused(let status):
            switch status {
            case 401, 403: return "Planning Center refused. Check that you\u{2019}re allowed to control LIVE."
            case 404: return "Planning Center has no LIVE to control for this plan."
            case 429: return "Planning Center asked Relay to slow down. Wait a moment, then press again."
            default: return "Planning Center refused (error \(status)). LIVE hasn\u{2019}t moved."
            }
        case .unconfirmed: return "Couldn\u{2019}t confirm that. Check LIVE before pressing again."
        }
    }
}

// MARK: - Plan outline

/// The plan's items and service times, enough for LIVE's titles and timings. Fetched once
/// when a LIVE tile or trigger starts following a plan, and again when LIVE lands on an item
/// it doesn't know (the plan was edited) or the outline gets old.
struct PCOLivePlanOutline: Equatable {
    struct Item: Equatable {
        let id: String
        let title: String
        /// Planning Center's item type ("song", "media", "item", "header").
        let type: String
        let lengthSeconds: Int
        let detail: String
        /// "pre", "during" (default) or "post".
        let position: String

        var isHeader: Bool { type.lowercased() == "header" }
    }

    struct ServiceTime: Equatable {
        let id: String
        let name: String
        let startsAt: Date?
        /// When LIVE started this service time, once it has.
        let liveStartsAt: Date?
        /// Items in plan order (headers and excluded items left out).
        let itemIDs: [String]
        /// Item ID -> planned start.
        let plannedStarts: [String: Date]
    }

    let items: [Item]
    let serviceTimes: [ServiceTime]
    let fetchedAt: Date

    func item(_ id: String?) -> Item? {
        guard let id else { return nil }
        return items.first { $0.id == id }
    }

    func serviceTime(_ id: String?) -> ServiceTime? {
        guard let id else { return nil }
        return serviceTimes.first { $0.id == id }
    }

    /// The service time an item is in when LIVE doesn't say: the first that has it.
    func serviceTime(containing itemID: String?) -> ServiceTime? {
        guard let itemID else { return nil }
        return serviceTimes.first { $0.itemIDs.contains(itemID) }
    }

    init(items: [Item], serviceTimes: [ServiceTime], fetchedAt: Date) {
        self.items = items
        self.serviceTimes = serviceTimes
        self.fetchedAt = fetchedAt
    }

    init(itemsAndTimes: PCOClient.ItemsAndTimes, fetchedAt: Date = Date()) {
        var items: [Item] = []
        for resource in itemsAndTimes.items.data {
            let attr = resource.attributes
            let title = (attr.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = (attr.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            items.append(Item(
                id: resource.id,
                title: title.isEmpty ? "Untitled" : title,
                type: attr.item_type ?? "",
                lengthSeconds: max(0, attr.length ?? 0),
                detail: detail,
                position: (attr.service_position ?? "during").lowercased()
            ))
        }

        // Item -> the service times it's in (excluded item times left out).
        var timesByItem: [String: Set<String>] = [:]
        for included in itemsAndTimes.items.included ?? [] where included.type == "ItemTime" {
            if case .bool(true)? = included.attributes["exclude"] { continue }
            guard case .single(let itemRef)? = included.relationships?["item"]?.data,
                  case .single(let timeRef)? = included.relationships?["plan_time"]?.data else { continue }
            timesByItem[itemRef.id, default: []].insert(timeRef.id)
        }
        let hasItemTimes = !timesByItem.isEmpty

        var serviceTimes: [ServiceTime] = []
        for planTime in itemsAndTimes.planTimes.data {
            let attr = planTime.attributes
            if let type = attr.time_type?.lowercased(), type != "service" { continue }
            let inTime = items.filter { item in
                !item.isHeader && (!hasItemTimes || timesByItem[item.id]?.contains(planTime.id) == true)
            }
            let startsAt = attr.starts_at.flatMap(PCOLiveState.parseDate)
            let planned = startsAt.map { start in
                PCOItemSchedule.plannedStarts(
                    inTime.map { PCOItemSchedule.Entry(itemID: $0.id, position: $0.position, lengthSeconds: $0.lengthSeconds) },
                    serviceStart: start
                )
            } ?? [:]
            serviceTimes.append(ServiceTime(
                id: planTime.id,
                name: (attr.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                startsAt: startsAt,
                liveStartsAt: attr.live_starts_at.flatMap(PCOLiveState.parseDate),
                itemIDs: inTime.map(\.id),
                plannedStarts: planned
            ))
        }
        serviceTimes.sort { ($0.startsAt ?? .distantFuture) < ($1.startsAt ?? .distantFuture) }
        self.init(items: items, serviceTimes: serviceTimes, fetchedAt: fetchedAt)
    }
}

// MARK: - Timing

/// How a LIVE tile counts down the current item (the same choices Planning Center offers).
enum PCOLiveCountdownMode: String, Codable, CaseIterable, Identifiable {
    /// The item's whole planned length from when it started, even if the service runs long.
    case fullItemLength
    /// Until the item's planned end in this service time.
    case endItemOnTime
    /// Until the item must end for the service to finish on time, given the items still to go.
    case endServiceOnTime

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullItemLength: return "Full item length"
        case .endItemOnTime: return "End item on time"
        case .endServiceOnTime: return "End service on time"
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = PCOLiveCountdownMode(rawValue: raw) ?? .fullItemLength
    }
}

/// What a LIVE tile shows at one moment. Times are in seconds; negative remaining is overrun.
struct PCOLiveReadout: Equatable {
    struct Entry: Equatable {
        let id: String
        let title: String
        let type: String
        let lengthSeconds: Int
        let detail: String
    }

    let current: Entry?
    let next: Entry?
    /// Seconds left on the countdown; negative once the item runs over. Nil when the item
    /// has no length (or no plan times for an "on time" mode).
    let remainingSeconds: Int?
    /// Seconds since the current item started.
    let itemElapsedSeconds: Int?
    let serviceTimeName: String?
    /// Since the service time started (LIVE's start, else its planned start).
    let serviceElapsedSeconds: Int?
    /// Until the service's planned end.
    let serviceRemainingSeconds: Int?
    /// When the service will end at this rate: now + what's left of this item + the rest.
    let projectedEnd: Date?
    /// Projected end minus planned end: positive is running long.
    let driftSeconds: Int?

    var isOverrun: Bool { (remainingSeconds ?? 0) < 0 }
}

enum PCOLiveClock {
    /// `now` should already be in server time (`Date() + PCOClient.serverClockOffset`).
    static func readout(
        state: PCOLiveState,
        outline: PCOLivePlanOutline?,
        mode: PCOLiveCountdownMode,
        now: Date
    ) -> PCOLiveReadout? {
        guard let currentID = state.currentItemID else { return nil }

        let currentItem = outline?.item(currentID)
        let serviceTime = outline?.serviceTime(state.planTimeID) ?? outline?.serviceTime(containing: currentID)
        let length = (currentItem?.lengthSeconds).flatMap { $0 > 0 ? $0 : nil }
            ?? state.currentItemTimeLength.flatMap { $0 > 0 ? $0 : nil }

        let nextID = state.nextItemID ?? serviceTime.flatMap { time in
            time.itemIDs.firstIndex(of: currentID).flatMap { index in
                index + 1 < time.itemIDs.count ? time.itemIDs[index + 1] : nil
            }
        }

        func entry(_ id: String?, fallbackLength: Int? = nil) -> PCOLiveReadout.Entry? {
            guard let id else { return nil }
            let item = outline?.item(id)
            return PCOLiveReadout.Entry(
                id: id,
                title: item?.title ?? "Item \(id)",
                type: item?.type ?? "",
                lengthSeconds: item?.lengthSeconds ?? fallbackLength ?? 0,
                detail: item?.detail ?? ""
            )
        }

        let itemElapsed = state.currentStartedAt.map { Int(now.timeIntervalSince($0).rounded(.down)) }
        let fullRemaining: Int? = {
            guard let length, let itemElapsed else { return nil }
            return length - itemElapsed
        }()

        // What's still to come in this service time after the current item.
        let laterItems: [PCOLivePlanOutline.Item] = {
            guard let serviceTime, let outline, let index = serviceTime.itemIDs.firstIndex(of: currentID) else { return [] }
            return serviceTime.itemIDs[(index + 1)...].compactMap { outline.item($0) }
        }()
        let laterDuring = laterItems.filter { $0.position != "post" && $0.position != "pre" }
        let laterSeconds = laterDuring.reduce(0) { $0 + $1.lengthSeconds }

        let plannedEnd = serviceTime.flatMap { plannedServiceEnd($0, outline: outline) }

        let remaining: Int?
        switch mode {
        case .fullItemLength:
            remaining = fullRemaining
        case .endItemOnTime:
            if let start = serviceTime?.plannedStarts[currentID], let length {
                remaining = Int(start.addingTimeInterval(TimeInterval(length)).timeIntervalSince(now).rounded(.down))
            } else {
                remaining = fullRemaining
            }
        case .endServiceOnTime:
            if let plannedEnd, currentItem?.position != "post", currentItem?.position != "pre" {
                remaining = Int(plannedEnd.timeIntervalSince(now).rounded(.down)) - laterSeconds
            } else {
                remaining = fullRemaining
            }
        }

        let serviceStart = serviceTime?.liveStartsAt ?? serviceTime?.startsAt
        let projectedEnd: Date? = {
            guard plannedEnd != nil || serviceTime != nil else { return nil }
            let thisItemLeft = max(0, fullRemaining ?? 0)
            return now.addingTimeInterval(TimeInterval(thisItemLeft + laterSeconds))
        }()

        return PCOLiveReadout(
            current: entry(currentID, fallbackLength: length),
            next: entry(nextID),
            remainingSeconds: remaining,
            itemElapsedSeconds: itemElapsed,
            serviceTimeName: serviceTime.flatMap(Self.serviceTimeLabel),
            serviceElapsedSeconds: serviceStart.map { Int(now.timeIntervalSince($0).rounded(.down)) },
            serviceRemainingSeconds: plannedEnd.map { Int($0.timeIntervalSince(now).rounded(.down)) },
            projectedEnd: projectedEnd,
            driftSeconds: {
                guard let plannedEnd, let projectedEnd else { return nil }
                return Int(projectedEnd.timeIntervalSince(plannedEnd).rounded())
            }()
        )
    }

    /// The end of the last "during" item, as planned.
    static func plannedServiceEnd(_ time: PCOLivePlanOutline.ServiceTime, outline: PCOLivePlanOutline?) -> Date? {
        guard let outline else { return nil }
        var end: Date?
        for id in time.itemIDs {
            guard let item = outline.item(id), item.position != "pre", item.position != "post",
                  let start = time.plannedStarts[id] else { continue }
            let itemEnd = start.addingTimeInterval(TimeInterval(item.lengthSeconds))
            if end == nil || itemEnd > end! { end = itemEnd }
        }
        return end
    }

    /// "4:05", "1:02:03", or "+0:12" for overrun when `signed`.
    /// The service time's name, or its start time when it has none (Planning Center leaves
    /// most service times unnamed).
    static func serviceTimeLabel(_ time: PCOLivePlanOutline.ServiceTime) -> String? {
        serviceTimeLabel(time, timeZone: .current, locale: .current)
    }

    static func serviceTimeLabel(_ time: PCOLivePlanOutline.ServiceTime, timeZone: TimeZone, locale: Locale) -> String? {
        let name = time.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        guard let start = time.startsAt else { return nil }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: start)
    }

    static func format(seconds: Int, signed: Bool = false) -> String {
        let magnitude = abs(seconds)
        let hours = magnitude / 3600
        let minutes = (magnitude / 60) % 60
        let secs = magnitude % 60
        let body = hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
        if seconds < 0 { return (signed ? "+" : "-") + body }
        return body
    }
}
