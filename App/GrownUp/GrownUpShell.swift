import Observation
import SwiftUI

/// The grown-up side: Home, Library, Watchlist, Downloads and Search.
struct GrownUpShell: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @State private var nav = MarqueeNav()
    @State private var watchlist = WatchlistStore()
    @State private var movieNight = MovieNightStore()
    @State private var requests = FamilyRequestsModel()
    @State private var liveGuide = LiveGuide()
    @State private var tab: MarqueeTab = .home

    var body: some View {
        @Bindable var nav = nav
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: MarqueeTab.home) {
                NavigationStack { GrownUpHomeView().marqueeDestinations() }
            }
            Tab("Live TV", systemImage: "play.tv.fill", value: MarqueeTab.live) {
                NavigationStack { LiveTVView() }
            }
            Tab("Library", systemImage: "square.grid.2x2.fill", value: MarqueeTab.library) {
                NavigationStack { GrownUpLibraryView().marqueeDestinations() }
            }
            Tab("Watchlist", systemImage: "bookmark.fill", value: MarqueeTab.watchlist) {
                NavigationStack { WatchlistTab().marqueeDestinations() }
            }
            .badge(session.user.admin ? requests.newCount : 0)
            Tab(value: MarqueeTab.search, role: .search) {
                NavigationStack { GrownUpSearchView().marqueeDestinations() }
            }
        }
        #if DEBUG
        .modifier(DevPage { item in NavigationStack { GrownUpTitlePage(item: item) } })
        #endif
        .tint(Marquee.gold)
        .environment(nav)
        .environment(watchlist)
        .movieNight(movieNight, app: model, session: session)
        .environment(requests)
        .environment(liveGuide)
        .fullScreenCover(item: $nav.watching) { channel in
            LivePlayer(startChannel: channel)
                .environment(session)
                .environment(liveGuide)
        }
        .task { await watchlist.load(session) }
        #if DEBUG
        // For testing: opens Live TV on this channel by itself (MIRU_DEV_LIVE=9).
        .task {
            guard let number = ProcessInfo.processInfo.environment["MIRU_DEV_LIVE"].flatMap(Int.init) else { return }
            await liveGuide.load(session: session)
            nav.watching = liveGuide.data.channels.first { $0.number == number }
        }
        #endif
        // The phone remote: go back to the TV used last, once one has been paired.
        .task {
            RemoteClient.shared.configure(homeID: model.homeID, phoneName: UIDevice.current.name, rules: model.rules)
            if RemoteClient.shared.hasPaired { RemoteClient.shared.browse() }
        }
        .onDisappear {
            RemoteClient.shared.forgetCurrent()
            RemoteClient.shared.stopBrowsing()
        }
        .overlay(alignment: .bottom) { RemoteNotice().padding(.bottom, 50) }
        .task {
            guard session.user.admin else { return }
            await requests.load(session: session, app: model, movieNight: movieNight)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                RemoteClient.shared.disconnect()
                RemoteClient.shared.stopBrowsing()
            } else if phase == .active, RemoteClient.shared.hasPaired {
                RemoteClient.shared.browse()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Back in the app after a while: something may have finished downloading meanwhile.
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
        .fullScreenCover(item: $nav.playing, onDismiss: { nav.refreshTick += 1 }) { request in
            MarqueePlayer(request: request)
                .environment(session)
                .environment(nav)
        }
        .sheet(item: $nav.addingToPlaylist) { item in
            PlaylistPicker(item: item, kid: false) { nav.listsTick += 1 }
                .environment(session)
        }
        .sheet(item: $nav.addingToCollection) { item in
            CollectionPicker(item: item) { nav.listsTick += 1 }
                .environment(session)
        }
        .overlay {
            if nav.preparing { PreparingOverlay(kid: false) }
        }
        .fullScreenCover(isPresented: $nav.showHub) { ParentHubView() }
        .onAppear {
            HubStore.shared.setKids(from: model)
            openHubIfAsked()
        }
        .onChange(of: HubStore.shared.opensHub) { openHubIfAsked() }
        .sheet(isPresented: $nav.showSettings) {
            ParentSettingsView()
        }
        .sheet(isPresented: $nav.showLockSetup) {
            AdultLockSetupView(user: session.user) {}
        }
    }

    private func reloadRequests() {
        guard session.user.admin, requests.loaded else { return }
        Task { await requests.load(session: session, app: model, movieNight: movieNight) }
    }

    /// A tapped "Mia finished something" lands in the hub.
    private func openHubIfAsked() {
        guard HubStore.shared.opensHub else { return }
        HubStore.shared.opensHub = false
        nav.showHub = true
    }
}

extension View {
    /// Every place a grown-up screen can link to.
    func marqueeDestinations() -> some View {
        navigationDestination(for: MarqueeLink.self) { link in
            switch link {
            case .server(let item): GrownUpTitlePage(item: item)
            case .catalog(let item): CatalogTitlePage(item: item)
            case .shelf(let title, let key): ShelfGridView(title: title, key: key)
            case .list(let list): GrownUpListPage(list: list)
            }
        }
    }

    /// The profile picture in the top corner, with Switch Profile and Settings behind it.
    func marqueeProfileMenu() -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) { HubButton() }
            ToolbarItem(placement: .topBarTrailing) { TVRemoteButton() }
            ToolbarItem(placement: .topBarTrailing) { ProfileMenu() }
        }
    }

    /// The dark background every grown-up screen sits on.
    func marqueeBackground() -> some View {
        background(Marquee.background.ignoresSafeArea())
            .toolbarBackground(Marquee.background, for: .navigationBar)
    }
}

/// Opens the Kids' Hub, with how many things wait for a look.
private struct HubButton: View {
    @Environment(MarqueeNav.self) private var nav

    var body: some View {
        let waiting = HubStore.shared.waitingCount
        Button { nav.showHub = true } label: {
            Image(systemName: "checklist")
                .overlay(alignment: .topTrailing) {
                    if waiting > 0 {
                        Text("\(min(waiting, 99))")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(Marquee.gold))
                            .offset(x: 9, y: -8)
                    }
                }
        }
        .accessibilityLabel(waiting == 0 ? "Kids' Hub" : "Kids' Hub, \(waiting) to review")
    }
}

private struct ProfileMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav

    var body: some View {
        Menu {
            Section(session.user.title) {
                Button("Switch Profile", systemImage: "person.2") { model.leaveProfile() }
                Button(settingsLabel, systemImage: "gearshape") { nav.showSettings = true }
                Button("Profile Lock: \(model.rules.rules(for: session.user.uuid).lock?.label ?? "Not Set")", systemImage: "lock") {
                    nav.showLockSetup = true
                }
            }
        } label: {
            AsyncImage(url: session.user.thumb.flatMap(URL.init)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        Marquee.raised
                        Text(String(session.user.title.prefix(1))).font(.headline).foregroundStyle(.white)
                    }
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(Circle())
        }
        .accessibilityLabel("\(session.user.title), profile")
    }


    private var settingsLabel: String {
        let waiting = model.rules.pendingRequests.count
        return waiting == 0 ? "Settings" : "Settings (\(waiting) new)"
    }
}
