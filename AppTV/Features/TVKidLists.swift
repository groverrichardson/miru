import SwiftUI

/// Opens one collection or playlist on the kids' side.
struct KidListLink: Hashable {
    let list: PlexItem
}

/// A collection's poster or a playlist's square picture, with its name underneath.
struct TVListTile: View {
    let list: PlexItem
    var width: CGFloat = TV.poster

    var body: some View {
        PlexPicture(path: list.posterPath, width: width, height: list.isPlaylist ? width : width * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .accessibilityLabel(list.title)
    }
}

/// The kid's own playlists and the family's collections. Click one to open it,
/// hold one to play or shuffle it right away.
struct TVKidListsView: View {
    @Environment(FeedStore.self) private var feeds
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @State private var model = ListsModel()
    /// On the Watch tab collections sit with their own kind, so only playlists show here.
    var showsCollections = true

    private let columns = Array(repeating: GridItem(.fixed(TV.poster), spacing: 50, alignment: .top), count: 6)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                TVRowHeader(symbol: "music.note.list", title: "My Playlists", color: .bubblegum)
                if model.loaded && model.playlists.isEmpty {
                    Text("Hold the remote's click on any show or movie, then pick \"Add to my playlist\".")
                        .font(.kid(30, .semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, TV.side)
                } else {
                    grid(model.playlists)
                }
                if showsCollections, !model.collections.isEmpty {
                    TVRowHeader(symbol: "square.stack.fill", title: "Collections", color: .skyBlue)
                    grid(model.collections)
                }
            }
            // Starts at the left edge even when there's only a short note to show.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 30)
        }
        .tvShowsWhenReady(model.loaded)
        .task { if !model.loaded { await model.load(session) } }
        .onChange(of: router.listsTick) { Task { await model.load(session) } }
        .onChange(of: session.agesTick) { Task { await model.load(session) } }
        .onChange(of: ObjectIdentifier(feeds)) { Task { await model.load(session) } }
    }

    private func grid(_ lists: [PlexItem]) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
            ForEach(lists) { list in
                VStack(alignment: .leading, spacing: 16) {
                    NavigationLink(value: KidListLink(list: list)) { TVListTile(list: list) }
                        .buttonStyle(TVFocusStyle())
                        .contextMenu {
                            Button("Play", systemImage: "play.fill") { router.play(list: list, shuffle: false, session: session) }
                            Button("Shuffle", systemImage: "shuffle") { router.play(list: list, shuffle: true, session: session) }
                        }
                    // One line, shrinking a little for long names, so every tile in the grid lines up.
                    Text(list.shortTitle)
                        .font(.kid(26, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(width: TV.poster, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, TV.side)
    }
}

/// One collection or playlist: big Play and Shuffle buttons, then everything in it.
struct TVKidListPage: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    let list: PlexItem
    @State private var items: [PlexItem] = []
    @State private var loaded = false
    /// A YouTube channel's list: whole wide pictures with their names, and a click plays.
    @State private var allVideos = false

    private var columns: [GridItem] {
        allVideos ? Array(repeating: GridItem(.fixed(TV.wide), spacing: 46, alignment: .top), count: 4)
            : Array(repeating: GridItem(.fixed(TV.poster), spacing: 50, alignment: .top), count: 6)
    }

    var body: some View {
        ZStack {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    Text(list.shortTitle).font(.kid(64)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.6)
                    HStack(spacing: 34) {
                        TVPill(symbol: "play.fill", label: "Play", color: .mint) {
                            router.play(list: list, shuffle: false, session: session)
                        }
                        TVPill(symbol: "shuffle", label: "Shuffle", color: .bubblegum) {
                            router.play(list: list, shuffle: true, session: session)
                        }
                    }
                    .disabled(loaded && items.isEmpty)
                    .focusSection()
                    if loaded && items.isEmpty {
                        Text(list.isPlaylist ? "Nothing in here yet. Hold the click on a show or movie to add it." : "Nothing to watch in here right now.")
                            .font(.kid(30, .semibold)).foregroundStyle(.white.opacity(0.8))
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 56) {
                        ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                            if allVideos {
                                TVPlayCard(item: item, isVideo: true, title: item.title) {
                                    if list.isPlaylist {
                                        router.playing = PlayRequest(item: item, upNext: Array(items[(index + 1)...]).filter(\.isPlayable))
                                    } else {
                                        router.playVideo(item, session: session)
                                    }
                                }
                            } else if item.isPlayable && list.isPlaylist {
                                // In a playlist, clicking one plays from there with the rest behind it.
                                Button {
                                    router.playing = PlayRequest(item: item, upNext: Array(items[(index + 1)...]).filter(\.isPlayable))
                                } label: { TVPoster(item: item) }
                                .buttonStyle(TVFocusStyle())
                                .tvParentWatchMenu(item)
                            } else {
                                NavigationLink(value: item) { TVPoster(item: item) }
                                    .buttonStyle(TVFocusStyle())
                                    .tvParentWatchMenu(item)
                            }
                        }
                    }
                }
                .padding(.horizontal, TV.side)
                .padding(.vertical, 50)
            }
        }
        .tvShowsWhenReady(loaded)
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
}

