import Observation
import SwiftUI

struct HomeView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    @Environment(FeedStore.self) private var feeds
    private var model: HomeModel { feeds.home }
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    /// False until the first screen's pictures are in (or 2.5 seconds pass).
    @State private var picturesReady = false

    var body: some View {
        GeometryReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: metrics.roomy ? 34 : 26) {
                let featured = model.featured
                if !featured.isEmpty {
                    KidFeaturedBanner(items: featured, wishes: Set(model.wishes.map(\.ratingKey)), width: proxy.size.width)
                        // Breathing room under the round tab buttons.
                        .padding(.top, metrics.roomy ? 22 : 16)
                }
                if !model.keepWatching.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        RowHeader(symbol: "play.fill", title: "Keep Watching", color: .sunshine)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                                ForEach(model.keepWatching) { item in
                                    Button { router.play(item, session: session) } label: { WideCard(item: item) }
                                        .buttonStyle(BouncyButtonStyle())
                                        .parentWatchMenu(item)
                                }
                            }
                            .padding(.horizontal, metrics.sidePadding)
                            .padding(.bottom, 8)
                        }
                    }
                }
                ForEach(model.rows) { row in
                    VStack(alignment: .leading, spacing: 14) {
                        RowHeader(symbol: row.symbol, title: row.title, color: row.color,
                                  onShuffle: row.list.map { list in { router.play(list: list, shuffle: true, session: session) } })
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                                ForEach(row.items) { item in
                                    if row.style != .poster && item.isPlayable {
                                        Button {
                                            if row.style == .video {
                                                router.playVideo(item, session: session)
                                            } else {
                                                router.play(item, session: session)
                                            }
                                        } label: {
                                            WideCard(item: item, isVideo: row.style == .video)
                                        }
                                        .buttonStyle(BouncyButtonStyle())
                                        .parentWatchMenu(item)
                                    } else {
                                        NavigationLink(value: item) { PosterCard(item: item) }
                                            .buttonStyle(BouncyButtonStyle())
                                            .parentWatchMenu(item)
                                    }
                                }
                            }
                            .padding(.horizontal, metrics.sidePadding)
                            .padding(.bottom, 12)
                        }
                    }
                }
                if !model.loaded {
                    if model.rows.isEmpty { MiruLoading().frame(height: 1) } else { MiruTraceLoader(size: 40).frame(maxWidth: .infinity) }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 130)
        }
        .overlay {
            if !picturesReady {
                MiruLoading(backdrop: .kids)
            }
        }
        .task(id: "\(model.rows.count)-\(model.loaded)") {
            guard !picturesReady, !model.rows.isEmpty || model.loaded else { return }
            await PictureCache.shared.prefetch(firstScreen(width: proxy.size.width))
            withAnimation(.easeOut(duration: 0.25)) { picturesReady = true }
            // The rest of the banners load while the first one shows.
            await PictureCache.shared.prefetch(bannerPictures(width: proxy.size.width).compactMap { $0 }, limit: .seconds(20))
        }
        }
        // A new store means learning time just started or ended, so this page loads again.
        .task(id: ObjectIdentifier(feeds)) { if !model.loaded { await model.load(session) } }
        .onChange(of: router.refreshTick) {
            Task { await model.refreshKeepWatching(session) }
        }
        .onChange(of: router.marksTick) {
            // A grown-up marked something: the check marks on the rows need a fresh read.
            Task { await model.load(session) }
        }
        .onChange(of: router.listsTick) { Task { await model.load(session) } }
        .refreshable { await model.load(session) }
        .onAppear { if model.loaded && !model.rows.isEmpty { picturesReady = true } }
        .onChange(of: scenePhase) { _, phase in
            // Coming back to the app: fresh rows if it has been a while, and always a fresh Keep Watching.
            guard phase == .active, model.loaded else { return }
            Task {
                if model.isStale { await model.load(session) } else { await model.refreshKeepWatching(session) }
            }
        }
    }
}

extension HomeView {
    /// Each banner's background and title logo, so a banner is whole when it turns to the next one.
    func bannerPictures(width: CGFloat, count: Int = .max) -> [URL?] {
        let api = session.api
        let cardWidth = width - metrics.sidePadding * 2
        let bannerHeight = metrics.roomy ? min(440, cardWidth * 0.48) : cardWidth * 0.68
        return model.featured.prefix(count).flatMap { item in
            [PlexPicture.url(item.art ?? item.widePath, width: cardWidth, height: bannerHeight, scale: displayScale, api: api),
             PlexPicture.url(item.clearLogoPath, width: min(cardWidth * 0.55, 320), height: metrics.roomy ? 96 : 66, scale: displayScale, api: api)]
        }
    }

