import SwiftUI

/// The Collections or Playlists part of the grown-up library. Tap one to open it,
/// hold one down to play or shuffle it right there.
struct GrownUpListsGrid: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let playlists: Bool
    let model: ListsModel
    let width: CGFloat
    let columns: [GridItem]

    var body: some View {
        let lists = playlists ? model.playlists : model.collections
        VStack(spacing: 0) {
            if model.loaded && lists.isEmpty {
                Text(playlists
                     ? "No playlists yet. Hold down any title and choose Add to Playlist."
                     : "No collections yet.")
                    .font(.subheadline)
                    .foregroundStyle(Marquee.dim)
                    .multilineTextAlignment(.center)
                    .padding(40)
            }
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(lists) { list in
                    NavigationLink(value: MarqueeLink.list(list)) {
                        ListTile(list: list, width: width)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") { nav.play(list: list, shuffle: false, session: session) }
                        Button("Shuffle", systemImage: "shuffle") { nav.play(list: list, shuffle: true, session: session) }
                        tvRemoteMenuItems(forList: list)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            if !model.loaded { MiruLoading().frame(height: 1) }
        }
    }
}

/// A collection's poster or a playlist's square picture, with its name and size.
struct ListTile: View {
    let list: PlexItem
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PlexPicture(path: list.posterPath, width: width, height: list.isPlaylist ? width : width * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(list.title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(ListTile.countText(list))
                .font(.caption)
                .foregroundStyle(Marquee.faint)
                .lineLimit(1)
        }
        .frame(width: width)
        .contentShape(Rectangle())
    }

    static func countText(_ list: PlexItem) -> String {
        guard let count = list.leafCount ?? list.childCount else { return " " }
        return count == 1 ? "1 title" : "\(count) titles"
    }
}

/// One collection or playlist: Play and Shuffle up top, then what's in it.
struct GrownUpListPage: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let list: PlexItem
    @State private var items: [PlexItem] = []
    @State private var loaded = false

    var body: some View {
        GeometryReader { proxy in
            let grid = Marquee.grid(for: proxy.size.width)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(loaded ? (items.count == 1 ? "1 title" : "\(items.count) titles") : " ")
                        .font(.footnote)
                        .foregroundStyle(Marquee.faint)
                    HStack(spacing: 10) {
                        Button { nav.play(list: list, shuffle: false, session: session) } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(MarqueeButtonStyle(prominent: true))
                        Button { nav.play(list: list, shuffle: true, session: session) } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(MarqueeButtonStyle())
                    }
                    .disabled(loaded && items.isEmpty)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                LazyVGrid(columns: grid.columns, spacing: 20) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        Group {
                            if list.isPlaylist && item.isPlayable {
                                // A playlist plays from the title tapped, with the rest behind it.
                                Button { nav.play(queue: Array(items[index...]), session: session) } label: {
                                    MarqueePoster(item: item, width: grid.posterWidth)
                                }
                            } else {
                                NavigationLink(value: MarqueeLink.server(item)) {
                                    MarqueePoster(item: item, width: grid.posterWidth)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                if !loaded { MiruLoading().frame(height: 1) }
            }
        }
        .navigationTitle(list.title)
        .marqueeBackground()
        .showsWhenReady(loaded, kid: false)
        .task {
            guard !loaded else { return }
            items = session.visible(await QueueBuilder.contents(of: list, api: session.api))
            loaded = true
        }
    }
}