/// Pick one of this profile's playlists to add a title to, or name a new one that starts with it.
/// Kids get the big friendly look, grown-ups the dark one.
struct TVPlaylistPicker: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let item: PlexItem
    let kid: Bool
    var onChanged: () -> Void = {}
    @State private var playlists: [PlexItem] = []
    @State private var loaded = false
    @State private var newName = ""
    @State private var working = false
    @State private var done: String?
    @State private var failed = false

    var body: some View {
        ZStack {
            if kid { SkyBackground() } else { TVGBackground() }
            VStack(alignment: .leading, spacing: 40) {
                Text("Add \(item.familyTitle) to…")
                    .font(kid ? .kid(54) : .title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 24) {
                    TextField(kid ? "Name a new playlist" : "New playlist name", text: $newName)
                        .onSubmit(create)
                        .frame(width: 900)
                    Button(action: create) { Label("Make It", systemImage: "plus.circle.fill") }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || working)
                }
                .focusSection()
                Text(kid ? "My Playlists" : "Playlists")
                    .font(kid ? .kid(36) : .headline)
                    .foregroundStyle(kid ? .white : Marquee.dim)
                if loaded && playlists.isEmpty {
                    Text("No playlists yet. Name one above.").font(kid ? .kid(28, .semibold) : .callout).foregroundStyle(.white.opacity(0.7))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 44) {
                        ForEach(playlists) { playlist in
                            VStack(alignment: .leading, spacing: 14) {
                                Button { add(to: playlist) } label: { TVListTile(list: playlist, width: 260) }
                                    .tvPickerFocus(kid: kid)
                                    .disabled(working || playlist.smart)
                                Text(playlist.title)
                                    .font(kid ? .kid(26, .bold) : .callout.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .frame(width: 260, alignment: .leading)
                            }
                        }
                    }
                    .padding(.vertical, 30)
                }
                .scrollClipDisabled()
                .focusSection()
                Spacer()
            }
            .padding(TV.side)
            if let done {
                VStack(spacing: 20) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 110)).foregroundStyle(kid ? Color.mint : Marquee.gold)
                    Text(done).font(kid ? .kid(44) : .title2.weight(.bold)).foregroundStyle(.white)
                }
                .padding(60)
                .background(RoundedRectangle(cornerRadius: 40, style: .continuous).fill(.black.opacity(0.7)))
                .transition(.scale.combined(with: .opacity))
            }
        }
        .alert("That didn't work", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The server didn't take the change. Try again in a moment.")
        }
        .task {
            playlists = ((try? await session.api.playlists()) ?? []).filter { ($0.playlistType == nil || $0.playlistType == "video") && !YouTubeApprovals.isInternal($0) }
            loaded = true
        }
    }

    private func add(to playlist: PlexItem) {
        working = true
        Task { finish(await PlaylistEditor.add(item, to: playlist, session: session), message: "Added to \(playlist.title)") }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !working else { return }
        working = true
        Task { finish(await PlaylistEditor.create(named: name, with: item, session: session), message: "Made \(name)") }
    }

    private func finish(_ ok: Bool, message: String) {
        working = false
        guard ok else { failed = true; return }
        onChanged()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { done = message }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            dismiss()
        }
    }
}

extension View {
    /// The kids' white focus ring, or the grown-up side's lift, so a picker matches the side it opened from.
    @ViewBuilder func tvPickerFocus(kid: Bool) -> some View {
        if kid { buttonStyle(TVFocusStyle()) } else { buttonStyle(TVGFocus(corner: 28)) }
    }
}
