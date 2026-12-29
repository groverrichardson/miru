import SwiftUI

/// Shown while a collection or playlist is lined up to play.
struct TVPreparing: View {
    let kid: Bool

    var body: some View {
        MiruLoading(words: kid ? "Getting it ready…" : "Lining it up…", backdrop: .dim, font: kid ? .kid(40) : .title3.weight(.semibold))
    }
}
