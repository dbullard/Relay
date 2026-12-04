//
//  WirelessHistoryView.swift
//  Relay
//
//  The wireless history sheet: battery and RF over time for each channel, and the event log.
//

import Charts
import SwiftUI
import UniformTypeIdentifiers

struct WirelessHistoryView: View {
    @ObservedObject var history: WirelessHistory
    /// The channels to show; nil shows every channel the history knows.
    let channelIDs: Set<String>?
    let title: String

    @Environment(\.dismiss) private var dismiss
    @State private var tab: Tab = .timeline
    @State private var exportDocument: VistaCSVDocument?
    @State private var isExporting = false

    private enum Tab: String, CaseIterable, Identifiable {
        case timeline = "Timeline"
        case events = "Events"
        var id: String { rawValue }
    }

    private static var secondary: Color {
        #if os(iOS)
        Color(uiColor: .secondaryLabel)
        #else
        Color.secondary
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Picker("View", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch tab {
            case .timeline: timeline
            case .events: eventList
            }
        }
        .padding(16)
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 460, idealHeight: 560)
        #endif
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: .commaSeparatedText,
            defaultFilename: "Wireless history \(Self.fileDate(Date()))"
        ) { _ in
            exportDocument = nil
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(spanText)
                    .font(.caption)
                    .foregroundStyle(Self.secondary)
            }
            Spacer()
            Button("Export CSV…") {
                exportDocument = VistaCSVDocument(csvText: history.log.csv(channelIDs: channelIDs))
                isExporting = true
            }
            .disabled(history.log.isEmpty)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private var spanText: String {
        guard let span = history.log.timeSpan else {
            return "History is recorded while Live mode is on, for the last 12 hours."
        }
        let start = span.lowerBound.formatted(date: .omitted, time: .shortened)
        return "Since \(start). Readings every 30 seconds while a transmitter is on; kept for 12 hours."
    }

    // MARK: Timeline

    private struct ChannelRow: Identifiable {
        let info: WirelessHistoryChannelInfo
        let samples: [WirelessHistorySample]
        var id: String { info.id }
    }

    private var channelRows: [ChannelRow] {
        history.log.channels.values
            .filter { channelIDs?.contains($0.id) ?? true }
            .compactMap { info in
                guard let samples = history.log.samples[info.id], !samples.isEmpty else { return nil }
                return ChannelRow(info: info, samples: samples)
            }
            .sorted {
                if $0.info.receiverName != $1.info.receiverName {
                    return $0.info.receiverName.localizedStandardCompare($1.info.receiverName) == .orderedAscending
                }
                return $0.info.channelIndex < $1.info.channelIndex
            }
    }

    @ViewBuilder
    private var timeline: some View {
        let rows = channelRows
        if rows.isEmpty {
            emptyState("No readings yet", detail: "Readings appear once a transmitter is on and Live mode is running.")
        } else {
            let domain = history.log.timeSpan ?? Date()...Date()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Spacer().frame(width: 170)
                        Text("Battery").frame(maxWidth: .infinity, alignment: .leading)
                        Text("RF").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Self.secondary)
                    .padding(.bottom, 6)
                    ForEach(rows) { row in
                        channelRowView(row, domain: domain)
                        Divider()
                    }
                }
            }
        }
    }

    private func channelRowView(_ row: ChannelRow, domain: ClosedRange<Date>) -> some View {
        let last = row.samples.last
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.info.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text("\(row.info.receiverName) · CH \(row.info.channelIndex)")
                    .font(.caption)
                    .foregroundStyle(Self.secondary)
                    .lineLimit(1)
                Text(lastReadingText(last))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Self.secondary)
                    .lineLimit(1)
            }
            .frame(width: 158, alignment: .leading)

            sparkline(row.samples, domain: domain, yDomain: 0...100, tint: .green) { $0.batteryPercent }
                .accessibilityLabel("\(row.info.name) battery history")
            sparkline(row.samples, domain: domain, yDomain: 0...5, tint: .blue) { $0.rfBars }
                .accessibilityLabel("\(row.info.name) RF history")
        }
        .padding(.vertical, 8)
    }

    private func lastReadingText(_ sample: WirelessHistorySample?) -> String {
        guard let sample else { return "" }
        var parts: [String] = []
        if let percent = sample.batteryPercent { parts.append("\(percent)%") }
        if let minutes = sample.batteryMinutes { parts.append(WirelessAlertEvaluator.durationText(minutes: minutes)) }
        if let bars = sample.rfBars { parts.append("RF \(bars)/5") }
        return parts.joined(separator: " · ")
    }

    /// Breaks the line where the transmitter was off (no reading for over two intervals).
    private func segments(_ samples: [WirelessHistorySample]) -> [(Int, WirelessHistorySample)] {
        var result: [(Int, WirelessHistorySample)] = []
        var segment = 0
        var previous: Date?
        for sample in samples {
            if let previous, sample.at.timeIntervalSince(previous) > history.log.sampleInterval * 2.5 {
                segment += 1
            }
            result.append((segment, sample))
            previous = sample.at
        }
        return result
    }

    private func sparkline(
        _ samples: [WirelessHistorySample],
        domain: ClosedRange<Date>,
        yDomain: ClosedRange<Int>,
        tint: Color,
        value: @escaping (WirelessHistorySample) -> Int?
    ) -> some View {
        let points = segments(samples).compactMap { segment, sample in
            value(sample).map { (segment, sample.at, $0) }
        }
        return Chart {
            ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                LineMark(
                    x: .value("Time", point.1),
                    y: .value("Value", point.2),
                    series: .value("Segment", point.0)
                )
                .interpolationMethod(.stepEnd)
                .foregroundStyle(tint)
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: yDomain)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(values: [yDomain.lowerBound, yDomain.upperBound]) { _ in
                AxisGridLine()
            }
        }
        .chartLegend(.hidden)
        .frame(height: 44)
        .frame(maxWidth: .infinity)
    }

    // MARK: Events

    private var filteredEvents: [WirelessHistoryEvent] {
        let receiverIDs = channelIDs.map { ids in
            Set(history.log.channels.values.filter { ids.contains($0.id) }.map(\.receiverID))
        }
        return history.log.events.reversed().filter { event in
            guard let channelIDs else { return true }
            if let channelID = event.channelID { return channelIDs.contains(channelID) }
            if let receiverID = event.receiverID { return receiverIDs?.contains(receiverID) ?? true }
            return true
        }
    }

    @ViewBuilder
    private var eventList: some View {
        let events = filteredEvents
        if events.isEmpty {
            emptyState("Nothing has happened yet", detail: "Transmitters turning on and off, receivers dropping off the network, and alerts show here.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(events) { event in
                        eventRow(event)
                    }
                }
            }
        }
    }

    private func eventRow(_ event: WirelessHistoryEvent) -> some View {
        let (icon, tint) = Self.style(for: event.kind)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(event.at.formatted(date: .omitted, time: .shortened))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Self.secondary)
                .frame(width: 64, alignment: .leading)
            Image(systemName: icon)
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.callout.weight(.medium))
                Text(event.detail)
                    .font(.caption)
                    .foregroundStyle(Self.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private static func style(for kind: WirelessHistoryEvent.Kind) -> (String, Color) {
        switch kind {
        case .transmitterOn: return ("power.circle.fill", .green)
        case .transmitterOff: return ("power.circle", .gray)
        case .receiverLost: return ("wifi.exclamationmark", .red)
        case .receiverBack: return ("wifi", .green)
        case .alert: return ("exclamationmark.triangle.fill", .orange)
        case .criticalAlert: return ("exclamationmark.octagon.fill", .red)
        }
    }

    private func emptyState(_ title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.callout.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(Self.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private static func fileDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return formatter.string(from: date)
    }
}
