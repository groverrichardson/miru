import SwiftUI

enum TVTab: Hashable {
    case home, watch, listen, wishes, search, profile
}

/// The tabs across the top. Each one keeps its own trail of pages.
struct TVShell: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @State private var router = Router()
    @State private var feeds = FeedStore()
    @State private var tab: TVTab = .home
    @State private var learning = false
    @State private var remote: RemoteTarget?
    @State private var photo: UIImage?
    /// Why Miru is locked right now, if it is.
    @State private var hubLock: HubPlan.Lock?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var router = router
        TabView(selection: $tab) {
            page(locks: true) { TVHomeView(learning: learning) }
                .tabItem { tabPicture(.home) }
                .tag(TVTab.home)
            // Shows, movies, YouTube and playlists live under Watch, same as the phone.
            page(locks: true) { TVWatchView() }
                .tabItem { tabPicture(.watch) }
                .tag(TVTab.watch)
            page(locks: HubStore.shared.plan.settings.lockCoversListen) { TVListenView() }
                .tabItem { tabPicture(.listen) }
                .tag(TVTab.listen)
            // Wishes are for things they can't watch yet, so they wait until learning time is over.
            if !learning {
                page(locks: true) { TVWishesView() }
                    .tabItem { tabPicture(.wishes) }
                    .tag(TVTab.wishes)
            }
            page(locks: true) { TVSearchView() }
                .tabItem { TVTabPicture.mic.accessibilityLabel("Search") }
                .tag(TVTab.search)
            page { TVProfileView() }
                // The kid's own picture, like on the iPad, with a small lock so a grown-up can
                // spot the way out of a kid's profile at a glance.
                .tabItem { TVTabPicture.face(photo, name: session.user.title, lock: session.isKid).accessibilityLabel(session.isKid ? "Grown-ups and profiles" : "\(session.user.title), profile") }
                .tag(TVTab.profile)
        }
        #if DEBUG
        .modifier(DevPage { item in TVDetailView(item: item) })
        #endif
        .environment(router)
        .environment(feeds)
        // A parent may have changed the exceptions or blocks on their phone meanwhile.
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await session.refreshLabels() } } }
        .onChange(of: tab) { _, now in if now == .home { Task { await session.refreshLabels() } } }
        // More titles have a known age now, so Home and the poster walls load again.
        .onChange(of: session.agesTick) { router.marksTick += 1 }
        .task {
            guard let url = session.user.thumb.flatMap(URL.init), let data = try? await URLSession.shared.data(from: url).0 else { return }
            photo = UIImage(data: data)
        }
        .task {
            learning = session.isLearningTime
            // Get the title list ready so the first search answers right away.
            await session.loadCatalog()
        }
        .task {
            // Learning time starts and ends by the clock, so look twice a minute and rebuild when it flips.
            while !Task.isCancelled {
                // A TV can sit on one screen for hours, so it also looks for changed exceptions by itself.
                await session.refreshLabels(every: 300)
                try? await Task.sleep(for: .seconds(30))
                checkLearning()
            }
        }
        #if DEBUG
        // For testing: opens on this tab (MIRU_DEV_TAB=watch).
        .task {
            guard let name = ProcessInfo.processInfo.environment["MIRU_DEV_TAB"],
                  let which = [TVTab.home, .watch, .listen, .wishes, .search, .profile].first(where: { "\($0)" == name }) else { return }
            try? await Task.sleep(for: .seconds(6))
            tab = which
        }
        // For testing: plays this title by itself (MIRU_DEV_PLAY=43990), from Search after MIRU_DEV_SEARCH=<seconds> there.
        .task {
            let env = ProcessInfo.processInfo.environment
            guard let key = env["MIRU_DEV_PLAY"] else { return }
            if let wait = env["MIRU_DEV_SEARCH"].flatMap(Double.init) {
                if env["MIRU_DEV_WAITONLY"] == nil { tab = .search }
                try? await Task.sleep(for: .seconds(wait))
            }
            if env["MIRU_DEV_HOME"] != nil { tab = .home; try? await Task.sleep(for: .seconds(env["MIRU_DEV_HOME"].flatMap(Double.init) ?? 3)) }
            guard let item = try? await session.api.metadata(ratingKey: key) else { return }
            router.playing = PlayRequest(item: item)
        }
        #endif
        // The morning lock from the kids' hub. The TV reads it from the family's shared lists.
        .task {
            HubStore.shared.setKids(model.kids.map { HubKid(id: $0.uuid, name: $0.title) })
            HubRulesBridge.shared.start(rules: model.rules)
            await HubCloud.shared.start()
            await HubCloud.shared.keepUp(every: 15)
        }
        .task {
            while !Task.isCancelled {
                checkHub()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: HubStore.shared.changes) {
            HubRulesBridge.shared.bothWays()
            checkHub()
            checkLearning()
        }
        .onChange(of: model.rules.rules(for: session.user.uuid)) { checkLearning() }
        // A parent blocked, allowed or said yes to something in Plex.
        .onChange(of: HubStore.shared.poked) {
            Task {
                await session.refreshLabels(every: 0)
                router.refreshTick += 1
            }
        }
        .onChange(of: scenePhase == .active, initial: true) { _, inFront in HubCloud.shared.near(inFront) }
        // No screen breaks on the TV, ever. They are a
        // phone and iPad feature. Switch the shared clock off here so nothing left over can start one.
        .task { BreakClock.shared.configure(enabled: false, everyMinutes: 0, lengthSeconds: 0) }
        // The sleep timer is for grown-up profiles only.
        // Going to a kid's profile turns a running one off.
        .task { SleepTimer.shared.turnOff() }
        // A grown-up's phone can start something here. The kid's own rules decide what.
        .task {
            let made = RemoteTarget(snapshot: { RemoteState() }, perform: { command in await remoteIdle(command) })
            remote = made
            RemoteHost.shared.idle = made
        }
        // A show or video takes over the sound, so the podcast or song pauses.
        .onChange(of: router.playing != nil) { _, watching in
            if watching, hubLock != nil { router.playing = nil }
            if watching {
                ListenPlayer.shared.pause()
                AppleMusic.shared.pause()
            }
        }
        .onDisappear {
            if RemoteHost.shared.idle?.id == remote?.id { RemoteHost.shared.idle = nil }
            ListenPlayer.shared.stop()
            AppleMusic.shared.pause()
        }
        .fullScreenCover(isPresented: Binding(get: { ListenPlayer.shared.showingPlayer }, set: { ListenPlayer.shared.showingPlayer = $0 })) {
            TVPodcastPlayerView()
        }
        .fullScreenCover(item: $router.addingToPlaylist) { item in
            TVPlaylistPicker(item: item, kid: true) { router.listsTick += 1 }
                .environment(session)
        }
        // The player is a layer over the tabs so Back reaches it (see TVPlayerScreen).
        .disabled(router.playing != nil)
        .overlay {
            if let request = router.playing {
                TVPlayerScreen(request: request) {
                    router.playing = nil
                    router.refreshTick += 1
                }
                .environment(session)
                .environment(model)
                .environment(router)
                .inFreshWindowAfterSearch()
                .id(request.id)
                .transition(.opacity)
            }
        }
        .overlay {
            if router.preparing { TVPreparing(kid: true) }
            if session.waitingForServer {
                MiruLoading(words: "Can't get your shows right now. Still trying!", font: .kid(44))
            }
        }
    }

    /// Pictures only, in the iPad's colors: kids go by the pictures.
    private func tabPicture(_ which: ShellTab) -> some View {
        TVTabPicture.tab(which.symbol, which.color, selected: "\(tab)" == which.rawValue).accessibilityLabel(which.label)
    }

    /// Learning time started or ended, by the clock or because a parent just changed it.
    private func checkLearning() {
        let now = session.isLearningTime
        guard now != learning else { return }
        learning = now
        feeds = FeedStore()
        if tab == .wishes { tab = .home }
    }

    private func checkHub() {
        guard session.isKid else { return }
        let store = HubStore.shared, kid = session.user.uuid
        let lock = store.plan.lock(for: kid, store.moment, onTV: true, joined: HubCloud.shared.joined)
        guard lock != hubLock else { return }
        hubLock = lock
        if lock != nil {
            router.playing = nil
            if store.plan.settings.lockCoversListen {
                ListenPlayer.shared.pause()
                AppleMusic.shared.pause()
            }
        }
    }

    private func remoteIdle(_ command: RemoteCommand) async -> String? {
        if let hubLock, case .playItem = command { return "\(session.user.title)'s morning list isn't done. \(hubLock.title)" }
        switch command {
        case .playItem(let key):
            let found = await RemoteHost.resolve(key, session: session)
            guard let picked = found.item else { return found.error }
            let line = await RemoteHost.lineUp(picked, session: session)
            guard let first = line.first else { return "Nothing there to play" }
            Speaker.shared.stop()
            router.playing = PlayRequest(item: first, upNext: Array(line.dropFirst()))
            return nil
        case .tune, .channelUp, .channelDown:
            return "Live TV is on grown-up profiles"
        default:
            return "Nothing is playing"
        }
    }

    private func page<Content: View>(locks: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            ZStack {
                SkyBackground()
                if locks, let hubLock { TVHubLocked(lock: hubLock) } else { content() }
            }
            .navigationDestination(for: PlexItem.self) { item in
                TVDetailView(item: item)
            }
            .navigationDestination(for: ChannelRow.self) { channel in
                TVChannelPage(channel: channel)
            }
            .navigationDestination(for: KidListLink.self) { link in
                TVKidListPage(list: link.list)
            }
            .navigationDestination(for: PodcastShow.self) { show in
                TVShowPage(show: show)
            }
            .navigationDestination(for: SongList.self) { list in
                TVSongListPage(listID: list.id)
            }
            .navigationDestination(for: AppleMusicPlaylistLink.self) { link in
                TVAppleMusicPlaylistPage(playlist: link.playlist)
            }
        }
    }
}

