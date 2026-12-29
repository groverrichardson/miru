import Observation
import SwiftUI

/// Episodes for the family's shows, fetched once and kept while the app is open. Same as the phone.
@Observable
@MainActor
final class ListenLibrary {
    static let shared = ListenLibrary()

    private(set) var episodes: [String: [PodcastEpisode]] = [:]
    private(set) var chart: [PodcastShow] = []
    private var loading: Set<String> = []

    func episodes(for show: PodcastShow) -> [PodcastEpisode] { episodes[show.id] ?? [] }

    func load(_ show: PodcastShow, force: Bool = false) async {
        guard force || episodes[show.id] == nil, !loading.contains(show.id) else { return }
        loading.insert(show.id)
        let found = await PodcastFeedParser.episodes(for: show)
        loading.remove(show.id)
        if !found.isEmpty || episodes[show.id] == nil { episodes[show.id] = Array(found.prefix(80)) }
    }

    func loadAll(_ shows: [PodcastShow]) async {
        await withTaskGroup(of: Void.self) { group in
            for show in shows { group.addTask { await self.load(show) } }
        }
    }

    func loadChart() async {
        guard chart.isEmpty else { return }
        chart = await PodcastDirectory.kidsChart()
    }

    /// Every episode we know about, for search.
    var all: [PodcastEpisode] { episodes.values.flatMap { $0 } }
}

