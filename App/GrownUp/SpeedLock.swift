import SwiftUI

/// Double speed that can stay on. Holding the right side plays at 2× as always. Moving down from the hold fills a
/// ring, and when it's full 2× stays after letting go. Hold again and move up to undo it.
/// Plain rules, so they can be tested without a finger.
struct SpeedLock: Equatable {
    private(set) var locked = false
    private(set) var holding = false
    /// How much of the ring is drawn, 0 to 1.
    private(set) var ring: CGFloat = 0
    /// This hold already locked or unlocked. The rest of it does nothing.
    private(set) var settled = false

    /// A resting finger wobbles this much.
    static let wobble: CGFloat = 12
    /// How far a finger goes after that to fill the ring.
    static let travel: CGFloat = 84

    /// 2× is on, held or locked.
    var isFast: Bool { locked || (holding && !settled) }

    mutating func begin() {
        holding = true
        settled = false
        ring = locked ? 1 : 0
    }

    /// `down` counts from where the hold began. Returns whether it just locked or unlocked.
    mutating func move(down: CGFloat) -> Bool {
        guard holding, !settled else { return false }
        let share = min(1, max(0, ((locked ? -down : down) - Self.wobble) / Self.travel))
        ring = locked ? 1 - share : share
        guard share >= 1 else { return false }
        locked.toggle()
        settled = true
        return true
    }

    mutating func end() {
        holding = false
        settled = false
        ring = locked ? 1 : 0
    }

    mutating func unlock() { self = SpeedLock() }
}

/// The 2×, its ring and its lock. Big at the top while a finger is down, small and quiet in the corner while locked.
struct SpeedLockView: View {
    let lock: SpeedLock
    let onUnlock: () -> Void

    var body: some View {
        VStack {
            if lock.holding {
                sign(64)
                Image(systemName: lock.locked ? "chevron.compact.up" : "chevron.compact.down")
                    .font(.system(size: 26, weight: .bold)).foregroundStyle(.white.opacity(0.8))
                    .shadow(radius: 3)
                    .padding(.top, 6)
                    .opacity(lock.settled ? 0 : 1)
                    .accessibilityHidden(true)
            } else if lock.locked {
                HStack {
                    Spacer()
                    Button(action: onUnlock) {
                        sign(38).opacity(0.75).padding(12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Double speed is locked. Tap for normal speed")
                }
                // Under the buttons at the top.
                .padding(.top, 58)
            }
            Spacer()
        }
        .padding(.top, 22)
        .padding(.horizontal, 14)
    }

    private func sign(_ size: CGFloat) -> some View {
        ZStack {
            Circle().fill(.black.opacity(0.55))
            Circle().stroke(.white.opacity(0.22), lineWidth: size * 0.07)
            Circle().trim(from: 0, to: lock.ring)
                .stroke(Marquee.gold, style: StrokeStyle(lineWidth: size * 0.07, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("2×").font(.system(size: size * 0.36, weight: .bold, design: .rounded)).foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if lock.locked {
                Image(systemName: "lock.fill")
                    .font(.system(size: size * 0.2, weight: .bold)).foregroundStyle(.black)
                    .frame(width: size * 0.4, height: size * 0.4).background(Circle().fill(Marquee.gold))
                    .offset(x: size * 0.08, y: size * 0.06)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.25), value: lock.locked)
    }
}
