import Observation
import SwiftUI

struct GrownUpHomeView: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(MovieNightStore.self) private var movieNight
    @Environment(\.displayScale) private var displayScale
    @State private var model = GrownUpHomeModel()
    /// False until the first screen's pictures are in (or 2.5 seconds pass).
    @State private var picturesReady = false

    var body: some View {
        GeometryReader { proxy in
            let posterWidth = Marquee.posterWidth(for: proxy.size.width)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if !model.banner.isEmpty {
                        HeroCarousel(items: model.banner, wishes: Set(model.wishes.map(\.ratingKey)), width: proxy.size.width, insets: proxy.safeAreaInsets, paused: !picturesReady)
                    }
                    if !model.continueWatching.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ShelfHeader(title: "Continue Watching")
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 14) {
                                    ForEach(model.continueWatching) { item in
                                        Button { nav.play(item, session: session) } label: {
                                            MarqueeWideCard(item: item, width: posterWidth * 2.1)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu { continueMenu(item) }
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }
                    if !watchlist.items.isEmpty {
                        WatchlistShelf(posterWidth: posterWidth)
                    }
                    ForEach(model.shelves) { shelf in
                        PosterShelf(shelf: shelf, posterWidth: posterWidth)
                    }
                    if !model.loaded {
                        if model.shelves.isEmpty { MiruLoading().frame(height: 1) } else { MiruTraceLoader(size: 36).frame(maxWidth: .infinity) }
                    }
                }
                .padding(.bottom, 30)
            }
            // The backdrop spills past the sides, so the list mustn't trim it.
            .scrollClipDisabled()
            .ignoresSafeArea(edges: model.banner.isEmpty ? [] : .top)
            .overlay { if !picturesReady { MarqueeLoading() } }
            .task(id: "\(model.shelves.count)-\(model.loaded)") {
                // Also lets go when Home loaded with nothing to show, so it never sits on the loading screen.
                guard !picturesReady, !model.shelves.isEmpty || model.loaded else { return }
                await PictureCache.shared.prefetch(firstScreen(width: proxy.size.width, insets: proxy.safeAreaInsets, posterWidth: posterWidth))
                withAnimation(.easeOut(duration: 0.25)) { picturesReady = true }
                // The rest of the banners load while the first one shows.
                await PictureCache.shared.prefetch(bannerPictures(width: proxy.size.width, insets: proxy.safeAreaInsets).compactMap { $0 }, limit: .seconds(20))
            }
        }
        .marqueeBackground()
        .toolbarBackground(.hidden, for: .navigationBar)
        .marqueeProfileMenu()
        .refreshable { await model.load(session) }
        .task { if !model.loaded { await model.load(session) } }
        .onChange(of: nav.refreshTick) { Task { await model.load(session) } }
        .onChange(of: nav.markTick) { Task { await model.load(session) } }
    }

    /// Each banner's background and title logo, so a banner is whole when it turns to the next one.
    private func bannerPictures(width: CGFloat, insets: EdgeInsets, count: Int = .max) -> [URL?] {
        let api = session.api
        let full = EdgeBleed.fullWidth(width, insets)
        let heroHeight = width < 500 ? width * 1.2 : min(620, width * 0.56)
        return model.banner.prefix(count).flatMap { item in
            [PlexPicture.url(item.art, width: full, height: heroHeight, scale: displayScale, api: api),
             PlexPicture.url(item.clearLogoPath, width: min(width * 0.6, 340), height: 90, scale: displayScale, api: api)]
        }
    }

    /// The pictures you see first: the top banner, Continue Watching and the first shelves.
    private func firstScreen(width: CGFloat, insets: EdgeInsets, posterWidth: CGFloat) -> [URL] {
        let api = session.api
        let full = EdgeBleed.fullWidth(width, insets)
        let heroHeight = width < 500 ? width * 1.2 : min(620, width * 0.56)
        var urls: [URL?] = bannerPictures(width: width, insets: insets, count: 2)
        urls += model.continueWatching.prefix(4).map {
            PlexPicture.url($0.widePath, width: posterWidth * 2.1, height: posterWidth * 2.1 * 9 / 16, scale: displayScale, api: api)
        }
        for shelf in model.shelves.prefix(2) {
            urls += shelf.items.prefix(6).map { PlexPicture.url($0.posterPath, width: posterWidth, height: posterWidth * 1.5, scale: displayScale, api: api) }
        }
        return urls.compactMap { $0 }
    }

    @ViewBuilder
    private func continueMenu(_ item: PlexItem) -> some View {
        startOverMenuItem(for: item, nav: nav, session: session)
        // Either one takes it off Continue Watching.
        Button("Mark as Watched", systemImage: "checkmark.circle") { Task { await nav.setWatched(item, true, session: session) } }
        Button("Mark as Unwatched", systemImage: "circle") { Task { await nav.setWatched(item, false, session: session) } }
        watchlistMenuItem(for: item, watchlist: watchlist, session: session)
        NavigationLink(value: MarqueeLink.server(item)) {
            Label(item.isEpisode ? "Go to Show" : "Details", systemImage: "info.circle")
        }
        tvRemoteMenuItems(for: item)
    }
}