/// Who is watching, and the way back to the other faces.
struct TVProfileView: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @State private var showGate = false
    /// Where the grown-up check leads: straight to the grown-up side, or to the list of profiles.
    @State private var afterGate: AfterGate = .profiles
    @State private var opening = false
    @FocusState private var grownUpsFocused: Bool

    private enum AfterGate { case grownUps, profiles }

    /// The Home owner's own profile, the grown-up side the button goes to.
    private var owner: PlexHomeUser? { model.users.first { $0.admin } }

    var body: some View {
        VStack(spacing: 36) {
            AsyncImage(url: session.user.thumb.flatMap(URL.init)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.grape
                        Text(String(session.user.title.prefix(1))).font(.kid(110)).foregroundStyle(Color.ink)
                    }
                }
            }
            .frame(width: 240, height: 240)
            .clipShape(Circle())
            .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 6))
            Text(session.user.title)
                .font(.kid(60))
                .foregroundStyle(.white)
            if session.isKid, let owner {
                // The way in for a grown-up: one button, behind the same lock as everything else.
                TVPill(symbol: "lock.fill", label: opening ? "Opening…" : "Grown-ups", color: .sunshine, words: true) {
                    afterGate = .grownUps
                    if GrownUpCheck.isFresh { openGrownUps(owner) } else { showGate = true }
                }
                .focused($grownUpsFocused)
            }
            TVPill(symbol: "person.2.fill", label: "Switch profile", color: session.isKid ? .white : .sunshine, words: true) {
                // Kids need a grown-up to leave their profile. Grown-ups go straight through.
                afterGate = .profiles
                if !session.isKid || GrownUpCheck.isFresh { model.leaveProfile() } else { showGate = true }
            }
            if session.isKid {
                Text("Grown-ups: press the button, then pass the grown-up check.")
                    .font(.kid(26, .semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .defaultFocus($grownUpsFocused, true)
        .fullScreenCover(isPresented: $showGate) {
            TVParentGate {
                if afterGate == .grownUps, let owner { openGrownUps(owner) } else { model.leaveProfile() }
            }
        }
    }

    /// Opens the owner's grown-up side. A Plex PIN on that profile still has to be typed,
    /// so that case goes through the profile list, which asks for it.
    private func openGrownUps(_ owner: PlexHomeUser) {
        guard !owner.protected else {
            model.leaveProfile()
            return
        }
        opening = true
        Task {
            do {
                try await model.choose(owner, pin: nil)
            } catch {
                model.leaveProfile()
            }
            opening = false
        }
    }
}
