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

    /// One resolved leader: a person, or a leader position nobody is scheduled for.
    struct Leader: Codable, Equatable, Hashable {
        let name: String
        /// Planning Center's 224 px avatar (a generated initials image when the person has
        /// no photo). Nil for an unfilled position or when Planning Center gave none.
        let photoURL: String?
        /// True when no one is scheduled in the leader position, so `name` is the position's.
        var isUnfilledPosition: Bool = false
        /// The person's position on the plan ("Vocals 1"), or the leader position they fill.
        var role: String? = nil

        init(name: String, photoURL: String? = nil, isUnfilledPosition: Bool = false, role: String? = nil) {
            self.name = name
            self.photoURL = photoURL
            self.isUnfilledPosition = isUnfilledPosition
            self.role = role
        }

        private enum CodingKeys: String, CodingKey {
            case name, photoURL, isUnfilledPosition, role
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            photoURL = try container.decodeIfPresent(String.self, forKey: .photoURL)
            isUnfilledPosition = try container.decodeIfPresent(Bool.self, forKey: .isUnfilledPosition) ?? false
            role = (try? container.decodeIfPresent(String.self, forKey: .role)) ?? nil
        }

        /// "Name (Role)" for the People column; an unfilled position shows its name alone.
        nonisolated var nameWithRole: String {
            guard !isUnfilledPosition, let role, !role.isEmpty,
                  role.caseInsensitiveCompare(name) != .orderedSame else { return name }
            return "\(name) (\(role))"
        }

        /// Everyone on an item with their positions, joined for the People column.
        nonisolated static func peopleText(for leaders: [Leader]) -> String {
            leaders.map(\.nameWithRole).joined(separator: ", ")
        }

        /// Leader names joined the way the rundown and shared values show them.
        nonisolated static func text(for leaders: [Leader]) -> String {
            leaders.map(\.name).joined(separator: ", ")
        }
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
    static func leaderTextsByItemID(
        assignmentsByItemID: [String: [Assignment]],
        members: [PCOClient.TeamMemberSummary],
        selectedPlanTimeIDs: Set<String> = [],
        positionsByID: [String: Position] = [:],
        peopleByID: [String: Leader] = [:]
    ) -> [String: String] {
        leadersByItemID(
            assignmentsByItemID: assignmentsByItemID,
            members: members,
            selectedPlanTimeIDs: selectedPlanTimeIDs,
            positionsByID: positionsByID,
            peopleByID: peopleByID
        ).mapValues(Leader.text(for:))
    }

    /// Item id -> its resolved leaders, in Planning Center's order, without repeats.
    ///
    /// - Parameters:
    ///   - members: The plan's team members, used for people's names and photos and for
    ///     who fills a position.
    ///   - selectedPlanTimeIDs: Service times the tab shows. Members scheduled only for other
    ///     times don't count as filling a position. Empty means every time.
    ///   - positionsByID: Team positions looked up by id.
    ///   - peopleByID: Looked-up people who aren't on the plan's team.
    static func leadersByItemID(
        assignmentsByItemID: [String: [Assignment]],
        members: [PCOClient.TeamMemberSummary],
        selectedPlanTimeIDs: Set<String> = [],
        positionsByID: [String: Position] = [:],
        peopleByID: [String: Leader] = [:]
    ) -> [String: [Leader]] {
        guard !assignmentsByItemID.isEmpty else { return [:] }

        let activeMembers = members.filter { member in
            guard member.status != "declined" else { return false }
            guard !selectedPlanTimeIDs.isEmpty else { return true }
            let memberTimes = Set(member.planTimeIDs + (member.planTimeID.map { [$0] } ?? []))
            return memberTimes.isEmpty || !memberTimes.isDisjoint(with: selectedPlanTimeIDs)
        }

        // Each person's positions on the plan (for the People column), in Planning Center's order.
        var rolesByPersonID: [String: [String]] = [:]
        for member in activeMembers {
            guard let id = member.personID, let position = nonEmpty(member.positionName) else { continue }
            if !(rolesByPersonID[id] ?? []).contains(where: { $0.caseInsensitiveCompare(position) == .orderedSame }) {
                rolesByPersonID[id, default: []].append(position)
            }
        }
        func role(forPersonID id: String) -> String? {
            guard let roles = rolesByPersonID[id], !roles.isEmpty else { return nil }
            return roles.joined(separator: " / ")
        }

        var memberLeadersByPersonID: [String: Leader] = [:]
        for member in members {
            guard let id = member.personID, let name = nonEmpty(member.personName) else { continue }
            let existing = memberLeadersByPersonID[id]
            if existing == nil || (existing?.photoURL == nil && nonEmpty(member.photoThumbnailURL) != nil) {
                memberLeadersByPersonID[id] = Leader(name: name, photoURL: nonEmpty(member.photoThumbnailURL), role: role(forPersonID: id))
            }
        }

        var result: [String: [Leader]] = [:]
        for (itemID, assignments) in assignmentsByItemID {
            var leaders: [Leader] = []
            func append(_ leader: Leader) {
                if !leaders.contains(where: { $0.name == leader.name }) { leaders.append(leader) }
            }

            for assignment in assignments {
                switch assignment.kind {
                case .person:
                    if let leader = memberLeadersByPersonID[assignment.id] {
                        append(leader)
                    } else if let looked = peopleByID[assignment.id], let name = nonEmpty(looked.name) {
                        append(Leader(name: name, photoURL: nonEmpty(looked.photoURL), role: role(forPersonID: assignment.id)))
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
                    .compactMap { member -> Leader? in
                        guard let name = nonEmpty(member.personName) else { return nil }
                        return Leader(name: name, photoURL: nonEmpty(member.photoThumbnailURL), role: positionName)
                    }

                    if filledBy.isEmpty {
                        append(Leader(name: positionName, isUnfilledPosition: true))
                    } else {
                        filledBy.forEach(append)
                    }
                }
            }

            if !leaders.isEmpty {
                result[itemID] = leaders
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

/// How the rundown's Leader column shows each leader.
enum PCORundownLeaderStyle: String, Codable, CaseIterable, Identifiable {
    case fullName
    case firstName
    case lastName
    case initials
    case photo

    static let defaultStyle: PCORundownLeaderStyle = .fullName

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullName: return "Full name"
        case .firstName: return "First name"
        case .lastName: return "Last name"
        case .initials: return "Initials"
        case .photo: return "Photo"
        }
    }

    /// Initials and Photo draw a round badge per leader instead of text.
    nonisolated var showsBadges: Bool { self == .initials || self == .photo }
}

/// Splits a Planning Center display name ("Jordan Lee", "Mary Ann van der Berg Jr.")
/// into the parts the Leader column can show. Planning Center gives the rundown one
/// display name per person, so this is a best guess, not the person's own fields.
enum PCOLeaderNameFormatter {
    /// Name parts that end a name but aren't the surname.
    private nonisolated static let suffixes: Set<String> = [
        "jr", "sr", "ii", "iii", "iv", "phd", "md", "dds", "esq"
    ]
    /// Words that join the surname that follows them ("van der Berg"), when written in lowercase.
    private nonisolated static let surnameParticles: Set<String> = [
        "van", "von", "der", "den", "de", "del", "della", "da", "di", "du", "la", "le", "bin", "al", "ter", "ten"
    ]

    /// The name's words, without parenthetical nicknames and trailing suffixes.
    nonisolated static func words(in fullName: String) -> [String] {
        var cleaned = ""
        var depth = 0
        for character in fullName {
            if character == "(" { depth += 1; cleaned.append(" "); continue }
            if character == ")" { depth = max(0, depth - 1); cleaned.append(" "); continue }
            if depth == 0 { cleaned.append(character) }
        }
        var parts = cleaned
            .split(whereSeparator: { $0.isWhitespace || $0 == "," })
            .map(String.init)
        while parts.count > 1, let last = parts.last, isSuffix(last) {
            parts.removeLast()
        }
        return parts
    }

    nonisolated static func firstName(_ fullName: String) -> String {
        words(in: fullName).first ?? fullName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The surname, with any particles before it ("van der Berg"). A one-word name is its own last name.
    nonisolated static func lastName(_ fullName: String) -> String {
        let parts = words(in: fullName)
        guard parts.count > 1 else { return parts.first ?? fullName.trimmingCharacters(in: .whitespacesAndNewlines) }
        var start = parts.count - 1
        while start > 1, isParticle(parts[start - 1]) {
            start -= 1
        }
        return parts[start...].joined(separator: " ")
    }

    /// First and last initials ("JL"), or one letter for a one-word name. Particles are skipped,
    /// so "Anna van der Berg" is "AB".
    nonisolated static func initials(_ fullName: String) -> String {
        let parts = words(in: fullName)
        guard let first = parts.first?.first else { return "?" }
        guard parts.count > 1 else { return String(first).uppercased() }
        let surnameWords = lastName(fullName).split(separator: " ")
        let surname = surnameWords.first(where: { !isParticle(String($0)) }) ?? surnameWords.last
        guard let last = surname?.first else { return String(first).uppercased() }
        return (String(first) + String(last)).uppercased()
    }

    /// The text one leader shows in `style`. An unfilled position keeps the position's
    /// name in every name style ("Worship Leader", not "Worship").
    nonisolated static func text(for leader: PCOItemLeaders.Leader, style: PCORundownLeaderStyle) -> String {
        if leader.isUnfilledPosition {
            return style.showsBadges ? "?" : leader.name
        }
        switch style {
        case .fullName: return leader.name
        case .firstName: return firstName(leader.name)
        case .lastName: return lastName(leader.name)
        case .initials, .photo: return initials(leader.name)
        }
    }

    /// The leaders' names joined for the cell, in `style` (badge styles give the initials).
    nonisolated static func text(for leaders: [PCOItemLeaders.Leader], style: PCORundownLeaderStyle) -> String {
        leaders.map { text(for: $0, style: style) }.joined(separator: ", ")
    }

    private nonisolated static func isParticle(_ word: String) -> Bool {
        word == word.lowercased() && surnameParticles.contains(word)
    }

    private nonisolated static func isSuffix(_ word: String) -> Bool {
        suffixes.contains(word.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")))
    }
}
