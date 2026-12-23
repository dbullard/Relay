//
//  RosterTeamAssignmentsModule.swift
//  Relay
//
//  Mirrors the PCO Team Assignments module but uses a People roster as
//  the data source. First pass: roster + column mapping, sort/group,
//  optional avatars, and per-row metadata storage keyed by roster row UUID.
//

import SwiftUI

// MARK: - Sort Modes

enum RosterTeamAssignmentSortMode: String, Codable, CaseIterable, Identifiable {
    case rosterOrder
    case position
    case personName
    case teamName

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rosterOrder: return "Roster order"
        case .position:    return "Position"
        case .personName:  return "Person"
        case .teamName:    return "Team"
        }
    }
}

// MARK: - Equipment Item Ref (per-person notes / picks)

/// A single equipment slot pinned to a person in the roster. For first
/// pass we support a free-text note; equipment-roster column references
/// can be added later once we wire the picker UI.
struct RosterEquipmentItemRef: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var label: String = ""
    var text: String = ""

    init(id: UUID = UUID(), label: String = "", text: String = "") {
        self.id = id
        self.label = label
        self.text = text
    }
}

// MARK: - Per-row Metadata

struct RosterAssignmentMetadata: Codable, Equatable {
    var imagePlacement: PersonImagePlacement
    var equipmentItems: [RosterEquipmentItemRef]

    init(
        imagePlacement: PersonImagePlacement = .identity,
        equipmentItems: [RosterEquipmentItemRef] = []
    ) {
        self.imagePlacement = imagePlacement
        self.equipmentItems = equipmentItems
    }

    var isEmpty: Bool {
        imagePlacement == .identity
            && equipmentItems.allSatisfy { $0.text.isEmpty && $0.label.isEmpty }
    }
}

// MARK: - Extras (config-stored side data)

struct RosterTeamAssignmentsExtras: Codable, Equatable {
    /// Per-row metadata keyed by roster row UUID string for stable JSON.
    var byRowID: [String: RosterAssignmentMetadata]
    var showPersonAvatars: Bool

    init(
        byRowID: [String: RosterAssignmentMetadata] = [:],
        showPersonAvatars: Bool = false
    ) {
        self.byRowID = byRowID
        self.showPersonAvatars = showPersonAvatars
    }

    func metadata(for rowID: UUID) -> RosterAssignmentMetadata? {
        byRowID[rowID.uuidString]
    }

    mutating func setMetadata(_ metadata: RosterAssignmentMetadata?, for rowID: UUID) {
        let key = rowID.uuidString
        if let metadata, !metadata.isEmpty {
            byRowID[key] = metadata
        } else {
            byRowID.removeValue(forKey: key)
        }
    }
}

// MARK: - Module Configuration

struct RosterTeamAssignmentsConfig: Codable, Equatable {
    var selectedRosterID: UUID?
    var nameColumnID: UUID?
    var positionColumnID: UUID?
    var teamColumnID: UUID?
    var notesColumnID: UUID?
    var sortMode: RosterTeamAssignmentSortMode
    var groupByTeam: Bool
    var showHeader: Bool
    var extras: RosterTeamAssignmentsExtras
    /// The people to show on computers that share the tab; nil on tabs that aren't shared.
    var rosterCopy: SharedRosterCopy? = nil

    init(
        selectedRosterID: UUID? = nil,
        nameColumnID: UUID? = nil,
        positionColumnID: UUID? = nil,
        teamColumnID: UUID? = nil,
        notesColumnID: UUID? = nil,
        sortMode: RosterTeamAssignmentSortMode = .rosterOrder,
        groupByTeam: Bool = false,
        showHeader: Bool = true,
        extras: RosterTeamAssignmentsExtras = RosterTeamAssignmentsExtras()
    ) {
        self.selectedRosterID = selectedRosterID
        self.nameColumnID = nameColumnID
        self.positionColumnID = positionColumnID
        self.teamColumnID = teamColumnID
        self.notesColumnID = notesColumnID
        self.sortMode = sortMode
        self.groupByTeam = groupByTeam
        self.showHeader = showHeader
        self.extras = extras
    }

    static func defaults() -> RosterTeamAssignmentsConfig {
        RosterTeamAssignmentsConfig()
    }
}

