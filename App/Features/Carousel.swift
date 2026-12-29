import SwiftUI

/// A row of full-width pages you swipe through one at a time, that also moves on by itself.
/// It never turns a page while a finger is on it, and a half swipe settles on whichever page
/// is mostly showing, the way any paging list does.
struct PagingCarousel<Item: Identifiable & Hashable, Page: View>: View where Item.ID: Hashable {
    let items: [Item]
    /// Width of one page.
    let width: CGFloat
    let height: CGFloat
    var interval: Duration = .seconds(7)
    var dotColor: Color = .white
    /// Holds still on the first page, for example while a loading screen covers it.
    var paused = false
    @ViewBuilder let page: (Item) -> Page

    @Environment(\.scenePhase) private var scenePhase
    @State private var current: Item.ID?
    @State private var touching = false

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(items) { item in
                        page(item).frame(width: width, height: height)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $current)
            .defaultScrollAnchor(.leading)
            // The list fills in as rows arrive. A fresh row each time starts on the first page,
            // instead of sitting wherever the old one was and then sliding back.
            .id(items.map(\.id))
            // Only a finger counts. The carousel's own animated page turn doesn't.
            .onScrollPhaseChange { _, phase in touching = phase == .tracking || phase == .interacting || phase == .decelerating }
            .frame(width: width, height: height)

            if items.count > 1 {
                HStack(spacing: 7) {
                    ForEach(items) { item in
                        Circle()
                            .fill(dotColor.opacity(item.id == shownID ? 1 : 0.4))
                            .frame(width: 7, height: 7)
                    }
                }
                .padding(.bottom, 14)
                .accessibilityHidden(true)
            }
        }
        .frame(width: width, height: height)
        .onAppear { current = items.first?.id }
        .onChange(of: items.map(\.id)) { _, ids in current = ids.first }
        // Opening the app again always starts on the first banner, not wherever it was left.
        .onChange(of: scenePhase) { old, phase in
            if phase == .active, old != .active { current = items.first?.id }
        }
        .onChange(of: paused) { if paused { current = items.first?.id } }
        .task(id: "\(String(describing: shownID))|\(touching)|\(paused)|\(scenePhase == .active)") {
            // Moves on by itself, like a lobby display, but only when nobody is touching it.
            guard !touching, !paused, scenePhase == .active, items.count > 1 else { return }
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, !touching, !paused else { return }
            withAnimation(.easeInOut(duration: 0.6)) { current = nextID }
        }
    }

    private var shownID: Item.ID? { current ?? items.first?.id }

    private var nextID: Item.ID? {
        guard let index = items.firstIndex(where: { $0.id == shownID }) else { return items.first?.id }
        return items[(index + 1) % items.count].id
    }
}
