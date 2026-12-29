import SwiftUI
import UIKit

/// In tvOS 27.2's simulator, once a tab has been left the app's main window stops refreshing video: the sound
/// and the clock run on, but the picture stays on its first frame, which is usually black. Apple's own player does
/// it too, and a new window shows video normally. It was first blamed on the Search keyboard, but
/// changing tabs is enough. The family's Apple TV plays fine after changing tabs, so only
/// players opened after a search use a window of their own, as shipped that day. To see video in the simulator
/// after changing tabs, run with MIRU_DEV_WINDOW=1.
@MainActor
enum TVSearchKeyboard {
    #if DEBUG
    static var wasUsed = ProcessInfo.processInfo.environment["MIRU_DEV_WINDOW"] != nil
    #else
    static var wasUsed = false
    #endif
}

extension View {
    /// Shows a player as it is, or in its own window when the main one may no longer refresh video.
    /// Pass it everything it reads from the environment: a new window starts with none.
    @ViewBuilder
    func inFreshWindowAfterSearch() -> some View {
        if TVSearchKeyboard.wasUsed { TVPlayerWindow(content: self).ignoresSafeArea() } else { self }
    }
}

private struct TVPlayerWindow<Content: View>: UIViewRepresentable {
    let content: Content

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.backgroundColor = .black
        // The pairing code normally sits over the main window, which this one covers.
        anchor.makeRoot = { [content] in
            UIHostingController(rootView: content.overlay(alignment: .topTrailing) { TVPairingCode() })
        }
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {}

    static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.close() }

    final class Anchor: UIView {
        var makeRoot: (() -> UIViewController)?
        private var player: UIWindow?
        private weak var home: UIWindow?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard player == nil, let makeRoot, let window, let scene = window.windowScene else { return }
            home = window
            let player = UIWindow(windowScene: scene)
            player.windowLevel = .normal + 1
            player.backgroundColor = .black
            player.rootViewController = makeRoot()
            player.makeKeyAndVisible()
            self.player = player
            self.makeRoot = nil
        }

        /// Takes the player down with its window, and gives the remote back to the app.
        func close() {
            makeRoot = nil
            guard let player else { return }
            self.player = nil
            player.isHidden = true
            player.rootViewController = nil
            home?.makeKeyAndVisible()
        }
    }
}

/// Apple's player in its usual full-screen presentation, for use inside a window of its own.
struct TVPresentedPlayer<Player: View>: View {
    let onClosed: () -> Void
    @ViewBuilder let player: (_ close: @escaping () -> Void) -> Player
    @State private var showing = false

    var body: some View {
        Color.black.ignoresSafeArea()
            .fullScreenCover(isPresented: $showing, onDismiss: onClosed) { player { showing = false } }
            .onAppear { showing = true }
    }
}