/// A roster that travels with a shared tab, because rosters themselves stay on each computer.
struct SharedRosterCopy: Codable, Equatable {
    /// The tile's roster choice this copy was made for; nil for "Default People roster".
    var selection: UUID?
    var roster: DashboardRoster
    /// The computer that keeps it up to date, by device ID.
    var madeBy: String

    /// `tabs` with the copies this computer keeps brought up to date. The host's own roster
    /// always counts. A joined computer makes a copy only when someone there chooses a roster
    /// (`previous` is the tabs before that), so two computers never take turns replacing it.
    static func refreshed(
        in tabs: [DashboardTab], previous: [DashboardTab], rosters: [DashboardRoster], thisDeviceID: String
    ) -> [DashboardTab] {
        tabs.map { tab in
            guard tab.tiles.contains(where: { $0.modules?.contains(where: isRosterTile) == true }) else { return tab }
            var tab = tab
            let before = previous.first { $0.id == tab.id }
            for t in tab.tiles.indices {
                for m in (tab.tiles[t].modules ?? []).indices {
                    guard let module = tab.tiles[t].modules?[m], isRosterTile(module) else { continue }
                    let config = module.rosterTeamAssignmentsConfig ?? .defaults()
                    let copy = refreshed(config, in: tab, before: before, moduleID: module.id, rosters: rosters, thisDeviceID: thisDeviceID)
                    guard copy != config.rosterCopy else { continue }
                    var updated = config
                    updated.rosterCopy = copy
                    tab.tiles[t].modules?[m].rosterTeamAssignmentsConfig = updated
                }
            }
            return tab
        }
    }

    private static func refreshed(
        _ config: RosterTeamAssignmentsConfig, in tab: DashboardTab, before: DashboardTab?, moduleID: UUID,
        rosters: [DashboardRoster], thisDeviceID: String
    ) -> SharedRosterCopy? {
        let live = RosterTeamAssignmentsResolver.rosterHere(config: config, tab: tab, sharedRosters: rosters)
        let current = config.validRosterCopy
        guard tab.syncGroupID != nil else {
            // Kept only while it shows people this computer doesn't have (a tab that was joined).
            guard let current, !rosters.contains(where: { $0.id == current.roster.id }) else { return nil }
            return current
        }
        let fresh = live.map { SharedRosterCopy(selection: config.selectedRosterID, roster: $0, madeBy: thisDeviceID) }
        if tab.syncIsOwner { return fresh ?? current }
        if let current { return current.madeBy == thisDeviceID ? fresh ?? current : current }
        // No copy fits the choice. Someone here may just have made it.
        guard config.rosterCopy == nil else { return fresh ?? config.rosterCopy }
        guard let before else { return nil }
        let module = before.tiles.lazy.flatMap { $0.modules ?? [] }.first { $0.id == moduleID }
        guard let module else { return config.selectedRosterID == nil ? nil : fresh }
        return module.rosterTeamAssignmentsConfig?.selectedRosterID == config.selectedRosterID ? nil : fresh
    }

    private static func isRosterTile(_ module: DashboardModuleModel) -> Bool {
        if case .rosterTeamAssignments = module.kind { return true }
        return false
    }
}

extension RosterTeamAssignmentsConfig {
    /// The copy, when it was made for the roster the tile is set to now.
    var validRosterCopy: SharedRosterCopy? {
        rosterCopy.flatMap { $0.selection == selectedRosterID ? $0 : nil }
    }
}

// MARK: - Derived Display Row

struct RosterTeamAssignmentDisplayRow: Identifiable, Equatable {
    let id: UUID            // roster row UUID
    let name: String
    let position: String
    let team: String?
    let notes: String?
}

// MARK: - Resolution Helpers

enum RosterTeamAssignmentsResolver {

    /// The roster to show. On a shared tab that's the copy that came with it, so every computer
    /// shows the same people. A roster that isn't here is never swapped for another.
    static func resolveRoster(
        config: RosterTeamAssignmentsConfig,
        tab: DashboardTab,
        sharedRosters: [DashboardRoster]
    ) -> DashboardRoster? {
        let here = rosterHere(config: config, tab: tab, sharedRosters: sharedRosters)
        guard let copy = config.validRosterCopy?.roster else {
            // "Default" means the host's, which isn't known yet.
            if tab.syncGroupID != nil, !tab.syncIsOwner, config.selectedRosterID == nil { return nil }
            return here
        }
        return tab.syncGroupID != nil || !sharedRosters.contains { $0.id == copy.id } ? copy : here
    }

