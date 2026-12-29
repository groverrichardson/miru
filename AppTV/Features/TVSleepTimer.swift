import SwiftUI

/// The player on screen, as the sleep timer sees it: how to turn its sound down, and how to stop it.
@MainActor
struct SleepTarget {
    let id = UUID()
    /// 0 is silent, 1 is the normal level.
    let setVolume: (Float) -> Void
    let stop: () -> Void
}

/// One sleep timer for the whole TV app. It keeps counting through the next episode, autoplay,
/// channel changes and switching players, until it runs out or someone turns it off.
/// A minute before the end a notice offers 15 more minutes. For the last 30 seconds the sound
/// fades away; then playback stops and the screen goes black, and the Apple TV's own
/// sleep setting takes it from there.
@MainActor @Observable
final class SleepTimer {
    static let shared = SleepTimer()

    /// The choices, in minutes. Nothing else.
    static let choices = [15, 30, 45, 60, 90, 120]
    static let warnSeconds: Double = 60
    static let fadeSeconds: Double = 30
    /// Test builds can shrink a minute (MIRU_SLEEP_MINUTE=6 makes 15 minutes last 90 seconds).
    #if DEBUG
    static let minute = ProcessInfo.processInfo.environment["MIRU_SLEEP_MINUTE"].flatMap(Double.init) ?? 60
    #else
    static let minute: Double = 60
    #endif

    private(set) var endsAt: Date?
    /// Changes once a second while the timer runs. Only the notice reads it.
    private(set) var secondsLeft = 0
    /// Changes once a minute, so menus and badges don't redraw every second.
    private(set) var minutesLeft = 0
    /// The last choice, for the check mark.
    private(set) var chosen: Int?
    private(set) var noticeShowing = false
    /// The timer ran out: playback stopped and the screen is black.
    private(set) var asleep = false

    @ObservationIgnored private var target: SleepTarget?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var noticeDone = false
    @ObservationIgnored private var faded = false

    var isOn: Bool { endsAt != nil }

    /// "23 min", "1 hr 5 min".
    var label: String { Self.describe(minutes: minutesLeft) }

    // MARK: Players

    /// A player came on screen. It starts at full sound unless the fade is already under way.
    func attach(_ new: SleepTarget) {
        target = new
        asleep = false
        update()
    }

    func detach(_ id: UUID) {
        if target?.id == id { target = nil }
    }

    // MARK: Choices

    func start(minutes: Int) {
        endsAt = Date().addingTimeInterval(Double(minutes) * Self.minute)
        chosen = minutes
        noticeShowing = false
        noticeDone = false
        restoreVolume()
        update()
        run()
    }

    func addFifteen() {
        guard let endsAt else { return }
        self.endsAt = max(endsAt, Date()).addingTimeInterval(15 * Self.minute)
        noticeShowing = false
        noticeDone = false
        restoreVolume()
        update()
    }

    func turnOff() {
        ticker?.cancel()
        ticker = nil
        endsAt = nil
        chosen = nil
        noticeShowing = false
        secondsLeft = 0
        minutesLeft = 0
        restoreVolume()
    }

    /// Back on the notice puts it away. The timer keeps going.
    func dismissNotice() {
        noticeShowing = false
        noticeDone = true
    }

    func wake() { asleep = false }

    /// On a kid's profile, turning the timer off or giving it more time needs a grown-up.
    /// Setting one, or making it shorter, is open to anyone.
    func needsGrownUp(_ minutes: Int?) -> Bool {
        guard let endsAt else { return false }
        guard let minutes else { return true }
        return Double(minutes) * Self.minute > endsAt.timeIntervalSinceNow
    }

    // MARK: The clock

