import Foundation

// The kids' schedule hub: each kid's Today lists, what's been checked off, what a parent said about
// it, allowance, days off and the morning lock.

/// Days are plain text like "2030-01-31", so every device agrees on them whatever its clock does.
enum HubDay {
    static func key(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        // Noon, so a clock change never moves it to the day before.
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    static func adding(_ days: Int, to key: String, calendar: Calendar = .current) -> String {
        guard let date = date(key, calendar: calendar), let moved = calendar.date(byAdding: .day, value: days, to: date) else { return key }
        return Self.key(moved, calendar: calendar)
    }

    /// 1 = Sunday, 7 = Saturday.
    static func weekday(_ key: String, calendar: Calendar = .current) -> Int {
        date(key, calendar: calendar).map { calendar.component(.weekday, from: $0) } ?? 1
    }

    /// Weeks run Sunday to Saturday, and are paid the Sunday after.
    static func weekStart(_ key: String, calendar: Calendar = .current) -> String {
        adding(1 - weekday(key, calendar: calendar), to: key, calendar: calendar)
    }

    static func week(from start: String, calendar: Calendar = .current) -> [String] {
        (0..<7).map { adding($0, to: start, calendar: calendar) }
    }
}

/// "Now" as the hub sees it. During a pretend morning it's a made-up school day.
struct HubMoment: Equatable {
    static let practiceDay = "practice"

    var day: String
    var weekday: Int
    /// Minutes after midnight.
    var minutes: Int
    var practice = false

    static func at(_ date: Date, calendar: Calendar = .current) -> HubMoment {
        let c = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        return HubMoment(day: HubDay.key(date, calendar: calendar), weekday: c.weekday ?? 1, minutes: (c.hour ?? 0) * 60 + (c.minute ?? 0))
    }
}

enum HubTime {
    /// 480 → "8:00 AM".
    static func text(_ minutes: Int) -> String {
        let hour = (minutes / 60) % 24
        return "\((hour + 11) % 12 + 1):" + String(format: "%02d", minutes % 60) + (hour < 12 ? " AM" : " PM")
    }
}

/// One routine, like the morning or bedtime.
struct HubList: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        case morning1, morning2, leave, afterSchool, homework, nightly, bedtime, weekend, custom
    }

    var id: String
    var name: String
    var picture: String
    var kind: Kind = .custom
    /// Profile uuids.
    var kids: [String]
    /// A kid's first day on this list, when it isn't from the start ("Mia from next August").
    var kidStarts: [String: String]?
    /// 1 = Sunday ... 7 = Saturday.
    var days: [Int]
    /// Minutes after midnight. nil = any time that day.
    var start: Int?
    /// Different starts on some weekdays, keyed "1"..."7".
    var startByDay: [String: Int]?
    /// Only on school days, so it rests on holidays, sick days and trips.
    var schoolOnly = false
    /// Said out loud as an alarm when the list starts. nil = no alarm.
    var alarmText: String?
    var order = 0

    func start(on weekday: Int) -> Int? { startByDay?[String(weekday)] ?? start }

    func includes(_ kid: String, day: String) -> Bool {
        guard kids.contains(kid) else { return false }
        guard let first = kidStarts?[kid], day != HubMoment.practiceDay else { return true }
        return first <= day
    }
}

struct HubTask: Codable, Equatable, Identifiable {
    enum Approval: String, Codable { case approved, waiting, declined }

    var id: String
    var listID: String
    var title: String
    /// An emoji.
    var picture: String
    /// nil = everyone on the list.
    var kids: [String]?
    /// nil = every day the list runs.
    var days: [Int]?
    /// Goes off with a voice alarm at this time, checked off or not.
    var alarm: Int?
    var alarmText: String?
    /// Counts toward the weekly allowance.
    var earns = false
    var order = 0

    // Things done once: homework with a due date, a project step, an extra chore.
    var once = false
    /// The day it was added, or the first day a project step shows.
    var from: String?
    var due: String?
    /// About how long it takes.
    var minutes: Int?
    var project: String?
    /// An extra chore: pays a bonus, never counts toward the weekly percentage.
    var bonus = false
    /// The kid who added it.
    var addedBy: String?
    var approval: Approval = .approved

    /// What the speaker button says.
    var spoken: String { title }
}

/// A reminder a kid set for themselves.
struct HubReminder: Codable, Equatable, Identifiable {
    var id: String
    var kid: String
    var text: String
    var picture: String
    var minutes: Int
    var days: [Int]
    var on = true
}

struct HubDone: Codable, Equatable {
    var done: Bool
    /// The day it was checked, for things done once.
    var day: String
}

struct HubReview: Codable, Equatable {
    enum Verdict: String, Codable { case approved, redo }
    var verdict: Verdict
    var note: String?
}

struct HubExcuse: Codable, Equatable {
    enum Reason: String, Codable, CaseIterable, Identifiable {
        /// Tasks drop out of the allowance math. No lock, no alarms.
        case sick, travel
        /// A holiday or break day: school lists, lock and alarms rest, chores still count.
        case noSchool
        var id: String { rawValue }

