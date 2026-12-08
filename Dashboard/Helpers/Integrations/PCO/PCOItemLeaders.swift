import Foundation

/// Item leaders ("Song leader" in Planning Center's plan view) for rundown items.
///
/// The items request includes `item_assignments`. Each `ItemAssignment` points at a
/// `Person` or a `TeamPosition` through its `assignable` relationship. People resolve
/// to names through the plan's team members (or a looked-up person); positions resolve
/// to whoever is scheduled in them, or to the position's own name when nobody is.
enum PCOItemLeaders {
    struct Assignment: Equatable, Hashable {
        enum Kind: Equatable, Hashable {
            case person
            case teamPosition
        }

        let kind: Kind
        let id: String
    }

    struct Position: Equatable, Hashable {
        let name: String
        let teamName: String?
    }

    /// Item id -> its leader assignments, in the order Planning Center lists them.
    ///
    /// Reads each item's `item_assignments` relationship for order, and falls back to
    /// the included assignments' `item` relationship when the item doesn't list them.
    static func assignmentsByItemID(from items: PCOCollection<ItemAttr>) -> [String: [Assignment]] {
        var assignmentByID: [String: Assignment] = [:]
        var assignmentIDsByItemID: [String: [String]] = [:]

        for included in items.included ?? [] where included.type == "ItemAssignment" {
            guard let assignment = assignment(from: included) else { continue }
            assignmentByID[included.id] = assignment
            if let itemID = singleID(included.relationships?["item"]) {
                assignmentIDsByItemID[itemID, default: []].append(included.id)
            }
        }
        guard !assignmentByID.isEmpty else { return [:] }

        var result: [String: [Assignment]] = [:]
        for item in items.data {
            var ids: [String] = []
            switch item.relationships?["item_assignments"]?.data {
            case .multiple(let refs)?:
                ids = refs.map(\.id)
            case .single(let ref)?:
                ids = [ref.id]
            default:
                break
            }
            if ids.isEmpty {
                ids = assignmentIDsByItemID[item.id] ?? []
            }

            var seen = Set<Assignment>()
            let assignments = ids.compactMap { assignmentByID[$0] }.filter { seen.insert($0).inserted }
            if !assignments.isEmpty {
                result[item.id] = assignments
            }
        }
        return result
    }

    /// People ids among the assignments that the plan's team members don't name.
    static func unknownPersonIDs(
        in assignmentsByItemID: [String: [Assignment]],
        members: [PCOClient.TeamMemberSummary]
    ) -> [String] {
        let known = Set(members.compactMap { member -> String? in
            guard let id = member.personID, nonEmpty(member.personName) != nil else { return nil }
            return id
        })
        return distinctIDs(of: .person, in: assignmentsByItemID).filter { !known.contains($0) }
    }

    static func distinctIDs(of kind: Assignment.Kind, in assignmentsByItemID: [String: [Assignment]]) -> [String] {
        var seen = Set<String>()
        return assignmentsByItemID.keys.sorted()
            .flatMap { assignmentsByItemID[$0] ?? [] }
            .filter { $0.kind == kind }
            .map(\.id)
            .filter { seen.insert($0).inserted }
    }

    /// Item id -> leader names joined with ", ".
    ///
    /// - Parameters:
    ///   - members: The plan's team members, used for people's names and for who fills a position.
    ///   - selectedPlanTimeIDs: Service times the tab shows. Members scheduled only for other
    ///     times don't count as filling a position. Empty means every time.
    ///   - positionsByID: Team positions looked up by id.
    ///   - personNamesByID: Names for people not on the plan's team.
    static func leaderTextsByItemID(
        assignmentsByItemID: [String: [Assignment]],
        members: [PCOClient.TeamMemberSummary],
        selectedPlanTimeIDs: Set<String> = [],
        positionsByID: [String: Position] = [:],
        personNamesByID: [String: String] = [:]
    ) -> [String: String] {
        guard !assignmentsByItemID.isEmpty else { return [:] }

        var memberNamesByPersonID: [String: String] = [:]
        for member in members {
            guard let id = member.personID, let name = nonEmpty(member.personName) else { continue }
            memberNamesByPersonID[id] = memberNamesByPersonID[id] ?? name
        }

        let activeMembers = members.filter { member in
            guard member.status != "declined" else { return false }
            guard !selectedPlanTimeIDs.isEmpty else { return true }
            let memberTimes = Set(member.planTimeIDs + (member.planTimeID.map { [$0] } ?? []))
            return memberTimes.isEmpty || !memberTimes.isDisjoint(with: selectedPlanTimeIDs)
        }

        var result: [String: String] = [:]
        for (itemID, assignments) in assignmentsByItemID {
            var names: [String] = []
            func append(_ name: String) {
                if !names.contains(name) { names.append(name) }
            }

            for assignment in assignments {
                switch assignment.kind {
                case .person:
                    if let name = memberNamesByPersonID[assignment.id] ?? nonEmpty(personNamesByID[assignment.id]) {
                        append(name)
                    }
                case .teamPosition:
                    guard let position = positionsByID[assignment.id],
                          let positionName = nonEmpty(position.name) else { continue }
                    let teamName = nonEmpty(position.teamName)
                    let filledBy = activeMembers.filter { member in
                        guard let memberPosition = nonEmpty(member.positionName),
                              memberPosition.caseInsensitiveCompare(positionName) == .orderedSame else { return false }
                        guard let teamName else { return true }
                        guard let memberTeam = nonEmpty(member.teamName) else { return true }
                        return memberTeam.caseInsensitiveCompare(teamName) == .orderedSame
                    }
                    .compactMap { nonEmpty($0.personName) }

                    if filledBy.isEmpty {
                        append(positionName)
                    } else {
                        filledBy.forEach(append)
                    }
                }
            }

            if !names.isEmpty {
                result[itemID] = names.joined(separator: ", ")
            }
        }
        return result
    }

    private static func assignment(from included: PCOIncluded) -> Assignment? {
        let assignableRef: PCORef? = {
            switch included.relationships?["assignable"]?.data {
            case .single(let ref)?: return ref
            case .multiple(let refs)?: return refs.first
            default: return nil
            }
        }()

        var typeName: String?
        if case .string(let raw)? = included.attributes["assignable_type"] {
            typeName = nonEmpty(raw)
        }
        typeName = typeName ?? assignableRef.flatMap { nonEmpty($0.type) }

        guard let id = assignableRef?.id, !id.isEmpty, let typeName else { return nil }
        switch typeName.lowercased() {
        case "person":
            return Assignment(kind: .person, id: id)
        case "teamposition", "team_position":
            return Assignment(kind: .teamPosition, id: id)
        default:
            return nil
        }
    }

    private static func singleID(_ relationship: PCORelationship?) -> String? {
        switch relationship?.data {
        case .single(let ref)?: return ref.id
        case .multiple(let refs)?: return refs.first?.id
        default: return nil
        }
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
