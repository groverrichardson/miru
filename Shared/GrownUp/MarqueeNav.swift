import Observation
import SwiftUI

/// Somewhere a grown-up can go from a poster or a button.
enum MarqueeLink: Hashable {
    /// A movie, show, season or episode on the server.
    case server(PlexItem)
    /// A title that is only in Plex's catalog (on the watchlist or in search), not on the server.
    case catalog(WishItem)
    /// A collection or playlist and what it holds.
    case list(PlexItem)
    /// Every item on one home shelf.
    case shelf(title: String, key: String)
}

/// What to play and what comes after it.
struct MarqueePlayRequest: Identifiable {
    let id = UUID()
    var item: PlexItem?
    var upNext: [PlexItem] = []
    var startOver = false
    /// The second this one item starts at, ahead of starting over or resuming.
    var startAt: Double?
    #if os(iOS)
    /// A downloaded copy to play instead of streaming.
    var download: DownloadRecord?
    #endif
    /// A trailer or extra: plays from the start and leaves no watch history.
    var extraURL: URL?
    var extraTitle: String?
}

/// Shared by every grown-up screen: starts playback, opens settings.
@Observable
@MainActor
final class MarqueeNav {
    var playing: MarqueePlayRequest? {
        get { playingNow }
        // Opens and closes in place. Sliding up would carry the loading icon along with it.
        set { withoutSliding { playingNow = newValue } }
    }
    private var playingNow: MarqueePlayRequest?
    #if os(tvOS)
    /// A movie from the kids' Movie Night list that waits for the movie night show to play first.
    var afterShow: MarqueePlayRequest?
    #endif
    /// The live channel being watched.
    var watching: LiveChannel? {
        get { watchingNow }
        // Opens and closes in place. Sliding up would carry the loading icon along with it.
        set { withoutSliding { watchingNow = newValue } }
    }
    private var watchingNow: LiveChannel?
    var showSettings = false
    /// The kids' schedule hub (phone and iPad only).
    var showHub = false
    var showLockSetup = false
    /// The kids' YouTube approvals (phone and iPad only).
    var showYouTube = false
    /// Bumped when playback ends so Continue Watching and progress bars refresh.
    var refreshTick = 0
    /// A collection or playlist is being lined up to play.
    var preparing = false
    /// The title being added to a playlist, while the playlist picker is open.
    var addingToPlaylist: PlexItem?
    /// The movie or show being added to a collection, while the collection picker is open.
    var addingToCollection: PlexItem?
    /// Bumped when a playlist changes, so the lists reload.
    var listsTick = 0

    /// Plays a collection or playlist in order, or shuffled.
    func play(list: PlexItem, shuffle: Bool, session: Session) {
        start { await QueueBuilder.build(from: list, shuffle: shuffle, session: session) }
    }

    /// Plays every episode of a show (or season) in a random order.
    func shuffle(_ item: PlexItem, session: Session) {
        start { await QueueBuilder.build(from: [item], shuffle: true, session: session) }
    }

    /// Plays a line of titles, starting with the first.
    func play(queue: [PlexItem], session: Session) {
        start { queue }
    }

    private func start(_ build: @escaping @MainActor () async -> [PlexItem]) {
        preparing = true
        Task {
            let queue = await build()
            preparing = false
            guard let first = queue.first else { return }
            for key in [first.ratingKey, first.parentRatingKey, first.grandparentRatingKey].compactMap({ $0 }) { watchedOverride[key] = nil }
            let rest = Array(queue.dropFirst())
            #if os(iOS)
            if let saved = DownloadCenter.shared.finished(first.ratingKey) {
                playing = MarqueePlayRequest(item: first, upNext: rest, download: saved)
                return
            }
            #endif
            playing = MarqueePlayRequest(item: first, upNext: rest)
        }
    }

    // MARK: Watched and unwatched

    /// Marks made in this session, so a poster changes the moment you mark it.
    private(set) var watchedOverride: [String: Bool] = [:]
    /// Bumped when something is marked, for screens that should re-read the server.
    private(set) var markTick = 0
    /// The title last marked, plus its season and show.
    private(set) var lastMarked: [String] = []

    func isWatched(_ item: PlexItem) -> Bool { watchedOverride[item.ratingKey] ?? item.isWatched }

    /// Started but not finished (or a show with some episodes seen).
    func isPartlyWatched(_ item: PlexItem) -> Bool {
        guard watchedOverride[item.ratingKey] == nil else { return false }
        if item.isShow || item.type == "season" { return (item.viewedLeafCount ?? 0) > 0 && !item.isWatched }
        return item.progress != nil
    }

    func progress(of item: PlexItem) -> Double? {
        watchedOverride[item.ratingKey] == nil ? item.progress : nil
    }

    func setWatched(_ item: PlexItem, _ watched: Bool, session: Session) async {
        await setWatched(key: item.ratingKey, parents: [item.parentRatingKey, item.grandparentRatingKey].compactMap { $0 },
                         holdsEpisodes: item.isShow || item.type == "season", watched: watched, session: session)
    }

    /// `holdsEpisodes` is for a show or season, where the mark covers everything inside.
    func setWatched(key: String, parents: [String], holdsEpisodes: Bool, watched: Bool, session: Session) async {
        // Earlier marks on its episodes no longer hold once the whole show or season is marked.
        if holdsEpisodes { watchedOverride.removeAll() }
        watchedOverride[key] = watched
        for parent in parents { watchedOverride[parent] = nil }
        if watched { await session.api.markWatched(ratingKey: key) } else { await session.api.markUnwatched(ratingKey: key) }
        lastMarked = [key] + parents
        markTick += 1
    }

    func play(_ item: PlexItem, session: Session, startOver: Bool = false, fromKidsMovieNight: Bool = false) {
        // Playing it changes its watch state, so an earlier mark no longer describes it.
        for key in [item.ratingKey, item.parentRatingKey, item.grandparentRatingKey].compactMap({ $0 }) { watchedOverride[key] = nil }
        #if os(iOS)
        // A downloaded copy plays even when the server is slow or out of reach.
        if let saved = DownloadCenter.shared.finished(item.ratingKey) {
            playing = MarqueePlayRequest(item: item, startOver: startOver, download: saved)
            return
        }
        #endif
        if item.isEpisode, let show = item.grandparentRatingKey {
            Task {
                let episodes = session.visible((try? await session.api.episodes(showRatingKey: show)) ?? [])
                let after = episodes.drop { $0.ratingKey != item.ratingKey }.dropFirst()
                playing = MarqueePlayRequest(item: item, upNext: Array(after), startOver: startOver)
            }
        } else {
            let request = MarqueePlayRequest(item: item, startOver: startOver)
            playing = request
        }
    }

    func playExtra(_ extra: PlexItem, session: Session) {
        guard let path = extra.media.first?.parts.first?.key, let url = session.api.mediaURL(path: path) else { return }
        playing = MarqueePlayRequest(extraURL: url, extraTitle: extra.title)
    }

    #if os(iOS)
    func playDownload(_ record: DownloadRecord) {
        playing = MarqueePlayRequest(download: record)
    }
    #endif
}

enum MarqueeTab: Hashable { case home, live, library, watchlist, search }
