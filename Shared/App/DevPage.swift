#if DEBUG
import SwiftUI

/// For testing: opens a title's page by itself (MIRU_DEV_OPEN=14823). More keys after a comma aren't opened,
/// only asked for like a page would, and what came back is logged next to what the list says.
struct DevPage<Page: View>: ViewModifier {
    @Environment(Session.self) private var session
    @State private var item: PlexItem?
    @ViewBuilder let page: (PlexItem) -> Page

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $item) { page($0) }
            .task {
                let keys = (ProcessInfo.processInfo.environment["MIRU_DEV_OPEN"] ?? "").split(separator: ",").map(String.init)
                guard let first = keys.first else { return }
                item = await session.loadCatalog().first { $0.ratingKey == first }
                for key in keys.dropFirst() {
                    let got = try? await session.api.details(ratingKey: key)?.item
                    NSLog("[open] %@ %d %d", key, got?.viewOffset ?? 0, got?.viewCount ?? 0)
                }
            }
    }
}
#endif
