import SwiftUI

/// Sizes for the grown-up side on a TV.
enum TVG {
    static let side: CGFloat = 80
    static let poster: CGFloat = 230
    static let wide: CGFloat = 420
    static let gap: CGFloat = 44
}

/// Posters and cards on the grown-up side: lift and a thin light edge when the remote is on them.
struct TVGFocus: ButtonStyle {
    var corner: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        FocusBody(configuration: configuration, corner: corner)
    }

    private struct FocusBody: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let corner: CGFloat

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 1.02 : (focused ? 1.07 : 1))
                .shadow(color: .black.opacity(focused ? 0.7 : 0), radius: 26, y: 16)
                .brightness(focused ? 0.04 : 0)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

/// A poster with its watched mark and progress, and its name underneath.
struct TVGPoster: View {
    @Environment(MarqueeNav.self) private var nav
    let item: PlexItem
    var width: CGFloat = TVG.poster

    var body: some View {
        PlexPicture(path: item.posterPath, width: width, height: width * 1.5)
            .overlay(alignment: .bottom) {
                if let progress = nav.progress(of: item) { ThinProgress(progress: progress).padding(10) }
            }
            .overlay(alignment: .topTrailing) {
                if nav.isWatched(item) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 30))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.black, Marquee.gold)
                        .padding(10)
                } else if item.isShow, let leaves = item.leafCount, let seen = item.viewedLeafCount, leaves - seen > 0 {
                    Text("\(leaves - seen)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Capsule().fill(Marquee.gold))
                        .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityLabel(item.familyTitle)
    }
}

/// A poster you can open, with the watched menu on a long press and its name under it.
struct TVGPosterLink: View {
    @Environment(Session.self) private var session
    @Environment(MarqueeNav.self) private var nav
    @Environment(WatchlistStore.self) private var watchlist: WatchlistStore?
    let item: PlexItem
    var width: CGFloat = TVG.poster

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: MarqueeLink.server(item)) { TVGPoster(item: item, width: width) }
                .buttonStyle(TVGFocus())
                .contextMenu {
                    startOverMenuItem(for: item, nav: nav, session: session)
                    if let watchlist { watchlistMenuItem(for: item, watchlist: watchlist, session: session) }
                    watchedMenuItems(for: item, nav: nav, session: session)
                    listMenuItems(for: item, nav: nav, session: session)
                }
            Text(item.familyTitle)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(width: width, alignment: .leading)
        }
    }
}

/// A wide picture with how much is left, for Continue Watching and episodes.
struct TVGWide: View {
    @Environment(MarqueeNav.self) private var nav
    let item: PlexItem
    var width: CGFloat = TVG.wide
    var still = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            PlexPicture(path: still ? (item.thumb ?? item.widePath) : item.widePath, width: width, height: width * 9 / 16)
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 8) {
                Spacer()
                if let remaining, !nav.isWatched(item) { Text(remaining).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.9)) }
                if let progress = nav.progress(of: item), !nav.isWatched(item) { ThinProgress(progress: progress) }
            }
            .padding(14)
        }
        .overlay(alignment: .topTrailing) {
            if nav.isWatched(item) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 30))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.black, Marquee.gold)
                    .padding(10)
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var remaining: String? {
        guard let duration = item.duration, let offset = item.viewOffset, offset > 0 else { return nil }
        let minutes = max(1, (duration - offset) / 60_000)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m left" : "\(minutes)m left"
    }
}

/// A named row that scrolls sideways.
struct TVGRow<Content: View>: View {
    let title: String
    var link: MarqueeLink?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if let link {
                    NavigationLink(value: link) {
                        HStack(spacing: 10) {
                            Text(title)
                            Image(systemName: "chevron.right").font(.callout.weight(.bold))
                        }
                    }
                    .buttonStyle(TVGHeaderLink())
                    .accessibilityHint("See all")
                } else {
                    Text(title)
                }
            }
            .font(.title3.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, TVG.side)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: TVG.gap) { content }
                    .padding(.horizontal, TVG.side)
                    .padding(.vertical, 34)
            }
            .scrollClipDisabled()
        }
    }
}

/// Six posters across, the TV's standard wall.
enum TVGGrid {
    static let columns = Array(repeating: GridItem(.fixed(TVG.poster), spacing: 48, alignment: .top), count: 6)
}

/// The dark background every grown-up TV screen sits on.
struct TVGBackground: View {
    var body: some View { Marquee.background.ignoresSafeArea() }
}

extension PlexItem {
    /// "2019 · PG-13 · 1h 52m · Comedy, Family".
    var tvMetaLine: String {
        ([year.map(String.init), contentRating, runtimeText] + genres.prefix(2).map(Optional.some))
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// A row title that opens the whole list. Highlighted, it turns into a gold pill with dark
/// text, so it reads clearly from across the room; otherwise it looks like any row title.
struct TVGHeaderLink: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration)
    }

    private struct Look: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .padding(.horizontal, 22)
                .padding(.vertical, 10)
                .background(Capsule().fill(focused ? Marquee.gold : Color.clear))
                .scaleEffect(configuration.isPressed ? 0.97 : (focused ? 1.04 : 1), anchor: .leading)
                // Unhighlighted, the words line up with the other row titles.
                .padding(.horizontal, -22)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// A key or choice on the grown-up screens: a dark tile that turns white with dark words when
/// the remote is on it, the way tvOS's own buttons do.
struct TVGTile: ButtonStyle {
    var corner: CGFloat = 20

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, corner: corner)
    }

    private struct Look: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let corner: CGFloat

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Marquee.background : Color.white)
                .background(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(focused ? Color.white : Marquee.raised)
                )
                .scaleEffect(configuration.isPressed ? 1.0 : (focused ? 1.06 : 1))
                .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: 20, y: 12)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
