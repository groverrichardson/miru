import MusicKit
import SwiftUI

/// "Which one do you want to hear?" The same big mic as for shows, but it looks through
/// the family's podcast episodes, and kids' shows to add when nothing at home fits.
struct ListenVoiceView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var listener = SpeechListener()
    @State private var heard = ""
    @State private var episodes: [PodcastEpisode] = []
    @State private var shows: [PodcastShow] = []
    @State private var searched = false
    @State private var openShow: PodcastShow?
    /// On the music side the mic looks for songs instead.
    var music = false
    @State private var songs: [Song]
    private var library: ListenLibrary { .shared }

    init(music: Bool = false, songs: [Song] = []) {
        self.music = music
        _songs = State(initialValue: songs)
    }

    var body: some View {
        KidMetricsReader {
            NavigationStack {
                ZStack(alignment: .topLeading) {
                    SkyBackground()
                    VStack(spacing: 18) {
                        Spacer(minLength: 76)
                        if episodes.isEmpty && shows.isEmpty && songs.isEmpty {
                            prompt
                        } else {
                            MetricsHere { metrics in ScrollView { results(metrics) } }
                        }
                        micButton.padding(.bottom, 24)
                    }
                    .frame(maxWidth: .infinity)
                    Button { dismiss() } label: {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 28, weight: .heavy))
                            .foregroundStyle(Color.ink)
                            .frame(width: 64, height: 64)
                            .background(Circle().fill(.white))
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .padding(18)
                    .accessibilityLabel("Back")
                }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(item: $openShow) { ShowPage(show: $0) }
            }
            .listenDock(podcasts: false, on: music)
        }
        .opensMusicPlayer(on: music)
        .task { await listen() }
        .onDisappear {
            listener.cancel()
            Speaker.shared.stop()
        }
    }

    private var listening: Bool { listener.status == .listening }

    private var prompt: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "headphones")
                .font(.system(size: 90, weight: .heavy))
                .foregroundStyle(.white)
            Text(headline)
                .font(.kid(28))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text(listening ? listener.transcript : heard)
                .font(.kid(22, .bold))
                .foregroundStyle(Color.sunshine)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private var headline: String {
        switch listener.status {
        case .gettingReady: "Get ready…"
        case .listening: music ? "I'm listening! What song do you want?" : "I'm listening! Which one do you want to hear?"
        case .denied: "A grown-up needs to turn on the microphone in Settings."
        case .unavailable: "Listening isn't working right now."
        case .idle: listener.heardNothing ? "I didn't hear you. Try again!" : (searched ? "I couldn't find that one." : "Tap the mic and say it!")
        }
    }

    private func results(_ metrics: KidMetrics) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            if !heard.isEmpty {
                Text("“\(heard)”").font(.kid(22, .bold)).foregroundStyle(Color.sunshine).padding(.horizontal, metrics.sidePadding)
            }
            if !songs.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.posterWidth), spacing: metrics.rowSpacing, alignment: .top)],
                          alignment: .leading, spacing: 24) {
                    ForEach(songs) { song in
                        SongCard(saved: AppleMusic.saved(song)) { MusicDeck.shared.play(songs.map(LibrarySong.init(catalog:)), startingAt: LibrarySong(catalog: song)) }
                    }
                }
                .padding(.horizontal, metrics.sidePadding)
            }
            if !episodes.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.posterWidth), spacing: metrics.rowSpacing, alignment: .top)],
                          alignment: .leading, spacing: 24) {
                    ForEach(episodes) { PodcastEpisodeCard(episode: $0, opensPlayer: false) }
                }
                .padding(.horizontal, metrics.sidePadding)
            }
            if !shows.isEmpty {
                RowHeader(symbol: "sparkles", title: "New shows", color: .mint)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.posterWidth), spacing: metrics.rowSpacing, alignment: .top)],
                          alignment: .leading, spacing: 24) {
                    ForEach(shows) { show in
                        Button { openShow = show } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                CoverArt(url: show.artwork, size: metrics.posterWidth)
                                Text(show.title).font(.kid(15)).foregroundStyle(.white).lineLimit(2)
                                    .frame(width: metrics.posterWidth, alignment: .leading)
                            }
                        }
                        .buttonStyle(BouncyButtonStyle())
                    }
                }
                .padding(.horizontal, metrics.sidePadding)
            }
        }
        .padding(.bottom, 20)
    }

    private var micButton: some View {
        Button {
            if listener.isOn { listener.stop() } else { Task { await listen() } }
        } label: {
            Image(systemName: listener.status == .gettingReady ? "speaker.wave.2.fill" : listening ? "waveform" : "mic.fill")
                .font(.system(size: 40, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 96, height: 96)
                .background(Circle().fill(LinearGradient(colors: [.coral, .grape], startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(Circle().stroke(.white, lineWidth: 4))
                .scaleEffect(listening ? 1 + listener.level * 0.35 : 1)
                .animation(.spring(response: 0.2, dampingFraction: 0.5), value: listener.level)
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(listener.isOn ? "Done talking" : "Talk")
    }

    private func listen() async {
        Speaker.shared.stop()
        // A clean page, so the kid sees it's listening again.
        (episodes, shows, heard) = ([], [], "")
        songs = []
        await listener.start { words in
            heard = words
            Task { await search(words) }
        }
    }

    private func search(_ words: String) async {
        guard !words.isEmpty else { return }
        if music {
            songs = await AppleMusic.shared.searchSongs(words)
            searched = true
            Speaker.shared.say(songs.isEmpty ? .notFound : (songs.count == 1 ? .foundOne : .foundMany))
            return
        }
        episodes = PodcastEpisode.match(words, in: library.all)
        shows = []
        if episodes.isEmpty {
            shows = await PodcastDirectory.search(words, kidsOnly: true)
        }
        searched = true
        if episodes.count == 1 || (episodes.isEmpty && shows.count == 1) {
            Speaker.shared.say(.foundOne)
        } else if episodes.isEmpty && shows.isEmpty {
            Speaker.shared.say(.notFound)
        } else {
            Speaker.shared.say(.foundMany)
        }
    }
}

/// Hands the screen's sizes to what's inside. This page reads them itself, so it can't see them on its own.
private struct MetricsHere<Content: View>: View {
    @Environment(\.kidMetrics) private var metrics
    @ViewBuilder let content: (KidMetrics) -> Content

    var body: some View { content(metrics) }
}
