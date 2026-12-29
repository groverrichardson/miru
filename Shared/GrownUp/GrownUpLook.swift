import SwiftUI

/// The grown-up side's look: dark and cinematic, backdrops do the talking, one warm accent
/// the color of a theater marquee bulb.
enum Marquee {
    static let background = Color(hex: 0x0A0A0D)
    static let surface = Color(hex: 0x17171D)
    static let raised = Color(hex: 0x24242C)
    static let gold = Color(hex: 0xF2B544)
    static let dim = Color.white.opacity(0.62)
    static let faint = Color.white.opacity(0.38)

    /// Poster width that fits the screen: three across on a phone, more on an iPad.
    static func posterWidth(for screenWidth: CGFloat) -> CGFloat {
        screenWidth < 500 ? 112 : 150
    }

    /// Grid columns that fill the width exactly: at least three posters across on a phone.
    static func grid(for screenWidth: CGFloat) -> (columns: [GridItem], posterWidth: CGFloat) {
        let spacing: CGFloat = 12
        let usable = max(1, screenWidth - 40)
        let count = max(3, Int((usable + spacing) / (posterWidth(for: screenWidth) + spacing)))
        let width = floor((usable - spacing * CGFloat(count - 1)) / CGFloat(count))
        return (Array(repeating: GridItem(.fixed(width), spacing: spacing), count: count), width)
    }
}

/// A picture from anywhere on the web (cast photos, catalog posters). Server pictures use PlexPicture.
struct WebPicture: View {
    @Environment(\.pageReadiness) private var page
    let url: URL?
    var contentMode: ContentMode = .fill
    /// The picture and the address it came from, so a reused view never shows the last address's picture.
    @State private var loaded: (url: URL, image: UIImage)?

    var body: some View {
        ZStack {
            // A saved copy shows at once; a loaded one only if it is for this address.
            if let shown = url.flatMap(PictureCache.shared.ready) ?? (loaded?.url == url ? loaded?.image : nil) {
                Image(uiImage: shown).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Marquee.raised)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .task(id: url) {
            guard let url else { return }
            // Already saved (another view or a prefetch got it after this one drew): show it now,
            // or this view would sit on its placeholder until something else redrew it.
            if let saved = PictureCache.shared.ready(url) {
                if loaded?.url != url { loaded = (url, saved) }
                return
            }
            page?.waitFor(url)
            defer { page?.arrived(url) }
            // One more try after a short wait if the download failed, so a hiccup doesn't leave a grey box.
            var image = await PictureCache.shared.image(for: url)
            if image == nil, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                image = await PictureCache.shared.image(for: url)
            }
            // Kept even if the view moved on meanwhile: it's for this address, and a picture in hand beats a blank.
            guard let image else { return }
            withAnimation(.easeOut(duration: 0.2)) { loaded = (url, image) }
        }
    }
}

/// What's on a channel, as a picture filling the space it is given: the small copy at once, then the
/// full one. The phone, the Duo and the Apple TV all use it behind the coming channel's name.
struct ChannelArt: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var guide
    let program: LiveProgram?
    /// The full copy, and the address it is for.
    @State private var sharp: (url: URL, image: UIImage)?

    var body: some View {
        GeometryReader { space in
            let small = guide.picture(program, .small(for: space.size), session: session)
            let full = guide.picture(program, .full(for: space.size), session: session)
            ZStack {
                WebPicture(url: small)
                if let full, full != small, let image = PictureCache.shared.ready(full) ?? (sharp?.url == full ? sharp?.image : nil) {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .frame(width: space.size.width, height: space.size.height)
            .clipped()
            .task(id: full) {
                guard let full, full != small, PictureCache.shared.ready(full) == nil else { return }
                // Not for channels flipped straight past.
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let image = await PictureCache.shared.image(for: full), !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) { sharp = (full, image) }
            }
        }
    }
}

/// A server picture that fills whatever space it is given.
struct FillPicture: View {
    let path: String?
    var contentMode: ContentMode = .fill

    var body: some View {
        GeometryReader { proxy in
            PlexPicture(path: path, width: max(1, proxy.size.width), height: max(1, proxy.size.height), contentMode: contentMode)
        }
    }
}

/// Section header for a shelf.
struct ShelfHeader: View {
    let title: String
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.bold)).foregroundStyle(.white)
            Spacer()
            if let action {
                Button("See All", action: action).font(.subheadline.weight(.semibold)).tint(Marquee.gold)
            }
        }
        .padding(.horizontal, 20)
    }
}

