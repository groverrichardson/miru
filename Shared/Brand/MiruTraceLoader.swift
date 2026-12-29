import SwiftUI
import UIKit

/// Miru's loading animation: one gold line running clockwise around the play-button outline at a
/// steady speed, bright at the front and fading behind it, so there's no doubt which way it goes.
/// (The first version grew into a full ring and let go again, which looked like it ran backwards.)
enum TraceLoop {
    /// One trip around, in seconds.
    static let lap = 1.6
    /// How much of the outline the line covers, tail included.
    static let length = 0.42
    private static let pieces = 28

    /// Where the front is, 0..<1 of the way around. The outline itself is drawn clockwise.
    static func head(at time: Double) -> Double {
        let turn = (time / lap).truncatingRemainder(dividingBy: 1)
        return turn < 0 ? turn + 1 : turn
    }

    /// The line as layers, each running from its own spot in the tail all the way to the front. Laid on
    /// top of each other they fade smoothly from nothing to full, with no joins to show.
    /// `parts` has two stretches when the line passes the outline's starting point.
    static func layers(at time: Double) -> [(parts: [(from: Double, to: Double)], opacity: Double)] {
        let head = head(at: time)
        var covered = 0.0
        return (0..<pieces).map { index in
            let from = head - length * (1 - Double(index) / Double(pieces))
            // How bright the line is by this spot, and what this layer has to add to get there.
            let wanted = pow(Double(index + 1) / Double(pieces), 1.6)
            let opacity = (wanted - covered) / (1 - covered)
            covered = wanted
            return (from >= 0 ? [(from, head)] : [(from + 1, 1), (0, head)], opacity)
        }
    }
}

/// One clock for every loading icon, so going from one loading screen to the next never starts it over.
@MainActor
final class LoaderClock {
    static let shared = LoaderClock()
    private var began: Date?
    private var lastSeen: Date?

    /// Seconds since the icon came up. Starts at zero again once nothing has loaded for a second.
    func time(at now: Date) -> Double {
        if let lastSeen, abs(now.timeIntervalSince(lastSeen)) < 1 {} else { began = now }
        lastSeen = now
        return now.timeIntervalSince(began ?? now)
    }
}

/// The icon on its own, for a spot inside a page. A loading screen uses `MiruLoading`.
struct MiruTraceLoader: View {
    #if os(tvOS)
    static let standard: CGFloat = 110
    #else
    static let standard: CGFloat = 64
    #endif

    var size: CGFloat = MiruTraceLoader.standard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The outline's box in logo units, with room for the stroke.
    private static let box = CGRect(x: 135, y: 62, width: 201, height: 214)
    static func height(for size: CGFloat) -> CGFloat { size * box.height / box.width }