    /// The roster the tile is set to, from this computer's own.
    static func rosterHere(
        config: RosterTeamAssignmentsConfig,
        tab: DashboardTab,
        sharedRosters: [DashboardRoster]
    ) -> DashboardRoster? {
        if let id = config.selectedRosterID {
            return sharedRosters.first { $0.id == id && $0.kind == .people }
        }
        return tab.sharedRoster(for: .people, from: sharedRosters)
            ?? sharedRosters.first(where: { $0.kind == .people })
    }

    /// Picks a column ID from config, falling back to a column whose title
    /// matches the requested label (case-insensitive).
    static func resolveColumnID(
        explicit: UUID?,
        titleHint: String,
        in roster: DashboardRoster
    ) -> UUID? {
        if let explicit, roster.columns.contains(where: { $0.id == explicit }) {
            return explicit
        }
        return roster.columns.first(where: {
            $0.title.localizedCaseInsensitiveCompare(titleHint) == .orderedSame
        })?.id
    }

    static func displayRows(
        config: RosterTeamAssignmentsConfig,
        roster: DashboardRoster
    ) -> [RosterTeamAssignmentDisplayRow] {
        let nameID = resolveColumnID(explicit: config.nameColumnID, titleHint: "Name", in: roster)
        let positionID = resolveColumnID(explicit: config.positionColumnID, titleHint: "Position", in: roster)
        let teamID = resolveColumnID(explicit: config.teamColumnID, titleHint: "Team", in: roster)
        let notesID = resolveColumnID(explicit: config.notesColumnID, titleHint: "Notes", in: roster)

        let rows: [RosterTeamAssignmentDisplayRow] = roster.rows.map { row in
            let name = nameID.flatMap { row.values[$0.uuidString] }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let position = positionID.flatMap { row.values[$0.uuidString] }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let team = teamID.flatMap { row.values[$0.uuidString] }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let notes = notesID.flatMap { row.values[$0.uuidString] }?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            return RosterTeamAssignmentDisplayRow(
                id: row.id,
                name: name,
                position: position,
                team: (team?.isEmpty ?? true) ? nil : team,
                notes: (notes?.isEmpty ?? true) ? nil : notes
            )
        }

        return sort(rows, mode: config.sortMode, roster: roster)
    }

    private static func sort(
        _ rows: [RosterTeamAssignmentDisplayRow],
        mode: RosterTeamAssignmentSortMode,
        roster: DashboardRoster
    ) -> [RosterTeamAssignmentDisplayRow] {
        switch mode {
        case .rosterOrder:
            return rows
        case .position:
            return rows.sorted {
                $0.position.localizedCaseInsensitiveCompare($1.position) == .orderedAscending
            }
        case .personName:
            return rows.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        case .teamName:
            return rows.sorted {
                ($0.team ?? "").localizedCaseInsensitiveCompare($1.team ?? "") == .orderedAscending
            }
        }
    }
}

// MARK: - Avatar (uses shared person-image folder, like PCO)

struct RosterPersonAvatarView: View {
    let name: String
    var placement: PersonImagePlacement = .identity
    var diameter: CGFloat = 44

    @AppStorage("dashboard_personImageFolder") private var personImageFolder: String = ""
    @AppStorage("dashboard_personImageFolderBookmark") private var personImageFolderBookmarkData: Data?
    @Environment(\.displayScale) private var displayScale

    @State private var resolved: Image?

    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.12))
            if let resolved {
                resolved
                    .resizable()
                    .scaledToFill()
                    .scaleEffect(CGFloat(placement.scale))
                    .offset(
                        x: CGFloat(placement.offsetX) * diameter,
                        y: CGFloat(placement.offsetY) * diameter
                    )
            } else {
                Text(initials)
                    .font(.system(size: diameter * 0.42, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .task(id: lookupKey) {
            await resolve()
        }
    }

    private var initials: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "?" }
        let parts = trimmed.split(separator: " ")
        let chars = parts.prefix(2).compactMap { $0.first.map(String.init) }
        return chars.joined().uppercased()
    }

    private var targetMaxPixel: CGFloat {
        max(64, diameter * max(displayScale, 1) * 1.5)
    }

    private var lookupKey: String {
        [
            name,
            personImageFolder,
            String(personImageFolderBookmarkData?.count ?? 0),
            String(Int(targetMaxPixel))
        ].joined(separator: "|")
    }

    private func resolve() async {
        let lookupName = name
        let folder = personImageFolder
        let bookmark = personImageFolderBookmarkData
        let target = Int(targetMaxPixel.rounded(.up))
        let resolvedImage = await Task.detached(priority: .utility) {
            return PCOPersonImageResolver.image(
                forName: lookupName,
                personID: nil,
                folderPath: folder,
                folderBookmarkData: bookmark,
                targetMaxPixel: target
            )
        }.value
        await MainActor.run {
            if let resolvedImage {
                #if os(macOS)
                self.resolved = Image(nsImage: resolvedImage)
                #else
                self.resolved = Image(uiImage: resolvedImage)
                #endif
            } else {
                self.resolved = nil
            }
        }
    }
}

