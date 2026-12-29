import Observation
import SwiftUI

/// What to play, plus what comes after it.
struct PlayRequest: Identifiable {
    let id = UUID()
    let item: PlexItem
    var upNext: [PlexItem] = []
    /// Start exactly here: 0 for "Start from the beginning", or the spot a break closed the app at.
    var startAt: Double?
}

/// Makes a change that opens or closes a full screen without the slide.
@MainActor
func withoutSliding(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
}

/// Shared by every screen inside a profile: starts playback and tells screens to refresh after.
@Observable
@MainActor
final class Router {
    var path = NavigationPath()
    var playing: PlayRequest? {
        get { playingNow }
        // Opens and closes in place. Sliding up would carry the loading icon along with it.
        set { withoutSliding { playingNow = newValue } }
    }
    private var playingNow: PlayRequest?
    var showVoice = false
    /// Bumped when playback ends so "keep watching" refreshes.
    var refreshTick = 0
    /// Bumped when a grown-up marks something watched or unwatched, so rows and walls reload.
    var marksTick = 0
    /// A collection or playlist is being lined up to play.
    var preparing = false
    /// The title being added to a playlist, while the playlist picker is open.
    var addingToPlaylist: PlexItem?
    /// Bumped when a playlist changes, so the lists and home rows reload.
    var listsTick = 0

    /// Plays a collection or playlist in order, or shuffled.
    func play(list: PlexItem, shuffle: Bool, session: Session) {
        Speaker.shared.stop()
        preparing = true
        Task {
            let queue = await QueueBuilder.build(from: list, shuffle: shuffle, session: session)
            preparing = false
            guard let first = queue.first else { return }
            playing = PlayRequest(item: first, upNext: Array(queue.dropFirst()))
        }
    }

    /// Plays every episode of a show in a random order.
    func shuffle(show: PlexItem, session: Session) {
        Speaker.shared.stop()
        preparing = true
        Task {
            let queue = await QueueBuilder.build(from: [show], shuffle: true, session: session)
            preparing = false
            guard let first = queue.first else { return }
            playing = PlayRequest(item: first, upNext: Array(queue.dropFirst()))
        }
    }

    /// Plays a YouTube video. When the parent allows it, the player lines up more videos
    /// from any trusted channel behind it.
    func playVideo(_ item: PlexItem, session: Session) {
        Speaker.shared.stop()
        playing = PlayRequest(item: item)
    }

    func play(_ item: PlexItem, session: Session, startOver: Bool = false) {
        Speaker.shared.stop()
        if item.isEpisode, let show = item.grandparentRatingKey {
            Task {
                let episodes = session.visible((try? await session.api.episodes(showRatingKey: show)) ?? [])
                let after = episodes.drop { $0.ratingKey != item.ratingKey }.dropFirst()
                playing = PlayRequest(item: item, upNext: Array(after), startAt: startOver ? 0 : nil)
            }
        } else {
            playing = PlayRequest(item: item, startAt: startOver ? 0 : nil)
        }
    }
}

enum ShellTab: String, CaseIterable, Identifiable {
    case today, home, watch, listen, wishes
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .today: return "checklist"
        case .home: return "house.fill"
        case .watch: return "play.tv.fill"
        case .listen: return "headphones"
        case .wishes: return "star.fill"
        }
    }

    var label: String {
        switch self {
        case .today: return "Today"
        case .home: return "Home"
        case .watch: return "Watch"
        case .listen: return "Listen"
        case .wishes: return "Wish List"
        }
    }

    var color: Color {
        switch self {
        case .today: return .bubblegum
        case .home: return .sunshine
        case .watch: return .coral
        case .listen: return .skyBlue
        case .wishes: return .mint
        }
    }
}

/// The parts of the Watch tab.
enum WatchCategory: String, CaseIterable, Identifiable {
    case shows, movies, youtube, playlists
    /// The ones this edition has.
    static let shown = allCases.filter { !(Edition.isPublic && $0 == .youtube) }
    var id: String { rawValue }

    var label: String {
        switch self {
        case .shows: return "TV Shows"
        case .movies: return "Movies"
        case .youtube: return "YouTube"
        case .playlists: return "Playlists"
        }
    }

    var symbol: String {
        switch self {
        case .shows: return "tv.fill"
        case .movies: return "popcorn.fill"
        case .youtube: return "play.rectangle.fill"
        case .playlists: return "music.note.list"
        }
    }

    var color: Color {
        switch self {
        case .shows: return .skyBlue
        case .movies: return .coral
        case .youtube: return .grape
        case .playlists: return .bubblegum
        }
    }
}
