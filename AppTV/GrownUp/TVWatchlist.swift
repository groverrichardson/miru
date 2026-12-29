import SwiftUI

/// A watchlist poster.
struct TVWatchlistCard: View {
    @Environment(Session.self) private var session
    @Environment(WatchlistStore.self) private var watchlist
    let item: WishItem
    var width: CGFloat = TVG.poster

    var body: some View {
        TVListedTitleCard(item: item, owned: watchlist.serverItem(for: item), link: watchlist.link(for: item), width: width) {
            Button("Remove from Watchlist", systemImage: "bookmark.slash", role: .destructive) {
                Task { await watchlist.toggle(item.ratingKey, session: session) }
            }
        }
    }
}

/// A poster on a list that can hold titles from anywhere. The ones not on the server are dimmed and say so.
struct TVListedTitleCard<Choices: View>: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let item: WishItem
    let owned: PlexItem?
    let link: MarqueeLink
    var width: CGFloat = TVG.poster
    /// What holding it offers, after watched and unwatched.
    @ViewBuilder let choices: () -> Choices

    /// Starting one of these over plays the movie night show first, the same as from its page.
    private let fromKidsMovieNight = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: link) {
                ZStack(alignment: .bottomLeading) {
                    if let owned {
                        TVGPoster(item: owned, width: width)
                    } else {
                        WebPicture(url: item.thumb.flatMap(URL.init))
                            .frame(width: width, height: width * 1.5)
                            .saturation(0.35)
                            .opacity(0.55)
                            .overlay(alignment: .bottom) { NotOnServerBand(big: true) }
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(NotOnServerBand.color, lineWidth: 3)
                            }
                    }
                }
            }
            .buttonStyle(TVGFocus())
            .contextMenu {
                if let owned {
                    startOverMenuItem(for: owned, nav: nav, session: session, fromKidsMovieNight: fromKidsMovieNight)
                    watchedMenuItems(for: owned, nav: nav, session: session)
                }
                choices()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(owned == nil ? Marquee.dim : .white)
                    .lineLimit(1)
                if owned == nil {
                    Text("Not on the server")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NotOnServerBand.color)
                        .lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
        }
    }
}

/// The Watchlist tab. The account owner also gets everybody's requests here.
struct TVWatchlistTab: View {
    @Environment(AppModel.self) private var app
    @Environment(Session.self) private var session
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(FamilyRequestsModel.self) private var requests
    @State private var showing = Showing.all

    enum Showing: String, CaseIterable, Identifiable {
        case all = "All", ready = "On the Server", missing = "Not on the Server", requests = "Requests"
        var id: String { rawValue }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 30) {
                    ForEach(Showing.allCases.filter { $0 != .requests || session.user.admin }) { option in
                        Button { showing = option } label: {
                            Text(option == .requests && requests.newCount > 0 ? "Requests (\(requests.newCount))" : option.rawValue)
                                .fontWeight(showing == option ? .bold : .regular)
                        }
                        .overlay(alignment: .bottom) {
                            if showing == option { Capsule().fill(Marquee.gold).frame(height: 4).offset(y: 14) }
                        }
                    }
                }
                .focusSection()
                if showing == .requests {
                    TVRequestsList()
                } else {
                    // Ready to watch first, then a clearly separate group for what isn't on the server.
                    let ready = shown.filter { watchlist.serverItem(for: $0) != nil }
                    let missing = shown.filter { watchlist.serverItem(for: $0) == nil }
                    if !ready.isEmpty {
                        LazyVGrid(columns: TVGGrid.columns, alignment: .leading, spacing: 50) {
                            ForEach(ready) { TVWatchlistCard(item: $0) }
                        }
                    }
                    if !missing.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Not on the server yet", systemImage: "externaldrive.badge.xmark")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(NotOnServerBand.color)
                            Text("These can't be played until they're downloaded.")
                                .font(.callout)
                                .foregroundStyle(Marquee.dim)
                        }
                        .padding(.top, ready.isEmpty ? 0 : 30)
                        LazyVGrid(columns: TVGGrid.columns, alignment: .leading, spacing: 50) {
                            ForEach(missing) { TVWatchlistCard(item: $0) }
                        }
                    }
                    if watchlist.loaded && shown.isEmpty {
                        Text("Nothing here. Add titles from any movie or show page. They show up in every Plex app too.")
                            .font(.headline).foregroundStyle(Marquee.dim).padding(.top, 60)
                    }
                }
            }
            .padding(.horizontal, TVG.side)
            .padding(.vertical, 40)
        }
        .tvShowsWhenReady(watchlist.loaded, style: .grownUp)
    }

    private var shown: [WishItem] {
        switch showing {
        case .all, .requests: return watchlist.items
        case .ready: return watchlist.items.filter { watchlist.serverItem(for: $0) != nil }
        case .missing: return watchlist.items.filter { watchlist.serverItem(for: $0) == nil }
        }
    }
}

