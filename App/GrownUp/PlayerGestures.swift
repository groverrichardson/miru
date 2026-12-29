import MediaPlayer
import SwiftUI
import UIKit

/// Which half of the screen a touch landed on.
enum ScreenSide { case left, right }

/// Touch controls over the video, like most video apps:
/// tap shows the controls, double-tap a side jumps 30 seconds (keep tapping to add more),
/// hold a side to scan, and slide up or down on the right for volume, on the left for brightness.
struct PlayerGestureLayer: UIViewRepresentable {
    var onTap: () -> Void
    /// Without these two (the kids' player), double-taps and holds aren't looked for, so a tap answers at once.
    var onJump: ((ScreenSide) -> Void)? = nil
    var onHold: ((ScreenSide, Bool) -> Void)? = nil
    /// How far down the finger has gone since the hold began. Up is negative. A held finger never slides the volume.
    var onHoldMove: ((CGFloat) -> Void)? = nil
    /// Side, how far the finger moved as a share of the screen height (up is positive), and whether it ended.
    var onSlide: (ScreenSide, CGFloat, Bool) -> Void
    /// A sideways flick, with the side the finger moved toward. Live TV uses it to change channel.
    var onSwipe: ((ScreenSide) -> Void)? = nil
    /// When set, up-and-down slides that start in the middle of the screen come here instead
    /// (live TV changes channel with them), and only the outer strips do volume and brightness.
    var onMiddleSlide: ((CGFloat, Bool) -> Void)? = nil
    /// How wide each outer strip is, as a share of the screen width.
    var edgeShare: CGFloat = 0.3
    /// Points a finger has to go up or down before a slide on the sides does anything. Small hands wobble.
    var slack: CGFloat = 0
    /// How much more up-and-down than sideways a slide has to be.
    var upright: CGFloat = 1.2
    /// Slides in the middle may start at the very top or bottom too, like a swipe up from the bottom edge.
    var middleFromEdges = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let coordinator = context.coordinator

        let single = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(single)
        if onJump != nil {
            let double = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped(_:)))
            double.numberOfTapsRequired = 2
            single.require(toFail: double)
            view.addGestureRecognizer(double)
        }
        if onHold != nil {
            let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.held(_:)))
            hold.minimumPressDuration = 0.45
            view.addGestureRecognizer(hold)
        }
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        view.addGestureRecognizer(pan)
        if onSwipe != nil {
            for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
                let swipe = UISwipeGestureRecognizer(target: coordinator, action: #selector(Coordinator.swiped(_:)))
                swipe.direction = direction
                view.addGestureRecognizer(swipe)
            }
        }

        // Having a volume view on screen keeps the system's volume bubble out of the way.
        let volume = MPVolumeView(frame: CGRect(x: -200, y: -200, width: 40, height: 40))
        volume.alpha = 0.01
        view.addSubview(volume)
        SystemVolume.view = volume
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureLayer
        /// After a double-tap, single taps on the same side keep jumping for a moment.
        private var jumping: (side: ScreenSide, until: Date)?

        init(_ parent: PlayerGestureLayer) { self.parent = parent }

        private func side(of recognizer: UIGestureRecognizer) -> ScreenSide {
            guard let view = recognizer.view else { return .right }
            return recognizer.location(in: view).x < view.bounds.midX ? .left : .right
        }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            let side = side(of: recognizer)
            if let jumping, jumping.side == side, jumping.until > Date() {
                self.jumping = (side, Date().addingTimeInterval(0.8))
                parent.onJump?(side)
            } else {
                jumping = nil
                parent.onTap()
            }
        }

        @objc func doubleTapped(_ recognizer: UITapGestureRecognizer) {
            let side = side(of: recognizer)
            jumping = (side, Date().addingTimeInterval(0.8))
            parent.onJump?(side)
        }

        @objc func swiped(_ recognizer: UISwipeGestureRecognizer) {
            parent.onSwipe?(recognizer.direction == .left ? .left : .right)
        }

        @objc func held(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                holdStart = recognizer.location(in: recognizer.view).y
                parent.onHold?(side(of: recognizer), true)
            case .changed: parent.onHoldMove?(recognizer.location(in: recognizer.view).y - holdStart)
            case .ended, .cancelled, .failed: parent.onHold?(side(of: recognizer), false)
            default: break
            }
        }

        private var holdStart: CGFloat = 0
        private var panSide: ScreenSide = .right
        private var panInMiddle = false
        /// The finger has gone far enough to mean it. It stays that way until it lifts.
        private var panCounts = false

        private func isMiddle(_ x: CGFloat, in view: UIView) -> Bool {
            let share = x / max(1, view.bounds.width)
            return parent.onMiddleSlide != nil && share > parent.edgeShare && share < 1 - parent.edgeShare
        }

        /// How far a finger that went `down` points has moved the level, once past the slack.
        static func moved(down: CGFloat, slack: CGFloat, height: CGFloat) -> CGFloat {
            let up = -down
            return (up > 0 ? max(0, up - slack) : min(0, up + slack)) / max(1, height)
        }

        @objc func panned(_ recognizer: UIPanGestureRecognizer) {
            guard let view = recognizer.view else { return }
            switch recognizer.state {
            case .began:
                panSide = side(of: recognizer)
                panInMiddle = isMiddle(recognizer.location(in: view).x - recognizer.translation(in: view).x, in: view)
                panCounts = parent.slack == 0
                ScreenBrightness.screen = view.window?.windowScene?.screen
            case .changed:
                let down = recognizer.translation(in: view).y
                if panInMiddle { parent.onMiddleSlide?(-down / max(1, view.bounds.height), false); return }
                panCounts = panCounts || abs(down) > parent.slack
                if panCounts { parent.onSlide(panSide, Self.moved(down: down, slack: parent.slack, height: view.bounds.height), false) }
            case .ended, .cancelled, .failed:
                let down = recognizer.translation(in: view).y
                if panInMiddle { parent.onMiddleSlide?(-down / max(1, view.bounds.height), true); return }
                if panCounts { parent.onSlide(panSide, Self.moved(down: down, slack: parent.slack, height: view.bounds.height), true) }
            default:
                break
            }
        }

        /// Only up-and-down slides that start away from the top and bottom edges, so the
        /// scrubber, the top buttons and the system's own swipes still work.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
            let velocity = pan.velocity(in: view)
            let start = pan.location(in: view)
            let edge = view.bounds.height * 0.12
            guard abs(velocity.y) > abs(velocity.x) * parent.upright else { return false }
            if parent.middleFromEdges, isMiddle(start.x, in: view) { return true }
            return start.y > edge && start.y < view.bounds.height - edge
        }
    }
}

