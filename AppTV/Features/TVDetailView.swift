import SwiftUI

/// One movie or one show: a huge play button first, everything else second.
struct TVDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    let item: PlexItem

    @State private var full: PlexItem?
    @State private var episodes: [PlexItem] = []
    /// Why there are no episodes to show.
    @State private var trouble: String?
    @State private var season: Int?
    @State private var pictureReady = false
    @Environment(\.displayScale) private var displayScale

    private var current: PlexItem { full ?? item }

    private var seasons: [Int] {
        Array(Set(episodes.compactMap(\.parentIndex))).sorted()
    }

    /// Where a kid should pick up: the one they're in the middle of, else the first one not seen yet.
    private var nextEpisode: PlexItem? {
        episodes.first { $0.progress != nil } ?? episodes.first { !$0.isWatched } ?? episodes.first
    }

    var body: some View {
        ZStack {
            PlexPicture(path: current.backdropPath, width: 1920, height: 1080)
                .ignoresSafeArea()
            LinearGradient(
                colors: [.skyBottom.opacity(0.2), .skyBottom.opacity(0.75), .skyBottom],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    Spacer(minLength: current.isShow ? 260 : 520)
                    Text(current.title)
                        .font(.kid(76))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .shadow(radius: 8)
                        .padding(.horizontal, TV.side)
                    if let score = current.commonSense {
                        KidCommonSense(score: score, size: 36).padding(.horizontal, TV.side)
                    }
                    HStack(spacing: 34) {
                        TVPill(symbol: "play.fill", label: playLabel, action: playMain)
                            // Never disabled: the remote would land on the next button while the episodes load.
                            .opacity(current.isShow && episodes.isEmpty ? 0.6 : 1)
                        if let started {
                            TVPill(symbol: "arrow.counterclockwise", label: "Start from the beginning", color: .sunshine) {
                                router.play(started, session: session, startOver: true)
                            }
                        }
                        if let summary = current.summary, !summary.isEmpty {
                            TVPill(symbol: "speaker.wave.2.fill", label: "Read it to me", color: .skyBlue) {
                                Speaker.shared.say("\(current.title). \(summary)")
                            }
                        }
                    }
                    .padding(.horizontal, TV.side)
                    .focusSection()
                    if current.isShow { episodeSection }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 60)
            }
        }
        .tvLoadingCover(ready: pictureReady)
        .task {
            await TVPrefetch.wait([TVPrefetch.url(item.backdropPath, 1920, 1080, session, scale: displayScale)])
            pictureReady = true
        }
        .task { await load() }
        .onChange(of: router.refreshTick) { Task { await load() } }
        .onDisappear { Speaker.shared.stop() }
    }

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
        VStack(alignment: .leading, spacing: 10) {
            if let trouble {
                Text(trouble).font(.kid(38)).foregroundStyle(.white).padding(.horizontal, TV.side)
            }
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 26) {
                        ForEach(seasons, id: \.self) { number in
                            Button { season = number } label: {
                                // A year season ("2024") grows into a pill. Short numbers stay round.
                                Text(verbatim: SeasonNumber.label(number))
                                    .font(.kid(40))
                                    .lineLimit(1)
                                    .fixedSize()
                                    .foregroundStyle(season == number ? Color.ink : .white)
                                    .padding(.horizontal, 22)
                                    .frame(minWidth: 96, minHeight: 96, maxHeight: 96)
                                    .background(Capsule().fill(season == number ? Color.sunshine : Color.white.opacity(0.18)))
                            }
                            .buttonStyle(TVFocusStyle(corner: 48, scale: 1.12))
                            .accessibilityLabel(SeasonNumber.spoken(number))
                        }
                    }
                    .padding(.horizontal, TV.side)
                    .padding(.vertical, 22)
                }
                .scrollClipDisabled()
                .focusSection()
            }
            TVRow {
                EmptyView()
            } content: {
                ForEach(episodes.filter { $0.parentIndex == season }) { episode in
                    TVPlayCard(item: episode, title: episode.title, number: episode.index ?? 0) {
                        router.play(episode, session: session)
                    }
                }
            }
            .focusSection()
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
