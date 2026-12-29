import Foundation

/// The starting lists for a new family. A parent's edit to any of them replaces it. The ids and words match the
/// voice lines in VoiceLines, so each one is read out loud.
enum HubDefaults {
    static let weekdays = [2, 3, 4, 5, 6]
    static let everyDay = [1, 2, 3, 4, 5, 6, 7]
    static let noSchool: [String] = []

    static func lists(for kids: [HubKid]) -> [HubList] {
        let all = kids.map(\.id)
        return [
            HubList(id: "morning1", name: "Morning", picture: "🌞", kind: .morning1, kids: all, days: weekdays, start: 420, schoolOnly: true, order: 0),
            HubList(id: "afterschool", name: "After school", picture: "🏠", kind: .afterSchool, kids: all, days: weekdays, start: 930, schoolOnly: true, order: 1),
            HubList(id: "nightly", name: "Chores", picture: "🧹", kind: .nightly, kids: all, days: everyDay, start: 1080, order: 2),
            HubList(id: "bedtime", name: "Bedtime", picture: "🌙", kind: .bedtime, kids: all, days: everyDay, start: 1200, order: 3),
            // Empty until a kid or a parent adds something. "Add my own" puts it on these two, so they have to be here.
            HubList(id: "homework", name: "Homework", picture: "✏️", kind: .homework, kids: all, days: everyDay, order: 4),
            HubList(id: "extra", name: "Extra chores", picture: "⭐️", kids: all, days: everyDay, order: 5),
        ]
    }

    static let tasks: [HubTask] = [
        make("morning1", ["👕 Pick my clothes", "🥣 Get breakfast", "🪥 Brush my teeth", "🎒 Pack my backpack"]),
        make("afterschool", ["🎒 Unpack my backpack", "👟 Put my shoes and jacket away"]),
        make("nightly", ["🍽️ Clear the table", "🧸 Clean up my room"], earns: true),
        make("bedtime", ["🛁 Take a bath", "👚 Put on pajamas", "🪥 Brush my teeth", "📖 Read a story"]),
    ].flatMap { $0 }

    /// How long each chore above gets, in seconds. 0 = no timer. Any other gets five minutes.
    static let choreTimes: [String: Int] = [
        "morning1-1": 300, "morning1-2": 900, "morning1-3": 120, "morning1-4": 300,
        "afterschool-1": 180, "afterschool-2": 120,
        "nightly-1": 300, "nightly-2": 600,
        "bedtime-1": 900, "bedtime-2": 300, "bedtime-3": 120, "bedtime-4": 600,
    ]

    /// Times of a school day to pretend it is, for trying the mornings out.
    static let pretendTimes: [(words: String, minutes: Int)] = [
        ("7:00 AM, when Morning starts", 420), ("7:59 AM, a minute before the lock ends", 479), ("3:30 PM, after school", 930), ("8:00 PM, bedtime", 1200),
    ]
    /// The chore that gets the time left over at bedtime.
    static let storyTask = "bedtime-4"
    static let testAlarm = "This is what an alarm sounds like!"

    private static func make(_ list: String, _ titles: [String], earns: Bool = false) -> [HubTask] {
        titles.enumerated().map { index, line in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            return HubTask(id: "\(list)-\(index + 1)", listID: list, title: parts[1], picture: parts[0], earns: earns, order: index)
        }
    }

    static func kidSettings(for kid: HubKid) -> HubKidSettings {
        HubKidSettings(addsTasksFrom: "2020-01-01", remindersFrom: "2020-01-01")
    }
}
