import SwiftUI

/// A title that isn't on the server: what it is, scores, cast, and the watchlist button.
struct CatalogTitlePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Session.self) private var session
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(\.openURL) private var openURL
    let item: WishItem
    @State private var full: WishItem?
    @State private var details: PlexTitleDetails?
    @State private var loaded = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = width < 500 ? width * 0.95 : min(560, width * 0.5)
            let insets = proxy.safeAreaInsets
            let fullWidth = EdgeBleed.fullWidth(width, insets)
            let shown = full ?? item
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        WebPicture(url: (shown.art ?? shown.thumb).flatMap(URL.init))
                            .frame(width: fullWidth, height: height)
                        LinearGradient(
                            stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.25),
                                    .init(color: Marquee.background.opacity(0.9), location: 0.82), .init(color: Marquee.background, location: 1)],
                            startPoint: .top, endPoint: .bottom
                        )
                        VStack(alignment: .leading, spacing: 8) {
                            Text(shown.title).font(.largeTitle.weight(.heavy)).foregroundStyle(.white).lineLimit(3)
                            if let tagline = details?.tagline, !tagline.isEmpty {
                                Text(tagline).font(.subheadline.italic()).foregroundStyle(Marquee.dim).lineLimit(2)
                            }
                        }
                        .padding(.leading, 20 + insets.leading)
                        .padding(.trailing, 20 + insets.trailing)
                        .padding(.bottom, 12)
                    }
                    .frame(width: fullWidth, height: height)
                    .clipped()
                    .edgeBleed(width: width, insets: insets)

                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            if let year = shown.year { Text(String(year)) }
                            if let rating = shown.contentRating { MetaTag(text: rating) }
                            Text(shown.isShow ? "TV Show" : "Movie")
                        }
                        .font(.subheadline)
                        .foregroundStyle(Marquee.dim)

                        Label("Not on the server", systemImage: "externaldrive.badge.xmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Marquee.gold)

                        if let scores = details?.orderedScores, !scores.isEmpty { ScoreRow(scores: scores) }
                        if let score = shown.commonSense { CommonSenseRow(score: score) }

                        HStack(spacing: 10) {
                            let on = watchlist.contains(item.ratingKey)
                            Button { Task { await watchlist.toggle(item.ratingKey, session: session) } } label: {
                                if session.user.admin {
                                    Label(on ? "On Watchlist" : "Add to Watchlist", systemImage: on ? "bookmark.fill" : "bookmark")
                                } else {
                                    Label(on ? "Requested" : "Request", systemImage: on ? "checkmark.circle.fill" : "hand.raised.fill")
                                }
                            }
                            .buttonStyle(MarqueeButtonStyle(prominent: !on))
                            Button { openURL(trailerSearch(shown)) } label: {
                                Label("Trailer", systemImage: "film")
                            }
                            .buttonStyle(MarqueeButtonStyle())
                        }

                        if !session.user.admin {
                            Text("Requests go on your Plex watchlist, where \(ownerName) sees them. Tap again to take it back.")
                                .font(.caption)
                                .foregroundStyle(Marquee.faint)
                        }

                        if let summary = shown.summary, !summary.isEmpty {
                            Text(summary).font(.body).foregroundStyle(.white.opacity(0.88))
                        }
                        let genres = (details?.genres ?? shown.genres).prefix(4).joined(separator: ", ")
                        if !genres.isEmpty {
                            (Text("Genre  ").foregroundStyle(Marquee.faint) + Text(genres).foregroundStyle(Marquee.dim)).font(.footnote)
                        }
                        if let directors = details?.directors, !directors.isEmpty {
                            (Text("Directed by  ").foregroundStyle(Marquee.faint) + Text(directors.prefix(2).map(\.name).joined(separator: ", ")).foregroundStyle(Marquee.dim)).font(.footnote)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)

                    if let cast = details?.cast, !cast.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            ShelfHeader(title: "Cast")
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 14) {
                                    ForEach(cast.prefix(25)) { person in
                                        VStack(spacing: 6) {
                                            WebPicture(url: person.thumb.flatMap(URL.init))
                                                .frame(width: 76, height: 76)
                                                .clipShape(Circle())
                                            Text(person.name).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                                            if let role = person.role {
                                                Text(role).font(.caption2).foregroundStyle(Marquee.faint).lineLimit(2)
                                            }
                                        }
                                        .multilineTextAlignment(.center)
                                        .frame(width: 86)
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                        .padding(.top, 24)
                    }
                    if !loaded { MiruTraceLoader(size: 36).frame(maxWidth: .infinity).padding(.top, 30) }
                }
                .padding(.bottom, 40)
            }
            .scrollClipDisabled()
            .ignoresSafeArea(edges: .top)
        }
        .marqueeBackground()
        .showsWhenReady(loaded, kid: false)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !loaded else { return }
            if let found = try? await PlexDiscoverAPI(userToken: session.userToken).details(ratingKey: item.ratingKey) {
                full = found.item
                details = found.details
            }
            loaded = true
        }
    }

    /// The account owner's first name, who sees every request.
    private var ownerName: String {
        let full = app.users.first(where: \.admin)?.title ?? "the account owner"
        return full.split(separator: " ").first.map(String.init) ?? full
    }

    /// Plex's catalog has no trailer files for titles you don't own, so look one up on YouTube.
    private func trailerSearch(_ item: WishItem) -> URL {
        var parts = URLComponents(string: "https://www.youtube.com/results")!
        parts.queryItems = [URLQueryItem(name: "search_query", value: "\(item.title) \(item.year.map(String.init) ?? "") official trailer")]
        return parts.url!
    }
}
