import SwiftUI

/// The Watch tab: TV shows, movies, YouTube and the kid's playlists, one at a time, picked from
/// big buttons at the top. Each kind shows its own collections first.
struct WatchView: View {
    @Environment(FeedStore.self) private var feeds
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    @AppStorage("watch.category") private var category: WatchCategory = .shows
    @State private var lists = ListsModel()

    var body: some View {
        VStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(WatchCategory.shown) { option in
                        Button { category = option } label: {
                            PictureLabel(symbol: option.symbol, color: option.color, size: metrics.roomy ? 56 : 48, wide: true, selected: category == option)
                        }
                        .buttonStyle(BouncyButtonStyle())
                        .accessibilityLabel(option.label)
                        .accessibilityAddTraits(category == option ? .isSelected : [])
                    }
                }
                .padding(.horizontal, metrics.sidePadding)
            }
            Group {
                switch category {
                case .shows: LibraryGridView(kind: .shows, collections: lists.collectionsByKind[.shows] ?? [])
                case .movies: LibraryGridView(kind: .movies, collections: lists.collectionsByKind[.movies] ?? [])
                case .youtube: VideosView(collections: lists.collectionsByKind[.youtube] ?? [])
                case .playlists: KidListsView(showsCollections: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, 6)
        .task { if !lists.loaded { await lists.load(session) } }
        .onChange(of: router.listsTick) { Task { await lists.load(session) } }
        .onChange(of: session.agesTick) { Task { await lists.load(session) } }
        .onChange(of: ObjectIdentifier(feeds)) { Task { await lists.load(session) } }
    }
}

/// A sideways row of collections, shown at the top of their kind on the Watch tab.
struct CollectionsRow: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    let collections: [PlexItem]

    var body: some View {
        if !collections.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                RowHeader(symbol: "square.stack.fill", title: "Collections", color: .skyBlue)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                        ForEach(collections) { list in
                            NavigationLink(value: KidListLink(list: list)) {
                                KidListTile(list: list).frame(width: metrics.posterWidth)
                            }
                            .buttonStyle(BouncyButtonStyle())
                            .contextMenu {
                                Button("Play", systemImage: "play.fill") { router.play(list: list, shuffle: false, session: session) }
                                Button("Shuffle", systemImage: "shuffle") { router.play(list: list, shuffle: true, session: session) }
                            }
                        }
                    }
                    .padding(.horizontal, metrics.sidePadding)
                }
            }
        }
    }
}
