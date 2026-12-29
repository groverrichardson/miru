import SwiftUI

/// The small countdown in the top corner. From five minutes out it shows minutes left, in the
/// last minute it counts down the seconds, and when a show is nearly over it waits for the end.
struct BreakCountdownPill: View {
    private var clock: BreakClock { .shared }

    var body: some View {
        if clock.showsCountdown {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack(spacing: 6) {
                    Image(systemName: clock.holding ? "hourglass" : "timer")
                        .font(.system(size: 15, weight: .heavy))
                    Text(label)
                        .font(.kid(17))
                        .monospacedDigit()
                }
                .foregroundStyle(lastMinute ? Color.ink : .white)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Capsule().fill(lastMinute ? AnyShapeStyle(Color.sunshine) : AnyShapeStyle(.black.opacity(0.45))))
                .overlay(Capsule().stroke(.white.opacity(0.35), lineWidth: 1))
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(clock.holding ? "Break after this" : "Break in \(label)")
                .transition(.scale.combined(with: .opacity))
            }
        }
    }

    private var lastMinute: Bool { clock.holding || clock.untilBreak <= 60 }

    private var label: String {
        if clock.holding { return "After this" }
        let left = Int(clock.untilBreak.rounded(.up))
        if left <= 60 { return "0:\(String(format: "%02d", left))" }
        return "\(Int((clock.untilBreak / 60).rounded(.up))) min"
    }
}

/// The break countdown on a kid's profile picture: a sunny ring that fills over the last five
/// minutes, with the time left in a small tag along the bottom.
struct BreakAvatarRing: View {
    let size: CGFloat
    private var clock: BreakClock { .shared }

    var body: some View {
        if clock.showsCountdown {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let filled = clock.holding ? 1 : 1 - clock.untilBreak / BreakClock.warning
                ZStack {
                    Circle()
                        .trim(from: 0, to: max(0.02, filled))
                        .stroke(Color.sunshine, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: size + 6, height: size + 6)
                        .animation(.linear(duration: 1), value: filled)
                    Text(tag)
                        .font(.kid(12))
                        .monospacedDigit()
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(Capsule().fill(Color.sunshine))
                        .fixedSize()
                        .offset(y: size / 2 + 4)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(clock.holding ? "Break after this" : "Break in \(tag)")
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    private var tag: String {
        if clock.holding { return "next" }
        let left = Int(clock.untilBreak.rounded(.up))
        if left <= 60 { return "0:\(String(format: "%02d", left))" }
        return "\(Int((clock.untilBreak / 60).rounded(.up)))m"
    }
}

/// Takes over the whole screen for the length of a break. Nothing behind it can be touched.
/// A grown-up can end it early behind the math lock.
struct BreakScreen: View {
    private var clock: BreakClock { .shared }
    @State private var showGate = false
    @State private var bounce = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.mint, Color.skyBlue], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
            VStack(spacing: 26) {
                Spacer()
                Image(systemName: clock.idea?.symbol ?? "sun.max.fill")
                    .font(.system(size: 110, weight: .heavy))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 6)
                    .scaleEffect(bounce ? 1.08 : 0.94)
                    .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: bounce)
                Text(clock.idea?.text ?? "Break time!")
                    .font(.kid(30))
                    .foregroundStyle(Color.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = clock.breakLeft(at: context.date)
                    ZStack {
                        Circle().stroke(.white.opacity(0.35), lineWidth: 14)
                        Circle()
                            .trim(from: 0, to: clock.length > 0 ? left / clock.length : 0)
                            .stroke(.white, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 1), value: left)
                        Text("\(Int(left.rounded(.up)))")
                            .font(.kid(44))
                            .monospacedDigit()
                            .foregroundStyle(Color.ink)
                    }
                    .frame(width: 130, height: 130)
                    .accessibilityLabel("\(Int(left.rounded(.up))) seconds left")
                }
                Spacer()
            }
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button("Grown-ups") { showGate = true }
                        .font(.kid(15, .bold))
                        .foregroundStyle(Color.ink.opacity(0.6))
                        .padding(14)
                }
            }
        }
        .contentShape(Rectangle())
        .onAppear { bounce = true }
        .sheet(isPresented: $showGate) {
            ParentGateView { clock.endBreak() }
        }
        .transition(.opacity)
    }
}

extension View {
    /// Covers this screen with the break whenever one is on.
    func breakTakeover() -> some View {
        overlay {
            if BreakClock.shared.onBreak {
                BreakScreen()
            }
        }
        .animation(.easeInOut(duration: 0.35), value: BreakClock.shared.onBreak)
    }
}
