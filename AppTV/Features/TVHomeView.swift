import SwiftUI

struct TVHomeView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(FeedStore.self) private var feeds
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    var learning = false
    private var model: HomeModel { feeds.home }
    @State private var picturesReady = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if learning { TVLearningBanner(until: session.learningEndsText) }
                if !model.featured.isEmpty {
                    TVKidBanner(items: model.featured, wishes: Set(model.wishes.map(\.ratingKey)))
                }
                if !model.keepWatching.isEmpty {
                    TVRow {
                        TVRowHeader(symbol: "play.fill", title: "Keep Watching", color: .sunshine)
                    } content: {
                        ForEach(model.keepWatching) { item in
                            TVPlayCard(item: item) { router.play(item, session: session) }
                        }
                    }
                }
                ForEach(model.rows) { row in
                    TVRow {
                        TVRowHeader(symbol: row.symbol, title: row.title, color: row.color,
                                    onShuffle: row.list.map { list in { router.play(list: list, shuffle: true, session: session) } })
                    } content: {
                        ForEach(row.items) { item in
                            if row.style != .poster && item.isPlayable {
                                TVPlayCard(item: item, isVideo: row.style == .video) {
                                    if row.style == .video {
                                        router.playVideo(item, session: session)
                                    } else {
                                        router.play(item, session: session)
                                    }
                                }
                            } else {
                                NavigationLink(value: item) { TVPoster(item: item) }
                                    .buttonStyle(TVFocusStyle())
                                    .tvParentWatchMenu(item)
                            }
                        }
                    }
                }
                if !model.loaded {
                    if model.rows.isEmpty { MiruLoading().frame(height: 1) } else { MiruTraceLoader(size: 70).frame(maxWidth: .infinity) }
                }
            }
            .padding(.vertical, 30)
        }
        // A new store means learning time just started or ended, so this page loads again.
        .task(id: ObjectIdentifier(feeds)) { if !model.loaded { await model.load(session) } }
        .tvLoadingCover(ready: picturesReady)
        .task(id: "\(model.rows.count)-\(model.loaded)") {
            guard !picturesReady else { return }
            if model.loaded && !model.rows.isEmpty { picturesReady = true; return }
            guard !model.rows.isEmpty || model.loaded else { return }
            await TVPrefetch.wait(firstScreen)
            picturesReady = true
            // The rest of the banners load while the first one shows, so each is whole when it turns.
            await PictureCache.shared.prefetch(bannerPictures().compactMap { $0 }, limit: .seconds(20))
        }
        .onChange(of: router.refreshTick) {
            Task { await model.refreshKeepWatching(session) }
        }
        .onChange(of: router.marksTick) { Task { await model.load(session) } }
        .onChange(of: router.listsTick) { Task { await model.load(session) } }
        .onChange(of: scenePhase) { _, phase in
            // Coming back to the app: fresh rows if it has been a while, and always a fresh Keep Watching.
            guard phase == .active, model.loaded else { return }
            Task {
                if model.isStale { await model.load(session) } else { await model.refreshKeepWatching(session) }
            }
        }
    }
}

extension TVHomeView {
    /// Each banner's background and title logo.
    func bannerPictures(count: Int = .max) -> [URL?] {
        model.featured.prefix(count).flatMap { item in
            [TVPrefetch.url(item.art ?? item.widePath, TVKidBanner.width, TVKidBanner.height, session, scale: displayScale),
             TVPrefetch.url(item.clearLogoPath, 560, 160, session, scale: displayScale)]
        }
    }

    /// What a kid sees first: the banner, Keep Watching and the first two rows.
    var firstScreen: [URL?] {
        var urls: [URL?] = bannerPictures(count: 2)
        urls += model.keepWatching.prefix(4).map { TVPrefetch.url($0.widePath, TV.wide, TV.wide * 9 / 16, session, scale: displayScale) }
        for row in model.rows.prefix(2) {
            urls += row.items.prefix(6).map {
                row.style == .poster
                    ? TVPrefetch.url($0.posterPath, TV.poster, TV.poster * 1.5, session, scale: displayScale)
                    : TVPrefetch.url(row.style == .video ? ($0.thumb ?? $0.widePath) : $0.widePath, TV.wide, TV.wide * 9 / 16, session, scale: displayScale)
            }
        }
        return urls
    }
}

