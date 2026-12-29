import Foundation

// Chore timers: a countdown for one chore, or one clock for a whole list like bedtime, with an egg that
// hatches a surprise animal at the end. Pure rules, no clock or screen, so they can be tested.

/// A chore's own time, picked by a parent. 0 = no timer.
struct HubChoreTime: Codable, Equatable { var seconds: Int }

/// Whether a list runs on one clock, picked by a parent.
struct HubTogether: Codable, Equatable { var on: Bool }

enum ChoreTimes {
    /// The starting times in seconds. Parents change them in the Kids' Hub. 0 = no timer.
    static let usual = HubDefaults.choreTimes
    /// For a chore somebody added without saying how long it takes.
    static let otherwise = 300
    static let longest = 2 * 60 * 60

    /// 150 → "2:30".
    static func text(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds).rounded(.up)), hours = whole / 3600
        let rest = String(format: "%02d", whole % 60)
        return hours > 0 ? "\(hours):" + String(format: "%02d", whole / 60 % 60) + ":" + rest : "\(whole / 60):" + rest
    }
}

/// The animals that can be in the egg.
enum Surprise: String, CaseIterable {
    case elephant, snake, cheetah, butterfly
    case lion, penguin, owl, bunny, fox, turtle, frog, panda, giraffe, monkey, koala, hedgehog, bear, zebra, hippo, dolphin

    /// The family's favorites come up more often.
    static let favorites: Set<Surprise> = [.elephant, .snake, .cheetah, .butterfly]
    var weight: Int { Self.favorites.contains(self) ? 3 : 1 }

    var picture: String { "surprise-" + rawValue }
    var phrase: String { "It's " + ("aeiou".contains(rawValue.first!) ? "an " : "a ") + rawValue + "!" }

    /// Never the one they saw last.
    static func pick(after last: String?, using random: inout some RandomNumberGenerator) -> Surprise {
        let choices = allCases.filter { $0.rawValue != last }
        var spot = Int.random(in: 0..<choices.reduce(0) { $0 + $1.weight }, using: &random)
        for choice in choices {
            spot -= choice.weight
            if spot < 0 { return choice }
        }
        return choices[0]
    }
}

/// A timer a kid is on. It holds when things started, never a count, so it's right after the iPad was
/// locked and the same on every device. All times are seconds since 1970.
struct ChoreRun: Codable, Equatable, Identifiable {
    struct Step: Codable, Equatable {
        var task: String
        /// How long it gets, with every plus, minus and gift.
        var seconds: Double
        /// What finishing early can give away. Time added with plus can't be saved up for the story.
        var saves: Double
        /// How long it took. nil = not done.
        var took: Double?
        var skipped = false

        var isOpen: Bool { took == nil && !skipped }
    }

    var id: String
    var kid: String
    /// The hub's day it counts for.
    var day: String
    /// The list on one clock. nil = just one chore.
    var list: String?
    var steps: [Step]
    /// The step they're on.
    var at = 0
    var started: Double
    var stepStarted: Double
    var ended: Double?
    var animal: String
    /// The animal the kid really saw before this one.
    var before: String?
    /// The kid saw the egg open.
    var hatched = false
    var fromParent = false
    /// Goes up with every change.
    var changes = 0

    static func begin(kid: String, day: String, list: String?, steps: [(task: String, seconds: Double)], after last: ChoreRun?,
                      fromParent: Bool, now: Double, id: String = UUID().uuidString,
                      using random: inout some RandomNumberGenerator) -> ChoreRun? {
        guard !steps.isEmpty else { return nil }
        let seen = last.flatMap { $0.hatched ? $0.animal : $0.before }
        return ChoreRun(id: id, kid: kid, day: day, list: list, steps: steps.map { Step(task: $0.task, seconds: $0.seconds, saves: $0.seconds) },
                        started: now, stepStarted: now, animal: Surprise.pick(after: seen, using: &random).rawValue, before: seen, fromParent: fromParent)
    }

    // MARK: The time

    var step: Step { steps[at] }
    var stepEnds: Double { stepStarted + step.seconds }
    /// Nothing comes after this one.
    var isLast: Bool { !steps.enumerated().contains { $0.offset != at && $0.element.isOpen } }

    func elapsed(_ now: Double) -> Double { max(0, now - stepStarted) }
    /// Below zero when they need a little longer.
    func left(_ now: Double) -> Double { step.seconds - elapsed(now) }
    /// The big clock: what's left of this chore and all of the ones to come.
    func totalLeft(_ now: Double) -> Double {
        guard ended == nil else { return 0 }
        return max(0, left(now)) + steps.enumerated().filter { $0.offset != at && $0.element.isOpen }.reduce(0) { $0 + $1.element.seconds }
    }

