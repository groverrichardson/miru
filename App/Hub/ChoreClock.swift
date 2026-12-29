import Observation
import SwiftUI
import UserNotifications

/// Runs the chore timer of the kid whose profile is open: starts and moves it, says what's next, and
/// sets the notification for when Miru is closed. The rules are in ChoreRun. It never counts as screen time.
@Observable
@MainActor
final class ChoreClock {
    static let shared = ChoreClock()
    nonisolated static let reminderID = "chore-timer"

    /// The timer fills the screen. Off = it keeps going behind a small button.
    private(set) var showing = false
    /// The kid whose profile is open here.
    private(set) var kid: String?
    /// Plus and minus still being pressed. Saved and sent once, when the finger lifts.
    private(set) var pressing = 0.0
    /// The run whose egg is open on the screen. It stays up after the timer is over, until they close it.
    private(set) var egg: ChoreRun?

    @ObservationIgnored private let store: HubStore
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let say: @MainActor (String) -> Void
    @ObservationIgnored private let sounds: ChoreSounds?
    @ObservationIgnored private var mine: ChoreRun?
    @ObservationIgnored private var seen: Set<String> = []
    /// What was already said, so each thing is said once.
    @ObservationIgnored private var said: Set<String> = []
    /// Called when a timer takes over the screen, to put away what's playing.
    @ObservationIgnored var onTakeOver: () -> Void = {}

    init(store: HubStore = .shared, clock: @escaping @MainActor () -> Date = { Date() }, sounds: ChoreSounds? = .shared,
         say: @escaping @MainActor (String) -> Void = { Speaker.shared.say($0) }) {
        self.store = store
        self.clock = clock
        self.sounds = sounds
        self.say = say
    }

    private var now: Double { clock().timeIntervalSince1970 }

    /// The timer that's on, with what's being pressed right now.
    var run: ChoreRun? {
        guard let kid, var run = store.plan.isOn(kid, now) else { return nil }
        if pressing != 0 { run.add(pressing, now: now) }
        return run
    }

    /// What the screen draws.
    var shown: ChoreRun? { run ?? egg }

    // MARK: The profile

    func opened(_ kid: String) {
        self.kid = kid
        mine = store.plan.runs[kid]
        // One was already going: right back to it.
        if let run { seen.insert(run.id); show() }
    }

    func closed() {
        hide()
        kid = nil
        mine = nil
        egg = nil
    }

    // MARK: What the kid does

    func start(_ tasks: [HubTask], list: String?) {
        guard let kid else { return }
        egg = nil
        guard let run = store.startTimer(tasks, list: list, kid: kid, fromParent: false, now: clock()) else { return }
        took(run)
        // A podcast or a song would play over the timer's own music.
        onTakeOver()
        show()
        announce(run)
        Task { await askAndRemind() }
    }

    /// The kid says it's done. Only this checks it off.
    func didIt() {
        guard var run, let task = store.plan.tasks[run.step.task] else { return skip() }
        let day = run.day
        pressing = 0
        run.finishStep(now: now)
        // The timer first, so the check mark below doesn't look like one from the list.
        took(run)
        if !store.plan.state(task, kid: run.kid, day: day).isChecked { store.setDone(task, kid: run.kid, true, day: day) }
        moved(run)
    }

    func skip() {
        guard var run else { return }
        pressing = 0
        run.skipStep(now: now)
        took(run)
        moved(run)
    }

    func stop() {
        if var run {
            run.stop(now: now)
            took(run)
        }
        pressing = 0
        egg = nil
        hide()
        Task { await remind() }
    }

    func press(_ seconds: Double) {
        // Nothing left to take.
        guard let run, seconds > 0 || run.left(now) > 0 else { return }
        pressing += seconds
    }

    func letGo() {
        guard pressing != 0, let run else { return pressing = 0 }
        pressing = 0
        took(run)
        // More time after it ran out: it may run out again.
        said.remove("over-\(run.id)-\(run.at)")
        Task { await remind() }
    }

    func show() {
        guard shown != nil else { return }
        showing = true
        KeepAwake.set("chore", true)
        // A story or song they put on with the timer tucked away keeps playing by itself.
        if !ListenPlayer.shared.isPlaying, !MusicDeck.shared.isPlaying { sounds?.play(ChoreSounds.music(bedtime: isBedtime)) }
    }

    func hide() {
        showing = false
        KeepAwake.set("chore", false)
        sounds?.stop()
    }

    /// The egg's screen is done.
    func close() {
        egg = nil
        hide()
    }

    var isBedtime: Bool {
        guard let run = shown else { return false }
        let list = run.list ?? store.plan.tasks[run.step.task]?.listID
        return list.flatMap { store.plan.lists[$0]?.kind } == .bedtime
    }

    // MARK: Time going by

    /// A few times a second while Miru is in front.
    func tick() {
        guard let run, pressing == 0 else { return }
        if run.isHatched(now) {
            // Only once somebody can see it.
            if showing, !run.hatched { open(run) }
        } else if run.left(now) <= 0, said.insert("over-\(run.id)-\(run.at)").inserted, showing {
            sounds?.play(.chime)
            speak("Take your time. Tap the green button when you're done!")
        }
    }

