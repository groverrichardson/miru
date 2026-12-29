import UIKit

/// Keeps the screen from dimming and locking while anything needs it on, like a playing video
/// or a kid's break. Each one asks under its own name, so one letting go can't switch off another.
@MainActor
enum KeepAwake {
    private static var reasons: Set<String> = []

    static func set(_ reason: String, _ on: Bool) {
        if on { reasons.insert(reason) } else { reasons.remove(reason) }
        UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
    }
}

/// Whether somebody was still watching while Miru wasn't in front: the video was floating in a corner
/// or playing on another screen. A player that was only left open doesn't count.
@MainActor
enum AwayVideo {
    enum Place { case floating, otherScreen }
    private static var on: Set<Place> = []
    private static var endedAt: Date?

    /// Coming back closes a floating video a moment before Miru is in front again, so that still counts.
    static var wasOn: Bool { wasOn(at: Date()) }

    static func wasOn(at now: Date) -> Bool { !on.isEmpty || endedAt.map { now.timeIntervalSince($0) < 5 } ?? false }

    static func set(_ place: Place, _ playing: Bool, at now: Date = Date()) {
        if playing { on.insert(place) } else if on.remove(place) != nil { endedAt = now }
    }
}
