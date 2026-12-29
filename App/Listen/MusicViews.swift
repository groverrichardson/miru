import MusicKit
import SwiftUI

/// The music half of the Listen tab: the kid's own Apple Music library, then Apple Music's kids' picks.
struct MusicSection: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    var kidMusic: KidMusic = .shared
    /// Whose device this is in the Kids' Hub. Tests say it themselves.
    var device: () -> HubRole = { HubCloud.shared.role }
    private var music: AppleMusic { .shared }

    private var mine: ProfileRules { model.rules.rules(for: session.user.uuid) }
    private var isTheirs: Bool { KidMusic.isTheirs(kid: session.user.uuid, device: device()) }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.roomy ? 34 : 26) {
            if isTheirs {
                switch kidMusic.access {
                case nil: MiruLoading().frame(height: 1)
                case .ready?:
                    if !session.isKid { upNextRow }
                    library
                    extras
                case .notAsked?: askCard
                case .refused?: note("Apple Music is turned off for Miru. A grown-up can turn it on in Settings, then Miru, then Media & Apple Music.")
                case .noSubscription?: note("This iPad's Apple Account doesn't have Apple Music yet. A grown-up can turn it on in the Music app.")
                }
            } else {
                // Somebody else's Apple Account, so never their library.
                note(KidMusic.elsewhere(session.user.title))
                if music.access == .ready {
                    extras
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .followsMusicLibrary(kidMusic, on: isTheirs) { await kidMusic.refresh() }
        .task { await music.refreshAccess() }
        .task(id: music.access) { await music.loadDiscover() }
    }

    /// What plays after the song that's on. Always here, so a kid knows where the plus puts things.
    private var upNextRow: some View {
        let deck = MusicDeck.shared
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                RowHeader(symbol: "list.bullet", title: "Up Next", color: .grape)
                if deck.song != nil {
                    Button { deck.showingPlayer = true } label: {
                        IconBubble(symbol: "arrow.up.arrow.down", color: .grape, size: 48)
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .accessibilityLabel("Open the player")
                }
            }
            if deck.upNext.isEmpty {
                Text("Nothing yet. Tap + on any song to add it.")
                    .font(.kid(metrics.roomy ? 20 : 17, .bold)).foregroundStyle(.white.opacity(0.7)).padding(.horizontal, metrics.sidePadding)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: metrics.rowSpacing) {
                        ForEach(deck.upNext) { song in
                            Button { deck.playUpNext(song) } label: { LibraryArt(artwork: song.artwork, url: song.artworkURL, size: metrics.roomy ? 130 : 96, name: song.title) }
                                .buttonStyle(BouncyButtonStyle()).accessibilityLabel("Play \(song.title)")
                        }
                    }
                    .padding(.horizontal, metrics.sidePadding).padding(.vertical, 4)
                }
            }
        }
    }

    /// The same playlists and songs as the Music app.
    @ViewBuilder private var library: some View {
        switch kidMusic.state {
        case _ where !kidMusic.isEmpty: KidLibraryRows(music: kidMusic)
        case .loading: MiruLoading().frame(height: 1)
        case .failed: note("Can't get your music right now.")
        case .ready: note("No music yet. Add some in the Music app and it shows up here.")
        }
    }

    private var askCard: some View {
        VStack(spacing: 18) {
            Image(systemName: "music.note")
                .font(.system(size: 70, weight: .heavy))
                .foregroundStyle(Color.bubblegum)
            Text("Listen to music from Apple Music")
                .font(.kid(24)).foregroundStyle(.white).multilineTextAlignment(.center)
            Button { Task { await music.askForAccess(); await kidMusic.refresh() } } label: {
                Text("Turn on Apple Music")
                    .font(.kid(22)).foregroundStyle(Color.ink)
                    .padding(.horizontal, 22).frame(height: 56)
                    .background(Capsule().fill(Color.bubblegum))
            }
            .buttonStyle(BouncyButtonStyle())
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.kid(20, .bold))
            .foregroundStyle(.white.opacity(0.85))
            .multilineTextAlignment(.center)
            .padding(.horizontal, metrics.sidePadding)
            .padding(.top, 40)
            .frame(maxWidth: .infinity)
    }

    /// What was saved inside Miru before it used Apple's own playlists, then Apple's picks for kids.
    private var extras: some View {
        LazyVStack(alignment: .leading, spacing: metrics.roomy ? 34 : 26) {
            let saved = mine.shownSongs
            if !saved.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    RowHeader(symbol: "heart.fill", title: "Hearts in Miru", color: .coral,
                              onShuffle: { Task { await MusicDeck.shared.play(saved: saved, shuffled: true) } })
                    SavedSongRow(songs: saved)
                }
            }

            let lists = mine.shownSongLists
            if !lists.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    RowHeader(symbol: "music.note.list", title: "Made in Miru", color: .skyBlue)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: metrics.rowSpacing) {
                            ForEach(lists) { list in
                                NavigationLink(value: list) { SongListTile(list: list) }
                                    .buttonStyle(BouncyButtonStyle())
                            }
                        }
                        .padding(.horizontal, metrics.sidePadding)
                    }
                }
            }

            if !music.kidsHits.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    RowHeader(symbol: "star.fill", title: "Kids' Hits", color: .sunshine,
                              onShuffle: { MusicDeck.shared.play(music.kidsHits.map(LibrarySong.init(catalog:)), shuffled: true) })
                    SongRow(songs: music.kidsHits)
                }
            }

            if !music.kidsPlaylists.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    RowHeader(symbol: "sparkles", title: "Playlists for Kids", color: .mint)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                            ForEach(music.kidsPlaylists) { playlist in
                                NavigationLink(value: AppleMusicPlaylistLink(playlist: playlist)) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        CoverArt(url: playlist.artwork?.url(width: 600, height: 600)?.absoluteString, size: metrics.posterWidth)
                                        Text(playlist.name).font(.kid(metrics.roomy ? 18 : 15)).foregroundStyle(.white)
                                            .lineLimit(2).frame(width: metrics.posterWidth, alignment: .leading)
                                    }
                                }
                                .buttonStyle(BouncyButtonStyle())
                            }
                        }
                        .padding(.horizontal, metrics.sidePadding)
                    }
                }
            }
        }
    }
}

