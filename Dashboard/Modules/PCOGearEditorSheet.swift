//
//  PCOGearEditorSheet.swift
//  Relay
//
//  The Gear sheet for the PCO Team Assignments module. One People list
//  shows the gear each person actually gets and where it comes from;
//  a Position Defaults list sets what each position gets by default.
//  Every slot opens a menu of channels grouped by receiver, showing who
//  in the plan already holds each one. Edits stay in a draft until Save.
//

import SwiftUI

// MARK: - Draft edits

extension PCOTeamAssignmentsExtras {
    /// Sets one of a person's own gear choices. With `replacing`, that
    /// assignment changes in place; otherwise a new one is added. Choosing
    /// gear of a type the person had turned off turns it back on.
    mutating func setPersonItem(
        personKey: String,
        typeID: String,
        replacing assignmentID: UUID?,
        itemRef: PCOEquipmentItemRef?
    ) {
        var metadata = byKey[personKey] ?? PCOAssignmentMetadata()
        metadata.suppressedTypeIDs.removeAll { $0 == typeID }
        if let assignmentID, let index = metadata.assignments.firstIndex(where: { $0.id == assignmentID }) {
            metadata.assignments[index].assignmentTypeID = typeID
            metadata.assignments[index].itemRef = itemRef
        } else {
            metadata.assignments.append(PCOEquipmentAssignment(assignmentTypeID: typeID, itemRef: itemRef))
        }
        storePerson(metadata, forKey: personKey)
    }

    /// Drops the person's own choices of this type so their position
    /// default applies again.
    mutating func usePositionDefault(personKey: String, typeID: String) {
        guard var metadata = byKey[personKey] else { return }
        metadata.assignments.removeAll { $0.assignmentTypeID == typeID }
        metadata.suppressedTypeIDs.removeAll { $0 == typeID }
        storePerson(metadata, forKey: personKey)
    }

    /// Gives the person none of this type, even if their position has a default.
    mutating func turnOffGear(personKey: String, typeID: String) {
        var metadata = byKey[personKey] ?? PCOAssignmentMetadata()
        metadata.assignments.removeAll { $0.assignmentTypeID == typeID }
        if !metadata.suppressedTypeIDs.contains(typeID) {
            metadata.suppressedTypeIDs.append(typeID)
        }
        storePerson(metadata, forKey: personKey)
    }

    mutating func removePersonAssignment(personKey: String, assignmentID: UUID) {
        guard var metadata = byKey[personKey] else { return }
        metadata.assignments.removeAll { $0.id == assignmentID }
        storePerson(metadata, forKey: personKey)
    }

    /// Sets one of a position's defaults, in place or as a new one.
    mutating func setPositionItem(
        positionName: String,
        typeID: String,
        replacing assignmentID: UUID?,
        itemRef: PCOEquipmentItemRef?
    ) {
        let key = PCORoleMatchKey.key(for: positionName)
        var rule = roleRulesByPosition[key] ?? PCORoleWirelessRule()
        if let assignmentID, let index = rule.assignments.firstIndex(where: { $0.id == assignmentID }) {
            rule.assignments[index].assignmentTypeID = typeID
            rule.assignments[index].itemRef = itemRef
        } else {
            rule.assignments.append(PCOEquipmentAssignment(assignmentTypeID: typeID, itemRef: itemRef))
        }
        roleRulesByPosition[key] = rule
    }

    mutating func removePositionAssignment(positionName: String, assignmentID: UUID) {
        let key = PCORoleMatchKey.key(for: positionName)
        guard var rule = roleRulesByPosition[key] else { return }
        rule.assignments.removeAll { $0.id == assignmentID }
        if rule.assignments.isEmpty {
            roleRulesByPosition.removeValue(forKey: key)
        } else {
            roleRulesByPosition[key] = rule
        }
    }

    private mutating func storePerson(_ metadata: PCOAssignmentMetadata, forKey key: String) {
        if metadata.assignments.isEmpty, metadata.suppressedTypeIDs.isEmpty,
           metadata.personID == nil, metadata.imagePlacement == .identity {
            byKey.removeValue(forKey: key)
        } else {
            byKey[key] = metadata
        }
    }
}

// MARK: - Display helpers

enum PCOGearDisplay {
    static func shortTitle(for definition: PCOAssignmentTypeDefinition) -> String {
        switch definition.id {
        case PCOAssignmentTypeID.mic: return "Mic"
        case PCOAssignmentTypeID.iem: return "IEM"
        default: return definition.title
        }
    }

    static func value(for itemRef: PCOEquipmentItemRef?, options: [PCOWirelessChannelOption] = []) -> String {
        switch itemRef {
        case .wireless(let ref):
            if let option = options.first(where: {
                $0.vendor == ref.vendor && $0.deviceID == ref.deviceID && $0.channelIndex == ref.channelIndex
            }) {
                return option.compactDisplayName
            }
            if let channel = ref.channelName?.trimmingCharacters(in: .whitespacesAndNewlines), !channel.isEmpty {
                return channel
            }
            return "\(ref.deviceName ?? "Receiver") CH \(ref.channelIndex)"
        case .rosterColumn(_, let columnTitle, _, let value):
            return value ?? columnTitle ?? "Roster value"
        case .text(let text):
            return text
        case nil:
            return "None"
        }
    }

