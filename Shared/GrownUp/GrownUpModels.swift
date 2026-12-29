import Foundation
import Observation
import SwiftUI

struct MarqueeShelf: Identifiable {
    let id: String
    let title: String
    /// Where "See All" reads the whole shelf from.
    let key: String?
    let items: [PlexItem]
}

@Observable
@MainActor
final class GrownUpHomeModel {
    private(set) var hero: [PlexItem] = []
    /// Watchlist titles that just arrived. They lead the banner.
    private(set) var wishes: [PlexItem] = []
    var banner: [PlexItem] { WishCameTrue.lead(wishes, before: hero) }
    private(set) var continueWatching: [PlexItem] = []
    private(set) var shelves: [MarqueeShelf] = []
    private(set) var loaded = false

    /// Shelf types worth showing on a movie-and-TV home page.
    private static let wantedTypes: Set<String> = ["movie", "show", "mixed", "episode", "season"]

    /// Shows the last home straight away, then Continue Watching and new movies (fast), then
    /// Plex's own shelves when the server has built them.
    func load(_ session: Session) async {
        let api = session.api
        let cacheFile = Self.cacheURL(for: session)
        // Only the real movie and TV libraries: not Trailers, the pre-roll folder or the kids' YouTube library.
        let sections = await session.videoSections()
        let allowed = Set(sections.map(\.key))
        func keep(_ items: [PlexItem]) -> [PlexItem] {
            session.visible(items.filter { item in
                guard let section = item.librarySectionID else { return true }
                return allowed.contains(String(section))
            })
        }

        if shelves.isEmpty, let saved = try? Data(contentsOf: cacheFile) {
            apply(PlexServerAPI.hubs(from: saved), keep: keep)
            loaded = true
        }

        let hubsTask = Task { try? await api.homeHubsData() }
        let wishTask = Task { await WishCameTrue.items(for: session) }
        async let continuing = (try? await api.continueWatching()) ?? []
        continueWatching = keep(await continuing)

        // Nothing saved yet: put new movies up while Plex builds its shelves.
        if shelves.isEmpty, let movies = sections.first(where: { $0.type == "movie" }) {
            let recent = (try? await api.items(section: movies.key, type: 1, sort: "addedAt:desc", size: 20)) ?? []
            if shelves.isEmpty, !recent.isEmpty {
                shelves = [MarqueeShelf(id: "home.movies.recent", title: "Recently Added Movies", key: nil, items: keep(recent))]
                pickHero()
            }
        }
        loaded = true
        wishes = await wishTask.value

        if let data = await hubsTask.value {
            let hubs = PlexServerAPI.hubs(from: data)
            if !hubs.isEmpty {
                apply(hubs, keep: keep)
                try? data.write(to: cacheFile, options: .atomic)
            }
        }
    }

    private func apply(_ hubs: [PlexHub], keep: ([PlexItem]) -> [PlexItem]) {
        shelves = hubs.compactMap { hub in
            let id = hub.hubIdentifier ?? hub.title
            // Continue Watching has its own row, and On Deck repeats it.
            guard Self.wantedTypes.contains(hub.type), !id.hasPrefix("home.continue"), !id.contains("ondeck"),
                  id != "home.videos.recent" else { return nil }
            let items = keep(hub.items)
            guard items.count >= 3 else { return nil }
            return MarqueeShelf(id: id, title: hub.title, key: hub.key, items: items)
        }
        pickHero()
    }

    /// The big picture up top: new movies with good backdrop art, unwatched first. Kept while
    /// it still fits, so the carousel doesn't jump when shelves refresh.
    private func pickHero() {
        let candidates = shelves
            .filter { $0.id == "home.movies.recent" || $0.id.hasPrefix("movie.recentlyreleased") }
            .flatMap(\.items)
            // Real movies Plex recognized (home videos and ride clips have no plex:// id).
            .filter { $0.isMovie && $0.art != nil && ($0.guid ?? "").hasPrefix("plex://movie") }
        var seen = Set<String>()
        let unique = candidates.filter { seen.insert($0.ratingKey).inserted }
        if !hero.isEmpty, hero.allSatisfy({ item in unique.contains { $0.ratingKey == item.ratingKey } }) { return }
        hero = Array((unique.filter { !$0.isWatched }.shuffled() + unique.filter(\.isWatched)).prefix(6))
    }

    private static func cacheURL(for session: Session) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appending(path: "marquee-home-\(session.user.uuid).json")
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case added = "Recently Added"
    case title = "Title"
    case released = "Release Date"
    case rating = "Audience Rating"
    case watched = "Recently Watched"
    var id: String { rawValue }

