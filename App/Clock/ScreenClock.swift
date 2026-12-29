import Observation
import SwiftUI

/// Runs a kid's daily screen time on their iPad: counts Miru's videos, warns before the end, and says when
/// Miru closes. The rules are in ClockRules. Games and entertainment come in through GamesClock.
@Observable
@MainActor
final class ScreenClock {
    static let shared = ScreenClock()

    /// Why Miru is closed, if it is.
    private(set) var lock: HubPlan.Lock?
    /// Time ran out in the middle of a show, and it may still end.
    private(set) var lettingFinish = false
    /// The words over the video before the end.
    private(set) var notice: String?
    private(set) var state: ClockRules.State = .open(left: nil)

    /// A show may go on this much longer.
    static let extra: TimeInterval = 600
    /// Longer than this and not an episode: a movie. It stops and keeps its place.
    static let longestVideo: Double = 30 * 60

    private let book: ClockBook
    private let store: HubStore
    private let say: @MainActor (String) -> Void
    private var miru: ClockMiru
    private var last: Date?
    private var finishBy: Date?
    private var warned: Int?
    private var onNow: PlexItem?
    private var sent = 0.0
    private var noticeEnds: Date?

    init(book: ClockBook = .shared, store: HubStore = .shared, say: @escaping @MainActor (String) -> Void = { Speaker.shared.say($0) }) {
        self.book = book
        self.store = store
        self.say = say
        miru = book.miru(on: Date())
    }

    /// The player started this one.
    func nowOn(_ item: PlexItem) { onNow = item }

    // MARK: Every second while a kid's profile is open

    func tick(session: Session, watching: Bool, playing: Bool, inFront: Bool, now: Date = Date()) {
        let settings = session.rules.rules(for: session.user.uuid)
        tick(kid: session.user.uuid, learningOn: settings.learningOn(isKid: true) && store.learningAllowed,
             learningEnds: settings.learningEnds, watching: watching, playing: playing, inFront: inFront, now: now)
    }

    func tick(kid: String, learningOn: Bool, learningEnds: Int, watching: Bool, playing: Bool, inFront: Bool, now: Date) {
        // Pretending it's a school day never counts and never locks this.
        guard store.practiceOffset == nil else { return clear() }
        setRules(kid: kid, learning: (learningOn, learningEnds), now: now)
        guard let rules = book.rules else { return }

        let gap = last.map { now.timeIntervalSince($0) } ?? 0
        last = now
        miru.turnTo(ClockDay.key(now))
        if gap > 0, gap < 10 {
            let before = miru
            if inFront { miru.inFront += gap }
            if watching, rules.on, !rules.isLearning(now) { miru.watched[kid, default: 0] += gap }
            // Saved every few seconds, not every one.
            if Int(before.inFront / 60) != Int(miru.inFront / 60) { GamesClock.shared.checkUp(now: now) }
            if Int(before.inFront / 5) != Int(miru.inFront / 5) || Int((before.watched[kid] ?? 0) / 5) != Int((miru.watched[kid] ?? 0) / 5) { book.save(miru) }
        }
        let mine = (miru.watched[kid] ?? 0) + book.gamesCounted(on: now)
        share(mine, kid: kid)
        move(to: rules.state(at: now, used: mine + store.plan.timeUsed(kid, ClockDay.key(now), except: store.device)), playing: playing, now: now)
    }

    /// The profile closed.
    func closed() {
        book.save(miru)
        clear()
        last = nil
        onNow = nil
        GamesClock.shared.refresh()
    }

    /// Something changed on another device, maybe while no profile is open here.
    func hubChanged(now: Date = Date()) {
        guard let rules = book.rules, store.practiceOffset == nil else { return }
        setRules(kid: rules.kid, learning: (rules.learningOn, rules.learningEnds), now: now)
    }

    // MARK: Inside

    private func clear() {
        (lock, lettingFinish, notice, finishBy, warned) = (nil, false, nil, nil, nil)
    }

