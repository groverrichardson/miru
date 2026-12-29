import MusicKit
import SwiftUI

/// Opens one of Apple's playlists.
struct AppleMusicPlaylistLink: Hashable {
    let playlist: Playlist
}

/// The music half of the Listen tab: their songs, their playlists, and Apple Music's kids' picks.
/// Uses whatever Apple Account is signed in on the Apple TV. Same as the phone.
struct TVMusicSection: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @State private var query = ""
    @State private var found: [Song] = []
    @State private var searching = false
    @State private var newList = false
    private var music: AppleMusic { .shared }
    private var mine: ProfileRules { model.rules.rules(for: session.user.uuid) }

    var body: some View {
        Group {
            switch music.access {
            case .ready: library
            case .notAsked: askCard
            case .refused: note("Apple Music is turned off for Miru. A grown-up can turn it on in the Apple TV's Settings, under Apps, then Miru.")
            case .noSubscription: note("This Apple TV's Apple Account doesn't have Apple Music yet. A grown-up can turn it on in the Music app.")
            }
        }
        .task { await music.refreshAccess() }
        .task(id: music.access) { await music.loadDiscover() }
    }

    private var askCard: some View {
        VStack(spacing: 30) {
            Image(systemName: "music.note")
                .font(.system(size: 110, weight: .heavy))
                .foregroundStyle(Color.bubblegum)
            Text("Listen to music from Apple Music")
                .font(.kid(44)).foregroundStyle(.white).multilineTextAlignment(.center)
            TVPill(symbol: "music.note", label: "Turn on Apple Music", color: .bubblegum, words: true) {
                Task { await music.askForAccess() }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.kid(34, .bold))
            .foregroundStyle(.white.opacity(0.85))
            .multilineTextAlignment(.center)
            .padding(.horizontal, TV.side * 2)
            .padding(.top, 60)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var library: some View {
        TVMusicNowPlaying().padding(.horizontal, TV.side)

        TVSearchField(prompt: "Find a song", text: $query, searching: searching) {
            Task {
                searching = true
                found = await music.searchSongs(query)
                searching = false
            }
        }

        if !found.isEmpty {
            TVRow {
                TVRowHeader(symbol: "magnifyingglass", title: "Found", color: .skyBlue)
            } content: {
                ForEach(found) { song in
                    TVSongCard(saved: AppleMusic.saved(song)) { music.play(found, startingAt: song) }
                }
            }
        }

        let saved = mine.shownSongs
        if !saved.isEmpty {
            TVRow {
                TVRowHeader(symbol: "heart.fill", title: "My Songs", color: .bubblegum,
                            onShuffle: { Task { await music.play(saved: saved, shuffled: true) } })
            } content: {
                ForEach(saved) { song in
                    TVSongCard(saved: song) { Task { await music.play(saved: saved, startingAt: song) } }
                }
            }
        }

        TVRow {
            TVRowHeader(symbol: "music.note.list", title: "My Playlists", color: .grape)
        } content: {
            Button { newList = true } label: {
                VStack(spacing: 14) {
                    Image(systemName: "plus").font(.system(size: 70, weight: .heavy))
                    Text("New playlist").font(.kid(26))
                }
                .foregroundStyle(.white)
                .frame(width: TVPodcastEpisodeCard.size, height: TVPodcastEpisodeCard.size)
                .background(RoundedRectangle(cornerRadius: 28).fill(Color.grape.opacity(0.4)))
            }
            .buttonStyle(TVFocusStyle())
            ForEach(mine.shownSongLists) { list in
                NavigationLink(value: list) { TVSongListTile(list: list) }
                    .buttonStyle(TVFocusStyle())
            }
        }
        .fullScreenCover(isPresented: $newList) { TVNewSongList(song: nil) }

        if !music.kidsHits.isEmpty {
            TVRow {
                TVRowHeader(symbol: "star.fill", title: "Kids' Hits", color: .sunshine,
                            onShuffle: { music.play(music.kidsHits, shuffled: true) })
            } content: {
                ForEach(music.kidsHits) { song in
                    TVSongCard(saved: AppleMusic.saved(song)) { music.play(music.kidsHits, startingAt: song) }
                }
            }
        }

        if !music.kidsPlaylists.isEmpty {
            TVRow {
                TVRowHeader(symbol: "sparkles", title: "Playlists for Kids", color: .mint)
            } content: {
                ForEach(music.kidsPlaylists) { playlist in
                    VStack(alignment: .leading, spacing: 16) {
                        NavigationLink(value: AppleMusicPlaylistLink(playlist: playlist)) {
                            CoverArt(url: playlist.artwork?.url(width: 600, height: 600)?.absoluteString, size: TVPodcastEpisodeCard.size, corner: 28)
                        }
                        .buttonStyle(TVFocusStyle())
                        .accessibilityLabel(playlist.name)
                        Text(playlist.name).font(.kid(24, .bold)).foregroundStyle(.white)
                            .lineLimit(2).frame(width: TVPodcastEpisodeCard.size, alignment: .topLeading)
                    }
                }
            }
        } else if !music.loadedDiscover {
            MiruLoading().frame(height: 1)
        }
    }
}

/// One song: press the cover to play, the heart to save it, the list button to put it in a playlist.
struct TVSongCard: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    let saved: SavedSong
    let play: () -> Void
    @State private var picking = false

    var body: some View {
        let size = TVPodcastEpisodeCard.size
        let isSaved = model.rules.hasSaved(saved, profileUUID: session.user.uuid)
        VStack(alignment: .leading, spacing: 16) {
            Button(action: play) {
                CoverArt(url: saved.artwork, size: size, corner: 28)
                    .overlay {
                        Image(systemName: "play.fill")
                            .font(.system(size: 34, weight: .heavy)).foregroundStyle(Color.ink)
                            .frame(width: 80, height: 80).background(Circle().fill(.white.opacity(0.9)))
                    }
            }
            .buttonStyle(TVFocusStyle())
            .accessibilityLabel("Play \(saved.title)")
            HStack(spacing: 20) {
                TVRoundButton(symbol: isSaved ? "heart.fill" : "heart", size: 70, iconColor: .bubblegum) {
                    model.rules.toggleSaved(saved, profileUUID: session.user.uuid)
                }
                .accessibilityLabel(isSaved ? "Unsave \(saved.title)" : "Save \(saved.title)")
                TVRoundButton(symbol: "text.badge.plus", size: 70) { picking = true }
                    .accessibilityLabel("Add \(saved.title) to a playlist")
            }
            Text(saved.title).font(.kid(24, .bold)).foregroundStyle(.white).lineLimit(2)
                .frame(width: size, alignment: .topLeading)
            Text(saved.artist).font(.kid(20, .bold)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                .frame(width: size, alignment: .topLeading)
        }
        .fullScreenCover(isPresented: $picking) { TVSongListPicker(song: saved) }
    }
}

/// A kid's playlist: its first cover and its name.
struct TVSongListTile: View {
    let list: SongList

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 28).fill(Color.grape.opacity(0.55))
                if let first = list.songs.first {
                    CoverArt(url: first.artwork, size: TVPodcastEpisodeCard.size, corner: 28)
                } else {
                    Image(systemName: "music.note.list").font(.system(size: 70, weight: .heavy)).foregroundStyle(.white)
                }
            }
            .frame(width: TVPodcastEpisodeCard.size, height: TVPodcastEpisodeCard.size)
            Text(list.name).font(.kid(26, .bold)).foregroundStyle(.white).lineLimit(1)
                .frame(width: TVPodcastEpisodeCard.size, alignment: .leading)
            Text("\(list.songs.count) songs").font(.kid(20, .bold)).foregroundStyle(.white.opacity(0.65))
        }
    }
}

