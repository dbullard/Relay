import Foundation

/// How a Person tile shows the person's name.
enum PersonTileNameStyle: String, Codable, CaseIterable, Identifiable {
    case fullName
    case firstName
    case lastName
    case initials

    static let defaultStyle: PersonTileNameStyle = .fullName

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullName: return "Full name"
        case .firstName: return "First name"
        case .lastName: return "Last name"
        case .initials: return "Initials"
        }
    }
}

/// A person's first and last name, as the Person tile shows them.
struct PersonNameParts: Equatable {
    var first: String
    var last: String

    /// "First Last", or whichever part is there.
    var full: String {
        [first, last].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Trims both parts and collapses runs of spaces inside them.
    init(first: String, last: String) {
        self.first = Self.collapsed(first)
        self.last = Self.collapsed(last)
    }

    /// Splits a typed full name on its last space ("Mary Ann Smith" is "Mary Ann" and
    /// "Smith"). This is how custom tiles saved before the First and Last fields existed
    /// are read. A one-word name is all first name.
    static func splittingOnLastSpace(_ fullName: String) -> PersonNameParts {
        let words = collapsed(fullName).split(separator: " ").map(String.init)
        guard words.count > 1 else { return PersonNameParts(first: words.first ?? "", last: "") }
        return PersonNameParts(first: words.dropLast().joined(separator: " "), last: words.last ?? "")
    }

    /// Splits a Planning Center display name, keeping surname particles with the last name
    /// ("Anna van der Berg" is "Anna" and "van der Berg") and dropping suffixes like "Jr.".
    static func fromPlanningCenterName(_ fullName: String) -> PersonNameParts {
        let words = PCOLeaderNameFormatter.words(in: fullName)
        guard words.count > 1 else { return PersonNameParts(first: words.first ?? "", last: "") }
        let last = PCOLeaderNameFormatter.lastName(fullName)
        let lastWordCount = last.split(separator: " ").count
        return PersonNameParts(first: words.dropLast(lastWordCount).joined(separator: " "), last: last)
    }

    /// First and last initials ("MS" for Mary Ann Smith), or one letter for a one-word name.
    var initials: String {
        let name = full
        guard !name.isEmpty else { return "" }
        if !first.isEmpty, !last.isEmpty,
           let f = first.first,
           let l = PCOLeaderNameFormatter.initials(last).first {
            return (String(f) + String(l)).uppercased()
        }
        return PCOLeaderNameFormatter.initials(name)
    }

    /// The name text for `style`. First and Last fall back to the other part when one is
    /// empty, so a one-word name still shows. Initials come from `initialsOverride` when
    /// one was typed.
    func text(for style: PersonTileNameStyle, initialsOverride: String = "") -> String {
        switch style {
        case .fullName: return full
        case .firstName: return first.isEmpty ? last : first
        case .lastName: return last.isEmpty ? first : last
        case .initials:
            let typed = initialsOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            return typed.isEmpty ? initials : typed
        }
    }

    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// A Planning Center person found by name, for linking a custom Person tile.
struct PersonPCOSearchResult: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let firstName: String
    let lastName: String
    /// Their profile photo, or nil when Planning Center only has a placeholder for them.
    let photoURL: String?

    /// Planning Center's placeholder avatars (generated initials and the grey silhouette)
    /// aren't photos, so they're dropped.
    nonisolated static func photo(fromAvatar raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty,
              let url = URL(string: trimmed) else { return nil }
        let path = url.path.lowercased()
        if path.contains("no_photo") || path.contains("/static/") || PCOAvatarImageLoader.isInitialsImage(url) {
            return nil
        }
        return trimmed
    }
}

/// Decides what to offer after searching Planning Center for a custom tile's name.
/// Relay never links a person on its own: even a single exact match is only suggested.
enum PersonPCOLinkMatcher {
    enum Outcome: Equatable {
        /// Nobody came back.
        case noMatch
        /// Exactly one person has this exact name: offer them, for the owner to confirm.
        case suggest(PersonPCOSearchResult)
        /// Several people, or only near matches: the owner picks one. Exact matches come first.
        case choose([PersonPCOSearchResult])
    }

    static func outcome(for name: PersonNameParts, results: [PersonPCOSearchResult]) -> Outcome {
        guard !results.isEmpty else { return .noMatch }
        let exact = results.filter { isExactMatch($0, for: name) }
        if exact.count == 1, let only = exact.first {
            return .suggest(only)
        }
        let rest = results.filter { result in !exact.contains(where: { $0.id == result.id }) }
        return .choose(exact + rest)
    }

    /// True when the result's first and last name, or its display name, is the typed name,
    /// ignoring case, accents and extra spaces.
    static func isExactMatch(_ result: PersonPCOSearchResult, for name: PersonNameParts) -> Bool {
        let typed = normalized(name.full)
        guard !typed.isEmpty else { return false }
        let fields = normalized(PersonNameParts(first: result.firstName, last: result.lastName).full)
        return typed == fields || typed == normalized(result.name)
    }

    /// True when a linked person still fits the tile's name, so editing the name to
    /// someone else drops a link that no longer applies.
    static func linkStillFits(linkedName: String, name: PersonNameParts) -> Bool {
        let typed = normalized(name.full)
        let linked = normalized(linkedName)
        guard !typed.isEmpty, !linked.isEmpty else { return false }
        if typed == linked { return true }
        // A shortened first name ("Jon Smith" linked to "Jonathan Smith") still fits when
        // the last names agree and one first name starts the other.
        let linkedParts = PersonNameParts.fromPlanningCenterName(linkedName)
        guard normalized(linkedParts.last) == normalized(name.last), !name.last.isEmpty else { return false }
        let a = normalized(name.first), b = normalized(linkedParts.first)
        return !a.isEmpty && !b.isEmpty && (a.hasPrefix(b) || b.hasPrefix(a))
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
