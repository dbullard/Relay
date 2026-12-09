//
//  PCOGearResolver.swift
//  Relay
//
//  Works out which gear each person in a Planning Center plan gets, where
//  it comes from, and which channels or roster items two people share.
//  Pure functions over the saved extras, so the tile, the Gear editor and
//  the inspector summary all agree, and tests can check the rules.
//

import Foundation

/// Where a person's piece of gear comes from.
enum PCOGearSource: Equatable {
    /// Chosen for this person.
    case person
    /// The default for the named position.
    case position(String)
}

/// One piece of gear a person ends up with.
struct PCOResolvedGear: Identifiable, Equatable {
    var assignment: PCOEquipmentAssignment
    var source: PCOGearSource
    /// The position default that this person's own choice hides, if any.
    var replacedDefault: PCOEquipmentAssignment?

    var id: UUID { assignment.id }
}

/// Everyone in the plan who holds one channel or roster item.
struct PCOGearHolder: Hashable {
    var personKey: String
    var personName: String
    var serviceTimes: Set<String>
    /// Held as gear several people may share, like an in-ear mix.
    var isShareable: Bool = false
}

/// Channels or roster items that two people sharing a service time both hold.
struct PCOGearClashes: Equatable {
    /// Item key → the person keys clashing on it.
    var peopleByItem: [String: Set<String>] = [:]
    /// Person key → display name, for "Also Sam L." labels.
    var namesByPerson: [String: String] = [:]

    static let none = PCOGearClashes()

    /// Number of double-booked items.
    var count: Int { peopleByItem.count }