/// Picks which playlist a song goes in, or starts a new one with it.
struct TVSongListPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let song: SavedSong
    @State private var newList = false

    var body: some View {
        ZStack {
            SkyBackground()
            VStack(alignment: .leading, spacing: 30) {
                Text("Add \"\(song.title)\" to a playlist").font(.kid(50)).foregroundStyle(.white).lineLimit(1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        row("New playlist", symbol: "plus.circle.fill", checked: false) { newList = true }
                        ForEach(model.rules.rules(for: session.user.uuid).songLists ?? []) { list in
                            row(list.name, symbol: "music.note.list", checked: list.songs.contains { $0.id == song.id }) {
                                model.rules.add(song, toList: list.id, profileUUID: session.user.uuid)
                                dismiss()
                            }
                        }
                    }
                    .padding(20)
                }
                .scrollClipDisabled()
            }
            .padding(.horizontal, 200)
            .padding(.top, 80)
        }
        .fullScreenCover(isPresented: $newList, onDismiss: { dismiss() }) { TVNewSongList(song: song) }
    }

    private func row(_ title: String, symbol: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 20) {
                Image(systemName: symbol)
                Text(title)
                Spacer()
                if checked { Image(systemName: "checkmark") }
            }
            .font(.kid(34))
            .foregroundStyle(.white)
            .padding(.horizontal, 34)
            .frame(height: 96)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 26).fill(.white.opacity(0.12)))
        }
        .buttonStyle(TVFocusStyle(corner: 26, scale: 1.03))
    }
}