    static func isMissing(_ itemRef: PCOEquipmentItemRef?) -> Bool {
        guard case .wireless(let ref)? = itemRef else { return false }
        return PCOWirelessOptions.liveDisplay(for: ref) == nil
    }

    /// The receiver or roster column an item comes from.
    static func origin(of itemRef: PCOEquipmentItemRef?) -> String? {
        switch itemRef {
        case .wireless(let ref):
            return ref.deviceName
        case .rosterColumn(_, let columnTitle, _, _):
            return columnTitle
        default:
            return nil
        }
    }

    static func firstName(_ name: String) -> String {
        name.split(separator: " ").first.map(String.init) ?? name
    }
}

// MARK: - Context shared by the rows

struct PCOGearEditorContext {
    let definitions: [PCOAssignmentTypeDefinition]
    let micOptions: [PCOWirelessChannelOption]
    let iemOptions: [PCOWirelessChannelOption]
    let showsMic: Bool
    let showsIEM: Bool
    let holders: [String: [PCOGearHolder]]
    let clashes: PCOGearClashes
    let equipmentRoster: DashboardRoster?

    func definition(for typeID: String) -> PCOAssignmentTypeDefinition {
        definitions.first { $0.id == typeID }
            ?? PCOAssignmentCatalog.definition(for: typeID, equipmentRoster: equipmentRoster)
    }

    func value(_ itemRef: PCOEquipmentItemRef?) -> String {
        PCOGearDisplay.value(for: itemRef, options: micOptions + iemOptions)
    }

    func order(of typeID: String) -> Int {
        definitions.firstIndex { $0.id == typeID } ?? Int.max
    }

    func options(for kind: PCOAssignmentValueKind) -> [PCOWirelessChannelOption] {
        switch kind {
        case .wirelessMic: return micOptions
        case .wirelessIEM: return iemOptions
        default: return []
        }
    }

    /// The placeholder types every row shows even when empty.
    var alwaysShownTypeIDs: [String] {
        var ids: [String] = []
        if showsMic { ids.append(PCOAssignmentTypeID.mic) }
        if showsIEM { ids.append(PCOAssignmentTypeID.iem) }
        return ids
    }

    /// Names holding an item, minus one person.
    func holderNames(itemKey: String?, excluding personKey: String?) -> [String] {
        guard let itemKey else { return [] }
        return (holders[itemKey] ?? [])
            .filter { $0.personKey != personKey }
            .map(\.personName)
    }
}

// MARK: - Sheet