    private func open(_ old: ChoreRun) {
        var run = old
        run.hatched = true
        run.changes += 1
        took(run)
        egg = run
    }

    private func moved(_ run: ChoreRun) {
        Task { await remind() }
        if run.ended == nil {
            sounds?.play(.pop)
            announce(run)
        } else if run.hatched {
            // The egg was already open when they said so: only the good-bye is left.
            if egg?.id == run.id { goodbye(run) }
            egg = run
            show()
        } else {
            close()
        }
    }

    private func announce(_ run: ChoreRun) {
        guard let task = store.plan.tasks[run.step.task] else { return }
        speak(task.spoken)
    }

    private func speak(_ words: String) {
        guard sounds?.muted != true else { return }
        sounds?.duck()
        say(words)
    }

    /// The egg has opened far enough to see who it is.
    func meet(_ run: ChoreRun) { speak((Surprise(rawValue: run.animal) ?? .elephant).phrase) }

    func goodbye(_ run: ChoreRun) {
        guard run.ended != nil else { return speak("Did you finish? Tap the green button!") }
        speak(isBedtime ? "You did it! Good night, sleep tight." : "You did it! Great job!")
    }

    // MARK: Other devices, and the list itself

    private func took(_ run: ChoreRun) {
        mine = run
        seen.insert(run.id)
        store.setRun(run)
    }

    /// Something in the hub changed: a parent started one, or it was checked off on the list.
    func hubChanged() {
        guard let kid, let run = store.plan.runs[kid] else { return }
        // A parent's phone that was a little behind can't send them back to a chore they finished.
        if let mine, mine.id == run.id, run.progress < mine.progress { return store.setRun(mine) }
        mine = run
        if run.ended != nil {
            // Stopped from a phone.
            if showing, egg == nil { hide() }
        } else if run.isOn(now) {
            if seen.insert(run.id).inserted {
                egg = nil
                onTakeOver()
                show()
                announce(run)
            } else if let task = store.plan.tasks[run.step.task], store.plan.state(task, kid: kid, day: run.day).isChecked {
                didIt()
            }
        }
        Task { await remind() }
    }

    // MARK: The notification at the end

    private func askAndRemind() async {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        await remind()
    }

    struct Reminder: Equatable {
        var title: String
        var body: String
        var date: Date
    }

    /// What to say when this chore's time is up. nil = nothing is running out here.
    func reminder() -> Reminder? {
        guard let kid = kid ?? HubCloud.shared.kid, let run = store.plan.isOn(kid, now), run.stepEnds > now + 1, let task = store.plan.tasks[run.step.task] else { return nil }
        let date = Date(timeIntervalSince1970: run.stepEnds)
        if run.isLast { return Reminder(title: "🥚 Your egg is hatching!", body: "\(task.picture) \(task.title): time's up. Come and see who it is.", date: date) }
        return Reminder(title: "\(task.picture) \(task.title)", body: "Take your time. Tap when you're done!", date: date)
    }

    /// Sets it, moves it or takes it back. Apple keeps the time, so it comes with the iPad locked too.
    func remind() async {
        let center = UNUserNotificationCenter.current()
        guard store.practiceOffset == nil, let reminder = reminder() else {
            return center.removePendingNotificationRequests(withIdentifiers: [Self.reminderID])
        }
        let content = UNMutableNotificationContent()
        content.title = reminder.title
        content.body = reminder.body
        content.sound = UNNotificationSound(named: UNNotificationSoundName("chore-chime.caf"))
        let wait = max(1, reminder.date.timeIntervalSince(clock()))
        // The same name replaces the one before it.
        try? await center.add(UNNotificationRequest(identifier: Self.reminderID, content: content,
                                                    trigger: UNTimeIntervalNotificationTrigger(timeInterval: wait, repeats: false)))
    }
}

extension View {
    /// Puts the chore timer over a kid's whole screen, and a small button when it's tucked away.
    func choreTimers(kid: String, onTakeOver: @escaping () -> Void) -> some View { modifier(ChoreTimers(kid: kid, onTakeOver: onTakeOver)) }
}

private struct ChoreTimers: ViewModifier {
    let kid: String
    let onTakeOver: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    private var clock: ChoreClock { .shared }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) { if !clock.showing { ChoreChip() } }
            .overlay { if clock.showing, clock.shown != nil { ChoreTimerView().transition(.opacity) } }
            .animation(.easeInOut(duration: 0.35), value: clock.showing)
            .onAppear {
                clock.onTakeOver = onTakeOver
                clock.opened(kid)
            }
            .onDisappear { clock.closed() }
            .onChange(of: HubStore.shared.changes) { clock.hubChanged() }
            .task(id: scenePhase) {
                guard scenePhase == .active else {
                    ChoreSounds.shared.stop()
                    return
                }
                // Back from a locked screen or another app: the timer is still right, since it goes by the clock.
                if clock.run != nil || clock.showing { clock.show() }
                await clock.remind()
                while !Task.isCancelled {
                    clock.tick()
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
    }
}
