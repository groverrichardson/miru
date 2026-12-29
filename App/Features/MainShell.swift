import Observation
import SwiftUI

struct MainShell: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @State private var router: Router
    @State private var feeds = FeedStore()
    @State private var tab: ShellTab
    @State private var showGate = false
    @State private var showParentMenu = false
    /// The parent whose passcode was just typed. Only for the menu that follows it.
    @State private var parentHere: String?
    @State private var showYouTubeGate = false
    @State private var showYouTube = false
    @State private var showSettings = false
    @State private var learning = false
    @State private var listenVoice = false
    /// Why Miru is locked right now, if it is (the kids' hub).
    @State private var hubLock: HubPlan.Lock?
    @State private var showHub = false
    @AppStorage("listen.mode") private var listenMode = "podcasts"
    @Environment(\.scenePhase) private var scenePhase

    init(openOn tab: ShellTab = .home, page: KidMusicLink? = nil) {
        let router = Router()
        if let page { router.path.append(page) }
        _tab = State(initialValue: tab)
        _router = State(initialValue: router)
    }

    var body: some View {
        @Bindable var router = router
        KidMetricsReader {
            NavigationStack(path: $router.path) {
                ZStack(alignment: .bottom) {
                    SkyBackground()
                    VStack(spacing: 0) {
                        TopBar(tab: $tab, learning: learning, onAvatar: avatarTapped)
                        if learning { LearningBanner(until: session.learningEndsText) }
                        Group {
                            if let hubLock, isLocked(tab) {
                                HubLockedView(lock: hubLock, onListen: { tab = .listen }) { tab = .today }
                            } else {
                            switch tab {
                            case .today: TodayView()
                            case .home: HomeView()
                            case .watch: WatchView()
                            case .listen: ListenView()
                            case .wishes: WishView()
                            }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    VStack(spacing: 12) {
                        // On the Listen tab the mic looks for podcast episodes instead of shows.
                        if tab != .today, !(hubLock != nil && isLocked(tab)) {
                        MicButton { if tab == .listen { listenVoice = true } else { router.showVoice = true } }
                        }
                    }
                    .padding(.bottom, 18)
                }
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: PlexItem.self) { item in
                    DetailView(item: item)
                }
                .navigationDestination(for: ChannelRow.self) { channel in
                    ChannelPage(channel: channel)
                }
                .navigationDestination(for: KidListLink.self) { link in
                    KidListPage(list: link.list)
                }
                .navigationDestination(for: PodcastShow.self) { show in
                    ShowPage(show: show)
                }
                .navigationDestination(for: SongList.self) { list in
                    SongListPage(listID: list.id)
                }
                .navigationDestination(for: KidMusicLink.self) { link in
                    KidMusicPage(link: link)
                }
                .navigationDestination(for: AppleMusicPlaylistLink.self) { link in
                    AppleMusicPlaylistPage(playlist: link.playlist)
                }
                .navigationDestination(for: StoryList.self) { list in
                    StoryListPage(listID: list.id)
                }
            }
            // What's playing stays at the bottom of every page. Podcasts show on the Listen tab.
            .listenDock(podcasts: tab == .listen, on: !(hubLock != nil && isLocked(.listen)))
        }
        #if DEBUG
        .modifier(DevPage { item in KidMetricsReader { DetailView(item: item) } })
        #endif
        .clockNotice()
        .choreTimers(kid: session.user.uuid) { putAwayForTimer() }
        .breakTakeover()
        .environment(router)
        .environment(feeds)
        .task(id: scenePhase == .active || BreakClock.shared.watching) {
            // The clock runs while a kid's profile is open and the app is in front, or while
            // their video keeps playing off screen (AirPlay). Only watching time counts.
            setUpBreaks()
            guard scenePhase == .active || BreakClock.shared.watching else {
                KeepAwake.set("break", false)
                return
            }
            while !Task.isCancelled {
                // Listening isn't screen time: the clock rests on the Listen tab.
                if tab != .listen { BreakClock.shared.tick() }
                checkHub()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: model.rules.rules(for: session.user.uuid)) {
            setUpBreaks()
            checkLearning()
        }
        .onAppear {
            HubStore.shared.setKids(from: model)
            HubStore.shared.plantStoryLists(StorySeed.all)
            HubAlarms.shared.practiceKid = session.user.uuid
            // A morning list is waiting: start the day there.
            checkHub()
            if let hubLock { tab = hubLock.isTime ? .listen : .today }
        }
        // Checking off the last thing opens Miru right away.
        .onChange(of: HubStore.shared.changes) {
            checkHub()
            checkLearning()
        }
        // A parent blocked, allowed or said yes to something in Plex.
        .onChange(of: HubStore.shared.poked) {
            Task {
                await session.refreshLabels(every: 0)
                router.refreshTick += 1
            }
        }
        // More time from a parent's phone gets here even when the quiet nudge doesn't.
        .task(id: hubLock) { await HubCloud.shared.keepUp(every: hubLock == nil ? 90 : 15) }
        .fullScreenCover(isPresented: $showHub) { ParentHubView(proved: true).environment(model) }
        .onDisappear {
            KeepAwake.set("break", false)
            ScreenClock.shared.closed()
            ListenPlayer.shared.stop()
            MusicDeck.shared.putAway()
            HubAlarms.shared.practiceKid = nil
        }
        // "See the whole show" from the player, a playlist or a plus menu.
        .onChange(of: ListenPlayer.shared.showToOpen) { _, show in
            guard let show else { return }
            ListenPlayer.shared.showToOpen = nil
            let covered = ListenPlayer.shared.showingPlayer || listenVoice
            ListenPlayer.shared.showingPlayer = false
            listenVoice = false
            Task {
                // The page opens underneath, once whatever covers it is gone.
                try? await Task.sleep(for: .milliseconds(covered ? 500 : 350))
                router.path.append(show)
            }
        }
        // A show or video takes over the sound, so the podcast pauses.
        .onChange(of: router.playing != nil) { _, watching in
            if watching, hubLock != nil, !ScreenClock.shared.lettingFinish { return stopWatching() }
            if watching {
                ListenPlayer.shared.pause()
                MusicDeck.shared.showingPlayer = false
                MusicDeck.shared.pause()
            }
        }
        .task {
            // The app was closed during a break: go straight back to what was on.
            guard router.playing == nil, let resume = BreakResume.take(profile: session.user.uuid),
                  let item = try? await session.api.metadata(ratingKey: resume.ratingKey) else { return }
            var queue: [PlexItem] = []
            for key in resume.upNext {
                if let next = try? await session.api.metadata(ratingKey: key) { queue.append(next) }
            }
            // A parent may have blocked it since. Nothing plays until the block list says it's all right.
            await session.loadGuards()
            guard !session.visible([item]).isEmpty else { return }
            queue = session.visible(queue)
            router.playing = PlayRequest(item: item, upNext: queue, startAt: resume.seconds)
        }
        // A parent may have changed the exceptions or blocks on their phone meanwhile.
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await session.refreshLabels() } } }
        .onChange(of: tab) { _, now in if now == .home { Task { await session.refreshLabels() } } }
        // More titles have a known age now, so Home and the poster walls load again.
        .onChange(of: session.agesTick) { router.marksTick += 1 }
        .task {
            learning = session.isLearningTime
            // Get the title list ready before a kid taps the mic, so voice search answers right away.
            await session.loadCatalog()
        }
        .task {
            // Learning time starts and ends by the clock, so look once a minute and rebuild the feeds when it flips.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                checkLearning()
            }
        }
        .fullScreenCover(item: $router.playing, onDismiss: { router.refreshTick += 1 }) { request in
            PlayerScreen(request: request)
                .environment(session)
                .clockNotice()
                .breakTakeover()
        }
        .fullScreenCover(isPresented: Binding(get: { ListenPlayer.shared.showingPlayer }, set: { ListenPlayer.shared.showingPlayer = $0 })) {
            PodcastPlayerView()
                .breakTakeover()
        }
        // Voice search opens it over itself.
        .opensMusicPlayer(on: !listenVoice)
        .fullScreenCover(isPresented: $listenVoice) {
            ListenVoiceView(music: !Edition.isSmall && listenMode == "music")
                .environment(model)
                .environment(session)
                .breakTakeover()
        }
        .fullScreenCover(isPresented: $router.showVoice) {
            VoiceSearchView()
                .environment(session)
                .environment(router)
                .breakTakeover()
        }
        .overlay {
            if router.preparing { PreparingOverlay(kid: true) }
        }
        .overlay {
            if session.waitingForServer {
                MiruLoading(words: "Can't get your shows right now. Still trying!", font: .kid(24))
            }
        }
        .sheet(item: $router.addingToPlaylist) { item in
            PlaylistPicker(item: item, kid: true) { router.listsTick += 1 }
                .environment(session)
                .breakTakeover()
        }
        .sheet(isPresented: $showGate) {
            ParentGateView(onPass: { showParentMenu = true }, onParent: { parentHere = $0 })
        }
        .sheet(isPresented: $showSettings) {
            ParentSettingsView()
        }
        .confirmationDialog(session.user.title, isPresented: $showParentMenu, titleVisibility: .visible) {
            Button("Switch profile") { model.leaveProfile() }
            Button(HubStore.shared.waitingCount == 0 ? "Kids' Hub" : "Kids' Hub (\(HubStore.shared.waitingCount) to review)") { showHub = true }
            Button(model.rules.pendingRequests.isEmpty ? "Parent settings" : "Parent settings (\(model.rules.pendingRequests.count) new)") { showSettings = true }
            Button("Cancel", role: .cancel) { parentHere = nil }
        }
        // Whoever picks the iPad up next starts over.
        .onChange(of: scenePhase) { _, phase in if phase == .background, !showYouTube { parentHere = nil } }
    }

    // MARK: The kids' hub lock

    /// Today is always open, and Listen unless a parent locks it too.
    private func isLocked(_ tab: ShellTab) -> Bool {
        switch tab {
        case .today: return false
        // Bedtime stories keep working when screen time is over.
        case .listen: return HubStore.shared.plan.settings.lockCoversListen && hubLock?.isTime != true
        default: return true
        }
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
        let store = HubStore.shared, kid = session.user.uuid
        guard session.isKid else { return }
        let clock = ScreenClock.shared
        clock.tick(session: session, watching: BreakClock.shared.watching && router.playing != nil, playing: router.playing != nil,
                   inFront: scenePhase == .active)
        let lock = store.plan.lock(for: kid, store.moment, joined: HubCloud.shared.joined) ?? clock.lock
        let timeIsUp = lock != nil && lock == clock.lock
        // They may finish a show when time runs out, but not a minute past what's allowed.
        if timeIsUp, router.playing != nil, !clock.lettingFinish { stopWatching() }
        guard lock != hubLock else { return }
        hubLock = lock
        guard lock != nil, !timeIsUp else { return }
        stopWatching()
        if store.plan.settings.lockCoversListen {
            ListenPlayer.shared.pause()
            MusicDeck.shared.putAway()
        }
    }

    /// Closes whatever is on. The player saves the spot on its way out.
    private func stopWatching() {
        router.playing = nil
        router.showVoice = false
        router.path = NavigationPath()
    }

    /// A parent started a chore timer from their phone. The show keeps its place.
    private func putAwayForTimer() {
        stopWatching()
        ListenPlayer.shared.pause()
        ListenPlayer.shared.showingPlayer = false
        MusicDeck.shared.showingPlayer = false
        MusicDeck.shared.pause()
        listenVoice = false
    }

    private func setUpBreaks() {
        let mine = model.rules.rules(for: session.user.uuid)
        BreakClock.shared.configure(enabled: mine.breaksOn(isKid: session.isKid), everyMinutes: mine.breakEvery, lengthSeconds: mine.breakLength)
    }

    private func avatarTapped() {
        // Kids need a grown-up to leave their profile. Grown-ups go straight through.
        if session.isKid {
            parentHere = nil
            showGate = true
        } else {
            showParentMenu = true
        }
    }
}

