import Observation
import SwiftUI

/// The family's collections and this profile's own playlists.
@Observable
@MainActor
final class ListsModel {
    private(set) var collections: [PlexItem] = []
    /// The same collections, by where they belong on the Watch tab.
    private(set) var collectionsByKind: [WatchCategory: [PlexItem]] = [:]
    private(set) var playlists: [PlexItem] = []
    private(set) var loaded = false

    /// Kids only get collections with something they may watch right now, and none from another
    /// season. Their own playlists always show, even empty, so a new one is there to fill.
    func load(_ session: Session, season: Season? = Season.current()) async {
        let api = session.api
        async let playlistList = (try? await api.playlists()) ?? []
        let youtube = await session.youtubeSections()
        let sections = await session.videoSections() + youtube
        let youtubeKeys = Set(youtube.map(\.key))
        var found: [PlexItem] = []
        var kindOf: [String: WatchCategory] = [:]
        await withTaskGroup(of: (WatchCategory, [PlexItem]).self) { group in
            for section in sections {
                let kind: WatchCategory = youtubeKeys.contains(section.key) ? .youtube : (section.type == "movie" ? .movies : .shows)
                group.addTask { (kind, (try? await api.collections(section: section.key)) ?? []) }
            }
            for await (kind, list) in group {
                found += list
                for item in list { kindOf[item.ratingKey] = kind }
            }
        }
        found.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if session.isKid {
            await session.loadGuards()
            found = found.filter { !Season.belongsToAnotherSeason($0.title, current: season) }
            found = await keepWatchable(found, session: session)
        }
        collections = found
        collectionsByKind = Dictionary(grouping: found) { kindOf[$0.ratingKey] ?? .shows }
        let mine = await playlistList
        playlists = mine.filter { ($0.playlistType == nil || $0.playlistType == "video") && !YouTubeApprovals.isInternal($0) }
        loaded = true
    }

    /// Collections that still hold something this kid may see, checked eight at a time.
    private func keepWatchable(_ lists: [PlexItem], session: Session) async -> [PlexItem] {
        var keep = Set<String>()
        let api = session.api
        for start in stride(from: 0, to: lists.count, by: 8) {
            let batch = Array(lists[start..<min(start + 8, lists.count)])
            let contents = await withTaskGroup(of: (String, [PlexItem]).self) { group in
                for list in batch {
                    group.addTask { (list.ratingKey, await QueueBuilder.contents(of: list, api: api)) }
                }
                var all: [(String, [PlexItem])] = []
                for await pair in group { all.append(pair) }
                return all
            }
            for (key, items) in contents where !session.visible(items).isEmpty { keep.insert(key) }
        }
        return lists.filter { keep.contains($0.ratingKey) }
    }
}

/// Adding titles to this profile's playlists.
enum PlaylistEditor {
    /// Adds a title to an existing playlist. A show adds all its episodes.
    static func add(_ item: PlexItem, to playlist: PlexItem, session: Session) async -> Bool {
        do {
            try await session.api.addToPlaylist(playlist.ratingKey, ratingKey: item.ratingKey)
            return true
        } catch {
            return false
        }
    }

    /// "My Playlist 1", or the first number not taken. For kids, who never have to type a name.
    static func freshName(taken: [String]) -> String {
        let used = Set(taken.map { $0.lowercased() })
        return (1...).lazy.map { "My Playlist \($0)" }.first { !used.contains($0.lowercased()) }!
    }

    /// Makes a new playlist that starts with this title.
    static func create(named title: String, with item: PlexItem, session: Session) async -> Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        return ((try? await session.api.createPlaylist(title: name, with: item.ratingKey)) ?? nil) != nil
    }
}
