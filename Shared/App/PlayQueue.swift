import Foundation

/// Turns a collection, playlist or pile of titles into a line of things to play.
enum QueueBuilder {
    /// Everything a collection or playlist holds, as the server lists it.
    static func contents(of list: PlexItem, api: PlexServerAPI) async -> [PlexItem] {
        if list.isPlaylist { return (try? await api.playlistItems(ratingKey: list.ratingKey)) ?? [] }
        return (try? await api.collectionItems(ratingKey: list.ratingKey)) ?? []
    }

    /// Shows and seasons become their episodes, in order. Movies, episodes and videos stay as they are.
    /// Shows are fetched eight at a time.
    static func playable(_ items: [PlexItem], api: PlexServerAPI) async -> [PlexItem] {
        var expanded: [Int: [PlexItem]] = [:]
        let needsFetch = items.indices.filter { !items[$0].isPlayable && (items[$0].isShow || items[$0].type == "season") }
        for start in stride(from: 0, to: needsFetch.count, by: 8) {
            await withTaskGroup(of: (Int, [PlexItem]).self) { group in
                for index in needsFetch[start..<min(start + 8, needsFetch.count)] {
                    let item = items[index]
                    group.addTask {
                        let episodes = item.isShow
                            ? (try? await api.episodes(showRatingKey: item.ratingKey)) ?? []
                            : (try? await api.children(ratingKey: item.ratingKey)) ?? []
                        return (index, episodes)
                    }
                }
                for await (index, episodes) in group { expanded[index] = episodes }
            }
        }
        var result: [PlexItem] = []
        for (index, item) in items.enumerated() {
            if let episodes = expanded[index] {
                result += episodes.filter(\.isPlayable)
            } else if item.isPlayable {
                result.append(item)
            }
        }
        return result
    }

    /// What to play for a collection or playlist: every playable title this profile may see,
    /// each once, shuffled when asked.
    @MainActor
    static func build(from list: PlexItem, shuffle: Bool, session: Session) async -> [PlexItem] {
        await build(from: await contents(of: list, api: session.api), shuffle: shuffle, session: session)
    }

    @MainActor
    static func build(from items: [PlexItem], shuffle: Bool, session: Session) async -> [PlexItem] {
        if session.isKid { await session.loadGuards() }
        let playable = session.visible(await playable(session.visible(items), api: session.api)).uniqued()
        return shuffle ? playable.shuffled() : playable
    }
}

/// Editing what's up next. The queue holds each title once.
extension Array where Element == PlexItem {
    func uniqued() -> [PlexItem] {
        var seen = Set<String>()
        return filter { seen.insert($0.ratingKey).inserted }
    }

    /// Jumping ahead to a title skips everything before it. Returns the title to play now.
    mutating func jump(to item: PlexItem) -> PlexItem? {
        guard let index = firstIndex(where: { $0.ratingKey == item.ratingKey }) else { return nil }
        let picked = self[index]
        removeSubrange(0...index)
        return picked
    }

    /// Puts a title at the front, moving it there if it was already further back.
    mutating func playNext(_ item: PlexItem) {
        removeAll { $0.ratingKey == item.ratingKey }
        insert(item, at: 0)
    }

    /// Adds a title at the end, unless it's already waiting.
    mutating func addToQueue(_ item: PlexItem) {
        guard !contains(where: { $0.ratingKey == item.ratingKey }) else { return }
        append(item)
    }

    /// Puts several at the front, in their order, moving any that were already waiting.
    mutating func playNext(contentsOf items: [PlexItem]) {
        let adding = items.uniqued()
        let keys = Set(adding.map(\.ratingKey))
        self = adding + filter { !keys.contains($0.ratingKey) }
    }

    /// Adds several at the end, leaving out any already waiting.
    mutating func addToQueue(contentsOf items: [PlexItem]) {
        let waiting = Set(map(\.ratingKey))
        append(contentsOf: items.uniqued().filter { !waiting.contains($0.ratingKey) })
    }
}
