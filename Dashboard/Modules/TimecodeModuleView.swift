//
//  TimecodeModuleView.swift
//  Relay
//
//  Created by David Bullard on 11/19/25.
//

import SwiftUI
import Combine
import CoreMIDI

struct TimecodeModuleView: View {
    @Binding var config: TimecodeModuleConfig

    @Environment(\.tileTextFormatting) private var tileTextFormatting
    @Environment(\.tileCornerRadius) private var tileCornerRadius

    var body: some View {
        // The readout observes the stream for this module's chosen MIDI source; changing
        // the source in settings swaps the stream.
        TimecodeReadout(
            channel: TimecodeService.shared.channel(forStoredSourceID: config.timecodeMIDISourceID),
            showHeader: config.showHeader,
            tileTextFormatting: tileTextFormatting,
            tileCornerRadius: tileCornerRadius
        )
        .id(config.timecodeMIDISourceID)
    }
}

/// The digits, frame rate and lock state for one timecode stream.
private struct TimecodeReadout: View {
    @ObservedObject var channel: TimecodeChannel
    let showHeader: Bool
    let tileTextFormatting: TileTextFormatting?
    let tileCornerRadius: CGFloat

    private var timecodeString: String { channel.timecodeString }
    private var isTimecodeLocked: Bool { channel.isLocked }
    private var frameRateLabel: String { channel.frameRateLabel }
    /// Last MTC frame time; only shown once lock drops, so it doesn't redraw per frame.
    private var lastFrameAt: Date? { channel.isLocked ? nil : channel.lastFrameAt }

    // MARK: - Text Formatting Helpers

    /// Base font size for this tile; other sizes are scaled from here.
    private var baseFontSize: CGFloat {
        CGFloat(tileTextFormatting?.fontSize ?? 24)
    }

    private var primaryFontWeight: Font.Weight {
        (tileTextFormatting?.fontWeight ?? .semibold).swiftUIFontWeight
    }

    private var resolvedPrimaryColor: Color {
        tileTextFormatting?.textColor?.swiftUIColor ?? Color.white
    }

    private var resolvedSecondaryColor: Color {
        resolvedPrimaryColor.opacity(0.7)
    }

    /// Resolved text alignment based on the tile's justification setting.
    private var resolvedTextAlignment: TextAlignment {
        switch tileTextFormatting?.justification ?? .leading {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }

    /// Resolved horizontal alignment for frames based on justification.
    private var resolvedHorizontalAlignment: Alignment {
        switch tileTextFormatting?.justification ?? .leading {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }

    /// Font for the main time display (big numbers).
    private var timeFont: Font {
        .system(size: baseFontSize * 1.3, weight: primaryFontWeight, design: .rounded)
    }

    /// Font for labels like "Timecode".
    private var sectionHeaderFont: Font {
        .system(size: baseFontSize * 0.85, weight: primaryFontWeight)
    }

    /// Font for secondary info like frame rate.
    private var captionFont: Font {
        .system(size: baseFontSize * 0.7, weight: .regular)
    }

    private func applyCapitalization(_ string: String) -> String {
        switch tileTextFormatting?.capitalization ?? .normal {
        case .normal:
            return string
        case .uppercase:
            return string.uppercased()
        case .lowercase:
            return string.lowercased()
        case .titlecase:
            return string.capitalized
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showHeader {
                HStack {
                    Text(applyCapitalization("Timecode"))
                        .font(sectionHeaderFont)
                        .foregroundStyle(resolvedSecondaryColor)

                    Spacer()
                }
            }

            ZStack(alignment: resolvedHorizontalAlignment) {
                Text("88:88:88:88")
                    .font(timeFont)
                    .monospacedDigit()
                    .opacity(0)
                Text(timecodeString)
                    .font(timeFont)
                    .monospacedDigit()
                    .foregroundStyle(resolvedPrimaryColor)
            }

            // Show detected frame rate when we know it and have lock.
            if isTimecodeLocked && frameRateLabel != "Unknown" {
                Text("\(frameRateLabel) fps")
                    .font(captionFont)
                    .foregroundStyle(resolvedSecondaryColor)
            }
        }
        .multilineTextAlignment(resolvedTextAlignment)
        .frame(maxWidth: .infinity, alignment: resolvedHorizontalAlignment)
        // Lost lock: the frozen digits stay but dim, with a badge in words. The service
        // drops lock 0.5 s after the last frame, so lock is the stale signal; lastUpdate is
        // only passed once unlocked so it doesn't change at frame rate.
        .liveDataStatus(
            isConnected: isTimecodeLocked,
            lastUpdate: isTimecodeLocked ? nil : lastFrameAt,
            staleAfter: nil,
            reason: isTimecodeLocked ? nil : "No timecode lock",
            badgeFont: captionFont
        )
        .clipShape(RoundedRectangle(cornerRadius: tileCornerRadius, style: .continuous))
    }
}

private struct TimecodeSettingsView: View {
    @Binding var config: TimecodeModuleConfig
    let onPersist: () -> Void

    @ObservedObject private var service = TimecodeService.shared

    /// The stored source when it isn't plugged in right now, so the picker still names it.
    private var missingStoredSourceID: Int? {
        let stored = config.timecodeMIDISourceID
        guard stored != -1 else { return nil }
        return service.sources.contains { Int($0.id) == stored } ? nil : stored
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Timecode")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("MIDI input", selection: Binding(
                get: { config.timecodeMIDISourceID },
                set: { newValue in
                    config.timecodeMIDISourceID = newValue
                    onPersist()
                }
            )) {
                Text("Automatic (all sources)").tag(-1)
                ForEach(service.sources) { src in
                    Text(src.name).tag(Int(src.id))
                }
                if let missing = missingStoredSourceID {
                    Text("Saved source (not connected)").tag(missing)
                }
            }

            Button("Refresh MIDI devices") {
                service.refreshSources()
            }
            .dashboardLinkButtonStyle()
        }
        .padding(.top, 6)
    }
}

enum TimecodeModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .timecode }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        let configBinding = Binding<TimecodeModuleConfig>(
            get: { module.wrappedValue.timecodeConfig ?? TimecodeModuleConfig.default() },
            set: { newValue in
                var updated = module.wrappedValue
                updated.timecodeConfig = newValue
                module.wrappedValue = updated
            }
        )
        return AnyView(TimecodeModuleView(config: configBinding))
    }

    static func settingsView(
        showsHeader: Binding<Bool>,
        onPersist: @escaping () -> Void
    ) -> AnyView {
        _ = showsHeader
        return AnyView(TimecodeModuleSettingsHost(
            config: .constant(TimecodeModuleConfig.default()),
            onPersist: onPersist
        ))
    }
}

struct TimecodeModuleSettingsHost: View {
    @Binding var config: TimecodeModuleConfig
    let onPersist: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Show title", isOn: Binding(
                get: { config.showHeader },
                set: { newValue in
                    config.showHeader = newValue
                    onPersist()
                }
            ))

            TimecodeSettingsView(config: $config, onPersist: onPersist)
        }
        .toggleStyle(.switch)
        .padding(.vertical, 6)
    }
}
