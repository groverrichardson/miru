import Foundation

/// Tells whether a playing video is really moving on screen. A player's clock and sound can run on
/// while its picture stands still, so the clock alone isn't enough.
struct PictureWatch {
    enum Fault: Equatable {
        /// The clock runs, the picture doesn't change.
        case frozen
        /// Nothing runs: no clock, no picture.
        case stalled
    }

    /// Long enough that a cut to a still scene doesn't count.
    static let frozenAfter: TimeInterval = 3
    /// When the player says it is drawing frames but they are all the same, it may be a still scene.
    static let stillSceneAfter: TimeInterval = 10
    /// The same, when this player's picture hasn't moved even once.
    static let neverMovedAfter: TimeInterval = 5
    static let stalledAfter: TimeInterval = 12

    private var time: Double?
    private var mark: Int?
    private var clockMoved = Date.distantPast
    private var pictureMoved = Date.distantPast
    private var hasMoved = false

    /// One look, about twice a second. `mark` changes with every new frame, nil when it can't be told.
    /// `rate` is the frames a second the player says it is showing, nil when it doesn't say.
    mutating func look(time: Double, mark: Int?, rate: Float?, now: Date = Date()) -> Fault? {
        guard self.time != nil else {
            self.time = time
            self.mark = mark
            clockMoved = now
            pictureMoved = now
            return nil
        }
        if mark != self.mark {
            hasMoved = hasMoved || self.mark != nil
            pictureMoved = now
        } else if mark == nil, (rate ?? 0) >= 1 {
            // The frame can't be read here, so the player's own count has to do.
            hasMoved = true
            pictureMoved = now
        }
        if time != self.time {
            // Coming out of a wait, the picture gets its full time again.
            if now.timeIntervalSince(clockMoved) > 1.5 { pictureMoved = now }
            clockMoved = now
        }
        self.time = time
        self.mark = mark
        if now.timeIntervalSince(clockMoved) > Self.stalledAfter { return .stalled }
        guard mark != nil || rate != nil, now.timeIntervalSince(clockMoved) < 1.5 else { return nil }
        let still = now.timeIntervalSince(pictureMoved)
        let allowed = (rate ?? 0) < 1 ? Self.frozenAfter : hasMoved ? Self.stillSceneAfter : Self.neverMovedAfter
        return still > allowed ? .frozen : nil
    }
}
