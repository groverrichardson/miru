import SwiftUI

/// Search the server first, then Plex's catalog for things you don't have yet.
struct GrownUpSearchView: View {
    @Environment(Session.self) private var session
    @Environment(WatchlistStore.self) private var watchlist
    @State private var text = ""
    @State private var found: [PlexItem] = []
    @State private var elsewhere: [WishItem] = []
    @State private var searching = false
    @FocusState private var fieldFocused: Bool
    /// The last few searches on this device, newest first, one per line.
    @AppStorage("marquee.search.recent") private var recentText = ""
    private var recent: [String] { recentText.split(separator: "\n").map(String.init) }

    var body: some View {
        GeometryReader { proxy in
            let width = Marquee.grid(for: proxy.size.width).posterWidth
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if text.trimmingCharacters(in: .whitespaces).isEmpty {
                        emptyState
                    }
                    if !titles.isEmpty {
                        grid("On Your Server", width: width, columns: Marquee.grid(for: proxy.size.width).columns.count) {
                            ForEach(titles) { item in
                                NavigationLink(value: MarqueeLink.server(item)) { MarqueePoster(item: item, width: width) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    if !videos.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ShelfHeader(title: "YouTube")
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12, alignment: .top)], spacing: 20) {
                                ForEach(videos) { video in
                                    NavigationLink(value: MarqueeLink.server(video)) { MarqueeVideoCard(video: video) }
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }
                    if !episodes.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ShelfHeader(title: "Episodes")
                            ForEach(episodes) { episode in
                                EpisodeRow(episode: episode, stillWidth: proxy.size.width < 500 ? 140 : 220)
                                    .padding(.horizontal, 20)
                            }
                        }
                    }
                    if !elsewhere.isEmpty {
                        grid("Not on the Server", width: width, columns: Marquee.grid(for: proxy.size.width).columns.count) {
                            ForEach(elsewhere) { item in
                                NavigationLink(value: MarqueeLink.catalog(item)) { WatchlistCard(item: item, width: width) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                    if searching && found.isEmpty && elsewhere.isEmpty {
                        MiruLoading().frame(height: 1)
                    } else if !text.isEmpty && !searching && found.isEmpty && elsewhere.isEmpty {
                        ContentUnavailableView.search(text: text).padding(.top, 40)
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .navigationTitle("Search")
        .marqueeBackground()
        // Always showing, not tucked away until you pull the page down.
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows, episodes, videos")
        .searchFocused($fieldFocused)
        .onAppear { if text.isEmpty { fieldFocused = true } }
        .task(id: text) {
            let query = text.trimmingCharacters(in: .whitespaces)
            guard query.count >= 2 else {
                found = []
                elsewhere = []
                return
            }
            // Wait for a pause in typing before asking.
            try? await Task.sleep(for: .milliseconds(300))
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

    /// Before anything is typed: recent searches to tap again, or a short hint.
    @ViewBuilder
    private var emptyState: some View {
        if recent.isEmpty {
            ContentUnavailableView("Search Miru", systemImage: "magnifyingglass",
                                   description: Text("Find movies, shows and episodes on your server, and things you don't have yet."))
                .padding(.top, 60)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    ShelfHeader(title: "Recent Searches")
                    Spacer()
                    Button("Clear") { recentText = "" }
                        .font(.subheadline)
                        .foregroundStyle(Marquee.gold)
                        .padding(.trailing, 20)
                }
                ForEach(recent, id: \.self) { query in
                    Button { text = query } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath").foregroundStyle(Marquee.faint)
                            Text(query).foregroundStyle(.white)
                            Spacer()
                        }
                        .font(.body)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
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

    private func grid<Content: View>(_ title: String, width: CGFloat, columns: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: title)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: 12), count: columns), spacing: 20) {
                content()
            }
            .padding(.horizontal, 20)
        }
    }
}

/// A YouTube video: its own wide picture, whole, with the name underneath.
private struct MarqueeVideoCard: View {
    @Environment(MarqueeNav.self) private var nav
    @Environment(Session.self) private var session
    let video: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            FillPicture(path: video.thumb ?? video.widePath)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if let progress = nav.progress(of: video) { ThinProgress(progress: progress).padding(6) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(video.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .contentShape(Rectangle())
        .contextMenu {
            startOverMenuItem(for: video, nav: nav, session: session)
            watchedMenuItems(for: video, nav: nav, session: session)
            listMenuItems(for: video, nav: nav, session: session)
        }
    }
}
