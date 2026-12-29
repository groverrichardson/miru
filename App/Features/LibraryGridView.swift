import SwiftUI

/// Every show or every movie, as one big wall of posters.
struct LibraryGridView: View {
    typealias Kind = LibraryKind

    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    let kind: Kind
    /// This kind's collections, in a row above the posters.
    var collections: [PlexItem] = []

    @Environment(FeedStore.self) private var feeds
    private var items: [PlexItem] { feeds.items(for: kind) ?? [] }
    private var loaded: Bool { feeds.items(for: kind) != nil }

    var body: some View {
        ScrollView {
            CollectionsRow(collections: collections)
                .padding(.bottom, collections.isEmpty ? 0 : 12)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: metrics.posterWidth, maximum: metrics.posterWidth * 1.3), spacing: metrics.rowSpacing)],
                spacing: metrics.rowSpacing + 4
            ) {
                ForEach(items) { item in
                    NavigationLink(value: item) {
                        GeometryReader { proxy in
                            PosterCard(item: item, width: proxy.size.width)
                        }
                        .aspectRatio(2 / 3, contentMode: .fit)
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .parentWatchMenu(item)
                }
            }
            .padding(.horizontal, metrics.sidePadding)
            .padding(.top, 8)
            .padding(.bottom, 130)
            if !loaded {
                MiruLoading().frame(height: 1)
            }
        }
        .showsWhenReady(loaded, kid: true, key: kind)
        .task(id: "\(kind)-\(ObjectIdentifier(feeds))") { await load() }
        .onChange(of: router.marksTick) {
            Task { await feeds.loadLibrary(kind, session: session, force: true) }
        }
        .refreshable { await feeds.loadLibrary(kind, session: session, force: true) }
    }

    private func load() async {
        await feeds.loadLibrary(kind, session: session)
    }
}
