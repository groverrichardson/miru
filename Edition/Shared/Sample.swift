import AVFoundation
import Foundation

/// "Look around first": an invented family and library inside the app, for anybody who has no Plex
/// at hand (Apple's reviewer too). It answers in Plex's place, so every screen works the way it really does.
///
/// Nothing in it touches real data. While it's on, sign-ins stay in memory, settings and lists go to their own files,
/// and nothing reaches iCloud, Plex or the alarms. Closing the app ends it.
enum Sample {
    /// Only changed on the main thread, before the first screen of the sample opens and after the last one closed.
    nonisolated(unsafe) private(set) static var isOn = false
    static let token = "sample-101"
    static let server = PlexServerFinder.Found(id: "sample-shelf", name: "Sample library", baseURL: URL(string: "http://sample.invalid")!, token: token, isHome: true)

    /// The sign that says it's all made up. Only the store pictures, taken with a test build, go without it.
    static var showsSign: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MIRU_DEV_NOSIGN"] != nil { return false }
        #endif
        return isOn
    }

    static func found(_ token: String) -> PlexServerFinder.Found {
        .init(id: server.id, name: server.name, baseURL: server.baseURL, token: token, isHome: true)
    }

    /// Starts it and returns the app model for the invented family, signed in and set up.
    @MainActor
    static func start() -> AppModel {
        isOn = true
        memory.clear()
        shelf = SampleShelf()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sample", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        HubStore.shared.move(to: folder.appendingPathComponent("hub.json"))
        let rules = RulesStore(fileURL: folder.appendingPathComponent("rules.json"), cloud: nil)
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date())
        for (id, age) in [(102, 6), (103, 4), (104, 9)] {
            // Half a year past the birthday, so nobody's age changes in the middle of a look.
            let birthday = calendar.date(byAdding: .month, value: -(age * 12 + 6), to: today)
            rules.update("user-\(id)") { $0.mode = .kid; $0.birthday = birthday }
        }
        // No passcode to guess. Leaving a kid's side still asks a grown-up's question.
        for id in [101, 105] { rules.update("user-\(id)") { $0.mode = .grownUp; $0.lock = AdultLock.none } }
        let defaults = UserDefaults(suiteName: "sample")!
        defaults.removePersistentDomain(forName: "sample")
        return AppModel(ownerToken: token, rules: rules, defaults: defaults)
    }

    @MainActor
    static func end() {
        HubStore.shared.move(to: nil)
        memory.clear()
        UserDefaults.standard.removeObject(forKey: BreakResume.key)
        isOn = false
    }

    /// Stands in for the Keychain.
    static let memory = SampleMemory()
    nonisolated(unsafe) private static var shelf = SampleShelf()

    static func answer(_ request: URLRequest) throws -> Data { try shelf.answer(request) }

    static func file(_ name: String, _ kind: String) -> URL? { Bundle.main.url(forResource: "sample-" + name, withExtension: kind) }

    /// "/art/11-poster.jpg" → the picture inside the app.
    static func picture(_ path: String) -> URL? { file((path as NSString).lastPathComponent.replacingOccurrences(of: ".jpg", with: ""), "jpg") }

    static func film(_ path: String) -> URL? { file((path as NSString).lastPathComponent.replacingOccurrences(of: ".mp4", with: ""), "mp4") }
}

final class SampleMemory: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String: String] = [:]
    func get(_ key: String) -> String? { lock.withLock { kept[key] } }
    func set(_ value: String?, for key: String) { lock.withLock { kept[key] = value } }
    func clear() { lock.withLock { kept = [:] } }
}

/// Plex's answers for the invented library. Only what the app asks for. Kids get the cartoons, grown-ups get the
/// films and shows made for them, and only grown-ups have Live TV.
private final class SampleShelf: @unchecked Sendable {
    private struct Library: Decodable {
        struct User: Decodable { let id: Int; let title: String; let admin: Bool; let limits: String? }
        struct Section: Decodable { let key, type, title: String }
        struct Title: Decodable { let key: Int; let section, title: String; let year: Int; let rating: String; let genres: [String]; let summary: String; let episodes: [String]? }
        struct Group: Decodable { let key: Int; let section, title: String; let items: [Int] }
        struct Wish: Decodable { let key, type, title: String; let year: Int; let rating: String }
        let users: [User]; let sections: [Section]; let movies, shows: [Title]; let collections: [Group]; let wishes: [Wish]
    }
    private typealias Entry = [String: Any]