    private func setRules(kid: String, learning: (on: Bool, ends: Int), now: Date) {
        let today = ClockDay.key(now), limits = store.plan.limits(for: kid), settings = store.plan.settings
        var rules = ClockRules(kid: kid, on: settings.clockOn, weekday: limits.weekday, weekend: limits.weekend,
                               learningOn: learning.on, learningEnds: learning.ends, eveningStop: settings.eveningStop)
        // In a fixed order, so the same answers never look like a change.
        rules.more = store.plan.moreTime(kid, today).map { .init(day: today, minutes: $0.minutes, at: $0.at) }.sorted { $0.at < $1.at }
        #if DEBUG
        // For trying it: the whole day's time in minutes.
        if let minutes = ProcessInfo.processInfo.environment["MIRU_DEV_CLOCK"].flatMap(Int.init) { (rules.weekday, rules.weekend) = (minutes, minutes) }
        #endif
        guard rules != book.rules else { return }
        book.rules = rules
        GamesClock.shared.rulesChanged()
    }

    /// Tells the family's other devices, about every five minutes and when it's all used.
    private func share(_ seconds: Double, kid: String) {
        if seconds < sent { sent = 0 }
        guard store.plan.settings.clockOn, seconds - sent >= 300 || (state.closes && seconds > sent) else { return }
        sent = seconds
        store.setTimeUsed(seconds, kid: kid)
    }

    private func move(to new: ClockRules.State, playing: Bool, now: Date) {
        let old = state
        state = new
        if let noticeEnds, now > noticeEnds { (notice, self.noticeEnds) = (nil, nil) }
        switch new {
        case .learning:
            clear()
        case .open(let left):
            (lock, lettingFinish, finishBy) = (nil, false, nil)
            warn(left, playing: playing, now: now)
        case .timeUp, .evening:
            let reason: HubPlan.Lock = new == .evening ? .evening : .timeUp
            if lock == nil {
                // Only a show that was already on may finish.
                let may = playing && onNow.map(Self.mayFinish) ?? false
                finishBy = may ? now.addingTimeInterval(Self.extra) : nil
                if may { show("Time's up after this one!", now) } else if playing { say("Time's up. Your movie will wait for you.") }
            }
            lock = reason
            lettingFinish = playing && finishBy.map { now < $0 } ?? false
            // The show ended or was closed: nothing else may start.
            if !playing { finishBy = nil }
        }
        // Games open or close right along with Miru.
        if old.closes != new.closes || old == .learning || new == .learning, old != new { GamesClock.shared.refresh() }
    }

    static func mayFinish(_ item: PlexItem) -> Bool { item.isEpisode || Double(item.duration ?? 0) / 1000 <= longestVideo }

    private func warn(_ left: Double?, playing: Bool, now: Date) {
        guard let left else { return warned = nil }
        let mark = left <= 300 ? 5 : left <= 600 ? 10 : nil
        guard let mark else { return warned = nil }
        // Once each. Opening Miru with four minutes left says five, not ten and five.
        guard playing, warned == nil || mark < warned! else { return }
        warned = mark
        show(mark == 10 ? "Ten more minutes!" : "Five more minutes!", now)
    }

    private func show(_ words: String, _ now: Date) {
        notice = words
        noticeEnds = now.addingTimeInterval(8)
        say(words)
    }
}

extension ClockRules.State {
    /// Miru and games are both closed.
    var closes: Bool { self == .timeUp || self == .evening }
}

extension View {
    /// Says there's little time left, over whatever is on.
    func clockNotice() -> some View {
        overlay(alignment: .top) {
            if let words = ScreenClock.shared.notice {
                Label(words, systemImage: "hourglass")
                    .font(.kid(24)).foregroundStyle(Color.ink)
                    .padding(.horizontal, 24).padding(.vertical, 14)
                    .background(Capsule().fill(Color.sunshine))
                    .padding(.top, 104)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: ScreenClock.shared.notice)
    }
}

/// What's left today, in words.
enum ClockWords {
    static func text(_ seconds: Double) -> String {
        let minutes = Int((seconds / 60).rounded(.up)), hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        return "\(hours) hr" + (rest == 0 ? "" : " \(rest) min")
    }
}
