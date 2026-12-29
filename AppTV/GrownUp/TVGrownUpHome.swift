import SwiftUI

/// The grown-up Home on the TV: the big banner, Continue Watching, the watchlist and Plex's own shelves.
struct TVGrownUpHome: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @Environment(WatchlistStore.self) private var watchlist
    @State private var model = GrownUpHomeModel()
    @State private var picturesReady = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if !model.banner.isEmpty {
                    TVHeroBanner(items: model.banner, wishes: Set(model.wishes.map(\.ratingKey)))
                }
                if !model.continueWatching.isEmpty {
                    TVGRow(title: "Continue Watching") {
                        ForEach(model.continueWatching) { item in
                            VStack(alignment: .leading, spacing: 14) {
                                Button { nav.play(item, session: session) } label: { TVGWide(item: item) }
                                    .buttonStyle(TVGFocus(corner: 16))
                                    .contextMenu {
                                        startOverMenuItem(for: item, nav: nav, session: session)
                                        Button("Mark as Watched", systemImage: "checkmark.circle") { Task { await nav.setWatched(item, true, session: session) } }
                                        Button("Mark as Unwatched", systemImage: "circle") { Task { await nav.setWatched(item, false, session: session) } }
                                        watchlistMenuItem(for: item, watchlist: watchlist, session: session)
                                    }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.familyTitle).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                                    if item.isEpisode {
                                        Text(verbatim: SeasonNumber.code(season: item.parentIndex, episode: item.index) + " · " + item.title)
                                            .font(.caption).foregroundStyle(Marquee.faint).lineLimit(1)
                                    }
                                }
                                .frame(width: TVG.wide, alignment: .leading)
                            }
                        }
                    }
                }
                if !watchlist.items.isEmpty {
                    TVGRow(title: "Your Watchlist") {
                        ForEach(orderedWatchlist.prefix(30)) { item in TVWatchlistCard(item: item) }
                    }
                }
                ForEach(model.shelves) { shelf in
                    TVGRow(title: shelf.title, link: shelf.key.map { .shelf(title: shelf.title, key: $0) }) {
                        ForEach(shelf.items) { item in TVGPosterLink(item: item) }
                    }
                }
                if !model.loaded { if model.shelves.isEmpty { MiruLoading().frame(height: 1) } else { MiruTraceLoader(size: 60).frame(maxWidth: .infinity) } }
            }
            .padding(.bottom, 60)
        }
        // The banner runs edge to edge; rows keep their own side margins.
        .ignoresSafeArea(edges: model.banner.isEmpty ? .horizontal : [.top, .horizontal])
        .task { if !model.loaded { await model.load(session) } }
        .tvLoadingCover(ready: picturesReady, style: .grownUp)
        .task(id: "\(model.shelves.count)-\(model.loaded)") {
            guard !picturesReady, !model.shelves.isEmpty || model.loaded else { return }
            var urls: [URL?] = model.banner.prefix(2).flatMap {
                [TVPrefetch.url($0.art, 1920, 860, session, scale: displayScale), TVPrefetch.url($0.clearLogoPath, 600, 170, session, scale: displayScale)]
            }
            urls += model.continueWatching.prefix(4).map { TVPrefetch.url($0.widePath, TVG.wide, TVG.wide * 9 / 16, session, scale: displayScale) }
            for shelf in model.shelves.prefix(2) {
                urls += shelf.items.prefix(6).map { TVPrefetch.url($0.posterPath, TVG.poster, TVG.poster * 1.5, session, scale: displayScale) }
            }
            await TVPrefetch.wait(urls)
            picturesReady = true
            // The rest of the banners load while the first one shows, so each is whole when it turns.
            let rest: [URL?] = model.banner.dropFirst(2).flatMap {
                [TVPrefetch.url($0.art, 1920, 860, session, scale: displayScale), TVPrefetch.url($0.clearLogoPath, 600, 170, session, scale: displayScale)]
            }
            await PictureCache.shared.prefetch(rest.compactMap { $0 }, limit: .seconds(20))
        }
        .onChange(of: nav.refreshTick) { Task { await model.load(session) } }
        .onChange(of: nav.markTick) { Task { await model.load(session) } }
    }

    /// Things you can watch tonight go first.
    private var orderedWatchlist: [WishItem] {
        watchlist.items.filter { watchlist.serverItem(for: $0) != nil } + watchlist.items.filter { watchlist.serverItem(for: $0) == nil }
    }
}

