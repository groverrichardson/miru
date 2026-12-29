import SwiftUI

/// A movie or show on the server: the backdrop, what it is, Play, episodes, cast and extras.
struct TVGrownUpTitlePage: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @Environment(WatchlistStore.self) private var watchlist
    @Environment(AppModel.self) private var app
    private let beforeShow = false
    let item: PlexItem
    @State private var model = TitleModel()
    @FocusState private var playFocused: Bool
    @State private var picturesReady = false
    @Environment(\.displayScale) private var displayScale

    private var shown: PlexItem { model.item ?? item }

    var body: some View {
        ZStack(alignment: .top) {
            PlexPicture(path: shown.art ?? shown.grandparentArt, width: 1920, height: 1080)
                .ignoresSafeArea()
            LinearGradient(
                stops: [.init(color: Marquee.background.opacity(0.25), location: 0), .init(color: Marquee.background.opacity(0.75), location: 0.45),
                        .init(color: Marquee.background, location: 0.8)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
            LinearGradient(colors: [Marquee.background.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    header
                    if let loaded = model.item {
                        if loaded.isShow { episodes }
                        if let cast = model.details?.cast, !cast.isEmpty { castRow(cast) }
                        if let extras = model.details?.extras, !extras.isEmpty { extrasRow(extras) }
                        ForEach(model.details?.related ?? []) { hub in
                            let items = session.visible(hub.items)
                            if !items.isEmpty {
                                TVGRow(title: hub.title) { ForEach(items) { TVGPosterLink(item: $0) } }
                            }
                        }
                        if loaded.isMovie { fileInfo(loaded) }
                    } else if model.failed {
                        Text("Couldn't load this title.").font(.headline).foregroundStyle(Marquee.dim).padding(.horizontal, TVG.side)
                    } else {
                        MiruLoading().frame(height: 1)
                    }
                }
                .padding(.bottom, 80)
            }
            .ignoresSafeArea(edges: .horizontal)
        }
        .tvLoadingCover(ready: picturesReady || model.failed, style: .grownUp)
        .task {
            if model.item == nil { await model.load(item, session: session) }
            let page = model.item ?? item
            await TVPrefetch.wait([
                TVPrefetch.url(page.art ?? page.grandparentArt, 1920, 1080, session, scale: displayScale),
                TVPrefetch.url(page.clearLogoPath, 620, 180, session, scale: displayScale),
            ])
            picturesReady = true
        }
        .onChange(of: nav.refreshTick) { Task { await model.refresh(session: session) } }
        .onChange(of: nav.markTick) { Task { await model.refresh(session: session) } }
    }

    // MARK: Top

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer(minLength: 200)
            if let logo = shown.clearLogoPath {
                PlexPicture(path: logo, width: 620, height: 180, contentMode: .fit)
                    .frame(width: 620, height: 180, alignment: .bottomLeading)
                    .accessibilityLabel(shown.familyTitle)
            } else {
                Text(shown.familyTitle).font(.system(size: 72, weight: .heavy)).foregroundStyle(.white).lineLimit(2)
            }
            if let tagline = model.details?.tagline, !tagline.isEmpty {
                Text(tagline).font(.headline.italic()).foregroundStyle(Marquee.dim)
            }
            HStack(spacing: 14) {
                if let year = shown.year { Text(String(year)) }
                if let rating = shown.contentRating { MetaTag(text: rating) }
                if shown.isMovie, let runtime = shown.runtimeText { Text(runtime) }
                if shown.isShow, !model.seasons.isEmpty {
                    let count = model.seasons.filter { $0.title != "Specials" }.count
                    Text(count == 1 ? "1 Season" : "\(count) Seasons")
                }
                ForEach(shown.media.first?.badges ?? [], id: \.self) { MetaTag(text: $0) }
                if let scores = model.details?.orderedScores, !scores.isEmpty { ScoreRow(scores: scores) }
            }
            .font(.headline)
            .foregroundStyle(Marquee.dim)
            if let score = shown.commonSense { CommonSenseRow(score: score) }
            if let summary = shown.summary, !summary.isEmpty {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(4)
                    .frame(maxWidth: 1150, alignment: .leading)
            }
            credits
            buttons.padding(.top, 10)
        }
        .padding(.horizontal, TVG.side)
        .frame(minHeight: 860, alignment: .bottom)
    }

    @ViewBuilder
    private var credits: some View {
        let genres = (model.details?.genres ?? shown.genres).prefix(4).joined(separator: ", ")
        let directors = (model.details?.directors ?? []).prefix(2).map(\.name).joined(separator: ", ")
        HStack(spacing: 40) {
            if !genres.isEmpty { infoLine("Genre", genres) }
            if !directors.isEmpty { infoLine("Directed by", directors) }
            if let studio = model.details?.studio { infoLine(shown.isShow ? "Network" : "Studio", studio) }
        }
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        (Text(label + "  ").foregroundStyle(Marquee.faint) + Text(value).foregroundStyle(Marquee.dim))
            .font(.callout)
            .lineLimit(1)
    }

    private var buttons: some View {
        HStack(spacing: 30) {
            if shown.isShow {
                if let next = model.nextUp {
                    Button { nav.play(next, session: session) } label: {
                        Label(playLabel(for: next), systemImage: "play.fill")
                    }
                    .focused($playFocused)
                    if next.wasStarted { startOverButton(next) }
                }
            } else if model.item != nil {
                Button { nav.play(shown, session: session, fromKidsMovieNight: beforeShow) } label: {
                    Label(shown.progress == nil ? "Play" : "Resume", systemImage: "play.fill")
                }
                .focused($playFocused)
                if shown.wasStarted { startOverButton(shown) }
            }
            if shown.isShow, model.item != nil {
                Button { nav.shuffle(shown, session: session) } label: { Label("Shuffle", systemImage: "shuffle") }
            }
            if let trailer = model.details?.trailers.first {
                Button { nav.playExtra(trailer, session: session) } label: { Label("Trailer", systemImage: "film") }
            }
            if let key = PlexDiscoverAPI.catalogKey(fromGuid: shown.guid) {
                let on = watchlist.contains(key)
                Button { Task { await watchlist.toggle(key, session: session) } } label: {
                    small(on ? "On Watchlist" : "Watchlist", on ? "bookmark.fill" : "bookmark")
                }
            }
            if model.item != nil {
                Button { nav.addingToPlaylist = shown } label: { small("Playlist", "text.badge.plus") }
                let watched = nav.isWatched(shown)
                Button { Task { await nav.setWatched(shown, !watched, session: session) } } label: {
                    Label(watched ? "Watched" : "Mark Watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle")
                }
            }
        }
        // A word never breaks in two.
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .focusSection()
        // The page opens on Play, never on a button that changes something.
        .defaultFocus($playFocused, true)
        .onChange(of: model.item?.ratingKey) { playFocused = true }
        // Tonight's show is looked for early, so Play rarely waits.
    }

    private var startsOver: Bool { shown.isShow ? model.nextUp?.wasStarted == true : model.item?.wasStarted == true }

    private func startOverButton(_ item: PlexItem) -> some View {
        Button { nav.play(item, session: session, startOver: true, fromKidsMovieNight: beforeShow) } label: {
            Label("Start from the beginning", systemImage: "arrow.counterclockwise")
        }
    }

    /// "Start from the beginning" takes the room of these buttons' words, so all of them still fit across the screen.
    @ViewBuilder
    private func small(_ words: String, _ symbol: String) -> some View {
        if startsOver { Image(systemName: symbol).accessibilityLabel(words) } else { Label(words, systemImage: symbol) }
    }

    private func playLabel(for episode: PlexItem) -> String {
        let code = "S\(episode.parentIndex ?? 0) E\(episode.index ?? 0)"
        return episode.progress != nil && !episode.isWatched ? "Resume \(code)" : "Play \(code)"
    }

    // MARK: Episodes

    private var episodes: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 24) {
                        ForEach(model.seasons) { season in
                            Button { model.season = season.id } label: {
                                Text(season.title)
                                    .fontWeight(model.season == season.id ? .bold : .regular)
                            }
                            .overlay(alignment: .bottom) {
                                if model.season == season.id { Capsule().fill(Marquee.gold).frame(height: 4).offset(y: 14) }
                            }
                        }
                        if let seasonKey = model.season, !model.seasonEpisodes.isEmpty {
                            let allSeen = model.seasonEpisodes.allSatisfy { nav.isWatched($0) }
                            Button {
                                Task { await nav.setWatched(key: seasonKey, parents: [shown.ratingKey], holdsEpisodes: true, watched: !allSeen, session: session) }
                            } label: {
                                Label(allSeen ? "Season Watched" : "Mark Season Watched", systemImage: allSeen ? "checkmark.circle.fill" : "checkmark.circle")
                            }
                        }
                    }
                    .padding(.horizontal, TVG.side)
                    .padding(.vertical, 20)
                }
                .scrollClipDisabled()
                .focusSection()
            } else {
                Text(model.seasons.first?.title ?? "Episodes")
                    .font(.title3.weight(.bold)).foregroundStyle(.white).padding(.horizontal, TVG.side)
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: TVG.gap) {
                        ForEach(model.seasonEpisodes) { episode in
                            TVEpisodeCard(episode: episode).id(episode.ratingKey)
                        }
                    }
                    .padding(.horizontal, TVG.side)
                    .padding(.vertical, 34)
                }
                .scrollClipDisabled()
                .onAppear { if let next = model.nextUp?.ratingKey { reader.scrollTo(next, anchor: .leading) } }
            }
            .focusSection()
        }
    }

    // MARK: Cast, extras, file

    private func castRow(_ cast: [PlexPerson]) -> some View {
        TVGRow(title: "Cast") {
            ForEach(cast.prefix(25)) { person in
                // Focusable so the row can be scrolled. Nothing else happens on click.
                Button {} label: {
                    VStack(spacing: 10) {
                        WebPicture(url: person.thumb.flatMap(URL.init))
                            .frame(width: 150, height: 150)
                            .clipShape(Circle())
                        Text(person.name).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                        if let role = person.role { Text(role).font(.caption2).foregroundStyle(Marquee.faint).lineLimit(2) }
                    }
                    .multilineTextAlignment(.center)
                    .frame(width: 170)
                }
                .buttonStyle(TVGFocus(corner: 80))
            }
        }
    }

    private func extrasRow(_ extras: [PlexItem]) -> some View {
        TVGRow(title: "Trailers & Extras") {
            ForEach(extras.prefix(15)) { extra in
                VStack(alignment: .leading, spacing: 12) {
                    Button { nav.playExtra(extra, session: session) } label: {
                        ZStack {
                            PlexPicture(path: extra.thumb, width: 380, height: 380 * 9 / 16)
                            Image(systemName: "play.circle.fill").font(.system(size: 54)).foregroundStyle(.white.opacity(0.9))
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(TVGFocus())
                    Text(extra.title).font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(2).frame(width: 380, alignment: .leading)
                }
            }
        }
    }

    private func fileInfo(_ shown: PlexItem) -> some View {
        let media = shown.media.first
        let part = media?.parts.first
        let audio = part?.streams.filter { $0.kind == .audio }.map(\.label) ?? []
        return VStack(alignment: .leading, spacing: 8) {
            Text("File").font(.title3.weight(.bold)).foregroundStyle(.white)
            if let media {
                infoLine("Video", [media.videoResolution.map { $0.lowercased() == "4k" ? "4K" : "\($0)p" }, media.videoCodec?.uppercased(), media.videoProfile]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            if !audio.isEmpty { infoLine("Audio", audio.joined(separator: ", ")) }
            if let size = part?.size { infoLine("Size", size.fileSizeText + " · " + (part?.container ?? media?.container ?? "").uppercased()) }
            infoLine("Plays with", PlayerEngineChoice.playsNatively(shown) ? "Apple's player" : "mpv, untouched")
        }
        .padding(.horizontal, TVG.side)
    }
}

/// One episode: its still, number and name. Click to play, hold for more.
struct TVEpisodeCard: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let episode: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { nav.play(episode, session: session) } label: { TVGWide(item: episode, width: 400, still: true) }
                .buttonStyle(TVGFocus(corner: 16))
                .contextMenu {
                    startOverMenuItem(for: episode, nav: nav, session: session)
                    watchedMenuItems(for: episode, nav: nav, session: session)
                    listMenuItems(for: episode, nav: nav, session: session)
                }
            Text(verbatim: (episode.index.map { String($0) + ". " } ?? "") + episode.title)
                .font(.callout.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            Text([episode.runtimeText, episode.summary].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Marquee.faint).lineLimit(2)
        }
        .frame(width: 400, alignment: .leading)
    }
}

/// A title that isn't on the server: what it is, and the request (watchlist) button.
struct TVCatalogTitlePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Session.self) private var session
    @Environment(WatchlistStore.self) private var watchlist
    let item: WishItem
    @State private var full: WishItem?
    @State private var details: PlexTitleDetails?
    @State private var loaded = false

    var body: some View {
        let shown = full ?? item
        ZStack {
            WebPicture(url: (shown.art ?? shown.thumb).flatMap(URL.init))
                .frame(width: 1920, height: 1080)
                .ignoresSafeArea()
            LinearGradient(colors: [Marquee.background.opacity(0.95), Marquee.background.opacity(0.55)], startPoint: .leading, endPoint: .trailing)
                .ignoresSafeArea()
            HStack(alignment: .top, spacing: 70) {
                WebPicture(url: shown.thumb.flatMap(URL.init))
                    .frame(width: 360, height: 540)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                VStack(alignment: .leading, spacing: 22) {
                    Text(shown.title).font(.system(size: 64, weight: .heavy)).foregroundStyle(.white).lineLimit(2)
                    HStack(spacing: 14) {
                        if let year = shown.year { Text(String(year)) }
                        if let rating = shown.contentRating { MetaTag(text: rating) }
                        Text(shown.isShow ? "TV Show" : "Movie")
                        if let scores = details?.orderedScores, !scores.isEmpty { ScoreRow(scores: scores) }
                    }
                    .font(.headline).foregroundStyle(Marquee.dim)
                    if let score = shown.commonSense { CommonSenseRow(score: score) }
                    Label("Not on the server", systemImage: "externaldrive.badge.xmark")
                        .font(.callout.weight(.semibold)).foregroundStyle(Marquee.gold)
                    if let summary = shown.summary, !summary.isEmpty {
                        Text(summary).font(.callout).foregroundStyle(.white.opacity(0.88)).lineLimit(6)
                    }
                    let on = watchlist.contains(item.ratingKey)
                    Button { Task { await watchlist.toggle(item.ratingKey, session: session) } } label: {
                        if session.user.admin {
                            Label(on ? "On Watchlist" : "Add to Watchlist", systemImage: on ? "bookmark.fill" : "bookmark")
                        } else {
                            Label(on ? "Requested" : "Request", systemImage: on ? "checkmark.circle.fill" : "hand.raised.fill")
                        }
                    }
                    if !session.user.admin {
                        Text("Requests go on your Plex watchlist, where \(ownerName) sees them. Click again to take it back.")
                            .font(.caption).foregroundStyle(Marquee.faint)
                    }
                    if !loaded { ProgressView() }
                }
                .frame(maxWidth: 1100, alignment: .leading)
            }
            .padding(.horizontal, TVG.side)
        }
        .task {
            guard !loaded else { return }
            if let found = try? await PlexDiscoverAPI(userToken: session.userToken).details(ratingKey: item.ratingKey) {
                full = found.item
                details = found.details
            }
            loaded = true
        }
    }

    private var ownerName: String {
        let full = app.users.first(where: \.admin)?.title ?? "the account owner"
        return full.split(separator: " ").first.map(String.init) ?? full
    }
}
