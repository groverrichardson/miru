import SwiftUI

/// The public app's outermost view: the whole app, with a bar on top of it while somebody looks around.
struct PublicRoot: View {
    let model: AppModel

    var body: some View {
        EditionRoot(model: model) { shown in
            VStack(spacing: 0) {
                if Sample.showsSign { SampleBar() }
                RootView()
            }
            .background(Color.skyBottom.ignoresSafeArea())
            .hubRunning(model: shown)
        }
    }
}

/// Always there, so nobody takes the made-up films for something that comes with the app, and one tap from the way out.
private struct SampleBar: View {
    @Environment(\.lookAround) private var lookAround

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Just looking around").font(.subheadline.weight(.bold))
                Text("Made-up family, made-up movies").font(.caption).opacity(0.75)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Connect Plex") { lookAround.end() }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16).frame(minHeight: 44)
                .background(Capsule().fill(Color.ink))
                .accessibilityHint("Leaves the made-up family")
        }
        .foregroundStyle(Color.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 18).padding(.vertical, 5)
        .background(Marquee.gold.ignoresSafeArea(edges: [.top, .horizontal]))
    }
}
