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

    var body: some View {
        // The readout observes the stream for this module's chosen source (a MIDI input, an
        // LTC audio input or another Relay device); changing the source swaps the stream.
        TimecodeReadout(
            channel: channel,
            showHeader: config.showHeader,
            tileTextFormatting: tileTextFormatting
        )
        .id(config.streamID)
    }

    private var channel: TimecodeChannel { config.resolvedChannel }
}

extension TimecodeModuleConfig {
    /// Identifies the chosen stream; changes when the source does.
    var streamID: String {
        if let deviceID = linkSourceDeviceID { return "link:\(deviceID)" }
        #if os(macOS)
        if let ltc = ltcInput { return ltc.storedValue }
        #endif
        return "midi:\(timecodeMIDISourceID)"
    }

    /// The stream for the chosen source: another Relay device, an LTC input or MIDI.
    @MainActor
    var resolvedChannel: TimecodeChannel {
        if let deviceID = linkSourceDeviceID {
            return LinkTimecodeHub.shared.channel(forDeviceID: deviceID, name: linkSourceName)
        }
        #if os(macOS)
        if let ltc = ltcInput {
            return LTCInputService.shared.channel(for: ltc)
        }
        #endif
        return TimecodeService.shared.channel(forStoredSourceID: timecodeMIDISourceID)
    }
}

/// The digits, frame rate and lock state for one timecode stream.
private struct TimecodeReadout: View {
    @ObservedObject var channel: TimecodeChannel
    let showHeader: Bool
    let tileTextFormatting: TileTextFormatting?

    private var timecodeString: String { channel.timecodeString }
    private var isTimecodeLocked: Bool { channel.isLocked }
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
                // The lost-lock badge sits beside the title rather than over it, or under the
                // title when the module is too narrow for both. It takes no room while locked.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        headerTitle
                        Spacer(minLength: 0)
                        lockBadge
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        headerTitle
                        lockBadge
                    }
                }
            }

            readout
        }
        .multilineTextAlignment(resolvedTextAlignment)
        .frame(maxWidth: .infinity, alignment: resolvedHorizontalAlignment)
        // Relay-link and LTC channels only redraw (and LTC only captures) while a tile shows it.
        .onAppear { channel.displayAppeared() }
        .onDisappear { channel.displayDisappeared() }
    }

    private var headerTitle: some View {
        Text(applyCapitalization("Timecode"))
            .font(sectionHeaderFont)
            .foregroundStyle(resolvedSecondaryColor)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var lockBadge: some View {
        LiveDataStatusHeaderBadge(
            isConnected: isTimecodeLocked,
            lastUpdate: isTimecodeLocked ? nil : lastFrameAt,
            staleAfter: nil,
            reason: isTimecodeLocked ? nil : channel.unlockedReason,
            font: captionFont
        )
    }

    /// The digits and frame rate: dimmed while lock is lost.
    private var readout: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: resolvedHorizontalAlignment) {
                // Both lines shrink together, so the digits never wrap in a narrow module.
                Text("88:88:88:88")
                    .font(timeFont)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .opacity(0)
                Text(timecodeString)
                    .font(timeFont)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .foregroundStyle(resolvedPrimaryColor)
            }

            // The detected frame rate while locked, plus the stream's state ("Freewheel",
            // "Stopped").
            if isTimecodeLocked, let caption = TimecodeReadoutCaption.text(rate: channel.frameRate, note: channel.statusNote) {
                Text(caption)
                    .font(captionFont)
                    .foregroundStyle(resolvedSecondaryColor)
            }
        }
        .frame(maxWidth: .infinity, alignment: resolvedHorizontalAlignment)
        // Lost lock: the frozen digits stay but dim, with a badge in words (in the header
        // when there is one, otherwise over the digits). The service drops lock 0.5 s after
        // the last frame, so lock is the stale signal; lastUpdate is only passed once
        // unlocked so it doesn't change at frame rate.
        .liveDataStatus(
            isConnected: isTimecodeLocked,
            lastUpdate: isTimecodeLocked ? nil : lastFrameAt,
            staleAfter: nil,
            reason: isTimecodeLocked ? nil : channel.unlockedReason,
            badgeFont: captionFont,
            showsBadge: !showHeader
        )
    }
}

