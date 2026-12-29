import SwiftUI

/// The curves the logo animation moves along. They match the web version it was designed in
/// (GSAP's power, expo and back eases), so the app and the preview page move the same way.
enum Ease {
    static func linear(_ p: Double) -> Double { p }
    static func powerIn(_ n: Double) -> (Double) -> Double { { pow($0, n) } }
    static func powerOut(_ n: Double) -> (Double) -> Double { { 1 - pow(1 - $0, n) } }
    static func powerInOut(_ n: Double) -> (Double) -> Double {
        { $0 < 0.5 ? pow($0 * 2, n) / 2 : 1 - pow((1 - $0) * 2, n) / 2 }
    }
    private static func expoIn(_ p: Double) -> Double { pow(2, 10 * (p - 1)) * p + pow(p, 6) * (1 - p) }
    static func expoOut(_ p: Double) -> Double { 1 - expoIn(1 - p) }
    static func expoInOut(_ p: Double) -> Double { p < 0.5 ? expoIn(p * 2) / 2 : 1 - expoIn((1 - p) * 2) / 2 }
    /// Overshoots the end a little, then settles. A bigger number overshoots more.
    static func backOut(_ overshoot: Double) -> (Double) -> Double {
        { p in let q = p - 1; return q * q * ((overshoot + 1) * q + overshoot) + 1 }
    }
    static func sineInOut(_ p: Double) -> Double { -(cos(.pi * p) - 1) / 2 }
}

/// "Press play", the Miru logo animation: the play button's outline draws itself in the middle of
/// the screen, the family comes up once its bottom edge is drawn, the button gets pressed, then it
/// moves aside and the name slides out from behind it.
enum PressPlay {
    /// Everything that changes from one moment to the next.
    struct Frame: Equatable {
        var outlineDrawn = 1.0        // 0...1 of the way round
        var outlineOpacity = 0.0
        var fillOpacity = 1.0
        var glowOpacity = 1.0
        var waveDrop = 0.0            // how far below its resting place, in logo units
        var adultDrop = 0.0
        var adultOpacity = 1.0
        var childDrop = 0.0
        var symbolShift = 0.0         // right of its resting place
        var symbolScale = 1.0
        var shineTravel = 0.0
        var wordReveal = 560.0        // width of the wordmark showing, 560 = all of it
        var letterShift = [0.0, 0.0, 0.0, 0.0]
    }

    /// The finished logo, at rest.
    static let rest = Frame()

    /// The pace: 0.65x of the first cut.
    private static let pace = 1 / 0.65
    /// The outline finishes the play button's bottom edge here (in first-cut seconds); the family waits for it.
    private static let bottomDrawn = 0.6031497
    private static let press = bottomDrawn + 0.78

    static let duration = (press + 1.07 + 0.75 + 3 * 0.05) * pace

    private static func tween(_ t: Double, start: Double, length: Double, from: Double, to: Double, _ ease: (Double) -> Double) -> Double {
        let progress = min(1, max(0, (t - start * pace) / (length * pace)))
        return from + (to - from) * ease(progress)
    }

    static func frame(at t: Double) -> Frame {
        if t >= duration { return rest }
        var f = Frame()
        f.outlineDrawn = tween(t, start: 0, length: 1.0, from: 0, to: 1, Ease.powerInOut(3))
        // The family comes up from the finished bottom edge.
        f.fillOpacity = tween(t, start: bottomDrawn, length: 0.45, from: 0, to: 1, Ease.powerInOut(2))
        f.glowOpacity = tween(t, start: bottomDrawn + 0.1, length: 0.5, from: 0, to: 1, Ease.powerOut(2))
        f.waveDrop = tween(t, start: bottomDrawn, length: 0.65, from: 130, to: 0, Ease.expoOut)
        f.adultDrop = tween(t, start: bottomDrawn + 0.06, length: 0.6, from: 80, to: 0, Ease.powerOut(4))
        f.adultOpacity = tween(t, start: bottomDrawn + 0.06, length: 0.25, from: 0, to: 1, Ease.powerOut(2))
        f.childDrop = tween(t, start: bottomDrawn + 0.14, length: 0.55, from: 95, to: 0, Ease.backOut(1.6))
        // The press, then the spring back with a shine.
        f.outlineOpacity = tween(t, start: press, length: 0.2, from: 1, to: 0, Ease.powerOut(2))
        f.shineTravel = tween(t, start: press + 0.13, length: 0.6, from: 0, to: 310, Ease.powerInOut(3))
        let seconds = t / pace
        if seconds < press + 0.13 {
            f.symbolScale = tween(t, start: press, length: 0.13, from: 1.7, to: 1.5, Ease.powerIn(3))
        } else if seconds < press + 0.65 {
            f.symbolScale = tween(t, start: press + 0.13, length: 0.5, from: 1.5, to: 1.7, Ease.backOut(3.2))
        } else {
            f.symbolScale = tween(t, start: press + 0.65, length: 0.85, from: 1.7, to: 1, Ease.expoInOut)
        }
        // It moves aside and the name comes out.
        f.symbolShift = tween(t, start: press + 0.65, length: 0.85, from: Double(MiruLogo.centerShift), to: 0, Ease.expoInOut)
        f.wordReveal = tween(t, start: press + 1.07, length: 0.75, from: 0, to: 560, Ease.powerOut(4))
        f.letterShift = (0..<4).map { tween(t, start: press + 1.07 + Double($0) * 0.05, length: 0.75, from: -46, to: 0, Ease.powerOut(4)) }
        return f
    }
}

