import AVFoundation
import Observation
import SwiftUI

/// Volume and brightness in the kids' player, by sliding a finger on the sides of the screen. The same sides as the
/// grown-ups' player: brightness on the left, volume on the right.
@Observable
@MainActor
final class KidLevels {
    enum Showing: Equatable {
        case brightness(Double)
        case volume(Double)
    }

    /// Brightness stops here, so a kid can't make the picture disappear.
    nonisolated static let dimmest = 0.15
    /// A slide over most of the screen's height goes all the way.
    nonisolated static let reach = 1.3

    /// What the big sun or speaker says, while it's up.
    private(set) var showing: Showing?

    /// Where the level was when the finger came down.
    @ObservationIgnored private var from: Double?
    /// The iPad's own brightness, from before anybody touched it here.
    @ObservationIgnored private var own: CGFloat?
    /// What the kid set it to, for coming back from another app.
    @ObservationIgnored private var chosen: CGFloat?
    @ObservationIgnored private var hiding: Task<Void, Never>?

    /// The new level for a slide. Never under `lowest`, unless it was there already.
    nonisolated static func level(from: Double, moved: Double, lowest: Double = 0) -> Double {
        min(1, max(min(from, lowest), from + moved * reach))
    }

    func slide(_ side: ScreenSide, _ moved: CGFloat, ended: Bool) {
        switch side {
        case .left:
            let start = from ?? Double(ScreenBrightness.level)
            if own == nil { own = ScreenBrightness.level }
            from = start
            let level = Self.level(from: start, moved: moved, lowest: Self.dimmest)
            ScreenBrightness.level = level
            chosen = level
            show(.brightness(level))
        case .right:
            let start = from ?? Double(SystemVolume.level)
            from = start
            let level = Self.level(from: start, moved: moved)
            SystemVolume.set(Float(level))
            show(.volume(level))
        }
        if ended { from = nil }
    }

    /// Miru's own volume bar keeps the iPad's away, so the buttons on the side show it too.
    func watchSideButtons() async {
        let changes = AsyncStream<Double> { stream in
            let watch = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { _, change in
                if let level = change.newValue { stream.yield(Double(level)) }
            }
            stream.onTermination = { _ in watch.invalidate() }
        }
        for await level in changes where from == nil { show(.volume(level)) }
    }

    /// Leaving the video or the app gives the iPad its brightness back.
    func letGo() {
        if let own, chosen != nil { ScreenBrightness.level = own }
        from = nil
    }

    /// Back in the video after another app.
    func comeBack() {
        guard let chosen, let own else { return }
        // Somebody changed it outside, like in Control Center. That's what they want now.
        guard abs(ScreenBrightness.level - own) < 0.02 else {
            (self.chosen, self.own) = (nil, nil)
            return
        }
        ScreenBrightness.level = chosen
    }

    private func show(_ now: Showing) {
        if showing == nil { withAnimation(.easeOut(duration: 0.15)) { showing = now } } else { showing = now }
        hiding?.cancel()
        hiding = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { showing = nil }
        }
    }
}

/// A big sun or speaker with a bar that fills up, on the side the finger is on. No words, for kids who can't read yet.
struct KidLevelView: View {
    let showing: KidLevels.Showing

    private var level: Double {
        switch showing { case .brightness(let level), .volume(let level): level }
    }
    private var isVolume: Bool { if case .volume = showing { true } else { false } }

    private var symbol: String {
        guard isVolume else { return level < 0.5 ? "sun.min.fill" : "sun.max.fill" }
        return level <= 0.001 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }

    var body: some View {
        GeometryReader { screen in
            let tall = min(300, screen.size.height * 0.48)
            VStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 54, weight: .heavy))
                    .frame(width: 84, height: 62)
                    .foregroundStyle(isVolume ? .white : Color.sunshine)
                ZStack(alignment: .bottom) {
                    Rectangle().fill(.white.opacity(0.25))
                    Rectangle().fill(isVolume ? .white : Color.sunshine).frame(height: tall * level)
                }
                .frame(width: 40, height: tall)
                .clipShape(Capsule())
            }
            .padding(.vertical, 22).padding(.horizontal, 16)
            .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(.black.opacity(0.6)))
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isVolume ? .trailing : .leading)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
