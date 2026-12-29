import Foundation

/// "More to watch" for the player: other things of the same kind as what is playing.
enum Suggestions {
    enum Kind { case episode, video, movie }

    static func kind(of item: PlexItem, youtubeSectionKeys: Set<String>) -> Kind {
        if item.isEpisode { return .episode }
        if let section = item.librarySectionID, youtubeSectionKeys.contains(String(section)) { return .video }
        return .movie
    }

    @MainActor
    static func load(for item: PlexItem, session: Session) async -> [PlexItem] {
        let api = session.api
        await session.loadGuards()
        let youtube = await session.youtubeSections()
        _ = await session.loadCatalog()
        switch kind(of: item, youtubeSectionKeys: Set(youtube.map(\.key))) {
        case .episode:
            // Shows they are already in the middle of come first, then other shows that fit their taste.
            let continuing = ((try? await api.continueWatching()) ?? []).filter(\.isEpisode)
            var others: [PlexItem] = []
            for section in await session.videoSections() where section.type == "show" {
                others += (try? await api.items(section: section.key, type: 4, sort: "random", size: 200)) ?? []
            }
            let ranked = session.visible(others).map { ($0, session.fit($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
            return arrange(session.visible(continuing) + ranked, current: item)
        case .video:
            // Any trusted channel, with the channels they watch most coming up more often.
            var videos: [PlexItem] = []
            for section in youtube {
                videos += (try? await api.items(section: section.key, type: 1, sort: "random", size: 200)) ?? []
            }
            session.noteVideos(videos)
            let visible = session.visible(videos)
            var watchedPerChannel: [String: Int] = [:]
            for video in visible where TasteProfile.timesWatched(video) > 0 || video.progress != nil {
                watchedPerChannel[video.studio ?? "", default: 0] += 1
            }
            // Weighted shuffle: a favorite channel shows up more, but never all in a block.
            let mixed = visible
                .map { video -> (PlexItem, Double) in
                    let weight = 1 + Double(watchedPerChannel[video.studio ?? ""] ?? 0)
                    return (video, pow(Double.random(in: 0.0001...1), 1 / weight))
                }
                .sorted { $0.1 > $1.1 }
                .map(\.0)
            return arrange(mixed, current: item)
        case .movie:
            var movies: [PlexItem] = []
            for section in await session.videoSections() where section.type == "movie" {
                movies += (try? await api.items(section: section.key, type: 1, sort: "random", size: 120)) ?? []
            }
            let ranked = session.visible(movies).map { ($0, session.fit($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
            return arrange(ranked, current: item)
        }
    }

    /// Drops what is playing (and, for an episode, the rest of its show), keeps one episode
    /// per show, and puts things not watched yet first. Order within each group is kept.
    static func arrange(_ items: [PlexItem], current: PlexItem, limit: Int = 24) -> [PlexItem] {
        var seen: Set<String> = [current.ratingKey]
        if let show = current.grandparentRatingKey { seen.insert(show) }
        var kept: [PlexItem] = []
        for item in items {
            // An episode stands for its show, so each show appears once.
            let identity = item.grandparentRatingKey ?? item.ratingKey
            guard !seen.contains(item.ratingKey), seen.insert(identity).inserted else { continue }
            seen.insert(item.ratingKey)
            kept.append(item)
        }
        let fresh = kept.filter { !$0.isWatched }
        let watched = kept.filter(\.isWatched)
        return Array((fresh + watched).prefix(limit))
    }
}
