import MusicKit
import Observation
import SwiftUI

/// Apple Music for the kids: what Apple has for kids, search, and playing songs.
/// Uses whatever Apple Account is signed in on this device. Explicit songs never show.
@Observable
@MainActor
final class AppleMusic {
    static let shared = AppleMusic()

    enum Access: Equatable {
        /// Hasn't asked yet: show the "Turn on Apple Music" button.
        case notAsked
        /// Said no, or Screen Time blocks it. Only Settings can change that.
        case refused
        /// Allowed, but this Apple Account has no Apple Music to play from.
        case noSubscription
        case ready
    }

    private(set) var access: Access = .notAsked
    private(set) var kidsHits: [Song] = []
    private(set) var kidsPlaylists: [Playlist] = []
    private(set) var loadedDiscover = false

    private var player: ApplicationMusicPlayer { .shared }

    // MARK: Access

    func refreshAccess() async {
        switch MusicAuthorization.currentStatus {
        case .notDetermined: access = .notAsked
        case .authorized: await checkSubscription()
        default: access = .refused
        }
    }

    func askForAccess() async {
        let status = await MusicAuthorization.request()
        if status == .authorized { await checkSubscription() } else { access = .refused }
    }

    private func checkSubscription() async {
        let subscription = try? await MusicSubscription.current
        access = subscription?.canPlayCatalogContent == true ? .ready : .noSubscription
    }

    // MARK: Finding music

    /// Apple's Children's Music chart and its playlists made for kids.
    func loadDiscover() async {
        guard access == .ready, !loadedDiscover else { return }
        loadedDiscover = true
        // 4 is Apple Music's Children's Music genre.
        let genre = try? await MusicCatalogResourceRequest<Genre>(matching: \.id, equalTo: MusicItemID("4")).response().items.first
        if let genre {
            var charts = MusicCatalogChartsRequest(genre: genre, kinds: [.mostPlayed], types: [Song.self, Playlist.self])
            charts.limit = 40
            if let response = try? await charts.response() {
                kidsHits = Self.clean(response.songCharts.first.map { Array($0.items) } ?? [])
                kidsPlaylists = response.playlistCharts.first.map { Array($0.items) } ?? []
            }
        }
        // Apple's own kids' playlists too, in case the chart is thin.
        var search = MusicCatalogSearchRequest(term: "kids", types: [Playlist.self])
        search.limit = 25
        if let found = try? await search.response() {
            let apple = found.playlists.filter { $0.curatorName == "Apple Music" }
            let have = Set(kidsPlaylists.map(\.id))
            kidsPlaylists += apple.filter { !have.contains($0.id) }
        }
        kidsPlaylists.removeAll { NeverForKids.blocks($0.name) }
    }

    /// Any song in Apple Music, clean only.
    func searchSongs(_ term: String) async -> [Song] {
        guard access == .ready, !term.trimmingCharacters(in: .whitespaces).isEmpty, !NeverForKids.blocks(term) else { return [] }
        var request = MusicCatalogSearchRequest(term: term, types: [Song.self])
        request.limit = 25
        guard let response = try? await request.response() else { return [] }
        return Self.clean(Array(response.songs))
    }

    /// The clean songs in one of Apple's playlists.
    func songs(in playlist: Playlist) async -> [Song] {
        guard let full = try? await playlist.with([.tracks]), let tracks = full.tracks else { return [] }
        let songs = tracks.compactMap { track -> Song? in
            if case .song(let song) = track { return song }
            return nil
        }
        return Self.clean(songs)
    }

    /// Fresh copies of saved songs, so they can be played. Any that turned explicit are left out.
    func songs(for saved: [SavedSong]) async -> [Song] {
        let ids = saved.map { MusicItemID($0.id) }
        guard !ids.isEmpty, let response = try? await MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: ids).response() else { return [] }
        let byID = Dictionary(response.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Self.clean(ids.compactMap { byID[$0] })
    }

    /// No explicit songs, and none under a name the kids never see.
    static func clean(_ songs: [Song]) -> [Song] {
        songs.filter { $0.contentRating != .explicit && !NeverForKids.blocks($0.title, $0.artistName, $0.albumTitle) }
    }

    static func saved(_ song: Song) -> SavedSong {
        SavedSong(id: song.id.rawValue, title: song.title, artist: song.artistName,
                  artwork: song.artwork?.url(width: 600, height: 600)?.absoluteString)
    }

    // MARK: Playing

    func play(_ songs: [Song], startingAt first: Song? = nil, shuffled: Bool = false) {
        let clean = Self.clean(songs)
        guard !clean.isEmpty else { return }
        // One thing plays at a time.
        ListenPlayer.shared.pause()
        player.state.shuffleMode = shuffled ? .songs : .off
        player.queue = ApplicationMusicPlayer.Queue(for: clean, startingAt: shuffled ? nil : (first ?? clean[0]))
        Task { try? await player.play() }
    }

    func play(saved: [SavedSong], startingAt first: SavedSong? = nil, shuffled: Bool = false) async {
        let songs = await songs(for: saved)
        play(songs, startingAt: first.flatMap { want in songs.first { $0.id.rawValue == want.id } }, shuffled: shuffled)
    }

    func togglePlay() {
        if player.state.playbackStatus == .playing {
            player.pause()
        } else {
            ListenPlayer.shared.pause()
            Task { try? await player.play() }
        }
    }

    func pause() {
        if player.state.playbackStatus == .playing { player.pause() }
    }

    func next() { Task { try? await player.skipToNextEntry() } }
}