/// The full-width banner. It moves on by itself until the remote lands on it; then left and
/// right step through the titles.
private struct TVHeroBanner: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let items: [PlexItem]
    var wishes: Set<String> = []
    @State private var index = 0
    @FocusState private var focused: Field?

    private enum Field: Hashable { case play, details }

    private var item: PlexItem { items[min(index, items.count - 1)] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PlexPicture(path: item.art, width: 1920, height: 860)
                .id(item.ratingKey)
                .transition(.opacity)
            LinearGradient(
                stops: [.init(color: .clear, location: 0.3), .init(color: Marquee.background.opacity(0.85), location: 0.78), .init(color: Marquee.background, location: 1)],
                startPoint: .top, endPoint: .bottom
            )
            LinearGradient(colors: [Marquee.background.opacity(0.7), .clear], startPoint: .leading, endPoint: .center)
            VStack(alignment: .leading, spacing: 20) {
                if wishes.contains(item.ratingKey) {
                    Label("New from your watchlist", systemImage: "sparkles")
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(Marquee.background)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Capsule().fill(Marquee.gold))
                }
                if let logo = item.clearLogoPath {
                    PlexPicture(path: logo, width: 600, height: 170, contentMode: .fit)
                        .frame(width: 600, height: 170, alignment: .bottomLeading)
                        .accessibilityLabel(item.title)
                } else {
                    Text(item.title).font(.system(size: 76, weight: .heavy)).foregroundStyle(.white).lineLimit(2)
                }
                Text(item.tvMetaLine).font(.headline).foregroundStyle(Marquee.dim)
                if let summary = item.summary {
                    Text(summary).font(.callout).foregroundStyle(.white.opacity(0.8)).lineLimit(2).frame(maxWidth: 1000, alignment: .leading)
                }
                HStack(spacing: 30) {
                    Button { nav.play(item, session: session) } label: {
                        Label(item.progress == nil ? "Play" : "Resume", systemImage: "play.fill")
                    }
                    .focused($focused, equals: .play)
                    NavigationLink(value: MarqueeLink.server(item)) {
                        Label("Details", systemImage: "info.circle")
                    }
                    .focused($focused, equals: .details)
                    if items.count > 1 {
                        HStack(spacing: 10) {
                            ForEach(items.indices, id: \.self) { dot in
                                Circle().fill(.white.opacity(dot == index ? 1 : 0.35)).frame(width: 12, height: 12)
                            }
                        }
                        .padding(.leading, 20)
                    }
                }
                .focusSection()
                .onMoveCommand { direction in
                    // Right past Details, or left past Play, goes to the next or last title.
                    if direction == .right, focused == .details { step(1) }
                    if direction == .left, focused == .play { step(-1) }
                }
            }
            .padding(.horizontal, TVG.side)
            .padding(.bottom, 70)
        }
        .frame(width: 1920, height: 860)
        .clipped()
        .animation(.easeInOut(duration: 0.5), value: index)
        .task(id: "\(index)|\(String(describing: focused))") {
            // Moves on by itself every few seconds and loops. Moving around on it starts the wait over.
            guard items.count > 1 else { return }
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled else { return }
            step(1)
        }
        // The list fills in as shelves arrive: always start from the first title.
        .onChange(of: items.map(\.ratingKey)) { index = 0 }
    }

    private func step(_ by: Int) {
        index = (index + by + items.count) % items.count
    }
}

/// Every item on one Plex shelf, as a wall.
struct TVShelfGrid: View {
    @Environment(Session.self) private var session
    let title: String
    let key: String
    @State private var items: [PlexItem] = []
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text(title).font(.title2.weight(.bold)).foregroundStyle(.white)
                LazyVGrid(columns: TVGGrid.columns, alignment: .leading, spacing: 50) {
                    ForEach(items) { item in TVGPosterLink(item: item) }
                }
                if !loaded { MiruLoading().frame(height: 1) }
            }
            .padding(.horizontal, TVG.side)
            .padding(.vertical, 40)
        }
        .task {
            guard !loaded else { return }
            items = session.visible((try? await session.api.hubItems(key: key, size: 120)) ?? [])
            loaded = true
        }
    }
}
