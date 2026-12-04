//
//  WirelessFrequencyConflictsView.swift
//  Relay
//
//  The popover listing frequency conflicts.
//

import SwiftUI

struct WirelessFrequencyConflictsView: View {
    let conflicts: [WirelessFrequencyConflict]
    let minimumSpacingKHz: Int
    let intermodMarginKHz: Int

    private static var secondary: Color {
        #if os(iOS)
        Color(uiColor: .secondaryLabel)
        #else
        Color.secondary
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Frequency conflicts")
                    .font(.headline)
                Text("Channels closer than \(minimumSpacingKHz) kHz, and intermod products within \(intermodMarginKHz) kHz of a channel.")
                    .font(.caption)
                    .foregroundStyle(Self.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(conflicts) { conflict in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: icon(conflict))
                                .foregroundStyle(.orange)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(conflict.title)
                                    .font(.callout.weight(.medium))
                                Text(conflict.detail)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(Self.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(maxHeight: 360)
            Text("Coordinate new frequencies in Shure Wireless Workbench or Sennheiser WSM, then set them on the receivers and transmitters.")
                .font(.caption2)
                .foregroundStyle(Self.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 380)
    }

    private func icon(_ conflict: WirelessFrequencyConflict) -> String {
        switch conflict.kind {
        case .tooClose: return "arrow.left.and.right"
        case .intermod: return "waveform.path"
        }
    }
}
