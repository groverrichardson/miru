import SwiftUI

/// Search the server first, then Plex's catalog for things you don't have yet.
/// Type with the on-screen keys, or hold the remote's mic button and say it.
struct TVGrownUpSearch: View {
    @Environment(Session.self) private var session
    @State private var text = ""
    @State private var found: [PlexItem] = []
    @State private var elsewhere: [WishItem] = []
    @State private var searching = false
    /// The last few searches on this TV, newest first, one per line (same setting name as the phone).
    @AppStorage("marquee.search.recent") private var recentText = ""
    private var recent: [String] { recentText.split(separator: "\n").map(String.init) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if text.trimmingCharacters(in: .whitespaces).isEmpty && !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 20) {
                        HStack(spacing: 30) {
                            Text("Recent Searches").font(.title3.weight(.bold)).foregroundStyle(.white)
                            Button("Clear") { recentText = "" }.font(.callout)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 24) {
                                ForEach(recent, id: \.self) { query in
                                    Button { text = query } label: {
                                        Label(query, systemImage: "clock.arrow.circlepath").font(.callout.weight(.semibold))
                                    }
                                }
                            }
                            .padding(.vertical, 20)
                        }
                        .scrollClipDisabled()
                    }
                    .padding(.horizontal, TVG.side)
                    .focusSection()
                }
                if !titles.isEmpty {
                    TVGRow(title: "On Your Server") { ForEach(titles) { TVGPosterLink(item: $0) } }
                }
                if !videos.isEmpty {
                    TVGRow(title: "YouTube") { ForEach(videos) { TVGVideoLink(video: $0) } }
                }
                if !episodes.isEmpty {
                    TVGRow(title: "Episodes") { ForEach(episodes) { TVEpisodeCard(episode: $0) } }
                }
                if !elsewhere.isEmpty {
                    TVGRow(title: "Not on the Server") { ForEach(elsewhere) { TVWatchlistCard(item: $0) } }
                }
                if searching && found.isEmpty && elsewhere.isEmpty {
                    MiruLoading().frame(height: 1)
                } else if !text.isEmpty && !searching && found.isEmpty && elsewhere.isEmpty {
                    Text("Nothing found for “\(text)”.").font(.headline).foregroundStyle(Marquee.dim).frame(maxWidth: .infinity).padding(.top, 60)
                }
            }
            .padding(.vertical, 20)
        }
        .searchable(text: $text, prompt: "Movies, shows, episodes, videos")
        .onChange(of: text) { TVSearchKeyboard.wasUsed = true }
        .task(id: text) {
            let query = text.trimmingCharacters(in: .whitespaces)
            guard query.count >= 2 else {
                found = []
                elsewhere = []
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            searching = true
            // Plex counts YouTube videos as movies, so there's room for both.
            async let server = (try? await session.api.search(query, limit: 60)) ?? []
            async let catalog = (try? await PlexDiscoverAPI(userToken: session.userToken).search(query, limit: 20)) ?? []
            let serverHits = session.visible(await server)
            await session.noteVideos(in: serverHits)
            guard !Task.isCancelled else { return }
            found = serverHits
            let owned = Set(serverHits.compactMap(\.guid)).union(session.catalog.compactMap(\.guid))
            let catalogHits = await catalog
            guard !Task.isCancelled else { return }
            elsewhere = catalogHits.filter { !owned.contains($0.guid) && $0.thumb != nil }
            searching = false
            if !found.isEmpty || !elsewhere.isEmpty { remember(query) }
        }
    }

    private func remember(_ query: String) {
        let kept = recent.filter { $0.caseInsensitiveCompare(query) != .orderedSame }
        recentText = ([query] + kept).prefix(8).joined(separator: "\n")
    }

    private var titles: [PlexItem] { found.filter { ($0.isMovie || $0.isShow) && !session.isVideo($0) } }
    /// YouTube videos have wide pictures, so they get their own cards.
    private var videos: [PlexItem] { found.filter { !$0.isEpisode && session.isVideo($0) } }
    private var episodes: [PlexItem] { Array(found.filter(\.isEpisode).prefix(20)) }
}

/// A YouTube video: its own wide picture, whole, with the name underneath.
private struct TVGVideoLink: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let video: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: MarqueeLink.server(video)) { TVGWide(item: video, width: 400, still: true) }
                .buttonStyle(TVGFocus(corner: 16))
                .accessibilityLabel(video.title)
                .contextMenu {
                    startOverMenuItem(for: video, nav: nav, session: session)
                    watchedMenuItems(for: video, nav: nav, session: session)
                    listMenuItems(for: video, nav: nav, session: session)
                }
            Text(video.title)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(width: 400, alignment: .topLeading)
        }
    }
}
