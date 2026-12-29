import AVKit
import GoogleCast
import Observation
import SwiftUI

/// Episodes for the family's shows, fetched once and kept while the app is open.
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
        if !found.isEmpty || episodes[show.id] == nil { episodes[show.id] = found }
    }

    func loadAll(_ shows: [PodcastShow]) async {
        await withTaskGroup(of: Void.self) { group in
            for show in shows { group.addTask { await self.load(show) } }
        }
    }

    /// The show an episode is from: the ones that came with the playlists, the chart, or Apple's directory.
    func show(for episode: PodcastEpisode) async -> PodcastShow? {
        if let known = (StorySeed.all.flatMap(\.shows) + chart).first(where: { $0.id == episode.showID }) { return known }
        return await PodcastDirectory.show(id: episode.showID)
    }

    func loadChart() async {
        guard chart.isEmpty else { return }
        chart = await PodcastDirectory.kidsChart()
    }

    /// Every episode we know about, for voice search.
    var all: [PodcastEpisode] { episodes.values.flatMap { $0 } }
}

/// The Listen tab: the queue, the family's podcasts and new shows to find.
struct ListenView: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    @AppStorage("listen.mode") private var mode: Mode = .podcasts
    private var player: ListenPlayer { .shared }
    private var library: ListenLibrary { .shared }

    /// The family's shows, and the ones this kid's own playlists are made of.
    private var shows: [PodcastShow] {
        let family = model.rules.podcasts, have = Set(family.map(\.id))
        let listened = Set(HubStore.shared.storyLists(for: session.user.uuid).flatMap(\.episodes).map(\.showID))
        var seen = Set<String>()
        return family + StorySeed.all.flatMap(\.shows).filter { listened.contains($0.id) && !have.contains($0.id) && seen.insert($0.id).inserted }
    }
    private var favorites: [PodcastEpisode] { model.rules.rules(for: session.user.uuid).shownFavorites }
    private var newShows: [PodcastShow] {
        let have = Set(shows.map(\.id))
        return library.chart.filter { !have.contains($0.id) }
    }

    private var queueSide: KidQueueRow.Side {
        return mode == .music ? .music : .podcasts
    }

    var body: some View {
        VStack(spacing: 0) {
        // Kids find the queue here, first on the page, in the same spot on both sides.
        if session.isKid { KidQueueRow(side: queueSide).id(queueSide) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: metrics.roomy ? 34 : 26) {
                HStack(spacing: 10) {
                    modeButton(.podcasts, "Podcasts", symbol: "waveform", color: .skyBlue)
                    modeButton(.music, "Music", symbol: "music.note", color: .bubblegum)
                    Spacer()
                    SpeakerButtons()
                }
                .padding(.horizontal, metrics.sidePadding)

                if mode == .music { MusicSection() } else { podcastContent }
            }
            .padding(.top, 4)
            .padding(.bottom, 130)
        }
        }
        .task(id: shows.map(\.id)) {
            await library.loadAll(shows)
        }
        .task { await library.loadChart() }
        .onAppear { ListenPlayer.setUpCasting() }
    }

    enum Mode: String { case podcasts, music }

    private func modeButton(_ value: Mode, _ title: String, symbol: String, color: Color) -> some View {
        Button { mode = value } label: {
            PictureLabel(symbol: symbol, color: color, size: metrics.roomy ? 56 : 48, wide: true, selected: mode == value)
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(title)
        .accessibilityAddTraits(mode == value ? .isSelected : [])
    }

    @ViewBuilder private var podcastContent: some View {
                StoryListRow(part: session.isKid ? .mine : .all)

                if !session.isKid { upNextRow }

                if !favorites.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            RowHeader(symbol: "star.fill", title: "My Favorites", color: .sunshine)
                            Button { player.playLooping(favorites); player.showingPlayer = true } label: {
                                PictureLabel(symbol: "repeat", color: .sunshine, size: 48)
                            }
                            .buttonStyle(BouncyButtonStyle())
                            .accessibilityLabel("Play them all")
                        }
                        PodcastEpisodeRow(episodes: favorites)
                    }
                }

                ForEach(shows) { show in
                    VStack(alignment: .leading, spacing: 14) {
                        NavigationLink(value: show) { ShowHeader(show: show) }
                            .buttonStyle(BouncyButtonStyle())
                        let episodes = library.episodes(for: show)
                        if episodes.isEmpty {
                            ProgressView().tint(.white).padding(.horizontal, metrics.sidePadding)
                        } else {
                            PodcastEpisodeRow(episodes: Array(episodes.prefix(15)))
                        }
                    }
                }

                if shows.isEmpty {
                    Text(library.chart.isEmpty && Edition.isPublic ? "No podcasts yet. Ask a grown-up to add one!" : "No podcasts yet. Find one below!")
                        .font(.kid(22, .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, metrics.sidePadding)
                }

                if !newShows.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        RowHeader(symbol: "sparkles", title: "Find New Shows", color: .mint)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                                ForEach(newShows) { show in
                                    NavigationLink(value: show) {
                                        VStack(alignment: .leading, spacing: 8) {
                                            CoverArt(url: show.artwork, size: metrics.posterWidth)
                                            Text(show.title)
                                                .font(.kid(metrics.roomy ? 18 : 15))
                                                .foregroundStyle(.white)
                                                .lineLimit(2)
                                                .frame(width: metrics.posterWidth, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(BouncyButtonStyle())
                                }
                            }
                            .padding(.horizontal, metrics.sidePadding)
                        }
                    }
                }

                if session.isKid { StoryListRow(part: .new) }
    }

    /// What plays after the current episode. Tap one to play it now.
    private var upNextRow: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                RowHeader(symbol: "list.bullet", title: "Up Next", color: .grape)
                if player.current != nil {
                Button { player.showingPlayer = true } label: {
                    IconBubble(symbol: "arrow.up.arrow.down", color: .grape, size: 48)
                }
                .buttonStyle(BouncyButtonStyle())
                .accessibilityLabel("Open the player")
                }
            }
            if player.upNext.isEmpty {
                Text("Nothing yet. Tap + on any episode to add it.")
                    .font(.kid(metrics.roomy ? 20 : 17, .bold)).foregroundStyle(.white.opacity(0.7)).padding(.horizontal, metrics.sidePadding)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: metrics.rowSpacing) {
                    ForEach(Array(player.upNext.enumerated()), id: \.element.id) { offset, episode in
                        Button { player.playNow(episode); player.showingPlayer = true } label: {
                            CoverArt(url: episode.artwork, size: metrics.roomy ? 130 : 96)
                        }
                        .buttonStyle(BouncyButtonStyle())
                        .accessibilityLabel("\(offset + 1). \(episode.title)")
                    }
                }
                .padding(.horizontal, metrics.sidePadding)
                .padding(.vertical, 4)
            }
        }
    }
}

