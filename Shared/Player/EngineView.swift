import SwiftUI
import UIKit

/// Puts whichever engine is playing on screen.
struct EngineView: UIViewRepresentable {
    let engine: PlayerEngine

    func makeUIView(context: Context) -> UIView {
        let holder = Holder()
        holder.backgroundColor = .black
        attach(to: holder)
        return holder
    }

    func updateUIView(_ holder: UIView, context: Context) {
        if engine.view.superview !== holder { attach(to: holder) }
        holder.setNeedsLayout()
    }

    /// Keeps the video exactly the holder's size on every layout, so a change of screen (opening
    /// the Duo) or size always reaches the player's own view, not only when autoresizing notices.
    private final class Holder: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            for video in subviews where video.frame != bounds {
                video.frame = bounds
                video.setNeedsLayout()
                video.layoutIfNeeded()
            }
        }
    }

    private func attach(to holder: UIView) {
        holder.subviews.forEach { $0.removeFromSuperview() }
        let video = engine.view
        video.frame = holder.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(video)
    }
}