    /// How much of a piece of the clock is still lit, 0 to 1.
    func lit(_ index: Int, _ now: Double) -> Double {
        guard ended == nil, steps[index].isOpen else { return 0 }
        guard index == at else { return 1 }
        return step.seconds <= 0 ? 0 : min(1, max(0, left(now) / step.seconds))
    }

    /// The time ran out on the last chore, or they finished: the egg opens. In the middle of a list it waits.
    func isHatched(_ now: Double) -> Bool { hatched || (ended == nil && isLast && left(now) <= 0) }

    /// A timer nobody came back to is over, so last night's never opens the next evening.
    func isOn(_ now: Double) -> Bool { ended == nil && now < stepEnds + 90 * 60 }

    /// Tells an older copy from a newer one.
    var progress: Int { steps.filter { !$0.isOpen }.count + (ended == nil ? 0 : 1) }

    // MARK: What they can do

    /// Plus and minus. After the time ran out, plus counts from now.
    mutating func add(_ seconds: Double, now: Double) {
        guard ended == nil else { return }
        let used = elapsed(now)
        if seconds > 0 {
            steps[at].seconds = min(max(step.seconds, used) + seconds, used + Double(ChoreTimes.longest))
        } else if step.seconds > used {
            steps[at].seconds = max(used, step.seconds + seconds)
        }
        changes += 1
    }

    /// They did it. Time left over goes to the story. Going over takes nothing from anybody.
    mutating func finishStep(now: Double) {
        guard ended == nil else { return }
        let over = max(0, min(step.seconds, step.saves) - elapsed(now))
        steps[at].took = elapsed(now)
        if over > 0, let story {
            steps[story].seconds += over
            steps[story].saves += over
        }
        moveOn(now)
    }

    /// Not tonight. It isn't checked off, and its time isn't given to anything.
    mutating func skipStep(now: Double) {
        guard ended == nil else { return }
        steps[at].skipped = true
        moveOn(now)
    }

    mutating func stop(now: Double) {
        guard ended == nil else { return }
        ended = now
        changes += 1
    }

    private mutating func moveOn(_ now: Double) {
        changes += 1
        let next = steps.indices.first { $0 > at && steps[$0].isOpen } ?? steps.indices.first { steps[$0].isOpen }
        if let next {
            at = next
            stepStarted = now
        } else {
            ended = now
            // Skipping everything opens nothing.
            hatched = hatched || steps.contains { $0.took != nil }
        }
    }

    /// Where time left over goes: Read a story, or whatever comes last.
    private var story: Int? {
        let open = steps.indices.filter { steps[$0].isOpen }
        return open.first { steps[$0].task == HubDefaults.storyTask } ?? open.last
    }
}

extension HubPlan {
    #if DEBUG
    private static let short = ProcessInfo.processInfo.environment["MIRU_DEV_CHORES"].flatMap(Double.init)
    #endif

    /// How long a chore gets. nil = no timer.
    func seconds(for task: HubTask) -> Double? {
        #if DEBUG
        // For trying it: every chore this many seconds.
        if let short = Self.short { return short }
        #endif
        let own = times[task.id]?.seconds ?? ChoreTimes.usual[task.id] ?? task.minutes.map { $0 * 60 } ?? ChoreTimes.otherwise
        return own > 0 ? Double(min(own, ChoreTimes.longest)) : nil
    }

    /// Bedtime is one clock for the whole list. Parents can do that with any list.
    func isTogether(_ list: HubList) -> Bool { together[list.id]?.on ?? (list.kind == .bedtime) }

    /// What's still to do on a list, with a time for each.
    func steps(_ tasks: [HubTask], kid: String, day: String) -> [(task: String, seconds: Double)] {
        tasks.filter { $0.approval == .approved && !state($0, kid: kid, day: day).isChecked }.compactMap { task in seconds(for: task).map { (task.id, $0) } }
    }

    func isOn(_ kid: String, _ now: Double) -> ChoreRun? { runs[kid].flatMap { $0.isOn(now) ? $0 : nil } }
}

extension HubStore {
    func setTime(_ seconds: Int, for task: HubTask) { put(HubChoreTime(seconds: seconds), for: "time/\(task.id)") }
    func setTogether(_ on: Bool, for list: HubList) { put(HubTogether(on: on), for: "together/\(list.id)") }

    /// Starts a whole list, or one chore. Returns nil when there's nothing left to do.
    @discardableResult
    func startTimer(_ tasks: [HubTask], list: String?, kid: String, fromParent: Bool, now: Date = Date()) -> ChoreRun? {
        var random = SystemRandomNumberGenerator()
        let day = moment.day
        guard let run = ChoreRun.begin(kid: kid, day: day, list: list, steps: plan.steps(tasks, kid: kid, day: day), after: plan.runs[kid],
                                       fromParent: fromParent, now: now.timeIntervalSince1970, using: &random) else { return nil }
        setRun(run)
        return run
    }
}