/// A show's name and picture at the top of its row.
private struct ShowHeader: View {
    @Environment(\.kidMetrics) private var metrics
    let show: PodcastShow

    var body: some View {
        HStack(spacing: 12) {
            CoverArt(url: show.artwork, size: metrics.headerSize * 1.6, corner: 10)
            Text(show.title)
                .font(.kid(metrics.headerSize))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Image(systemName: "chevron.right")
                .font(.system(size: metrics.headerSize * 0.6, weight: .heavy))
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(.horizontal, metrics.sidePadding)
    }
}

/// A sideways row of episode covers.
struct PodcastEpisodeRow: View {
    @Environment(\.kidMetrics) private var metrics
    let episodes: [PodcastEpisode]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                ForEach(episodes) { PodcastEpisodeCard(episode: $0) }
            }
            .padding(.horizontal, metrics.sidePadding)
            .padding(.bottom, 6)
        }
    }
}

/// One episode. The cover and the play button play it now and open the player; the play
/// button turns into pause while it's on. + puts it in Up Next. The star saves a favorite.
struct PodcastEpisodeCard: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    let episode: PodcastEpisode
    /// Off inside voice search, which covers the screen the player opens over.
    var opensPlayer = true
    private var player: ListenPlayer { .shared }

    private func playIt() {
        player.playNow(episode)
        if opensPlayer { player.showingPlayer = true }
    }

    var body: some View {
        let size = metrics.posterWidth
        let isOn = player.isCurrent(episode)
        let playing = isOn && player.isPlaying
        let starred = model.rules.isFavorite(episode, profileUUID: session.user.uuid)
        VStack(alignment: .leading, spacing: 8) {
            Button(action: playIt) {
                CoverArt(url: episode.artwork, size: size)
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.sunshine, lineWidth: isOn ? 4 : 0))
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("Play \(episode.title)")

            HStack(spacing: 8) {
                Button {
                    if isOn && player.isPlaying { player.pause() } else { playIt() }
                } label: {
                    ZStack {
                        Circle().fill(.white)
                        if isOn && player.isLoading {
                            ProgressView().tint(Color.ink)
                        } else {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 18, weight: .heavy))
                                .foregroundStyle(Color.ink)
                        }
                    }
                    .frame(width: 44, height: 44)
                }
                .accessibilityLabel(playing ? "Pause \(episode.title)" : "Play \(episode.title)")
                PlusButton(thing: .episodes([episode]), name: episode.title, size: 44, showsShow: opensPlayer)
                Button { model.rules.toggleFavorite(episode, profileUUID: session.user.uuid) } label: {
                    Image(systemName: starred ? "star.fill" : "star")
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(Color.sunshine)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(.white.opacity(0.18)))
                }
                .accessibilityLabel(starred ? "Unstar" : "Star \(episode.title)")
            }
            .buttonStyle(BouncyButtonStyle())

            Text(episode.title)
                .font(.kid(metrics.roomy ? 17 : 14))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(width: size, alignment: .topLeading)
        }
    }
}

