import SwiftUI
import UIKit

/// The kids' queue: pictures only, they can't read yet. The first cover is what's on,
/// then what's waiting. A tap plays one, the coral minus takes it out, hold and drag changes the order.
struct KidQueueRow: View {
    enum Side { case podcasts, music }

    let side: Side
    /// Off on the big player, which is already open.
    var opensPlayer = true
    var player: ListenPlayer = .shared
    var deck: MusicDeck = .shared

    @Environment(\.kidMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var still

    struct Item: Identifiable {
        let id: String
        let title: String
        let isOn: Bool
    }

    private var onSize: CGFloat { Self.onSize(roomy: metrics.roomy) }
    private var waitingSize: CGFloat { Self.waitingSize(roomy: metrics.roomy) }
    static func onSize(roomy: Bool) -> CGFloat { roomy ? 150 : 105 }
    static func waitingSize(roomy: Bool) -> CGFloat { roomy ? 120 : 84 }
    static let spacing: CGFloat = 22
    /// Room above and below for the minus, which hangs over a cover's corner.
    static let edge: CGFloat = 18
    static func height(roomy: Bool) -> CGFloat { onSize(roomy: roomy) + edge * 2 }

    // MARK: What's in it

    var items: [Item] {
        var seen: [String: Int] = [:]
        // The same story can be in twice, and each one needs its own name here.
        func key(_ id: String) -> String {
            seen[id, default: 0] += 1
            return "\(id)#\(seen[id]!)"
        }
        switch side {
        case .podcasts:
            let on = player.current
            return ((on.map { [$0] } ?? []) + player.upNext).enumerated().map { at, one in
                Item(id: key(one.id), title: one.title, isOn: at == 0 && on != nil)
            }
        case .music:
            let on = deck.song
            return ((on.map { [$0] } ?? []) + deck.upNext).enumerated().map { at, one in
                Item(id: key(one.id), title: one.title, isOn: at == 0 && on != nil)
            }
        }
    }

    /// Where a cover's place in the row is in Up Next, or nil for the one that's on.
    private func waiting(_ position: Int) -> Int? {
        let offset = items.first?.isOn == true ? 1 : 0
        return position >= offset ? position - offset : nil
    }

    func play(_ position: Int) {
        switch side {
        case .podcasts:
            guard let one = waiting(position).map({ player.upNext[$0] }) ?? player.current else { return }
            player.playNow(one)
            if opensPlayer { player.showingPlayer = true }
        case .music:
            if let at = waiting(position) {
                deck.playUpNext(deck.upNext[at])
            } else if !deck.isPlaying && !deck.isLoading {
                deck.togglePlay()
            }
            if opensPlayer { deck.showingPlayer = true }
        }
    }

    func remove(_ position: Int) {
        switch side {
        case .podcasts:
            if let at = waiting(position) { player.removeUpNext(at: [at]) } else { player.removeCurrent() }
        case .music:
            if let at = waiting(position) { deck.removeUpNext(at: [at]) } else { deck.removeCurrent() }
        }
    }

    /// Dropped on another cover, it takes that one's place. The one that's on stays where it is.
    func move(_ id: String, onto other: String) {
        let all = items
        guard let a = all.firstIndex(where: { $0.id == id }), let b = all.firstIndex(where: { $0.id == other }),
              let from = waiting(a), let to = waiting(b), from != to else { return }
        let destination = to > from ? to + 1 : to
        switch side {
        case .podcasts: player.moveUpNext(from: [from], to: destination)
        case .music:
            deck.moveUpNext(from: [from], to: destination)
        }
    }

    private var playing: Bool {
        if side == .music { return deck.isPlaying }
        return player.isPlaying
    }

    // MARK: Looks

    var body: some View {
        let all = items
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Self.spacing) {
                    if all.isEmpty {
                        emptyFrames
                    } else {
                        ForEach(Array(all.enumerated()), id: \.element.id) { position, item in
                            tile(item, at: position)
                                .id(item.id)
                                .transition(still ? .opacity : .scale(scale: 0.2).combined(with: .opacity))
                        }
                    }
                }
                .padding(.horizontal, metrics.sidePadding)
                .frame(height: Self.height(roomy: metrics.roomy))
                .animation(.spring(response: 0.35, dampingFraction: 0.75), value: all.map(\.id))
            }
            .onChange(of: all.count) { old, new in
                if new > old, let last = items.last { withAnimation { scroll.scrollTo(last.id, anchor: .trailing) } }
            }
        }
        .keyframeAnimator(initialValue: CGFloat(0), trigger: still ? 0 : QueueSpot.shared.hops) { row, lift in
            row.offset(y: lift)
        } keyframes: { _ in
            SpringKeyframe(-14, duration: 0.16)
            SpringKeyframe(0, duration: 0.3)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if opensPlayer { QueueSpot.shared.row = $0 } }
        .onDisappear { if opensPlayer { QueueSpot.shared.row = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue")
    }

    private func tile(_ item: Item, at position: Int) -> some View {
        let size = item.isOn ? onSize : waitingSize
        return Button { play(position) } label: {
            picture(position, size: size)
                .overlay {
                    if item.isOn { RoundedRectangle(cornerRadius: 18).stroke(Color.mint, lineWidth: 6) }
                }
                .overlay(alignment: .bottomLeading) {
                    if item.isOn { MovingBars(moving: playing && !still).padding(10) }
                }
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(item.isOn ? "On now, \(item.title)" : "Play \(item.title)")
        .accessibilityIdentifier("queue.cover")
        .draggable(item.id) { picture(position, size: size) }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            move(id, onto: item.id)
            return true
        }
        .overlay(alignment: .topTrailing) {
            Button { remove(position) } label: {
                Image(systemName: "minus")
                    .font(.system(size: 22, weight: .black)).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(Circle().fill(Color.coral))
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                    .frame(width: 56, height: 56).contentShape(Rectangle())
            }
            .buttonStyle(BouncyButtonStyle())
            .offset(x: 16, y: -16)
            .accessibilityLabel("Take \(item.title) out")
            .accessibilityIdentifier("queue.minus")
        }
    }

    @ViewBuilder private func picture(_ position: Int, size: CGFloat) -> some View {
        switch side {
        case .podcasts:
            let at = waiting(position)
            let one = at.flatMap { player.upNext.indices.contains($0) ? player.upNext[$0] : nil } ?? player.current
            CoverArt(url: one?.artwork, size: size)
        case .music:
            let at = waiting(position)
            let one = at.flatMap { deck.upNext.indices.contains($0) ? deck.upNext[$0] : nil } ?? deck.song
            LibraryArt(artwork: one?.artwork, url: one?.artworkURL, size: size, name: one?.title ?? "", corner: 18)
        }
    }

    /// Three soft places for covers, the first one asking for a plus.
    private var emptyFrames: some View {
        ForEach(0..<3, id: \.self) { at in
            let size = at == 0 ? onSize : waitingSize
            RoundedRectangle(cornerRadius: 18)
                .fill(.white.opacity(at == 0 ? 0.14 : 0.08))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.22), lineWidth: 3))
                .overlay {
                    if at == 0 {
                        Image(systemName: "plus").font(.system(size: size * 0.4, weight: .black)).foregroundStyle(Color.bubblegum)
                    }
                }
                .frame(width: size, height: size)
                .accessibilityElement()
                .accessibilityLabel("Nothing waiting")
                .accessibilityHidden(at > 0)
        }
    }
}

