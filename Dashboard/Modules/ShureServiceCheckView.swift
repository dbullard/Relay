//
//  ShureServiceCheckView.swift
//  Relay
//
//  The Shure Overview's battery-check chip text and the popover listing every mic.
//

import SwiftUI

/// What the summary-bar chip says about a battery-check report.
struct ShureServiceCheckSummary: Equatable {
    enum Tone: Equatable { case good, warning, bad, neutral }

    let chipText: String
    let systemImage: String
    let tone: Tone

    init(report: ShureServiceReadinessReport, formatTime: (Date) -> String = WirelessAlertEvaluator.shortTime) {
        let problems = report.rows.filter(\.status.isProblem)
        if report.rows.isEmpty {
            chipText = "No mics on"
            systemImage = "battery.0percent"
            tone = .neutral
        } else if !problems.isEmpty {
            chipText = "\(problems.count) to check"
            systemImage = "exclamationmark.triangle.fill"
            let isSerious = problems.contains {
                switch $0.status {
                case .short, .receiverOffline: return true
                default: return false
                }
            }
            tone = isSerious ? .bad : .warning
        } else if report.waitingCount == report.rows.count {
            chipText = "Checking batteries"
            systemImage = "hourglass"
            tone = .neutral
        } else {
            chipText = "Lasts to \(formatTime(report.target.endsAt))"
            systemImage = "checkmark.circle.fill"
            tone = .good
        }
    }

    var tint: Color {
        switch tone {
        case .good: return .green
        case .warning: return .orange
        case .bad: return .red
        case .neutral: return .gray
        }
    }
}

struct ShureServiceCheckView: View {
    @ObservedObject var viewModel: ShureOverviewViewModel

    private static var secondary: Color {
        #if os(iOS)
        Color(uiColor: .secondaryLabel)
        #else
        Color.secondary
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let report = viewModel.readiness {
                header(report)
                Divider()
                if report.rows.isEmpty {
                    Text("No mic transmitters are on yet.")
                        .font(.callout)
                        .foregroundStyle(Self.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(report.rows) { row in
                                rowView(row)
                            }
                        }
                    }
                    .frame(maxHeight: 360)
                }
                if report.rows.contains(where: { if case .noEstimate = $0.status { return true } else { return false } }) {
                    Text("Some receivers only report a battery percentage, so their time left can't be checked.")
                        .font(.caption)
                        .foregroundStyle(Self.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("No service to check against.")
                    .font(.callout)
                    .foregroundStyle(Self.secondary)
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private func header(_ report: ShureServiceReadinessReport) -> some View {
        let end = WirelessAlertEvaluator.shortTime(report.target.endsAt)
        let source: String = {
            switch report.target.source {
            case .planningCenter(let label): return "End of the \(label) service in Planning Center."
            case .fixedTime: return "Fixed end time, set in this tile's settings."
            }
        }()
        return VStack(alignment: .leading, spacing: 4) {
            Text("Battery check")
                .font(.headline)
            Text(report.reserveMinutes > 0
                 ? "Mics need to last until \(end), plus \(report.reserveMinutes) min to spare."
                 : "Mics need to last until \(end).")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Text(source)
                .font(.caption)
                .foregroundStyle(Self.secondary)
        }
    }

    private func rowView(_ row: ShureServiceReadinessRow) -> some View {
        let (text, color) = statusText(row.status)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Text("\(row.deviceName) · CH \(row.channelIndex)")
                    .font(.caption)
                    .foregroundStyle(Self.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(text)
                .font(.caption.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(color)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func statusText(_ status: ShureServiceReadinessStatus) -> (String, Color) {
        switch status {
        case .lasts(let runsOutAt):
            return ("Lasts · runs out about \(WirelessAlertEvaluator.shortTime(runsOutAt))", .green)
        case .short(let runsOutAt, let shortBy):
            return ("Runs out about \(WirelessAlertEvaluator.shortTime(runsOutAt)) · needs \(shortBy) min more", .red)
        case .noEstimate(let percent, let isLow):
            let amount = percent.map { "Battery \($0)%" } ?? "Battery on"
            return ("\(amount) · no time estimate", isLow ? .orange : Self.secondary)
        case .assignedButOff:
            return ("Assigned, transmitter off", .orange)
        case .receiverOffline:
            return ("Receiver offline", .red)
        case .waiting:
            return ("Waiting for data", Self.secondary)
        }
    }
}
