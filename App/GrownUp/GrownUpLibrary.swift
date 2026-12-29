import Observation
import SwiftUI

struct GrownUpLibraryView: View {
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

    var body: some View {
        GeometryReader { proxy in
            let grid = Marquee.grid(for: proxy.size.width)
            let width = grid.posterWidth
            ScrollView {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Self.kinds, id: \.tag) { option in
                            Button { kind = option.tag } label: {
                                Text(option.label)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(kind == option.tag ? .black : .white)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 34)
                                    .background(Capsule().fill(kind == option.tag ? AnyShapeStyle(Marquee.gold) : AnyShapeStyle(Color.white.opacity(0.12))))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(kind == option.tag ? .isSelected : [])
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.top, 8)
                if kind == "downloads" {
                    DownloadsList()
                        .frame(minHeight: 400)
                } else if showsLists {
                    GrownUpListsGrid(playlists: kind == "playlists", model: lists, width: width, columns: grid.columns)
                } else {
                HStack {
                    Text(countText).font(.footnote).foregroundStyle(Marquee.faint)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                LazyVGrid(columns: grid.columns, spacing: 20) {
                    ForEach(model.items) { item in
                        NavigationLink(value: MarqueeLink.server(item)) { MarqueePoster(item: item, width: width) }
                            .buttonStyle(.plain)
                            .onAppear { loadMoreIfNeeded(after: item) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                if model.loading { if model.items.isEmpty { MiruLoading().frame(height: 1) } else { MiruTraceLoader(size: 36).padding(30) } }
                }
            }
        }
        .navigationTitle("Library")
        .marqueeBackground()
        .showsWhenReady(kind == "downloads" || (showsLists ? lists.loaded : !model.items.isEmpty), kid: false, key: kind)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { if !showsLists && kind != "downloads" { filterMenu } }
        }
        .marqueeProfileMenu()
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
            } else if kind != "downloads" {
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

    private static let kinds: [(tag: String, label: String)] = [
        ("movie", "Movies"), ("show", "Shows"), ("collections", "Collections"), ("playlists", "Playlists"),
    ] + (Edition.isSmall ? [] : [("downloads", "Downloads")])

    private var countText: String {
        guard model.total > 0 else { return " " }
        return model.total == 1 ? "1 title" : "\(model.total) titles"
    }

    private var filterMenu: some View {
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
                .pickerStyle(.menu)
            }
        } label: {
            Image(systemName: unwatchedOnly || genre != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Sort and filter")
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
