import SwiftUI

/// Covers a screen until its first pictures are in (or a couple of seconds pass),
/// so it appears whole instead of filling in piece by piece. Same idea as the phone app.
struct TVLoadingCover: ViewModifier {
    enum Style { case kids, grownUp }
    let ready: Bool
    var style: Style = .kids

    func body(content: Content) -> some View {
        content.overlay {
            if !ready {
                MiruLoading(backdrop: style == .kids ? .kids : .grownUp)
            }
        }
        .animation(.easeOut(duration: 0.3), value: ready)
    }
}

extension View {
    func tvLoadingCover(ready: Bool, style: TVLoadingCover.Style = .kids) -> some View {
        modifier(TVLoadingCover(ready: ready, style: style))
    }
}

/// Picture addresses the way the TV screens ask for them, for fetching ahead.
@MainActor
enum TVPrefetch {
    static func url(_ path: String?, _ width: CGFloat, _ height: CGFloat, _ session: Session, scale: CGFloat) -> URL? {
        PlexPicture.url(path, width: width, height: height, scale: scale, api: session.api)
    }

    /// Waits for these pictures, two and a half seconds at most.
    static func wait(_ urls: [URL?]) async {
        await PictureCache.shared.prefetch(urls.compactMap { $0 })
    }
}

/// Holds a page behind its loading screen until its data is in and the pictures on its first
/// screen have arrived (pictures check in through `pageReadiness`), six seconds at most.
/// Changing `key` waits again. Same as the phone app's `showsWhenReady`.
private struct TVWhenReady: ViewModifier {
    let loaded: Bool
    let style: TVLoadingCover.Style
    let key: AnyHashable
    @State private var page = PageReadiness()

    func body(content: Content) -> some View {
        content
            .environment(\.pageReadiness, page.ready ? nil : page)
            .tvLoadingCover(ready: page.ready, style: style)
            .onChange(of: loaded, initial: true) { page.dataChanged(loaded: loaded) }
            .onChange(of: key) {
                page = PageReadiness()
                page.dataChanged(loaded: loaded)
            }
            .task(id: key) {
                try? await Task.sleep(for: .seconds(6))
                page.showNow()
            }
    }
}

extension View {
    func tvShowsWhenReady(_ loaded: Bool, style: TVLoadingCover.Style = .kids, key: AnyHashable = 0) -> some View {
        modifier(TVWhenReady(loaded: loaded, style: style, key: key))
    }
}
