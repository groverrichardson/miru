import MusicKit
import SwiftUI

/// Opens a playlist from the kid's Apple Music library, or all of their songs.
enum KidMusicLink: Hashable {
    case playlist(LibraryPlaylist)
    case allSongs
}

/// Reads the library again when the page opens, when Miru comes back to the front, and when
/// something changes in Apple Music while it's showing.
private struct FollowsMusicLibrary: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let music: KidMusic
    let on: Bool
    let read: () async -> Void

    // .background and not .active, so a pulled-down Control Center doesn't count as leaving.
    private var showing: Bool { on && scenePhase != .background }

    func body(content: Content) -> some View {
        content
            .task(id: showing) { if showing { await read() } }
            // The library only tells an app about changes once Apple Music is allowed.
            .task(id: showing && music.access == .ready) {
                guard showing, music.access == .ready else { return }
                for await _ in music.changes() {
                    // A sync sends many of these in a row. One read covers them.
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    await read()
                }
            }
    }
}

extension View {
    func followsMusicLibrary(_ music: KidMusic, on: Bool = true, read: @escaping () async -> Void) -> some View {
        modifier(FollowsMusicLibrary(music: music, on: on, read: read))
    }
}

/// The kid's playlists and songs, the same as in the Music app.
struct KidLibraryRows: View {
    @Environment(\.kidMetrics) private var metrics
    let music: KidMusic

    var body: some View {
        if !music.playlists.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                RowHeader(symbol: "music.note.list", title: "My Playlists", color: .grape)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                        ForEach(music.playlists) { playlist in
                            NavigationLink(value: KidMusicLink.playlist(playlist)) { LibraryPlaylistTile(playlist: playlist, music: music) }
                                .buttonStyle(BouncyButtonStyle())
                        }
                    }
                    .padding(.horizontal, metrics.sidePadding)
                }
            }
        }
        if !music.songs.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    RowHeader(symbol: "music.note", title: "My Songs", color: .bubblegum,
                              onShuffle: { MusicDeck.shared.play(music.songs, shuffled: true) })
                    Spacer()
                    NavigationLink(value: KidMusicLink.allSongs) {
                        Label("All", systemImage: "square.grid.2x2.fill")
                            .font(.kid(metrics.roomy ? 20 : 16)).foregroundStyle(Color.ink)
                            .padding(.horizontal, 16).frame(height: 46).background(Capsule().fill(Color.bubblegum))
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .accessibilityLabel("All my songs")
                    .padding(.trailing, metrics.sidePadding)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                        ForEach(music.songs) { song in
                            LibrarySongTile(song: song) { MusicDeck.shared.play(music.songs, startingAt: song) }
                        }
                    }
                    .padding(.horizontal, metrics.sidePadding)
                    .padding(.bottom, 6)
                }
            }
        }
    }
}

/// A picture from the Music app. Library pictures only load through Apple's own view.
struct LibraryArt: View {
    let artwork: Artwork?
    var url: String?
    let size: CGFloat
    /// Picks the color when there's no picture, so songs still look different from each other.
    var name = ""
    var symbol = "music.note"
    var corner: CGFloat = 18

    private var color: Color {
        let colors: [Color] = [.grape, .bubblegum, .skyBlue, .mint, .coral, .sunshine]
        return colors[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % colors.count]
    }

    var body: some View {
        ZStack {
            color.opacity(0.65)
            Image(systemName: symbol).font(.system(size: size * 0.35, weight: .heavy)).foregroundStyle(.white.opacity(0.9))
            if let artwork { ArtworkImage(artwork, width: size, height: size) } else if let url { CoverArt(url: url, size: size, corner: corner) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }
}

/// A playlist's picture. One without its own picture uses its first song's.
struct LibraryPlaylistArt: View {
    let playlist: LibraryPlaylist
    let music: KidMusic
    let size: CGFloat
    @State private var firstSong: Artwork?

    var body: some View {
        LibraryArt(artwork: playlist.artwork ?? firstSong, size: size, name: playlist.name, symbol: "music.note.list")
            .task(id: "\(playlist.id) \(music.reads)") {
                guard playlist.artwork == nil, case .found(let songs) = await music.songs(inPlaylist: playlist.id) else { return }
                firstSong = songs.first?.artwork
            }
    }
}

struct LibraryPlaylistTile: View {
    @Environment(\.kidMetrics) private var metrics
    let playlist: LibraryPlaylist
    let music: KidMusic

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LibraryPlaylistArt(playlist: playlist, music: music, size: metrics.posterWidth)
            Text(playlist.name).font(.kid(metrics.roomy ? 18 : 15)).foregroundStyle(.white).lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: metrics.posterWidth, alignment: .topLeading)
        }
    }
}

