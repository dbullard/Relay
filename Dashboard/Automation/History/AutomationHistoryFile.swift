//
//  AutomationHistoryFile.swift
//  Relay
//
//  The automation history on disk: one file a day, one JSON record a line, kept 14 days.
//

import Foundation

/// Not thread-safe: use it from one queue.
nonisolated final class AutomationHistoryFile: @unchecked Sendable {
    static let keepDays = 14
    static let maxBytesPerDay = 2_000_000

    private let folder: URL
    private let calendar: Calendar
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private static let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private struct Day {
        let url: URL
        var bytes: Int
        var isFull: Bool
    }

    /// The day written last. Nearly every line goes to it.
    private var openDay: Day?

    init(folder: URL, calendar: Calendar = .current) {
        self.folder = folder
        self.calendar = calendar
        encoder.outputFormatting = .sortedKeys
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Self.dates))
        }
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            return try Self.dates.parse(container.decode(String.self))
        }
    }

    // MARK: Writing

    /// Adds records to the file of the day each one happened. A full disk or a missing folder
    /// loses history and nothing else.
    func append(_ records: [AutomationHistoryRecord]) {
        var pending = Data()
        func write() {
            defer { pending.removeAll(keepingCapacity: true) }
            guard !pending.isEmpty, let day = openDay else { return }
            if !Self.add(pending, to: day.url) { openDay = nil }
        }
        for record in records {
            let url = fileURL(for: record.at)
            if openDay?.url != url {
                write()
                openDay = open(url)
                deleteOldDays(before: record.at)
            }
            guard var day = openDay, !day.isFull, var line = line(record) else { continue }
            if day.bytes + line.count > Self.maxBytesPerDay {
                day.isFull = true
                line = self.line(AutomationHistoryRecord(at: record.at, kind: .dayFull)) ?? Data()
            }
            day.bytes += line.count
            openDay = day
            pending.append(line)
        }
        write()
    }

    /// Deletes every day. False when some of it is still there.
    @discardableResult
    func clear() -> Bool {
        openDay = nil
        for day in days() { try? FileManager.default.removeItem(at: day.url) }
        return days().isEmpty
    }

    func savedBytes() -> Int {
        days().reduce(0) { total, day in
            let attributes = try? FileManager.default.attributesOfItem(atPath: day.url.path)
            return total + ((attributes?[.size] as? Int) ?? 0)
        }
    }

    private func line(_ record: AutomationHistoryRecord) -> Data? {
        guard var data = try? encoder.encode(record) else { return nil }
        data.append(0x0A)
        return data
    }

    private func open(_ url: URL) -> Day {
        try? FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Day(url: url, bytes: 0, isFull: false) }
        defer { try? handle.close() }
        let bytes = Int((try? handle.seekToEnd()) ?? 0)
        try? handle.seek(toOffset: UInt64(max(0, bytes - 400)))
        let tail = (try? handle.readToEnd()) ?? Data()
        let lastLine = tail.split(separator: 0x0A).last.map { Data($0) } ?? Data()
        let last = try? decoder.decode(AutomationHistoryRecord.self, from: lastLine)
        // A crash can leave half a line. Ending it keeps the next one readable.
        if !tail.isEmpty, tail.last != 0x0A { _ = Self.add(Data([0x0A]), to: url) }
        return Day(url: url, bytes: bytes, isFull: last?.kind == .dayFull)
    }

    private static func add(_ data: Data, to url: URL) -> Bool {
        if !FileManager.default.fileExists(atPath: url.path) {
            return FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return false }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    // MARK: Reading

    /// What happened between two moments, oldest first. A stretch of checks counts when any of
    /// it falls between them.
    func records(from: Date, to: Date) -> [AutomationHistoryRecord] {
        let firstDay = calendar.startOfDay(for: from), lastDay = calendar.startOfDay(for: to)
        var found: [AutomationHistoryRecord] = []
        var spans: [SpanKey: Int] = [:]
        for day in days() where day.start >= firstDay && day.start <= lastDay {
            guard let data = try? Data(contentsOf: day.url) else { continue }
            for line in data.split(separator: 0x0A) {
                guard let record = try? decoder.decode(AutomationHistoryRecord.self, from: Data(line)) else { continue }
                guard (record.check?.from ?? record.at) <= to, (record.until ?? record.at) >= from else { continue }
                guard let span = record.check else {
                    found.append(record)
                    continue
                }
                let key = SpanKey(nodeID: record.nodeID, state: span.state, from: span.from)
                if let index = spans[key] {
                    found[index] = record
                } else {
                    spans[key] = found.count
                    found.append(record)
                }
            }
        }
        // The sort keeps the file's order for lines with the same time.
        return found.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    private struct SpanKey: Hashable {
        let nodeID: UUID?
        let state: AutomationCheckState
        let from: Date
    }

    /// When the first thing still saved happened.
    func began() -> Date? {
        for day in days() {
            guard let line = (try? Data(contentsOf: day.url))?.split(separator: 0x0A).first,
                  let record = try? decoder.decode(AutomationHistoryRecord.self, from: Data(line)) else { continue }
            return record.check?.from ?? record.at
        }
        return nil
    }

    // MARK: Days

    private func fileURL(for date: Date) -> URL {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let name = String(format: "%04d-%02d-%02d.jsonl", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return folder.appendingPathComponent(name)
    }

    /// Oldest first. Anything else in the folder is left alone.
    private func days() -> [(start: Date, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".jsonl") else { return nil }
            let parts = name.dropLast(6).split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  fileURL(for: start).lastPathComponent == name else { return nil }
            return (start, folder.appendingPathComponent(name))
        }
        .sorted { $0.start < $1.start }
    }

    private func deleteOldDays(before date: Date) {
        guard let oldest = calendar.date(byAdding: .day, value: -(Self.keepDays - 1), to: calendar.startOfDay(for: date)) else { return }
        for day in days() where day.start < oldest { try? FileManager.default.removeItem(at: day.url) }
    }
}