/// A poster with its title underneath, like a shelf in a video store.
struct MarqueePoster: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    /// Optional so a poster still works on a screen without the watchlist.
    @Environment(WatchlistStore.self) private var watchlist: WatchlistStore?
    let item: PlexItem
    let width: CGFloat
    var showsTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottom) {
                PlexPicture(path: item.posterPath, width: width, height: width * 1.5)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                if let progress = nav.progress(of: item) {
                    ThinProgress(progress: progress).padding(6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if nav.isWatched(item) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, Marquee.gold)
                        .padding(6)
                } else if item.isShow, let unwatched = unwatchedCount, unwatched > 0 {
                    Text("\(unwatched)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Marquee.gold))
                        .padding(6)
                }
            }
            if showsTitle {
                Text(item.familyTitle)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(Marquee.faint)
                    .lineLimit(1)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .contextMenu {
            startOverMenuItem(for: item, nav: nav, session: session)
            if let watchlist { watchlistMenuItem(for: item, watchlist: watchlist, session: session) }
            watchedMenuItems(for: item, nav: nav, session: session)
            listMenuItems(for: item, nav: nav, session: session)
        }
    }

    private var unwatchedCount: Int? {
        // Just marked unwatched: every episode counts again.
        if nav.watchedOverride[item.ratingKey] == false { return item.leafCount }
        guard let leaves = item.leafCount, let seen = item.viewedLeafCount else { return nil }
        return leaves - seen
    }

    private var caption: String {
        if item.isEpisode, let season = item.parentIndex, let episode = item.index { return "S\(season) · E\(episode)" }
        if item.type == "season" { return item.parentTitle ?? "" }
        return item.year.map(String.init) ?? " "
    }
}

/// Wide card with a progress line, for Continue Watching.
struct MarqueeWideCard: View {
    let item: PlexItem
    let width: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomLeading) {
                PlexPicture(path: item.widePath, width: width, height: width * 9 / 16)
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 6) {
                    Spacer()
                    if let remaining { Text(remaining).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85)) }
                    if let progress = item.progress { ThinProgress(progress: progress) }
                }
                .padding(10)
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            Text(item.familyTitle).font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
            if item.isEpisode {
                Text(episodeLine).font(.caption).foregroundStyle(Marquee.faint).lineLimit(1)
            }
        }
        .frame(width: width)
        .contentShape(Rectangle())
    }

    private var episodeLine: String {
        guard let season = item.parentIndex, let episode = item.index else { return item.title }
        return "S\(season) E\(episode) · \(item.title)"
    }

    private var remaining: String? {
        guard let duration = item.duration, let offset = item.viewOffset, offset > 0 else { return nil }
        let minutes = max(1, (duration - offset) / 60_000)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m left" : "\(minutes)m left"
    }
}

/// The band across the bottom of a poster for a title that isn't on the server yet. Loud on
/// purpose, so nobody picks it for movie night thinking it's ready to play.
struct NotOnServerBand: View {
    static let color = Color(hex: 0xC8372D)
    var big = false

    var body: some View {
        Label("Not on server", systemImage: "externaldrive.badge.xmark")
            .font(big ? .caption.weight(.heavy) : .caption2.weight(.heavy))
            .textCase(.uppercase)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, big ? 10 : 5)
            .padding(.horizontal, 4)
            .background(Self.color)
    }
}

struct ThinProgress: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(Marquee.gold).frame(width: max(4, proxy.size.width * progress))
            }
        }
        .frame(height: 4)
    }
}

/// A small outlined tag like "4K" or "PG-13".
struct MetaTag: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.45), lineWidth: 1))
    }
}

/// The main buttons on a title page.
struct MarqueeButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(prominent ? .black : .white)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(prominent ? AnyShapeStyle(Marquee.gold) : AnyShapeStyle(Color.white.opacity(0.14)))
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Rotten Tomatoes and IMDb scores, compact.
struct ScoreRow: View {
    let scores: [PlexScore]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(scores.prefix(3)) { score in
                HStack(spacing: 5) {
                    Image(systemName: symbol(for: score))
                        .foregroundStyle(color(for: score))
                        .accessibilityHidden(true)
                    Text(score.text).font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.white)
                    Text(score.source ?? "").font(.caption).foregroundStyle(Marquee.faint)
                }
            }
        }
    }

    private func symbol(for score: PlexScore) -> String {
        if score.isRottenTomatoes { return score.type == "critic" ? "seal.fill" : "popcorn.fill" }
        return "star.fill"
    }

    private func color(for score: PlexScore) -> Color {
        if score.isRottenTomatoes { return score.isFresh ? Color(hex: 0xFA320A) : Color(hex: 0x7FB33A) }
        return Marquee.gold
    }
}