    var plexValue: String {
        switch self {
        case .added: return "addedAt:desc"
        case .title: return "titleSort"
        case .released: return "originallyAvailableAt:desc"
        case .rating: return "audienceRating:desc"
        case .watched: return "lastViewedAt:desc"
        }
    }
}

/// One library listing, read a page at a time as the grid scrolls.
@Observable
@MainActor
final class LibraryModel {
    private(set) var items: [PlexItem] = []
    private(set) var total = 0
    /// Where in Plex's own order the next page starts. Not items.count: some titles are left out.
    private var next = 0
    private(set) var genres: [PlexGenre] = []
    private(set) var loading = false
    private var generation = 0

    func reload(section: PlexSection, sort: LibrarySort, unwatchedOnly: Bool, genre: PlexGenre?, session: Session) async {
        generation += 1
        let mine = generation
        items = []
        total = 0
        next = 0
        let type = section.type == "movie" ? 1 : 2
        async let genreList = (try? await session.api.genres(section: section.key, type: type)) ?? []
        await loadMore(section: section, sort: sort, unwatchedOnly: unwatchedOnly, genre: genre, session: session, generation: mine)
        let found = await genreList
        if mine == generation { genres = found }
    }

    /// Re-reads a few titles in place (after a watched mark), without moving the grid.
    func refresh(keys: [String], session: Session) async {
        for key in keys {
            guard let index = items.firstIndex(where: { $0.ratingKey == key }),
                  let fresh = try? await session.api.metadata(ratingKey: key) else { continue }
            if items.indices.contains(index), items[index].ratingKey == key { items[index] = fresh }
        }
    }

    func loadMore(section: PlexSection, sort: LibrarySort, unwatchedOnly: Bool, genre: PlexGenre?, session: Session, generation mine: Int? = nil) async {
        let mine = mine ?? generation
        guard !loading, next == 0 || next < total else { return }
        loading = true
        defer { loading = false }
        let type = section.type == "movie" ? 1 : 2
        var filters: [(String, String)] = []
        if unwatchedOnly { filters.append(("unwatched", "1")) }
        if let genre { filters.append(("genre", genre.key)) }
        async let counted = next == 0 ? ((try? await session.api.count(section: section.key, type: type, filters: filters)) ?? 0) : total
        // A page whose titles are all left out would never bring the next one, so keep going past it.
        var found: [PlexItem] = []
        var start = next
        var ended = false
        repeat {
            let page = try? await session.api.itemsPage(section: section.key, type: type, sort: sort.plexValue, filters: filters, start: start, size: 90)
            guard mine == generation else { return }
            found = session.visible(page?.items ?? [])
            start += 90
            ended = page?.isLast(asked: 90) ?? true
        } while found.isEmpty && !ended
        let count = await counted
        guard mine == generation else { return }
        next = start
        items += found
        // At the end the real number is known, and it stops the asking.
        total = ended ? items.count : count
    }
}

struct SeasonChoice: Identifiable, Hashable {
    let id: String
    let title: String
}

@Observable
@MainActor
final class TitleModel {
    /// The movie or show this page is about (an episode or season opens its show).
    private(set) var item: PlexItem?
    private(set) var details: PlexTitleDetails?
    /// Every episode of the show, in order.
    private(set) var episodes: [PlexItem] = []
    var season: String?
    private(set) var failed = false

    func load(_ start: PlexItem, session: Session) async {
        var key = start.ratingKey
        var wantedSeason: String?
        if start.isEpisode {
            key = start.grandparentRatingKey ?? key
            wantedSeason = start.parentRatingKey
        } else if start.type == "season" {
            key = start.parentRatingKey ?? key
            wantedSeason = start.ratingKey
        }
        let isShow = start.isShow || start.isEpisode || start.type == "season"
        async let full = try? await session.api.details(ratingKey: key)
        async let leaves = isShow ? ((try? await session.api.episodes(showRatingKey: key)) ?? []) : []
        guard let (loadedItem, loadedDetails) = await full else {
            failed = true
            return
        }
        item = loadedItem
        details = loadedDetails
        episodes = session.visible(await leaves)
        if season == nil { season = wantedSeason ?? nextUp?.parentRatingKey ?? seasons.first?.id }
    }

    /// Fresh watch state after playback, without moving the page.
    func refresh(session: Session) async {
        guard let item else { return }
        if item.isShow {
            episodes = session.visible((try? await session.api.episodes(showRatingKey: item.ratingKey)) ?? episodes)
        }
        if let (fresh, _) = try? await session.api.details(ratingKey: item.ratingKey) { self.item = fresh }
    }

