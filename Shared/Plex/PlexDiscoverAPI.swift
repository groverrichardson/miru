import Foundation

/// A title from Plex's discovery catalog that isn't on the family's server.
struct WishItem: Decodable, Identifiable, Hashable {
    let guid: String
    let ratingKey: String
    let type: String
    let title: String
    let year: Int?
    var contentRating: String?
    let summary: String?
    let thumb: String?
    let art: String?
    var genres: [String]
    /// On a watchlist: when it was added (seconds since 1970).
    var addedAt: Int?
    /// Only on the catalog's full record.
    var commonSense: CommonSense?

    var id: String { guid }

    init(guid: String, ratingKey: String, type: String, title: String, year: Int?, contentRating: String?,
         summary: String? = nil, thumb: String?, art: String? = nil, genres: [String] = [], addedAt: Int? = nil) {
        self.guid = guid
        self.ratingKey = ratingKey
        self.type = type
        self.title = title
        self.year = year
        self.contentRating = contentRating
        self.summary = summary
        self.thumb = thumb
        self.art = art
        self.genres = genres
        self.addedAt = addedAt
    }

    /// Tagged by Plex as made for families or children.
    var isForKids: Bool {
        genres.contains { ["family", "children", "kids"].contains($0.lowercased()) }
    }
    var isShow: Bool { type == "show" }

    enum CodingKeys: String, CodingKey { case guid, ratingKey, type, title, year, contentRating, summary, thumb, art, Genre, addedAt, CommonSenseMedia }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = c.flexString(.ratingKey) ?? ""
        guid = c.flexString(.guid) ?? ratingKey
        type = c.flexString(.type) ?? ""
        title = c.flexString(.title) ?? ""
        year = c.flexInt(.year)
        contentRating = c.flexString(.contentRating)
        summary = c.flexString(.summary)
        thumb = c.flexString(.thumb)
        art = c.flexString(.art)
        genres = ((try? c.decodeIfPresent([PlexTag].self, forKey: .Genre)) ?? []).map(\.tag)
        addedAt = c.flexInt(.addedAt)
        commonSense = c.commonSense(.CommonSenseMedia)
    }
}

private struct DiscoverList: Decodable {
    let items: [WishItem]
    let searchResults: [SearchGroup]

    struct SearchGroup: Decodable {
        let results: [Hit]
        enum CodingKeys: String, CodingKey { case SearchResult }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            results = (try? c.decodeIfPresent([Hit].self, forKey: .SearchResult)) ?? []
        }
    }

    struct Hit: Decodable {
        let Metadata: WishItem?
    }

    enum CodingKeys: String, CodingKey { case Metadata, SearchResults }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = (try? c.decodeIfPresent([WishItem].self, forKey: .Metadata)) ?? []
        searchResults = (try? c.decodeIfPresent([SearchGroup].self, forKey: .SearchResults)) ?? []
    }
}

/// Plex's own discovery service (the same one behind Discover in the Plex app).
/// Needs the profile's plex.tv token, not the server's.
struct PlexDiscoverAPI {
    let userToken: String

    private func fetch(_ host: String, _ path: String, _ query: [(String, String)] = []) async throws -> DiscoverList {
        var parts = URLComponents(string: "https://\(host)\(path)")!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        let request = PlexHTTP.request(parts.url!, token: userToken)
        return try await PlexHTTP.json(PlexEnvelope<DiscoverList>.self, for: request).MediaContainer
    }

    /// A curated shelf, like "recently-released-family".
    func shelf(_ name: String, size: Int = 40) async throws -> [WishItem] {
        try await fetch("discover.provider.plex.tv", "/hubs/sections/home/\(name)", [("X-Plex-Container-Size", String(size))]).items
    }

    /// One list inside a genre, like "family" + "trending-family" or "animation" + "top-watchlisted".
    func category(_ genre: String, _ list: String, size: Int = 50) async throws -> [WishItem] {
        try await fetch("discover.provider.plex.tv", "/library/categories/\(genre)/\(list)", [("X-Plex-Container-Size", String(size))]).items
    }

    /// Full catalog records, which carry the genres and Common Sense score that lists leave out.
    /// 25 at a time, and each batch asks for its size: Plex stops at 20 titles otherwise. A batch
    /// that fails is asked for once more. Titles still missing after that aren't in the result.
    func fullRecords(for ratingKeys: [String]) async -> [String: WishItem] {
        var found: [String: WishItem] = [:]
        let unique = Array(Set(ratingKeys))
        await withTaskGroup(of: [WishItem].self) { group in
            for start in stride(from: 0, to: unique.count, by: 25) {
                let path = "/library/metadata/" + unique[start..<min(start + 25, unique.count)].joined(separator: ",")
                group.addTask {
                    for _ in 0..<2 {
                        if let list = try? await self.fetch("metadata.provider.plex.tv", path, [("X-Plex-Container-Size", "25")]) { return list.items }
                    }
                    return []
                }
            }
            for await items in group {
                for item in items { found[item.ratingKey] = item }
            }
        }
        return found
    }

    // MARK: Watchlist (the profile's own Plex watchlist, same one every Plex app shows)

    /// Newest first, like Plex shows it. Plex hands it out 100 at a time at most.
    func watchlist() async throws -> [WishItem] {
        var all: [WishItem] = []
        while true {
            let page = try await fetch("discover.provider.plex.tv", "/library/sections/watchlist/all", [
                ("X-Plex-Container-Size", "100"),
                ("X-Plex-Container-Start", String(all.count)),
            ]).items
            all += page
            if page.count < 100 || all.count >= 1000 { return all }
        }
    }