    private func run() {
        ticker?.cancel()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                // Four times a second, so the fade is smooth.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { return }
                self.update()
            }
        }
    }

    private func update() {
        guard let endsAt else { return }
        let left = endsAt.timeIntervalSinceNow
        let seconds = max(0, Int(left.rounded(.up)))
        if seconds != secondsLeft { secondsLeft = seconds }
        let minutes = Int((Double(seconds) / 60).rounded(.up))
        if minutes != minutesLeft { minutesLeft = minutes }
        if left <= Self.warnSeconds, left > 0, !noticeDone, !noticeShowing, target != nil {
            noticeShowing = true
        }
        if left <= Self.fadeSeconds {
            faded = true
            target?.setVolume(Float(max(0, min(1, left / Self.fadeSeconds))))
        }
        if left <= 0 { fallAsleep() }
    }

    private func fallAsleep() {
        ticker?.cancel()
        ticker = nil
        endsAt = nil
        chosen = nil
        noticeShowing = false
        secondsLeft = 0
        minutesLeft = 0
        faded = false
        let playing = target
        target = nil
        playing?.stop()
        asleep = true
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func restoreVolume() {
        guard faded else { return }
        faded = false
        target?.setVolume(1)
    }

    // MARK: Words

    static func describe(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    static func name(_ minutes: Int?) -> String {
        switch minutes {
        case nil: "Off"
        case 60: "1 hour"
        case 120: "2 hours"
        case let value?: "\(value) min"
        }
    }

    static func countdown(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }
}

// MARK: - The chooser

/// Off, 15, 30, 45 minutes, 1 hour, 90 minutes, 2 hours, in one row. Opened from the player's
/// controls. On a kid's profile, turning it off or adding time asks for a grown-up first.
struct TVSleepChooser: View {
    @Environment(\.dismiss) private var dismiss
    let isKid: Bool
    @State private var waiting: Int??
    @FocusState private var focus: Int?

    private var timer: SleepTimer { .shared }
    private var options: [Int?] { [nil] + SleepTimer.choices.map(Optional.some) }

    var body: some View {
        VStack(spacing: 34) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 70, weight: .bold))
                .foregroundStyle(accent)
            Text("Sleep timer").font(titleFont).foregroundStyle(.white)
            Text(timer.isOn ? "Stops in \(timer.label)" : "Off. Pick how long to keep playing.")
                .font(lineFont)
                .foregroundStyle(.white.opacity(0.75))
                .monospacedDigit()
            HStack(spacing: 22) {
                ForEach(Array(options.enumerated()), id: \.offset) { index, minutes in
                    Button { pick(minutes) } label: {
                        HStack(spacing: 10) {
                            if timer.isOn ? timer.chosen == minutes : minutes == nil {
                                Image(systemName: "checkmark")
                            }
                            Text(SleepTimer.name(minutes))
                        }
                        .font(choiceFont)
                        .padding(.horizontal, isKid ? 8 : 0)
                    }
                    .focused($focus, equals: index)
                    .accessibilityLabel(minutes == nil ? "Sleep timer off" : "Sleep in \(SleepTimer.name(minutes))")
                }
            }
            .focusSection()
            if isKid, timer.isOn {
                Text("A grown-up can turn it off or add time.")
                    .font(.kid(24, .semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.85).ignoresSafeArea())
        .defaultFocus($focus, startIndex)
        .presentationBackground(.clear)
        .onExitCommand { dismiss() }
        .fullScreenCover(isPresented: Binding(get: { waiting != nil }, set: { if !$0 { waiting = nil } })) {
            TVParentGate {
                if let minutes = waiting { apply(minutes) }
                waiting = nil
            }
        }
    }

    /// Focus starts on the current choice, or on 30 minutes when it's off.
    private var startIndex: Int {
        if timer.isOn, let chosen = timer.chosen, let index = options.firstIndex(of: chosen) { return index }
        return 2
    }

    private func pick(_ minutes: Int?) {
        if isKid, timer.needsGrownUp(minutes) {
            waiting = .some(minutes)
        } else {
            apply(minutes)
        }
    }

    private func apply(_ minutes: Int?) {
        if let minutes { timer.start(minutes: minutes) } else { timer.turnOff() }
        // Give a grown-up check a moment to close before this one does.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            dismiss()
        }
    }

    private var accent: Color { isKid ? .sunshine : Marquee.gold }
    private var titleFont: Font { isKid ? .kid(54) : .title.weight(.bold) }
    private var lineFont: Font { isKid ? .kid(30, .semibold) : .headline }
    private var choiceFont: Font { isKid ? .kid(30, .bold) : .headline }
}

