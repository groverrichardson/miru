import SwiftUI

extension View {
    /// Lays player controls out on the whole screen with the same room on the left and right,
    /// so the middle buttons sit in the true middle. On a phone whose dock or side controls are
    /// hidden while a video plays (the iPhone Duo), the space kept for them only on one side used
    /// to pull everything off center. Everything reaches toward the edges with
    /// normal padding, keeping only enough side room to clear a camera cutout or corner.
    func evenSides(horizontal: CGFloat, vertical: CGFloat) -> some View {
        modifier(EvenSides(horizontal: horizontal, vertical: vertical))
    }
}

private struct EvenSides: ViewModifier {
    let horizontal: CGFloat
    let vertical: CGFloat

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            // Controls run out toward the edges: only a little of the side safe area is kept,
            // enough to clear a camera cutout or rounded corner, never a whole dock's worth.
            let side = min(max(insets.leading, insets.trailing), 24) + horizontal
            // Type-erased on purpose: the release compiler stalled for half an hour optimizing
            // this through the big player views otherwise.
            AnyView(content)
                .padding(.horizontal, side)
                .padding(.top, insets.top + vertical)
                .padding(.bottom, insets.bottom + vertical)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
        }
    }
}