// MARK: - Tile View

struct RosterTeamAssignmentsModuleView: View {
    @Binding var config: RosterTeamAssignmentsConfig
    let tab: DashboardTab
    let sharedRosters: [DashboardRoster]
    @ObservedObject private var viewModes = SyncedTabViewModes.shared
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering

    // Scale with Dynamic Type; the smallest label stays at 11pt or more.
    @ScaledMetric(relativeTo: .caption2) private var labelFontSize: CGFloat = 11
    @ScaledMetric(relativeTo: .body) private var nameFontSize: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var notesFontSize: CGFloat = 12

    /// Settings can't be opened while only viewing.
    static func missingRosterHint(isViewOnly: Bool) -> String {
        isViewOnly
            ? "Switch this tab to Edit, then choose another in the tile\u{2019}s settings."
            : "Choose another in the tile\u{2019}s settings."
    }

    private var resolvedRoster: DashboardRoster? {
        RosterTeamAssignmentsResolver.resolveRoster(
            config: config,
            tab: tab,
            sharedRosters: sharedRosters
        )
    }

    private var displayRows: [RosterTeamAssignmentDisplayRow] {
        guard let roster = resolvedRoster else { return [] }
        return RosterTeamAssignmentsResolver.displayRows(config: config, roster: roster)
    }

    private var groupedRows: [(team: String?, rows: [RosterTeamAssignmentDisplayRow])] {
        if !config.groupByTeam {
            return [(nil, displayRows)]
        }
        let grouped = Dictionary(grouping: displayRows) { $0.team ?? "" }
        return grouped
            .sorted { lhs, rhs in
                lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
            }
            .map { (team: $0.key.isEmpty ? nil : $0.key, rows: $0.value) }
    }

