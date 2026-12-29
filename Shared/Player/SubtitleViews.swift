import SwiftUI

struct ExternalSubtitle: Identifiable, Hashable {
    let id: String
    let label: String
    let language: String?
    let url: URL
}

struct SubtitleOverlay: View {
    let state: PlayerState
    let cues: [SubtitleCue]
    let raised: Bool
    /// Seconds later (+) or earlier (-) than the file says.
    var delay: Double = 0
    /// Shown small over the line, like who made the captions.
    var note: String?

    /// One line after the other as one, unless they're two people talking.
    static func runOn(_ text: String) -> String {
        text.split(separator: "\n").contains { $0.hasPrefix("-") } ? text : text.replacingOccurrences(of: "\n", with: " ")
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 20, weight: .semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .shadow(color: .black, radius: 2)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.45)))
    }

    var body: some View {
        VStack(spacing: 6) {
            Spacer()
            if let cue = SubtitleParser.cue(at: state.time - delay, in: cues) {
                if let note {
                    Text(note).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.45)))
                }
                // The file's own lines where they fit. On a phone held upright they'd break twice, so they run on.
                ViewThatFits(in: .horizontal) {
                    line(cue.text)
                    line(Self.runOn(cue.text))
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.bottom, raised ? 96 : 28)
        .allowsHitTesting(false)
    }
}