/// The line under a timecode readout: the rate, then the stream's state.
enum TimecodeReadoutCaption {
    static func text(rate: TimecodeRate?, note: String?) -> String? {
        let parts = [rate?.displayName, note].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The frame rate a timecode stream is running at, read from the timecode itself: there is
/// nothing to choose. Only observes the channel, so it never starts an LTC input.
struct TimecodeFrameRateRow: View {
    @ObservedObject var channel: TimecodeChannel

    static func text(for rate: TimecodeRate?) -> String {
        rate.map { "\($0.displayName) · detected" } ?? "Waiting for timecode"
    }

    var body: some View {
        ModuleSettingsRow("Frame rate") {
            Text(Self.text(for: channel.frameRate))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

/// The source picker for a timecode stream: a Timecode tile's settings, and the PCO
/// rundown's current-item marker.
struct TimecodeSettingsView: View {
    @Binding var config: TimecodeModuleConfig
    /// A caption over the rows, for hosts that don't put them in a ModuleSettingsSection.
    var title: String? = nil
    let onPersist: () -> Void

    @ObservedObject private var service = TimecodeService.shared
    @ObservedObject private var hub = LinkTimecodeHub.shared
    #if os(macOS)
    @ObservedObject private var ltcInputs = LTCInputService.shared

    /// The stored LTC input when it isn't plugged in right now.
    private var missingLTCDeviceUID: String? {
        guard let uid = config.ltcDeviceUID else { return nil }
        return ltcInputs.devices.contains { $0.uid == uid } ? nil : uid
    }
    #endif

    /// The stored source when it isn't plugged in right now, so the picker still names it.
    private var missingStoredSourceID: Int? {
        let stored = config.timecodeMIDISourceID
        guard stored != -1 else { return nil }
        return service.sources.contains { Int($0.id) == stored } ? nil : stored
    }

    /// The followed Relay device when it isn't sharing right now.
    private var missingLinkSourceID: String? {
        guard let id = config.linkSourceDeviceID else { return nil }
        return hub.availableSources.contains { $0.deviceID == id } ? nil : id
    }

    /// Picker tags: "midi:<id>" (-1 = Automatic), "ltcdev:<device UID>" or "link:<deviceID>".
    private var selection: Binding<String> {
        Binding(
            get: {
                if let id = config.linkSourceDeviceID { return "link:\(id)" }
                #if os(macOS)
                if let uid = config.ltcInput?.deviceUID { return "ltcdev:\(uid)" }
                #endif
                return "midi:\(config.timecodeMIDISourceID)"
            },
            set: { tag in
                if tag.hasPrefix("link:") {
                    let id = String(tag.dropFirst("link:".count))
                    config.linkSourceDeviceID = id
                    config.linkSourceName = hub.availableSources.first { $0.deviceID == id }?.name
                        ?? config.linkSourceName
                } else if tag.hasPrefix("ltcdev:") {
                    let uid = String(tag.dropFirst("ltcdev:".count))
                    config.linkSourceDeviceID = nil
                    config.linkSourceName = nil
                    if config.ltcDeviceUID != uid {
                        config.ltcChannel = 0
                    }
                    config.ltcDeviceUID = uid
                    #if os(macOS)
                    config.ltcDeviceName = ltcInputs.devices.first { $0.uid == uid }?.name ?? config.ltcDeviceName
                    #endif
                } else if let midi = Int(tag.dropFirst("midi:".count)) {
                    config.linkSourceDeviceID = nil
                    config.linkSourceName = nil
                    config.ltcDeviceUID = nil
                    config.ltcDeviceName = nil
                    config.ltcChannel = nil
                    config.timecodeMIDISourceID = midi
                }
                onPersist()
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ModuleSettingsRow("Source") {
                Picker("Source", selection: selection) {
                    Section("MIDI") {
                        Text("Automatic (all sources)").tag("midi:-1")
                        ForEach(service.sources) { src in
                            Text(src.name).tag("midi:\(src.id)")
                        }
                        if let missing = missingStoredSourceID {
                            Text("Saved source (not connected)").tag("midi:\(missing)")
                        }
                    }
                    #if os(macOS)
                    Section("Audio (LTC)") {
                        ForEach(ltcInputs.devices) { device in
                            Text(device.name).tag("ltcdev:\(device.uid)")
                        }
                        if let missing = missingLTCDeviceUID {
                            Text("\(config.ltcDeviceName ?? "Saved input") (not connected)").tag("ltcdev:\(missing)")
                        }
                    }
                    #endif
                    if !hub.availableSources.isEmpty || missingLinkSourceID != nil {
                        Section("Relay link") {
                            ForEach(hub.availableSources) { source in
                                Text(source.name).tag("link:\(source.deviceID)")
                            }
                            if let missing = missingLinkSourceID {
                                Text("\(config.linkSourceName ?? "Saved device") (not sharing)").tag("link:\(missing)")
                            }
                        }
                    }
                }
                .labelsHidden()
            }

            #if os(macOS)
            if config.linkSourceDeviceID == nil, let uid = config.ltcInput?.deviceUID {
                ModuleSettingsRow("Channel") {
                    LTCChannelPicker(deviceUID: uid, channel: Binding(
                        get: { config.ltcChannel ?? 0 },
                        set: { newValue in
                            config.ltcChannel = newValue
                            onPersist()
                        }
                    ))
                    .labelsHidden()
                    .fixedSize()
                }
                ModuleSettingsFootnote("Reads SMPTE LTC from this input channel. Relay listens only while a tile shows it.")
            }
            #endif

            if hub.availableSources.isEmpty && config.linkSourceDeviceID == nil {
                ModuleSettingsFootnote("To follow another Relay device's timecode, choose a source under Timecode in its Linked Computers settings.")
            }

            Button("Refresh devices") {
                service.refreshSources()
                #if os(macOS)
                ltcInputs.refreshDevices()
                #endif
            }
            .dashboardLinkButtonStyle()
        }
        #if os(macOS)
        .onAppear { ltcInputs.refreshDevices() }
        #endif
    }
}

#if os(macOS)
/// The channel choice under an LTC audio input.
struct LTCChannelPicker: View {
    let deviceUID: String
    @Binding var channel: Int

    @ObservedObject private var inputs = LTCInputService.shared

    var body: some View {
        let count = inputs.devices.first { $0.uid == deviceUID }?.channelCount ?? 0
        Picker("Channel", selection: $channel) {
            ForEach(0..<max(count, channel + 1, 1), id: \.self) { index in
                Text("\(index + 1)").tag(index)
            }
        }
    }
}
#endif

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
}

struct TimecodeModuleSettingsHost: View {
    @Binding var config: TimecodeModuleConfig
    let onPersist: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection("General") {
                Toggle("Show title", isOn: Binding(
                    get: { config.showHeader },
                    set: { newValue in
                        config.showHeader = newValue
                        onPersist()
                    }
                ))
            }

            ModuleSettingsSection("Source") {
                TimecodeSettingsView(config: $config, onPersist: onPersist)
                TimecodeFrameRateRow(channel: config.resolvedChannel)
                    .id(config.streamID)
            }
        }
    }
}
