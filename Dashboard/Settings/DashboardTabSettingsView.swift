//
//  DashboardTabSettingsView.swift
//  Relay
//
//  Created by OpenAI Codex on 4/14/26.
//

import SwiftUI
import UniformTypeIdentifiers

struct DashboardTabSettingsView: View {
    @Binding var tab: DashboardTab
    let onSetViewOnly: (Bool) -> Void
    let onMakeSyncedTab: () -> Void
    let onStopSyncingTab: () -> Void
    let onResizeCanvas: (CGSize) -> Void

    @ObservedObject private var viewModes = SyncedTabViewModes.shared
    @State private var selection: TabSettingsPage = .general
    #if os(iOS)
    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Tab Settings")
                .font(.title2.bold())

            Text("Configure settings that apply to this tab, including canvas size, sharing, Planning Center, and scheduling.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            #if os(macOS)
            Picker("Section", selection: $selection) {
                ForEach(TabSettingsPage.allCases) { page in
                    Text(page.rawValue).tag(page)
                }
            }
            .pickerStyle(.segmented)
            .padding(.bottom, 4)

            Group {
                switch selection {
                case .general:
                    TabGeneralSettingsView(tab: $tab, onSetViewOnly: onSetViewOnly, onMakeSyncedTab: onMakeSyncedTab, onStopSyncingTab: onStopSyncingTab, onResizeCanvas: onResizeCanvas)
                case .planningCenter, .schedule:
                    tabDataPage(selection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            #else
            if isIPad {
                Picker("Section", selection: $selection) {
                    ForEach(TabSettingsPage.allCases) { page in
                        Text(page.rawValue).tag(page)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.bottom, 4)

                Group {
                    switch selection {
                    case .general:
                        TabGeneralSettingsView(tab: $tab, onSetViewOnly: onSetViewOnly, onMakeSyncedTab: onMakeSyncedTab, onStopSyncingTab: onStopSyncingTab, onResizeCanvas: onResizeCanvas)
                    case .planningCenter, .schedule:
                        tabDataPage(selection)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                NavigationStack {
                    List {
                        ForEach(TabSettingsPage.allCases) { page in
                            NavigationLink(value: page) {
                                Label(page.rawValue, systemImage: page.systemImage)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .navigationDestination(for: TabSettingsPage.self) { page in
                        Group {
                            switch page {
                            case .general:
                                TabGeneralSettingsView(tab: $tab, onSetViewOnly: onSetViewOnly, onMakeSyncedTab: onMakeSyncedTab, onStopSyncingTab: onStopSyncingTab, onResizeCanvas: onResizeCanvas)
                            case .planningCenter, .schedule:
                                tabDataPage(page)
                            }
                        }
                        .navigationTitle(page.rawValue)
                        .navigationBarTitleDisplayMode(.inline)
                    }
                }
            }
            #endif
        }
        .padding(24)
        #if os(macOS)
        .frame(minWidth: 720, idealWidth: 860, maxWidth: 980, minHeight: 560, idealHeight: 640, maxHeight: 760)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #endif
    }

    /// The pages whose settings are part of the tab, so every computer with it gets them.
    @ViewBuilder
    private func tabDataPage(_ page: TabSettingsPage) -> some View {
        if viewModes.isViewOnly(tab) {
            TabViewOnlyPage()
        } else if page == .planningCenter {
            PCOTabServiceConfigView(tab: $tab)
        } else {
            TabScheduleSettingsView(tab: $tab)
        }
    }
}

private struct TabViewOnlyPage: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This computer only views this tab. To change these settings here, choose Edit under General.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

private enum TabSettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case planningCenter = "Planning Center"
    case schedule = "Schedule"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .general:
            return "slider.horizontal.below.rectangle"
        case .planningCenter:
            return "calendar.badge.clock"
        case .schedule:
            return "clock.badge"
        }
    }
}

private struct TabGeneralSettingsView: View {
    @Binding var tab: DashboardTab
    @EnvironmentObject private var lanService: LANSharedTabsService
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var viewModes = SyncedTabViewModes.shared
    let onSetViewOnly: (Bool) -> Void
    let onMakeSyncedTab: () -> Void
    let onStopSyncingTab: () -> Void
    let onResizeCanvas: (CGSize) -> Void

    @State private var widthText: String = ""
    @State private var heightText: String = ""
    /// Set while asking about stopping or leaving.
    @State private var stopPrompt: SharedTabPrompt?

    private var currentCanvasSize: CGSize {
        tab.canvasSize ?? DashboardCanvasBoundsStore.shared.size
    }

    private func syncSizeDraftFromTab() {
        let size = currentCanvasSize
        widthText = "\(Int(size.width))"
        heightText = "\(Int(size.height))"
    }

    /// Applies the width/height draft only if it parses and actually differs from the tab's
    /// current size. Called from Save, not as the user types — Cancel relies on this never
    /// having run so it can just dismiss without reverting anything.
    private func saveCanvasSizeIfChanged() {
        guard !isViewOnly else { return }
        guard let width = Double(widthText), let height = Double(heightText) else { return }
        let clampedWidth = min(max(width, DashboardCanvasBoundsStore.minSize.width), DashboardCanvasBoundsStore.maxSize.width)
        let clampedHeight = min(max(height, DashboardCanvasBoundsStore.minSize.height), DashboardCanvasBoundsStore.maxSize.height)
        let newSize = CGSize(width: clampedWidth, height: clampedHeight)
        guard newSize != currentCanvasSize else { return }
        onResizeCanvas(newSize)
    }

    private func saveAndDismiss() {
        saveCanvasSizeIfChanged()
        dismiss()
    }

    private var isSynced: Bool { tab.syncGroupID != nil }
    private var isViewOnly: Bool { viewModes.isViewOnly(tab) }
    private var hostName: String { SharedTabWording.computer(tab.syncOwnerDeviceName) }

    private var promptToStop: SharedTabPrompt {
        guard tab.syncIsOwner else {
            return SharedTabPrompt(
                title: "Leave “\(tab.name)”?",
                message: "It’s \(hostName)’s tab. You keep a copy that no longer updates. Nothing changes on \(hostName).")
        }
        return SharedTabWording.stopSharing(
            tabName: tab.name, openOn: tab.syncGroupID.map(lanService.computersWithTabOpen) ?? [])
    }

    private var pairedEnabledDevices: [PairedDevice] {
        lanService.pairedDevices.values
            .filter { $0.isEnabled }
            .sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
    }

    private func isLive(_ device: PairedDevice) -> Bool {
        guard let groupID = tab.syncGroupID else { return false }
        return lanService.liveSubscriberDeviceIDs(for: groupID).contains(device.deviceId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("General")
                        .font(.title3.bold())
                    Text("The tab's canvas size, and sharing it with your other computers. Sharing is also in the tab's right-click menu.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Canvas")
                        .font(.headline)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Width")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Width", text: $widthText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Height")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("Height", text: $heightText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                        }
                    }
                }
                .disabled(isViewOnly)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )

                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: Binding(
                        get: { isSynced },
                        set: { newValue in
                            if newValue {
                                onMakeSyncedTab()
                            } else {
                                stopPrompt = promptToStop
                            }
                        }
                    )) {
                        Text(isSynced && !tab.syncIsOwner ? "\(hostName)’s Tab" : "Share This Tab for Editing")
                            .font(.headline)
                    }

                    Text(isSynced && !tab.syncIsOwner
                         ? "You and \(hostName) see the same tab. Turn this off to leave it and keep a copy."
                         : "Linked computers can open this tab and edit it with you. What anyone changes shows on every computer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if isSynced {
                        Divider()

                        Picker("On this computer", selection: Binding(get: { isViewOnly }, set: onSetViewOnly)) {
                            Text("Edit").tag(false)
                            Text("View").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 320)

                        Text(isViewOnly
                             ? "The tab keeps updating. You can scroll its lists, but nothing you do here changes it or presses its buttons."
                             : "Choose View to keep this tab up to date without changing it by accident. Other computers aren’t affected.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Divider()

                        Text("Linked Computers")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        if pairedEnabledDevices.isEmpty {
                            Text("No linked computers yet. Link computers in Settings › Linked Computers.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(pairedEnabledDevices, id: \.deviceId) { device in
                                    HStack {
                                        Text(device.deviceName)
                                            .font(.subheadline)
                                        Spacer()
                                        if isLive(device) {
                                            Label("Open now", systemImage: "circle.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.green)
                                                .labelStyle(.titleAndIcon)
                                        } else {
                                            Text("Not open")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }

                        Text("Manage linked computers in Settings › Linked Computers.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            syncSizeDraftFromTab()
        }
        .onChange(of: tab.id, initial: false) { _, _ in
            syncSizeDraftFromTab()
        }
        .onChange(of: tab.canvasSize, initial: false) { _, _ in
            syncSizeDraftFromTab()
        }

        HStack {
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            Button("Save") {
                saveAndDismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 12)
        }
        .confirmationDialog(
            stopPrompt?.title ?? "",
            isPresented: Binding(get: { stopPrompt != nil }, set: { if !$0 { stopPrompt = nil } }),
            titleVisibility: .visible,
            presenting: stopPrompt
        ) { _ in
            Button(tab.syncIsOwner ? "Stop Sharing" : "Leave and Keep a Copy", role: .destructive) {
                onStopSyncingTab()
            }
            Button("Cancel", role: .cancel) {}
        } message: { prompt in
            Text(prompt.message)
        }
    }
}

private struct TabScheduleSettingsView: View {
    @Binding var tab: DashboardTab
    @Environment(\.dismiss) private var dismiss

    @State private var scheduleEnabledDraft: Bool = false
    @State private var scheduleRulesDraft: [DashboardTabScheduleRule] = []
    @State private var initialScheduleEnabled: Bool = false
    @State private var initialScheduleRules: [DashboardTabScheduleRule] = []

    private let weekdays: [(value: Int, label: String)] = [
        (1, "Su"),
        (2, "Mo"),
        (3, "Tu"),
        (4, "We"),
        (5, "Th"),
        (6, "Fr"),
        (7, "Sa")
    ]

    private var hasScheduleChanges: Bool {
        scheduleEnabledDraft != initialScheduleEnabled || scheduleRulesDraft != initialScheduleRules
    }

    private func syncDraftFromTab() {
        scheduleEnabledDraft = tab.tabScheduleEnabled
        scheduleRulesDraft = tab.tabScheduleRules
        initialScheduleEnabled = tab.tabScheduleEnabled
        initialScheduleRules = tab.tabScheduleRules
    }

    private func applyDraftToTab() {
        tab.tabScheduleEnabled = scheduleEnabledDraft
        tab.tabScheduleRules = scheduleRulesDraft
        initialScheduleEnabled = scheduleEnabledDraft
        initialScheduleRules = scheduleRulesDraft
    }

    private func revertDraft() {
        scheduleEnabledDraft = initialScheduleEnabled
        scheduleRulesDraft = initialScheduleRules
    }

    private func addRule() {
        let defaultName = "Rule \(scheduleRulesDraft.count + 1)"
        scheduleRulesDraft.append(DashboardTabScheduleRule(name: defaultName))
    }

    private func deleteRule(at index: Int) {
        guard scheduleRulesDraft.indices.contains(index) else { return }
        scheduleRulesDraft.remove(at: index)
    }

    private func moveRule(at index: Int, by delta: Int) {
        let newIndex = index + delta
        guard scheduleRulesDraft.indices.contains(index),
              scheduleRulesDraft.indices.contains(newIndex) else { return }
        let rule = scheduleRulesDraft.remove(at: index)
        scheduleRulesDraft.insert(rule, at: newIndex)
    }

    private func summaryText(for rule: DashboardTabScheduleRule) -> String {
        let dayLabels = weekdays
            .filter { rule.weekdays.contains($0.value) }
            .map(\.label)
            .joined(separator: " ")
        if rule.isAllDay {
            return "\(dayLabels.isEmpty ? "No days" : dayLabels) • All day"
        }
        return "\(dayLabels.isEmpty ? "No days" : dayLabels) • \(timeLabel(minutes: rule.startMinutes)) - \(timeLabel(minutes: rule.endMinutes))"
    }

    private func timeLabel(minutes: Int) -> String {
        let clamped = max(0, min(24 * 60, minutes))
        let components = DateComponents(hour: clamped / 60, minute: clamped % 60)
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: Calendar.current.date(from: components) ?? .now)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Tab Schedule")
                            .font(.title3.bold())

                    }
                    Text("Schedule when this tab should become active. Rules are checked in order, and the first matching tab wins.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Toggle("Enable scheduled tab switching for this tab", isOn: $scheduleEnabledDraft)

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Rules")
                            .font(.headline)
                        Spacer()
                        Button {
                            addRule()
                        } label: {
                            Label("Add Rule", systemImage: "plus")
                        }
                    }

                    if scheduleRulesDraft.isEmpty {
                        Text("No schedule rules yet. Add a rule to choose weekdays and time ranges for this tab.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($scheduleRulesDraft) { $rule in
                            // Position (for move up/down bounds and the "at index" mutators)
                            // is re-resolved by stable rule.id, not captured from the
                            // ForEach's enumeration, so a delete/reorder mid-list can't
                            // leave a later row acting on the wrong rule. `rule` always
                            // comes from `scheduleRulesDraft` in this same synchronous
                            // render pass, so the lookup provably can't fail; force-unwrap
                            // so a future refactor that breaks that invariant crashes
                            // loudly instead of silently retargeting row 0.
                            let index = scheduleRulesDraft.firstIndex(where: { $0.id == rule.id })!
                            TabScheduleRuleEditor(
                                rule: $rule,
                                index: index,
                                totalCount: scheduleRulesDraft.count,
                                weekdays: weekdays,
                                summaryText: summaryText(for: rule),
                                onMoveUp: { moveRule(at: index, by: -1) },
                                onMoveDown: { moveRule(at: index, by: 1) },
                                onDelete: { deleteRule(at: index) }
                            )
                        }
                    }
                }
                .disabled(!scheduleEnabledDraft)

                HStack {
                    Spacer()
                    Button("Cancel") {
                        revertDraft()
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Save") {
                        applyDraftToTab()
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!hasScheduleChanges)
                }
            
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            syncDraftFromTab()
        }
        .onChange(of: tab.id, initial: false) { _, _ in
            syncDraftFromTab()
        }
    }
}

private struct TabScheduleRuleEditor: View {
    @Binding var rule: DashboardTabScheduleRule

    let index: Int
    let totalCount: Int
    let weekdays: [(value: Int, label: String)]
    let summaryText: String
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onDelete: () -> Void

    private var startTimeBinding: Binding<Date> {
        Binding(
            get: { date(for: rule.startMinutes) },
            set: { rule.startMinutes = minutes(for: $0) }
        )
    }

    private var endTimeBinding: Binding<Date> {
        Binding(
            get: { date(for: rule.endMinutes) },
            set: { rule.endMinutes = minutes(for: $0) }
        )
    }

    private func toggleWeekday(_ weekday: Int) {
        if let existingIndex = rule.weekdays.firstIndex(of: weekday) {
            rule.weekdays.remove(at: existingIndex)
        } else {
            rule.weekdays.append(weekday)
            rule.weekdays.sort()
        }
    }

    private func date(for minutes: Int) -> Date {
        let clamped = max(0, min(24 * 60 - 1, minutes))
        let components = DateComponents(hour: clamped / 60, minute: clamped % 60)
        return Calendar.current.date(from: components) ?? .now
    }

    private func minutes(for date: Date) -> Int {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        return max(0, min((hour * 60) + minute, 24 * 60 - 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Rule Name", text: $rule.name)
                        .textFieldStyle(.roundedBorder)
                    Text(summaryText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button(action: onMoveUp) {
                        Image(systemName: "arrow.up")
                    }
                    .disabled(index == 0)

                    Button(action: onMoveDown) {
                        Image(systemName: "arrow.down")
                    }
                    .disabled(index >= (totalCount - 1))

                    Button(role: .destructive, action: onDelete) {
                        Image(systemName: "trash")
                    }
                }
                .buttonStyle(.borderless)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Days")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    ForEach(weekdays, id: \.value) { day in
                        let isSelected = rule.weekdays.contains(day.value)
                        Button {
                            toggleWeekday(day.value)
                        } label: {
                            Text(day.label)
                                .font(.caption.weight(.semibold))
                                .frame(width: 34, height: 30)
                                .background(isSelected ? Color.accentColor : Color.secondary.opacity(0.12))
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Toggle("All Day", isOn: $rule.isAllDay)

            if !rule.isAllDay {
                HStack(spacing: 12) {
                    DatePicker("Start", selection: startTimeBinding, displayedComponents: .hourAndMinute)
                    DatePicker("End", selection: endTimeBinding, displayedComponents: .hourAndMinute)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }
}

