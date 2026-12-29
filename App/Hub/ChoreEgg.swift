import SwiftUI

/// The egg, drawn here: a cream shell with candy spots in a little nest. `crack` goes from 0 (whole) to 1.
struct ChoreEgg: View {
    /// How far through the time they are, 0 to 1.
    var progress: Double
    var size: CGFloat
    /// Wiggles now and then, more often near the end. Off for people who asked for less motion.
    var alive = true
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still || !alive)) { time in
            ZStack {
                EggShell(part: .whole, cracked: progress > 0.75 ? (progress - 0.75) * 4 : 0)
                    .rotationEffect(.degrees(still || !alive ? 0 : tilt(time.date.timeIntervalSinceReferenceDate)), anchor: .init(x: 0.5, y: 0.9))
                Nest()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// A short wiggle every few seconds.
    private func tilt(_ t: Double) -> Double {
        let every = progress > 0.9 ? 2.0 : progress > 0.6 ? 4.0 : 7.0
        let into = t.truncatingRemainder(dividingBy: every)
        guard into < 0.9 else { return sin(t * 0.9) * 0.8 }
        return sin(into * 21) * (progress > 0.9 ? 8 : 5) * (1 - into / 0.9)
    }
}

/// The shell on a 240 by 240 board, whole or as the two halves it breaks into.
struct EggShell: View {
    enum Part { case whole, top, bottom }
    var part: Part
    var cracked = 0.0

    private static let spots: [(x: CGFloat, y: CGFloat, r: CGFloat, color: Color)] = [
        (-34, -30, 13, .grape), (26, -52, 10, .skyBlue), (38, 10, 15, .bubblegum), (-22, 34, 11, .mint), (4, -8, 8, .sunshine), (-52, 8, 8, .bubblegum), (18, 52, 9, .skyBlue),
    ]
    private static let zigzag: [CGPoint] = [(-84, 4), (-54, -14), (-34, 10), (-10, -12), (12, 12), (36, -10), (56, 10), (84, -6)].map { CGPoint(x: $0.0, y: $0.1) }

    private static let outline = Path { p in
        p.move(to: CGPoint(x: 0, y: -98))
        p.addCurve(to: CGPoint(x: 76, y: 22), control1: CGPoint(x: 46, y: -98), control2: CGPoint(x: 76, y: -28))
        p.addCurve(to: CGPoint(x: 0, y: 96), control1: CGPoint(x: 76, y: 70), control2: CGPoint(x: 42, y: 96))
        p.addCurve(to: CGPoint(x: -76, y: 22), control1: CGPoint(x: -42, y: 96), control2: CGPoint(x: -76, y: 70))
        p.addCurve(to: CGPoint(x: 0, y: -98), control1: CGPoint(x: -76, y: -28), control2: CGPoint(x: -46, y: -98))
    }
    private static let shade = Path { p in
        p.move(to: CGPoint(x: -76, y: 22))
        p.addCurve(to: CGPoint(x: 0, y: 96), control1: CGPoint(x: -76, y: 70), control2: CGPoint(x: -42, y: 96))
        p.addCurve(to: CGPoint(x: 76, y: 22), control1: CGPoint(x: 42, y: 96), control2: CGPoint(x: 76, y: 70))
        p.addCurve(to: CGPoint(x: -76, y: 22), control1: CGPoint(x: 60, y: 66), control2: CGPoint(x: -40, y: 86))
    }

    var body: some View {
        Canvas { board, size in
            let scale = min(size.width, size.height) / 240
            board.translateBy(x: size.width / 2, y: size.height / 2)
            board.scaleBy(x: scale, y: scale)
            if part != .whole {
                var half = Path()
                half.addLines(Self.zigzag)
                half.addLine(to: CGPoint(x: 84, y: part == .top ? -120 : 120))
                half.addLine(to: CGPoint(x: -84, y: part == .top ? -120 : 120))
                half.closeSubpath()
                board.clip(to: half)
            }
            var shell = board
            shell.clip(to: Self.outline)
            shell.fill(Self.outline, with: .color(Color(hex: 0xFFF3DC)))
            for spot in Self.spots {
                shell.fill(Path(ellipseIn: CGRect(x: spot.x - spot.r, y: spot.y - spot.r, width: spot.r * 2, height: spot.r * 2)), with: .color(spot.color))
            }
            shell.fill(Self.shade, with: .color(Color(hex: 0xE9CFA6).opacity(0.5)))
            var shine = shell
            shine.translateBy(x: -30, y: -58)
            shine.rotate(by: .degrees(24))
            shine.fill(Path(ellipseIn: CGRect(x: -10, y: -18, width: 20, height: 36)), with: .color(.white.opacity(0.8)))
            if part == .whole, cracked > 0 {
                var line = Path()
                line.addLines(Self.zigzag)
                shell.stroke(line.trimmedPath(from: 0.05, to: 0.05 + 0.9 * min(1, cracked)), with: .color(Color(hex: 0x5B4632)), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

private struct Nest: View {
    var body: some View {
        Canvas { board, size in
            let scale = min(size.width, size.height) / 240
            board.translateBy(x: size.width / 2, y: size.height / 2)
            board.scaleBy(x: scale, y: scale)
            board.fill(Path(ellipseIn: CGRect(x: -104, y: 66, width: 208, height: 50)), with: .color(Color(hex: 0x8A5A3C)))
            let twigs: [(CGPoint, CGPoint, CGPoint)] = [
                (CGPoint(x: -100, y: 88), CGPoint(x: -20, y: 62), CGPoint(x: 100, y: 86)),
                (CGPoint(x: -94, y: 100), CGPoint(x: 0, y: 120), CGPoint(x: 94, y: 97)),
                (CGPoint(x: -74, y: 84), CGPoint(x: -10, y: 102), CGPoint(x: 48, y: 86)),
            ]
            for (from, bend, to) in twigs {
                var twig = Path()
                twig.move(to: from)
                twig.addQuadCurve(to: to, control: bend)
                board.stroke(twig, with: .color(Color(hex: 0xC08A5A)), style: StrokeStyle(lineWidth: 7, lineCap: .round))
            }
        }
    }
}

/// The egg wiggles, cracks, and somebody climbs out. Plays once, when it appears.
struct ChoreHatch: View {
    let run: ChoreRun
    let size: CGFloat
    /// Everything has been seen and said.
    let onMet: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var wiggle = 0.0
    @State private var crack = 0.0
    @State private var open = false
    @State private var out = false
    @State private var dance = false

    private var animal: Surprise { Surprise(rawValue: run.animal) ?? .elephant }

    var body: some View {
        VStack(spacing: size * 0.02) {
            Text(animal.phrase)
                .font(.kid(size * 0.11))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .opacity(out ? 1 : 0)
                .scaleEffect(out ? 1 : 0.6)
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Color(hex: 0xFFE9A8), .sunshine.opacity(0.3), .clear], center: .center, startRadius: 0, endRadius: size * 0.46))
                    .opacity(open ? 0.9 : 0)
                    .scaleEffect(open ? 1 : 0.3)
                if open {
                    Image(animal.picture)
                        .resizable().scaledToFit()
                        .frame(width: size * 0.66)
                        .rotationEffect(.degrees(dance ? 4 : -4), anchor: .bottom)
                        .scaleEffect(out ? 1 : 0.35, anchor: .bottom)
                        .offset(y: out ? -size * 0.1 : size * 0.12)
                    EggShell(part: .bottom).frame(width: size * 0.6, height: size * 0.6).offset(y: size * 0.22)
                    EggShell(part: .top)
                        .frame(width: size * 0.6, height: size * 0.6)
                        .rotationEffect(.degrees(out ? 64 : 0))
                        .offset(x: out ? size * 0.42 : 0, y: out ? size * 0.3 : size * 0.18)
                        .zIndex(out ? -1 : 1)
                } else {
                    EggShell(part: .whole, cracked: crack)
                        .frame(width: size * 0.6, height: size * 0.6)
                        .rotationEffect(.degrees(wiggle), anchor: .bottom)
                        .offset(y: size * 0.2)
                }
                Nest().frame(width: size * 0.6, height: size * 0.6).offset(y: size * 0.24)
            }
            .frame(width: size, height: size * 0.9)
        }
        .frame(width: size, height: size * 1.06)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(out ? animal.phrase : "The egg is hatching")
        .task { await play() }
    }

    private func play() async {
        let sounds = ChoreSounds.shared
        func wait(_ seconds: Double) async -> Bool {
            try? await Task.sleep(for: .seconds(seconds))
            return !Task.isCancelled
        }
        if still {
            crack = 1
            guard await wait(0.8) else { return }
        } else {
            for round in 0..<3 {
                sounds.play(round == 0 ? .wiggle : .crack)
                withAnimation(.easeOut(duration: 0.5)) { crack = Double(round) * 0.5 }
                for turn in 0..<6 {
                    withAnimation(.easeInOut(duration: 0.09)) { wiggle = (turn % 2 == 0 ? 1 : -1) * Double(6 + round * 3) }
                    guard await wait(0.09) else { return }
                }
                withAnimation(.easeOut(duration: 0.12)) { wiggle = 0 }
                guard await wait(0.45) else { return }
            }
        }
        open = true
        sounds.play(.hatch)
        withAnimation(still ? .easeOut(duration: 0.3) : .spring(response: 0.6, dampingFraction: 0.6)) { out = true }
        if !still { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dance = true } }
        guard await wait(0.5) else { return }
        ChoreClock.shared.meet(run)
        guard await wait(2.6) else { return }
        ChoreClock.shared.goodbye(ChoreClock.shared.shown ?? run)
        onMet()
    }
}
