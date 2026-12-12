//
//  TimeModuleView.swift
//  Relay
//
//  Created by David Bullard on 11/19/25.
//

import SwiftUI
import Combine

struct TimeModuleView: View {
    @Binding var config: TimeModuleConfig
    let moduleID: UUID
    let isLiveMode: Bool

    private var selectedMode: TimeDisplayMode {
        TimeDisplayMode(rawValue: config.modeRaw) ?? .clock
    }
    enum TimeDisplayMode: String, CaseIterable, Identifiable, Codable {
        case clock
        case countdown
        case timer

        var title: String {
            switch self {
            case .clock:      return "Clock"
            case .countdown:  return "Countdown"
            case .timer:      return "Timer"
            }
        }
        /// Whether the tile draws a title in this mode, which is what "Show title" controls.
        var showsTitle: Bool { self != .clock }
        var id: String { rawValue }
    }

    @Environment(\.tileTextFormatting) private var tileTextFormatting
    @Environment(\.dashboardIsTextInputActive) private var isTextInputActive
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
            .monospacedDigit()
    }

    /// Font for labels like "Countdown", "Timer", "Stopwatch".
    private var sectionHeaderFont: Font {
        .system(size: baseFontSize * 0.85, weight: primaryFontWeight)
    }

    /// Font for secondary info like the date, duration label, etc.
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

    // Clock
    @State private var now: Date = Date()
    @State private var clockTimeString: String = "--:--"
    @State private var clockDateString: String = ""

    private let sharedTick = SharedSecondTicker.shared.publisher

    private struct CountdownRuntimeState {
        var remainingSeconds: Int
        /// Seconds past zero; the countdown keeps running into overrun.
        var overrunSeconds: Int = 0
        var isRunning: Bool
        /// When a running countdown reaches zero. Time is derived from this, so ticks
        /// skipped while typing, off-screen or with the ticker paused don't lose time.
        var endDate: Date?
    }

    private struct TimerRuntimeState {
        var elapsedSeconds: Int
        var isRunning: Bool
        /// When a running timer would have started from zero (now − elapsed).
        var startDate: Date?
    }

    private final class CountdownRuntimeStore {
        static let shared = CountdownRuntimeStore()

        private var states: [UUID: CountdownRuntimeState] = [:]

        func state(for moduleID: UUID) -> CountdownRuntimeState? {
            states[moduleID]
        }

        func setState(_ state: CountdownRuntimeState, for moduleID: UUID) {
            states[moduleID] = state
        }
    }

    private final class TimerRuntimeStore {
        static let shared = TimerRuntimeStore()

        private var states: [UUID: TimerRuntimeState] = [:]

        func state(for moduleID: UUID) -> TimerRuntimeState? {
            states[moduleID]
        }

        func setState(_ state: TimerRuntimeState, for moduleID: UUID) {
            states[moduleID] = state
        }
    }

    // DateFormatter cache (DateFormatter is expensive to create; do NOT allocate it in `body`).
    private final class FormatterCache {
        static let shared = FormatterCache()
        private init() {}

        private var timeFormatters: [String: DateFormatter] = [:]
        private var dateFormatters: [String: DateFormatter] = [:]

        func timeFormatter(format: String, locale: Locale, timeZone: TimeZone) -> DateFormatter {
            if let existing = timeFormatters[format] {
                existing.locale = locale
                existing.timeZone = timeZone
                return existing
            }
            let df = DateFormatter()
            df.locale = locale
            df.timeZone = timeZone
            df.dateFormat = format
            timeFormatters[format] = df
            return df
        }

        func dateFormatter(format: String, locale: Locale, timeZone: TimeZone) -> DateFormatter {
            if let existing = dateFormatters[format] {
                existing.locale = locale
                existing.timeZone = timeZone
                return existing
            }
            let df = DateFormatter()
            df.locale = locale
            df.timeZone = timeZone
            df.dateFormat = format
            dateFormatters[format] = df
            return df
        }
    }

    private func updateClockStrings(for date: Date) {
        let locale = Locale.current
        let tz = TimeZone.current

        let resolvedTimeFormat: String
        let trimmed = clockTimeFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            resolvedTimeFormat = trimmed
        } else {
            resolvedTimeFormat = "h:mm a"
        }

        let tf = FormatterCache.shared.timeFormatter(format: resolvedTimeFormat, locale: locale, timeZone: tz)
        clockTimeString = tf.string(from: date)

        if clockShowsDate {
            let df = FormatterCache.shared.dateFormatter(format: clockDateFormat, locale: locale, timeZone: tz)
            clockDateString = df.string(from: date)
        } else {
            clockDateString = ""
        }
    }

    // Countdown
    private var countdownSeconds: Int { config.countdownSeconds }
    private var autoStartCountdownInLiveMode: Bool { config.autoStartCountdownInLiveMode }
    private var hidesCountdownStartButtonInLiveMode: Bool {
        isLiveMode && autoStartCountdownInLiveMode
    }
    @State private var remainingSeconds: Int = 300
    @State private var overrunSeconds: Int = 0
    @State private var isCountdownRunning: Bool = false
    @State private var countdownEndDate: Date? = nil
    /// Set when Reset is tapped in Live Mode; Reset there asks first.
    @State private var pendingLiveReset: TimeDisplayMode?

    /// Past zero: running into overrun, or paused there.
    private var isCountdownOver: Bool {
        remainingSeconds <= 0 && (isCountdownRunning || overrunSeconds > 0)
    }

    // Clock settings

    private var clockShowsDate: Bool { config.clockShowsDate }

    /// Stores a date format string (e.g. "EEE, MMM d").
    private var clockDateFormat: String { config.clockDateFormat }

    /// Stores a time format string (e.g. "HH:mm" or "h:mm a").
    /// When empty, we fall back to the 12/24h toggle defaults.
    private var clockTimeFormat: String { config.clockTimeFormat }

    // Timer (count up)
    private var autoStartTimerInLiveMode: Bool { config.autoStartTimerInLiveMode }
    private var timerElapsedAlertThresholdSeconds: Int? { config.timerElapsedAlertThresholdSeconds }
    private var timerElapsedAlertColor: Color { config.timerElapsedAlertColor.swiftUIColor }
    private var hidesTimerStartButtonInLiveMode: Bool {
        isLiveMode && autoStartTimerInLiveMode
    }
    private var resolvedTimerColor: Color {
        if let threshold = timerElapsedAlertThresholdSeconds,
           threshold > 0,
           timerSeconds >= threshold {
            return timerElapsedAlertColor
        }
        return resolvedPrimaryColor
    }
    @State private var timerSeconds: Int = 0
    @State private var isTimerRunning: Bool = false
    @State private var timerStartDate: Date? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch selectedMode {
            case .clock:
                clockView
            case .countdown:
                countdownView
            case .timer:
                timerView
            }
        }
        .multilineTextAlignment(resolvedTextAlignment)
        .frame(maxWidth: .infinity, alignment: resolvedHorizontalAlignment)
        // Timer receives moved to per-mode subviews for performance.
        .onChange(of: countdownSeconds, initial: false) { _, newValue in
            // When the configured countdown duration changes (from the Tile Edit view),
            // update the remaining time if the countdown is not currently running.
            if !isCountdownRunning {
                remainingSeconds = newValue
                overrunSeconds = 0
            }
        }
        .confirmationDialog(
            pendingLiveReset == .timer ? "Reset the timer?" : "Reset the countdown?",
            isPresented: Binding(
                get: { pendingLiveReset != nil },
                set: { if !$0 { pendingLiveReset = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) {
                if pendingLiveReset == .timer { resetTimer() } else { resetCountdown() }
                pendingLiveReset = nil
            }
            Button("Cancel", role: .cancel) { pendingLiveReset = nil }
        } message: {
            Text("You're in Live Mode.")
        }
        .onAppear {
            restoreCountdownRuntimeStateIfNeeded()
            restoreTimerRuntimeStateIfNeeded()
            handleLiveModeChange(isLiveMode)
        }
        .onChange(of: isLiveMode, initial: false) { _, newValue in
            handleLiveModeChange(newValue)
        }
        .onChange(of: autoStartCountdownInLiveMode, initial: false) { _, newValue in
            guard selectedMode == .countdown else { return }
            if newValue, isLiveMode {
                startCountdownForLiveModeEntry()
            } else if !newValue, !isCountdownRunning {
                remainingSeconds = countdownSeconds
                overrunSeconds = 0
            }
        }
        .onChange(of: autoStartTimerInLiveMode, initial: false) { _, newValue in
            guard selectedMode == .timer else { return }
            if newValue, isLiveMode {
                startTimerForLiveModeEntry()
            }
        }
        .onChange(of: remainingSeconds, initial: false) { _, _ in
            persistCountdownRuntimeState()
        }
        .onChange(of: overrunSeconds, initial: false) { _, _ in
            persistCountdownRuntimeState()
        }
        .onChange(of: isCountdownRunning, initial: false) { _, running in
            if running {
                // Keep an end date restored from the runtime store; otherwise anchor now
                // (in the past when resuming a paused overrun, so it keeps counting up).
                if countdownEndDate == nil {
                    countdownEndDate = TimeModuleClock.countdownEndDate(
                        resumingAt: Date(),
                        remainingSeconds: remainingSeconds,
                        overrunSeconds: overrunSeconds
                    )
                }
            } else {
                countdownEndDate = nil
            }
            persistCountdownRuntimeState()
        }
        .onChange(of: timerSeconds, initial: false) { _, _ in
            persistTimerRuntimeState()
        }
        .onChange(of: isTimerRunning, initial: false) { _, running in
            if running {
                if timerStartDate == nil {
                    timerStartDate = Date().addingTimeInterval(-TimeInterval(timerSeconds))
                }
            } else {
                timerStartDate = nil
            }
            persistTimerRuntimeState()
        }
    }

    // MARK: - Subviews

    private var clockView: some View {
        VStack(alignment: .leading, spacing: 4) {
            if config.clockFillsTile {
                // Drawn large and shrunk to the module's space, so the time fills the tile
                // instead of sitting small in a corner.
                Text(clockTimeString)
                    .font(.system(size: 400, weight: primaryFontWeight, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.02)
                    .foregroundStyle(resolvedPrimaryColor)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: resolvedHorizontalAlignment
                    )
            } else {
                Text(clockTimeString)
                    .font(timeFont)
                    .lineLimit(1)
                    // A clock never wraps mid-number: in a narrow module it shrinks to fit.
                    .minimumScaleFactor(0.3)
                    .foregroundStyle(resolvedPrimaryColor)
            }

            if clockShowsDate {
                Text(clockDateString)
                    .font(captionFont)
                    .foregroundStyle(resolvedSecondaryColor)
            }
        }
        .multilineTextAlignment(resolvedTextAlignment)
        .frame(
            maxWidth: .infinity,
            maxHeight: config.clockFillsTile ? .infinity : nil,
            alignment: resolvedHorizontalAlignment
        )
        .onAppear {
            updateClockStrings(for: now)
        }
        .onReceive(sharedTick) { date in
            guard !isTextInputActive else { return }
            now = date
            updateClockStrings(for: date)
        }
        .onChange(of: clockTimeFormat, initial: false) { _, _ in
            updateClockStrings(for: now)
        }
        .onChange(of: clockDateFormat, initial: false) { _, _ in
            updateClockStrings(for: now)
        }
        .onChange(of: clockShowsDate, initial: false) { _, _ in
            updateClockStrings(for: now)
        }
    }

    private var countdownView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if config.showHeader {
                Text(applyCapitalization("Countdown"))
                    .font(sectionHeaderFont)
                    .foregroundStyle(resolvedPrimaryColor)
            }

            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if isCountdownOver {
                        Label(applyCapitalization("OVER"), systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: max(11, baseFontSize * 0.55), weight: .bold))
                            .foregroundStyle(Color.red)
                    }
                    Text(isCountdownOver ? "+" + formatSeconds(overrunSeconds) : formatSeconds(remainingSeconds))
                        .font(timeFont)
                        .lineLimit(1)
                        .minimumScaleFactor(0.3)
                        .foregroundStyle(isCountdownOver ? Color.red : resolvedPrimaryColor)
                        .contentTransition(.numericText())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Countdown")
                .accessibilityValue(
                    isCountdownOver
                        ? "Over by \(formatSeconds(overrunSeconds))"
                        : formatSeconds(remainingSeconds)
                )

                Spacer()

                if !hidesCountdownStartButtonInLiveMode {
                    Button(isCountdownRunning ? "Pause" : "Start") {
                        // Pause keeps everything, overrun included; Start from a paused
                        // overrun resumes it. Only a countdown stopped at exactly zero
                        // (nothing to resume) starts over from the full duration.
                        if !isCountdownRunning && remainingSeconds <= 0 && !isCountdownOver {
                            remainingSeconds = countdownSeconds
                            overrunSeconds = 0
                        }
                        isCountdownRunning.toggle()
                    }
                    .buttonStyle(.bordered)
                }

                Button("Reset") {
                    if isLiveMode {
                        pendingLiveReset = .countdown
                    } else {
                        resetCountdown()
                    }
                }
            }
        }
        .multilineTextAlignment(resolvedTextAlignment)
        .frame(maxWidth: .infinity, alignment: resolvedHorizontalAlignment)
        .onAppear {
            // A countdown in overrun (running or paused past zero) keeps its state.
            if (remainingSeconds <= 0 && !isCountdownOver) || remainingSeconds > countdownSeconds {
                remainingSeconds = countdownSeconds
                overrunSeconds = 0
            }
        }
        .onReceive(sharedTick) { date in
            // Skipping a tick only delays the redraw: the value comes from the end date.
            // Past zero the countdown keeps running and counts the overrun up.
            guard !isTextInputActive else { return }
            guard selectedMode == .countdown else { return }
            guard isCountdownRunning, let countdownEndDate else { return }
            remainingSeconds = TimeModuleClock.countdownRemaining(endDate: countdownEndDate, now: date)
            overrunSeconds = TimeModuleClock.countdownOverrun(endDate: countdownEndDate, now: date)
        }
    }

    private func resetCountdown() {
        isCountdownRunning = false
        remainingSeconds = countdownSeconds
        overrunSeconds = 0
    }

    private func resetTimer() {
        isTimerRunning = false
        timerSeconds = 0
    }

    private var timerView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if config.showHeader {
                    Text(applyCapitalization("Timer"))
                        .font(sectionHeaderFont)
                        .foregroundStyle(resolvedPrimaryColor)
                }
                Spacer()
                if !hidesTimerStartButtonInLiveMode {
                    Button(isTimerRunning ? "Pause" : "Start") {
                        isTimerRunning.toggle()
                    }
                    .buttonStyle(.bordered)
                }

                Button("Reset") {
                    if isLiveMode {
                        pendingLiveReset = .timer
                    } else {
                        resetTimer()
                    }
                }
            }

            Text(formatSeconds(timerSeconds))
                .font(timeFont)
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .foregroundStyle(resolvedTimerColor)
        }
        .multilineTextAlignment(resolvedTextAlignment)
        .frame(maxWidth: .infinity, alignment: resolvedHorizontalAlignment)
        .onReceive(sharedTick) { date in
            guard !isTextInputActive else { return }
            guard selectedMode == .timer else { return }
            guard isTimerRunning, let timerStartDate else { return }
            timerSeconds = TimeModuleClock.timerElapsed(startDate: timerStartDate, now: date)
        }
    }

    // MARK: - Helpers

    private func formatSeconds(_ value: Int) -> String {
        let hours = value / 3600
        let minutes = (value % 3600) / 60
        let seconds = value % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }

    private func restoreCountdownRuntimeStateIfNeeded() {
        guard selectedMode == .countdown else { return }
        guard let state = CountdownRuntimeStore.shared.state(for: moduleID) else {
            persistCountdownRuntimeState()
            return
        }
        if state.isRunning, let endDate = state.endDate {
            // Catch up on time that passed while this tile wasn't on screen,
            // including any overrun past zero.
            let now = Date()
            remainingSeconds = TimeModuleClock.countdownRemaining(endDate: endDate, now: now)
            overrunSeconds = TimeModuleClock.countdownOverrun(endDate: endDate, now: now)
            countdownEndDate = endDate
            isCountdownRunning = true
        } else {
            remainingSeconds = state.remainingSeconds
            overrunSeconds = state.overrunSeconds
            isCountdownRunning = state.isRunning
        }
    }

    private func persistCountdownRuntimeState() {
        CountdownRuntimeStore.shared.setState(
            CountdownRuntimeState(
                remainingSeconds: remainingSeconds,
                overrunSeconds: overrunSeconds,
                isRunning: isCountdownRunning,
                endDate: countdownEndDate
            ),
            for: moduleID
        )
    }

    private func restoreTimerRuntimeStateIfNeeded() {
        guard selectedMode == .timer else { return }
        guard let state = TimerRuntimeStore.shared.state(for: moduleID) else {
            persistTimerRuntimeState()
            return
        }
        if state.isRunning, let startDate = state.startDate {
            timerSeconds = TimeModuleClock.timerElapsed(startDate: startDate, now: Date())
            timerStartDate = startDate
        } else {
            timerSeconds = state.elapsedSeconds
        }
        isTimerRunning = state.isRunning
    }

    private func persistTimerRuntimeState() {
        TimerRuntimeStore.shared.setState(
            TimerRuntimeState(
                elapsedSeconds: timerSeconds,
                isRunning: isTimerRunning,
                startDate: timerStartDate
            ),
            for: moduleID
        )
    }

    private func handleLiveModeChange(_ isLiveMode: Bool) {
        switch selectedMode {
        case .countdown:
            guard autoStartCountdownInLiveMode else { return }
            if isLiveMode {
                startCountdownForLiveModeEntry()
            } else {
                isCountdownRunning = false
            }
        case .timer:
            guard autoStartTimerInLiveMode else { return }
            if isLiveMode {
                startTimerForLiveModeEntry()
            } else {
                isTimerRunning = false
            }
        case .clock:
            return
        }
    }

    private func startCountdownForLiveModeEntry() {
        // Already running (possibly in overrun after the tile was re-shown): leave it.
        guard !isCountdownRunning else { return }
        if remainingSeconds <= 0 || remainingSeconds > countdownSeconds {
            remainingSeconds = countdownSeconds
            overrunSeconds = 0
        }
        isCountdownRunning = countdownSeconds > 0
    }

    private func startTimerForLiveModeEntry() {
        isTimerRunning = true
    }

    // formattedClockTime(_:) and formattedClockDate(_:) removed: replaced by formatter cache and precomputed strings.
}
/// Wall-clock math for the Time module's countdown and timer.
enum TimeModuleClock {
    /// Whole seconds left, rounded up so the display reads 0:00 only once time is really up.
    static func countdownRemaining(endDate: Date, now: Date) -> Int {
        max(0, Int((endDate.timeIntervalSince(now)).rounded(.up)))
    }