/// Opens one of Apple's playlists.
struct AppleMusicPlaylistLink: Hashable {
    let playlist: Playlist
}

/// A row of Apple Music songs. Tap the cover to play from there.
struct SongRow: View {
    @Environment(\.kidMetrics) private var metrics
    let songs: [Song]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                ForEach(songs) { song in
                    SongCard(saved: AppleMusic.saved(song)) { MusicDeck.shared.play(songs.map(LibrarySong.init(catalog:)), startingAt: LibrarySong(catalog: song)) }
                }
            }
            .padding(.horizontal, metrics.sidePadding)
            .padding(.bottom, 6)
        }
    }
}

/// A row of a kid's saved songs.
struct SavedSongRow: View {
    @Environment(\.kidMetrics) private var metrics
    let songs: [SavedSong]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                ForEach(songs) { song in
                    SongCard(saved: song) { Task { await MusicDeck.shared.play(saved: songs, startingAt: song) } }
                }
            }
            .padding(.horizontal, metrics.sidePadding)
            .padding(.bottom, 6)
        }
    }
}

/// One song: tap the cover to play.
struct SongCard: View {
    @Environment(\.kidMetrics) private var metrics
    let saved: SavedSong
    let play: () -> Void

    var body: some View {
        let size = metrics.posterWidth
        VStack(alignment: .leading, spacing: 8) {
            Button(action: play) {
                CoverArt(url: saved.artwork, size: size)
                    .overlay {
                        Image(systemName: "play.fill")
                            .font(.system(size: 26, weight: .heavy)).foregroundStyle(Color.ink)
                            .frame(width: 56, height: 56).background(Circle().fill(.white.opacity(0.9)))
                    }
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("Play \(saved.title)")
            .overlay(alignment: .topTrailing) { PlusButton(thing: .songs([LibrarySong(saved: saved)]), name: saved.title).padding(6) }
            Text(saved.title).font(.kid(metrics.roomy ? 17 : 14)).foregroundStyle(.white).lineLimit(2)
                .frame(width: size, alignment: .topLeading)
            Text(saved.artist).font(.kid(metrics.roomy ? 14 : 12, .bold)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                .frame(width: size, alignment: .topLeading)
        }
    }
}

/// A kid's playlist on the Listen tab: a stack of its covers and its name.
struct SongListTile: View {
    @Environment(\.kidMetrics) private var metrics
    let list: SongList

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 18).fill(Color.grape.opacity(0.55))
                if let first = list.songs.first {
                    CoverArt(url: first.artwork, size: metrics.posterWidth)
                } else {
                    Image(systemName: "music.note.list").font(.system(size: 44, weight: .heavy)).foregroundStyle(.white)
                }
            }
            .frame(width: metrics.posterWidth, height: metrics.posterWidth)
            Text(list.name).font(.kid(metrics.roomy ? 18 : 15)).foregroundStyle(.white).lineLimit(1)
                .frame(width: metrics.posterWidth, alignment: .leading)
            Text("\(list.songs.count) songs").font(.kid(13, .bold)).foregroundStyle(.white.opacity(0.65))
        }
    }
}