    private let library: Library
    private let lock = NSLock()
    private let now = Int(Date().timeIntervalSince1970)
    private static let length = 60_000

    // What somebody changes while looking around. Gone when they leave.
    private var labels: [String: Set<String>] = [:]
    private var offsets: [Int: Int] = [13: 27_000, 31: 21_000, 32: 38_000, 5101: 12_000]
    private var watched: [Int: Int] = [:]
    private var wanted: [Int: [String]] = [101: ["sample33", "sample52", "sample34", "sample54"], 105: ["sample32", "sample53"]]
    private var filters: [Int: (movies: String, shows: String)] = [:]
    private var playlists: [(id: Int, user: Int, title: String, items: [Int])] = []

    init() {
        let data = Sample.file("library", "json").flatMap { try? Data(contentsOf: $0) } ?? Data()
        library = (try? JSONDecoder().decode(Library.self, from: data))
            ?? Library(users: [], sections: [], movies: [], shows: [], collections: [], wishes: [])
    }

    func answer(_ request: URLRequest) throws -> Data {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw PlexError.noServer }
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let user = (request.value(forHTTPHeaderField: "X-Plex-Token")?.split(separator: "-").last).flatMap { Int($0) } ?? 101
        let method = request.httpMethod ?? "GET"
        return try lock.withLock {
            let host = url.host() ?? ""
            if host == "plex.tv" { return try account(parts.path, query, user, method) }
            if host.hasSuffix("provider.plex.tv") { return try json(discover(parts.path, query, user)) }
            return try json(server(parts.path, query, parts.queryItems ?? [], user, method))
        }
    }

    private func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
    private func box(_ items: [Entry], total: Int? = nil) -> Entry { ["MediaContainer": ["size": items.count, "totalSize": total ?? items.count, "Metadata": items] as Entry] }

    // MARK: plex.tv

    private func account(_ path: String, _ query: [String: String], _ user: Int, _ method: String) throws -> Data {
        if path == "/api/v2/home/users" {
            return try json(["users": library.users.map { one in
                ["id": one.id, "uuid": "user-\(one.id)", "title": one.title, "thumb": Sample.picture("u\(one.id)")?.absoluteString ?? "",
                 "admin": one.admin, "restricted": one.limits != nil, "protected": false, "guest": false] as Entry
            }])
        }
        if path.hasSuffix("/switch"), let id = path.split(separator: "/").dropLast().last?.split(separator: "-").last { return try json(["authToken": "sample-\(id)"]) }
        if path == "/api/users" {
            let rows = library.users.filter { !$0.admin }.map { one in
                let limit = limits(one.id)
                return "<User id=\"\(one.id)\" title=\"\(one.title)\" filterMovies=\"\(escaped(limit.movies))\" filterTelevision=\"\(escaped(limit.shows))\"/>"
            }
            return Data("<MediaContainer>\(rows.joined())</MediaContainer>".utf8)
        }
        if path.hasPrefix("/api/friends/"), let id = Int(path.split(separator: "/").last ?? "") {
            filters[id] = (query["filterMovies"] ?? "", query["filterTelevision"] ?? "")
        }
        return try json([:] as Entry)
    }

    private func escaped(_ text: String) -> String { text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;") }

    private func limits(_ user: Int) -> (movies: String, shows: String) {
        if let changed = filters[user] { return changed }
        guard let list = library.users.first(where: { $0.id == user })?.limits else { return ("", "") }
        let shows = ["TV-Y", "TV-G"] + (list.contains("PG") ? ["TV-Y7", "TV-PG"] : [])
        return ("contentRating=" + list.replacingOccurrences(of: ",", with: "%2C"), "contentRating=" + shows.joined(separator: "%2C"))
    }

    private func grownUp(_ user: Int) -> Bool { library.users.first { $0.id == user }?.limits == nil }
    private func shelves(_ user: Int) -> Set<String> { grownUp(user) ? ["3", "4"] : ["1", "2"] }

    /// The side's own shelves first. Then the same rule Plex has: the rating is on the list, or the title has an allowed label.
    private func fits(_ item: Entry, _ user: Int) -> Bool {
        guard shelves(user).contains("\(item["librarySectionID"] ?? "")") else { return false }
        let limit = limits(user), filter = PlexFilterString((item["type"] as? String) == "movie" ? limit.movies : limit.shows)
        let ratings = filter.values("contentRating")
        guard !ratings.isEmpty else { return true }
        return ratings.contains(item["contentRating"] as? String ?? "") || !labels[item["ratingKey"] as? String ?? "", default: []].isDisjoint(with: filter.values("label"))
    }

    // MARK: The catalog of things to wish for

    private func discover(_ path: String, _ query: [String: String], _ user: Int) -> Entry {
        func entry(_ wish: Library.Wish) -> Entry {
            ["ratingKey": wish.key, "guid": "plex://\(wish.type)/\(wish.key)", "type": wish.type, "title": wish.title, "year": wish.year, "contentRating": wish.rating,
             "thumb": Sample.picture("\(wish.key)-poster")?.absoluteString ?? "", "summary": "A made-up title, for trying the wish list.",
             "Genre": [["tag": "Animation"], ["tag": "Family"]], "addedAt": now]
        }
        // A grown-up's catalog is their own films and shows, so their watchlist never shows a cartoon.
        func own(_ title: Library.Title, _ kind: String) -> Entry {
            common(title, kind).merging(["ratingKey": "sample\(title.key)", "thumb": Sample.picture("\(title.key)-poster")?.absoluteString ?? ""]) { $1 }
        }
        let catalog: [Entry] = grownUp(user)
            ? library.movies.filter { shelves(user).contains($0.section) }.map { own($0, "movie") } + library.shows.filter { shelves(user).contains($0.section) }.map { own($0, "show") }
            : library.wishes.map(entry)
        func called(_ keys: [String]) -> [Entry] { catalog.filter { keys.contains($0["ratingKey"].map { "\($0)" } ?? "") } }
        if path.contains("userState") { return ["MediaContainer": ["UserState": [Entry]()]] }
        if path.contains("/actions/"), let key = query["ratingKey"] {
            wanted[user, default: []].removeAll { $0 == key }
            if path.contains("addToWatchlist") { wanted[user, default: []].append(key) }
            return [:]
        }
        if path.contains("watchlist/all") { return box(called(wanted[user, default: []])) }
        if path.contains("/library/metadata/") {
            let keys = (path.split(separator: "/").last ?? "").split(separator: ",").map(String.init)
            return box(called(keys))
        }
        if path.contains("search") {
            let words = (query["query"] ?? "").lowercased().split(separator: " ")
            let hits = catalog.filter { one in words.contains { (one["title"] as? String ?? "").lowercased().contains($0) } }
            return ["MediaContainer": ["SearchResults": [["id": "external", "SearchResult": hits.map { ["score": 1, "Metadata": $0] as Entry }] as Entry]]]
        }
        return box(catalog)
    }

    // MARK: Live TV

    private static let guide = "sample.epg:1"

    /// Three made-up channels of the grown-ups' films and shows, on the half hour, from a little before now.
    private func onAir(_ user: Int) -> [Entry] {
        let films = library.movies.filter { shelves(user).contains($0.section) }.map(movie)
        let parts = library.shows.filter { shelves(user).contains($0.section) }.flatMap(episodes)
        let channels: [(number: String, name: String, items: [Entry], minutes: Int)] = [
            ("2", "Movie House", films, 120), ("3", "Sunday Table", parts, 30), ("4", "Late Mystery", films.reversed(), 90),
        ]
        var grid: [Entry] = []
        for channel in channels where !channel.items.isEmpty {
            var start = now / 1800 * 1800 - 1800
            for index in 0..<(40 * 60 / channel.minutes) {
                var item = channel.items[index % channel.items.count]
                let poster = (item["thumb"] as? String).flatMap { Sample.picture($0)?.absoluteString } ?? ""
                item["thumb"] = poster
                item["grandparentThumb"] = (item["grandparentThumb"] as? String).flatMap { Sample.picture($0)?.absoluteString } ?? poster
                item["art"] = ((item["grandparentArt"] ?? item["art"]) as? String).flatMap { Sample.picture($0 + ".jpg")?.absoluteString } ?? poster
                item["Media"] = [["channelVcn": channel.number, "channelCallSign": "\(channel.number) \(channel.name)",
                                  "channelThumb": Sample.picture("ch\(channel.number).jpg")?.absoluteString ?? "",
                                  "beginsAt": start, "endsAt": start + channel.minutes * 60] as Entry]
                grid.append(item)
                start += channel.minutes * 60
            }
        }
        return grid
    }

    // MARK: The server

    private func common(_ title: Library.Title, _ kind: String) -> Entry {
        ["ratingKey": "\(title.key)", "key": "/library/metadata/\(title.key)" + (kind == "show" ? "/children" : ""), "guid": "plex://\(kind)/sample\(title.key)", "type": kind,
         "title": title.title, "year": title.year, "contentRating": title.rating, "summary": title.summary + "\n\nA made-up title, for looking around.",
         "thumb": "/art/\(title.key)-poster", "art": "/art/\(title.key)-art", "librarySectionID": Int(title.section) ?? 0, "studio": "Sample",
         "addedAt": now - 86_400 * (title.key % 9 + 1), "updatedAt": 1_767_000_000, "Genre": title.genres.map { ["tag": $0] }]
    }

    private func media(_ key: Int) -> [Entry] {
        [["container": "mp4", "videoCodec": "h264", "audioCodec": "aac", "videoResolution": "720", "audioChannels": 1, "duration": Self.length,
          "Part": [["id": key, "key": "/films/\(key)", "container": "mp4", "file": "/films/\(key).mp4", "size": 1_000_000, "Stream": [
              ["id": key * 10 + 1, "streamType": 1, "index": 0, "codec": "h264", "displayTitle": "720p"] as Entry,
              ["id": key * 10 + 2, "streamType": 2, "index": 1, "codec": "aac", "language": "English", "languageCode": "eng", "displayTitle": "English (AAC Mono)", "selected": true] as Entry,
          ]] as Entry]]]
    }

    private func seen(_ item: Entry, _ key: Int) -> Entry {
        var item = item
        if let at = offsets[key] { item["viewOffset"] = at }
        if let at = watched[key] { item["viewCount"] = 1; item["lastViewedAt"] = at }
        return item
    }

    private func movie(_ title: Library.Title) -> Entry {
        seen(common(title, "movie").merging(["duration": Self.length, "Media": media(title.key)]) { $1 }, title.key)
    }

    private func show(_ title: Library.Title) -> Entry {
        let keys = (title.episodes ?? []).indices.map { title.key * 100 + $0 + 1 }
        return common(title, "show").merging(["leafCount": keys.count, "childCount": 1, "viewedLeafCount": keys.count { watched[$0] != nil }]) { $1 }
    }

    private func season(_ title: Library.Title) -> Entry {
        show(title).merging(["ratingKey": "\(title.key * 1000)", "type": "season", "title": "Season 1", "index": 1, "parentRatingKey": "\(title.key)", "parentTitle": title.title]) { $1 }
    }

    private func episodes(_ title: Library.Title) -> [Entry] {
        (title.episodes ?? []).enumerated().map { index, name in
            let key = title.key * 100 + index + 1
            return seen(common(title, "episode").merging([
                "ratingKey": "\(key)", "key": "/library/metadata/\(key)", "guid": "plex://episode/sample\(key)", "title": name, "index": index + 1, "parentIndex": 1,
                "parentTitle": "Season 1", "parentRatingKey": "\(title.key * 1000)", "grandparentTitle": title.title, "grandparentRatingKey": "\(title.key)",
                "grandparentGuid": "plex://show/sample\(title.key)", "grandparentThumb": "/art/\(title.key)-poster", "grandparentArt": "/art/\(title.key)-art",
                "thumb": "/art/\(key)-art", "duration": Self.length, "Media": media(key),
            ]) { $1 }, key)
        }
    }

    private func collection(_ group: Library.Group) -> Entry {
        ["ratingKey": "\(group.key)", "key": "/library/collections/\(group.key)/children", "type": "collection", "title": group.title,
         "thumb": "/art/\(group.items.first ?? 11)-poster", "childCount": group.items.count, "librarySectionID": Int(group.section) ?? 0]
    }

    private func playlist(_ list: (id: Int, user: Int, title: String, items: [Int])) -> Entry {
        ["ratingKey": "\(list.id)", "key": "/playlists/\(list.id)/items", "type": "playlist", "playlistType": "video", "smart": false, "title": list.title,
         "composite": list.items.first.map { "/art/\($0 > 999 ? $0 / 100 : $0)-poster" } ?? "", "leafCount": list.items.count]
    }

    private var everything: [Entry] { library.movies.map(movie) + library.shows.map(show) }

    private func find(_ key: Int) -> Entry? {
        if let title = library.movies.first(where: { $0.key == key }) { return movie(title) }
        if let title = library.shows.first(where: { $0.key == key }) { return show(title) }
        if let title = library.shows.first(where: { $0.key * 1000 == key }) { return season(title) }
        if let title = library.shows.first(where: { $0.key == key / 100 }) { return episodes(title).first { $0["ratingKey"] as? String == "\(key)" } }
        return library.collections.first { $0.key == key }.map(collection)
    }

    /// Everything that plays, for a playlist: a show brings all its episodes.
    private func playable(_ uri: String?) -> [Int] {
        guard let key = uri?.split(separator: "/").last.flatMap({ Int($0) }) else { return [] }
        if let title = library.shows.first(where: { $0.key == key || $0.key * 1000 == key }) { return (title.episodes ?? []).indices.map { title.key * 100 + $0 + 1 } }
        return [key]
    }

    private func server(_ path: String, _ query: [String: String], _ pairs: [URLQueryItem], _ user: Int, _ method: String) -> Entry {
        let parts = path.split(separator: "/").map(String.init)
        switch path {
        case "/", "/identity": return ["MediaContainer": ["machineIdentifier": Sample.server.id, "size": 0] as Entry]
        case "/library/sections":
            let shown = library.sections.filter { shelves(user).contains($0.key) }.map { ["key": $0.key, "type": $0.type, "title": $0.title] }
            return ["MediaContainer": ["size": shown.count, "Directory": shown] as Entry]
        case "/livetv/dvrs":
            return ["MediaContainer": ["Dvr": grownUp(user) ? [["epgIdentifier": Self.guide]] : [Entry]()] as Entry]
        case "/\(Self.guide)/grid": return box(grownUp(user) ? onAir(user) : [])
        case "/library/all":
            if let id = query["id"].flatMap({ Int($0) }) { return box(find(id).map { [$0] } ?? []) }
            return box(everything.filter { $0["guid"] as? String == query["guid"] })
        case "/hubs/continueWatching/items": return box(offsets.keys.sorted().compactMap(find).filter { fits($0, user) })
        case "/hubs/search":
            let said = (query["query"] ?? "").lowercased()
            let hits = (everything + library.shows.flatMap(episodes)).filter { ($0["title"] as? String ?? "").lowercased().contains(said) && fits($0, user) }
            return ["MediaContainer": ["size": 3, "Hub": ["movie", "show", "episode"].map { kind in
                ["title": kind, "type": kind, "hubIdentifier": kind, "Metadata": hits.filter { $0["type"] as? String == kind }] as Entry
            }] as Entry]
        case "/hubs":
            let rows: [(String, String, String, [Entry])] = [
                ("Recently Added Movies", "movie", "/library/sections/\(grownUp(user) ? 3 : 1)/all?type=1", library.movies.map(movie)),
                ("Recently Added Shows", "show", "/library/sections/\(grownUp(user) ? 4 : 2)/all?type=2", library.shows.map(show)),
            ]
            return ["MediaContainer": ["size": 2, "Hub": rows.map { ["title": $0.0, "type": $0.1, "hubIdentifier": "home.\($0.1)", "key": $0.2, "Metadata": $0.3.filter { fits($0, user) }] as Entry }] as Entry]
        case "/:/timeline":
            if let key = query["ratingKey"].flatMap({ Int($0) }), let at = query["time"].flatMap({ Int($0) }), at > 0 { offsets[key] = at }
            return [:]
        case "/:/scrobble", "/:/unscrobble":
            if let key = query["key"].flatMap({ Int($0) }) {
                // A whole show or season marks everything in it.
                for one in [key] + playable("/\(key)") { offsets[one] = nil; watched[one] = path == "/:/scrobble" ? now : nil }
            }
            return [:]
        case "/playlists":
            if method == "POST" {
                playlists.append((9000 + playlists.count, user, query["title"] ?? "Playlist", playable(query["uri"])))
                return box([playlist(playlists.last!)])
            }
            return box(playlists.filter { $0.user == user }.map(playlist))
        default: break
        }
        if parts.first == "playlists", let id = parts.dropFirst().first.flatMap({ Int($0) }), let at = playlists.firstIndex(where: { $0.id == id }) {
            if method == "DELETE" { playlists.remove(at: at); return [:] }
            if method == "PUT" { playlists[at].items += playable(query["uri"]); return [:] }
            return box(playlists[at].items.compactMap(find).filter { fits($0, user) })
        }
        if parts.count >= 3, parts[1] == "collections", let id = Int(parts[2]) {
            return box((library.collections.first { $0.key == id }?.items ?? []).compactMap(find).filter { fits($0, user) })
        }
        if parts.count >= 3, parts[1] == "metadata" {
            let keys = parts[2].split(separator: ",").compactMap { Int($0) }
            let title = keys.first.flatMap { key in library.shows.first { $0.key == key || $0.key * 1000 == key } }
            if parts.count > 3 {
                guard let title else { return box([]) }
                if parts[3] == "allLeaves" { return box(episodes(title)) }
                if parts[3] == "children" { return box(keys[0] == title.key ? [season(title)] : episodes(title)) }
                return box([])
            }
            return box(keys.compactMap(find).filter { fits($0, user) })
        }
        if parts.count >= 4, parts[1] == "sections" {
            let section = parts[2]
            if parts[3] == "collections" { return box(library.collections.filter { $0.section == section }.map(collection)) }
            if parts[3] == "genre" { return ["MediaContainer": ["size": 0, "Directory": [Entry]()] as Entry] }
            if method == "PUT" { tag(pairs); return [:] }
            var items = everything.filter { "\($0["librarySectionID"] ?? "")" == section && fits($0, user) }
            if let label = query["label"] { items = items.filter { labels[$0["ratingKey"] as? String ?? "", default: []].contains(label) } }
            if query["unwatched"] != nil { items = items.filter { $0["viewCount"] == nil } }
            if query["sort"]?.hasPrefix("addedAt") == true {
                items.sort { ($0["addedAt"] as? Int ?? 0) > ($1["addedAt"] as? Int ?? 0) }
            } else {
                items.sort { ($0["title"] as? String ?? "") < ($1["title"] as? String ?? "") }
            }
            let start = Int(query["X-Plex-Container-Start"] ?? "") ?? 0, size = Int(query["X-Plex-Container-Size"] ?? "") ?? 500
            return box(Array(items.dropFirst(start).prefix(size)), total: items.count)
        }
        return box([])
    }

    /// "label[0].tag.tag=Allow-Mia" puts one on, "label[].tag.tag-=Allow-Mia" takes it off.
    private func tag(_ pairs: [URLQueryItem]) {
        let ids = pairs.first { $0.name == "id" }?.value?.split(separator: ",").map(String.init) ?? []
        for pair in pairs where pair.name.hasPrefix("label[") {
            let names = (pair.value ?? "").split(separator: ",").map { $0.removingPercentEncoding ?? String($0) }
            for id in ids {
                if pair.name.hasSuffix("-") { labels[id, default: []].subtract(names) } else if pair.name.hasSuffix(".tag.tag") { labels[id, default: []].formUnion(names) }
            }
        }
    }
}