/// The Listen tab: Podcasts or Music, picked at the top. Podcasts has what's on, Up Next,
/// favorites, the family's shows and new shows to find.
struct TVListenView: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @AppStorage("listen.mode") private var mode: Mode = .podcasts
    @State private var query = ""
    @State private var foundEpisodes: [PodcastEpisode] = []
    @State private var foundShows: [PodcastShow] = []
    @State private var searching = false
    private var player: ListenPlayer { .shared }
    private var library: ListenLibrary { .shared }

    private var shows: [PodcastShow] { model.rules.podcasts }
    private var favorites: [PodcastEpisode] { model.rules.rules(for: session.user.uuid).shownFavorites }
    private var newShows: [PodcastShow] {
        let have = Set(shows.map(\.id))
        return library.chart.filter { !have.contains($0.id) }
    }

    enum Mode: String { case podcasts, music }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 24) {
                    modeButton(.podcasts, "Podcasts", symbol: "waveform", color: .skyBlue)
                    modeButton(.music, "Music", symbol: "music.note", color: .bubblegum)
                }
                .padding(.horizontal, TV.side)
                .padding(.top, 10)
                .focusSection()

                if mode == .music { TVMusicSection() } else { podcastContent }
            }
            .padding(.bottom, 60)
        }
        .task(id: shows.map(\.id)) { await library.loadAll(shows) }
        .task { await library.loadChart() }
    }

    private func modeButton(_ value: Mode, _ title: String, symbol: String, color: Color) -> some View {
        Button { mode = value } label: {
            TVPicture(symbol: symbol, color: color, wide: true, selected: mode == value)
        }
        .buttonStyle(TVFocusStyle(corner: 43, scale: 1.06))
        .accessibilityLabel(title)
        .accessibilityAddTraits(mode == value ? .isSelected : [])
    }

    @ViewBuilder private var podcastContent: some View {
        if player.current != nil {
            TVPodcastNowPlaying().padding(.horizontal, TV.side)
        }

        TVSearchField(prompt: "Find a podcast. Press, then hold the mic and say it", text: $query, searching: searching) {
            Task { await search() }
        }

        if !foundEpisodes.isEmpty {
            TVRow {
                TVRowHeader(symbol: "magnifyingglass", title: "Episodes", color: .skyBlue)
            } content: {
                ForEach(foundEpisodes) { TVPodcastEpisodeCard(episode: $0) }
            }
        }
        if !foundShows.isEmpty {
            showRow(title: "Shows", symbol: "magnifyingglass", color: .skyBlue, shows: foundShows)
        }

        if !player.upNext.isEmpty {
            TVRow {
                TVRowHeader(symbol: "list.bullet", title: "Up Next", color: .grape)
            } content: {
                ForEach(player.upNext) { TVPodcastEpisodeCard(episode: $0) }
            }
        }

        if !favorites.isEmpty {
            TVRow {
                HStack(spacing: 24) {
                    TVRowHeader(symbol: "star.fill", title: "My Favorites", color: .sunshine)
                    Button { player.playLooping(favorites); player.showingPlayer = true } label: {
                        Label("Play them all", systemImage: "repeat")
                            .font(.kid(26, .bold))
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.sunshine))
                    }
                    .buttonStyle(TVFocusStyle(corner: 40))
                    .padding(.leading, -TV.side + 10)
                }
            } content: {
                ForEach(favorites) { TVPodcastEpisodeCard(episode: $0) }
            }
        }

        ForEach(shows) { show in
            TVRow {
                NavigationLink(value: show) { TVShowHeader(show: show) }
                    .buttonStyle(TVFocusStyle(corner: 20, scale: 1.04))
                    .padding(.horizontal, TV.side - 16)
                    .accessibilityLabel("\(show.title), see all episodes")
            } content: {
                let episodes = library.episodes(for: show)
                if episodes.isEmpty {
                    MiruTraceLoader(size: 80).frame(width: TVPodcastEpisodeCard.size, height: TVPodcastEpisodeCard.size)
                } else {
                    ForEach(episodes.prefix(15)) { TVPodcastEpisodeCard(episode: $0) }
                }
            }
        }

        if shows.isEmpty {
            Text(library.chart.isEmpty && Edition.isPublic ? "No podcasts yet. Ask a grown-up to add one!" : "No podcasts yet. Find one below!")
                .font(.kid(34, .bold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, TV.side)
        }

        if !newShows.isEmpty {
            showRow(title: "Find New Shows", symbol: "sparkles", color: .mint, shows: newShows)
        }
    }

    private func showRow(title: String, symbol: String, color: Color, shows: [PodcastShow]) -> some View {
        TVRow {
            TVRowHeader(symbol: symbol, title: title, color: color)
        } content: {
            ForEach(shows) { show in
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink(value: show) { CoverArt(url: show.artwork, size: TVPodcastEpisodeCard.size, corner: 28) }
                        .buttonStyle(TVFocusStyle())
                        .accessibilityLabel(show.title)
                    Text(show.title)
                        .font(.kid(24, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .frame(width: TVPodcastEpisodeCard.size, alignment: .topLeading)
                }
            }
        }
    }

    /// Episodes the family's shows already have, then kids' shows from Apple's directory.
    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { foundEpisodes = []; foundShows = []; return }
        searching = true
        // Plain words anywhere in the name first, then the phone's looser match, which forgives
        // the extra or misheard words that come from saying it to the remote.
        let words = term.lowercased().split(separator: " ").map(String.init)
        let exact = library.all.filter { episode in
            let text = (episode.title + " " + episode.showTitle).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        foundEpisodes = Array((exact.isEmpty ? PodcastEpisode.match(term, in: library.all) : exact).prefix(30))
        foundShows = await PodcastDirectory.search(term, kidsOnly: true)
        searching = false
    }
}

/// A search box. Pressing it opens the TV keyboard, which has the remote's mic too.
struct TVSearchField: View {
    let prompt: String
    @Binding var text: String
    var searching = false
    let onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 20) {
            TextField(prompt, text: $text)
                .font(.kid(30, .bold))
                .onSubmit(onSubmit)
                .frame(maxWidth: 900)
            if searching { MiruTraceLoader(size: 50) }
        }
        .padding(.horizontal, TV.side)
    }
}

/// What's on, with a button into the full player.
struct TVPodcastNowPlaying: View {
    private var player: ListenPlayer { .shared }