private struct TopBar: View {
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    @Binding var tab: ShellTab
    var learning = false
    let onAvatar: () -> Void

    // Wishes are for things they can't watch yet, so they wait until learning time is over.
    private var tabs: [ShellTab] { ShellTab.allCases.filter { !(learning && $0 == .wishes) } }
    private var spacing: CGFloat { metrics.roomy ? 18 : 6 }

    /// Buttons shrink a little on a narrow screen so every tab and the profile picture fit.
    private var button: CGFloat {
        guard metrics.width > 0 else { return metrics.navButton }
        let count = CGFloat(tabs.count + 1)
        // Tabs, a gap of at least the spacing before the profile picture, and the side margins.
        let fits = (metrics.width - metrics.sidePadding * 2 - spacing * count) / count
        return min(metrics.navButton, max(40, fits.rounded(.down)))
    }

    var body: some View {
        // Pictures only, no names: kids go by the pictures. The buttons shrink
        // on a narrow screen so the row never runs past the edges.
        row(labels: false, size: button)
    }

    private func row(labels: Bool, size: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(tabs) { option in
                Button { tab = option } label: {
                    HStack(spacing: 10) {
                        IconBubble(symbol: option.symbol, color: option.color, size: size, selected: tab == option)
                        if labels {
                            Text(option.label)
                                .font(.kid(22))
                                .lineLimit(1)
                                .fixedSize()
                                .foregroundStyle(tab == option ? .white : .white.opacity(0.6))
                        }
                    }
                }
                .buttonStyle(BouncyButtonStyle())
                .accessibilityLabel(option.label)
                .accessibilityAddTraits(tab == option ? .isSelected : [])
            }
            Spacer()
            Button(action: onAvatar) {
                AsyncImage(url: session.user.thumb.flatMap(URL.init)) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        ZStack {
                            Color.grape
                            Text(String(session.user.title.prefix(1))).font(.kid(26)).foregroundStyle(Color.ink)
                        }
                    }
                }
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 3))
                // The break countdown lives on the profile picture: a ring that fills as it gets close.
                .overlay { BreakAvatarRing(size: size) }
            }
            .accessibilityLabel("\(session.user.title), profile")
        }
        .padding(.horizontal, metrics.sidePadding)
        .padding(.vertical, 10)
    }
}