    /// Whole seconds elapsed since `startDate`.
    static func timerElapsed(startDate: Date, now: Date) -> Int {
        max(0, Int(now.timeIntervalSince(startDate).rounded(.down)))
    }

    /// Whole seconds past the countdown's end date (0 until it has passed).
    /// Counts up from 0 as `countdownRemaining` reaches 0, so the display goes
    /// 0:01 → 0:00 → +0:01 without skipping or repeating a second.
    static func countdownOverrun(endDate: Date, now: Date) -> Int {
        timerElapsed(startDate: endDate, now: now)
    }

    /// End date for a countdown (re)started at `now`: ahead by the time left, or, when
    /// resuming a paused overrun, behind by the overrun so it continues from there.
    static func countdownEndDate(resumingAt now: Date, remainingSeconds: Int, overrunSeconds: Int) -> Date {
        if remainingSeconds > 0 {
            return now.addingTimeInterval(TimeInterval(remainingSeconds))
        }
        return now.addingTimeInterval(-TimeInterval(max(0, overrunSeconds)))
    }
}

private struct TimeModePicker: View {
    @Binding var config: TimeModuleConfig
    let onPersist: () -> Void

    private var selectedMode: TimeModuleView.TimeDisplayMode {
        TimeModuleView.TimeDisplayMode(rawValue: config.modeRaw) ?? .clock
    }

