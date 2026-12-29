import Foundation

/// What's true about a kid's learning time right now, in the words a parent sees. It takes two switches, the kid's own
/// and the family's, and a page that only knew one of them said "on" while nothing was.
struct LearningStatus: Equatable {
    /// Both switches are on, so it runs on weekdays.
    let on: Bool
    let words: String

    init(name: String, own: Bool, settings: HubSettings, ends: Int, now: Date = Date(), calendar: Calendar = .current) {
        let today = HubDay.key(now, calendar: calendar), family = settings.learningAllowed(on: today)
        on = own && family
        guard own else { words = "Off for \(name)"; return }
        guard family else {
            words = settings.learningOffUntil.flatMap { HubDay.date($0, calendar: calendar) }
                .map { "Off for the break until " + $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "Off for the whole family"
            return
        }
        // Saturdays and Sundays are free.
        func free(_ day: String) -> Bool { [1, 7].contains(HubDay.weekday(day, calendar: calendar)) }
        var next = HubDay.adding(1, to: today, calendar: calendar)
        while free(next) { next = HubDay.adding(1, to: next, calendar: calendar) }
        let nextName = next == HubDay.adding(1, to: today, calendar: calendar) ? "tomorrow" : "Monday"
        let minutes = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        if free(today) {
            words = "Free today. On again \(nextName)."
        } else if minutes < ends {
            let end = calendar.date(bySettingHour: ends / 60, minute: ends % 60, second: 0, of: now) ?? now
            words = "On now, until " + end.formatted(date: .omitted, time: .shortened)
        } else {
            words = "Over for today. On again \(nextName)."
        }
    }
}