/// All of one show's episodes, plus a button to add the show if it's new to the family.
struct ShowPage: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss
    let show: PodcastShow
    private var library: ListenLibrary { .shared }
    private var have: Bool { model.rules.podcasts.contains { $0.id == show.id } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .center, spacing: 18) {
                        CoverArt(url: show.artwork, size: metrics.roomy ? 180 : 120)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(show.title).font(.kid(metrics.roomy ? 32 : 24)).foregroundStyle(.white)
                            if !library.episodes(for: show).isEmpty {
                                HStack(spacing: 12) {
                                    PlusButton(thing: .episodes(library.episodes(for: show)), name: show.title, size: 54, whole: true)
                                    Text("\(library.episodes(for: show).count) episodes").font(.kid(17, .bold)).foregroundStyle(.white.opacity(0.7))
                                }
                            }
                            if !have {
                                Button {
                                    var added = show
                                    added.addedBy = session.isKid ? session.user.title : nil
                                    model.rules.addPodcast(added)
                                } label: {
                                    Label("Add to my shows", systemImage: "plus.circle.fill")
                                        .font(.kid(20))
                                        .lineLimit(1)
                                        .fixedSize()
                                        .foregroundStyle(Color.ink)
                                        .padding(.horizontal, 16).frame(height: 48)
                                        .background(Capsule().fill(Color.mint))
                                }
                                .buttonStyle(BouncyButtonStyle())
                            }
                        }
                    }
                    .padding(.top, 80)
                    .padding(.horizontal, metrics.sidePadding)

                    let episodes = library.episodes(for: show)
                    if episodes.isEmpty {
                        MiruLoading().frame(height: 1)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.posterWidth), spacing: metrics.rowSpacing, alignment: .top)],
                                  alignment: .leading, spacing: 26) {
                            ForEach(episodes) { PodcastEpisodeCard(episode: $0) }
                        }
                        .padding(.horizontal, metrics.sidePadding)
                    }
                }
                .padding(.bottom, 130)
            }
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
        .task { await library.load(show) }
    }
}

/// Square podcast art with rounded corners. Pictures are kept once loaded, so rows that
/// redraw every second (the line-up while playing) don't keep starting over.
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
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .task(id: url) { image = await ArtCache.shared.image(url) }
    }
}

