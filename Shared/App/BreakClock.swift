import Foundation
import Observation
import UIKit

/// One thing to do on a break: the words, a picture and the recorded clip's name.
struct BreakIdea: Equatable {
    let key: String
    let symbol: String

    var text: String { SpokenLine.text(for: key) }

    /// Every idea a break can suggest. Each one has a recording in VoiceLines.
    static let all: [BreakIdea] = [
        .init(key: "break-bird", symbol: "bird.fill"),
        .init(key: "break-jump", symbol: "figure.jumprope"),
        .init(key: "break-water", symbol: "drop.fill"),
        .init(key: "break-stretch", symbol: "figure.flexibility"),
        .init(key: "break-statue", symbol: "figure.stand"),
        .init(key: "break-crab", symbol: "figure.cross.training"),
        .init(key: "break-far", symbol: "eye.fill"),
        .init(key: "break-hug", symbol: "heart.fill"),
        .init(key: "break-dance", symbol: "music.note"),
        .init(key: "break-balance", symbol: "figure.mind.and.body"),
        .init(key: "break-bear", symbol: "pawprint.fill"),
        .init(key: "break-yellow", symbol: "sun.max.fill"),
        .init(key: "break-breathe", symbol: "wind"),
        .init(key: "break-hop", symbol: "figure.walk"),
        .init(key: "break-tidy", symbol: "shippingbox.fill"),
        .init(key: "break-listen", symbol: "ear.fill"),
        .init(key: "break-draw", symbol: "pencil.and.scribble"),
        .init(key: "break-book", symbol: "book.fill"),
        .init(key: "break-wiggle", symbol: "hand.raised.fill"),
        .init(key: "break-red", symbol: "circle.hexagongrid.fill"),
        .init(key: "break-soft", symbol: "hand.point.up.left.fill"),
        .init(key: "break-frog", symbol: "hare.fill"),
        .init(key: "break-kind", symbol: "bubble.left.fill"),
        .init(key: "break-doors", symbol: "door.left.hand.open"),
    ]
}

/// What the clock has saved, so closing and reopening the app can't skip a break.
struct BreakRecord: Codable, Equatable {
    /// Seconds of screen time since the last break.
    var used: Double = 0
    /// The last moment the app was counting. A gap longer than a minute counts as a break.
    var lastSeen: Date?
    /// Set while a break is on.
    var breakEndsAt: Date?
    var ideaKey: String?
    /// Ideas not used yet this round, so none repeats until all have had a turn.
    var bag: [String] = []
    var warned = false
}

/// Counts a kid's screen time on this device and calls a break every so often.
/// It follows the device, not the profile, so switching kids doesn't skip one.
/// Pure rules live in `step`, so they can be tested without waiting.
@Observable
@MainActor
final class BreakClock {
    static let shared = BreakClock()

    /// Away this long (app closed or on the profile picker) and the count starts over.
    static let awayResets: TimeInterval = 60
    /// The countdown shows this long before a break, and a show this close to its end is finished first.
    static let warning: TimeInterval = 5 * 60

    // Settings for the kid who is on now.
    private(set) var enabled = false
    private(set) var every: TimeInterval = 20 * 60
    private(set) var length: TimeInterval = 60

    private(set) var record: BreakRecord
    /// Seconds left in the video playing now, set by the player. nil when nothing plays.
    var videoLeft: TimeInterval?
    /// True while a video is actually playing, set by the player. Only this time counts toward a break.
    /// Paused, loading, browsing and picking a show don't count.
    var watching = false
    /// Plays the warning and break clips. Tests swap it out.
    var speak: (String) -> Void = { key in Speaker.shared.say(clip: key) }

