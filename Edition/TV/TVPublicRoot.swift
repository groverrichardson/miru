import SwiftUI

/// The public Apple TV app's outermost view. While somebody looks around, a small sign stays in the corner. It never
/// takes the remote's focus. The way out is on "Who's watching?".
struct TVPublicRoot: View {
    let model: AppModel

    var body: some View {
        EditionRoot(model: model) { _ in
            TVRootView()
                .overlay(alignment: .bottomTrailing) {
                    if Sample.showsSign {
                        Text("Just looking around. Made-up movies.")
                            .font(.system(size: 24, weight: .bold)).foregroundStyle(Color.ink)
                            .padding(.horizontal, 24).padding(.vertical, 10)
                            .background(Capsule().fill(Marquee.gold))
                            .padding(30)
                            .allowsHitTesting(false)
                            .ignoresSafeArea()
                    }
                }
        }
    }
}

struct TVLookAroundButton: View {
    @Environment(\.lookAround) private var lookAround
    var body: some View {
        VStack(spacing: 14) {
            TVPill(symbol: "eyes", label: "Look around first", color: .white) { lookAround.start() }
            Text("A made-up family. No Plex needed.").font(.kid(24, .semibold)).foregroundStyle(.white.opacity(0.7))
        }
    }
}

struct TVLeaveSampleButton: View {
    @Environment(\.lookAround) private var lookAround
    var body: some View {
        if Sample.isOn {
            Button { lookAround.end() } label: {
                Label("Done looking? Connect Plex", systemImage: "arrow.right.circle.fill").font(.headline).padding(.horizontal, 30).padding(.vertical, 16)
            }
            .buttonStyle(TVGTile(corner: 40))
        }
    }
}