/// Names a new playlist. The TV keyboard has the remote's mic too.
struct TVNewSongList: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let song: SavedSong?
    @State private var name = ""

    var body: some View {
        ZStack {
            SkyBackground()
            VStack(spacing: 40) {
                Text("Name your playlist").font(.kid(56)).foregroundStyle(.white)
                TextField("My Playlist", text: $name)
                    .font(.kid(36, .bold))
                    .frame(maxWidth: 900)
                    .onSubmit(make)
                TVPill(symbol: "checkmark", label: "Make it", color: .grape, action: make)
            }
        }
    }

    private func make() {
        let count = (model.rules.rules(for: session.user.uuid).songLists ?? []).count
        let title = name.trimmingCharacters(in: .whitespaces).isEmpty ? "My Playlist \(count + 1)" : name
        model.rules.makeSongList(named: title, with: song, profileUUID: session.user.uuid)
        dismiss()
    }
}

/// One of the kid's playlists: play, shuffle, delete. Press a song to play from there; hold it to
/// move it up or take it out.
struct TVSongListPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let listID: String
    @State private var confirmDelete = false

    private var list: SongList? { model.rules.rules(for: session.user.uuid).shownSongLists.first { $0.id == listID } }

    var body: some View {
        ZStack {
            SkyBackground()
            if let list {
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) {
                        Text(list.name).font(.kid(60)).foregroundStyle(.white)
                        HStack(spacing: 30) {
                            TVPill(symbol: "play.fill", label: "Play", color: .mint) { Task { await AppleMusic.shared.play(saved: list.songs) } }
                            TVPill(symbol: "shuffle", label: "Shuffle", color: .bubblegum) { Task { await AppleMusic.shared.play(saved: list.songs, shuffled: true) } }
                            TVPill(symbol: "trash", label: "Delete", color: .white.opacity(0.3)) { confirmDelete = true }
                        }
                        .focusSection()
                        TVMusicNowPlaying()
                        if list.songs.isEmpty {
                            Text("Press the list button under any song to add it here.")
                                .font(.kid(30, .bold)).foregroundStyle(.white.opacity(0.8))
                        }
                        ForEach(Array(list.songs.enumerated()), id: \.element.id) { offset, song in
                            Button { Task { await AppleMusic.shared.play(saved: list.songs, startingAt: song) } } label: {
                                HStack(spacing: 24) {
                                    CoverArt(url: song.artwork, size: 90, corner: 14)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(song.title).font(.kid(30)).foregroundStyle(.white).lineLimit(1)
                                        Text(song.artist).font(.kid(22, .bold)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity)
                                .background(RoundedRectangle(cornerRadius: 22).fill(.white.opacity(0.08)))
                            }
                            .buttonStyle(TVFocusStyle(corner: 22, scale: 1.02))
                            .contextMenu {
                                if offset > 0 {
                                    Button("Move up", systemImage: "arrow.up") {
                                        model.rules.changeSongList(listID, profileUUID: session.user.uuid) { kept in
                                            // By song, since a hidden one can sit between the two on screen.
                                            let above = list.songs[offset - 1].id
                                            guard let from = kept.songs.firstIndex(where: { $0.id == song.id }),
                                                  let to = kept.songs.firstIndex(where: { $0.id == above }) else { return }
                                            kept.songs.move(fromOffsets: [from], toOffset: to)
                                        }
                                    }
                                }
                                Button("Take out", systemImage: "minus.circle", role: .destructive) {
                                    model.rules.changeSongList(listID, profileUUID: session.user.uuid) { $0.songs.removeAll { $0.id == song.id } }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TV.side)
                    .padding(.vertical, 50)
                }
            }
        }
        .confirmationDialog("Delete this playlist?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                model.rules.removeSongList(listID, profileUUID: session.user.uuid)
                dismiss()
            }
        }
    }
}