    var seasons: [SeasonChoice] {
        var seen = Set<String>()
        return episodes.compactMap { episode in
            guard let key = episode.parentRatingKey, seen.insert(key).inserted else { return nil }
            let number = episode.parentIndex ?? 0
            return SeasonChoice(id: key, title: number == 0 ? "Specials" : "Season \(number)")
        }
    }

    var seasonEpisodes: [PlexItem] { episodes.filter { $0.parentRatingKey == season } }

    /// The episode to play next: one in progress, else the one after the last watched.
    var nextUp: PlexItem? { Self.nextUp(in: episodes) }

    nonisolated static func nextUp(in episodes: [PlexItem]) -> PlexItem? {
        guard let last = episodes.lastIndex(where: { $0.progress != nil || ($0.viewCount ?? 0) > 0 }) else { return episodes.first }
        if episodes[last].progress != nil, !episodes[last].isWatched { return episodes[last] }
        return episodes.indices.contains(last + 1) ? episodes[last + 1] : episodes.first
    }
}

/// The profile's own Plex watchlist, matched against what's on the server.
@Observable
@MainActor
final class WatchlistStore {
    private(set) var items: [WishItem] = []
    private(set) var loaded = false
    private(set) var loadedAt = Date.distantPast
    /// Catalog ids on the watchlist, kept apart so a tap shows at once.
    private(set) var keys: Set<String> = []
    /// Watchlist titles that are on the server, by guid.
    private var onServer: [String: PlexItem] = [:]
    private var working: Set<String> = []

    func load(_ session: Session) async {
        let discover = PlexDiscoverAPI(userToken: session.userToken)
        async let fetched = try? await discover.watchlist()
        let catalog = await session.loadCatalog()
        var byGuid: [String: PlexItem] = [:]
        for item in catalog { if let guid = item.guid { byGuid[guid] = item } }
        if let list = await fetched {
            items = list
            keys = Set(list.map(\.ratingKey))
        }
        var here = byGuid.filter { guid, _ in items.contains { $0.guid == guid } }
        // Anything the title list doesn't show is checked with the server itself: the list may be
        // from before a show was added, or cut short by a weak connection.
        let unsure = items.map(\.guid).filter { here[$0] == nil }
        for (guid, item) in await session.api.itemsOnServer(guids: unsure) { here[guid] = item }
        onServer = here
        loaded = true
        loadedAt = Date()
    }

    func serverItem(for item: WishItem) -> PlexItem? { onServer[item.guid] }

    func contains(_ catalogKey: String?) -> Bool {
        guard let catalogKey else { return false }
        return keys.contains(catalogKey)
    }

    func isBusy(_ catalogKey: String?) -> Bool { catalogKey.map(working.contains) ?? false }

    /// Adds or removes a title on Plex. The button flips right away and flips back if Plex says no.
    func toggle(_ catalogKey: String, session: Session) async {
        guard !working.contains(catalogKey) else { return }
        let adding = !keys.contains(catalogKey)
        working.insert(catalogKey)
        if adding { keys.insert(catalogKey) } else { keys.remove(catalogKey) }
        do {
            try await PlexDiscoverAPI(userToken: session.userToken).setWatchlisted(catalogKey, adding)
            if !adding { items.removeAll { $0.ratingKey == catalogKey } }
            working.remove(catalogKey)
            // Pick up the added title's poster and details.
            if adding { await load(session) }
        } catch {
            if adding { keys.remove(catalogKey) } else { keys.insert(catalogKey) }
            working.remove(catalogKey)
        }
    }
}

extension WatchlistStore {
    /// Where tapping a watchlist title goes: its server page when it's here, the catalog page when not.
    func link(for item: WishItem) -> MarqueeLink {
        if let owned = serverItem(for: item) { return .server(owned) }
        return .catalog(item)
    }
}

/// Someone who wants a title.
struct RequestAsker: Hashable, Identifiable {
    let name: String
    let isKid: Bool
    let isYou: Bool
    var id: String { name }
}

/// One title somebody in the family wants that isn't on the server.
struct FamilyRequest: Identifiable, Hashable {
    let item: WishItem
    var askers: [RequestAsker]
    var newest: Date?
    var id: String { item.guid }

    var fromKid: Bool { askers.contains(where: \.isKid) }
    var fromGrownUp: Bool { askers.contains { !$0.isKid && !$0.isYou } }
    var fromYou: Bool { askers.contains(where: \.isYou) }
}

/// Everybody's requests in one place, for the account owner: anything on any family
/// grown-up's watchlist that isn't on the server, plus kids' asks from the app's own inbox.
@Observable
@MainActor
final class FamilyRequestsModel {
    private(set) var requests: [FamilyRequest] = []
    private(set) var hidden: [FamilyRequest] = []
    private(set) var loaded = false
    private static let seenKey = "marquee.requests.seen"