    private let defaults: UserDefaults
    private static let storeKey = "breaks.record"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storeKey), let saved = try? JSONDecoder().decode(BreakRecord.self, from: data) {
            record = saved
        } else {
            record = BreakRecord()
        }
    }

    // MARK: What screens show

    var onBreak: Bool { record.breakEndsAt != nil }
    var idea: BreakIdea? { BreakIdea.all.first { $0.key == record.ideaKey } }
    var untilBreak: TimeInterval { max(0, every - record.used) }
    /// The break is due but waits for the end of a show that's nearly over.
    var holding: Bool { enabled && !onBreak && record.used >= every }
    var showsCountdown: Bool { enabled && !onBreak && untilBreak <= Self.warning }

    func breakLeft(at now: Date = Date()) -> TimeInterval {
        guard let end = record.breakEndsAt else { return 0 }
        return max(0, end.timeIntervalSince(now))
    }

    // MARK: Driving it

    /// Called when a kid's profile opens, and again when its settings change.
    func configure(enabled: Bool, everyMinutes: Int, lengthSeconds: Int) {
        self.enabled = enabled
        every = TimeInterval(max(1, everyMinutes) * 60)
        length = TimeInterval(max(10, lengthSeconds))
        #if DEBUG
        // Lets a simulator run reach a break without waiting twenty minutes.
        if let seconds = ProcessInfo.processInfo.environment["MIRU_DEV_BREAK_EVERY"].flatMap(Double.init) { every = seconds }
        #endif
        if !enabled, onBreak { endBreak() }
    }

    /// Called about once a second while a kid profile is on screen and the app is open.
    func tick(now: Date = Date()) {
        // Off screen, the clock only runs while a kid's video is still playing (AirPlay to a TV).
        // Otherwise it never counts or talks behind the lock screen or another app, even though
        // background audio (podcasts) can keep the app running there.
        guard enabled, UIApplication.shared.applicationState == .active || watching else { return }
        let before = record
        let events = Self.step(&record, now: now, every: every, length: length, videoLeft: videoLeft, counting: watching)
        for event in events {
            switch event {
            case .warn: speak("break-soon")
            case .started: if let key = record.ideaKey { speak(key) }
            case .ended: speak("break-over")
            }
        }
        if record != before { save() }
        KeepAwake.set("break", onBreak)
    }

    /// A grown-up skipped the break, or switched breaks off.
    func endBreak() {
        record.breakEndsAt = nil
        record.used = 0
        record.warned = false
        save()
        KeepAwake.set("break", false)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(record) { defaults.set(data, forKey: Self.storeKey) }
    }

    // MARK: The rules

    enum Event: Equatable { case warn, started, ended }

    /// Moves the clock to `now`. Returns what happened, for the voice.
    nonisolated static func step(
        _ record: inout BreakRecord, now: Date, every: TimeInterval, length: TimeInterval, videoLeft: TimeInterval?,
        counting: Bool = true
    ) -> [Event] {
        var events: [Event] = []
        let gap = record.lastSeen.map { now.timeIntervalSince($0) } ?? 0
        record.lastSeen = now

        // Away a minute or more: that was a break of its own.
        if gap >= awayResets {
            // Quietly: nobody needs to hear "break's over" the moment the app opens again.
            record = BreakRecord(lastSeen: now, bag: record.bag)
            return events
        }

        if let end = record.breakEndsAt {
            if !(now < end) {  // not `>=`: it crashed on iOS 27.2 beta (see project notes)
                record.breakEndsAt = nil
                record.used = 0
                record.warned = false
                events.append(.ended)
            }
            return events
        }

        // Only time spent watching counts. Paused or browsing, the clock waits.
        if counting { record.used += max(0, gap) }
        let left = every - record.used
        if left <= warning, !record.warned {
            record.warned = true
            events.append(.warn)
        }
        if left <= 0 {
            // Nearly done with a show: let them finish it first.
            if let videoLeft, videoLeft > 0, videoLeft <= warning { return events }
            record.ideaKey = nextIdea(&record.bag, last: record.ideaKey)
            record.breakEndsAt = now.addingTimeInterval(length)
            events.append(.started)
        }
        return events
    }

    /// Takes the next idea from a shuffled bag. A fresh bag never starts with the one just used.
    nonisolated static func nextIdea(_ bag: inout [String], last: String?) -> String {
        // A bag saved before the ideas changed can hold ones that are gone.
        bag.removeAll { key in !BreakIdea.all.contains { $0.key == key } }
        if bag.isEmpty {
            bag = BreakIdea.all.map(\.key).shuffled()
            if bag.count > 1, bag.last == last { bag.swapAt(0, bag.count - 1) }
        }
        return bag.removeLast()
    }
}
