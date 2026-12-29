import SwiftUI

/// "On Mia's and Theo's iPads." right after a parent changes something, at the bottom of the screen.
private struct ArrivalNote: ViewModifier {
    @State private var words: String?

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom) {
                if let words {
                    Text(words)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .padding(.horizontal, 20)
                        .padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onTapGesture { HubArrivals.shared.forget() }
                }
            }
            .animation(.easeOut(duration: 0.2), value: words)
            // Answers come at any moment, and "not open" only after a while.
            .task {
                while !Task.isCancelled {
                    words = HubCloud.shared.joined || RemoteClient.shared.hasPaired ? HubArrivals.shared.words() : nil
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
    }
}

extension View {
    /// Tells the parent on this screen where their last change has arrived.
    func arrivalNote() -> some View { modifier(ArrivalNote()) }
}