    /// Requests from other people that came in since the list was last opened.
    var newCount: Int {
        // Before the list is first opened, only the last week counts as new.
        let seen = UserDefaults.standard.object(forKey: Self.seenKey) as? Date ?? Date().addingTimeInterval(-7 * 86_400)
        return requests.filter { request in
            (request.fromKid || request.fromGrownUp) && (request.newest ?? .distantPast) > seen
        }.count
    }

    func markSeen() {
        UserDefaults.standard.set(Date(), forKey: Self.seenKey)
        // Nudge the badge to redraw.
        requests = requests
    }

    func load(session: Session, app: AppModel, movieNight: MovieNightStore? = nil) async {
        let profilesTask = Task { await app.familyProfiles(current: session) }
        let serverTitles = await session.loadCatalog()
        let profiles = await profilesTask.value
        // Everything on the server counts as there, even titles hidden from someone.
        let owned = Set((session.catalog.isEmpty ? serverTitles : session.catalog).compactMap(\.guid))
        // Never compare against an empty list: that would turn everything into a request.
        guard !owned.isEmpty else { return }
        // Each profile's watchlist titles that aren't on the server, with when they were added.
        let lists = await withTaskGroup(of: (PlexHomeUser, [WishItem], [String: Date]).self) { group in
            for profile in profiles {
                group.addTask {
                    let discover = PlexDiscoverAPI(userToken: profile.token)
                    do {
                        var missing = try await discover.watchlist().filter { !owned.contains($0.guid) }
                        // Double-check with the server: the title list may be older than a new download.
                        let actuallyHere = await session.api.itemsOnServer(guids: missing.map(\.guid))
                        missing.removeAll { actuallyHere[$0.guid] != nil }
                        return (profile.user, missing, await discover.watchlistedDates(missing.map(\.ratingKey)))
                    } catch PlexError.badStatus(401) {
                        await app.forgetFamilyToken(for: profile.user)
                        return (profile.user, [], [:])
                    } catch {
                        return (profile.user, [], [:])
                    }
                }
            }
            var found: [(PlexHomeUser, [WishItem], [String: Date])] = []
            for await list in group { found.append(list) }
            return found
        }

        var byGuid: [String: FamilyRequest] = [:]
        func add(_ item: WishItem, asker: RequestAsker, at date: Date?) {
            guard !owned.contains(item.guid) else { return }
            var request = byGuid[item.guid] ?? FamilyRequest(item: item, askers: [], newest: nil)
            if !request.askers.contains(asker) { request.askers.append(asker) }
            if let date, date > (request.newest ?? .distantPast) { request.newest = date }
            byGuid[item.guid] = request
        }
        for (user, items, dates) in lists {
            let asker = RequestAsker(name: user.title, isKid: app.mode(for: user) == .kid, isYou: user.uuid == session.user.uuid)
            for item in items { add(item, asker: asker, at: dates[item.ratingKey]) }
        }
        // Movies on a Movie Night list, whoever added them. The space doesn't split, since only first names show.
        for (item, at) in movieNight?.missing ?? [] {
            add(item, asker: RequestAsker(name: "Movie\u{00A0}Night", isKid: false, isYou: false), at: at)
        }
        // Kids' asks, from the app's own request list (they never go on a Plex watchlist).
        for old in app.rules.pendingRequests {
            let item = WishItem(
                guid: old.guid, ratingKey: PlexDiscoverAPI.catalogKey(fromGuid: old.guid) ?? old.guid,
                type: old.isShow ? "show" : "movie", title: old.title, year: old.year,
                contentRating: old.contentRating, thumb: old.thumb
            )
            add(item, asker: RequestAsker(name: old.profileName, isKid: true, isYou: false), at: old.askedAt)
        }

        let hiddenGuids = app.rules.document.hiddenRequests
        let all = byGuid.values.sorted { ($0.newest ?? .distantPast) > ($1.newest ?? .distantPast) }
        requests = all.filter { hiddenGuids[$0.id] == nil }
        hidden = all.filter { hiddenGuids[$0.id] != nil }
        loaded = true
    }

    func hide(_ request: FamilyRequest, rules: RulesStore) {
        rules.hideRequest(guid: request.id)
        requests.removeAll { $0.id == request.id }
        hidden.insert(request, at: 0)
    }

    func unhide(_ request: FamilyRequest, rules: RulesStore) {
        rules.unhideRequest(guid: request.id)
        hidden.removeAll { $0.id == request.id }
        requests.append(request)
        requests.sort { ($0.newest ?? .distantPast) > ($1.newest ?? .distantPast) }
    }
}