        var label: String {
            switch self {
            case .sick: return "Sick day"
            case .travel: return "Travel day"
            case .noSchool: return "No school"
            }
        }

        var symbol: String {
            switch self {
            case .sick: return "cross.case.fill"
            case .travel: return "airplane"
            case .noSchool: return "snowflake"
            }
        }

        var dropsOut: Bool { self != .noSchool }
    }
    var reason: Reason
}

struct HubPaid: Codable, Equatable {
    var cents: Int
}

/// A kind moment a parent wrote down. Never sent to a kid's device.
struct HubKindness: Codable, Equatable, Identifiable {
    var id: String
    var kid: String
    var day: String
    var text: String
}

struct HubKidSettings: Codable, Equatable {
    var allowanceCents = 500
    var bonusCents = 100
    /// First day this kid can add their own tasks. nil = never.
    var addsTasksFrom: String?
    /// What they add waits for a parent.
    var addsNeedApproval = true
    /// First day this kid can set their own reminders. nil = never.
    var remindersFrom: String?
    /// This kid's own screen time in minutes. nil = the same as everyone's.
    var weekdayLimit: Int?
    var weekendLimit: Int?
}

/// More screen time from a parent. The parent's device makes a new one each time.
struct HubMoreTime: Codable, Equatable {
    /// -1 = the rest of the day, 0 = not now.
    var minutes: Int
    /// Seconds since 1970.
    var at: Double
}

/// A kid asked for more time today.
struct HubTimeAsk: Codable, Equatable { var at: Double }

/// What one of a kid's iPads counted today.
struct HubTimeUsed: Codable, Equatable { var seconds: Int }

struct HubSettings: Codable, Equatable {
    /// School days count from here. Before it, weekdays are treated as break.
    var schoolStarts = Edition.schoolStarts
    /// Treats weekdays as school days now, for trying the mornings out over break.
    var practiceNow = false

    var lockOn = Edition.rulesOn
    var lockFrom = 5 * 60
    /// When the lock ends.
    var leaveAt = Edition.leaveAt
    /// Finishing stage 2 early opens Miru until it's time to go.
    var stage2Unlocks = false
    var lockCoversTV = true
    var lockCoversListen = false
    /// Learning time (educational only until 10) still applies after the unlock.
    var educationalMornings = true
    /// When it was turned off during a break: the day it comes back by itself. nil = it stays off until somebody turns it on.
    var learningOffUntil: String?
    var alarmsOn = true

    func learningAllowed(on day: String) -> Bool { educationalMornings || learningOffUntil.map { day >= $0 } ?? false }

    mutating func setLearning(_ on: Bool, today: String) {
        educationalMornings = on
        learningOffUntil = !on && today < schoolStarts ? schoolStarts : nil
    }

    /// An older after-school limit that counted only Miru, on each device. The Apple apps don't use it anymore.
    var limitOn = false
    var limitMinutes = 60

    /// Daily screen time on the kids' iPads, after learning time. TVs don't count. See ClockRules.
    var clockOn = Edition.rulesOn
    var weekdayLimit = 60
    var weekendLimit = 120
    /// Minutes after midnight when Miru closes for the night. nil = off.
    var eveningStop: Int?

    var passPercent = 80
    var kindnessNudge = false
    /// A salted hash, never the digits.
    var passcodeHash: String?
    /// "Lock Miru now" from the parent hub, in seconds since 1970. For testing every device at once.
    var testLockUntil: Double?

    init() {}

    // Written out so a copy saved before a setting existed still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HubSettings()
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        schoolStarts = get(.schoolStarts, d.schoolStarts)
        practiceNow = get(.practiceNow, d.practiceNow)
        lockOn = get(.lockOn, d.lockOn)
        lockFrom = get(.lockFrom, d.lockFrom)
        leaveAt = get(.leaveAt, d.leaveAt)
        stage2Unlocks = get(.stage2Unlocks, d.stage2Unlocks)
        lockCoversTV = get(.lockCoversTV, d.lockCoversTV)
        lockCoversListen = get(.lockCoversListen, d.lockCoversListen)
        educationalMornings = get(.educationalMornings, d.educationalMornings)
        learningOffUntil = (try? c.decodeIfPresent(String.self, forKey: .learningOffUntil)) ?? nil
        alarmsOn = get(.alarmsOn, d.alarmsOn)
        limitOn = get(.limitOn, d.limitOn)
        limitMinutes = get(.limitMinutes, d.limitMinutes)
        clockOn = get(.clockOn, d.clockOn)
        weekdayLimit = get(.weekdayLimit, d.weekdayLimit)
        weekendLimit = get(.weekendLimit, d.weekendLimit)
        eveningStop = try? c.decodeIfPresent(Int.self, forKey: .eveningStop)
        passPercent = get(.passPercent, d.passPercent)
        kindnessNudge = get(.kindnessNudge, d.kindnessNudge)
        passcodeHash = try? c.decodeIfPresent(String.self, forKey: .passcodeHash)
        testLockUntil = try? c.decodeIfPresent(Double.self, forKey: .testLockUntil)
    }
}

struct HubKid: Equatable, Identifiable {
    /// The Plex Home uuid, the same on every device.
    var id: String
    var name: String
}