/// One home shelf of posters.
struct PosterShelf: View {
    let shelf: MarqueeShelf
    let posterWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let key = shelf.key {
                NavigationLink(value: MarqueeLink.shelf(title: shelf.title, key: key)) {
                    HStack(spacing: 4) {
                        Text(shelf.title).font(.title3.weight(.bold)).foregroundStyle(.white)
                        Image(systemName: "chevron.right").font(.subheadline.weight(.bold)).foregroundStyle(Marquee.faint)
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 20)
            } else {
                ShelfHeader(title: shelf.title)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(shelf.items) { item in
                        NavigationLink(value: MarqueeLink.server(item)) {
                            MarqueePoster(item: item, width: posterWidth)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

/// The full-width picture carousel at the top of Home.
private struct HeroCarousel: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let items: [PlexItem]
    var wishes: Set<String> = []
    let width: CGFloat
    let insets: EdgeInsets
    /// True while the loading screen covers Home, so the banner doesn't turn behind it.
    var paused = false
    private var fullWidth: CGFloat { EdgeBleed.fullWidth(width, insets) }

    private var height: CGFloat { width < 500 ? width * 1.2 : min(620, width * 0.56) }

    var body: some View {
        PagingCarousel(items: items, width: fullWidth, height: height, paused: paused) { item in
            slide(item)
        }
        .edgeBleed(width: width, insets: insets)
    }

    private func slide(_ item: PlexItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            PlexPicture(path: item.art, width: fullWidth, height: height)
            LinearGradient(
                stops: [.init(color: .clear, location: 0.35), .init(color: Marquee.background.opacity(0.85), location: 0.78), .init(color: Marquee.background, location: 1)],
                startPoint: .top, endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 12) {
                if wishes.contains(item.ratingKey) {
                    Label("New from your watchlist", systemImage: "sparkles")
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(Marquee.background)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Marquee.gold))
                }
                if let logo = item.clearLogoPath {
                    PlexPicture(path: logo, width: min(width * 0.6, 340), height: 90, contentMode: .fit)
                        .frame(maxWidth: min(width * 0.6, 340), alignment: .leading)
                        .accessibilityLabel(item.title)
                } else {
                    Text(item.title).font(.largeTitle.weight(.heavy)).foregroundStyle(.white).lineLimit(2)
                }
                Text(metaLine(item)).font(.subheadline).foregroundStyle(Marquee.dim).lineLimit(1)
                HStack(spacing: 10) {
                    Button { nav.play(item, session: session) } label: {
                        Label(item.progress == nil ? "Play" : "Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(MarqueeButtonStyle(prominent: true))
                    NavigationLink(value: MarqueeLink.server(item)) {
                        Label("Details", systemImage: "info.circle")
                    }
                    .buttonStyle(MarqueeButtonStyle())
                }
            }
            .padding(.leading, 20 + insets.leading)
            .padding(.trailing, 20 + insets.trailing)
            .padding(.bottom, 44)
        }
        .frame(width: fullWidth, height: height)
        .clipped()
    }

    private func metaLine(_ item: PlexItem) -> String {
        ([item.year.map(String.init), item.contentRating, item.runtimeText] + item.genres.prefix(2).map(Optional.some))
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// Every item on one shelf, as a grid.
struct ShelfGridView: View {
    @Environment(Session.self) private var session
    let title: String
    let key: String
    @State private var items: [PlexItem] = []
    @State private var loaded = false

    var body: some View {
        GeometryReader { proxy in
            let grid = Marquee.grid(for: proxy.size.width)
            let width = grid.posterWidth
            ScrollView {
                LazyVGrid(columns: grid.columns, spacing: 20) {
                    ForEach(items) { item in
                        NavigationLink(value: MarqueeLink.server(item)) { MarqueePoster(item: item, width: width) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(20)
                if !loaded { MiruLoading().frame(height: 1) }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .marqueeBackground()
        .showsWhenReady(loaded, kid: false)
        .task {
            guard !loaded else { return }
            items = session.visible((try? await session.api.hubItems(key: key, size: 120)) ?? [])
            loaded = true
        }
    }
}
