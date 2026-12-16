//
//  AutomationHistory.swift
//  Relay
//
//  Remembers what automations did, so "why didn't my battery alert fire on Sunday?" has an
//  answer on Monday. It only watches: nothing here decides whether a trigger fires or an action
//  runs.
//

import Foundation

/// Safe to call from any thread. Turns what happens into lines, and writes them on its own
/// queue.
nonisolated final class AutomationHistory: @unchecked Sendable {
    /// Nil on iPad, in unit tests and in tutorial capture runs.
    static let shared: AutomationHistory? = {
        #if os(macOS)
        guard !FileSharedValueStorage.isTestHost(), !FileSharedValueStorage.isTutorialCaptureRun(),
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return AutomationHistory(file: AutomationHistoryFile(
            folder: support.appendingPathComponent("Relay/AutomationHistory", isDirectory: true)))
        #else
        return nil
        #endif
    }()

    /// How often a stretch of checks is saved while its readings move, so a crash loses little.
    static let checkpointInterval: TimeInterval = 600
    /// A longer gap between checks means the Mac slept or Relay was busy: what happened then
    /// isn't known.
    static let longestCheckGap: TimeInterval = 30
    /// A trigger that changes its answer more often than this in `checkpointInterval` gets one
    /// "changing" line instead.
    static let mostChanges = 10

    private let file: AutomationHistoryFile
    private let clock: () -> Date
    private let queue = DispatchQueue(label: "relay.automation.history", qos: .utility)
    /// Guards everything below.
    private let lock = NSLock()

    private struct OpenSpan {
        let nodeKey: String
        var span: AutomationCheckSpan
        var savedTo: Date?
        /// The lowest or highest reading moved since it was saved.
        var hasMoved = false
    }

    private struct Changes {
        var since: Date
        var count = 0
    }

    private var openSpans: [UUID: OpenSpan] = [:]
    private var changes: [UUID: Changes] = [:]
    private var today: DateInterval?

    init(file: AutomationHistoryFile, clock: @escaping () -> Date = Date.init) {
        self.file = file
        self.clock = clock
    }

    // MARK: Checks

    /// Takes what every watched trigger concluded in one check. A trigger that's no longer in
    /// the list is done being watched.
    func noteChecks(_ checks: [GraphTriggerCheck], at now: Date) {
        lock.lock()
        defer { lock.unlock() }
        if today.map({ now < $0.start || now >= $0.end }) ?? true {
            // Each day's file holds everything about that day.
            closeSpans()
            today = Calendar.current.dateInterval(of: .day, for: now)
        }
        var watched = Set<UUID>(minimumCapacity: checks.count)
        for check in checks where watched.insert(check.nodeId).inserted {
            note(check, at: now)
        }
        if openSpans.count > watched.count {
            for id in openSpans.keys where !watched.contains(id) {
                close(id)
                changes[id] = nil
            }
        }
    }

    private func note(_ check: GraphTriggerCheck, at now: Date) {
        let id = check.nodeId
        if var open = openSpans[id], continues(open, with: check, at: now) {
            open.span.to = now
            if let reading = check.reading {
                if reading < open.span.lowest ?? .infinity { open.span.lowest = reading; open.hasMoved = true }
                if reading > open.span.highest ?? -.infinity { open.span.highest = reading; open.hasMoved = true }
            }
            let isDue = now.timeIntervalSince(open.savedTo ?? open.span.from) >= Self.checkpointInterval
            if isDue, open.savedTo == nil || open.hasMoved { save(&open, id: id) }
            openSpans[id] = open
            return
        }
        close(id)
        var change = changes[id] ?? Changes(since: now)
        if !(0..<Self.checkpointInterval).contains(now.timeIntervalSince(change.since)) { change = Changes(since: now) }
        change.count += 1
        changes[id] = change
        openSpans[id] = OpenSpan(nodeKey: check.groupKey, span: AutomationCheckSpan(
            state: change.count > Self.mostChanges ? .changing : check.state,
            from: now, to: now, lowest: check.reading, highest: check.reading, limit: check.limit))
    }

    private func continues(_ open: OpenSpan, with check: GraphTriggerCheck, at now: Date) -> Bool {
        guard (0...Self.longestCheckGap).contains(now.timeIntervalSince(open.span.to)),
              open.nodeKey == check.groupKey, open.span.limit == check.limit else { return false }
        if open.span.state == .changing, let since = changes[check.nodeId]?.since {
            return now.timeIntervalSince(since) < Self.checkpointInterval
        }
        return open.span.state == check.state
    }

    private func save(_ open: inout OpenSpan, id: UUID) {
        guard open.savedTo != open.span.to else { return }
        open.savedTo = open.span.to
        open.hasMoved = false
        write(AutomationHistoryRecord(at: open.span.to, kind: .check, nodeID: id, nodeKey: open.nodeKey, check: open.span))
    }

    private func close(_ id: UUID) {
        guard var open = openSpans.removeValue(forKey: id) else { return }
        save(&open, id: id)
    }

    private func closeSpans() {
        for id in Array(openSpans.keys) { close(id) }
    }

    // MARK: Writing

    private func write(_ record: AutomationHistoryRecord) {
        queue.async { [file] in file.append([record]) }
    }

    /// Saves what's still open and waits until it's on disk.
    func flush() {
        lock.lock()
        for id in Array(openSpans.keys) {
            guard var open = openSpans[id] else { continue }
            save(&open, id: id)
            openSpans[id] = open
        }
        lock.unlock()
        waitForWrites()
    }

    func waitForWrites() {
        queue.sync {}
    }
}
