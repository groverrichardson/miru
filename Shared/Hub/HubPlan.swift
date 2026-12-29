import Foundation

/// Everything the hub's rules need, with no clock, network or screen. Pure, so it can be tested.
struct HubPlan {
    var kids: [HubKid] = []
    var lists: [String: HubList] = [:]
    var tasks: [String: HubTask] = [:]
    var reminders: [String: HubReminder] = [:]
    /// Keyed "day/kid/task". Things done once use the day "once".
    var done: [String: HubDone] = [:]
    var reviews: [String: HubReview] = [:]
    /// When each done and review was written, to tell which came last.
    var doneAt: [String: Double] = [:]
    var reviewAt: [String: Double] = [:]
    /// Keyed "day/kid".
    var excuses: [String: HubExcuse] = [:]
    /// Keyed "weekStart/kid".
    var paid: [String: HubPaid] = [:]
    var kindness: [String: HubKindness] = [:]
    /// The first day anybody checked something off. Allowance starts there, so days before the
    /// family began never count against the kids.
    var firstDay: String?
    var kidSettings: [String: HubKidSettings] = [:]
    /// Each kid's own story playlists (StoryLists.swift).
    var storyLists: [String: [StoryList]] = [:]
    /// Screen time, keyed "day/kid".
    var moreTime: [String: [HubMoreTime]] = [:]
    var timeAsks: [String: HubTimeAsk] = [:]
    /// Seconds for each of the kid's iPads.
    var timeUsed: [String: [String: Int]] = [:]
    var settings = HubSettings()
    /// Chore timers: each chore's own time, lists on one clock, and the timer each kid is on or had last.
    var times: [String: HubChoreTime] = [:]
    var together: [String: HubTogether] = [:]
    var runs: [String: ChoreRun] = [:]

    // MARK: Days

    func excuse(_ kid: String, day: String) -> HubExcuse.Reason? { excuses["\(day)/\(kid)"]?.reason }

    func isSchoolDay(_ kid: String, _ moment: HubMoment) -> Bool {
        if moment.practice { return true }
        guard (2...6).contains(moment.weekday), excuse(kid, day: moment.day) == nil else { return false }
        return settings.practiceNow || moment.day >= settings.schoolStarts
    }

    func moment(_ day: String) -> HubMoment { HubMoment(day: day, weekday: HubDay.weekday(day), minutes: 0) }

    // MARK: Today

    struct Section: Identifiable, Equatable {
        var list: HubList
        var tasks: [HubTask]
        var start: Int?
        var id: String { list.id }
    }

    func sortedLists() -> [HubList] { lists.values.sorted { ($0.order, $0.name) < ($1.order, $1.name) } }

    func sections(for kid: String, _ moment: HubMoment) -> [Section] {
        sortedLists().compactMap { list in
            let mine = tasks(in: list, for: kid, moment)
            return mine.isEmpty ? nil : Section(list: list, tasks: mine, start: list.start(on: moment.weekday))
        }
    }

    func runs(_ list: HubList, for kid: String, _ moment: HubMoment) -> Bool {
        list.includes(kid, day: moment.day) && list.days.contains(moment.weekday) && (!list.schoolOnly || isSchoolDay(kid, moment))
    }

    func tasks(in list: HubList, for kid: String, _ moment: HubMoment) -> [HubTask] {
        let runsToday = runs(list, for: kid, moment)
        return tasks.values.filter { task in
            guard task.listID == list.id, task.kids?.contains(kid) ?? true else { return false }
            if task.once { return showsOnce(task, kid: kid, moment) }
            return runsToday && (task.days?.contains(moment.weekday) ?? true)
        }
        .sorted { ($0.due ?? "9", $0.order, $0.title) < ($1.due ?? "9", $1.order, $1.title) }
    }

