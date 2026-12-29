import SwiftUI

enum TVGTab: Hashable { case home, live, library, movieNight, watchlist, search, profile }

/// The grown-up side on the TV: Home, Live TV, Library, Watchlist, Search and the profile.
struct TVGrownUpShell: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @State private var nav = MarqueeNav()
    @State private var watchlist = WatchlistStore()
    @State private var movieNight = MovieNightStore()
    @State private var requests = FamilyRequestsModel()
    @State private var liveGuide = LiveGuide()
    @State private var tab: TVGTab = .home
    @State private var remote: RemoteTarget?

    var body: some View {
        @Bindable var nav = nav
        TabView(selection: $tab) {
            page { TVGrownUpHome() }
                .tabItem { tabLabel("Home", "house.fill") }
                .tag(TVGTab.home)
            NavigationStack { ZStack { TVGBackground(); TVLiveTVView() } }
                .tabItem { Label("Live TV", systemImage: "play.tv.fill") }
                .tag(TVGTab.live)
            page { TVGrownUpLibrary() }
                .tabItem { Label("Library", systemImage: "square.grid.2x2.fill") }
                .tag(TVGTab.library)
            page { TVWatchlistTab() }
                .tabItem { Label(watchlistLabel, systemImage: "bookmark.fill") }
                .tag(TVGTab.watchlist)
            page { TVGrownUpSearch() }
                .tabItem { tabLabel("Search", "magnifyingglass") }
                .tag(TVGTab.search)
            page { TVGrownUpProfile() }
                .tabItem { Image(systemName: "person.crop.circle.fill").accessibilityLabel("\(session.user.title), profile") }
                .tag(TVGTab.profile)
        }
        .fullScreenCover(item: $nav.addingToPlaylist) { item in
            TVPlaylistPicker(item: item, kid: false) { nav.listsTick += 1 }
                .environment(session)
        }
        .fullScreenCover(item: $nav.addingToCollection) { item in
            TVCollectionPicker(item: item) { nav.listsTick += 1 }
                .environment(session)
        }
        .overlay {
            if nav.preparing { TVPreparing(kid: false) }
        }
        #if DEBUG
        .modifier(DevPage { item in TVGrownUpTitlePage(item: item) })
        #endif
        .environment(nav)
        .environment(watchlist)
        .movieNight(movieNight, app: model, session: session)
        .environment(requests)
        .environment(liveGuide)
        .preferredColorScheme(.dark)
        .task { await watchlist.load(session) }
        #if DEBUG
        // For testing: opens Live TV on this channel by itself (MIRU_DEV_LIVE=9).
        .task {
            guard let number = ProcessInfo.processInfo.environment["MIRU_DEV_LIVE"].flatMap(Int.init) else { return }
            await liveGuide.load(session: session)
            nav.watching = liveGuide.data.channels.first { $0.number == number }
        }
        #endif
        #if DEBUG
        // For testing: the same switches as TVShell's, on the grown-up side.
        .task {
            let env = ProcessInfo.processInfo.environment
            guard let key = env["MIRU_DEV_PLAY"] else { return }
            if let wait = env["MIRU_DEV_SEARCH"].flatMap(Double.init) {
                tab = .search
                try? await Task.sleep(for: .seconds(wait))
            }
            if let gap = env["MIRU_DEV_HOME"].flatMap(Double.init) { tab = .home; try? await Task.sleep(for: .seconds(gap)) }
            guard let item = try? await session.api.metadata(ratingKey: key) else { return }
            nav.play(item, session: session, startOver: true, fromKidsMovieNight: env["MIRU_DEV_PREROLL"] != nil)
        }
        #endif
        // A phone can start a title or a Live TV channel from here.
        .task {
            let made = RemoteTarget(snapshot: { RemoteState() }, perform: { command in await remoteIdle(command) })
            remote = made
            RemoteHost.shared.idle = made
        }
        .onDisappear { if RemoteHost.shared.idle?.id == remote?.id { RemoteHost.shared.idle = nil } }
        .task {
            guard session.user.admin else { return }
            await requests.load(session: session, app: model, movieNight: movieNight)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, Date().timeIntervalSince(watchlist.loadedAt) > 120 else { return }
            Task {
                await watchlist.load(session)
                await movieNight.load(model, session)
                if session.user.admin { await requests.load(session: session, app: model, movieNight: movieNight) }
            }
        }
        .onChange(of: watchlist.keys) { reloadRequests() }
        .onChange(of: movieNight.changes) { reloadRequests() }
        // Something was watched or marked, which can take a movie off the page.
        .onChange(of: nav.refreshTick + nav.markTick) {
            guard MovieNightRules.watchedMoviesLeave else { return }
            Task { await movieNight.load(model, session) }
        }
        // Apple's player: the standard full-screen presentation, which handles Back itself.
        .fullScreenCover(item: Binding(
            get: { nav.playing.flatMap { TVMarqueePlayer.usesApplePlayer($0) && !TVSearchKeyboard.wasUsed ? $0 : nil } },
            set: { if $0 == nil, let shown = nav.playing, TVMarqueePlayer.usesApplePlayer(shown) { closePlayer() } }
        )) { request in
            TVMarqueePlayer(request: request, session: session) { closePlayer() }
        }
        // mpv and live TV: layers over the tabs, so Back reaches them (see TVLivePlayer).
        .disabled(nav.watching != nil || nav.afterShow != nil || (nav.playing.map { !TVMarqueePlayer.usesApplePlayer($0) } ?? false))
        .overlay {
            if let request = nav.playing, !TVMarqueePlayer.usesApplePlayer(request) {
                TVMarqueePlayer(request: request, session: session) { closePlayer() }
                    .inFreshWindowAfterSearch()
                    .id(request.id)
                    .transition(.opacity)
            }
        }
        .overlay {
            // After a search, Apple's player gets the same presentation in a window of its own.
            if let request = nav.playing, TVMarqueePlayer.usesApplePlayer(request), TVSearchKeyboard.wasUsed {
                TVPresentedPlayer(onClosed: { closePlayer() }) { close in
                    TVMarqueePlayer(request: request, session: session, onClose: close)
                }
                .inFreshWindowAfterSearch()
                .id(request.id)
            }
        }
    }

    /// With Movie Night there are seven tabs, and only pictures for these two keep them all on screen.
    @ViewBuilder
    private func tabLabel(_ name: String, _ symbol: String) -> some View {
        Label(name, systemImage: symbol)
    }

    private func reloadRequests() {
        guard session.user.admin, requests.loaded else { return }
        Task { await requests.load(session: session, app: model, movieNight: movieNight) }
    }

    private func closePlayer() {
        nav.playing = nil
        nav.refreshTick += 1
    }

    private func remoteIdle(_ command: RemoteCommand) async -> String? {
        switch command {
        case .playItem(let key):
            let found = await RemoteHost.resolve(key, session: session)
            guard let picked = found.item else { return found.error }
            let line = await RemoteHost.lineUp(picked, session: session)
            guard let first = line.first else { return "Nothing there to play" }
            await clearScreen()
            nav.playing = MarqueePlayRequest(item: first, upNext: Array(line.dropFirst()))
        case .tune(let id):
            if !liveGuide.loaded { await liveGuide.load(session: session) }
            guard let channel = liveGuide.data.channels.first(where: { $0.id == id }) else { return "No channel \(id)" }
            await clearScreen()
            nav.watching = channel
        default:
            return "Nothing is playing"
        }
        return nil
    }

    /// Closes whatever is playing and gives the screen a moment, so the next player opens cleanly.
    private func clearScreen() async {
        nav.afterShow = nil
        guard nav.playing != nil || nav.watching != nil else { return }
        if nav.playing != nil { closePlayer() }
        nav.watching = nil
        try? await Task.sleep(for: .milliseconds(700))
    }

    private var watchlistLabel: String {
        session.user.admin && requests.newCount > 0 ? "Watchlist (\(requests.newCount))" : "Watchlist"
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            ZStack {
                TVGBackground()
                content()
            }
            .navigationDestination(for: MarqueeLink.self) { link in
                ZStack {
                    TVGBackground()
                    switch link {
                    case .server(let item): TVGrownUpTitlePage(item: item)
                    case .catalog(let item): TVCatalogTitlePage(item: item)
                    case .shelf(let title, let key): TVShelfGrid(title: title, key: key)
                    case .list(let list): TVGListPage(list: list)
                    }
                }
            }
        }
    }
}

