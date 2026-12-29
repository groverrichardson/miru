import Observation
import SwiftUI

struct HomeRow: Identifiable {
    enum Style { case wide, poster, video }
    let id: String
    let title: String
    let symbol: String
    let color: Color
    let style: Style
    let items: [PlexItem]
    /// The collection or playlist this row shows, so it can be played or shuffled whole.
    var list: PlexItem? = nil
}

@Observable
@MainActor
final class HomeModel {
    private(set) var keepWatching: [PlexItem] = []
    private(set) var rows: [HomeRow] = []
    /// Titles the kid asked for that just arrived. They lead the banner.
    private(set) var wishes: [PlexItem] = []
    private(set) var loaded = false
    private(set) var loadedAt = Date.distantPast

    /// Rows go stale when the app sits open for days on a kid's iPad.
    var isStale: Bool { Date().timeIntervalSince(loadedAt) > 30 * 60 }

    /// Fetches every row side by side. On the first load rows appear as each one arrives;
    /// on a refresh the old rows stay up until the new set is complete.
    func load(_ session: Session, season: Season? = Season.current()) async {
        let api = session.api
        let firstLoad = !loaded
        await session.loadGuards()
        async let sectionList = session.videoSections()
        async let youtubeList = session.youtubeSections()
        let continuing = Task { (try? await api.continueWatching()) ?? [] }
        let wishTask = Task { await WishCameTrue.items(for: session) }
        let sections = await sectionList
        let youtube = await youtubeList
        let movieSections = sections.filter { $0.type == "movie" }
        let showSections = sections.filter { $0.type == "show" }

        var slots: [Int: HomeRow] = [:]
        func place(_ order: Int, _ row: HomeRow?) {
            guard let row else { return }
            slots[order] = row
            if firstLoad { rows = slots.keys.sorted().compactMap { slots[$0] } }
        }

        await withTaskGroup(of: (Int, HomeRow?).self) { group in
            func add(_ order: Int, id: String, title: String, symbol: String, color: Color, style: HomeRow.Style?,
                     shuffled: Bool = false, list: PlexItem? = nil, _ fetch: @escaping @Sendable () async -> [PlexItem]) {
                group.addTask {
                    var items = await fetch()
                    if shuffled { items.shuffle() }
                    guard !items.isEmpty else { return (order, nil) }
                    return (order, HomeRow(id: id, title: title, symbol: symbol, color: color, style: style ?? Self.style(for: items),
                                           items: items, list: list))
                }
            }

            add(200, id: "new-videos", title: "New Videos", symbol: "play.rectangle.fill", color: .grape, style: .video) {
                // A channel's videos arrive all at once, so the channels take turns.
                let newest = await Self.gather(youtube) { try await api.items(section: $0.key, type: 1, sort: "addedAt:desc", size: 200) }
                return Array(VideoTopics.mixed(newest).prefix(20))
            }
            add(201, id: "new-movies", title: "New Movies", symbol: "sparkles", color: .coral, style: .poster) {
                await Self.gather(movieSections) { try await api.items(section: $0.key, type: 1, sort: "addedAt:desc", size: 24) }
            }
            add(202, id: "new-shows", title: "New Shows", symbol: "star.fill", color: .skyBlue, style: .poster) {
                await Self.gather(showSections) { try await api.items(section: $0.key, type: 2, sort: "addedAt:desc", size: 24) }
            }
            // Tailored to this kid's own watch history, in place of a random mix.
            add(150, id: "for-you", title: "Picked for You", symbol: "heart.fill", color: .coral, style: .poster) {
                await session.picksForYou()
            }
            group.addTask {
                guard let because = await session.becauseYouWatched() else { return (203, nil) }
                return (203, HomeRow(id: "because", title: "Because You Watched \(because.seed.title)", symbol: "hand.thumbsup.fill",
                                     color: .sunshine, style: .poster, items: because.items))
            }

            // The family's collections: this time of year first, other seasons held back.
            let collections = await Self.gather(sections) { try await api.collections(section: $0.key) }
            let colors: [Color] = [.sunshine, .mint, .skyBlue, .coral, .grape]
            for (index, collection) in collections.enumerated() {
                let key = collection.ratingKey
                if let season, season.matches(collectionTitle: collection.title) {
                    add(100 + index, id: "season-\(key)", title: collection.shortTitle, symbol: season.symbol, color: .mint, style: nil, shuffled: true,
                        list: collection) {
                        (try? await api.collectionItems(ratingKey: key)) ?? []
                    }
                } else if !Season.belongsToAnotherSeason(collection.title, current: season) {
                    add(300 + index, id: "collection-\(key)", title: collection.shortTitle, symbol: "square.stack.fill",
                        color: colors[index % colors.count], style: nil, list: collection) {
                        (try? await api.collectionItems(ratingKey: key)) ?? []
                    }
                }
            }

            // The kid's own playlists, right after the seasonal rows. Their episodes play from the row.
            if session.isKid {
                let playlists = ((try? await api.playlists()) ?? []).filter { ($0.playlistType == nil || $0.playlistType == "video") && !YouTubeApprovals.isInternal($0) }
                for (index, playlist) in playlists.enumerated() {
                    let key = playlist.ratingKey
                    add(120 + index, id: "playlist-\(key)", title: playlist.shortTitle, symbol: "music.note.list", color: .bubblegum,
                        style: nil, list: playlist) {
                        ((try? await api.playlistItems(ratingKey: key)) ?? []).uniqued()
                    }
                }
            }

            keepWatching = session.visible(await continuing.value)
            for await (order, row) in group {
                guard let row else { continue }
                if row.id == "new-videos" { session.noteVideos(row.items) }
                let visible = session.visible(row.items)
                place(order, visible.isEmpty ? nil : HomeRow(id: row.id, title: row.title, symbol: row.symbol, color: row.color, style: row.style,
                                                             items: visible, list: row.list))
            }
        }

        rows = slots.keys.sorted().compactMap { slots[$0] }
        wishes = await wishTask.value
        loaded = true
        loadedAt = Date()
    }

    func refreshKeepWatching(_ session: Session) async {
        keepWatching = session.visible((try? await session.api.continueWatching()) ?? [])
    }

    /// A collection of single episodes shows each episode's own picture and plays on tap.
    nonisolated private static func style(for items: [PlexItem]) -> HomeRow.Style {
        items.contains { $0.isEpisode } ? .wide : .poster
    }

    nonisolated private static func gather(
        _ sections: [PlexSection],
        _ fetch: @escaping @Sendable (PlexSection) async throws -> [PlexItem]
    ) async -> [PlexItem] {
        var all: [PlexItem] = []
        for section in sections { all += (try? await fetch(section)) ?? [] }
        return all
    }
}

extension HomeModel {
    /// What the banner shows: new movies and new shows with good picture art, taken in turn,
    /// ones they haven't seen first. Everything here already passed the kid's rules.
    var featured: [PlexItem] {
        let movies = rows.first { $0.id == "new-movies" }?.items ?? []
        let shows = rows.first { $0.id == "new-shows" }?.items ?? []
        var mixed: [PlexItem] = []
        for index in 0..<max(movies.count, shows.count) {
            if index < movies.count { mixed.append(movies[index]) }
            if index < shows.count { mixed.append(shows[index]) }
        }
        let withArt = mixed.filter { $0.art != nil }
        return WishCameTrue.lead(wishes, before: withArt.filter { !$0.isWatched } + withArt.filter(\.isWatched))
    }
}
