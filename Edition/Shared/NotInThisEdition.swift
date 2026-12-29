import SwiftUI

// What the shared code asks about and this edition doesn't have: movie night and videos from outside. Every
// answer is "none", and none of it shows anywhere.

@Observable
@MainActor
final class MovieNightStore {
    let changes = 0
    let missing: [(item: WishItem, at: Date?)] = []
    func load(_ app: AppModel, _ session: Session) async {}
}

enum MovieNightRules { static let watchedMoviesLeave = false }

extension View {
    func movieNight(_ store: MovieNightStore, app: AppModel, session: Session) -> some View { environment(store) }
}

enum YouTubeApprovals {
    static func isInternal(_ list: PlexItem) -> Bool { false }
}

enum VideoTopics {
    static func rows(from videos: [PlexItem]) -> [ChannelRow] { [] }
    static func mixed(_ videos: [PlexItem]) -> [PlexItem] { videos }
}

enum Preroll {
    /// A library that only holds clips for before a movie isn't something to browse.
    static func isPrerollLibrary(_ section: PlexSection) -> Bool {
        let name = section.title.lowercased()
        return name.contains("pre-roll") || name.contains("preroll")
    }
}


struct StorySeed {
    let shows: [PodcastShow]
    static let all: [StorySeed] = []
}

extension HubStore {
    func plantStoryLists(_ seeds: [StorySeed]) {}
}


#if os(tvOS)
/// The show before a movie. There's never one here, so a movie always starts right away.
@MainActor
final class MovieNight {
    static let shared = MovieNight()
    struct Show { let item: PlexItem; let url: URL }
    func show(_ app: AppModel) async -> Show? { nil }
}

extension Preroll {
    static func applies(to item: PlexItem, resumeAt seconds: Double, isYouTube: Bool) -> Bool { false }
}

@MainActor
@Observable
final class SkipButton {
    let shown = false
    func playing() {}
    func show() {}
    func clicked() -> Bool { false }
}

#endif