/// Common Sense's age, stars and one-line summary on a grown-up title page.
struct CommonSenseRow: View {
    let score: CommonSense

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Common Sense").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                MetaTag(text: score.ageText)
                if let stars = score.stars {
                    CommonSenseStars(stars: stars, color: Marquee.gold, empty: .white.opacity(0.25)).font(.caption)
                }
            }
            if let line = score.oneLiner {
                Text(line).font(.footnote).foregroundStyle(Marquee.dim).lineLimit(2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([score.spoken, score.oneLiner].compactMap { $0 }.joined(separator: ". "))
    }
}

extension PlexItem {
    /// "2h 12m", "48m".
    var runtimeText: String? {
        guard let duration, duration > 0 else { return nil }
        let minutes = duration / 60_000
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

extension Int64 {
    /// "4.8 GB".
    var fileSizeText: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}

/// Lets a full-width backdrop run under side rails and rounded corners (the iPhone Duo's side
/// bar, a phone on its side) so it never looks cut off. Text on it stays clear of them.
struct EdgeBleed: ViewModifier {
    /// Width inside the safe area.
    let width: CGFloat
    let insets: EdgeInsets

    static func fullWidth(_ width: CGFloat, _ insets: EdgeInsets) -> CGFloat { width + insets.leading + insets.trailing }

    func body(content: Content) -> some View {
        content
            .frame(width: Self.fullWidth(width, insets))
            // Centered in the narrower frame it would spill evenly; shift so it spills by each side's own inset.
            .offset(x: (insets.trailing - insets.leading) / 2)
            .frame(width: width)
    }
}

extension View {
    func edgeBleed(width: CGFloat, insets: EdgeInsets) -> some View {
        modifier(EdgeBleed(width: width, insets: insets))
    }
}

/// "Start from the beginning" for a movie, episode or video, first in every long-press menu.
@MainActor @ViewBuilder
func startOverMenuItem(for item: PlexItem, nav: MarqueeNav, session: Session, fromKidsMovieNight: Bool = false) -> some View {
    if item.isPlayable {
        Button("Start from the beginning", systemImage: "arrow.counterclockwise") {
            nav.play(item, session: session, startOver: true, fromKidsMovieNight: fromKidsMovieNight)
        }
    }
}

/// "Mark as Watched" and "Mark as Unwatched" for a long-press menu. Something half watched gets both.
@MainActor @ViewBuilder
func watchedMenuItems(for item: PlexItem, nav: MarqueeNav, session: Session) -> some View {
    let watched = nav.isWatched(item)
    if !watched {
        Button("Mark as Watched", systemImage: "checkmark.circle") {
            Task { await nav.setWatched(item, true, session: session) }
        }
    }
    if watched || nav.isPartlyWatched(item) {
        Button("Mark as Unwatched", systemImage: "circle") {
            Task { await nav.setWatched(item, false, session: session) }
        }
    }
}


/// "Add to Watchlist" (or "Remove from Watchlist") for a movie or show. An episode adds its show.
@MainActor @ViewBuilder
func watchlistMenuItem(for item: PlexItem, watchlist: WatchlistStore, session: Session) -> some View {
    let guid = item.isEpisode ? item.grandparentGuid : (item.isMovie || item.isShow ? item.guid : nil)
    if let key = PlexDiscoverAPI.catalogKey(fromGuid: guid) {
        if watchlist.contains(key) {
            Button("Remove from Watchlist", systemImage: "bookmark.slash") {
                Task { await watchlist.toggle(key, session: session) }
            }
        } else {
            Button(item.isEpisode ? "Add Show to Watchlist" : "Add to Watchlist", systemImage: "bookmark") {
                Task { await watchlist.toggle(key, session: session) }
            }
        }
    }
}

/// "Shuffle" for a show or season, "Add to Playlist" for anything on the server, and
/// "Add to Collection" for a movie or show when the owner is signed in.
@MainActor @ViewBuilder
func listMenuItems(for item: PlexItem, nav: MarqueeNav, session: Session) -> some View {
    if item.isShow || item.type == "season" {
        Button("Shuffle", systemImage: "shuffle") { nav.shuffle(item, session: session) }
    }
    if item.isShow || item.type == "season" || item.isPlayable {
        Button("Add to Playlist…", systemImage: "text.badge.plus") { nav.addingToPlaylist = item }
    }
    // Collections are shared by the whole server, so only the owner can change them.
    if session.user.admin, item.isMovie || item.isShow {
        Button("Add to Collection…", systemImage: "rectangle.stack.badge.plus") { nav.addingToCollection = item }
    }
    #if os(iOS)
    tvRemoteMenuItems(for: item)
    #endif
}

/// Shown while a page's first pictures arrive, so the page appears whole instead of in pieces.
struct MarqueeLoading: View {
    var body: some View {
        MiruLoading(backdrop: .grownUp)
    }
}
