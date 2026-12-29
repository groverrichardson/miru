import Observation
import SwiftUI

struct RequestsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Session.self) private var session
    @Environment(FamilyRequestsModel.self) private var model
    @Environment(MovieNightStore.self) private var movieNight
    @State private var filter = Filter.everyone
    @State private var showHidden = false

    enum Filter: String, CaseIterable, Identifiable {
        case everyone = "Everyone", kids = "Kids", grownUps = "Grown-ups", you = "You"
        var id: String { rawValue }
    }

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            Section {
                ForEach(shown) { request in
                    NavigationLink(value: MarqueeLink.catalog(request.item)) { RequestRow(request: request) }
                        .swipeActions {
                            Button("Hide", systemImage: "eye.slash") { model.hide(request, rules: app.rules) }.tint(.gray)
                        }
                }
            } footer: {
                if model.loaded {
                    Text("Anything on someone's Plex watchlist that isn't on the server, plus what the kids asked for in Miru. Kids' asks never go on a watchlist. A title leaves this list once it's on the server. Swipe left to hide one.")
                }
            }
            if showHidden, !model.hidden.isEmpty {
                Section("Hidden") {
                    ForEach(model.hidden) { request in
                        RequestRow(request: request)
                            .opacity(0.6)
                            .swipeActions {
                                Button("Show", systemImage: "eye") { model.unhide(request, rules: app.rules) }.tint(Marquee.gold)
                            }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .overlay {
            if !model.loaded {
                MiruLoading()
            } else if shown.isEmpty {
                ContentUnavailableView("No requests", systemImage: "tray", description: Text(emptyText))
            }
        }
        .navigationTitle("Requests")
        .marqueeBackground()
        .toolbar {
            if !model.hidden.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Button(showHidden ? "Hide Hidden" : "Show Hidden (\(model.hidden.count))") { showHidden.toggle() }
                        .font(.subheadline)
                }
            }
        }
        .marqueeProfileMenu()
        .refreshable { await model.load(session: session, app: app, movieNight: movieNight) }
        .onAppear { model.markSeen() }
    }

    private var shown: [FamilyRequest] {
        switch filter {
        case .everyone: return model.requests
        case .kids: return model.requests.filter(\.fromKid)
        case .grownUps: return model.requests.filter(\.fromGrownUp)
        case .you: return model.requests.filter(\.fromYou)
        }
    }

    private var emptyText: String {
        switch filter {
        case .everyone: return "Nobody wants anything that isn't already on the server."
        case .kids: return "The kids haven't asked for anything new."
        case .grownUps: return "No grown-up requests right now."
        case .you: return "Nothing on your watchlist is missing from the server."
        }
    }
}

private struct RequestRow: View {
    let request: FamilyRequest

    var body: some View {
        HStack(spacing: 12) {
            WebPicture(url: request.item.thumb.flatMap(URL.init))
                .frame(width: 52, height: 78)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(request.item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                Text([request.item.year.map(String.init), request.item.isShow ? "TV Show" : "Movie", request.item.contentRating]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(Marquee.faint)
                HStack(spacing: 6) {
                    ForEach(request.askers) { asker in
                        Text(asker.isYou ? "You" : asker.name.split(separator: " ").first.map(String.init) ?? asker.name)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(asker.isKid ? .black : .white)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(asker.isKid ? Marquee.gold : Marquee.raised))
                    }
                    if let date = request.newest {
                        Text(date.formatted(.relative(presentation: .named))).font(.caption2).foregroundStyle(Marquee.faint)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// The Watchlist tab. The account owner also gets everybody's requests here, one switch away,
/// so the tab bar keeps room for Search on a phone.
struct WatchlistTab: View {
    @Environment(Session.self) private var session
    @Environment(FamilyRequestsModel.self) private var requests
    @State private var showRequests = false

    var body: some View {
        if session.user.admin {
            Group {
                if showRequests { RequestsView() } else { WatchlistView() }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $showRequests) {
                        Text("Watchlist").tag(false)
                        Text(requests.newCount > 0 ? "Requests (\(requests.newCount))" : "Requests").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }
            }
        } else {
            WatchlistView()
        }
    }
}