/// Draws the logo lockup for one frame of the animation. Sized by its width; the height leaves
/// room for the symbol while it's big in the middle.
struct MiruLockup: View {
    var frame: PressPlay.Frame = PressPlay.rest

    /// Logo units shown: the lockup's 720 wide, plus air above and below for the big symbol.
    static let unitSize = CGSize(width: 760, height: 340)

    var body: some View {
        Canvas { context, size in
            let scale = size.width / Self.unitSize.width
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -MiruLogo.lockupCenter.x, y: -MiruLogo.lockupCenter.y)
            Self.drawWordmark(frame, in: context)
            Self.drawSymbol(frame, in: context)
        }
        .aspectRatio(Self.unitSize.width / Self.unitSize.height, contentMode: .fit)
        .accessibilityLabel("Miru")
    }

    static func drawWordmark(_ frame: PressPlay.Frame, in context: GraphicsContext) {
        guard frame.wordReveal > 0 else { return }
        var word = context
        word.clip(to: Path(CGRect(x: 332, y: 40, width: frame.wordReveal, height: 260)))
        for (index, letter) in MiruLogo.letters.enumerated() {
            var moved = word
            moved.translateBy(x: frame.letterShift[index], y: 0)
            moved.fill(letter, with: MiruLogo.wordShading, style: FillStyle(eoFill: true))
        }
    }

    static func drawSymbol(_ frame: PressPlay.Frame, in base: GraphicsContext) {
        var context = base
        let center = MiruLogo.symbolCenter
        context.translateBy(x: frame.symbolShift + center.x, y: center.y)
        context.scaleBy(x: frame.symbolScale, y: frame.symbolScale)
        context.translateBy(x: -center.x, y: -center.y)

        var inside = context
        inside.clip(to: MiruLogo.playShape)

        if frame.fillOpacity > 0 {
            var fill = inside
            fill.opacity = frame.fillOpacity
            fill.fill(MiruLogo.backdrop, with: MiruLogo.indigoShading)
        }
        if frame.glowOpacity > 0 {
            // A soft light near the tip of the button, wider than it is tall.
            var glow = inside
            glow.opacity = frame.glowOpacity
            glow.translateBy(x: 0, y: 35)
            glow.scaleBy(x: 1, y: 0.75)
            glow.fill(
                Path(CGRect(x: 140, y: 0, width: 191, height: 320)),
                with: .radialGradient(MiruLogo.glow, center: CGPoint(x: 315, y: 140), startRadius: 0, endRadius: 126)
            )
        }
        if frame.adultOpacity > 0 {
            var adult = inside
            adult.opacity = frame.adultOpacity
            adult.translateBy(x: 0, y: frame.adultDrop)
            adult.fill(MiruLogo.adultHead, with: MiruLogo.boxShading(
                MiruLogo.adultHeadColors, box: CGRect(x: 187.3, y: 103.6, width: 41, height: 41),
                from: UnitPoint(x: 0.24, y: 0), to: UnitPoint(x: 0.65, y: 1)))
            adult.fill(MiruLogo.adultBody, with: MiruLogo.boxShading(
                MiruLogo.adultBodyColors, box: CGRect(x: 162.8, y: 144.7, width: 90, height: 64.3),
                from: UnitPoint(x: 0.26, y: 0), to: UnitPoint(x: 0.58, y: 1)))
        }
        var wave = inside
        wave.translateBy(x: 0, y: frame.waveDrop)
        wave.fill(MiruLogo.wave, with: MiruLogo.goldShading)

        var child = inside
        child.translateBy(x: 0, y: frame.childDrop)
        child.fill(MiruLogo.childHead, with: MiruLogo.boxShading(
            MiruLogo.childHeadColors, box: CGRect(x: 231.3, y: 171.2, width: 38.7, height: 39.4),
            from: UnitPoint(x: 0.25, y: 0), to: UnitPoint(x: 0.6, y: 1)))
        child.fill(MiruLogo.childBody, with: MiruLogo.boxShading(
            MiruLogo.childBodyColors, box: CGRect(x: 214.1, y: 208.7, width: 72.9, height: 47.3),
            from: UnitPoint(x: 0.33, y: 0), to: UnitPoint(x: 0.65, y: 1)))

        if frame.shineTravel > 0, frame.shineTravel < 310 {
            var shine = inside
            shine.translateBy(x: frame.shineTravel, y: 0)
            shine.fill(MiruLogo.shine, with: .linearGradient(
                MiruLogo.shineColors, startPoint: CGPoint(x: -10, y: 0), endPoint: CGPoint(x: 120, y: 0)))
        }

        if frame.outlineOpacity > 0, frame.outlineDrawn > 0 {
            var outline = context
            outline.opacity = frame.outlineOpacity
            outline.stroke(
                MiruLogo.playShape.trimmedPath(from: 0, to: frame.outlineDrawn),
                with: MiruLogo.goldShading,
                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
            )
        }
    }
}

