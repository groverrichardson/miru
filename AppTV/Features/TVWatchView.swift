import SwiftUI

/// The Watch tab: TV shows, movies, YouTube and the kid's playlists, one at a time, picked from
/// big buttons at the top. Each kind shows its own collections first. Same as the phone.
struct TVWatchView: View {
    @Environment(FeedStore.self) private var feeds
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @AppStorage("watch.category") private var category: WatchCategory = .shows
    @State private var lists = ListsModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 24) {
                ForEach(WatchCategory.shown) { option in
                    Button { category = option } label: {
                        TVPicture(symbol: option.symbol, color: option.color, wide: true, selected: category == option)
                    }
                    .buttonStyle(TVFocusStyle(corner: 43, scale: 1.06))
                    .accessibilityLabel(option.label)
                    .accessibilityAddTraits(category == option ? .isSelected : [])
                }
            }
            .padding(.horizontal, TV.side)
            .padding(.top, 10)
            .padding(.bottom, 26)
            .focusSection()

            Group {
                switch category {
                case .shows: TVLibraryView(kind: .shows, collections: lists.collectionsByKind[.shows] ?? [])
                case .movies: TVLibraryView(kind: .movies, collections: lists.collectionsByKind[.movies] ?? [])
                case .youtube: TVVideosView(collections: lists.collectionsByKind[.youtube] ?? [])
                case .playlists: TVKidListsView(showsCollections: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task { if !lists.loaded { await lists.load(session) } }
        .onChange(of: router.listsTick) { Task { await lists.load(session) } }
        .onChange(of: session.agesTick) { Task { await lists.load(session) } }
        .onChange(of: ObjectIdentifier(feeds)) { Task { await lists.load(session) } }
    }
}

/// A sideways row of collections, shown at the top of their kind on the Watch tab.
/// Click one to open it, hold one to play or shuffle it.
struct TVCollectionsRow: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    let collections: [PlexItem]

    var body: some View {
        if !collections.isEmpty {
            TVRow {
                TVRowHeader(symbol: "square.stack.fill", title: "Collections", color: .skyBlue)
            } content: {
                ForEach(collections) { list in
                    VStack(alignment: .leading, spacing: 16) {
                        NavigationLink(value: KidListLink(list: list)) { TVListTile(list: list) }
                            .buttonStyle(TVFocusStyle())
                            .contextMenu {
                                Button("Play", systemImage: "play.fill") { router.play(list: list, shuffle: false, session: session) }
                                Button("Shuffle", systemImage: "shuffle") { router.play(list: list, shuffle: true, session: session) }
                            }
                        Text(list.shortTitle)
                            .font(.kid(26, .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(width: TV.poster, alignment: .leading)
                    }
                }
            }
        }
    }
}