    /// Something done once shows from its first day until it's finished, and stays that day so the
    /// kid sees the check mark. One sent back shows again.
    private func showsOnce(_ task: HubTask, kid: String, _ moment: HubMoment) -> Bool {
        guard !moment.practice, task.approval != .declined, (task.from ?? "") <= moment.day else { return false }
        if task.addedBy != nil, task.addedBy != kid { return false }
        switch state(task, kid: kid, day: moment.day) {
        case .todo, .redo: return true
        case .waiting, .finished: return done[key(task, kid: kid, day: moment.day)]?.day == moment.day
        }
    }

    // MARK: One task

    enum State: Equatable {
        case todo
        /// Checked off, a parent hasn't looked yet.
        case waiting
        case finished
        /// A parent sent it back.
        case redo(String?)

        /// The kid has done their part.
        var isChecked: Bool { self == .waiting || self == .finished }
    }

    func key(_ task: HubTask, kid: String, day: String) -> String { "\(task.once ? "once" : day)/\(kid)/\(task.id)" }

    /// Only what earns money waits for a parent. The rest is done when it's checked.
    static func needsReview(_ task: HubTask) -> Bool { task.earns || task.bonus }

    func state(_ task: HubTask, kid: String, day: String) -> State {
        let key = key(task, kid: kid, day: day)
        let checked = done[key]?.done == true
        guard let review = reviews[key] else { return checked ? (Self.needsReview(task) ? .waiting : .finished) : .todo }
        // A check made after the verdict asks for a new look.
        let checkedAgain = (doneAt[key] ?? 0) > (reviewAt[key] ?? 0)
        switch review.verdict {
        case .approved:
            return checked || !checkedAgain ? .finished : .todo
        case .redo:
            return checked && checkedAgain ? .waiting : .redo(review.note)
        }
    }

    func allChecked(_ tasks: [HubTask], kid: String, day: String) -> Bool {
        tasks.allSatisfy { state($0, kid: kid, day: day).isChecked }
    }

    // MARK: The lock

    enum Lock: Equatable {
        /// Finish stage 1 to open Miru.
        case stage1
        /// Finish getting ready. Ends when it's time to go.
        case stage2
        /// A parent is trying the lock out.
        case test
        /// Today's screen time is used up (ClockRules, iPads only).
        case timeUp
        /// Past the evening stop.
        case evening

        /// Screen time, not the morning list. Listening still works.
        var isTime: Bool { self == .timeUp || self == .evening }

        var title: String {
            switch self {
            case .stage1: return "Finish your morning list first!"
            case .stage2: return "Time to get ready for school!"
            case .test: return "Miru is locked"
            case .timeUp: return "Screen time is done for today"
            case .evening: return "Miru is done for tonight"
            }
        }

        var detail: String {
            switch self {
            case .stage1: return "Check off everything in Morning and Miru opens."
            case .stage2: return "Finish your Get ready list. Miru opens again later."
            case .test: return "A grown-up is trying out the lock."
            case .timeUp: return "Come back tomorrow for more shows."
            case .evening: return "You can still listen to stories and music."
            }
        }
    }

    /// `joined`: this device is in the family. One nobody set up never locks by itself, since the kid
    /// may never have seen the list and nothing on another device could open it. Pretending still works.
    func lock(for kid: String, _ moment: HubMoment, now: Date = Date(), onTV: Bool = false, joined: Bool) -> Lock? {
        if let until = settings.testLockUntil, now.timeIntervalSince1970 < until, !onTV || settings.lockCoversTV { return .test }
        guard isSchoolDay(kid, moment) else { return nil }
        if settings.lockOn, joined || moment.practice, !onTV || settings.lockCoversTV, let lock = morningLock(kid, moment) { return lock }
        return nil
    }

    private func morningLock(_ kid: String, _ moment: HubMoment) -> Lock? {
        guard moment.minutes >= settings.lockFrom, moment.minutes < settings.leaveAt else { return nil }
        let stage2 = start(of: .morning2, kid, moment)
        if let stage2, moment.minutes >= stage2 {
            let tasks = tasks(of: .morning2, kid, moment)
            return settings.stage2Unlocks && allChecked(tasks, kid: kid, day: moment.day) ? nil : .stage2
        }
        let tasks = tasks(of: .morning1, kid, moment)
        return tasks.isEmpty || allChecked(tasks, kid: kid, day: moment.day) ? nil : .stage1
    }

