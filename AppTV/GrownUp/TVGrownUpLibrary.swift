import SwiftUI

/// Every movie or every show, sorted and filtered, a page at a time.
struct TVGrownUpLibrary: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @State private var kind = "movie"
    @State private var sections: [PlexSection] = []
    @State private var section: PlexSection?
    @AppStorage("marquee.library.sort") private var sort = LibrarySort.added
    @State private var unwatchedOnly = false
    @State private var genre: PlexGenre?
    @State private var model = LibraryModel()
    @State private var lists = ListsModel()
    private var showsLists: Bool { kind == "collections" || kind == "playlists" }
    @State private var picturesReady = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 30) {
                    choice("Movies", "movie")
                    choice("TV Shows", "show")
                    choice("Collections", "collections")
                    choice("Playlists", "playlists")
                    Spacer()
                    if !showsLists {
                    Menu {
                        let matching = sections.filter { $0.type == kind }
                        if matching.count > 1 {
                            Picker("Library", selection: Binding(get: { section }, set: { section = $0; reload() })) {
                                ForEach(matching) { Text($0.title).tag(Optional($0)) }
                            }
                        }
                        Picker("Sort By", selection: $sort) {
                            ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) }
                        }
                        Toggle("Unwatched Only", isOn: $unwatchedOnly)
                        if !model.genres.isEmpty {
                            Picker("Genre", selection: $genre) {
                                Text("All Genres").tag(PlexGenre?.none)
                                ForEach(model.genres) { Text($0.title).tag(Optional($0)) }
                            }
                        }
                    } label: {
                        Label(filterLabel, systemImage: unwatchedOnly || genre != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    }
                    }
                }
                .focusSection()
                if showsLists {
                    TVGListsGrid(playlists: kind == "playlists", model: lists)
                } else {
                if model.total > 0 {
                    Text(model.total == 1 ? "1 title" : "\(model.total) titles").font(.callout).foregroundStyle(Marquee.faint)
                }
                LazyVGrid(columns: TVGGrid.columns, alignment: .leading, spacing: 50) {
                    ForEach(model.items) { item in
                        TVGPosterLink(item: item)
                            .onAppear { loadMoreIfNeeded(after: item) }
                    }
                }
                if model.loading { if model.items.isEmpty { MiruLoading().frame(height: 1) } else { MiruTraceLoader(size: 60).frame(maxWidth: .infinity).padding(40) } }
                }
            }
            .padding(.horizontal, TVG.side)
            .padding(.vertical, 40)
        }
        .tvLoadingCover(ready: picturesReady || showsLists, style: .grownUp)
        .task(id: model.items.count >= 12 || (!model.loading && model.total > 0)) {
            guard !picturesReady, !model.items.isEmpty else { return }
            await TVPrefetch.wait(model.items.prefix(12).map { TVPrefetch.url($0.posterPath, TVG.poster, TVG.poster * 1.5, session, scale: displayScale) })
            picturesReady = true
        }
        .task {
            if sections.isEmpty {
                sections = await session.videoSections()
                pickSection()
            }
        }
        .onChange(of: kind) {
            genre = nil
            if showsLists {
                if !lists.loaded { Task { await lists.load(session) } }
            } else {
                pickSection()
            }
        }
        .onChange(of: nav.listsTick) { Task { await lists.load(session) } }
        .onChange(of: sort) { reload() }
        .onChange(of: unwatchedOnly) { reload() }
        .onChange(of: genre) { reload() }
        .onChange(of: nav.refreshTick) { reload() }
        .onChange(of: nav.markTick) { Task { await model.refresh(keys: nav.lastMarked, session: session) } }
    }

    private var filterLabel: String {
        var parts = [sort.rawValue]
        if unwatchedOnly { parts.append("Unwatched") }
        if let genre { parts.append(genre.title) }
        return parts.joined(separator: " · ")
    }

    private func choice(_ title: String, _ value: String) -> some View {
        Button { kind = value } label: {
            Text(title).fontWeight(kind == value ? .bold : .regular)
        }
        .overlay(alignment: .bottom) {
            if kind == value { Capsule().fill(Marquee.gold).frame(height: 4).offset(y: 14) }
        }
    }

    private func pickSection() {
        section = sections.first { $0.type == kind }
        reload()
    }

    private func reload() {
        guard let section else { return }
        Task { await model.reload(section: section, sort: sort, unwatchedOnly: unwatchedOnly, genre: genre, session: session) }
    }

    private func loadMoreIfNeeded(after item: PlexItem) {
        guard let section, let index = model.items.firstIndex(of: item), index >= model.items.count - 18 else { return }
        Task { await model.loadMore(section: section, sort: sort, unwatchedOnly: unwatchedOnly, genre: genre, session: session) }
    }
}
