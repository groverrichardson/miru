import Foundation
import Observation

/// One change, as saved and as sent. For each key the newest one wins, on every device.
struct HubEntry: Codable, Equatable {
    var key: String
    /// Milliseconds since 1970 on the device that wrote it.
    var at: Double
    var device: String
    /// JSON text of the value. nil = deleted.
    var value: String?

    func beats(_ other: HubEntry?) -> Bool {
        guard let other else { return true }
        return (at, device) > (other.at, other.device)
    }

    /// Kind moments go to parents' devices only.
    var parentsOnly: Bool { key.hasPrefix("kind/") }

    /// The day it's about, for clearing out old ones. nil = keep for good.
    var day: String? {
        let parts = key.split(separator: "/").map(String.init)
        guard ["done", "review", "excuse", "more", "moreask", "used"].contains(parts.first ?? ""), parts.count > 1, parts[1].count == 10 else { return nil }
        return parts[1]
    }
}

/// The hub's data on this device. Every change is saved here first, so it all works with no
/// internet, and sent to the family's other devices when there is some.
@Observable
@MainActor
final class HubStore {
    static let shared = HubStore()

    private(set) var plan = HubPlan()
    /// Goes up with every change, for things that watch the whole hub (alarms, the lock).
    private(set) var changes = 0
    /// A pretend school morning on this device. Nothing done in it is saved or sent.
    private(set) var practiceOffset: TimeInterval?
    /// Set by a tapped notification or a link, so the parent hub opens.
    var opensHub = false

    let device: String
    private(set) var kids: [HubKid] = []
    /// Called after a local change, with what to send.
    var onLocalChange: (([HubEntry]) -> Void)?

    private var entries: [String: HubEntry] = [:]
    /// Keys changed here and not sent yet.
    private(set) var unsent: Set<String> = []
    /// Too old to keep, and still to be cleared out of the cloud.
    private(set) var expired: Set<String> = []
    private var fileURL: URL
    private var practiceDone: [String: HubDone] = [:]
    private var practiceRuns: [String: ChoreRun] = [:]

    private struct Saved: Codable {
        var entries: [HubEntry]
        var unsent: Set<String>
        var kids: [String: String]?
    }

    init(fileURL: URL? = nil, device: String? = nil) {
        #if os(tvOS)
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        self.fileURL = fileURL ?? folder.appendingPathComponent("hub.json")
        if let device {
            self.device = device
        } else if let saved = UserDefaults.standard.string(forKey: "hub.device") {
            self.device = saved
        } else {
            self.device = UUID().uuidString
            UserDefaults.standard.set(self.device, forKey: "hub.device")
        }
        read()
        rebuild()
        #if DEBUG
        // Lets a simulator run open on a pretend school morning: minutes after midnight.
        if let minutes = ProcessInfo.processInfo.environment["MIRU_DEV_PRACTICE"].flatMap(Int.init) { startPractice(at: minutes) }
        #endif
    }

