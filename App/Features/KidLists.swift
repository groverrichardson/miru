import SwiftUI

/// Opens one collection or playlist on the kid side.
struct KidListLink: Hashable {
    let list: PlexItem
}

/// The kid's own playlists and the family's collections. Tap one to open it,
/// hold one down to play or shuffle it right away.
struct KidListsView: View {
    @Environment(FeedStore.self) private var feeds
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    @State private var model = ListsModel()
    /// On the Watch tab collections sit with their own kind, so only playlists show here.
    var showsCollections = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.roomy ? 30 : 22) {
                RowHeader(symbol: "music.note.list", title: "My Playlists", color: .bubblegum)
                if model.loaded && model.playlists.isEmpty {
                    Text("Hold down any show or movie and pick \"Add to my playlist\".")
                        .font(.kid(metrics.roomy ? 20 : 17, .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, metrics.sidePadding)
                } else {
                    grid(model.playlists)
                }
                if showsCollections, !model.collections.isEmpty {
                    RowHeader(symbol: "square.stack.fill", title: "Collections", color: .skyBlue)
                    grid(model.collections)
                }
                if !model.loaded {
                    MiruLoading().frame(height: 1)
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 130)
        }
        .showsWhenReady(model.loaded, kid: true)
        .task { if !model.loaded { await model.load(session) } }
        .onChange(of: router.listsTick) { Task { await model.load(session) } }
        .onChange(of: session.agesTick) { Task { await model.load(session) } }
        .onChange(of: ObjectIdentifier(feeds)) { Task { await model.load(session) } }
        .refreshable { await model.load(session) }
    }

    private func grid(_ lists: [PlexItem]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: metrics.posterWidth, maximum: metrics.posterWidth * 1.3), spacing: metrics.rowSpacing)],
            alignment: .leading,
            spacing: metrics.rowSpacing + 4
        ) {
            ForEach(lists) { list in
                NavigationLink(value: KidListLink(list: list)) {
                    KidListTile(list: list)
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

/// A collection's poster or a playlist's picture with its name underneath.
struct KidListTile: View {
    let list: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let w = proxy.size.width
                PlexPicture(path: list.posterPath, width: w, height: list.isPlaylist ? w : w * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: w * 0.13, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
            }
            // Playlist pictures are square, collection posters are tall.
            .aspectRatio(list.isPlaylist ? 1 : 2 / 3, contentMode: .fit)
            // One line, shrinking a little for long names, so every tile in the grid lines up.
            Text(list.shortTitle)
                .font(.kid(17, .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(list.title)
    }
}

/// One collection or playlist: big Play and Shuffle buttons, then everything in it.
struct KidListPage: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss
    let list: PlexItem
    @State private var items: [PlexItem] = []
    @State private var loaded = false
    /// A YouTube channel's list: whole wide pictures with their names, and a tap plays.
    @State private var allVideos = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(list.shortTitle)
                        .font(.kid(metrics.roomy ? 34 : 28))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.white)
                        .padding(.leading, metrics.navButton + 16)
                        .frame(minHeight: metrics.navButton)
                    HStack(spacing: 14) {
                        bigButton("Play", symbol: "play.fill", color: .mint) {
                            router.play(list: list, shuffle: false, session: session)
                        }
                        bigButton("Shuffle", symbol: "shuffle", color: .bubblegum) {
                            router.play(list: list, shuffle: true, session: session)
                        }
                    }
                    .disabled(loaded && items.isEmpty)
                    if loaded && items.isEmpty {
                        Text(list.isPlaylist ? "Nothing in here yet. Hold down a show or movie to add it." : "Nothing to watch in here right now.")
                            .font(.kid(18, .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    LazyVGrid(
                        columns: [allVideos ? GridItem(.adaptive(minimum: metrics.wideWidth * 0.8), spacing: metrics.rowSpacing)
                                  : GridItem(.adaptive(minimum: metrics.posterWidth, maximum: metrics.posterWidth * 1.3), spacing: metrics.rowSpacing)],
                        alignment: .leading,
                        spacing: metrics.rowSpacing + 4
                    ) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            if allVideos {
                                Button {
                                    if list.isPlaylist {
                                        router.playing = PlayRequest(item: item, upNext: Array(items[(index + 1)...]).filter(\.isPlayable))
                                    } else {
                                        router.playVideo(item, session: session)
                                    }
                                } label: { ChannelVideoTile(video: item) }
                                    .buttonStyle(BouncyButtonStyle())
                                    .parentWatchMenu(item)
                            } else if item.isPlayable && list.isPlaylist {
                                // In a playlist, tapping one plays from there with the rest behind it.
                                Button {
                                    router.playing = PlayRequest(item: item, upNext: Array(items[(index + 1)...]).filter(\.isPlayable))
                                } label: {
                                    GeometryReader { proxy in PosterCard(item: item, width: proxy.size.width) }
                                        .aspectRatio(2 / 3, contentMode: .fit)
                                }
                                .buttonStyle(BouncyButtonStyle())
                                .parentWatchMenu(item)
                            } else {
                                NavigationLink(value: item) {
                                    GeometryReader { proxy in PosterCard(item: item, width: proxy.size.width) }
                                        .aspectRatio(2 / 3, contentMode: .fit)
                                }
                                .buttonStyle(BouncyButtonStyle())
                                .parentWatchMenu(item)
                            }
                        }
                    }
                    if !loaded {
                        MiruLoading().frame(height: 1)
                    }
                }
                .padding(.horizontal, metrics.sidePadding)
                .padding(.top, 8)
                .padding(.bottom, 60)
            }
            Button { dismiss() } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 28, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: metrics.navButton, height: metrics.navButton)
                    .background(Circle().fill(.white))
                    .shadow(radius: 8)
            }
            .buttonStyle(BouncyButtonStyle())
            .padding(.leading, metrics.sidePadding)
            .padding(.top, 8)
            .accessibilityLabel("Back")
        }
        .toolbar(.hidden, for: .navigationBar)
        .showsWhenReady(loaded, kid: true)
        .task { await load() }
        .onChange(of: router.listsTick) { Task { await load() } }
    }

    private func load() async {
        await session.loadGuards()
        let found = session.visible(await QueueBuilder.contents(of: list, api: session.api)).uniqued()
        allVideos = await session.areAllVideos(found)
        items = found
        loaded = true
    }

    private func bigButton(_ title: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PictureLabel(symbol: symbol, color: color, size: 64, wide: symbol == "play.fill")
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(title)
    }
}
