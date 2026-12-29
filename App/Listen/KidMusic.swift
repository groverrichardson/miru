import MediaPlayer
import MusicKit
import Observation
import SwiftUI

/// A song in the Music app on this device.
struct LibrarySong: Identifiable, Hashable {
    /// What Apple Music plays when it's tapped. Pretend songs in tests have nothing to play.
    enum Playable: Hashable {
        case song(Song)
        case entry(Playlist.Entry)
        /// Saved inside Miru. It needs a fresh copy from Apple before it can play.
        case saved(SavedSong)
        case pretend
    }

    enum Rating { case explicit, clean, unknown }

    let id: String
    let title: String
    let artist: String
    var album: String?
    var rating: Rating = .unknown
    var artwork: Artwork?
    /// For songs saved in Miru, which only kept their picture's address.
    var artworkURL: String?
    var duration: TimeInterval?
    var playable: Playable = .pretend

    var saved: SavedSong? { if case .saved(let song) = playable { return song } else { return nil } }
}

extension LibrarySong {
    /// A song from Apple Music's own picks or a search.
    init(catalog song: Song) {
        self.init(id: song.id.rawValue, title: song.title, artist: song.artistName, album: song.albumTitle, rating: Self.rating(song.contentRating),
                  artwork: song.artwork, duration: song.duration, playable: .song(song))
    }

    init(saved song: SavedSong) {
        self.init(id: song.id, title: song.title, artist: song.artist, artworkURL: song.artwork, playable: .saved(song))
    }

    static func rating(_ rating: ContentRating?) -> Rating {
        switch rating {
        case .explicit: return .explicit
        case .clean: return .clean
        default: return .unknown
        }
    }
}

/// A playlist in the Music app on this device, made there or shared by someone else.
struct LibraryPlaylist: Identifiable, Hashable {
    let id: String
    let name: String
    var artwork: Artwork?
}

/// Where a kid's music comes from: the Music app on a real device, a pretend one in tests.
@MainActor
protocol MusicLibrarySource {
    func access() async -> AppleMusic.Access
    func playlists() async throws -> [LibraryPlaylist]
    func songs() async throws -> [LibrarySong]
    /// In the playlist's own order. nil when the playlist isn't in the library anymore.
    func songs(inPlaylist id: String) async throws -> [LibrarySong]?
    /// Fires when something in the library changes while Miru is open.
    func changes() -> AsyncStream<Void>
}

/// A kid's own Apple Music library, the same as the Music app on their iPad.
/// Nothing is saved in Miru: it reads the library again every time, so it can't go stale.
/// Explicit songs, and names the kids never see, are taken out here, before anything can show or play them.
@Observable
@MainActor
final class KidMusic {
    /// Tests put a pretend one here.
    static var shared = KidMusic(source: DeviceMusicLibrary())

    enum State: Equatable {
        case loading, ready
        /// Apple Music didn't answer.
        case failed
    }

    enum Songs: Equatable {
        case found([LibrarySong])
        case gone
        case failed
    }

    private(set) var access: AppleMusic.Access?
    private(set) var state: State = .loading
    private(set) var playlists: [LibraryPlaylist] = []
    private(set) var songs: [LibrarySong] = []
    /// Goes up with every fresh read, so pictures made from songs are looked at again too.
    private(set) var reads = 0

    @ObservationIgnored private let source: MusicLibrarySource
    @ObservationIgnored private var latest = 0

    init(source: MusicLibrarySource) { self.source = source }

    /// The music follows the device's Apple Account. A device the Kids' Hub knows is a parent's or
    /// the other kid's never shows its library as this kid's. One nobody set up does, because a
    /// kid's own iPad may not have been joined yet.
    static func isTheirs(kid: String, device: HubRole) -> Bool {
        switch device {
        case .kid(let owner): return owner == kid
        case .parent: return false
        case .shared: return true
        }
    }

    static func elsewhere(_ name: String) -> String { "\(name)’s music is on \(name)’s iPad." }

    var isEmpty: Bool { playlists.isEmpty && songs.isEmpty }

    func refresh() async {
        latest += 1
        let mine = latest
        let access = await source.access()
        guard mine == latest else { return }
        self.access = access
        guard access == .ready else {
            playlists = []
            songs = []
            state = .loading
            return
        }
        do {
            let lists = try await source.playlists().filter { !NeverForKids.blocks($0.name) }
            // Playlists show right away. All their songs can take a while longer.
            if mine == latest { playlists = lists }
            let all = try await source.songs()
            // A newer read started meanwhile. Its answer is the one to show.
            guard mine == latest else { return }
            playlists = lists
            songs = Self.clean(all)
            state = .ready
            reads += 1
        } catch {
            guard mine == latest, !Task.isCancelled else { return }
            // Keep what was read a moment ago. With nothing read yet, say so.
            if state != .ready { state = .failed }
        }
    }

    func songs(inPlaylist id: String) async -> Songs {
        do {
            guard let songs = try await source.songs(inPlaylist: id) else { return .gone }
            return .found(Self.clean(songs))
        } catch {
            return .failed
        }
    }

