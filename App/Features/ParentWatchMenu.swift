import SwiftUI

/// Long-press on a kid's poster, card or episode: a grown-up can mark it watched or unwatched
/// for that kid. The math lock sits in front, so kids can't change their own watch history.
struct ParentWatchMenu: ViewModifier {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    let item: PlexItem
    @State private var pending: Bool?
    @State private var showGate = false

    private var partlyWatched: Bool {
        if item.isShow { return (item.viewedLeafCount ?? 0) > 0 && !item.isWatched }
        return item.progress != nil
    }

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if item.isPlayable {
                    Button { router.play(item, session: session, startOver: true) } label: { Label("Start from the beginning", systemImage: "arrow.counterclockwise") }
                }
                if item.isShow {
                    Button { router.shuffle(show: item, session: session) } label: { Label("Shuffle", systemImage: "shuffle") }
                }
                if item.isShow || item.isPlayable {
                    Button { router.addingToPlaylist = item } label: { Label("Add to my playlist", systemImage: "text.badge.plus") }
                }
                if !item.isWatched {
                    Button { ask(true) } label: { Label("Grown-ups: Mark as Watched", systemImage: "checkmark.circle") }
                }
                if item.isWatched || partlyWatched {
                    Button { ask(false) } label: { Label("Grown-ups: Mark as Unwatched", systemImage: "circle") }
                }
            }
            .sheet(isPresented: $showGate) {
                ParentGateView { apply() }
            }
    }

    private func ask(_ watched: Bool) {
        pending = watched
        if GrownUpCheck.isFresh { apply() } else { showGate = true }
    }

    private func apply() {
        guard let watched = pending else { return }
        pending = nil
        Task {
            if watched {
                await session.api.markWatched(ratingKey: item.ratingKey)
            } else {
                await session.api.markUnwatched(ratingKey: item.ratingKey)
            }
            router.refreshTick += 1
            router.marksTick += 1
        }
    }
}

extension View {
    /// Adds the grown-up "mark watched / unwatched" long-press to something a kid can tap.
    func parentWatchMenu(_ item: PlexItem) -> some View {
        modifier(ParentWatchMenu(item: item))
    }
}