    /// The pictures a kid sees first: the banner, Keep Watching and the first two rows.
    func firstScreen(width: CGFloat) -> [URL] {
        let api = session.api
        let cardWidth = width - metrics.sidePadding * 2
        let bannerHeight = metrics.roomy ? min(440, cardWidth * 0.48) : cardWidth * 0.68
        var urls: [URL?] = bannerPictures(width: width, count: 2)
        urls += model.keepWatching.prefix(4).map {
            PlexPicture.url($0.widePath, width: metrics.wideWidth, height: metrics.wideWidth * 9 / 16, scale: displayScale, api: api)
        }
        for row in model.rows.prefix(2) {
            urls += row.items.prefix(6).map {
                row.style == .poster
                    ? PlexPicture.url($0.posterPath, width: metrics.posterWidth, height: metrics.posterWidth * 1.5, scale: displayScale, api: api)
                    : PlexPicture.url(row.style == .video ? ($0.thumb ?? $0.widePath) : $0.widePath, width: metrics.wideWidth, height: metrics.wideWidth * 9 / 16, scale: displayScale, api: api)
            }
        }
        return urls.compactMap { $0 }
    }
}

/// The big picture banner at the top of a kid's Home: what's new, one at a time.
struct KidFeaturedBanner: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    let items: [PlexItem]
    var wishes: Set<String> = []
    let width: CGFloat

    private var cardWidth: CGFloat { width - metrics.sidePadding * 2 }
    private var height: CGFloat { metrics.roomy ? min(440, cardWidth * 0.48) : cardWidth * 0.68 }

    var body: some View {
        PagingCarousel(items: items, width: width, height: height) { item in
            card(item)
                .padding(.horizontal, metrics.sidePadding)
        }
    }

    private func card(_ item: PlexItem) -> some View {
        NavigationLink(value: item) {
            ZStack(alignment: .bottomLeading) {
                PlexPicture(path: item.art ?? item.widePath, width: cardWidth, height: height)
                LinearGradient(
                    stops: [.init(color: .clear, location: 0.4), .init(color: Color.ink.opacity(0.92), location: 1)],
                    startPoint: .top, endPoint: .bottom
                )
                VStack(alignment: .leading, spacing: 10) {
                    let wished = wishes.contains(item.ratingKey)
                    Label(wished ? "Your wish came true!" : item.isShow ? "New Show" : "New Movie", systemImage: wished ? "star.fill" : "sparkles")
                        .font(.kid(metrics.roomy ? 17 : 14, .bold))
                        .foregroundStyle(wished ? Color.white : Color.ink)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Capsule().fill(wished ? Color.mint : Color.sunshine))
                    if let logo = item.clearLogoPath {
                        PlexPicture(path: logo, width: min(cardWidth * 0.55, 320), height: metrics.roomy ? 96 : 66, contentMode: .fit)
                            .frame(maxWidth: min(cardWidth * 0.55, 320), alignment: .leading)
                            .accessibilityLabel(item.title)
                    } else {
                        Text(item.title)
                            .font(.kid(metrics.roomy ? 40 : 28))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .shadow(color: .black.opacity(0.5), radius: 6)
                    }
                    if item.isMovie {
                        Button { router.play(item, session: session) } label: {
                            PictureLabel(symbol: "play.fill", color: .mint, size: metrics.roomy ? 58 : 48, wide: true)
                        }
                        .buttonStyle(BouncyButtonStyle())
                        .accessibilityLabel(item.progress == nil ? "Play" : "Keep Going")
                    }
                }
                .padding(metrics.roomy ? 28 : 18)
                .padding(.bottom, 12)
            }
            .frame(width: cardWidth, height: height)
            .clipShape(RoundedRectangle(cornerRadius: metrics.roomy ? 34 : 26, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: metrics.roomy ? 34 : 26, style: .continuous).stroke(.white.opacity(0.25), lineWidth: 2))
        }
        .buttonStyle(BouncyButtonStyle())
        .parentWatchMenu(item)
    }
}