/// Who is watching, switching profile, and how this profile opens.
struct TVGrownUpProfile: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @State private var showLockSetup = false
    @State private var showGate = false
    @State private var askSignOut = false

    var body: some View {
        VStack(spacing: 36) {
            AsyncImage(url: session.user.thumb.flatMap(URL.init)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        Marquee.raised
                        Text(String(session.user.title.prefix(1))).font(.system(size: 100, weight: .bold)).foregroundStyle(.white)
                    }
                }
            }
            .frame(width: 220, height: 220)
            .clipShape(Circle())
            Text(session.user.title).font(.title.weight(.bold)).foregroundStyle(.white)
            HStack(spacing: 40) {
                Button { model.leaveProfile() } label: {
                    Label("Switch Profile", systemImage: "person.2.fill")
                }
                Button { showLockSetup = true } label: {
                    Label("Profile Lock: \(model.rules.rules(for: session.user.uuid).lock?.label ?? "Not Set")", systemImage: "lock.fill")
                }
            }
            .focusSection()
            // Signing out drops every profile on this TV, so it takes the same check as the picker's.
            // On its own row, so coming down from the tabs lands on Switch Profile or the lock instead.
            Button(role: .destructive) {
                if GrownUpCheck.isFresh { askSignOut = true } else { showGate = true }
            } label: {
                Label("Sign Out of Plex", systemImage: "rectangle.portrait.and.arrow.right")
            }
            TVAboutButton()
            Text("Kids' settings and requests are in \(Edition.name) on an iPhone or iPad.")
                .font(.callout)
                .foregroundStyle(Marquee.faint)
        }
        .fullScreenCover(isPresented: $showLockSetup) {
            TVAdultLockSetup(user: session.user) {}
        }
        .fullScreenCover(isPresented: $showGate) {
            TVParentGate { askSignOut = true }
        }
        .confirmationDialog("Sign out of Plex?", isPresented: $askSignOut, titleVisibility: .visible) {
            Button("Sign Out of Plex", role: .destructive) { model.signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everyone on this TV will need the Plex sign-in again.")
        }
    }
}