    var body: some View {
        ModuleSettingsRow("Mode") {
            Picker(
                "Mode",
                selection: Binding(
                    get: { selectedMode },
                    set: { newValue in
                        config.modeRaw = newValue.rawValue
                        onPersist()
                    }
                )
            ) {
                ForEach(TimeModuleView.TimeDisplayMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}
private struct ClockSettingsView: View {
    @Binding var config: TimeModuleConfig
    let onPersist: () -> Void

    private let commonFormats: [(label: String, format: String)] = [
        ("Wed, Nov 19", "EEE, MMM d"),
        ("Wednesday, Nov 19", "EEEE, MMM d"),
        ("Nov 19, 2025", "MMM d, yyyy"),
        ("11/19/2025", "MM/dd/yyyy"),
        ("2025-11-19", "yyyy-MM-dd")
    ]

    private let commonTimeFormats: [(label: String, format: String)] = [
        ("14:30", "HH:mm"),
        ("14:30:05", "HH:mm:ss"),
        ("2:30 PM", "h:mm a"),
        ("2:30:05 PM", "h:mm:ss a")
    ]

    var body: some View {
        ModuleSettingsSection("Clock") {
            ModuleSettingsRow("Time format") {
                Picker("Time format", selection: Binding(
                    get: {
                        if config.clockTimeFormat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            return "h:mm a"
                        }
                        return config.clockTimeFormat
                    },
                    set: { newValue in
                        config.clockTimeFormat = newValue
                        onPersist()
                    }
                )) {
                    ForEach(commonTimeFormats, id: \.format) { item in
                        Text(item.label).tag(item.format)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }

            Toggle("Fill the tile", isOn: Binding(
                get: { config.clockFillsTile },
                set: { newValue in
                    config.clockFillsTile = newValue
                    onPersist()
                }
            ))

            Toggle("Show date", isOn: Binding(
                get: { config.clockShowsDate },
                set: { newValue in
                    config.clockShowsDate = newValue
                    onPersist()
                }
            ))

            if config.clockShowsDate {
                ModuleSettingsRow("Date format") {
                    Picker("Date format", selection: Binding(
                        get: { config.clockDateFormat },
                        set: { newValue in
                            config.clockDateFormat = newValue
                            onPersist()
                        }
                    )) {
                        ForEach(commonFormats, id: \.format) { item in
                            Text(item.label).tag(item.format)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
        }
    }
}

private struct CountdownSettingsView: View {
    @Binding var config: TimeModuleConfig
    let onPersist: () -> Void

    private var minutesBinding: Binding<Int> {
        Binding(
            get: { max(0, config.countdownSeconds / 60) },
            set: { newMinutes in
                let clamped = max(0, newMinutes)
                config.countdownSeconds = clamped * 60
                onPersist()
            }
        )
    }

    private let presets: [(label: String, minutes: Int)] = [
        ("1m", 1),
        ("2m", 2),
        ("5m", 5),
        ("10m", 10),
        ("15m", 15)
    ]

    var body: some View {
        ModuleSettingsSection("Countdown") {
            ModuleSettingsRow("Start time") {
                Text("\(max(0, config.countdownSeconds / 60)) min")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Stepper("Start time", value: minutesBinding, in: 0...240)
                    .labelsHidden()
            }

            HStack(spacing: 8) {
                ForEach(presets, id: \.label) { p in
                    Button(p.label) {
                        config.countdownSeconds = p.minutes * 60
                        onPersist()
                    }
                    .buttonStyle(.bordered)
                }
            }

            Toggle("Auto start in Live Mode", isOn: Binding(
                get: { config.autoStartCountdownInLiveMode },
                set: { newValue in
                    config.autoStartCountdownInLiveMode = newValue
                    onPersist()
                }
            ))
        }
    }
}

private struct TimerSettingsView: View {
    @Binding var config: TimeModuleConfig
    let onPersist: () -> Void

    private var alertEnabledBinding: Binding<Bool> {
        Binding(
            get: { config.timerElapsedAlertThresholdSeconds != nil },
            set: { newValue in
                config.timerElapsedAlertThresholdSeconds = newValue ? max(60, config.timerElapsedAlertThresholdSeconds ?? 600) : nil
                onPersist()
            }
        )
    }

    private var alertMinutesBinding: Binding<Int> {
        Binding(
            get: { max(1, (config.timerElapsedAlertThresholdSeconds ?? 600) / 60) },
            set: { newMinutes in
                config.timerElapsedAlertThresholdSeconds = max(1, newMinutes) * 60
                onPersist()
            }
        )
    }

    private var alertSecondsBinding: Binding<Int> {
        Binding(
            get: {
                let totalSeconds = config.timerElapsedAlertThresholdSeconds ?? 600
                return totalSeconds % 60
            },
            set: { newSeconds in
                let clampedSeconds = min(max(0, newSeconds), 59)
                let minutes = max(0, (config.timerElapsedAlertThresholdSeconds ?? 600) / 60)
                config.timerElapsedAlertThresholdSeconds = (minutes * 60) + clampedSeconds
                onPersist()
            }
        )
    }

    private var alertColorBinding: Binding<Color> {
        Binding(
            get: { config.timerElapsedAlertColor.swiftUIColor },
            set: { newValue in
                config.timerElapsedAlertColor = CodableColor(newValue)
                onPersist()
            }
        )
    }

    var body: some View {
        ModuleSettingsSection("Timer") {
            Toggle("Auto start in Live Mode", isOn: Binding(
                get: { config.autoStartTimerInLiveMode },
                set: { newValue in
                    config.autoStartTimerInLiveMode = newValue
                    onPersist()
                }
            ))

            Toggle("Change color after elapsed time", isOn: alertEnabledBinding)

            if config.timerElapsedAlertThresholdSeconds != nil {
                let totalSeconds = config.timerElapsedAlertThresholdSeconds ?? 600
                ModuleSettingsRow("Alert after") {
                    Text(String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("Minutes", value: alertMinutesBinding, in: 0...240)
                        .labelsHidden()
                }

                ModuleSettingsRow("Seconds") {
                    Text("\(alertSecondsBinding.wrappedValue)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Stepper("Seconds", value: alertSecondsBinding, in: 0...59)
                        .labelsHidden()
                }

                ModuleSettingsRow("Alert color") {
                    ColorPicker("Alert color", selection: alertColorBinding, supportsOpacity: false)
                        .labelsHidden()
                }
            }
        }
    }
}

enum TimeModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .time }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        let configBinding = Binding<TimeModuleConfig>(
            get: { module.wrappedValue.timeConfig ?? TimeModuleConfig.default() },
            set: { newValue in
                var updated = module.wrappedValue
                updated.timeConfig = newValue
                module.wrappedValue = updated
            }
        )
        return AnyView(TimeModuleView(
            config: configBinding,
            moduleID: module.wrappedValue.id,
            isLiveMode: isLiveMode
        ))
    }
}
struct TimeModuleSettingsHost: View {
    @Binding var config: TimeModuleConfig
    let onPersist: () -> Void

    private var selectedMode: TimeModuleView.TimeDisplayMode {
        TimeModuleView.TimeDisplayMode(rawValue: config.modeRaw) ?? .clock
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection("General") {
                TimeModePicker(config: $config, onPersist: onPersist)

                // The clock has no title to show; only Countdown and Timer draw one.
                if selectedMode.showsTitle {
                    Toggle("Show title", isOn: Binding(
                        get: { config.showHeader },
                        set: { newValue in
                            config.showHeader = newValue
                            onPersist()
                        }
                    ))
                }
            }

            switch selectedMode {
            case .clock:
                ClockSettingsView(config: $config, onPersist: onPersist)
            case .countdown:
                CountdownSettingsView(config: $config, onPersist: onPersist)
            case .timer:
                TimerSettingsView(config: $config, onPersist: onPersist)
            }
        }
    }
}