/// The device volume, set through the system's volume slider (apps have no other way to set it).
@MainActor
enum SystemVolume {
    weak static var view: MPVolumeView?

    private static var slider: UISlider? {
        view?.subviews.compactMap { $0 as? UISlider }.first
    }

    static var level: Float {
        slider?.value ?? AVAudioSession.sharedInstance().outputVolume
    }

    static func set(_ value: Float) {
        slider?.value = min(1, max(0, value))
    }
}

/// The screen brightness for the screen the player is on. The gesture layer says which screen
/// that is, rather than guessing from whichever window is in front.
@MainActor
enum ScreenBrightness {
    weak static var screen: UIScreen?

    static var level: CGFloat {
        get { screen?.brightness ?? 0.5 }
        set { screen?.brightness = min(1, max(0, newValue)) }
    }
}

/// What the gestures show while they work: a level for volume or brightness, a jump count,
/// or the scanning direction.
enum GestureFeedback: Equatable {
    case volume(Float)
    case brightness(CGFloat)
    case jump(ScreenSide, Int)
    case scan(ScreenSide)
}

struct GestureFeedbackView: View {
    let feedback: GestureFeedback
    let time: String

    var body: some View {
        switch feedback {
        case .volume(let level):
            levelBar(symbol: level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", level: Double(level), side: .right)
        case .brightness(let level):
            levelBar(symbol: "sun.max.fill", level: Double(level), side: .left)
        case .jump(let side, let count):
            sideBubble(side) {
                VStack(spacing: 6) {
                    // The same icons as the on-screen buttons, so it's clear what just happened.
                    Image(systemName: count == 1 ? (side == .right ? "goforward.30" : "gobackward.30") : (side == .right ? "goforward" : "gobackward"))
                        .font(.system(size: 34, weight: .semibold))
                    Text("\(side == .right ? "+" : "−")\(count * 30) seconds").font(.subheadline.weight(.semibold))
                }
            }
        case .scan(let side):
            sideBubble(side) {
                VStack(spacing: 6) {
                    Image(systemName: side == .right ? "forward.fill" : "backward.fill").font(.system(size: 30))
                    Text(time).font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
        }
    }

    private func sideBubble<Content: View>(_ side: ScreenSide, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            if side == .right { Spacer() }
            content()
                .foregroundStyle(.white)
                .padding(22)
                .background(Circle().fill(.black.opacity(0.45)))
                .padding(.horizontal, 50)
            if side == .left { Spacer() }
        }
        .allowsHitTesting(false)
    }

    private func levelBar(symbol: String, level: Double, side: ScreenSide) -> some View {
        HStack {
            if side == .right { Spacer() }
            VStack(spacing: 10) {
                Image(systemName: symbol).font(.title3)
                GeometryReader { proxy in
                    ZStack(alignment: .bottom) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(height: max(6, proxy.size.height * level))
                    }
                }
                .frame(width: 6, height: 140)
            }
            .foregroundStyle(.white)
            .padding(.vertical, 16).padding(.horizontal, 14)
            .background(Capsule().fill(.black.opacity(0.5)))
            .padding(.horizontal, 36)
            if side == .left { Spacer() }
        }
        .allowsHitTesting(false)
    }
}