    /// Every person involved in at least one clash.
    var involvedPeople: Set<String> {
        peopleByItem.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    func isClash(itemKey: String?, personKey: String) -> Bool {
        guard let itemKey else { return false }
        return peopleByItem[itemKey]?.contains(personKey) ?? false
    }

    /// The other people clashing with `personKey` on this item, sorted.
    func otherNames(itemKey: String?, excluding personKey: String) -> [String] {
        guard let itemKey, let people = peopleByItem[itemKey], people.contains(personKey) else { return [] }
        return people
            .filter { $0 != personKey }
            .compactMap { namesByPerson[$0] }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Item keys this person clashes on.
    func clashingItemKeys(forPerson personKey: String) -> Set<String> {
        Set(peopleByItem.compactMap { $0.value.contains(personKey) ? $0.key : nil })
    }
}

/// Headline numbers for the Gear editor and the inspector.
struct PCOGearCoverage: Equatable {
    var people: Int
    var peopleWithGear: Int
    var peopleByTypeID: [String: Int]
    var clashCount: Int

    func count(for typeID: String) -> Int { peopleByTypeID[typeID] ?? 0 }
}

enum PCOGearResolver {
    /// Assignment types that describe the person rather than gear they carry.
    static let nonGearTypeIDs: Set<String> = ["notes"]
    /// Gear several people can use at once: many in-ear packs can listen
    /// to one transmitter channel, so a shared mix is not a clash.
    static let shareableTypeIDs: Set<String> = [PCOAssignmentTypeID.iem]

    // MARK: - Resolution

    /// The gear a person gets. Their own choices win over the position
    /// default of the same type; a type they've turned off hides the
    /// position default.
    static func resolve(
        roleRule: PCORoleWirelessRule?,
        metadata: PCOAssignmentMetadata?,
        positionName: String = ""
    ) -> [PCOResolvedGear] {
        let own = (metadata?.assignments ?? []).filter(\.isConfigured)
        let ownTypes = Set(own.map(\.assignmentTypeID))
        let suppressed = Set(metadata?.suppressedTypeIDs ?? [])
        let defaults = (roleRule?.assignments ?? []).filter(\.isConfigured)

        var result = own.map { assignment in
            PCOResolvedGear(
                assignment: assignment,
                source: .person,
                replacedDefault: defaults.first { $0.assignmentTypeID == assignment.assignmentTypeID }
            )
        }
        for assignment in defaults
        where !ownTypes.contains(assignment.assignmentTypeID) && !suppressed.contains(assignment.assignmentTypeID) {
            result.append(PCOResolvedGear(assignment: assignment, source: .position(positionName), replacedDefault: nil))
        }
        return result
    }

    static func resolvedAssignments(
        roleRule: PCORoleWirelessRule?,
        metadata: PCOAssignmentMetadata?
    ) -> [PCOEquipmentAssignment] {
        resolve(roleRule: roleRule, metadata: metadata).map(\.assignment)
    }

    /// The gear for one plan row, looked up in the saved extras.
    static func resolve(row: PCOTeamAssignmentRow, extras: PCOTeamAssignmentsExtras?) -> [PCOResolvedGear] {
        resolve(
            roleRule: extras?.roleRulesByPosition[PCORoleMatchKey.key(for: row.positionName)],
            metadata: extras?.byKey[PCOAssignmentMatchKey.key(for: row)],
            positionName: row.positionName.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    // MARK: - Shared items

    /// Identifies the physical thing an assignment points at (a wireless
    /// channel or an equipment-roster value), so two people holding it can
    /// be spotted. Free text has no identity.
    static func itemKey(for itemRef: PCOEquipmentItemRef?) -> String? {
        switch itemRef {
        case .wireless(let ref):
            return "w|\(ref.vendor.rawValue)|\(ref.deviceID.uuidString)|\(ref.channelIndex)"
        case .rosterColumn(let columnID, _, _, let value):
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return nil }
            return "r|\(columnID.uuidString)|\(trimmed.lowercased())"
        case .text, nil:
            return nil
        }
    }

    /// Who holds each item in this plan. One entry per person, with every
    /// service time they serve merged together.
    static func holders(
        rows: [PCOTeamAssignmentRow],
        extras: PCOTeamAssignmentsExtras?
    ) -> [String: [PCOGearHolder]] {
        var byItem: [String: [String: PCOGearHolder]] = [:]
        for row in rows {
            let personKey = PCOAssignmentMatchKey.key(for: row)
            let times = Set(row.serviceTimeLabels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            for gear in resolve(row: row, extras: extras) {
                guard let itemKey = itemKey(for: gear.assignment.itemRef) else { continue }
                var holder = byItem[itemKey]?[personKey]
                    ?? PCOGearHolder(personKey: personKey, personName: row.personName, serviceTimes: [])
                holder.serviceTimes.formUnion(times)
                holder.isShareable = shareableTypeIDs.contains(gear.assignment.assignmentTypeID)
                byItem[itemKey, default: [:]][personKey] = holder
            }
        }
        return byItem.mapValues { holders in
            holders.values.sorted { $0.personName.localizedCaseInsensitiveCompare($1.personName) == .orderedAscending }
        }
    }

    /// Items that two different people hold at the same service time.
    /// A person with no service-time labels counts as serving every time.
    static func clashes(
        rows: [PCOTeamAssignmentRow],
        extras: PCOTeamAssignmentsExtras?
    ) -> PCOGearClashes {
        clashes(holders: holders(rows: rows, extras: extras))
    }

    static func clashes(holders: [String: [PCOGearHolder]]) -> PCOGearClashes {
        var result = PCOGearClashes()
        for (itemKey, people) in holders where people.count > 1 && !people.allSatisfy(\.isShareable) {
            var clashing = Set<String>()
            for i in people.indices {
                for j in people.indices where j > i {
                    let a = people[i], b = people[j]
                    let overlaps = a.serviceTimes.isEmpty || b.serviceTimes.isEmpty || !a.serviceTimes.isDisjoint(with: b.serviceTimes)
                    if overlaps {
                        clashing.insert(a.personKey)
                        clashing.insert(b.personKey)
                    }
                }
            }
            guard !clashing.isEmpty else { continue }
            result.peopleByItem[itemKey] = clashing
            for person in people where clashing.contains(person.personKey) {
                result.namesByPerson[person.personKey] = person.personName
            }
        }
        return result
    }

    // MARK: - Coverage

    static func coverage(
        rows: [PCOTeamAssignmentRow],
        extras: PCOTeamAssignmentsExtras?
    ) -> PCOGearCoverage {
        var people = Set<String>()
        var withGear = Set<String>()
        var byType: [String: Set<String>] = [:]
        for row in rows {
            let personKey = PCOAssignmentMatchKey.key(for: row)
            people.insert(personKey)
            for gear in resolve(row: row, extras: extras) {
                let typeID = gear.assignment.assignmentTypeID
                byType[typeID, default: []].insert(personKey)
                if !nonGearTypeIDs.contains(typeID) {
                    withGear.insert(personKey)
                }
            }
        }
        return PCOGearCoverage(
            people: people.count,
            peopleWithGear: withGear.count,
            peopleByTypeID: byType.mapValues(\.count),
            clashCount: clashes(rows: rows, extras: extras).count
        )
    }
}
