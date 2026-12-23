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
            folder: support.appendingPathComponent("Relay/AutomationHistory", isDirectory: true)
        ), deviceNames: { ExternalDevicesStore.shared.devices.map(\.name) })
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
    /// The same thing happening again this soon adds to a count instead of writing a line.
    static let repeatWindow: TimeInterval = 60
    /// Once it has gone on for this many lines, each line covers `longRepeatWindow`.
    static let shortWindows = 10
    static let longRepeatWindow: TimeInterval = 600
    /// A result later than this after its action ran is from something else, such as a press
    /// of the node's own Send button.
    static let resultWindow: TimeInterval = 120

    private let file: AutomationHistoryFile
    private let clock: () -> Date
    private let deviceNames: @MainActor () -> [String]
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

    private struct RepeatKey: Hashable {
        let kind: AutomationHistoryRecord.Kind
        let nodeID: UUID?
        let outcome: AutomationActionOutcome?
        let subjectID: String?
    }

    private struct Repeats {
        var lastAt: Date
        /// The line being counted up, not written yet.
        var line: AutomationHistoryRecord?
        var linesWritten = 0
    }

    private struct LastRun {
        let runID: UUID?
        let nodeKey: String?
        let at: Date
    }

    private var repeats: [RepeatKey: Repeats] = [:]
    private var isSweepPlanned = false
    private var lastRuns: [UUID: LastRun] = [:]
    private var stoppedRuns: Set<UUID> = []

    private var dashboardID: String?
    private var isLive: Bool?
    private var isRunElsewhere = false
    private var isHeld = false
    private var isSandboxed = false
    private var isWatchingOverviewAlerts = false
    private var observers: [NSObjectProtocol] = []

    /// `deviceNames` are taken out of failure text.
    init(
        file: AutomationHistoryFile, clock: @escaping () -> Date = Date.init,
        deviceNames: @escaping @MainActor () -> [String] = { [] }
    ) {
        self.file = file
        self.clock = clock
        self.deviceNames = deviceNames
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: Relay itself

    /// Also starts listening for what actions report.
    @MainActor
    func appStarted() {
        note(.appStarted)
        guard observers.isEmpty else { return }
        observers = Self.resultNotifications.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                nonisolated(unsafe) let note = note
                MainActor.assumeIsolated { self?.noteResult(note) }
            }
        }
    }

    func appQuit() {
        lock.lock()
        defer { lock.unlock() }
        closeSpans()
        saveRepeats()
        write(AutomationHistoryRecord(at: clock(), kind: .appQuit))
    }

    /// The dashboard whose automations run here, nil when it has none.
    func setDashboard(_ id: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard id != dashboardID else { return }
        closeSpans()
        saveRepeats()
        dashboardID = id
    }

    /// These three are told the same thing over and over, so only a change is written.
    func liveModeChanged(isOn: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard isLive != isOn else { return }
        isLive = isOn
        closeSpans()
        write(AutomationHistoryRecord(at: clock(), kind: isOn ? .liveModeOn : .liveModeOff))
    }

    /// Whether another computer runs the automations.
    func holdChanged(isHeld held: Bool) {
        change(\.isRunElsewhere, to: held, .holdStarted, .holdEnded)
    }

    func automationsHeldChanged(isHeld held: Bool) {
        change(\.isHeld, to: held, .automationsHeld, .automationsResumed)
    }

    func sandboxChanged(isOn: Bool) {
        change(\.isSandboxed, to: isOn, .sandboxOn, .sandboxOff)
    }

    /// Whether any Wireless Overview tile is watching for alerts.
    func overviewAlertsWatching(_ isWatching: Bool) {
        change(\.isWatchingOverviewAlerts, to: isWatching, .overviewAlertsStarted, .overviewAlertsStopped)
    }

    func overviewAlert(kind: String, subjectID: String) {
        lock.lock()
        defer { lock.unlock() }
        write(AutomationHistoryRecord(at: clock(), kind: .overviewAlert, detail: kind, subjectID: subjectID))
    }

    private func change(
        _ state: ReferenceWritableKeyPath<AutomationHistory, Bool>, to isOn: Bool,
        _ on: AutomationHistoryRecord.Kind, _ off: AutomationHistoryRecord.Kind
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard self[keyPath: state] != isOn else { return }
        self[keyPath: state] = isOn
        write(AutomationHistoryRecord(at: clock(), kind: isOn ? on : off))
    }

    private func note(_ kind: AutomationHistoryRecord.Kind) {
        lock.lock()
        defer { lock.unlock() }
        write(AutomationHistoryRecord(at: clock(), kind: kind))
    }

    // MARK: Fires and actions

    /// A trigger fired. Returns the ID its actions are written with.
    @discardableResult
    func fired(nodeID: UUID) -> UUID {
        let runID = UUID()
        return count(AutomationHistoryRecord(at: clock(), kind: .fired, nodeID: nodeID, runID: runID)) ?? runID
    }

    /// A timer came due, but nothing is linked to it.
    func firedNothingLinked(nodeID: UUID) {
        count(AutomationHistoryRecord(at: clock(), kind: .firedNothingLinked, nodeID: nodeID))
    }

    func action(
        runID: UUID?, nodeID: UUID?, nodeKey: String?, outcome: AutomationActionOutcome,
        detail: String? = nil, subjectID: String? = nil
    ) {
        if outcome == .started, let nodeID { willRun(nodeID: nodeID, nodeKey: nodeKey, runID: runID) }
        count(AutomationHistoryRecord(
            at: clock(), kind: .action, nodeID: nodeID, nodeKey: nodeKey, runID: runID,
            outcome: outcome, detail: detail, subjectID: subjectID))
    }

    /// Results name only their node, so this is how they find the fire that ran it.
    func willRun(nodeID: UUID, nodeKey: String?, runID: UUID?) {
        lock.lock()
        defer { lock.unlock() }
        lastRuns[nodeID] = LastRun(runID: runID, nodeKey: nodeKey, at: clock())
    }

    func runID(of nodeID: UUID) -> UUID? { recentRun(of: nodeID)?.runID }

    private func recentRun(of nodeID: UUID) -> LastRun? {
        lock.lock()
        defer { lock.unlock() }
        guard let run = lastRuns[nodeID],
              (0...Self.resultWindow).contains(clock().timeIntervalSince(run.at)) else { return nil }
        return run
    }

    /// A Delay or Repeater was cut short. Branches that waited side by side make one line.
    func stoppedWaiting(runID: UUID?) {
        lock.lock()
        defer { lock.unlock() }
        if let runID {
            if stoppedRuns.count > 500 { stoppedRuns.removeAll() }
            guard stoppedRuns.insert(runID).inserted else { return }
        }
        write(AutomationHistoryRecord(at: clock(), kind: .stoppedWaiting, runID: runID))
    }

    // MARK: Results

    @MainActor
    private static let successNotifications: [Notification.Name] = [
        ActionNodeNotifications.consoleActionSucceeded,
        ActionNodeNotifications.proPresenterTriggerSucceeded,
        ActionNodeNotifications.appControlSucceeded,
        ActionNodeNotifications.smartLightSucceeded
    ]

    @MainActor
    private static let resultNotifications = ConnectionHealthCenter.failureNotifications + successNotifications
        + [ActionNodeNotifications.consoleActionStarted]

    /// Writes what an action reported. Success text is never saved: it can hold an address.
    @MainActor
    func noteResult(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let nodeID = info[ActionNodeUserInfoKeys.nodeId] as? UUID
        let run = nodeID.flatMap { recentRun(of: $0) }
        let status = info[ActionNodeUserInfoKeys.runStatus] as? GraphActionRunStatus
        let outcome: AutomationActionOutcome
        var detail: String?
        if let failure = ConnectionHealthCenter.failure(from: note, at: clock()) {
            outcome = .failed
            detail = AutomationHistoryScrubber.scrub(failure.message, names: deviceNames())
        } else if note.name == ActionNodeNotifications.consoleActionStarted {
            outcome = .started
        } else if Self.successNotifications.contains(note.name) {
            outcome = .sent
        } else if case .succeeded? = status {
            outcome = .sent
        } else {
            return
        }
        action(
            runID: run?.runID, nodeID: nodeID, nodeKey: run?.nodeKey, outcome: outcome, detail: detail,
            subjectID: (info[ActionNodeUserInfoKeys.externalDeviceId] as? UUID)?.uuidString)
    }

    // MARK: Repeats

    /// Writes the first of something at once and counts the ones right after it. Returns the
    /// run ID of the line it ended up in.
    @discardableResult
    private func count(_ record: AutomationHistoryRecord) -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        let key = RepeatKey(kind: record.kind, nodeID: record.nodeID, outcome: record.outcome, subjectID: record.subjectID)
        guard var known = repeats[key], (0...Self.repeatWindow).contains(record.at.timeIntervalSince(known.lastAt)) else {
            if let line = repeats[key]?.line { write(line) }
            repeats[key] = Repeats(lastAt: record.at)
            write(record)
            return record.runID
        }
        known.lastAt = record.at
        let window = known.linesWritten < Self.shortWindows ? Self.repeatWindow : Self.longRepeatWindow
        if var line = known.line, record.at.timeIntervalSince(line.at) < window {
            line.repeats = (line.repeats ?? 1) + 1
            line.until = record.at
            line.detail = record.detail
            known.line = line
        } else {
            if let line = known.line {
                write(line)
                known.linesWritten += 1
            }
            known.line = record
            planSweep()
        }
        repeats[key] = known
        return known.line?.runID
    }

    private func saveRepeats(quietSince limit: Date = .distantFuture) {
        for (key, known) in repeats where known.lastAt < limit {
            guard let line = known.line else { continue }
            write(line)
            repeats[key]?.line = nil
            repeats[key]?.linesWritten += 1
        }
    }

    /// Writes the last count once something stops repeating.
    private func planSweep() {
        guard !isSweepPlanned else { return }
        isSweepPlanned = true
        queue.asyncAfter(deadline: .now() + Self.repeatWindow + 1) { [weak self] in
            guard let self else { return }
            lock.lock()
            defer { lock.unlock() }
            isSweepPlanned = false
            saveRepeats(quietSince: clock().addingTimeInterval(-Self.repeatWindow))
            if repeats.values.contains(where: { $0.line != nil }) { planSweep() }
        }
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

    /// Call with `lock` held, so lines reach the file in the order they happened.
    private func write(_ record: AutomationHistoryRecord) {
        var record = record
        record.dashboardID = dashboardID
        queue.async { [file, record] in file.append([record]) }
    }

    /// Saves what's still open and waits until it's on disk.
    func flush() {
        lock.lock()
        for id in Array(openSpans.keys) {
            guard var open = openSpans[id] else { continue }
            save(&open, id: id)
            openSpans[id] = open
        }
        saveRepeats()
        lock.unlock()
        waitForWrites()
    }

    // MARK: Reading

    /// What happened between two moments, up to now. Reads files, so call it off the main thread.
    func records(from: Date, to: Date) -> [AutomationHistoryRecord] {
        flush()
        return queue.sync { file.records(from: from, to: to) }
    }

    /// When the history begins, or nil when there is none. Reads a file too.
    func began() -> Date? { queue.sync { file.began() } }

    // MARK: Clear History

    /// Deletes everything recorded so far, including what isn't saved yet. Recording carries
    /// on. False when some of it couldn't be deleted.
    func clear() async -> Bool {
        await withCheckedContinuation { done in forgetAll { done.resume(returning: $0) } }
    }

    private func forgetAll(then finished: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        openSpans.removeAll()
        changes.removeAll()
        repeats.removeAll()
        // A result that comes in later mustn't point to a fire that is gone.
        lastRuns.removeAll()
        stoppedRuns.removeAll()
        // Written again the next time Relay says it.
        isLive = nil
        // Queued with `lock` held: after every line from before, ahead of every line after.
        queue.async { [file] in finished(file.clear()) }
    }

    func savedBytes() async -> Int {
        await withCheckedContinuation { done in
            queue.async { [file] in done.resume(returning: file.savedBytes()) }
        }
    }

    func waitForWrites() {
        queue.sync {}
    }
}
