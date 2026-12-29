import SwiftUI

/// Sizes for a screen across the room. The TV canvas is 1920 by 1080.
enum TV {
    static let side: CGFloat = 80
    static let poster: CGFloat = 230
    static let wide: CGFloat = 400
    static let gap: CGFloat = 40
}

/// What the remote is pointing at grows, lifts and gets a white ring.
struct TVFocusStyle: ButtonStyle {
    var corner: CGFloat = 28
    var scale: CGFloat = 1.08

    func makeBody(configuration: Configuration) -> some View {
        FocusBody(configuration: configuration, corner: corner, scale: scale)
    }

    private struct FocusBody: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let corner: CGFloat
        let scale: CGFloat

        var body: some View {
            configuration.label
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .stroke(.white, lineWidth: focused ? 6 : 0)
                )
                .scaleEffect(configuration.isPressed ? scale * 0.96 : (focused ? scale : 1))
                .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: 24, y: 14)
                .animation(.spring(response: 0.25, dampingFraction: 0.7), value: focused)
                .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
        }
    }
}

struct TVPoster: View {
    let item: PlexItem
    var width: CGFloat = TV.poster

    var body: some View {
        PlexPicture(path: item.posterPath, width: width, height: width * 1.5)
            .overlay(alignment: .bottom) {
                if let progress = item.progress { ProgressStripe(progress: progress).padding(12) }
            }
            .overlay(alignment: .topTrailing) {
                if item.isWatched {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: width * 0.18))
                        .foregroundStyle(.white, Color.mint)
                        .padding(10)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .accessibilityLabel(item.familyTitle)
    }
}

/// Wide picture with a play badge. The name goes under it, outside the focus ring.
struct TVWidePicture: View {
    let item: PlexItem
    var isVideo = false
    var width: CGFloat = TV.wide
    var number: Int?

    var body: some View {
        PlexPicture(path: isVideo ? (item.thumb ?? item.widePath) : item.widePath, width: width, height: width * 9 / 16)
            .overlay {
                if number == nil {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: width * 0.2))
                        .foregroundStyle(.white, .black.opacity(0.45))
                }
            }
            .overlay(alignment: .topLeading) {
                if let number {
                    Text(verbatim: String(number))
                        .font(.kid(30))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 12)
                        .frame(minWidth: 58, minHeight: 58, maxHeight: 58)
                        .background(Capsule().fill(.white))
                        .padding(12)
                }
            }
            .overlay(alignment: .topTrailing) {
                if item.isWatched {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white, Color.mint)
                        .padding(10)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress = item.progress { ProgressStripe(progress: progress).padding(12) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

/// A wide card a kid presses to play, with its name underneath.
struct TVPlayCard: View {
    let item: PlexItem
    var isVideo = false
    var title: String?
    var number: Int?
    var width: CGFloat = TV.wide
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Button(action: action) {
                TVWidePicture(item: item, isVideo: isVideo, width: width, number: number)
            }
            .buttonStyle(TVFocusStyle())
            .tvParentWatchMenu(item)
            .accessibilityLabel("Play \(title ?? item.familyTitle)")
            Text(title ?? item.familyTitle)
                .font(.kid(26, .bold))
                .foregroundStyle(.white)
                .lineLimit(isVideo ? 2 : 1)
                .multilineTextAlignment(.leading)
                .frame(width: width, alignment: .topLeading)
        }
    }
}

struct TVRowHeader: View {
    let symbol: String
    let title: String
    let color: Color
    /// For a collection or playlist row: plays the whole thing in a random order.
    var onShuffle: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .heavy))
                .foregroundStyle(Color.ink)
                .frame(width: 62, height: 62)
                .background(Circle().fill(color))
            Text(title)
                .font(.kid(40))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            if let onShuffle {
                Button(action: onShuffle) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 28, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(width: 62, height: 62)
                        .background(Circle().fill(.white.opacity(0.22)))
                }
                .buttonStyle(TVFocusStyle(corner: 40))
                .accessibilityLabel("Shuffle \(title)")
                .padding(.leading, 10)
            }
        }
        .padding(.horizontal, TV.side)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A named row that scrolls sideways.
struct TVRow<Header: View, Content: View>: View {
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: TV.gap) { content }
                    .padding(.horizontal, TV.side)
                    .padding(.vertical, 28)
            }
            .scrollClipDisabled()
        }
    }
}

/// A big button, like Play. Only a picture for kids, the same ones as on the iPad. The words are for VoiceOver, and
/// shown on the few buttons that are for grown-ups.
struct TVPill: View {
    let symbol: String
    let label: String
    var color: Color = .mint
    var words = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if words {
                HStack(spacing: 16) {
                    Image(systemName: symbol)
                    Text(label)
                }
                .font(.kid(38))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 54)
                .padding(.vertical, 26)
                .background(Capsule().fill(color))
            } else {
                // Play is the main one, so it's wider than the rest.
                TVPicture(symbol: symbol, color: color, size: 108, wide: symbol == "play.fill")
            }
        }
        .buttonStyle(TVFocusStyle(corner: 60))
        .accessibilityLabel(label)
    }
}

/// A button that's only a picture.
struct TVPicture: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 86
    var wide = false
    var selected = true

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .heavy))
            .foregroundStyle(selected ? Color.ink : .white)
            .frame(width: wide ? size * 2 : size, height: size)
            .background(Capsule().fill(selected ? color : color.opacity(0.28)))
            .overlay(Capsule().strokeBorder(color, lineWidth: selected ? 0 : 4))
    }
}

/// Tells kids why there is less to pick from right now.
struct TVLearningBanner: View {
    let until: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "book.fill")
            Text("Learning time until \(until)")
        }
        .font(.kid(30))
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 30)
        .padding(.vertical, 14)
        .background(Capsule().fill(Color.mint))
        .padding(.horizontal, TV.side)
    }
}