/// Podcast pictures, fetched once and shrunk to a sensible size.
actor ArtCache {
    static let shared = ArtCache()
    private let cache = NSCache<NSString, UIImage>()

    func image(_ address: String?) async -> UIImage? {
        // Many feeds send pictures 3000 dots wide. This host makes a small one when asked.
        guard let address = address.map({ $0.replacingOccurrences(of: "max-w=3000&max-h=3000", with: "max-w=600&max-h=600") }),
              let url = URL(string: address) else { return nil }
        if let saved = cache.object(forKey: address as NSString) { return saved }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let full = UIImage(data: data) else { return nil }
        let small = await full.byPreparingThumbnail(ofSize: CGSize(width: 600, height: 600)) ?? full
        cache.setObject(small, forKey: address as NSString)
        return small
    }
}

/// The Google speaker button and the AirPlay button side by side.
struct SpeakerButtons: View {
    var tint: UIColor = .white

    var body: some View {
        HStack(spacing: 14) {
            if let name = ListenPlayer.shared.castingTo {
                Text("On \(name)")
                    .font(.kid(15))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            CastButton(tint: tint).frame(width: 44, height: 44)
                .accessibilityLabel("Play on a Google speaker")
            ListenAirPlayButton(tint: tint).frame(width: 44, height: 44)
                .accessibilityLabel("Play on the Apple TV or another AirPlay speaker")
        }
    }
}

private struct CastButton: UIViewRepresentable {
    let tint: UIColor
    func makeUIView(context: Context) -> GCKUICastButton {
        let button = GCKUICastButton(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        button.tintColor = tint
        return button
    }
    func updateUIView(_ view: GCKUICastButton, context: Context) {}
}

struct ListenAirPlayButton: UIViewRepresentable {
    let tint: UIColor
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tint
        picker.activeTintColor = UIColor(Color.sunshine)
        picker.prioritizesVideoDevices = false
        return picker
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

/// The tucked-away player: what's on, play or pause, next. Tap it to open the player.
struct PodcastMiniBar: View {
    @Environment(\.kidMetrics) private var metrics
    private var player: ListenPlayer { .shared }

    var body: some View {
        if let current = player.current {
            HStack(spacing: 12) {
                Button { player.showingPlayer = true } label: {
                    HStack(spacing: 12) {
                        CoverArt(url: current.artwork, size: 52, corner: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(current.title).font(.kid(17)).foregroundStyle(.white).lineLimit(1)
                            Text(current.showTitle).font(.kid(13, .bold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open the player, \(current.title)")
                PlayPauseButton(size: 52)
                ControlButton(symbol: "forward.end.fill", size: 44) { player.next() }
                    .disabled(player.upNext.isEmpty && !player.repeats)
                    .opacity(player.upNext.isEmpty && !player.repeats ? 0.4 : 1)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 22).fill(Color(red: 0.12, green: 0.1, blue: 0.3).opacity(0.95)))
            .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
            .frame(maxWidth: 640)
            .padding(.horizontal, metrics.sidePadding)
        }
    }
}

/// Play, pause, or a spinner while the sound is on its way.
struct PlayPauseButton: View {
    var size: CGFloat = 56
    private var player: ListenPlayer { .shared }

    var body: some View {
        Button { player.togglePlay() } label: {
            ZStack {
                Circle().fill(.white)
                if player.isLoading {
                    ProgressView().tint(Color.ink)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: size * 0.42, weight: .heavy))
                        .foregroundStyle(Color.ink)
                }
            }
            .frame(width: size, height: size)
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
    }
}

struct ControlButton: View {
    let symbol: String
    private var spoken: String {
        switch symbol {
        case "play.fill": return "Play"
        case "pause.fill": return "Pause"
        case "forward.end.fill": return "Next"
        case "backward.end.fill": return "Back"
        case "gobackward.15": return "Back 15 seconds"
        default: return symbol
        }
    }
    var size: CGFloat = 56
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .heavy))
                .foregroundStyle(filled ? Color.ink : .white)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? Color.white : Color.white.opacity(0.16)))
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(spoken)
    }
}
