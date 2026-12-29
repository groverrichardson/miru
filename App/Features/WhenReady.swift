import SwiftUI

/// Shows a page only once it's whole: its data is in and the pictures on its first screen have
/// arrived. Until then the loading screen covers it (the kids' sky, or Miru's for grown-ups).
/// Changing `key` (another section of the same page) waits again. Never longer than six seconds.
private struct WhenReady: ViewModifier {
    let loaded: Bool
    let kid: Bool
    let key: AnyHashable
    @State private var page = PageReadiness()

    func body(content: Content) -> some View {
        content
            .environment(\.pageReadiness, page.ready ? nil : page)
            .overlay {
                if !page.ready {
                    MiruLoading(backdrop: kid ? .kids : .grownUp)
                }
            }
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
    /// Hold this page behind its loading screen until `loaded` and its first pictures are in.
    func showsWhenReady(_ loaded: Bool, kid: Bool, key: AnyHashable = 0) -> some View {
        modifier(WhenReady(loaded: loaded, kid: kid, key: key))
    }
}