struct PCOGearEditorSheet: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case people
        case defaults

        var id: String { rawValue }
        var title: String {
            switch self {
            case .people: return "People"
            case .defaults: return "Position Defaults"
            }
        }
    }

    private enum PeopleFilter {
        case noGear
        case clashes
    }

    @State private var draft: PCOTeamAssignmentsExtras
    @State private var tab: Tab = .people
    @State private var searchText: String = ""
    @State private var selectedTeam: String?
    @State private var peopleFilter: PeopleFilter?
    @ObservedObject private var store = ExternalDevicesStore.shared

    let equipmentRoster: DashboardRoster?
    let positionsByTeamName: [String: [String]]
    let cachedAssignments: [PCOTeamAssignmentRow]
    let onSave: (PCOTeamAssignmentsExtras) -> Void
    let onCancel: () -> Void

    init(
        initialExtras: PCOTeamAssignmentsExtras,
        equipmentRoster: DashboardRoster?,
        positionsByTeamName: [String: [String]],
        cachedAssignments: [PCOTeamAssignmentRow],
        onSave: @escaping (PCOTeamAssignmentsExtras) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _draft = State(initialValue: initialExtras)
        self.equipmentRoster = equipmentRoster
        self.positionsByTeamName = positionsByTeamName
        self.cachedAssignments = cachedAssignments
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        let context = makeContext()
        let coverage = PCOGearResolver.coverage(rows: cachedAssignments, extras: draft)

        VStack(alignment: .leading, spacing: 12) {
            header(coverage: coverage, context: context)

            Picker("View", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            toolbar(context: context)

            ScrollView {
                Group {
                    switch tab {
                    case .people: peopleList(context: context)
                    case .defaults: defaultsList(context: context)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 8)
            }

            Divider()

            HStack(spacing: 10) {
                Button("Clear All", role: .destructive) {
                    draft.clearAllGear()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.red)
                .disabled(draft.clearableAssignmentCounts.total == 0)
                .help("Removes every position default and every person's gear. Cancel undoes it.")

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save") { onSave(draft.normalizedForPersistence()) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        #if os(macOS)
        .frame(minWidth: 760, idealWidth: 840, minHeight: 560, idealHeight: 740)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #endif
    }

    // MARK: Header and toolbar

    private func header(coverage: PCOGearCoverage, context: PCOGearEditorContext) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Gear")
                .font(.title3.weight(.semibold))
            summaryText(coverage: coverage, context: context)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func summaryText(coverage: PCOGearCoverage, context: PCOGearEditorContext) -> Text {
        var parts = ["\(coverage.people) \(coverage.people == 1 ? "person" : "people")"]
        if context.showsMic {
            let n = coverage.count(for: PCOAssignmentTypeID.mic)
            parts.append("\(n) mic\(n == 1 ? "" : "s")")
        }
        if context.showsIEM {
            let n = coverage.count(for: PCOAssignmentTypeID.iem)
            parts.append("\(n) IEM\(n == 1 ? "" : "s")")
        }
        var text = Text(parts.joined(separator: " · "))
        if coverage.clashCount > 0 {
            text = text + Text(" · ") + Text("\(coverage.clashCount) clash\(coverage.clashCount == 1 ? "" : "es")").foregroundColor(.orange)
        }
        return text
    }

    private func toolbar(context: PCOGearEditorContext) -> some View {
        HStack(spacing: 8) {
            TextField(tab == .people ? "Search people or positions" : "Search positions", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)

            PCOEditorTeamTabs(teams: teamNames, selectedTeam: $selectedTeam)

            if tab == .people {
                let noGear = peopleRows(applyingFilter: nil).filter { personHasNoGear($0) }.count
                let clashing = peopleRows(applyingFilter: nil).filter { personClashes($0, context: context) }.count
                if noGear > 0 || peopleFilter == .noGear {
                    filterChip("No Gear (\(noGear))", filter: .noGear, tint: .primary)
                }
                if clashing > 0 || peopleFilter == .clashes {
                    filterChip("Clashes (\(clashing))", filter: .clashes, tint: .orange)
                }
            }
        }
    }

    private func filterChip(_ title: String, filter: PeopleFilter, tint: Color) -> some View {
        let isOn = peopleFilter == filter
        return Button {
            peopleFilter = isOn ? nil : filter
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(isOn ? Color.white : tint)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isOn ? Color.accentColor : Color.primary.opacity(0.06))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    // MARK: People

    @ViewBuilder
    private func peopleList(context: PCOGearEditorContext) -> some View {
        let rows = peopleRows(applyingFilter: peopleFilter, context: context)
        let sections = Dictionary(grouping: rows) { normalizedTeamName($0.teamName) }
        let teams = sections.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        if rows.isEmpty {
            emptyMessage(peopleFilter == nil ? "No one matches your search." : "No one matches this filter.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(teams, id: \.self) { team in
                    sectionHeader(team)
                    ForEach(sortedPeople(sections[team] ?? [])) { row in
                        PCOGearPersonRow(row: row, context: context, extras: $draft)
                    }
                }
            }
        }
    }

    private func peopleRows(applyingFilter filter: PeopleFilter?, context: PCOGearEditorContext? = nil) -> [PCOTeamAssignmentRow] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return cachedAssignments.filter { row in
            let team = normalizedTeamName(row.teamName)
            if let selectedTeam, selectedTeam != team { return false }
            if !query.isEmpty,
               !(row.personName.localizedCaseInsensitiveContains(query) ||
                 row.positionName.localizedCaseInsensitiveContains(query) ||
                 team.localizedCaseInsensitiveContains(query)) {
                return false
            }
            switch filter {
            case .noGear: return personHasNoGear(row)
            case .clashes: return context.map { personClashes(row, context: $0) } ?? true
            case nil: return true
            }
        }
    }

    private func personHasNoGear(_ row: PCOTeamAssignmentRow) -> Bool {
        !PCOGearResolver.resolve(row: row, extras: draft).contains {
            !PCOGearResolver.nonGearTypeIDs.contains($0.assignment.assignmentTypeID)
        }
    }

    private func personClashes(_ row: PCOTeamAssignmentRow, context: PCOGearEditorContext) -> Bool {
        context.clashes.involvedPeople.contains(PCOAssignmentMatchKey.key(for: row))
    }

    private func sortedPeople(_ rows: [PCOTeamAssignmentRow]) -> [PCOTeamAssignmentRow] {
        rows.sorted {
            let positionOrder = $0.positionName.localizedCaseInsensitiveCompare($1.positionName)
            if positionOrder != .orderedSame { return positionOrder == .orderedAscending }
            return $0.personName.localizedCaseInsensitiveCompare($1.personName) == .orderedAscending
        }
    }

    // MARK: Position defaults

    @ViewBuilder
    private func defaultsList(context: PCOGearEditorContext) -> some View {
        let sections = positionSections
        if sections.isEmpty {
            emptyMessage("No positions match your search.")
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(sections, id: \.team) { section in
                    sectionHeader(section.team)
                    let scheduled = section.positions.filter { scheduledCount(for: $0) > 0 }
                    let unscheduled = section.positions.filter { scheduledCount(for: $0) == 0 }
                    ForEach(scheduled, id: \.self) { position in
                        PCOGearPositionRow(positionName: position, scheduledCount: scheduledCount(for: position), context: context, extras: $draft)
                    }
                    if !unscheduled.isEmpty {
                        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            DisclosureGroup {
                                ForEach(unscheduled, id: \.self) { position in
                                    PCOGearPositionRow(positionName: position, scheduledCount: 0, context: context, extras: $draft)
                                }
                            } label: {
                                Text("Not scheduled this plan (\(unscheduled.count))")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 6)
                        } else {
                            ForEach(unscheduled, id: \.self) { position in
                                PCOGearPositionRow(positionName: position, scheduledCount: 0, context: context, extras: $draft)
                            }
                        }
                    }
                }
            }
        }
    }

    private var positionSections: [(team: String, positions: [String])] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        var grouped: [String: [String]] = [:]
        if !positionsByTeamName.isEmpty {
            for (rawTeam, positions) in positionsByTeamName {
                grouped[normalizedTeamName(rawTeam), default: []].append(contentsOf: positions)
            }
        }
        // Positions people hold this plan, even if the team catalogue
        // hasn't loaded.
        for row in cachedAssignments {
            grouped[normalizedTeamName(row.teamName), default: []].append(row.positionName)
        }
        return grouped.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .compactMap { team in
                if let selectedTeam, selectedTeam != team { return nil }
                var seen = Set<String>()
                let positions = (grouped[team] ?? []).compactMap { raw -> String? in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, seen.insert(PCORoleMatchKey.key(for: trimmed)).inserted else { return nil }
                    guard query.isEmpty || trimmed.localizedCaseInsensitiveContains(query) else { return nil }
                    return trimmed
                }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                return positions.isEmpty ? nil : (team, positions)
            }
    }

    private func scheduledCount(for position: String) -> Int {
        let key = PCORoleMatchKey.key(for: position)
        return Set(
            cachedAssignments
                .filter { PCORoleMatchKey.key(for: $0.positionName) == key }
                .map { PCOAssignmentMatchKey.key(for: $0) }
        ).count
    }

    // MARK: Shared pieces

    private func makeContext() -> PCOGearEditorContext {
        let micOptions = PCOWirelessOptions.availableChannels(for: .mic)
        let iemOptions = PCOWirelessOptions.availableChannels(for: .iem)
        let usedTypes = Set(
            draft.roleRulesByPosition.values.flatMap { $0.assignments.map(\.assignmentTypeID) } +
            draft.byKey.values.flatMap { $0.assignments.map(\.assignmentTypeID) }
        )
        let holders = PCOGearResolver.holders(rows: cachedAssignments, extras: draft)
        return PCOGearEditorContext(
            definitions: PCOAssignmentCatalog.definitions(equipmentRoster: equipmentRoster),
            micOptions: micOptions,
            iemOptions: iemOptions,
            showsMic: !micOptions.isEmpty || usedTypes.contains(PCOAssignmentTypeID.mic),
            showsIEM: !iemOptions.isEmpty || usedTypes.contains(PCOAssignmentTypeID.iem),
            holders: holders,
            clashes: PCOGearResolver.clashes(holders: holders),
            equipmentRoster: equipmentRoster
        )
    }

    private var teamNames: [String] {
        let assigned = Set(cachedAssignments.map { normalizedTeamName($0.teamName) })
        let catalog = Set(positionsByTeamName.keys.map { normalizedTeamName($0) })
        return Array(assigned.union(catalog)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func normalizedTeamName(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unassigned Team" : trimmed
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func emptyMessage(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 40)
    }
}

// MARK: - Slot model

/// One box in a person's or position's row.
private struct PCOGearSlot: Identifiable {
    enum Kind {
        /// Gear the person or position has (own or from the position default).
        case gear(PCOResolvedGear)
        /// An empty box the user can fill.
        case placeholder
        /// A position default this person has turned off.
        case turnedOff(hiddenDefault: PCOEquipmentAssignment)
        /// A text assignment added in this draft that has no text yet.
        case draftText(PCOEquipmentAssignment)
    }

    let id: String
    let definition: PCOAssignmentTypeDefinition
    let kind: Kind

    var typeID: String { definition.id }
}

private enum PCOGearSlotStyle {
    case fromDefault, own, placeholder, turnedOff, warning
}

// MARK: - Person row

private struct PCOGearPersonRow: View {
    let row: PCOTeamAssignmentRow
    let context: PCOGearEditorContext
    @Binding var extras: PCOTeamAssignmentsExtras

    private var personKey: String { PCOAssignmentMatchKey.key(for: row) }
    private var firstName: String { PCOGearDisplay.firstName(row.personName) }
    private var positionName: String { row.positionName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var roleRule: PCORoleWirelessRule? { extras.roleRulesByPosition[PCORoleMatchKey.key(for: row.positionName)] }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 10) {
                PCOPersonAvatarView(row: row, diameter: 30, photoSource: extras.personPhotoSource)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.personName)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Text(row.positionName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(width: 200, alignment: .leading)

            PCOGearFlowLayout(spacing: 6) {
                ForEach(slots) { slot in
                    slotView(slot)
                }
                PCOGearAddMenu(
                    definitions: addableDefinitions,
                    context: context,
                    personKey: personKey,
                    onPick: { typeID, itemRef in
                        extras.setPersonItem(personKey: personKey, typeID: typeID, replacing: nil, itemRef: itemRef)
                    }
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }

    // MARK: Slots

    private var slots: [PCOGearSlot] {
        let metadata = extras.byKey[personKey]
        let resolved = PCOGearResolver.resolve(roleRule: roleRule, metadata: metadata, positionName: positionName)
        var result: [PCOGearSlot] = []
        var ordinal: [String: Int] = [:]
        func nextID(_ typeID: String) -> String {
            let n = ordinal[typeID, default: 0]
            ordinal[typeID] = n + 1
            return "\(typeID)#\(n)"
        }

        for gear in resolved {
            let typeID = gear.assignment.assignmentTypeID
            result.append(PCOGearSlot(id: nextID(typeID), definition: context.definition(for: typeID), kind: .gear(gear)))
        }
        let shownTypes = Set(result.map(\.typeID))
        for assignment in metadata?.assignments ?? []
        where !assignment.isConfigured && !shownTypes.contains(assignment.assignmentTypeID) {
            let definition = context.definition(for: assignment.assignmentTypeID)
            guard definition.valueKind == .text else { continue }
            result.append(PCOGearSlot(id: nextID(definition.id), definition: definition, kind: .draftText(assignment)))
        }
        for typeID in metadata?.suppressedTypeIDs ?? [] {
            guard let hidden = roleRule?.assignments.first(where: { $0.assignmentTypeID == typeID && $0.isConfigured }) else { continue }
            result.append(PCOGearSlot(id: nextID(typeID), definition: context.definition(for: typeID), kind: .turnedOff(hiddenDefault: hidden)))
        }
        let present = Set(result.map(\.typeID))
        for typeID in context.alwaysShownTypeIDs where !present.contains(typeID) {
            result.append(PCOGearSlot(id: nextID(typeID), definition: context.definition(for: typeID), kind: .placeholder))
        }
        return result.sorted {
            let lhs = context.order(of: $0.typeID), rhs = context.order(of: $1.typeID)
            return lhs != rhs ? lhs < rhs : $0.id < $1.id
        }
    }

    private var addableDefinitions: [PCOAssignmentTypeDefinition] {
        let present = Set(slots.map(\.typeID))
        return context.definitions.filter { !present.contains($0.id) }
    }

    @ViewBuilder
    private func slotView(_ slot: PCOGearSlot) -> some View {
        let title = PCOGearDisplay.shortTitle(for: slot.definition)
        if slot.definition.valueKind == .text {
            PCOGearTextSlot(
                title: title,
                text: textBinding(for: slot),
                prompt: textPrompt(for: slot),
                caption: textCaption(for: slot),
                style: textStyle(for: slot)
            )
        } else {
            let display = display(for: slot)
            PCOGearMenuSlot(
                title: title,
                value: display.value,
                caption: display.caption,
                style: display.style,
                strikesValue: { if case .turnedOff = slot.kind { return true } else { return false } }()
            ) {
                menuContent(for: slot)
            }
        }
    }

    private func display(for slot: PCOGearSlot) -> (value: String, caption: String, style: PCOGearSlotStyle) {
        switch slot.kind {
        case .placeholder:
            return ("Choose…", "No default", .placeholder)
        case .draftText:
            return ("", "Set for \(firstName)", .own)
        case .turnedOff(let hidden):
            return (context.value(hidden.itemRef), "None for \(firstName)", .turnedOff)
        case .gear(let gear):
            let value = context.value(gear.assignment.itemRef)
            let itemKey = PCOGearResolver.itemKey(for: gear.assignment.itemRef)
            let others = context.clashes.otherNames(itemKey: itemKey, excluding: personKey)
            if !others.isEmpty {
                return (value, "Also \(others.joined(separator: ", "))", .warning)
            }
            if PCOGearDisplay.isMissing(gear.assignment.itemRef) {
                return (value, "Receiver missing", .warning)
            }
            switch gear.source {
            case .person:
                if let replaced = gear.replacedDefault {
                    return (value, "Set for \(firstName) · replaces \(context.value(replaced.itemRef))", .own)
                }
                return (value, "Set for \(firstName)", .own)
            case .position(let name):
                return (value, "\(name) default", .fromDefault)
            }
        }
    }

    // MARK: Menu

    @ViewBuilder
    private func menuContent(for slot: PCOGearSlot) -> some View {
        let current: PCOEquipmentAssignment? = {
            if case .gear(let gear) = slot.kind { return gear.assignment }
            return nil
        }()
        let ownAssignmentID: UUID? = {
            if case .gear(let gear) = slot.kind, gear.source == .person { return gear.assignment.id }
            return nil
        }()

        PCOGearOptionItems(
            definition: slot.definition,
            context: context,
            selectedItemKey: PCOGearResolver.itemKey(for: current?.itemRef),
            excludingPersonKey: personKey,
            onPick: { itemRef in
                extras.setPersonItem(personKey: personKey, typeID: slot.typeID, replacing: ownAssignmentID, itemRef: itemRef)
            }
        )

        Divider()

        let roleDefault = roleRule?.assignments.first { $0.assignmentTypeID == slot.typeID && $0.isConfigured }
        let typeTitle = PCOGearDisplay.shortTitle(for: slot.definition)
        let isTurnedOff: Bool = { if case .turnedOff = slot.kind { return true } else { return false } }()

        if ownAssignmentID != nil || isTurnedOff {
            Button {
                extras.usePositionDefault(personKey: personKey, typeID: slot.typeID)
            } label: {
                Text("Use \(positionName) Default")
                if let roleDefault {
                    Text(context.value(roleDefault.itemRef))
                } else {
                    Text("\(positionName) has no default \(typeTitle.lowercased() == "iem" ? "IEM" : typeTitle.lowercased())")
                }
            }
        }
        if roleDefault != nil {
            if !isTurnedOff {
                Button("No \(typeTitle) for \(firstName)") {
                    extras.turnOffGear(personKey: personKey, typeID: slot.typeID)
                }
            }
        } else if let ownAssignmentID {
            Button("Remove \(typeTitle) for \(firstName)") {
                extras.removePersonAssignment(personKey: personKey, assignmentID: ownAssignmentID)
            }
        }
    }

    // MARK: Text

    private func textBinding(for slot: PCOGearSlot) -> Binding<String> {
        Binding(
            get: {
                let own = extras.byKey[personKey]?.assignments.first { $0.assignmentTypeID == slot.typeID }
                if case .text(let value)? = own?.itemRef { return value }
                return ""
            },
            set: { newValue in
                let own = extras.byKey[personKey]?.assignments.first { $0.assignmentTypeID == slot.typeID }
                // Keep an empty draft entry rather than removing it, so the
                // field stays put while typing; Save drops empty ones.
                extras.setPersonItem(
                    personKey: personKey,
                    typeID: slot.typeID,
                    replacing: own?.id,
                    itemRef: newValue.isEmpty ? nil : .text(newValue)
                )
            }
        )
    }

    private func textPrompt(for slot: PCOGearSlot) -> String {
        if case .gear(let gear) = slot.kind, case .position = gear.source,
           case .text(let value)? = gear.assignment.itemRef {
            return value
        }
        return slot.definition.placeholder
    }

    private func textCaption(for slot: PCOGearSlot) -> String {
        if case .gear(let gear) = slot.kind, case .position(let name) = gear.source {
            return "\(name) default · type to change"
        }
        return "Set for \(firstName)"
    }

    private func textStyle(for slot: PCOGearSlot) -> PCOGearSlotStyle {
        if case .gear(let gear) = slot.kind, case .position = gear.source { return .fromDefault }
        return .own
    }
}

// MARK: - Position row

private struct PCOGearPositionRow: View {
    let positionName: String
    let scheduledCount: Int
    let context: PCOGearEditorContext
    @Binding var extras: PCOTeamAssignmentsExtras

    private var rule: PCORoleWirelessRule? { extras.roleRulesByPosition[PCORoleMatchKey.key(for: positionName)] }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(positionName)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text(scheduledText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .frame(width: 200, alignment: .leading)

            PCOGearFlowLayout(spacing: 6) {
                ForEach(slots) { slot in
                    slotView(slot)
                }
                PCOGearAddMenu(
                    definitions: addableDefinitions,
                    context: context,
                    personKey: nil,
                    onPick: { typeID, itemRef in
                        extras.setPositionItem(positionName: positionName, typeID: typeID, replacing: nil, itemRef: itemRef)
                    }
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 7)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1)
        }
    }

    private var scheduledText: String {
        switch scheduledCount {
        case 0: return "Nobody this plan"
        case 1: return "1 person this plan"
        default: return "\(scheduledCount) people this plan"
        }
    }

    private var slots: [PCOGearSlot] {
        var result: [PCOGearSlot] = []
        var ordinal: [String: Int] = [:]
        for assignment in rule?.assignments ?? [] {
            let typeID = assignment.assignmentTypeID
            let definition = context.definition(for: typeID)
            if !assignment.isConfigured && definition.valueKind != .text { continue }
            let n = ordinal[typeID, default: 0]
            ordinal[typeID] = n + 1
            let gear = PCOResolvedGear(assignment: assignment, source: .position(positionName), replacedDefault: nil)
            result.append(PCOGearSlot(id: "\(typeID)#\(n)", definition: definition, kind: .gear(gear)))
        }
        let present = Set(result.map(\.typeID))
        for typeID in context.alwaysShownTypeIDs where !present.contains(typeID) {
            result.append(PCOGearSlot(id: "\(typeID)#0", definition: context.definition(for: typeID), kind: .placeholder))
        }
        return result.sorted {
            let lhs = context.order(of: $0.typeID), rhs = context.order(of: $1.typeID)
            return lhs != rhs ? lhs < rhs : $0.id < $1.id
        }
    }

    private var addableDefinitions: [PCOAssignmentTypeDefinition] {
        let present = Set(slots.map(\.typeID))
        return context.definitions.filter { !present.contains($0.id) }
    }

    @ViewBuilder
    private func slotView(_ slot: PCOGearSlot) -> some View {
        let title = PCOGearDisplay.shortTitle(for: slot.definition)
        let assignment: PCOEquipmentAssignment? = {
            if case .gear(let gear) = slot.kind { return gear.assignment }
            return nil
        }()

        if slot.definition.valueKind == .text {
            PCOGearTextSlot(
                title: title,
                text: Binding(
                    get: {
                        if case .text(let value)? = assignment?.itemRef { return value }
                        return ""
                    },
                    set: { newValue in
                        extras.setPositionItem(
                            positionName: positionName,
                            typeID: slot.typeID,
                            replacing: assignment?.id,
                            itemRef: newValue.isEmpty ? nil : .text(newValue)
                        )
                    }
                ),
                prompt: slot.definition.placeholder,
                caption: "Everyone in \(positionName)",
                style: .own
            )
        } else {
            let isPlaceholder = assignment == nil
            let offline = PCOGearDisplay.isMissing(assignment?.itemRef)
            PCOGearMenuSlot(
                title: title,
                value: isPlaceholder ? "Choose…" : context.value(assignment?.itemRef),
                caption: isPlaceholder ? "No default" : (offline ? "Receiver missing" : (PCOGearDisplay.origin(of: assignment?.itemRef) ?? " ")),
                style: isPlaceholder ? .placeholder : (offline ? .warning : .own),
                strikesValue: false
            ) {
                PCOGearOptionItems(
                    definition: slot.definition,
                    context: context,
                    selectedItemKey: PCOGearResolver.itemKey(for: assignment?.itemRef),
                    excludingPersonKey: nil,
                    onPick: { itemRef in
                        extras.setPositionItem(positionName: positionName, typeID: slot.typeID, replacing: assignment?.id, itemRef: itemRef)
                    }
                )
                if let assignment {
                    Divider()
                    Button("No Default \(title)") {
                        extras.removePositionAssignment(positionName: positionName, assignmentID: assignment.id)
                    }
                }
            }
        }
    }
}

// MARK: - Option menu items

/// The choices for one slot: wireless channels grouped by receiver, or the
/// values of an equipment-roster column. Each shows who in the plan holds it.
private struct PCOGearOptionItems: View {
    let definition: PCOAssignmentTypeDefinition
    let context: PCOGearEditorContext
    let selectedItemKey: String?
    let excludingPersonKey: String?
    let onPick: (PCOEquipmentItemRef) -> Void

    var body: some View {
        switch definition.valueKind {
        case .wirelessMic, .wirelessIEM:
            let options = context.options(for: definition.valueKind)
            if options.isEmpty {
                Text(definition.valueKind == .wirelessMic ? "No wireless mic receivers set up" : "No IEM transmitters set up")
            } else {
                ForEach(receiverGroups(options), id: \.deviceID) { group in
                    Section(group.name) {
                        ForEach(group.options) { option in
                            let ref = PCOEquipmentItemRef.wireless(
                                PCOAssignmentWirelessRef(
                                    vendor: option.vendor,
                                    deviceID: option.deviceID,
                                    channelIndex: option.channelIndex,
                                    deviceName: option.deviceName,
                                    channelName: option.channelName
                                )
                            )
                            item(title: option.channelName?.isEmpty == false ? option.compactDisplayName : "CH \(option.channelIndex)", itemRef: ref)
                        }
                    }
                }
            }
        case .rosterChoice:
            if let columnID = definition.rosterColumnID, !definition.rosterOptions.isEmpty {
                Section(definition.title) {
                    ForEach(definition.rosterOptions) { option in
                        item(
                            title: option.value,
                            itemRef: .rosterColumn(columnID: columnID, columnTitle: definition.title, rowID: option.rowID, value: option.value)
                        )
                    }
                }
            } else {
                Text("No values in the equipment roster")
            }
        case .text:
            EmptyView()
        }
    }

    @ViewBuilder
    private func item(title: String, itemRef: PCOEquipmentItemRef) -> some View {
        let itemKey = PCOGearResolver.itemKey(for: itemRef)
        let isSelected = itemKey != nil && itemKey == selectedItemKey
        let holders = context.holderNames(itemKey: itemKey, excluding: excludingPersonKey)
        Button {
            onPick(itemRef)
        } label: {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
            if !holders.isEmpty {
                Text((isSelected ? "Also " : "") + holders.joined(separator: ", "))
            }
        }
    }

    private struct ReceiverGroup {
        let deviceID: UUID
        let name: String
        var options: [PCOWirelessChannelOption]
    }

    private func receiverGroups(_ options: [PCOWirelessChannelOption]) -> [ReceiverGroup] {
        var groups: [ReceiverGroup] = []
        for option in options.sorted(by: {
            let nameOrder = $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return $0.channelIndex < $1.channelIndex
        }) {
            if let index = groups.firstIndex(where: { $0.deviceID == option.deviceID }) {
                groups[index].options.append(option)
            } else {
                groups.append(ReceiverGroup(deviceID: option.deviceID, name: option.deviceName, options: [option]))
            }
        }
        return groups
    }
}

// MARK: - Add menu

private struct PCOGearAddMenu: View {
    let definitions: [PCOAssignmentTypeDefinition]
    let context: PCOGearEditorContext
    let personKey: String?
    let onPick: (String, PCOEquipmentItemRef?) -> Void

    var body: some View {
        if !definitions.isEmpty {
            Menu {
                ForEach(definitions) { definition in
                    if definition.valueKind == .text {
                        Button(definition.title) { onPick(definition.id, nil) }
                    } else {
                        Menu(definition.title) {
                            PCOGearOptionItems(
                                definition: definition,
                                context: context,
                                selectedItemKey: nil,
                                excludingPersonKey: personKey,
                                onPick: { onPick(definition.id, $0) }
                            )
                        }
                    }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add gear")
            .accessibilityLabel("Add gear")
        }
    }
}

// MARK: - Slot views

private struct PCOGearSlotChrome: ViewModifier {
    let style: PCOGearSlotStyle

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(minWidth: 128, maxWidth: 230, minHeight: 44, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(fill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(stroke, style: StrokeStyle(lineWidth: 1, dash: style == .placeholder ? [4, 3] : []))
            )
    }

    private var fill: Color {
        switch style {
        case .fromDefault: return Color.primary.opacity(0.05)
        case .own: return Color.accentColor.opacity(0.16)
        case .placeholder: return .clear
        case .turnedOff: return Color.primary.opacity(0.03)
        case .warning: return Color.orange.opacity(0.13)
        }
    }

    private var stroke: Color {
        switch style {
        case .placeholder: return Color.primary.opacity(0.2)
        case .warning: return Color.orange.opacity(0.45)
        default: return .clear
        }
    }
}

private struct PCOGearSlotLabels: View {
    let title: String
    let value: String
    let caption: String
    let style: PCOGearSlotStyle
    let strikesValue: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
            Text(value)
                .font(.callout.weight(style == .fromDefault || style == .placeholder || style == .turnedOff ? .regular : .semibold))
                .foregroundStyle(valueColor)
                .strikethrough(strikesValue)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(captionColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private var valueColor: Color {
        switch style {
        case .fromDefault: return .secondary
        case .placeholder, .turnedOff: return Color.secondary.opacity(0.8)
        case .warning: return caption == "Receiver missing" ? .orange : .primary
        case .own: return .primary
        }
    }

    private var captionColor: Color {
        switch style {
        case .own: return Color.accentColor
        case .warning: return .orange
        default: return .secondary
        }
    }
}

private struct PCOGearMenuSlot<MenuContent: View>: View {
    let title: String
    let value: String
    let caption: String
    let style: PCOGearSlotStyle
    let strikesValue: Bool
    @ViewBuilder let menuContent: () -> MenuContent

    var body: some View {
        Menu {
            menuContent()
        } label: {
            PCOGearSlotLabels(title: title, value: value, caption: caption, style: style, strikesValue: strikesValue)
                .modifier(PCOGearSlotChrome(style: style))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("\(title): \(value). \(caption)")
    }
}

private struct PCOGearTextSlot: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let caption: String
    let style: PCOGearSlotStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
            TextField(title, text: $text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .font(.callout)
                .labelsHidden()
                .frame(width: 190)
            Text(caption)
                .font(.caption2)
                .foregroundStyle(style == .own ? Color.accentColor : .secondary)
                .lineLimit(1)
        }
        .modifier(PCOGearSlotChrome(style: style))
    }
}

// MARK: - Flow layout

/// Lays slots out left to right, wrapping onto new lines.
struct PCOGearFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += lineHeight + spacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        var line: [(LayoutSubview, CGSize, CGFloat)] = []

        func flush() {
            for (subview, size, originX) in line {
                subview.place(
                    at: CGPoint(x: originX, y: y + (lineHeight - size.height) / 2),
                    proposal: ProposedViewSize(size)
                )
            }
            line.removeAll()
        }

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                flush()
                y += lineHeight + spacing
                x = bounds.minX
                lineHeight = 0
            }
            line.append((subview, size, x))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        flush()
    }
}
