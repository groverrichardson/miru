import Foundation

/// One kid's daily screen time on this iPad: Miru's own videos, plus games and entertainment when Apple's
/// clock is on. Learning time is free, and counting starts when it ends. iPads only.
///
/// Plain rules with no Apple frameworks in them, because Miru and its small helpers both use this file.
/// When something can't be known, the answer is always the one that lets the kid watch.
struct ClockRules: Codable, Equatable {
    struct More: Codable, Equatable {
        var day: String
        /// Minutes a parent gave. `restOfDay` = no limit today, 0 = "not now".
        var minutes: Int
        /// Seconds since 1970.
        var at: Double
        static let restOfDay = -1
    }

    enum State: Equatable {
        /// Free, and games and entertainment stay closed.
        case learning
        /// Seconds left today. nil = no limit.
        case open(left: Double?)
        case timeUp
        case evening
    }

    var kid = ""
    var on = true
    var weekday = 60
    var weekend = 120
    /// Learning time runs Monday to Friday from midnight until this many minutes after it.
    var learningOn = false
    var learningEnds = 600
    /// Minutes after midnight when Miru closes for the night. nil = never.
    var eveningStop: Int?
    var more: [More] = []

    /// The evening stop lasts until 5 in the morning.
    static let morning = 300

    func isLearning(_ now: Date, _ calendar: Calendar = .current) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MIRU_DEV_LEARNING"] != nil { return true }
        #endif
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        guard learningOn, let weekday = c.weekday, weekday != 1, weekday != 7 else { return false }
        return (c.hour ?? 0) * 60 + (c.minute ?? 0) < learningEnds
    }

    /// Seconds allowed today with what parents added. nil = no limit.
    func limit(_ now: Date, _ calendar: Calendar = .current) -> Double? {
        let today = more.filter { $0.day == ClockDay.key(now, calendar) }
        if today.contains(where: { $0.minutes == More.restOfDay }) { return nil }
        let base = calendar.isDateInWeekend(now) ? weekend : weekday
        return Double((base + today.reduce(0) { $0 + max(0, $1.minutes) }) * 60)
    }

    func state(at now: Date, used: Double, calendar: Calendar = .current) -> State {
        guard on else { return .open(left: nil) }
        if isEvening(now, calendar) { return .evening }
        if isLearning(now, calendar) { return .learning }
        guard let limit = limit(now, calendar) else { return .open(left: nil) }
        return used < limit ? .open(left: limit - used) : .timeUp
    }

    private func isEvening(_ now: Date, _ calendar: Calendar) -> Bool {
        guard let stop = eveningStop else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        guard minutes >= stop || minutes < Self.morning else { return false }
        // Time a parent gives after the stop opens it for that long. The rest of the day means all of it.
        return !more.contains { given in
            guard given.day == ClockDay.key(now, calendar) else { return false }
            return given.minutes == More.restOfDay || given.at + Double(given.minutes * 60) > now.timeIntervalSince1970
        }
    }
}

enum ClockDay {
    /// "2027-01-05"
    static func key(_ date: Date, _ calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// What Miru itself counted today. Only the app writes it.
struct ClockMiru: Codable, Equatable {
    var day = ""
    /// Seconds of videos watched, for each kid.
    var watched: [String: Double] = [:]
    /// Seconds Miru was on the screen at all, so Apple's clock can't count the same minutes again.
    var inFront: Double = 0

    mutating func turnTo(_ today: String) { if day != today { self = ClockMiru(day: today) } }
}

/// Minutes of games and entertainment, from Apple's clock. Only the helper writes it, and the app when it starts the clock.
///
/// Apple's clock says "five more minutes" again and again. Developers have seen it say so far too early on
/// iOS 26 and 27, sometimes all of it at once. So every step has to be paid for with real time that passed
/// while Miru wasn't on the screen, and no more than ten minutes can be saved up. What isn't covered is ignored.
struct ClockGames: Codable, Equatable {
    static let step: Double = 300
    static let mostSaved: Double = 600
    /// Apple's clock may be a little early.
    static let slack: Double = 45

    var day = ""
    var counted: Double = 0
    /// Real time not used up yet.
    var saved: Double = 0
    var last: Double = 0
    var inFrontAtLast: Double = 0
    /// Steps ignored since the clock was started. It has to be started again to count on.
    var ignored = 0
    var startedAt: Double = 0

    /// The clock was started now. What was already counted today stays.
    mutating func started(_ now: Date, inFront: Double, _ calendar: Calendar = .current) {
        turnTo(now, inFront: inFront, calendar)
        catchUp(now, inFront: inFront)
        saved = 0
        ignored = 0
        startedAt = now.timeIntervalSince1970
    }

    /// Apple's clock said a step went by. Returns whether it counts.
    mutating func stepped(_ now: Date, inFront: Double, learning: Bool, _ calendar: Calendar = .current) -> Bool {
        turnTo(now, inFront: inFront, calendar)
        catchUp(now, inFront: inFront)
        // Games are closed during learning time, and nothing counts then.
        if learning { return false }
        guard saved + Self.slack >= Self.step else {
            ignored += 1
            return false
        }
        saved = max(0, saved - Self.step)
        counted += Self.step
        return true
    }

    private mutating func turnTo(_ now: Date, inFront: Double, _ calendar: Calendar) {
        let today = ClockDay.key(now, calendar)
        guard day != today else { return }
        // Real time since midnight, as far as it can be saved up.
        let start = calendar.startOfDay(for: now).timeIntervalSince1970
        self = ClockGames(day: today, last: max(start, last), startedAt: startedAt)
    }

    private mutating func catchUp(_ now: Date, inFront: Double) {
        let time = now.timeIntervalSince1970
        saved = min(Self.mostSaved, saved + max(0, (time - last) - max(0, inFront - inFrontAtLast)))
        last = time
        inFrontAtLast = inFront
    }
}

/// Where Miru and its helpers keep all of this. They only share it in the version made for the kids' iPads.
struct ClockBook {
    static let shared = ClockBook(.standard)

    let defaults: UserDefaults
    init(_ defaults: UserDefaults) { self.defaults = defaults }

    var rules: ClockRules? {
        get { read("clock.rules") }
        nonmutating set { write(newValue, "clock.rules") }
    }

    func miru(on now: Date) -> ClockMiru {
        var found: ClockMiru = read("clock.miru") ?? ClockMiru()
        found.turnTo(ClockDay.key(now))
        return found
    }
    func save(_ miru: ClockMiru) { write(miru, "clock.miru") }

    var games: ClockGames {
        get { read("clock.games") ?? ClockGames() }
        nonmutating set { write(newValue, "clock.games") }
    }

    /// Games and entertainment counted today, in seconds.
    func gamesCounted(on now: Date) -> Double {
        let found = games
        return found.day == ClockDay.key(now) ? found.counted : 0
    }

    /// Everything that counts today for the kid the rules are about.
    func used(on now: Date) -> Double { (miru(on: now).watched[rules?.kid ?? ""] ?? 0) + gamesCounted(on: now) }

    /// No rules saved yet means nothing is locked.
    func state(at now: Date) -> ClockRules.State { rules?.state(at: now, used: used(on: now)) ?? .open(left: nil) }

    private func read<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
    private func write<T: Encodable>(_ value: T?, _ key: String) {
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }
}
