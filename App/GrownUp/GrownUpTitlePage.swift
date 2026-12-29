import Observation
import SwiftUI

struct GrownUpTitlePage: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @Environment(WatchlistStore.self) private var watchlist
    let item: PlexItem
    @State private var model = TitleModel()
    @State private var summaryOpen = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header(width: proxy.size.width, insets: proxy.safeAreaInsets)
                    if let shown = model.item {
                        content(shown, width: proxy.size.width)
                    } else if model.failed {
                        ContentUnavailableView("Couldn't load this title", systemImage: "wifi.exclamationmark")
                            .padding(.top, 40)
                    } else {
                        MiruLoading().frame(height: 1)
                    }
                }
                .padding(.bottom, 40)
            }
            .scrollClipDisabled()
            .ignoresSafeArea(edges: .top)
        }
        .marqueeBackground()
        .showsWhenReady(model.details != nil || model.failed, kid: false)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .task { if model.item == nil { await model.load(item, session: session) } }
        .onChange(of: nav.refreshTick) { Task { await model.refresh(session: session) } }
        .onChange(of: nav.markTick) { Task { await model.refresh(session: session) } }
    }

    private var shown: PlexItem { model.item ?? item }

    // MARK: Header

    private func header(width: CGFloat, insets: EdgeInsets) -> some View {
        let height = width < 500 ? width * 0.95 : min(560, width * 0.5)
        let fullWidth = EdgeBleed.fullWidth(width, insets)
        return ZStack(alignment: .bottomLeading) {
            PlexPicture(path: shown.art ?? shown.grandparentArt, width: fullWidth, height: height)
            LinearGradient(
                stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.25),
                        .init(color: Marquee.background.opacity(0.9), location: 0.82), .init(color: Marquee.background, location: 1)],
                startPoint: .top, endPoint: .bottom
            )
            VStack(alignment: .leading, spacing: 8) {
                if let logo = shown.clearLogoPath {
                    PlexPicture(path: logo, width: min(width * 0.65, 360), height: 100, contentMode: .fit)
                        .frame(maxWidth: min(width * 0.65, 360), alignment: .leading)
                        .accessibilityLabel(shown.title)
                } else {
                    Text(shown.familyTitle).font(.largeTitle.weight(.heavy)).foregroundStyle(.white).lineLimit(3)
                }
                if let tagline = model.details?.tagline, !tagline.isEmpty {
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
    }

    // MARK: Body

    @ViewBuilder
    private func content(_ shown: PlexItem, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 12) {
                metaRow(shown)
                if let scores = model.details?.orderedScores, !scores.isEmpty { ScoreRow(scores: scores) }
                if let score = shown.commonSense { CommonSenseRow(score: score) }
                actionButtons(shown)
                if let summary = shown.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(summaryOpen ? nil : 4)
                        .onTapGesture { withAnimation { summaryOpen.toggle() } }
                }
                credits
            }
            .padding(.horizontal, 20)

            if shown.isShow { episodesSection(width: width) }
            if let cast = model.details?.cast, !cast.isEmpty { castRow(cast) }
            if let extras = model.details?.extras, !extras.isEmpty { extrasRow(extras, width: width) }
            ForEach(model.details?.related ?? []) { hub in
                let items = session.visible(hub.items)
                if !items.isEmpty {
                    PosterShelf(shelf: MarqueeShelf(id: hub.id, title: hub.title, key: nil, items: items), posterWidth: Marquee.posterWidth(for: width))
                }
            }
            if shown.isMovie { fileInfo(shown).padding(.horizontal, 20) }
        }
        .padding(.top, 6)
    }

    private func metaRow(_ shown: PlexItem) -> some View {
        HStack(spacing: 8) {
            if let year = shown.year { Text(String(year)) }
            if let rating = shown.contentRating { MetaTag(text: rating) }
            if shown.isMovie, let runtime = shown.runtimeText { Text(runtime) }
            if shown.isShow, !model.seasons.isEmpty {
                Text(model.seasons.count == 1 ? "1 Season" : "\(model.seasons.filter { $0.title != "Specials" }.count) Seasons")
            }
            ForEach(shown.media.first?.badges ?? [], id: \.self) { MetaTag(text: $0) }
        }
        .font(.subheadline)
        .foregroundStyle(Marquee.dim)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private var credits: some View {
        let genres = (model.details?.genres ?? shown.genres).prefix(4).joined(separator: ", ")
        let directors = (model.details?.directors ?? []).prefix(2).map(\.name).joined(separator: ", ")
        VStack(alignment: .leading, spacing: 4) {
            if !genres.isEmpty { infoLine("Genre", genres) }
            if !directors.isEmpty { infoLine("Directed by", directors) }
            if let studio = model.details?.studio { infoLine(shown.isShow ? "Network" : "Studio", studio) }
        }
    }

    private func infoLine(_ label: String, _ value: String) -> some View {
        (Text(label + "  ").foregroundStyle(Marquee.faint) + Text(value).foregroundStyle(Marquee.dim))
            .font(.footnote)
            .lineLimit(1)
    }

    // MARK: Buttons

    private func actionButtons(_ shown: PlexItem) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if shown.isShow {
                    if let next = model.nextUp {
                        Button { nav.play(next, session: session) } label: {
                            Label(playLabel(for: next), systemImage: "play.fill")
                        }
                        .buttonStyle(MarqueeButtonStyle(prominent: true))
                        if next.wasStarted { startOverButton(next) }
                    }
                } else {
                    Button { nav.play(shown, session: session) } label: {
                        Label(shown.progress == nil ? "Play" : "Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(MarqueeButtonStyle(prominent: true))
                    if shown.wasStarted { startOverButton(shown) }
                }
                if shown.isShow {
                    Button { nav.shuffle(shown, session: session) } label: {
                        Image(systemName: "shuffle").accessibilityLabel("Shuffle episodes")
                    }
                    .buttonStyle(MarqueeButtonStyle())
                }
                if let trailer = model.details?.trailers.first {
                    Button { nav.playExtra(trailer, session: session) } label: {
                        Label("Trailer", systemImage: "film")
                    }
                    .buttonStyle(MarqueeButtonStyle())
                }
                if let key = PlexDiscoverAPI.catalogKey(fromGuid: shown.guid) {
                    let on = watchlist.contains(key)
                    Button { Task { await watchlist.toggle(key, session: session) } } label: {
                        Image(systemName: on ? "bookmark.fill" : "bookmark")
                            .accessibilityLabel(on ? "Remove from Watchlist" : "Add to Watchlist")
                    }
                    .buttonStyle(MarqueeButtonStyle())
                }
                if shown.isMovie {
                    DownloadButton(item: shown)
                }
                Button { nav.addingToPlaylist = shown } label: {
                    Image(systemName: "text.badge.plus").accessibilityLabel("Add to Playlist")
                }
                .buttonStyle(MarqueeButtonStyle())
                Menu {
                    watchedMenuItems(for: shown, nav: nav, session: session)
                } label: {
                    Image(systemName: nav.isWatched(shown) ? "checkmark.circle.fill" : "checkmark.circle")
                        .accessibilityLabel(nav.isWatched(shown) ? "Watched. Change" : "Mark watched or unwatched")
                }
                .buttonStyle(MarqueeButtonStyle())
            }
        }
        .scrollClipDisabled()
    }

    private func startOverButton(_ item: PlexItem) -> some View {
        Button { nav.play(item, session: session, startOver: true) } label: {
            Label("Start from the beginning", systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(MarqueeButtonStyle())
    }

    private func playLabel(for episode: PlexItem) -> String {
        let code = "S\(episode.parentIndex ?? 0) E\(episode.index ?? 0)"
        return episode.progress != nil && !episode.isWatched ? "Resume \(code)" : "Play \(code)"
    }

    // MARK: Episodes

    private func episodesSection(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if model.seasons.count > 1 {
                    Menu {
                        Picker("Season", selection: $model.season) {
                            ForEach(model.seasons) { Text($0.title).tag(Optional($0.id)) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(model.seasons.first { $0.id == model.season }?.title ?? "Season")
                            Image(systemName: "chevron.down").font(.footnote.weight(.bold))
                        }
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                    }
                } else {
                    Text(model.seasons.first?.title ?? "Episodes").font(.title3.weight(.bold)).foregroundStyle(.white)
                }
                Spacer()
                if let seasonKey = model.season, !model.seasonEpisodes.isEmpty {
                    let allSeen = model.seasonEpisodes.allSatisfy { nav.isWatched($0) }
                    let someSeen = model.seasonEpisodes.contains { nav.isWatched($0) || $0.progress != nil }
                    Menu {
                        if !allSeen {
                            Button("Mark Season as Watched", systemImage: "checkmark.circle") { markSeason(seasonKey, true) }
                        }
                        if someSeen {
                            Button("Mark Season as Unwatched", systemImage: "circle") { markSeason(seasonKey, false) }
                        }
                    } label: {
                        Image(systemName: allSeen ? "checkmark.circle.fill" : "checkmark.circle").font(.title3).foregroundStyle(Marquee.gold)
                    }
                    .accessibilityLabel("Mark season watched or unwatched")
                }
                SeasonDownloadMenu(episodes: model.seasonEpisodes)
            }
            .padding(.horizontal, 20)
            LazyVStack(spacing: 14) {
                ForEach(model.seasonEpisodes) { episode in
                    EpisodeRow(episode: episode, stillWidth: width < 500 ? 140 : 220)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func markSeason(_ seasonKey: String, _ watched: Bool) {
        Task {
            await nav.setWatched(key: seasonKey, parents: [shown.ratingKey], holdsEpisodes: true, watched: watched, session: session)
        }
    }

    // MARK: Cast, extras, file

    private func castRow(_ cast: [PlexPerson]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: "Cast")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(cast.prefix(25)) { person in
                        VStack(spacing: 6) {
                            WebPicture(url: person.thumb.flatMap(URL.init))
                                .frame(width: 76, height: 76)
                                .clipShape(Circle())
                                .overlay {
                                    if person.thumb == nil {
                                        Image(systemName: "person.fill").font(.title2).foregroundStyle(Marquee.faint).accessibilityHidden(true)
                                    }
                                }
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
    }

    private func extrasRow(_ extras: [PlexItem], width: CGFloat) -> some View {
        let cardWidth: CGFloat = width < 500 ? 220 : 280
        return VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: "Trailers & Extras")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(extras.prefix(15)) { extra in
                        Button { nav.playExtra(extra, session: session) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack {
                                    PlexPicture(path: extra.thumb, width: cardWidth, height: cardWidth * 9 / 16)
                                    Image(systemName: "play.circle.fill").font(.system(size: 36)).foregroundStyle(.white.opacity(0.9))
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                Text(extra.title).font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
                                Text(extraKind(extra)).font(.caption).foregroundStyle(Marquee.faint)
                            }
                            .frame(width: cardWidth, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    private func extraKind(_ extra: PlexItem) -> String {
        switch extra.subtype {
        case "trailer": return "Trailer"
        case "behindTheScenes": return "Behind the Scenes"
        case "deletedScene": return "Deleted Scene"
        case "featurette": return "Featurette"
        case "interview": return "Interview"
        case "sceneOrSample": return "Clip"
        default: return extra.runtimeText ?? "Extra"
        }
    }

    private func fileInfo(_ shown: PlexItem) -> some View {
        let media = shown.media.first
        let part = media?.parts.first
        let audio = part?.streams.filter { $0.kind == .audio }.map(\.label) ?? []
        let subtitles = part?.streams.filter { $0.kind == .subtitle }.compactMap(\.language) ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Text("File").font(.title3.weight(.bold)).foregroundStyle(.white).padding(.bottom, 4)
            if let media {
                infoLine("Video", [media.videoResolution.map { $0.lowercased() == "4k" ? "4K" : "\($0)p" }, media.videoCodec?.uppercased(), media.videoProfile]
                    .compactMap { $0 }.joined(separator: " · "))
            }
            if !audio.isEmpty { infoLine("Audio", audio.joined(separator: ", ")) }
            if !subtitles.isEmpty { infoLine("Subtitles", Array(NSOrderedSet(array: subtitles)).compactMap { $0 as? String }.joined(separator: ", ")) }
            if let size = part?.size { infoLine("Size", size.fileSizeText + " · " + (part?.container ?? media?.container ?? "").uppercased()) }
            infoLine("Plays with", media.map { _ in PlayerEngineChoice.playsNatively(shown) ? "Apple's player" : "mpv, untouched" } ?? "")
        }
    }
}

/// One episode in a season list. Tap to play.
struct EpisodeRow: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    let episode: PlexItem
    let stillWidth: CGFloat

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { nav.play(episode, session: session) } label: {
                ZStack(alignment: .bottomLeading) {
                    PlexPicture(path: episode.thumb, width: stillWidth, height: stillWidth * 9 / 16)
                    if let progress = nav.progress(of: episode), !nav.isWatched(episode) { ThinProgress(progress: progress).padding(6) }
                    Image(systemName: "play.fill")
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(7)
                        .background(Circle().fill(.black.opacity(0.55)))
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(width: stillWidth, height: stillWidth * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: (episode.index.map { String($0) + ". " } ?? "") + episode.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    // Tap the circle to mark it watched, tap the check to clear it.
                    Button {
                        let watched = nav.isWatched(episode)
                        Task { await nav.setWatched(episode, !watched, session: session) }
                    } label: {
                        Image(systemName: nav.isWatched(episode) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(nav.isWatched(episode) ? Marquee.gold : Marquee.faint)
                            .font(.body)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(nav.isWatched(episode) ? "Watched. Mark as unwatched" : "Mark as watched")
                }
                Text(episode.runtimeText ?? "").font(.caption).foregroundStyle(Marquee.faint)
                if let summary = episode.summary, !summary.isEmpty {
                    Text(summary).font(.caption).foregroundStyle(Marquee.dim).lineLimit(3)
                }
                DownloadButton(item: episode, compact: true)
            }
        }
        .contextMenu {
            startOverMenuItem(for: episode, nav: nav, session: session)
            watchedMenuItems(for: episode, nav: nav, session: session)
            listMenuItems(for: episode, nav: nav, session: session)
        }
    }
}