    var body: some View {
        // The empty states sit outside the scroll view: inside one they had no height of
        // their own, so a tile with no roster looked blank.
        if resolvedRoster == nil {
            if config.selectedRosterID != nil {
                ModuleEmptyState(
                    "This tile\u{2019}s roster isn\u{2019}t here",
                    systemImage: "person.2.slash",
                    hint: Self.missingRosterHint(isViewOnly: viewModes.isViewOnly(tab))
                )
            } else {
                ModuleEmptyState(
                    "No People roster",
                    systemImage: "person.2.slash",
                    hint: tab.syncGroupID != nil && !tab.syncIsOwner
                        ? "Create one in Rosters on the computer that shares this tab."
                        : "Create one in Rosters."
                )
            }
        } else if displayRows.isEmpty {
            ModuleEmptyState(
                "This roster has no people",
                systemImage: "person.2",
                hint: "Add rows to it in Rosters."
            )
        } else if isLANSnapshotRendering {
            // The picture other computers see draws a scrolling list empty, so it gets the
            // rows as they'd sit at the top of the list.
            rows
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        } else {
            // Scrolls when the roster is taller than the tile instead of clipping rows.
            ScrollView(.vertical) {
                rows
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var content: some View {
        ForEach(Array(groupedRows.enumerated()), id: \.offset) { _, group in
            if let team = group.team, config.groupByTeam {
                Text(team.uppercased())
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            VStack(alignment: .leading, spacing: 5) {
                ForEach(group.rows) { row in
                    rowCard(row)
                }
            }
        }
    }

    @ViewBuilder
    private func rowCard(_ row: RosterTeamAssignmentDisplayRow) -> some View {
        let metadata = config.extras.metadata(for: row.id)
        let showsAvatar = config.extras.showPersonAvatars

        HStack(alignment: .center, spacing: 10) {
            if showsAvatar {
                RosterPersonAvatarView(
                    name: row.name,
                    placement: metadata?.imagePlacement ?? .identity,
                    diameter: 44
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                if !row.position.isEmpty {
                    // Plain fills on the chips: the row card is the only material layer.
                    Text(row.position.uppercased())
                        .font(.system(size: labelFontSize, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary.opacity(0.9))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.12), in: Capsule())
                }

                Text(row.name.isEmpty ? "—" : row.name)
                    .font(.system(size: nameFontSize, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let notes = row.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.system(size: notesFontSize, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            if let team = row.team, !config.groupByTeam {
                Text(team)
                    .font(.system(size: labelFontSize, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.10), in: Capsule())
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05))
        .background(.thinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Settings Inspector

struct RosterTeamAssignmentsSettingsInspector: View {
    @Binding var config: RosterTeamAssignmentsConfig
    let tab: DashboardTab
    let sharedRosters: [DashboardRoster]
    var onPersist: () -> Void

    private var availablePeopleRosters: [DashboardRoster] {
        sharedRosters.filter { $0.kind == .people }
    }

    private var resolvedRoster: DashboardRoster? {
        RosterTeamAssignmentsResolver.resolveRoster(
            config: config,
            tab: tab,
            sharedRosters: sharedRosters
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            rosterPickerSection
            if let roster = resolvedRoster {
                columnMappingSection(roster: roster)
            }
            displaySection
        }
    }

    // MARK: Roster picker

    @ViewBuilder
    private var rosterPickerSection: some View {
        ModuleSettingsSection("People roster") {
            VStack(alignment: .leading, spacing: 10) {
                if availablePeopleRosters.isEmpty, config.selectedRosterID == nil {
                    ModuleSettingsFootnote("No People rosters yet. Create one in Rosters.")
                } else {
                    ModuleSettingsRow("Roster") {
                        Picker("Roster", selection: Binding(
                            get: { config.selectedRosterID?.uuidString ?? "" },
                            set: { newValue in
                                config.selectedRosterID = UUID(uuidString: newValue)
                                // Reset column mapping when roster changes so titles re-resolve.
                                config.nameColumnID = nil
                                config.positionColumnID = nil
                                config.teamColumnID = nil
                                config.notesColumnID = nil
                                persistDeferred()
                            }
                        )) {
                            Text("Default People roster").tag("")
                            if let id = config.selectedRosterID, !availablePeopleRosters.contains(where: { $0.id == id }) {
                                Text(resolvedRoster?.name ?? "Missing roster").tag(id.uuidString)
                            }
                            ForEach(availablePeopleRosters) { roster in
                                Text(roster.name).tag(roster.id.uuidString)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                    // With no rosters at all, the line above already says to create one.
                    if resolvedRoster == nil {
                        ModuleSettingsFootnote("Choose a People roster to map its columns.")
                    }
                }
                if let roster = resolvedRoster, !sharedRosters.contains(where: { $0.id == roster.id }) {
                    ModuleSettingsFootnote("\u{201C}\(roster.name)\u{201D} comes from another computer. Change its people in Rosters there.")
                }
                ModuleSourceSettingsLink(page: .rosters)
            }
        }
    }

    // MARK: Column mapping

    @ViewBuilder
    private func columnMappingSection(roster: DashboardRoster) -> some View {
        ModuleSettingsSection("Column mapping") {
            VStack(alignment: .leading, spacing: 10) {
                columnPicker(
                    label: "Name",
                    titleHint: "Name",
                    selection: Binding(
                        get: { config.nameColumnID },
                        set: { newValue in
                            config.nameColumnID = newValue
                            persistDeferred()
                        }
                    ),
                    columns: roster.columns
                )

                columnPicker(
                    label: "Position",
                    titleHint: "Position",
                    selection: Binding(
                        get: { config.positionColumnID },
                        set: { newValue in
                            config.positionColumnID = newValue
                            persistDeferred()
                        }
                    ),
                    columns: roster.columns
                )

                columnPicker(
                    label: "Team",
                    titleHint: "Team",
                    selection: Binding(
                        get: { config.teamColumnID },
                        set: { newValue in
                            config.teamColumnID = newValue
                            persistDeferred()
                        }
                    ),
                    columns: roster.columns,
                    allowsNone: true
                )

                columnPicker(
                    label: "Notes",
                    titleHint: "Notes",
                    selection: Binding(
                        get: { config.notesColumnID },
                        set: { newValue in
                            config.notesColumnID = newValue
                            persistDeferred()
                        }
                    ),
                    columns: roster.columns,
                    allowsNone: true
                )

                ModuleSettingsFootnote("Avatars are loaded from the People Images folder configured in Dashboard Settings, matched against each row's Name.")
            }
        }
    }

    @ViewBuilder
    private func columnPicker(
        label: String,
        titleHint: String,
        selection: Binding<UUID?>,
        columns: [DashboardRosterColumn],
        allowsNone: Bool = false
    ) -> some View {
        let resolved = selection.wrappedValue ?? columns.first(where: {
            $0.title.localizedCaseInsensitiveCompare(titleHint) == .orderedSame
        })?.id

        let pickerContent = Picker(label, selection: Binding(
            get: { resolved?.uuidString ?? "" },
            set: { newValue in
                selection.wrappedValue = UUID(uuidString: newValue)
            }
        )) {
            if allowsNone {
                Text("None").tag("")
            } else if resolved == nil {
                Text("Select…").tag("")
            }
            ForEach(columns) { column in
                Text(column.title).tag(column.id.uuidString)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()

        ModuleSettingsRow(label) {
            pickerContent
        }
    }

    // MARK: Display options

    @ViewBuilder
    private var displaySection: some View {
        ModuleSettingsSection("Display") {
            VStack(alignment: .leading, spacing: 10) {
                ModuleSettingsRow("Sort by") {
                    Picker("Sort by", selection: Binding(
                        get: { config.sortMode },
                        set: { newValue in
                            config.sortMode = newValue
                            persistDeferred()
                        }
                    )) {
                        ForEach(RosterTeamAssignmentSortMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                Toggle("Group by team", isOn: Binding(
                    get: { config.groupByTeam },
                    set: { newValue in
                        config.groupByTeam = newValue
                        persistDeferred()
                    }
                ))

                Toggle("Show person avatars", isOn: Binding(
                    get: { config.extras.showPersonAvatars },
                    set: { newValue in
                        config.extras.showPersonAvatars = newValue
                        persistDeferred()
                    }
                ))
            }
        }
    }

    // MARK: Helpers

    private func persistDeferred() {
        DispatchQueue.main.async {
            onPersist()
        }
    }
}

// MARK: - Plugin

enum RosterTeamAssignmentsModulePlugin {}

extension RosterTeamAssignmentsModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .rosterTeamAssignments }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        let configBinding = Binding<RosterTeamAssignmentsConfig>(
            get: {
                module.wrappedValue.rosterTeamAssignmentsConfig ?? RosterTeamAssignmentsConfig.defaults()
            },
            set: { newValue in
                var updated = module.wrappedValue
                updated.rosterTeamAssignmentsConfig = newValue
                module.wrappedValue = updated
            }
        )

        return AnyView(
            RosterTeamAssignmentsModuleView(
                config: configBinding,
                tab: tab.wrappedValue,
                sharedRosters: []
            )
        )
    }
}

// MARK: - Tolerant decoding
//
// Missing keys take the property's default, so adding a field doesn't make modules saved by
// an older Relay fail to load. Optional fields decode exactly as the synthesized decoder did;
// encoding stays synthesized.

extension RosterTeamAssignmentsConfig {
    init(from decoder: Decoder) throws {
        self.init()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selectedRosterID = try container.decodeIfPresent(UUID.self, forKey: .selectedRosterID)
        nameColumnID = try container.decodeIfPresent(UUID.self, forKey: .nameColumnID)
        positionColumnID = try container.decodeIfPresent(UUID.self, forKey: .positionColumnID)
        teamColumnID = try container.decodeIfPresent(UUID.self, forKey: .teamColumnID)
        notesColumnID = try container.decodeIfPresent(UUID.self, forKey: .notesColumnID)
        sortMode = try container.decodeIfPresent(RosterTeamAssignmentSortMode.self, forKey: .sortMode) ?? sortMode
        groupByTeam = try container.decodeIfPresent(Bool.self, forKey: .groupByTeam) ?? groupByTeam
        showHeader = try container.decodeIfPresent(Bool.self, forKey: .showHeader) ?? showHeader
        extras = try container.decodeIfPresent(RosterTeamAssignmentsExtras.self, forKey: .extras) ?? extras
        rosterCopy = try container.decodeIfPresent(SharedRosterCopy.self, forKey: .rosterCopy)
    }
}