struct LibrarySongTile: View {
    @Environment(\.kidMetrics) private var metrics
    let song: LibrarySong
    let play: () -> Void

    var body: some View {
        let size = metrics.posterWidth
        Button(action: play) {
            VStack(alignment: .leading, spacing: 8) {
                LibraryArt(artwork: song.artwork, size: size, name: song.title)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.ink)
                            .frame(width: 46, height: 46).background(Circle().fill(.white.opacity(0.9)))
                            .padding(8)
                    }
                Text(song.title).font(.kid(metrics.roomy ? 17 : 14)).foregroundStyle(.white).lineLimit(2)
                    .multilineTextAlignment(.leading).frame(width: size, alignment: .topLeading)
                Text(song.artist).font(.kid(metrics.roomy ? 14 : 12, .bold)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    .frame(width: size, alignment: .topLeading)
            }
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel("Play \(song.title)")
        .overlay(alignment: .topTrailing) { PlusButton(thing: .songs([song]), name: song.title).padding(6) }
    }
}

/// Inside a playlist, or all of the kid's songs: big pictures, tap one to play from there.
struct KidMusicPage: View {
    @Environment(\.kidMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss
    let link: KidMusicLink
    var music: KidMusic = .shared
    @State private var inside: KidMusic.Songs?

    /// The newest copy, in case it was renamed while this page is open.
    private var playlist: LibraryPlaylist? {
        guard case .playlist(let opened) = link else { return nil }
        return music.playlists.first { $0.id == opened.id } ?? opened
    }

    private var found: KidMusic.Songs? {
        guard case .allSongs = link else { return inside }
        return music.state == .loading ? nil : .found(music.songs)
    }

    private var songs: [LibrarySong] { if case .found(let songs)? = found { return songs } else { return [] } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    switch found {
                    case nil: MiruLoading().frame(height: 1)
                    case .gone?: line("This playlist isn’t in Apple Music anymore.")
                    case .failed?: line("Can’t get these songs right now.")
                    case .found(let songs)? where songs.isEmpty: line("No songs here yet.")
                    case .found(let songs)?:
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.posterWidth), spacing: metrics.rowSpacing, alignment: .top)],
                                  alignment: .leading, spacing: 24) {
                            ForEach(songs) { song in LibrarySongTile(song: song) { MusicDeck.shared.play(songs, startingAt: song) } }
                        }
                        .padding(.horizontal, metrics.sidePadding)
                    }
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
        .followsMusicLibrary(music) {
            // This playlist first. The whole library is only read after, for a new name.
            if case .playlist(let opened) = link { inside = await music.songs(inPlaylist: opened.id) }
            await MusicDeck.shared.getReady(songs)
            await music.refresh()
        }
    }

    private var header: some View {
        HStack(spacing: 18) {
            let size: CGFloat = metrics.roomy ? 180 : 120
            if let playlist {
                LibraryPlaylistArt(playlist: playlist, music: music, size: size)
            } else {
                LibraryArt(artwork: nil, size: size, name: "My Songs")
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(playlist?.name ?? "My Songs").font(.kid(metrics.roomy ? 30 : 23)).foregroundStyle(.white)
                if !songs.isEmpty {
                    HStack(spacing: 10) {
                        Button { MusicDeck.shared.play(songs) } label: {
                            PictureLabel(symbol: "play.fill", color: .mint, size: 54, wide: true)
                        }
                        .accessibilityLabel("Play")
                        Button { MusicDeck.shared.play(songs, shuffled: true) } label: {
                            Image(systemName: "shuffle").font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.ink)
                                .frame(width: 54, height: 54).background(Circle().fill(Color.bubblegum))
                        }
                        .accessibilityLabel("Shuffle")
                        PlusButton(thing: .songs(songs), name: playlist?.name ?? "My Songs", size: 54, whole: true)
                    }
                    .buttonStyle(BouncyButtonStyle())
                }
            }
        }
        .padding(.top, 96)
        .padding(.horizontal, metrics.sidePadding)
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.kid(20, .bold)).foregroundStyle(.white.opacity(0.85)).padding(.horizontal, metrics.sidePadding)
    }
}
