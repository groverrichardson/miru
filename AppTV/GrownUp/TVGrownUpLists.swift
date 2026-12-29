import SwiftUI

/// A collection's poster or a playlist's square picture, with its name and size.
struct TVGListTile: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let list: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: MarqueeLink.list(list)) {
                PlexPicture(path: list.posterPath, width: TVG.poster, height: list.isPlaylist ? TVG.poster : TVG.poster * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(TVGFocus())
            .contextMenu {
                Button("Play", systemImage: "play.fill") { nav.play(list: list, shuffle: false, session: session) }
                Button("Shuffle", systemImage: "shuffle") { nav.play(list: list, shuffle: true, session: session) }
            }
            Text(list.shortTitle).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            Text(Self.countText(list)).font(.caption).foregroundStyle(Marquee.faint)
        }
        .frame(width: TVG.poster, alignment: .leading)
    }

    static func countText(_ list: PlexItem) -> String {
        guard let count = list.leafCount ?? list.childCount else { return " " }
        return count == 1 ? "1 title" : "\(count) titles"
    }
}

/// The Collections or Playlists part of the grown-up library.
struct TVGListsGrid: View {
    let playlists: Bool
    let model: ListsModel

    var body: some View {
        let lists = playlists ? model.playlists : model.collections
        VStack(alignment: .leading, spacing: 30) {
            if model.loaded && lists.isEmpty {
                Text(playlists ? "No playlists yet. Hold the click on any title and choose Add to Playlist." : "No collections yet.")
                    .font(.headline).foregroundStyle(Marquee.dim)
            }
            LazyVGrid(columns: TVGGrid.columns, alignment: .leading, spacing: 50) {
                ForEach(lists) { TVGListTile(list: $0) }
            }
            if !model.loaded { MiruLoading().frame(height: 1) }
        }
    }
}

/// One collection or playlist: Play and Shuffle up top, then what's in it.
struct TVGListPage: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let list: PlexItem
    @State private var items: [PlexItem] = []
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Text(list.shortTitle).font(.title.weight(.heavy)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                Text(loaded ? (items.count == 1 ? "1 title" : "\(items.count) titles") : " ")
                    .font(.callout).foregroundStyle(Marquee.faint)
                HStack(spacing: 30) {
                    Button { nav.play(list: list, shuffle: false, session: session) } label: { Label("Play", systemImage: "play.fill") }
                    Button { nav.play(list: list, shuffle: true, session: session) } label: { Label("Shuffle", systemImage: "shuffle") }
                }
                .disabled(loaded && items.isEmpty)
                .focusSection()
                LazyVGrid(columns: TVGGrid.columns, alignment: .leading, spacing: 50) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        if list.isPlaylist && item.isPlayable {
                            // A playlist plays from the title clicked, with the rest behind it.
                            VStack(alignment: .leading, spacing: 14) {
                                Button { nav.play(queue: Array(items[index...]), session: session) } label: { TVGPoster(item: item) }
                                    .buttonStyle(TVGFocus())
                                    .contextMenu {
                                        startOverMenuItem(for: item, nav: nav, session: session)
                                        watchedMenuItems(for: item, nav: nav, session: session)
                                    }
                                Text(item.familyTitle).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                                    .frame(width: TVG.poster, alignment: .leading)
                            }
                        } else {
                            TVGPosterLink(item: item)
                        }
                    }
                }
            }
            .padding(.horizontal, TVG.side)
            .padding(.vertical, 40)
        }
        .tvShowsWhenReady(loaded, style: .grownUp)
        .task {
            guard !loaded else { return }
            items = session.visible(await QueueBuilder.contents(of: list, api: session.api))
            loaded = true
        }
        .onChange(of: nav.listsTick) {
            Task { items = session.visible(await QueueBuilder.contents(of: list, api: session.api)) }
        }
    }
}
