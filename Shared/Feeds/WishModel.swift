import Observation
import SwiftUI

struct WishRow: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let color: Color
    let items: [WishItem]
}

@Observable
@MainActor
final class WishModel {
    private(set) var rows: [WishRow] = []
    private(set) var loaded = false

    /// Where a row's titles come from in Plex's discovery catalog.
    enum Source: Hashable {
        case shelf(String)
        case category(String, String)
    }

    struct Plan {
        let id: String
        let title: String
        let symbol: String
        let color: Color
        let sources: [Source]
        /// "show" or "movie" to keep one kind, nil for both.
        var only: String?
        /// Animation lists mix in grown-up cartoons, so those rows keep only titles Plex tags for families.
        var kidsOnly = false
        var shuffled = false
        var christmasOnly = false
    }

    /// The rows, top to bottom. A title shows in the first row that has it, so every row is different.
    static let plans: [Plan] = [
        Plan(id: "new-family", title: "New for Families", symbol: "sparkles", color: .mint,
             sources: [.shelf("recently-released-family"), .category("family", "recently-released")]),
        Plan(id: "festive", title: "Holiday Favorites", symbol: "snowflake", color: .skyBlue,
             sources: [.shelf("festive-favorites")], christmasOnly: true),
        Plan(id: "shows", title: "Shows to Try", symbol: "tv.fill", color: .skyBlue,
             sources: [.category("animation", "top-watchlisted"), .category("family", "top-watchlisted"), .category("animation", "trending-animation"),
                       .category("family", "trending-family"), .category("animation", "random"), .category("family", "random")],
             only: "show", kidsOnly: true),
        Plan(id: "popular", title: "Popular Right Now", symbol: "flame.fill", color: .coral,
             sources: [.category("family", "trending-family"), .category("family", "top-watchlisted")]),
        Plan(id: "classics", title: "All-Time Favorites", symbol: "crown.fill", color: .sunshine,
             sources: [.category("family", "genre-popular")]),
        Plan(id: "cartoons", title: "Cartoons", symbol: "paintpalette.fill", color: .grape,
             sources: [.category("animation", "recently-released"), .category("animation", "top-watchlisted"),
                       .category("animation", "trending-animation"), .category("animation", "genre-popular")],
             kidsOnly: true),
        Plan(id: "movies", title: "Movie Night Ideas", symbol: "popcorn.fill", color: .coral,
             sources: [.category("family", "genre-popular"), .category("family", "top-watchlisted"), .category("family", "random")],
             only: "movie"),
        Plan(id: "surprise", title: "Surprise Me", symbol: "wand.and.stars", color: .mint,
             sources: [.category("family", "random"), .category("animation", "random")], kidsOnly: true, shuffled: true),
    ]

    func load(_ session: Session, season: Season? = Season.current()) async {
        let filter = await session.wishFilter()
        let discover = PlexDiscoverAPI(userToken: session.userToken)

        // Ask for every list once, side by side.
        let wanted = Set(Self.plans.flatMap(\.sources))
        var lists: [Source: [WishItem]] = [:]
        await withTaskGroup(of: (Source, [WishItem]).self) { group in
            for source in wanted {
                group.addTask {
                    switch source {
                    case .shelf(let name): return (source, (try? await discover.shelf(name)) ?? [])
                    case .category(let genre, let list): return (source, (try? await discover.category(genre, list)) ?? [])
                    }
                }
            }
            for await (source, items) in group { lists[source] = items }
        }

        // Kids only see wishes that fit their age, going by Common Sense like the titles at home.
        var records: [String: WishItem] = [:]
        if session.ageLimit != nil {
            records = await discover.fullRecords(for: lists.values.flatMap { $0 }.filter(filter.allows).map(\.ratingKey))
            for (source, items) in lists { lists[source] = session.oldEnough(for: items, records: records) }
        }

        // Everything in Plex's Family genre is for families by definition. Animation is mixed
        // (it includes grown-up cartoons), so those titles get their real genre tags looked up.
        var needGenres: [String] = []
        for (source, items) in lists {
            guard case .category(let genre, _) = source else { continue }
            if genre == "family" {
                lists[source] = items.map { item in
                    var copy = item
                    if !copy.isForKids { copy.genres.append("Family") }
                    return copy
                }
            } else {
                needGenres += items.filter { filter.allows($0) && $0.genres.isEmpty }.map(\.ratingKey)
            }
        }
        if !needGenres.isEmpty {
            if session.ageLimit == nil { records = await discover.fullRecords(for: needGenres) }
            let genres = records.mapValues(\.genres)
            for (source, items) in lists {
                lists[source] = items.map { item in
                    var copy = item
                    if copy.genres.isEmpty, let known = genres[item.ratingKey] { copy.genres = known }
                    return copy
                }
            }
        }
        rows = Self.build(plans: Self.plans, lists: lists, allows: filter.allows, isChristmas: season?.title == "Christmas")
        loaded = true
    }

    /// Turns the fetched lists into rows: filtered for this kid, no title twice, thin rows dropped.
    nonisolated static func build(
        plans: [Plan], lists: [Source: [WishItem]], allows: (WishItem) -> Bool, isChristmas: Bool
    ) -> [WishRow] {
        var used: Set<String> = []
        var built: [WishRow] = []
        for plan in plans {
            if plan.christmasOnly && !isChristmas { continue }
            var items: [WishItem] = []
            for item in plan.sources.flatMap({ lists[$0] ?? [] }) {
                guard allows(item), !used.contains(item.guid) else { continue }
                if let only = plan.only, item.type != only { continue }
                if plan.kidsOnly && !item.isForKids { continue }
                used.insert(item.guid)
                items.append(item)
            }
            if plan.shuffled { items.shuffle() }
            // A row with one or two posters looks broken, so those titles go back in the pool.
            guard items.count >= 3 else {
                items.forEach { used.remove($0.guid) }
                continue
            }
            built.append(WishRow(id: plan.id, title: plan.title, symbol: plan.symbol, color: plan.color, items: Array(items.prefix(30))))
        }
        return built
    }
}