// MARK: - Over the player

/// How long is left, for the player's controls. Shows nothing when the timer is off.
struct TVSleepBadge: View {
    var isKid = false

    var body: some View {
        let timer = SleepTimer.shared
        if timer.isOn {
            HStack(spacing: 10) {
                Image(systemName: "moon.zzz.fill")
                Text(timer.label).monospacedDigit()
            }
            .font(isKid ? .kid(26, .bold) : .headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Capsule().fill(.black.opacity(0.45)))
            .accessibilityLabel("Sleep timer, \(timer.label) left")
        }
    }
}

/// A minute before the end: a small card with "15 more minutes". It takes the remote while it
/// shows; Back puts it away and the timer carries on. On a kid's profile a grown-up has to say yes.
struct TVSleepNotice<Spot: Hashable>: View {
    let isKid: Bool
    var focus: FocusState<Spot?>.Binding
    let spot: Spot
    @State private var askingGrownUp = false

    var body: some View {
        let timer = SleepTimer.shared
        VStack {
            Spacer()
            HStack {
                Spacer()
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        Image(systemName: "moon.zzz.fill").foregroundStyle(isKid ? Color.sunshine : Marquee.gold)
                        Text("Going to sleep in \(SleepTimer.countdown(timer.secondsLeft))").monospacedDigit()
                    }
                    .font(isKid ? .kid(30, .bold) : .headline)
                    .foregroundStyle(.white)
                    Button {
                        if isKid { askingGrownUp = true } else { timer.addFifteen() }
                    } label: {
                        Label("15 more minutes", systemImage: "plus").font(isKid ? .kid(28, .bold) : .headline)
                    }
                    .focused(focus, equals: spot)
                    .onExitCommand { timer.dismissNotice() }
                    Text("Press Back to hide this")
                        .font(isKid ? .kid(20, .semibold) : .caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
                .padding(34)
                .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(.black.opacity(0.75)))
            }
        }
        .padding(.horizontal, 80)
        .padding(.bottom, 70)
        .transition(.opacity)
        .fullScreenCover(isPresented: $askingGrownUp) {
            TVParentGate { timer.addFifteen() }
        }
    }
}

/// Apple's player can't hold a button of ours, so its notice only tells the time; the
/// "15 More Minutes" button sits in Apple's own spot for buttons like Skip Intro.
struct TVSleepCountdown: View {
    var body: some View {
        let timer = SleepTimer.shared
        if timer.noticeShowing {
            VStack {
                HStack {
                    Spacer()
                    HStack(spacing: 14) {
                        Image(systemName: "moon.zzz.fill").foregroundStyle(Marquee.gold)
                        Text("Going to sleep in \(SleepTimer.countdown(timer.secondsLeft))").monospacedDigit()
                    }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(.black.opacity(0.7)))
                }
                Spacer()
            }
            .padding(.horizontal, 80)
            .padding(.top, 60)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - After

/// The timer ran out: a black screen over everything. Any button wakes the app; left alone,
/// the Apple TV's own sleep setting turns things off.
struct TVSleepScreen: View {
    @FocusState private var focused: Bool
    @State private var showWords = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if showWords {
                VStack(spacing: 16) {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 60))
                    Text("Sleep timer ended").font(.title3.weight(.semibold))
                    Text("Press any button to keep watching").font(.callout)
                }
                .foregroundStyle(.white.opacity(0.5))
                .transition(.opacity)
            }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .task {
            // Words for a few seconds, then nothing but black.
            try? await Task.sleep(for: .seconds(6))
            withAnimation(.easeOut(duration: 1)) { showWords = false }
        }
        .onTapGesture { SleepTimer.shared.wake() }
        .onPlayPauseCommand { SleepTimer.shared.wake() }
        .onExitCommand { SleepTimer.shared.wake() }
        .onMoveCommand { _ in SleepTimer.shared.wake() }
        .accessibilityLabel("Sleep timer ended. Press any button to keep watching.")
    }
}