    /// When each title went on this profile's watchlist. Asked 25 at a time.
    func watchlistedDates(_ ratingKeys: [String]) async -> [String: Date] {
        struct States: Decodable {
            struct State: Decodable { let ratingKey: String; let watchlistedAt: Int? }
            let UserState: [State]?
        }
        var found: [String: Date] = [:]
        for start in stride(from: 0, to: ratingKeys.count, by: 25) {
            let batch = ratingKeys[start..<min(start + 25, ratingKeys.count)].joined(separator: ",")
            let url = URL(string: "https://discover.provider.plex.tv/library/metadata/\(batch)/userState")!
            guard let states = try? await PlexHTTP.json(PlexEnvelope<States>.self, for: PlexHTTP.request(url, token: userToken)) else { continue }
            for state in states.MediaContainer.UserState ?? [] {
                if let at = state.watchlistedAt { found[state.ratingKey] = Date(timeIntervalSince1970: TimeInterval(at)) }
            }
        }
        return found
    }

    /// `ratingKey` is Plex's catalog id: the end of a "plex://movie/<id>" guid.
    func setWatchlisted(_ ratingKey: String, _ on: Bool) async throws {
        var parts = URLComponents(string: "https://discover.provider.plex.tv/actions/\(on ? "addToWatchlist" : "removeFromWatchlist")")!
        parts.queryItems = [URLQueryItem(name: "ratingKey", value: ratingKey)]
        try await PlexHTTP.data(for: PlexHTTP.request(parts.url!, method: "PUT", token: userToken))
    }

    /// The catalog's full record for a title, for a page about something not on the server.
    func details(ratingKey: String) async throws -> (item: WishItem, details: PlexTitleDetails)? {
        var parts = URLComponents(string: "https://metadata.provider.plex.tv/library/metadata/\(ratingKey)")!
        parts.queryItems = [URLQueryItem(name: "includeExtras", value: "1")]
        let data = try await PlexHTTP.data(for: PlexHTTP.request(parts.url!, token: userToken))
        let items = try JSONDecoder().decode(PlexEnvelope<DiscoverList>.self, from: data).MediaContainer.items
        let details = try JSONDecoder().decode(PlexEnvelope<PlexDetailsList>.self, from: data).MediaContainer.details
        guard let item = items.first, let detail = details.first else { return nil }
        return (item, detail)
    }

    /// Common Sense's score for a title that isn't on the server.
    func commonSense(ratingKey: String) async -> CommonSense? {
        try? await fetch("metadata.provider.plex.tv", "/library/metadata/\(ratingKey)").items.first?.commonSense
    }

    /// Catalog id from a Plex guid ("plex://movie/5d77..." → "5d77..."). nil for older-style guids.
    static func catalogKey(fromGuid guid: String?) -> String? {
        guard let guid, guid.hasPrefix("plex://") else { return nil }
        return guid.split(separator: "/").last.map(String.init)
    }

    func search(_ text: String, limit: Int = 12) async throws -> [WishItem] {
        let list = try await fetch("discover.provider.plex.tv", "/library/search", [
            ("query", text),
            ("limit", String(limit)),
            ("searchTypes", "movies,tv"),
            ("searchProviders", "discover"),
            ("includeMetadata", "1"),
        ])
        let found = list.searchResults.flatMap(\.results).compactMap(\.Metadata)
        return try await fillRatings(found)
    }

    /// Search results come without an age rating, so look those up before anything is shown.
    private func fillRatings(_ items: [WishItem]) async throws -> [WishItem] {
        let missing = items.filter { $0.contentRating == nil }.map(\.ratingKey)
        guard !missing.isEmpty else { return items }
        let details = try await fetch("metadata.provider.plex.tv", "/library/metadata/\(missing.joined(separator: ","))").items
        let ratings = Dictionary(details.map { ($0.ratingKey, $0.contentRating) }, uniquingKeysWith: { first, _ in first })
        return items.map { item in
            var copy = item
            if copy.contentRating == nil { copy.contentRating = ratings[item.ratingKey] ?? nil }
            return copy
        }
    }
}

/// Decides which not-yet-owned titles a profile may see and ask for.
struct WishFilter {
    /// nil means the profile has no rating limit in Plex.
    let movieRatings: Set<String>?
    let showRatings: Set<String>?
    /// Guids already on the server (nothing to wish for).
    let owned: Set<String>

    init(filters: PlexUserFilters?, owned: Set<String>) {
        func ratings(_ filter: String?) -> Set<String>? {
            guard let filter, !filter.isEmpty else { return nil }
            let list = PlexUserFilters.ratings(in: filter)
            return list.isEmpty ? nil : Set(list)
        }
        movieRatings = ratings(filters?.movies)
        showRatings = ratings(filters?.television)
        self.owned = owned
    }

    func allows(_ item: WishItem) -> Bool {
        guard !owned.contains(item.guid), item.thumb != nil, !NeverForKids.blocks(item.title) else { return false }
        guard let limit = item.isShow ? showRatings : movieRatings else { return true }
        // No rating means we can't tell, so a limited profile never sees it.
        guard let rating = item.contentRating else { return false }
        return limit.contains(rating)
    }
}