/// A playlist made inside Miru before it used Apple's own playlists: play and shuffle only, so nothing gets lost.
struct SongListPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let listID: String

    private var list: SongList? { model.rules.rules(for: session.user.uuid).shownSongLists.first { $0.id == listID } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyBackground()
            if let list {
                VStack(alignment: .leading, spacing: 16) {
                    Text(list.name).font(.kid(32)).foregroundStyle(.white).padding(.top, 84).padding(.horizontal, 20)
                    HStack(spacing: 14) {
                        bigButton("Play", symbol: "play.fill", color: .mint) { Task { await MusicDeck.shared.play(saved: list.songs) } }
                        bigButton("Shuffle", symbol: "shuffle", color: .bubblegum) { Task { await MusicDeck.shared.play(saved: list.songs, shuffled: true) } }
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    List {
                        ForEach(list.songs) { song in
                            HStack(spacing: 14) {
                              Button { Task { await MusicDeck.shared.play(saved: list.songs, startingAt: song) } } label: {
                                HStack(spacing: 14) {
                                    CoverArt(url: song.artwork, size: 56, corner: 10)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(song.title).font(.kid(18)).foregroundStyle(.white).lineLimit(1)
                                        Text(song.artist).font(.kid(14, .bold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                }
                                .contentShape(Rectangle())
                              }
                              .buttonStyle(.plain)
                              PlusButton(thing: .songs([LibrarySong(saved: song)]), name: song.title)
                            }
                            .listRowBackground(Color.white.opacity(0.06))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    if list.songs.isEmpty {
                        Text("No songs here yet.")
                            .font(.kid(18, .bold)).foregroundStyle(.white.opacity(0.8)).padding(.horizontal, 20)
                    }
                }
            }
            backButton
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    private func bigButton(_ title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PictureLabel(symbol: symbol, color: color, size: 56, wide: symbol == "play.fill")
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(title)
    }

    private var backButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "arrow.left").font(.system(size: 28, weight: .heavy)).foregroundStyle(Color.ink)
                .frame(width: 64, height: 64).background(Circle().fill(.white))
        }
        .buttonStyle(BouncyButtonStyle())
        .padding(18)
        .accessibilityLabel("Back")
    }
}

/// One of Apple's kids' playlists: its clean songs, to play or save from.
struct AppleMusicPlaylistPage: View {
    @Environment(\.kidMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss
    let playlist: Playlist
    @State private var songs: [Song] = []
    @State private var loaded = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 18) {
                        CoverArt(url: playlist.artwork?.url(width: 600, height: 600)?.absoluteString, size: metrics.roomy ? 180 : 120)
                        VStack(alignment: .leading, spacing: 12) {
                            Text(playlist.name).font(.kid(metrics.roomy ? 30 : 23)).foregroundStyle(.white)
                            HStack(spacing: 10) {
                                Button { MusicDeck.shared.play(songs.map(LibrarySong.init(catalog:))) } label: {
                                    PictureLabel(symbol: "play.fill", color: .mint, size: 46, wide: true)
                                }
                                .accessibilityLabel("Play")
                                Button { MusicDeck.shared.play(songs.map(LibrarySong.init(catalog:)), shuffled: true) } label: {
                                    Image(systemName: "shuffle").font(.system(size: 18, weight: .heavy)).foregroundStyle(Color.ink)
                                        .frame(width: 46, height: 46).background(Circle().fill(Color.bubblegum))
                                }
                                .accessibilityLabel("Shuffle")
                                if !songs.isEmpty { PlusButton(thing: .songs(songs.map(LibrarySong.init(catalog:))), name: playlist.name, size: 46, whole: true) }
                            }
                            .buttonStyle(BouncyButtonStyle())
                        }
                    }
                    .padding(.top, 84)
                    .padding(.horizontal, metrics.sidePadding)
                    if !loaded {
                        MiruLoading().frame(height: 1)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.posterWidth), spacing: metrics.rowSpacing, alignment: .top)],
                              alignment: .leading, spacing: 24) {
                        ForEach(songs) { song in
                            SongCard(saved: AppleMusic.saved(song)) { MusicDeck.shared.play(songs.map(LibrarySong.init(catalog:)), startingAt: LibrarySong(catalog: song)) }
                        }
                    }
                    .padding(.horizontal, metrics.sidePadding)
                }
                .padding(.bottom, 130)
            }
            Button { dismiss() } label: {
                Image(systemName: "arrow.left").font(.system(size: 28, weight: .heavy)).foregroundStyle(Color.ink)
                    .frame(width: 64, height: 64).background(Circle().fill(.white))
            }
            .buttonStyle(BouncyButtonStyle())
            .padding(18)
            .accessibilityLabel("Back")
        }
        .toolbar(.hidden, for: .navigationBar)
        .task {
            songs = await AppleMusic.shared.songs(in: playlist)
            loaded = true
        }
    }
}