/// Tells kids why there is less to pick from right now.
private struct LearningBanner: View {
    @Environment(\.kidMetrics) private var metrics
    let until: String

    var body: some View {
        // Across the whole screen, so both a kid and a parent see at a glance that it's on.
        HStack(spacing: 14) {
            Image(systemName: "book.fill").font(.system(size: metrics.roomy ? 30 : 24, weight: .heavy))
            Text("Learning time until \(until)")
            Spacer(minLength: 0)
        }
        .font(.kid(metrics.roomy ? 24 : 18))
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Capsule().fill(Color.mint))
        .accessibilityElement(children: .combine)
        .padding(.horizontal, metrics.sidePadding)
        .padding(.bottom, 8)
    }
}

/// The big talk button. Always in the same place.
struct MicButton: View {
    @Environment(\.kidMetrics) private var metrics
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "mic.fill")
                .font(.system(size: metrics.roomy ? 40 : 32, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: metrics.roomy ? 96 : 78, height: metrics.roomy ? 96 : 78)
                .background(
                    Circle().fill(LinearGradient(colors: [.coral, .grape], startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(Circle().stroke(.white, lineWidth: 4))
                .shadow(color: Color.grape.opacity(0.7), radius: 16, y: 6)
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel("Ask for a show")
    }
}