/// Everybody's requests, for the account owner. Hold on one to hide it.
private struct TVRequestsList: View {
    @Environment(AppModel.self) private var app
    @Environment(FamilyRequestsModel.self) private var model
    @State private var filter = Filter.everyone
    @State private var showHidden = false

    enum Filter: String, CaseIterable, Identifiable {
        case everyone = "Everyone", kids = "Kids", grownUps = "Grown-ups", you = "You"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 24) {
                ForEach(Filter.allCases) { option in
                    Button(option.rawValue) { filter = option }
                        .fontWeight(filter == option ? .bold : .regular)
                }
                Spacer()
                if !model.hidden.isEmpty {
                    Button(showHidden ? "Hide Hidden" : "Show Hidden (\(model.hidden.count))") { showHidden.toggle() }
                }
            }
            .font(.callout)
            .focusSection()
            if !model.loaded {
                MiruLoading().frame(height: 1)
            } else if shown.isEmpty {
                Text("No requests right now.").font(.headline).foregroundStyle(Marquee.dim)
            }
            LazyVGrid(columns: TVGGrid.columns, alignment: .leading, spacing: 50) {
                ForEach(shown) { request in
                    card(request, hidden: false)
                }
                if showHidden {
                    ForEach(model.hidden) { request in card(request, hidden: true) }
                }
            }
            Text("Anything on someone's Plex watchlist that isn't on the server, plus what the kids asked for in Miru. Hold on a title to hide it.")
                .font(.caption).foregroundStyle(Marquee.faint)
        }
        .onAppear { model.markSeen() }
    }

    private func card(_ request: FamilyRequest, hidden: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: MarqueeLink.catalog(request.item)) {
                WebPicture(url: request.item.thumb.flatMap(URL.init))
                    .frame(width: TVG.poster, height: TVG.poster * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .opacity(hidden ? 0.45 : 1)
            }
            .buttonStyle(TVGFocus())
            .contextMenu {
                if hidden {
                    Button("Show Again", systemImage: "eye") { model.unhide(request, rules: app.rules) }
                } else {
                    Button("Hide from Requests", systemImage: "eye.slash") { model.hide(request, rules: app.rules) }
                }
            }
            Text(request.item.title).font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            HStack(spacing: 8) {
                ForEach(request.askers.prefix(3)) { asker in
                    Text(asker.isYou ? "You" : asker.name.split(separator: " ").first.map(String.init) ?? asker.name)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(asker.isKid ? .black : .white)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(asker.isKid ? Marquee.gold : Marquee.raised))
                }
            }
        }
        .frame(width: TVG.poster, alignment: .leading)
    }

    private var shown: [FamilyRequest] {
        switch filter {
        case .everyone: return model.requests
        case .kids: return model.requests.filter(\.fromKid)
        case .grownUps: return model.requests.filter(\.fromGrownUp)
        case .you: return model.requests.filter(\.fromYou)
        }
    }
}
