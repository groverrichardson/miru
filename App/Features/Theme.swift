import AVFoundation
import SwiftUI

/// Sizes that grow on iPad and on the unfolded iPhone Duo.
struct KidMetrics {
    let roomy: Bool
    /// Enough room for words next to the tab pictures (iPad on its side).
    var wide = false
    /// The full layout width, for rows that have to fit across it.
    var width: CGFloat = 0

    var posterWidth: CGFloat { roomy ? 200 : 140 }
    var wideWidth: CGFloat { roomy ? 380 : 270 }
    var rowSpacing: CGFloat { roomy ? 22 : 14 }
    var sidePadding: CGFloat { roomy ? 32 : 18 }
    var headerSize: CGFloat { roomy ? 30 : 23 }
    var navButton: CGFloat { roomy ? 76 : 52 }
}

private struct KidMetricsKey: EnvironmentKey {
    static let defaultValue = KidMetrics(roomy: false)
}

extension EnvironmentValues {
    var kidMetrics: KidMetrics {
        get { self[KidMetricsKey.self] }
        set { self[KidMetricsKey.self] = newValue }
    }
}

/// Reads the layout width and hands roomy sizes to everything inside.
struct KidMetricsReader<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            content.environment(\.kidMetrics, KidMetrics(roomy: proxy.size.width >= 700, wide: proxy.size.width >= 1000, width: proxy.size.width))
        }
    }
}

/// Springy press feedback so every tap feels like it worked.
struct BouncyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

struct PosterCard: View {
    @Environment(\.kidMetrics) private var metrics
    let item: PlexItem
    var width: CGFloat?

    var body: some View {
        let w = width ?? metrics.posterWidth
        PlexPicture(path: item.posterPath, width: w, height: w * 1.5)
            .overlay(alignment: .bottom) {
                if let progress = item.progress { ProgressStripe(progress: progress).padding(8) }
            }
            .overlay(alignment: .topTrailing) {
                if item.isWatched {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: w * 0.18))
                        .foregroundStyle(.white, Color.mint)
                        .padding(8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: w * 0.13, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
            .accessibilityLabel(item.familyTitle)
    }
}

/// Wide "keep watching" card: the picture, a big play badge and how far along it is.
struct WideCard: View {
    @Environment(\.kidMetrics) private var metrics
    let item: PlexItem
    /// YouTube videos use their own thumbnail and need two lines for their long names.
    var isVideo = false

    var body: some View {
        let w = metrics.wideWidth
        VStack(alignment: .leading, spacing: 8) {
            PlexPicture(path: isVideo ? (item.thumb ?? item.widePath) : item.widePath, width: w, height: w * 9 / 16)
                .overlay {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: w * 0.24))
                        .foregroundStyle(.white, .black.opacity(0.45))
                        .shadow(radius: 6)
                }
                .overlay(alignment: .bottom) {
                    if let progress = item.progress { ProgressStripe(progress: progress).padding(10) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.45), radius: 10, y: 6)
            Text(item.familyTitle)
                .font(.kid(metrics.roomy ? 20 : 16, .bold))
                .foregroundStyle(.white)
                .lineLimit(isVideo ? 2 : 1)
                .multilineTextAlignment(.leading)
                .frame(width: w, alignment: .topLeading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Play \(item.familyTitle)")
    }
}

/// Round picture button with an icon. The main way kids get around.
struct IconBubble: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 64
    var selected = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .heavy))
            .foregroundStyle(selected ? Color.ink : .white)
            .frame(width: size, height: size)
            .background(Circle().fill(selected ? color : color.opacity(0.28)))
            .overlay(Circle().stroke(color, lineWidth: selected ? 0 : 3))
    }
}

/// The learning time bar, small, over a video that may still finish.
struct LearningPill: View {
    let until: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "book.fill").font(.system(size: 24, weight: .heavy))
            Text("Learning time until \(until)")
        }
        .font(.kid(20))
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 22)
        .padding(.vertical, 12)
        .background(Capsule().fill(Color.mint))
        .accessibilityElement(children: .combine)
    }
}

/// A filled button that's only a picture, like Play. Kids go by pictures, and the words are there for VoiceOver.
struct PictureLabel: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 64
    /// The main one is wider than the rest.
    var wide = false
    var selected = true

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .heavy))
            .foregroundStyle(selected ? Color.ink : .white)
            .frame(width: wide ? size * 2.1 : size, height: size)
            .background(Capsule().fill(selected ? color : color.opacity(0.28)))
            .overlay(Capsule().strokeBorder(color, lineWidth: selected ? 0 : 3))
            .contentShape(Capsule())
    }
}

struct RowHeader: View {
    @Environment(\.kidMetrics) private var metrics
    let symbol: String
    let title: String
    let color: Color
    /// A shuffle button at the end of the header, for rows that are a whole collection or playlist.
    var onShuffle: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: metrics.headerSize * 0.8, weight: .heavy))
                .foregroundStyle(Color.ink)
                .frame(width: metrics.headerSize * 1.6, height: metrics.headerSize * 1.6)
                .background(Circle().fill(color))
            Text(title)
                .font(.kid(metrics.headerSize))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            if let onShuffle {
                Button(action: onShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: metrics.headerSize * 0.7, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: metrics.headerSize * 1.6, height: metrics.headerSize * 1.6)
                        .background(Circle().fill(.white.opacity(0.22)))
                }
                .buttonStyle(BouncyButtonStyle())
                .accessibilityLabel("Shuffle \(title)")
            }
        }
        .padding(.horizontal, metrics.sidePadding)
        .accessibilityAddTraits(.isHeader)
    }
}