    func changes() -> AsyncStream<Void> { source.changes() }

    static func clean(_ songs: [LibrarySong]) -> [LibrarySong] {
        songs.filter { $0.rating != .explicit && !NeverForKids.blocks($0.title, $0.artist, $0.album) }
    }
}

/// The Music app's library on this device.
@MainActor
struct DeviceMusicLibrary: MusicLibrarySource {
    func access() async -> AppleMusic.Access {
        switch MusicAuthorization.currentStatus {
        case .notDetermined: return .notAsked
        case .authorized:
            // With no internet the question can't be answered. The library is on the iPad, so show it.
            guard let subscription = try? await MusicSubscription.current else { return .ready }
            return subscription.canPlayCatalogContent ? .ready : .noSubscription
        default: return .refused
        }
    }

    func playlists() async throws -> [LibraryPlaylist] {
        var request = MusicLibraryRequest<Playlist>()
        request.sort(by: \.name, ascending: true)
        return try await Self.all(request.response().items).map {
            LibraryPlaylist(id: $0.id.rawValue, name: $0.name, artwork: $0.artwork)
        }
    }

    func songs() async throws -> [LibrarySong] {
        var request = MusicLibraryRequest<Song>()
        request.sort(by: \.title, ascending: true)
        let songs = try await Self.all(request.response().items).map {
            LibrarySong(catalog: $0)
        }
        return await Self.settleRatings(songs)
    }

    func songs(inPlaylist id: String) async throws -> [LibrarySong]? {
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.id, equalTo: MusicItemID(id))
        guard let playlist = try await request.response().items.first else { return nil }
        guard let first = try await playlist.with([.entries], preferredSource: .library).entries else { return [] }
        let songs = try await Self.all(first).enumerated().compactMap { offset, entry -> LibrarySong? in
            // Songs only, no music videos.
            if case .musicVideo = entry.item { return nil }
            var rating = LibrarySong.rating(entry.contentRating), album: String?
            if case .song(let song) = entry.item {
                album = song.albumTitle
                if rating == .unknown { rating = LibrarySong.rating(song.contentRating) }
            }
            // The same song can be in a playlist twice, so its place is part of its id.
            return LibrarySong(id: "\(offset)-\(entry.id.rawValue)", title: entry.title, artist: entry.artistName, album: album,
                               rating: rating, artwork: entry.artwork, duration: entry.duration, playable: .entry(entry))
        }
        return await Self.settleRatings(songs)
    }

    func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard MusicAuthorization.currentStatus == .authorized else { return continuation.finish() }
            let library = MPMediaLibrary.default()
            library.beginGeneratingLibraryChangeNotifications()
            let watcher = NotificationCenter.default.addObserver(forName: .MPMediaLibraryDidChange, object: library, queue: nil) { _ in
                continuation.yield()
            }
            continuation.onTermination = { _ in
                NotificationCenter.default.removeObserver(watcher)
                library.endGeneratingLibraryChangeNotifications()
            }
        }
    }

    private static func all<Item: MusicItem & Decodable>(_ first: MusicItemCollection<Item>) async throws -> [Item] {
        var items = Array(first), batch = first
        while batch.hasNextBatch, let next = try await batch.nextBatch() {
            items += next
            batch = next
        }
        return items
    }

    /// MusicKit doesn't promise a rating on library songs, so the ones without get a second look
    /// in the Music library's older list, which marks explicit songs itself.
    private static func settleRatings(_ songs: [LibrarySong]) async -> [LibrarySong] {
        guard songs.contains(where: { $0.rating == .unknown }) else { return songs }
        let explicit = await ExplicitList.shared.keys()
        return LibrarySong.marking(songs, explicit: explicit)
    }
}

extension LibrarySong {
    nonisolated static func key(title: String, artist: String) -> String { "\(title)\n\(artist)".lowercased() }

    /// Songs with no rating of their own are explicit when the other list says so.
    static func marking(_ songs: [LibrarySong], explicit: Set<String>) -> [LibrarySong] {
        songs.map { song in
            guard song.rating == .unknown, explicit.contains(key(title: song.title, artist: song.artist)) else { return song }
            var marked = song
            marked.rating = .explicit
            return marked
        }
    }
}

/// The explicit songs in the Music library's older list. Going through a big library takes a while,
/// so one look is shared by everything that asks until the library changes, for a minute at most.
private actor ExplicitList {
    static let shared = ExplicitList()
    private var look: (changed: Date, at: Date, task: Task<Set<String>, Never>)?

    func keys() async -> Set<String> {
        let changed = MPMediaLibrary.default().lastModifiedDate
        if let look, look.changed == changed, Date().timeIntervalSince(look.at) < 60 { return await look.task.value }
        let task = Task.detached { () -> Set<String> in
            let items = (MPMediaQuery.songs().items ?? []) + (MPMediaQuery.playlists().collections ?? []).flatMap(\.items)
            return Set(items.filter(\.isExplicitItem).map { LibrarySong.key(title: $0.title ?? "", artist: $0.artist ?? "") })
        }
        look = (changed, Date(), task)
        return await task.value
    }
}