/// One of Apple's kids' playlists: its clean songs, to play or save from.
struct TVAppleMusicPlaylistPage: View {
    let playlist: Playlist
    @State private var songs: [Song] = []
    @State private var loaded = false
    private let columns = Array(repeating: GridItem(.fixed(TVPodcastEpisodeCard.size), spacing: 50, alignment: .top), count: 5)

    var body: some View {
        ZStack {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    HStack(spacing: 40) {
                        CoverArt(url: playlist.artwork?.url(width: 600, height: 600)?.absoluteString, size: 260, corner: 30)
                        VStack(alignment: .leading, spacing: 24) {
                            Text(playlist.name).font(.kid(56)).foregroundStyle(.white).lineLimit(2)
                            HStack(spacing: 30) {
                                TVPill(symbol: "play.fill", label: "Play", color: .mint) { AppleMusic.shared.play(songs) }
                                TVPill(symbol: "shuffle", label: "Shuffle", color: .bubblegum) { AppleMusic.shared.play(songs, shuffled: true) }
                            }
                        }
                    }
                    .padding(.horizontal, TV.side)
                    .focusSection()
                    TVMusicNowPlaying().padding(.horizontal, TV.side)
                    if !loaded {
                        MiruLoading().frame(height: 1)
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                        ForEach(songs) { song in
                            TVSongCard(saved: AppleMusic.saved(song)) { AppleMusic.shared.play(songs, startingAt: song) }
                        }
                    }
                    .padding(.horizontal, TV.side)
                }
                .padding(.vertical, 50)
            }
        }
        .task {
            songs = await AppleMusic.shared.songs(in: playlist)
            loaded = true
        }
    }
}

/// What Apple Music is playing, with big buttons.
struct TVMusicNowPlaying: View {
    @ObservedObject private var state = ApplicationMusicPlayer.shared.state
    @ObservedObject private var queue = ApplicationMusicPlayer.shared.queue

    var body: some View {
        if let entry = queue.currentEntry {
            HStack(spacing: 30) {
                CoverArt(url: entry.artwork?.url(width: 300, height: 300)?.absoluteString, size: 110, corner: 18)
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.title).font(.kid(32)).foregroundStyle(.white).lineLimit(1)
                    if let subtitle = entry.subtitle {
                        Text(subtitle).font(.kid(22, .bold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                }
                Spacer(minLength: 20)
                TVRoundButton(symbol: state.playbackStatus == .playing ? "pause.fill" : "play.fill", size: 96, filled: true) {
                    AppleMusic.shared.togglePlay()
                }
                .accessibilityLabel(state.playbackStatus == .playing ? "Pause" : "Play")
                TVRoundButton(symbol: "forward.end.fill", size: 80) { AppleMusic.shared.next() }
                    .accessibilityLabel("Next song")
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 34).fill(.black.opacity(0.3)))
            .focusSection()
        }
    }
}