    /// When this kid's first list of a kind starts today. nil when it doesn't run.
    func start(of kind: HubList.Kind, _ kid: String, _ moment: HubMoment) -> Int? {
        sortedLists().filter { $0.kind == kind && runs($0, for: kid, moment) }.compactMap { $0.start(on: moment.weekday) }.min()
    }

    private func tasks(of kind: HubList.Kind, _ kid: String, _ moment: HubMoment) -> [HubTask] {
        sortedLists().filter { $0.kind == kind }.flatMap { tasks(in: $0, for: kid, moment) }
    }

    // MARK: Screen time

    private func today(_ kid: String, _ day: String) -> String { "\(day)/\(kid)" }

    func limits(for kid: String) -> (weekday: Int, weekend: Int) {
        (kidSettings[kid]?.weekdayLimit ?? settings.weekdayLimit, kidSettings[kid]?.weekendLimit ?? settings.weekendLimit)
    }

    /// Seconds counted today on all of this kid's iPads, or on all but one of them.
    func timeUsed(_ kid: String, _ day: String, except device: String? = nil) -> Double {
        Double((timeUsed[today(kid, day)] ?? [:]).filter { $0.key != device }.values.reduce(0, +))
    }

    func moreTime(_ kid: String, _ day: String) -> [HubMoreTime] { moreTime[today(kid, day)] ?? [] }

    /// The kid asked, and no parent has answered since.
    func isAskingForTime(_ kid: String, _ day: String) -> Bool {
        guard let ask = timeAsks[today(kid, day)] else { return false }
        return !moreTime(kid, day).contains { $0.at >= ask.at }
    }

    /// A parent said "not now" to the last ask.
    func saidNotNow(_ kid: String, _ day: String) -> Bool {
        guard timeAsks[today(kid, day)] != nil, !isAskingForTime(kid, day) else { return false }
        return moreTime(kid, day).max { $0.at < $1.at }?.minutes == 0
    }

    // MARK: Alarms

    struct Alarm: Equatable, Identifiable {
        var id: String
        var minutes: Int
        var text: String
        var picture: String
    }

    /// Every alarm for a kid on a day. A task's alarm goes off whether or not it's checked.
    func alarms(for kid: String, _ moment: HubMoment) -> [Alarm] {
        guard settings.alarmsOn else { return [] }
        var found: [Alarm] = []
        for section in sections(for: kid, moment) {
            if let text = section.list.alarmText, !text.isEmpty, let start = section.start, runs(section.list, for: kid, moment) {
                found.append(Alarm(id: "list-\(section.list.id)", minutes: start, text: text, picture: section.list.picture))
            }
            for task in section.tasks {
                guard let time = task.alarm, task.approval == .approved else { continue }
                found.append(Alarm(id: "task-\(task.id)", minutes: time, text: task.alarmText ?? task.title, picture: task.picture))
            }
        }
        if !moment.practice {
            for reminder in reminders.values where reminder.kid == kid && reminder.on && reminder.days.contains(moment.weekday) {
                found.append(Alarm(id: "mine-\(reminder.id)", minutes: reminder.minutes, text: reminder.text, picture: reminder.picture))
            }
        }
        return found.sorted { ($0.minutes, $0.id) < ($1.minutes, $1.id) }
    }

    // MARK: Allowance

    struct Week: Equatable {
        var start: String
        /// Allowance tasks this week, without sick and travel days.
        var assigned = 0
        var approved = 0
        var waiting = 0
        /// Extra chores a parent approved.
        var extras = 0
        var bonusCents = 0
        var allowanceCents = 0
        var passPercent = 80
        var paid: HubPaid?