    var body: some View {
        Group {
            if reduceMotion {
                ProgressView().controlSize(.large).tint(.white)
            } else {
                TimelineView(.animation) { timeline in
                    let line = TraceLoop.layers(at: LoaderClock.shared.time(at: timeline.date))
                    Canvas { context, canvasSize in
                        let scale = canvasSize.width / Self.box.width
                        context.scaleBy(x: scale, y: scale)
                        context.translateBy(x: -Self.box.minX, y: -Self.box.minY)
                        var track = context
                        track.opacity = 0.2
                        track.stroke(MiruLogo.playShape, with: MiruLogo.goldShading, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                        for layer in line {
                            var path = Path()
                            for part in layer.parts { path.addPath(MiruLogo.playShape.trimmedPath(from: part.from, to: part.to)) }
                            var ink = context
                            ink.opacity = layer.opacity
                            ink.stroke(path, with: .color(MiruLogo.line), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
            }
        }
        .frame(width: size, height: Self.height(for: size))
        .accessibilityLabel("Loading")
    }
}

/// Every loading screen in the app. The icon is always the same size and always in the exact middle of
/// the whole screen, wherever this view sits: bars, safe areas, the keyboard, scrolling and the words
/// underneath can't move it. It stays in the middle as the screen turns or a Duo opens and closes.
struct MiruLoading: View {
    enum Backdrop { case none, kids, grownUp, dim }

    var words: String?
    var backdrop: Backdrop = .none
    var font: Font?

    #if os(tvOS)
    private static let gap: CGFloat = 34, wordsWidth: CGFloat = 1100
    #else
    private static let gap: CGFloat = 18, wordsWidth: CGFloat = 290
    #endif

    var body: some View {
        ZStack {
            switch backdrop {
            case .none: EmptyView()
            case .kids: SkyBackground()
            case .grownUp: Marquee.background.ignoresSafeArea()
            case .dim: Color.black.opacity(0.6).ignoresSafeArea()
            }
            ScreenMiddle(content: icon)
            .ignoresSafeArea()
        }
        .allowsHitTesting(backdrop != .none)
        .transition(.opacity)
    }

    private var icon: some View {
        MiruTraceLoader()
            // Hangs off the icon, so any amount of text leaves it where it is.
            .overlay(alignment: .top) {
                if let words {
                    Text(words)
                        .font(font ?? .headline)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .frame(width: Self.wordsWidth)
                        .fixedSize(horizontal: false, vertical: true)
                        .offset(y: MiruTraceLoader.height(for: MiruTraceLoader.standard) + Self.gap)
                }
            }
    }
}

/// Puts its content in the middle of the screen, wherever this view sits. It's placed while the screen
/// is being laid out, before anything is drawn, so not even the first frame is off.
private struct ScreenMiddle<Content: View>: UIViewRepresentable {
    let content: Content

    func makeUIView(context: Context) -> MiddleView<Content> { MiddleView(content) }
    func updateUIView(_ view: MiddleView<Content>, context: Context) { view.host.rootView = content }
    static func dismantleUIView(_ view: MiddleView<Content>, coordinator: ()) { view.stop() }
}

private final class MiddleView<Content: View>: UIView {
    let host: UIHostingController<Content>
    private var link: CADisplayLink?

    init(_ content: Content) {
        host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        host.view.backgroundColor = .clear
        let size = MiruTraceLoader.standard
        host.view.bounds = CGRect(x: 0, y: 0, width: size, height: MiruTraceLoader.height(for: size))
        addSubview(host.view)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        guard window != nil else { return }
        // Follows a page that scrolls or moves without changing size.
        let link = CADisplayLink(target: Tick { [weak self] in self?.place() }, selector: #selector(Tick.fire))
        link.add(to: .main, forMode: .common)
        self.link = link
        place()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    /// A screen this sits in is still sliding or fading in.
    private var arriving: Bool {
        var next: UIResponder? = self
        while let responder = next {
            if let screen = responder as? UIViewController, screen.isBeingPresented || screen.isMovingToParent, screen.transitionCoordinator?.isAnimated == true { return true }
            next = responder.next
        }
        return false
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private func place() {
        guard let window else { return }
        let middle = convert(CGPoint(x: window.bounds.midX, y: window.bounds.midY), from: window)
        if host.view.center != middle { UIView.performWithoutAnimation { host.view.center = middle } }
        // Sliding in with its page: what's on the glass isn't where the page will end up, so the icon waits
        // for it to land. A turning or folding screen also animates, but then the window itself is
        // changing, and the icon stays up.
        var moving = arriving
        if let seen = layer.presentation(), let glass = window.layer.presentation(), glass.bounds.size == window.bounds.size {
            let now = seen.convert(CGPoint.zero, to: glass), end = layer.convert(CGPoint.zero, to: window.layer)
            moving = abs(now.x - end.x) > 2 || abs(now.y - end.y) > 2
        }
        host.view.alpha = moving ? 0 : 1
    }
}

/// CADisplayLink keeps its target alive, so it gets this instead of the view.
private final class Tick: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}