/// Every show or every movie, as one big wall of posters.
struct TVLibraryView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(FeedStore.self) private var feeds
    let kind: LibraryKind
    /// This kind's collections, in a row above the posters.
    var collections: [PlexItem] = []

    private var items: [PlexItem] { feeds.items(for: kind) ?? [] }
    private var loaded: Bool { feeds.items(for: kind) != nil }

    var body: some View {
        ScrollView {
            TVCollectionsRow(collections: collections)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(TV.poster), spacing: 50), count: 6), spacing: 56) {
                ForEach(items) { item in
                    NavigationLink(value: item) { TVPoster(item: item) }
                        .buttonStyle(TVFocusStyle())
                        .tvParentWatchMenu(item)
                }
            }
            .padding(.horizontal, TV.side)
            .padding(.vertical, 40)
            if !loaded { MiruLoading().frame(height: 1) }
        }
        .task(id: "\(kind)-\(ObjectIdentifier(feeds))") { await feeds.loadLibrary(kind, session: session) }
        .onChange(of: router.marksTick) { Task { await feeds.loadLibrary(kind, session: session, force: true) } }
    }
}

/// The big picture banner at the top of a kid's Home: what's new, and wishes that came true.
/// It moves on by itself until the remote lands on it; then left and right step through.
struct TVKidBanner: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    let items: [PlexItem]
    var wishes: Set<String> = []
    @State private var index = 0
    @FocusState private var focused: Bool

    /// The TV's own safe edge plus the rows' side margin, on both sides, so it lines up with every row.
    static let width: CGFloat = 1920 - 4 * TV.side
    static let height: CGFloat = 560

    private var item: PlexItem { items[min(index, items.count - 1)] }

    var body: some View {
        let wished = wishes.contains(item.ratingKey)
        NavigationLink(value: item) {
            ZStack(alignment: .bottomLeading) {
                PlexPicture(path: item.art ?? item.widePath, width: Self.width, height: Self.height)
                    .id(item.ratingKey)
                    .transition(.opacity)
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.4), .init(color: Color.ink.opacity(0.92), location: 1)],
                    startPoint: .top, endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: 18) {
                    Label(wished ? "Your wish came true!" : item.isShow ? "New Show" : "New Movie", systemImage: wished ? "star.fill" : "sparkles")
                        .font(.kid(28, .bold))
                        .foregroundStyle(wished ? Color.white : Color.ink)
                        .padding(.horizontal, 20).padding(.vertical, 8)
                        .background(Capsule().fill(wished ? Color.mint : Color.sunshine))
                    if let logo = item.clearLogoPath {
                        PlexPicture(path: logo, width: 560, height: 160, contentMode: .fit)
                            .frame(width: 560, height: 160, alignment: .bottomLeading)
                            .accessibilityLabel(item.title)
                    } else {
                        Text(item.title).font(.kid(64)).foregroundStyle(.white).lineLimit(2)
                    }
                    if items.count > 1 {
                        HStack(spacing: 12) {
                            ForEach(items.indices, id: \.self) { dot in
                                Circle().fill(.white.opacity(dot == index ? 1 : 0.4)).frame(width: 14, height: 14)
                            }
                        }
                    }
                }
                .padding(44)
            }
            .frame(width: Self.width, height: Self.height)
            .clipShape(RoundedRectangle(cornerRadius: 44, style: .continuous))
        }
        .buttonStyle(TVFocusStyle(corner: 44, scale: 1.03))
        .focused($focused)
        .tvParentWatchMenu(item)
        .onMoveCommand { direction in
            if direction == .right { step(1) }
            if direction == .left { step(-1) }
        }
        .padding(.horizontal, TV.side)
        .padding(.vertical, 20)
        .animation(.easeInOut(duration: 0.5), value: index)
        .task(id: "\(index)|\(focused)") {
            // Moves on by itself every few seconds and loops, even with the remote resting on it.
            guard items.count > 1 else { return }
            try? await Task.sleep(for: .seconds(7))
            guard !Task.isCancelled else { return }
            step(1)
        }
        // The list fills in as rows arrive: always start from the first title.
        .onChange(of: items.map(\.ratingKey)) { index = 0 }
    }

    private func step(_ by: Int) {
        index = (index + by + items.count) % items.count
    }
}
