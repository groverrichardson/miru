import Foundation

/// A title the kids may see even though it's past the age rule. Read from Plex tags, never saved here.
struct KidExceptionTitle: Identifiable, Equatable {
    enum Audience: Hashable {
        case everyone
        case only(PlexHomeUser)
    }

    let item: PlexItem
    /// Only the exception and block tags it carries.
    let labels: Set<String>
    /// The kids it's for. Empty never happens: then it isn't an exception.
    let who: [PlexHomeUser]
    let isForEveryone: Bool
    /// A block beats an exception, so for these kids it stays hidden.
    let blockedFor: [PlexHomeUser]
    var id: String { item.ratingKey }

    /// nil when no exception tag is on the title.
    init?(item: PlexItem, labels: Set<String>, kids: [PlexHomeUser]) {
        let everyone = labels.contains(Session.allowEveryoneLabel)
        let who = kids.filter { everyone || labels.contains(AppModel.allowLabel(for: $0)) }
        guard everyone || !who.isEmpty else { return nil }
        self.item = item
        self.labels = labels
        self.who = who
        isForEveryone = who.count == kids.count
        blockedFor = who.filter { labels.contains(Session.blockEveryoneLabel) || labels.contains(Session.blockLabel(for: $0)) }
    }

    /// "Common Sense age 9 · TV-Y7"
    static func ageLine(score: Int?, rating: String?) -> String {
        [score.map { "Common Sense age \($0)" } ?? "No Common Sense age", rating].compactMap { $0 }.joined(separator: " · ")
    }

    /// "Both kids", or the names.
    static func name(for who: [PlexHomeUser], of kids: [PlexHomeUser]) -> String {
        guard who.count == kids.count else { return who.map(\.title).joined(separator: ", ") }
        return kids.count == 2 ? "Both kids" : (kids.count == 1 ? kids[0].title : "All the kids")
    }
}
