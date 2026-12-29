import SwiftUI
import UIKit

/// Tells the player when the left or right side of the remote's clickpad goes down and
/// comes back up. SwiftUI only reports a move, not how long it was held, so this listens on
/// the window. It never takes a press away from anything: the rest of the screen sees it as before.
struct TVRemotePresses: UIViewRepresentable {
    let onPress: (RemoteScan.Direction, _ down: Bool) -> Void

    func makeUIView(context: Context) -> WatcherView {
        let view = WatcherView()
        view.onPress = onPress
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: WatcherView, context: Context) { view.onPress = onPress }

    static func dismantleUIView(_ view: WatcherView, coordinator: ()) { view.detach() }

    final class WatcherView: UIView {
        var onPress: (RemoteScan.Direction, Bool) -> Void = { _, _ in }
        private var watcher: PressWatcher?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let watcher = PressWatcher { [weak self] direction, down in self?.onPress(direction, down) }
            window.addGestureRecognizer(watcher)
            self.watcher = watcher
        }

        func detach() {
            if let watcher { watcher.view?.removeGestureRecognizer(watcher) }
            watcher = nil
        }
    }
}

/// Tells the player how a thumb moves on the Siri Remote's touch surface, so a paused video
/// can be scrubbed like in Apple's TV app. Listens on the window and recognizes alongside
/// everything else, so focus, clicks and swipes all keep working as before.
struct TVTouchScrub: UIViewRepresentable {
    /// Sideways and up-down points since the last report, and the sideways speed.
    let onDrag: (_ x: Double, _ y: Double, _ speed: Double) -> Void
    let onEnd: () -> Void

    func makeUIView(context: Context) -> WatcherView {
        let view = WatcherView()
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: WatcherView, context: Context) {
        view.onDrag = onDrag
        view.onEnd = onEnd
    }

    static func dismantleUIView(_ view: WatcherView, coordinator: ()) { view.detach() }

    final class WatcherView: UIView, UIGestureRecognizerDelegate {
        var onDrag: (Double, Double, Double) -> Void = { _, _, _ in }
        var onEnd: () -> Void = {}
        private var pan: UIPanGestureRecognizer?
        private var last: CGPoint = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            pan.allowedPressTypes = []
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.delegate = self
            window.addGestureRecognizer(pan)
            self.pan = pan
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
        }

        @objc private func moved(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                last = .zero
                fallthrough
            case .changed:
                let now = pan.translation(in: pan.view)
                let x = now.x - last.x, y = now.y - last.y
                last = now
                onDrag(x, y, pan.velocity(in: pan.view).x)
            case .ended, .cancelled, .failed:
                last = .zero
                onEnd()
            default:
                break
            }
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool { false }
    }
}

/// Watches arrow presses and never recognizes, so it takes nothing from the views underneath.
private final class PressWatcher: UIGestureRecognizer {
    private let report: (RemoteScan.Direction, Bool) -> Void
    private var down: Set<UIPress.PressType> = []

    init(report: @escaping (RemoteScan.Direction, Bool) -> Void) {
        self.report = report
        super.init(target: nil, action: nil)
        allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue), NSNumber(value: UIPress.PressType.rightArrow.rawValue)]
        allowedTouchTypes = []
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    private func direction(_ type: UIPress.PressType) -> RemoteScan.Direction? {
        switch type {
        case .leftArrow: .back
        case .rightArrow: .forward
        default: nil
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        for press in presses {
            guard let which = direction(press.type), !down.contains(press.type) else { continue }
            down.insert(press.type)
            report(which, true)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) { lift(presses) }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) { lift(presses) }

    private func lift(_ presses: Set<UIPress>) {
        for press in presses {
            guard let which = direction(press.type), down.remove(press.type) != nil else { continue }
            report(which, false)
        }
        if down.isEmpty { state = .failed }
    }

    override func reset() {
        super.reset()
        // A press the system cut off still counts as let go.
        for type in down { if let which = direction(type) { report(which, false) } }
        down.removeAll()
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}
