import Observation
import SwiftUI

/// A watchlist poster.
struct WatchlistCard: View {
    @Environment(WatchlistStore.self) private var watchlist
    let item: WishItem
    let width: CGFloat

    var body: some View { ListedTitleCard(item: item, owned: watchlist.serverItem(for: item), width: width) }
}

/// A poster on a list that can hold titles from anywhere. The ones not on the server are dimmed and say so.
struct ListedTitleCard: View {
    let item: WishItem
    let owned: PlexItem?
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let owned {
                        PlexPicture(path: owned.posterPath, width: width, height: width * 1.5)
                    } else {
                        WebPicture(url: item.thumb.flatMap(URL.init))
                            .frame(width: width, height: width * 1.5)
                            .saturation(0.35)
                            .opacity(0.55)
                    }
                }
                .overlay(alignment: .bottom) {
                    if owned == nil { NotOnServerBand() }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    if owned == nil {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(NotOnServerBand.color, lineWidth: 1.5)
                    }
                }
                if let progress = owned?.progress {
                    ThinProgress(progress: progress).padding(6)
                }
            }
            Text(item.title).font(.footnote.weight(.semibold)).foregroundStyle(owned == nil ? Marquee.dim : .white).lineLimit(1)
            if owned == nil {
                Text("Not on the server").font(.caption.weight(.semibold)).foregroundStyle(NotOnServerBand.color).lineLimit(1)
            } else {
                Text(item.year.map(String.init) ?? " ").font(.caption).foregroundStyle(Marquee.faint)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
    }
}

/// The watchlist on Home.
struct WatchlistShelf: View {
    @Environment(WatchlistStore.self) private var watchlist
    let posterWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: "Your Watchlist")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    // Things you can watch tonight go first.
                    ForEach(ordered.prefix(30)) { item in
                        NavigationLink(value: watchlist.link(for: item)) { WatchlistCard(item: item, width: posterWidth) }
                            .buttonStyle(.plain)
                            .contextMenu { WatchlistMenuItems(item: item) }
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private var ordered: [WishItem] {
        watchlist.items.filter { watchlist.serverItem(for: $0) != nil } + watchlist.items.filter { watchlist.serverItem(for: $0) == nil }
    }
}

struct WatchlistView: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @Environment(WatchlistStore.self) private var watchlist
    @State private var filter = Filter.all

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", ready = "On the Server", missing = "Not on the Server"
        var id: String { rawValue }
    }

    var body: some View {
        GeometryReader { proxy in
            let grid = Marquee.grid(for: proxy.size.width)
            let width = grid.posterWidth
            ScrollView {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)
                .padding(.top, 8)
                // Ready to watch first, then a clearly separate group for what isn't on the server.
                let ready = shown.filter { watchlist.serverItem(for: $0) != nil }
                let missing = shown.filter { watchlist.serverItem(for: $0) == nil }
                if !ready.isEmpty {
                    cards(ready, grid: grid.columns, width: width)
                }
                if !missing.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Not on the server yet", systemImage: "externaldrive.badge.xmark")
                            .font(.headline)
                            .foregroundStyle(NotOnServerBand.color)
                        Text("These can't be played until they're downloaded.")
                            .font(.caption)
                            .foregroundStyle(Marquee.faint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, ready.isEmpty ? 12 : 8)
                    cards(missing, grid: grid.columns, width: width)
                }
                if watchlist.loaded && shown.isEmpty {
                    ContentUnavailableView(
                        "Nothing here",
                        systemImage: "bookmark",
                        description: Text("Add titles from any movie or show page. They show up in every Plex app too.")
                    )
                    .padding(.top, 60)
                } else if !watchlist.loaded {
                    MiruLoading().frame(height: 1)
                }
            }
        }
        .navigationTitle("Watchlist")
        .marqueeBackground()
        .showsWhenReady(watchlist.loaded, kid: false)
        .marqueeProfileMenu()
        .refreshable { await watchlist.load(session) }
    }

    private func cards(_ items: [WishItem], grid: [GridItem], width: CGFloat) -> some View {
        LazyVGrid(columns: grid, spacing: 20) {
            ForEach(items) { item in
                NavigationLink(value: watchlist.link(for: item)) { WatchlistCard(item: item, width: width) }
                    .buttonStyle(.plain)
                    .contextMenu { WatchlistMenuItems(item: item) }
            }
        }
        .padding(20)
    }

    private var shown: [WishItem] {
        switch filter {
        case .all: return watchlist.items
        case .ready: return watchlist.items.filter { watchlist.serverItem(for: $0) != nil }
        case .missing: return watchlist.items.filter { watchlist.serverItem(for: $0) == nil }
        }
    }
}

/// What holding a watchlist poster offers.
private struct WatchlistMenuItems: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @Environment(WatchlistStore.self) private var watchlist
    let item: WishItem

    var body: some View {
        if let owned = watchlist.serverItem(for: item) {
            startOverMenuItem(for: owned, nav: nav, session: session)
            watchedMenuItems(for: owned, nav: nav, session: session)
        }
        Button("Remove from Watchlist", systemImage: "bookmark.slash", role: .destructive) {
            Task { await watchlist.toggle(item.ratingKey, session: session) }
        }
    }
}