    private func read() {
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            entries = Dictionary(saved.entries.map { ($0.key, $0) }, uniquingKeysWith: { $1.beats($0) ? $1 : $0 })
            unsent = saved.unsent
            kids = (saved.kids ?? [:]).map { HubKid(id: $0.key, name: $0.value) }.sorted { $0.name < $1.name }
        }
    }

    /// Puts this device's own lists aside and works from another file, or with nil goes back to them.
    func move(to other: URL?) {
        if practiceOffset != nil { endPractice() }
        if own == nil { own = fileURL }
        fileURL = other ?? own ?? fileURL
        (entries, unsent, expired, kids) = ([:], [], [], [])
        read()
        rebuild()
    }
    private var own: URL?

    // MARK: Now

    var now: Date { Date().addingTimeInterval(practiceOffset ?? 0) }

    var moment: HubMoment {
        var moment = HubMoment.at(now)
        if practiceOffset != nil {
            moment.day = HubMoment.practiceDay
            moment.weekday = 3
            moment.practice = true
        }
        return moment
    }

    /// Real today, whatever is being pretended.
    var today: String { HubDay.key(Date()) }

    /// Makes this device act like it's a school day at this time. The clock keeps running from there.
    func startPractice(at minutes: Int) {
        practiceDone = [:]
        practiceRuns = [:]
        let midnight = Calendar.current.startOfDay(for: Date())
        practiceOffset = midnight.addingTimeInterval(Double(minutes * 60)).timeIntervalSince(Date())
        rebuild()
    }

    func endPractice() {
        practiceOffset = nil
        practiceDone = [:]
        practiceRuns = [:]
        rebuild()
    }

    // MARK: Family

    /// The family's kids, from the profile list. Their starting lists come with them.
    func setKids(_ kids: [HubKid]) {
        let sorted = kids.sorted { $0.name < $1.name }
        guard !sorted.isEmpty, sorted != self.kids else { return }
        self.kids = sorted
        rebuild()
        save()
    }

    func name(of kid: String) -> String { kids.first { $0.id == kid }?.name ?? "Your kid" }

    // MARK: Changing things

    func put<T: Encodable>(_ value: T, for key: String) {
        guard let data = try? Self.encoder.encode(value) else { return }
        write(key, String(decoding: data, as: UTF8.self))
    }

    func remove(_ key: String) { write(key, nil) }

    /// Something every device starts with. Any change made anywhere, even taking it away, is newer.
    func plant<T: Encodable>(_ value: T, for key: String) {
        guard entries[key] == nil, let data = try? Self.encoder.encode(value) else { return }
        entries[key] = HubEntry(key: key, at: 1, device: "", value: String(decoding: data, as: UTF8.self))
        unsent.insert(key)
        rebuild()
        save()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private func write(_ key: String, _ value: String?) {
        guard entries[key]?.value != value || entries[key] == nil else { return }
        // Always later than what it replaces, even if this device's clock runs behind.
        let at = max((Date().timeIntervalSince1970 * 1000).rounded(), (entries[key]?.at ?? 0) + 1)
        let entry = HubEntry(key: key, at: at, device: device, value: value)
        entries[key] = entry
        unsent.insert(key)
        rebuild()
        save()
        onLocalChange?([entry])
        onLan?([entry])
        HubArrivals.shared.made(entry)
    }

    /// Hands a change to the devices on the same Wi-Fi.
    var onLan: (([HubEntry]) -> Void)?

    /// Everything a device in the family may have.
    var everything: [HubEntry] { entries.values.filter { !$0.parentsOnly } }

    /// The newest setting this device has.
    var newest: Double { entries.values.filter { HubArrivals.counts($0.key) }.map(\.at).max() ?? 0 }

    /// What each of the family's devices said it has.
    var seen: [String: HubSeen] { Dictionary(uniqueKeysWithValues: carried("seen/").map { ($0, $1) }) }

    /// Something changed in Plex, like a block or a yes to a video. An open kid's screen looks again right away.
    func poke() { put(HubTimeAsk(at: Date().timeIntervalSince1970), for: "poke/plex") }
    var poked: Double { entries["poke/plex"]?.at ?? 0 }

    /// For a parent, through iCloud too: this device has everything up to here. Only when it's news.
    func sayWhatsHere(kid: String?, kind: String) {
        let mine = HubSeen(kid: kid, kind: kind, got: newest)
        guard seen[device]?.got ?? 0 < mine.got else { return }
        put(mine, for: "seen/\(device)")
    }

    func setList(_ list: HubList) { put(list, for: "list/\(list.id)") }
    func setTask(_ task: HubTask) { put(task, for: "task/\(task.id)") }

    func removeList(_ list: HubList) {
        for task in plan.tasks.values where task.listID == list.id { remove("task/\(task.id)") }
        remove("list/\(list.id)")
    }

    func removeTask(_ task: HubTask) { remove("task/\(task.id)") }
    func setReminder(_ reminder: HubReminder) { put(reminder, for: "remind/\(reminder.id)") }
    func removeReminder(_ reminder: HubReminder) { remove("remind/\(reminder.id)") }
    /// The learning time switch as the family set it. nil until someone's own settings are here, since the
    /// starting ones (stamped 1) are only a guess.
    var learningSwitch: Bool? {
        guard let settings = entries["settings"], settings.value != nil, settings.at > 1 else { return nil }
        return plan.settings.learningAllowed(on: HubDay.key(Date()))
    }
    /// The family's learning time switch today, with the end of a break counted in.
    var learningAllowed: Bool { plan.settings.learningAllowed(on: HubDay.key(Date())) }
    func updateSettings(_ change: (inout HubSettings) -> Void) {
        var settings = plan.settings
        change(&settings)
        put(settings, for: "settings")
    }

    func updateKid(_ kid: String, _ change: (inout HubKidSettings) -> Void) {
        var mine = plan.kidSettings[kid] ?? HubKidSettings()
        change(&mine)
        put(mine, for: "kid/\(kid)")
    }

    /// The chore timer a kid is on.
    func setRun(_ run: ChoreRun) {
        guard practiceOffset == nil else {
            practiceRuns[run.kid] = run
            return rebuild()
        }
        put(run, for: "run/\(run.kid)")
    }

    /// A kid checked something off, or took the check back.
    func setDone(_ task: HubTask, kid: String, _ on: Bool, day: String? = nil) {
        let day = day ?? moment.day
        let key = plan.key(task, kid: kid, day: day)
        if practiceOffset != nil {
            practiceDone[key] = HubDone(done: on, day: day)
            rebuild()
            return
        }
        // Checked again after being sent back: a fresh check, even though it was already on.
        if on, entries["done/\(key)"]?.value != nil, plan.done[key]?.done == true { remove("done/\(key)") }
        put(HubDone(done: on, day: day), for: "done/\(key)")
    }

    func review(_ item: HubPlan.ReviewItem, _ verdict: HubReview.Verdict, note: String? = nil) {
        let key = "review/\(plan.key(item.task, kid: item.kid, day: item.day))"
        // The same answer twice still has to count as newer than the kid's second try.
        if entries[key]?.value != nil { remove(key) }
        put(HubReview(verdict: verdict, note: note), for: key)
    }

    func setExcuse(_ reason: HubExcuse.Reason?, kid: String, day: String) {
        if let reason { put(HubExcuse(reason: reason), for: "excuse/\(day)/\(kid)") } else { remove("excuse/\(day)/\(kid)") }
    }

    func setPaid(_ cents: Int?, kid: String, week: String) {
        if let cents { put(HubPaid(cents: cents), for: "paid/\(week)/\(kid)") } else { remove("paid/\(week)/\(kid)") }
    }

    // MARK: Screen time

    /// 15 or 30 minutes, the rest of the day (-1) or "not now" (0).
    func giveTime(_ minutes: Int, kid: String) {
        put(HubMoreTime(minutes: minutes, at: Date().timeIntervalSince1970), for: "more/\(today)/\(kid)/\(UUID().uuidString)")
    }

    func askForTime(kid: String) { put(HubTimeAsk(at: Date().timeIntervalSince1970), for: "moreask/\(today)/\(kid)") }

    func setTimeUsed(_ seconds: Double, kid: String) { put(HubTimeUsed(seconds: Int(seconds)), for: "used/\(today)/\(kid)/\(device)") }

    func setKindness(_ note: HubKindness) { put(note, for: "kind/\(note.id)") }
    func removeKindness(_ note: HubKindness) { remove("kind/\(note.id)") }

    // MARK: Carried for Miru itself (HubRulesBridge)

    var carriedRules: [String: ProfileRules] {
        Dictionary(uniqueKeysWithValues: carried("rules/").map { ($0, $1) })
    }

    var carriedAsks: [WishRequest] { carried("ask/").map { $0.1 } }

    /// Locked boxes the hub only carries, by what comes after the prefix.
    func carriedBoxes(_ prefix: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: carried(prefix).map { ($0, $1) })
    }

    private func carried<T: Decodable>(_ prefix: String) -> [(String, T)] {
        entries.values.compactMap { entry in
            guard entry.key.hasPrefix(prefix), let value = entry.value,
                  let decoded = try? JSONDecoder().decode(T.self, from: Data(value.utf8)) else { return nil }
            return (String(entry.key.dropFirst(prefix.count)), decoded)
        }
    }

    // MARK: Other devices

    /// Takes entries from another device. Returns whether anything here changed.
    @discardableResult
    func merge(_ incoming: [HubEntry]) -> Bool {
        var changed = false
        for entry in incoming where entry.beats(entries[entry.key]) {
            entries[entry.key] = entry
            unsent.remove(entry.key)
            changed = true
        }
        guard changed else { return false }
        rebuild()
        save()
        return true
    }

    func entriesToSend() -> [HubEntry] { unsent.compactMap { entries[$0] } }

    /// Only clears what wasn't changed again while it was on its way.
    func markSent(_ sent: [HubEntry]) {
        for entry in sent where entries[entry.key] == entry { unsent.remove(entry.key) }
        save()
    }

    func markCleared(_ keys: Set<String>) { expired.subtract(keys) }

    /// Sends everything this device knows, starting lists included, when a family is new. The
    /// starting lists go out dated long ago, so any edit made anywhere wins over them.
    func shareEverything() {
        for entry in defaultEntries() where entries[entry.key] == nil { entries[entry.key] = entry }
        unsent = Set(entries.keys)
        save()
        onLocalChange?(Array(entries.values))
    }

    /// Forgets everything here, before joining a family that has its own lists.
    func startOver() {
        entries = [:]
        unsent = []
        rebuild()
        save()
    }

    /// Takes kind moments off a device that became a kid's.
    func forgetParentsOnly() {
        entries = entries.filter { !$0.value.parentsOnly }
        unsent = unsent.filter { !$0.hasPrefix("kind/") }
        rebuild()
        save()
    }

    private func defaultEntries() -> [HubEntry] {
        func entry<T: Encodable>(_ key: String, _ value: T) -> HubEntry? {
            (try? Self.encoder.encode(value)).map { HubEntry(key: key, at: 1, device: "", value: String(decoding: $0, as: UTF8.self)) }
        }
        return HubDefaults.lists(for: kids).compactMap { entry("list/\($0.id)", $0) }
            + HubDefaults.tasks.compactMap { entry("task/\($0.id)", $0) }
            + kids.compactMap { entry("kid/\($0.id)", HubDefaults.kidSettings(for: $0)) }
            + kids.flatMap { kid in HubDefaults.noSchool.compactMap { entry("excuse/\($0)/\(kid.id)", HubExcuse(reason: .noSchool)) } }
            + [entry("settings", HubSettings())].compactMap { $0 }
    }

    // MARK: Inside

    private func rebuild() {
        var plan = HubPlan()
        plan.kids = kids
        for list in HubDefaults.lists(for: kids) { plan.lists[list.id] = list }
        for task in HubDefaults.tasks { plan.tasks[task.id] = task }
        for kid in kids {
            plan.kidSettings[kid.id] = HubDefaults.kidSettings(for: kid)
            for day in HubDefaults.noSchool { plan.excuses["\(day)/\(kid.id)"] = HubExcuse(reason: .noSchool) }
        }
        let decoder = JSONDecoder()
        func read<T: Decodable>(_ type: T.Type, _ entry: HubEntry) -> T? {
            entry.value.flatMap { try? decoder.decode(type, from: Data($0.utf8)) }
        }
        for entry in entries.values {
            let parts = entry.key.split(separator: "/", maxSplits: 1).map(String.init)
            let rest = parts.count > 1 ? parts[1] : ""
            switch parts.first {
            case "list": plan.lists[rest] = read(HubList.self, entry)
            case "task": plan.tasks[rest] = read(HubTask.self, entry)
            case "remind": plan.reminders[rest] = read(HubReminder.self, entry)
            case "kid": plan.kidSettings[rest] = read(HubKidSettings.self, entry) ?? plan.kidSettings[rest]
            case "settings": plan.settings = read(HubSettings.self, entry) ?? plan.settings
            case "done":
                plan.done[rest] = read(HubDone.self, entry)
                plan.doneAt[rest] = entry.at
            case "review":
                plan.reviews[rest] = read(HubReview.self, entry)
                plan.reviewAt[rest] = entry.at
            case "excuse": plan.excuses[rest] = read(HubExcuse.self, entry)
            case "paid": plan.paid[rest] = read(HubPaid.self, entry)
            case "story":
                if let kid = rest.split(separator: "/").first.map(String.init), let list = read(StoryList.self, entry) { plan.storyLists[kid, default: []].append(list) }
            case "more", "moreask", "used":
                // <day>/<kid>, and then which one it is or which iPad.
                let place = rest.split(separator: "/", maxSplits: 2).map(String.init)
                guard place.count > 1 else { continue }
                let today = place[0] + "/" + place[1]
                if parts.first == "moreask" {
                    plan.timeAsks[today] = read(HubTimeAsk.self, entry)
                } else if place.count == 3, parts.first == "more", let more = read(HubMoreTime.self, entry) {
                    plan.moreTime[today, default: []].append(more)
                } else if place.count == 3, parts.first == "used", let used = read(HubTimeUsed.self, entry) {
                    plan.timeUsed[today, default: [:]][place[2]] = used.seconds
                }
            case "time": plan.times[rest] = read(HubChoreTime.self, entry)
            case "together": plan.together[rest] = read(HubTogether.self, entry)
            case "run": plan.runs[rest] = read(ChoreRun.self, entry)
            case "kind": plan.kindness[rest] = read(HubKindness.self, entry)
            default: break
            }
        }
        plan.firstDay = plan.done.values.filter(\.done).map(\.day).min()
        for (key, value) in practiceDone { plan.done[key] = value }
        if practiceOffset != nil { plan.runs = practiceRuns }
        self.plan = plan
        changes += 1
    }

    /// Check-offs and days off older than this are dropped. Paid weeks and kind moments stay.
    static let keepDays = 70

    private func save() {
        let oldest = HubDay.adding(-Self.keepDays, to: today)
        let old = entries.values.filter { $0.day.map { $0 < oldest } ?? false }.map(\.key)
        for key in old { entries[key] = nil }
        expired.formUnion(old)
        unsent = unsent.filter { entries[$0] != nil }
        let saved = Saved(entries: Array(entries.values), unsent: unsent, kids: Dictionary(kids.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(saved) { try? data.write(to: fileURL, options: .atomic) }
    }
}