/// Plays "Press play" once, then calls `onFinished`. With Reduce Motion on it shows the finished logo briefly instead.
struct PressPlayView: View {
    var onFinished: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()

    var body: some View {
        Group {
            if reduceMotion {
                MiruLockup()
            } else {
                TimelineView(.animation) { timeline in
                    MiruLockup(frame: PressPlay.frame(at: timeline.date.timeIntervalSince(started)))
                }
            }
        }
        .task {
            started = Date()
            // A short look at the finished logo before moving on.
            try? await Task.sleep(for: .seconds(reduceMotion ? 1.2 : PressPlay.duration + 0.5))
            if !Task.isCancelled { onFinished() }
        }
    }
}

/// Decides when the logo animation plays: the first time, and whenever nobody has been in the app for a while.
@Observable
final class IntroGate {
    /// "A while": this many hours away from the app.
    static let quietHours = 8.0
    private static let key = "intro.lastSeen"

    private(set) var showing: Bool
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        let environment = ProcessInfo.processInfo.environment
        if environment["MIRU_DEV_INTRO"] == "1" {
            showing = true
        } else if environment["XCTestConfigurationFilePath"] != nil || environment["MIRU_DEV_TOKEN"] != nil {
            // Tests drive the app straight away; the intro would swallow their first taps.
            showing = false
        } else {
            showing = Self.shouldPlay(lastSeen: defaults.object(forKey: Self.key) as? Date, now: now)
        }
        if !showing { defaults.set(now, forKey: Self.key) }
    }

    static func shouldPlay(lastSeen: Date?, now: Date, quietHours: Double = IntroGate.quietHours) -> Bool {
        guard let lastSeen else { return true }
        return now.timeIntervalSince(lastSeen) >= quietHours * 3600
    }

    /// The app went to the background: remember when.
    func left(now: Date = Date()) {
        defaults.set(now, forKey: Self.key)
    }

    /// The app came back to the front.
    func returned(now: Date = Date()) {
        guard !showing else { return }
        if Self.shouldPlay(lastSeen: defaults.object(forKey: Self.key) as? Date, now: now) { showing = true }
        defaults.set(now, forKey: Self.key)
    }

    /// The animation ended, or was tapped away.
    func finished(now: Date = Date()) {
        showing = false
        defaults.set(now, forKey: Self.key)
    }
}

/// The logo animation over the night sky, covering the app while it plays. A tap skips it.
struct LaunchIntro: View {
    var onFinished: () -> Void

    var body: some View {
        ZStack {
            SkyBackground()
            PressPlayView(onFinished: onFinished)
                .frame(maxWidth: 620)
                .padding(.horizontal, 24)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onFinished)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Skips the opening animation")
    }
}