    var body: some View {
        if let current = player.current {
            HStack(spacing: 30) {
                CoverArt(url: current.artwork, size: 130, corner: 20)
                VStack(alignment: .leading, spacing: 8) {
                    Text(player.isPlaying ? "Playing now" : (player.position() > 0 ? "Paused" : "Ready to play"))
                        .font(.kid(22, .bold)).foregroundStyle(Color.sunshine)
                    Text(current.title).font(.kid(32)).foregroundStyle(.white).lineLimit(1)
                    Text(current.showTitle).font(.kid(22, .bold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 20)
                TVRoundButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", size: 96, filled: true, loading: player.isLoading) {
                    player.togglePlay()
                }
                Button { player.showingPlayer = true } label: {
                    TVPicture(symbol: "chevron.up", color: .grape, size: 96, selected: false)
                }
                .buttonStyle(TVFocusStyle(corner: 48))
                .accessibilityLabel("Player")
            }
            .padding(24)
            .background(RoundedRectangle(cornerRadius: 34).fill(Color(red: 0.12, green: 0.1, blue: 0.3).opacity(0.95)))
            .focusSection()
        }
    }
}

/// A show's picture and name at the top of its row.
struct TVShowHeader: View {
    let show: PodcastShow

    var body: some View {
        HStack(spacing: 18) {
            CoverArt(url: show.artwork, size: 70, corner: 14)
            Text(show.title)
                .font(.kid(40))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Image(systemName: "chevron.right.circle.fill")
                .font(.system(size: 36, weight: .heavy))
                .foregroundStyle(Color.skyBlue)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// One episode. Pressing the cover plays it now and opens the player, or pauses it while it's on.
/// + puts it in Up Next. The star saves a favorite.
struct TVPodcastEpisodeCard: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    let episode: PodcastEpisode
    static let size: CGFloat = 270
    private var player: ListenPlayer { .shared }

    var body: some View {
        let isOn = player.isCurrent(episode)
        let playing = isOn && player.isPlaying
        let queued = player.isQueued(episode)
        let starred = model.rules.isFavorite(episode, profileUUID: session.user.uuid)
        VStack(alignment: .leading, spacing: 16) {
            Button {
                if playing { player.pause() } else { player.playNow(episode); player.showingPlayer = true }
            } label: {
                CoverArt(url: episode.artwork, size: Self.size, corner: 28)
                    .overlay {
                        if isOn {
                            ZStack {
                                Circle().fill(.white.opacity(0.92))
                                if player.isLoading {
                                    ProgressView().tint(Color.ink)
                                } else {
                                    Image(systemName: playing ? "pause.fill" : "play.fill")
                                        .font(.system(size: 34, weight: .heavy)).foregroundStyle(Color.ink)
                                }
                            }
                            .frame(width: 80, height: 80)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(Color.sunshine, lineWidth: isOn ? 6 : 0))
            }
            .buttonStyle(TVFocusStyle())
            .accessibilityLabel(playing ? "Pause \(episode.title)" : "Play \(episode.title)")

            HStack(spacing: 20) {
                // Checked only when it's really in Up Next. Playing one doesn't touch it.
                TVRoundButton(symbol: queued ? "checkmark" : "plus", size: 70, tint: queued ? .mint : .bubblegum) {
                    if queued {
                        if let at = player.upNext.firstIndex(where: { $0.id == episode.id }) { player.removeUpNext(at: [at]) }
                    } else {
                        player.add(episode)
                    }
                }
                .accessibilityLabel(queued ? "Take \(episode.title) out of Up Next" : "Add \(episode.title) to Up Next")
                TVRoundButton(symbol: starred ? "star.fill" : "star", size: 70, iconColor: .sunshine) {
                    model.rules.toggleFavorite(episode, profileUUID: session.user.uuid)
                }
                .accessibilityLabel(starred ? "Unstar \(episode.title)" : "Star \(episode.title)")
            }

            Text(episode.title)
                .font(.kid(24, .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: Self.size, alignment: .topLeading)
        }
    }
}

/// A round button: white and filled for the main one, see-through for the rest.
struct TVRoundButton: View {
    let symbol: String
    var size: CGFloat = 80
    var filled = false
    var loading = false
    var tint: Color? = nil
    var iconColor: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(tint ?? (filled ? Color.white : Color.white.opacity(0.18)))
                if loading {
                    ProgressView().tint(Color.ink)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: size * 0.4, weight: .heavy))
                        .foregroundStyle(iconColor ?? (filled || tint != nil ? Color.ink : .white))
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(TVFocusStyle(corner: size / 2, scale: 1.12))
    }
}

/// All of one show's episodes, plus a button to add the show if it's new to the family.
struct TVShowPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    let show: PodcastShow
    private var library: ListenLibrary { .shared }
    private var have: Bool { model.rules.podcasts.contains { $0.id == show.id } }
    private let columns = Array(repeating: GridItem(.fixed(TVPodcastEpisodeCard.size), spacing: 50, alignment: .top), count: 5)

    var body: some View {
        ZStack {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    HStack(spacing: 40) {
                        CoverArt(url: show.artwork, size: 260, corner: 30)
                        VStack(alignment: .leading, spacing: 20) {
                            Text(show.title).font(.kid(56)).foregroundStyle(.white).lineLimit(2)
                            if !show.author.isEmpty {
                                Text(show.author).font(.kid(28, .bold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                            }
                            if !have {
                                TVPill(symbol: "plus.circle.fill", label: "Add to my shows", color: .mint) {
                                    var added = show
                                    added.addedBy = session.isKid ? session.user.title : nil
                                    model.rules.addPodcast(added)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, TV.side)

                    let episodes = library.episodes(for: show)
                    if episodes.isEmpty {
                        MiruLoading().frame(height: 1)
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                            ForEach(episodes) { TVPodcastEpisodeCard(episode: $0) }
                        }
                        .padding(.horizontal, TV.side)
                    }
                }
                .padding(.vertical, 50)
            }
        }
        .task { await library.load(show) }
    }
}

/// The podcast player, full screen: what's on, big buttons, Up Next, and a moon button for the
/// sleep timer. Dark and dim enough for bedtime. Back tucks it away; the remote's play button
/// plays and pauses.
struct TVPodcastPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    private var player: ListenPlayer { .shared }
    private static let timerSteps: [Int?] = [nil, 15, 30, 45, 60]
    @State private var minutesSet: Int?
    @FocusState private var playFocused: Bool

    var body: some View {
        ZStack {
            Color(red: 0.03, green: 0.03, blue: 0.09).ignoresSafeArea()
            HStack(alignment: .top, spacing: 80) {
                nowPlaying.frame(width: 820)
                upNextList.frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 100)
            .padding(.top, 90)
            .opacity(0.9)
        }
        .onPlayPauseCommand { player.togglePlay() }
        .onAppear { playFocused = true }
    }

    private var sleepLabel: String {
        guard let at = player.sleepAt else { return "Off" }
        return "\(max(1, Int((at.timeIntervalSinceNow / 60).rounded(.up)))) min"
    }

    private var sleepButton: some View {
        Button {
            let set = player.sleepAt == nil ? nil : minutesSet
            let now = Self.timerSteps.firstIndex { $0 == set } ?? 0
            let next = Self.timerSteps[(now + 1) % Self.timerSteps.count]
            minutesSet = next
            player.setSleepTimer(minutes: next)
        } label: {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                HStack(spacing: 12) {
                    Image(systemName: player.sleepAt == nil ? "moon.zzz" : "moon.zzz.fill")
                    Text("Sleep timer: \(sleepLabel)").monospacedDigit()
                }
                .font(.kid(26))
                .foregroundStyle(player.sleepAt == nil ? .white.opacity(0.75) : Color.sunshine)
                .padding(.horizontal, 30)
                .frame(height: 70)
                .background(Capsule().fill(.white.opacity(0.1)))
            }
        }
        .buttonStyle(TVFocusStyle(corner: 35))
        .accessibilityLabel(player.sleepAt == nil ? "Sleep timer off" : "Sleep timer, \(sleepLabel)")
    }

    private var nowPlaying: some View {
        VStack(spacing: 26) {
            if let current = player.current {
                CoverArt(url: current.artwork, size: 400, corner: 40).opacity(0.85)
                Text(current.title)
                    .font(.kid(40))
                    .foregroundStyle(.white.opacity(0.9))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(current.showTitle)
                    .font(.kid(26, .bold))
                    .foregroundStyle(.white.opacity(0.55))
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    ProgressView(value: player.duration > 0 ? min(1, player.position() / player.duration) : 0)
                        .tint(.white.opacity(0.6))
                        .frame(maxWidth: 600)
                }
                HStack(spacing: 40) {
                    TVRoundButton(symbol: "backward.end.fill", size: 96) { player.previous() }
                        .accessibilityLabel("Back")
                    TVRoundButton(symbol: "gobackward.15", size: 96) { player.skip(-15) }
                        .accessibilityLabel("Back 15 seconds")
                    TVRoundButton(symbol: player.isPlaying ? "pause.fill" : "play.fill", size: 130, filled: true, loading: player.isLoading) {
                        player.togglePlay()
                    }
                    .focused($playFocused)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                    TVRoundButton(symbol: "forward.end.fill", size: 96) { player.next() }
                        .disabled(player.upNext.isEmpty && !player.repeats)
                        .opacity(player.upNext.isEmpty && !player.repeats ? 0.4 : 1)
                        .accessibilityLabel("Next")
                }
                sleepButton
                if player.repeats {
                    Label("Playing my favorites over and over", systemImage: "repeat")
                        .font(.kid(24, .bold))
                        .foregroundStyle(Color.sunshine.opacity(0.8))
                }
            } else {
                Image(systemName: "moon.stars.fill").font(.system(size: 150)).foregroundStyle(.white.opacity(0.5))
                Text("Pick something to listen to!").font(.kid(40)).foregroundStyle(.white.opacity(0.8))
                sleepButton
            }
        }
        .focusSection()
    }