/// A kid's big player: what's on, then the same queue as on the Listen page under the controls.
struct KidPlayerPage<Top: View>: View {
    let queue: KidQueueRow.Side
    var deck: MusicDeck = .shared
    @ViewBuilder let top: (CGSize) -> Top
    @Environment(\.kidMetrics) private var metrics

    var body: some View {
        GeometryReader { proxy in
            let room = CGSize(width: proxy.size.width, height: proxy.size.height - KidQueueRow.height(roomy: metrics.roomy) - 16)
            VStack(spacing: 16) {
                top(room).frame(width: room.width, height: room.height)
                row
            }
        }
    }

    private var row: KidQueueRow {
        var row = KidQueueRow(side: queue, opensPlayer: false)
        row.deck = deck
        return row
    }
}

/// Little bars that dance on the cover that's on.
private struct MovingBars: View {
    let moving: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !moving)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<3, id: \.self) { bar in
                    Capsule().fill(Color.mint)
                        .frame(width: 6, height: moving ? 9 + 15 * abs(sin(time * (3.1 + Double(bar)) + Double(bar))) : [14, 24, 18][bar])
                }
            }
            .frame(height: 24, alignment: .bottom)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.6)))
        .accessibilityHidden(true)
    }
}

/// Where the queue is on screen, so a new cover can fly to it.
@Observable
@MainActor
final class QueueSpot {
    static let shared = QueueSpot()
    /// Goes up when a kid taps a check: the queue hops to say "it's in here".
    private(set) var hops = 0
    @ObservationIgnored var row: CGRect?

    func hop() { hops += 1 }

    /// The place the next cover lands, with `count` covers already in the row.
    static func landing(in row: CGRect, after count: Int, roomy: Bool, padding: CGFloat) -> CGPoint {
        let on = KidQueueRow.onSize(roomy: roomy), waiting = KidQueueRow.waitingSize(roomy: roomy), gap = KidQueueRow.spacing
        let x = count == 0 ? padding + on / 2 : padding + on + gap + CGFloat(count - 1) * (waiting + gap) + waiting / 2
        return CGPoint(x: min(row.minX + x, row.maxX - waiting / 2 - padding), y: row.midY)
    }

    /// A copy of the cover leaves the plus and lands in the queue. With Reduce Motion it only fades.
    /// Away from the Listen page there's no queue to see, so it flies up off the top.
    func fly(_ picture: some View, from start: CGRect, after count: Int, roomy: Bool, padding: CGFloat) {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
        let size: CGFloat = 100
        let host = UIHostingController(rootView: picture)
        guard let flyer = host.view else { return }
        flyer.backgroundColor = .clear
        flyer.isUserInteractionEnabled = false
        flyer.accessibilityElementsHidden = true
        flyer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        flyer.center = CGPoint(x: start.midX, y: start.midY)
        window.addSubview(flyer)
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.5) { flyer.alpha = 0 } completion: { _ in flyer.removeFromSuperview() }
            return
        }
        let end = row.map { Self.landing(in: $0, after: count, roomy: roomy, padding: padding) } ?? CGPoint(x: window.bounds.midX, y: -size)
        let scale = KidQueueRow.waitingSize(roomy: roomy) / size
        UIView.animate(withDuration: 0.6, delay: 0.05, options: [.curveEaseInOut]) {
            flyer.center = end
            flyer.transform = CGAffineTransform(scaleX: scale, y: scale)
        } completion: { _ in
            UIView.animate(withDuration: 0.15) { flyer.alpha = 0 } completion: { _ in flyer.removeFromSuperview() }
            _ = host
        }
    }
}
