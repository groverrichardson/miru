import SwiftUI

/// One movie or one show: a huge play button first, everything else second.
struct DetailView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss
    let item: PlexItem

    @State private var full: PlexItem?
    @State private var episodes: [PlexItem] = []
    /// Why there are no episodes to show.
    @State private var trouble: String?
    @State private var season: Int?

    private var current: PlexItem { full ?? item }

    private var seasons: [Int] {
        Array(Set(episodes.compactMap(\.parentIndex))).sorted()
    }

    /// Where a kid should pick up: the one they're in the middle of, else the first one not seen yet.
    private var nextEpisode: PlexItem? {
        episodes.first { $0.progress != nil } ?? episodes.first { !$0.isWatched } ?? episodes.first
    }

    var body: some View {
        GeometryReader { page in
        ZStack(alignment: .topLeading) {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    hero(available: page.size.height)
                    if current.isShow { episodeSection }
                }
                .padding(.bottom, 60)
            }
            .ignoresSafeArea(edges: .top)
            Button { dismiss() } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 28, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: metrics.navButton, height: metrics.navButton)
                    .background(Circle().fill(.white))
                    .shadow(radius: 8)
            }
            .buttonStyle(BouncyButtonStyle())
            .padding(.leading, metrics.sidePadding)
            .padding(.top, 8)
            .accessibilityLabel("Back")
        }
        }
        .toolbar(.hidden, for: .navigationBar)
        .showsWhenReady(full != nil, kid: true)
        .task { await load() }
        .onChange(of: router.refreshTick) { Task { await load() } }
        .onDisappear { Speaker.shared.stop() }
    }

    /// A movie has nothing below it, so its picture fills most of the page. A show leaves room for episodes.
    /// `available` is the height this page actually has, which changes when the window does.
    private func heroHeight(_ available: CGFloat) -> CGFloat {
        current.isShow ? min(metrics.roomy ? 520 : 430, available * 0.5) : available * 0.82
    }

    private func hero(available: CGFloat) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = heroHeight(available)
            ZStack(alignment: .bottomLeading) {
                PlexPicture(path: current.backdropPath, width: width, height: height)
                LinearGradient(colors: [.clear, .skyBottom.opacity(0.75), .skyTop], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 16) {
                    Text(current.title)
                        .font(.kid(metrics.roomy ? 44 : 32))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .shadow(radius: 6)
                        // Long-press the title for the grown-up watched / unwatched option.
                        .parentWatchMenu(current)
                    if let score = current.commonSense { KidCommonSense(score: score, size: metrics.roomy ? 24 : 18) }
                    HStack(spacing: 14) { playButton; startOverButton; readButton }
                }
                .padding(.horizontal, metrics.sidePadding)
                .padding(.bottom, 18)
            }
        }
        .frame(height: heroHeight(available))
    }

    private var playButton: some View {
        Button(action: playMain) { PictureLabel(symbol: "play.fill", color: .mint, size: bigButton, wide: true).shadow(color: Color.mint.opacity(0.6), radius: 14, y: 4) }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel(playLabel)
            .disabled(current.isShow && episodes.isEmpty)
    }

    @ViewBuilder
    private var startOverButton: some View {
        if let started {
            Button { router.play(started, session: session, startOver: true) } label: {
                PictureLabel(symbol: "arrow.counterclockwise", color: .sunshine, size: bigButton)
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("Start from the beginning")
        }
    }

    @ViewBuilder
    private var readButton: some View {
        if let summary = current.summary, !summary.isEmpty {
            Button { Speaker.shared.say("\(current.title). \(summary)") } label: {
                IconBubble(symbol: "speaker.wave.2.fill", color: .skyBlue, size: bigButton)
            }
            .buttonStyle(BouncyButtonStyle())
            .accessibilityLabel("Read it to me")
        }
    }

    private var bigButton: CGFloat { metrics.roomy ? 84 : 68 }

    /// What the big button plays, when it was ever started.
    private var started: PlexItem? {
        guard let main = current.isShow ? nextEpisode : current, main.wasStarted else { return nil }
        return main
    }

    private var playLabel: String {
        if current.isShow {
            guard let next = nextEpisode else { return "Play" }
            return next.progress != nil ? "Keep Watching" : "Play"
        }
        return current.progress != nil ? "Keep Watching" : "Play"
    }

    private func playMain() {
        if current.isShow {
            if let next = nextEpisode { router.play(next, session: session) }
        } else {
            router.play(current, session: session)
        }
    }

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let trouble {
                Text(trouble).font(.kid(22)).foregroundStyle(.white).padding(.horizontal, metrics.sidePadding)
            }
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(seasons, id: \.self) { number in
                            Button { season = number } label: {
                                // A year season ("2024") grows into a pill. Short numbers stay round.
                                Text(verbatim: SeasonNumber.label(number))
                                    .font(.kid(26))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(season == number ? Color.ink : .white)
                                    .padding(.horizontal, 14)
                                    .frame(minWidth: 62, minHeight: 62, maxHeight: 62)
                                    .background(Capsule().fill(season == number ? Color.sunshine : Color.panel))
                            }
                            .buttonStyle(BouncyButtonStyle())
                            .accessibilityLabel(SeasonNumber.spoken(number))
                        }
                    }
                    .padding(.horizontal, metrics.sidePadding)
                }
            }
            let shown = episodes.filter { $0.parentIndex == season }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: metrics.roomy ? 250 : 160), spacing: metrics.rowSpacing)], spacing: 20) {
                ForEach(shown) { episode in
                    Button { router.play(episode, session: session) } label: {
                        EpisodeTile(episode: episode)
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .parentWatchMenu(episode)
                }
            }
            .padding(.horizontal, metrics.sidePadding)
        }
    }

    private func load() async {
        if let fresh = try? await session.api.metadata(ratingKey: item.ratingKey) { full = fresh }
        guard item.isShow else { return }
        // Keeps asking for about five minutes, and says so, so a kid never sits in front of an empty page.
        for tries in 0..<20 {
            if let found = await session.episodes(of: item.ratingKey) {
                episodes = found
                trouble = found.isEmpty ? "No episodes here yet." : nil
                break
            }
            if episodes.isEmpty { trouble = "Can't get the episodes right now. Still trying!" }
            try? await Task.sleep(for: .seconds(min(15, 2 + tries * 2)))
            guard !Task.isCancelled else { return }
        }
        if full == nil, let fresh = try? await session.api.metadata(ratingKey: item.ratingKey) { full = fresh }
        if season == nil || !seasons.contains(season ?? -1) {
            season = nextEpisode?.parentIndex ?? seasons.first
        }
    }
}

private struct EpisodeTile: View {
    let episode: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                PlexPicture(path: episode.thumb, width: proxy.size.width, height: proxy.size.width * 9 / 16)
                    .overlay(alignment: .topLeading) {
                        Text(verbatim: String(episode.index ?? 0))
                            .font(.kid(20))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(Color.ink)
                            .padding(.horizontal, 8)
                            .frame(minWidth: 38, minHeight: 38, maxHeight: 38)
                            .background(Capsule().fill(.white))
                            .padding(8)
                    }
                    .overlay(alignment: .topTrailing) {
                        if episode.isWatched {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white, Color.mint)
                                .padding(8)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if let progress = episode.progress { ProgressStripe(progress: progress).padding(8) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            Text(episode.title)
                .font(.kid(15, .bold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Episode " + String(episode.index ?? 0) + ", " + episode.title)
    }
}
