import Foundation

/// How old a kid should be for a movie or show. Kid profiles only see titles at or below their
/// own age plus one.
enum TitleAge {
    /// Years a title may run ahead of the kid.
    static let allowance = 1

    /// The oldest title age a kid may see. nil = no birthday set, so no age check.
    static func limit(forKidAged age: Int?) -> Int? { age.map { $0 + allowance } }

    /// The age for a regular rating, used only when Common Sense has no score.
    /// nil = not rated, or a rating we don't know: hidden unless a parent allowed it.
    static func fromRating(_ rating: String?) -> Int? {
        switch rating {
        case "G", "TV-Y", "TV-G": return 0
        case "TV-Y7", "TV-Y7-FV": return 7
        case "PG", "TV-PG": return 8
        case "PG-13": return 13
        case "TV-14": return 14
        case "R", "TV-MA": return 17
        case "NC-17": return 18
        default: return Edition.isPublic ? fromOtherCountry(rating) : nil
        }
    }

    /// Plex writes other countries' ratings like "gb/12A" or "de/6". A number is an age. Where a letter means
    /// different things, the stricter reading counts.
    static func fromOtherCountry(_ rating: String?) -> Int? {
        guard let parts = rating?.split(separator: "/"), parts.count == 2 else { return nil }
        let mark = parts[1].uppercased()
        if let age = Int(mark.prefix { $0.isNumber }) { return age }
        switch mark {
        case "U", "G", "E", "L", "AL", "T", "TP", "ATP", "P": return 0
        case "PG": return 8
        case "M", "MA", "R", "X": return 17
        default: return nil
        }
    }

    static func of(score: Int?, rating: String?) -> Int? { score ?? fromRating(rating) }

    static func fits(score: Int?, rating: String?, limit: Int) -> Bool {
        guard let age = of(score: score, rating: rating) else { return false }
        return age <= limit
    }
}

/// Common Sense ages, kept on this device. Plex only sends them with a title's full record, which
/// is slow, so each title is asked about once and again only when Plex says it changed.
@MainActor
final class TitleAgeStore {
    static let shared = TitleAgeStore()

    struct Entry: Codable, Equatable {
        var updatedAt: Int?
        /// nil = looked up, and Common Sense has no score.
        var score: Int?
    }

    private var entries: [String: Entry] = [:]
    private let fileURL: URL

    init(fileURL: URL? = nil) {
        // Apple TV only offers a folder the system may empty. Losing it means asking Plex again.
        #if os(tvOS)
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        self.fileURL = fileURL ?? folder.appendingPathComponent("title-ages.json")
        if let data = try? Data(contentsOf: self.fileURL),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = saved
        }
    }

    /// The guid is part of the key so another server's title with the same number never matches.
    private static func key(_ item: PlexItem) -> String { "\(item.ratingKey)|\(item.guid ?? "")" }

    /// nil = not looked up yet.
    func entry(for item: PlexItem) -> Entry? { entries[Self.key(item)] }

    func needsLookup(_ item: PlexItem) -> Bool {
        guard let entry = entry(for: item) else { return true }
        return item.updatedAt != nil && entry.updatedAt != item.updatedAt
    }

    /// Saves what full records said. Only pass full records: a list never carries the score.
    func learn(_ fullRecords: [PlexItem]) {
        guard !fullRecords.isEmpty else { return }
        for item in fullRecords {
            entries[Self.key(item)] = Entry(updatedAt: item.updatedAt, score: item.commonSense?.age)
        }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: fileURL, options: .atomic) }
    }
}