    /// Up Next. Press one to play it now; hold to move it up or take it out.
    private var upNextList: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Up Next")
                .font(.kid(38))
                .foregroundStyle(.white.opacity(0.85))
            if player.upNext.isEmpty {
                Text(player.repeats ? "Starts over from the top." : "Press + under any episode to add it here.")
                    .font(.kid(28, .bold))
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(player.upNext.enumerated()), id: \.element.id) { offset, episode in
                            Button { player.playNow(episode) } label: {
                                HStack(spacing: 22) {
                                    CoverArt(url: episode.artwork, size: 100, corner: 16)
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(episode.title).font(.kid(28)).foregroundStyle(.white.opacity(0.9)).lineLimit(2)
                                        Text(episode.showTitle).font(.kid(20, .bold)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 22).fill(.white.opacity(0.06)))
                            }
                            .buttonStyle(TVFocusStyle(corner: 22, scale: 1.03))
                            .contextMenu {
                                Button("Play now", systemImage: "play.fill") { player.playNow(episode) }
                                if offset > 0 {
                                    Button("Move up", systemImage: "arrow.up") { player.moveUpNext(from: [offset], to: offset - 1) }
                                }
                                Button("Take out", systemImage: "minus.circle", role: .destructive) { player.removeUpNext(at: [offset]) }
                            }
                        }
                    }
                    .padding(20)
                }
                .scrollClipDisabled()
            }
        }
        .focusSection()
    }
}

/// Square art with rounded corners. Pictures are kept once loaded, so rows that redraw every
/// second (while playing) don't keep starting over. Same as the phone.
struct CoverArt: View {
    let url: String?
    let size: CGFloat
    var corner: CGFloat = 18
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color.grape.opacity(0.5)
                Image(systemName: "headphones").font(.system(size: size * 0.35, weight: .heavy)).foregroundStyle(.white.opacity(0.8))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: url) { image = await ArtCache.shared.image(url) }
    }
}

/// Podcast and song pictures, fetched once and shrunk to a sensible size.
actor ArtCache {
    static let shared = ArtCache()
    private let cache = NSCache<NSString, UIImage>()

    func image(_ address: String?) async -> UIImage? {
        guard let address, let url = URL(string: address) else { return nil }
        if let saved = cache.object(forKey: address as NSString) { return saved }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let full = UIImage(data: data) else { return nil }
        let small = await full.byPreparingThumbnail(ofSize: CGSize(width: 600, height: 600)) ?? full
        cache.setObject(small, forKey: address as NSString)
        return small
    }
}