        /// Of the whole week, so it climbs as the week goes on.
        var fraction: Double { assigned == 0 ? 0 : Double(approved) / Double(assigned) }
        var percent: Int { Int((fraction * 100).rounded(.down)) }
        var waitingFraction: Double { assigned == 0 ? 0 : Double(waiting) / Double(assigned) }
        /// Whole numbers, so 80% exactly always counts.
        var earned: Bool { assigned > 0 && approved * 100 >= passPercent * assigned }
        /// Extra chores pay even when the week falls short.
        var totalCents: Int { (earned ? allowanceCents : 0) + bonusCents }
    }

    func week(for kid: String, start: String) -> Week {
        let mine = kidSettings[kid] ?? HubKidSettings()
        var week = Week(start: start, allowanceCents: mine.allowanceCents, passPercent: settings.passPercent, paid: paid["\(start)/\(kid)"])
        for day in HubDay.week(from: start) {
            if excuse(kid, day: day)?.dropsOut == true { continue }
            if let firstDay, day < firstDay { continue }
            let moment = moment(day)
            for list in lists.values {
                for task in tasks.values where task.listID == list.id && task.approval == .approved && Self.needsReview(task) {
                    guard task.kids?.contains(kid) ?? true, task.addedBy == nil || task.addedBy == kid else { continue }
                    if task.once {
                        // Homework and steps count in the week they're due, extra chores in the week they're done.
                        let counted = task.bonus ? done[key(task, kid: kid, day: day)]?.day : (task.due ?? task.from)
                        guard counted == day else { continue }
                    } else {
                        guard runs(list, for: kid, moment), task.days?.contains(moment.weekday) ?? true else { continue }
                    }
                    let state = state(task, kid: kid, day: day)
                    if task.bonus {
                        if state == .finished {
                            week.extras += 1
                            week.bonusCents += mine.bonusCents
                        }
                        continue
                    }
                    week.assigned += 1
                    if state == .finished { week.approved += 1 }
                    if state == .waiting { week.waiting += 1 }
                }
            }
        }
        return week
    }

    // MARK: Waiting for a parent

    struct ReviewItem: Identifiable, Equatable {
        var kid: String
        var day: String
        var task: HubTask
        var id: String { "\(day)/\(kid)/\(task.id)" }
    }

    /// Finished tasks a parent hasn't looked at, oldest first.
    func reviewQueue() -> [ReviewItem] {
        done.compactMap { key, entry -> ReviewItem? in
            let parts = key.split(separator: "/", maxSplits: 2).map(String.init)
            guard parts.count == 3, parts[0] != HubMoment.practiceDay, entry.done, let task = tasks[parts[2]] else { return nil }
            guard state(task, kid: parts[1], day: entry.day) == .waiting else { return nil }
            return ReviewItem(kid: parts[1], day: entry.day, task: task)
        }
        .sorted { ($0.day, $0.kid, $0.task.order, $0.id) < ($1.day, $1.kid, $1.task.order, $1.id) }
    }

    /// Tasks a kid added that wait for a yes.
    func askedFor() -> [HubTask] {
        tasks.values.filter { $0.approval == .waiting }.sorted { ($0.from ?? "", $0.title) < ($1.from ?? "", $1.title) }
    }

    // MARK: Kids doing it themselves

    func canAddTasks(_ kid: String, day: String) -> Bool { kidSettings[kid]?.addsTasksFrom.map { $0 <= day } ?? false }
    func canSetReminders(_ kid: String, day: String) -> Bool { kidSettings[kid]?.remindersFrom.map { $0 <= day } ?? false }

    /// The day each step of a project should start, spread evenly from today to the due date.
    /// The last step lands on the day before it's due when there's room.
    static func spread(steps: Int, from: String, due: String) -> [String] {
        guard steps > 0 else { return [] }
        guard let a = HubDay.date(from), let b = HubDay.date(due) else { return Array(repeating: from, count: steps) }
        let room = max(0, Int((b.timeIntervalSince(a) / 86400).rounded()) - 1)
        guard steps > 1 else { return [from] }
        return (0..<steps).map { HubDay.adding(Int((Double(room * $0) / Double(steps - 1)).rounded()), to: from) }
    }
}
