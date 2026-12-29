import Foundation
import Observation

/// How fast a held rewind or fast-forward moves. It starts slow and speeds up the longer
/// the button is held, like Apple's TV app and Infuse, but on its own: no extra clicks to
/// change speed. At the top speed a two-hour movie goes end to start in about 20 seconds.
enum ScanRamp {
    /// Seconds of video per second of holding, one step per second held.
    static let speeds: [Double] = [4, 8, 16, 32, 64, 128, 256, 512]
    static let stepLength: Double = 1

    static func level(heldFor seconds: Double) -> Int {
        min(speeds.count - 1, max(0, Int(seconds / stepLength)))
    }

    static func speed(heldFor seconds: Double) -> Double { speeds[level(heldFor: seconds)] }

    /// How far the video has moved after holding this long.
    static func distance(heldFor seconds: Double) -> Double {
        guard seconds > 0 else { return 0 }
        var left = seconds, total = 0.0
        for speed in speeds {
            let part = min(left, stepLength)
            total += part * speed
            left -= part
            if left <= 0 { return total }
        }
        return total + left * speeds[speeds.count - 1]
    }

    /// A single short press jumps this far, the same as Apple's player.
    static let skip: Double = 10
    /// Held at least this long, a press becomes a rewind or fast-forward.
    static let holdDelay: Double = 0.35
}

/// How far a thumb on the Siri Remote's touch surface moves a paused video, like Apple's TV
/// app: a slow slide moves finely, a quick one covers a lot. A full-width sweep at an easy
/// pace covers half the video (an hour of a two-hour movie); a slow one about an eighth.
enum ScrubFeel {
    /// Points of sideways movement before a touch counts as scrubbing, so a click on the
    /// edge of the clickpad (which touches it too) never starts one.
    static let startDistance: Double = 40
    /// The touch surface reports about a screen's width of points for a full sweep.
    static let sweep: Double = 1920
    /// Share of the video one full sweep covers at an easy pace.
    static let sweepShare: Double = 0.5
    /// A short video still gets ten minutes of room per sweep, so it isn't jumpy.
    static let minimumSpan: Double = 600

    /// Seconds of video for a slide of `points` at `speed` points a second.
    static func seconds(forPoints points: Double, speed: Double, duration: Double) -> Double {
        let span = max(duration, minimumSpan) * sweepShare
        let pace = min(1.5, max(0.25, abs(speed) / 1500))
        return points / sweep * span * pace
    }
}

/// The remote's left and right on a Miru TV player: a click jumps 10 seconds, holding scans.
/// While it scans the video waits paused and the bar shows where it will land.
/// Paused, a slide on the touch surface scrubs: the picture and bar follow the thumb, a click
/// plays from there, Back goes back to where it was paused, left and right nudge 10 seconds.
@Observable
@MainActor
final class RemoteScan {
    enum Direction { case back, forward }

    /// Set while a held press is moving through the video.
    private(set) var direction: Direction?
    /// Where the video lands when the press lets go.
    private(set) var target: Double = 0
    private(set) var level = 0

    var isScanning: Bool { direction != nil }
    /// Set while a thumb on the touch surface is moving the paused video along its bar.
    private(set) var isScrubbing = false
    /// The bar and clock show `target` rather than the playing time.
    var showsTarget: Bool { isScanning || isScrubbing }
    /// How far the scrub has moved from where it started, in seconds.
    var scrubDistance: Double { isScrubbing ? target - scrubStart : 0 }
    /// "+12:30" or "-3:05", for beside the clock while scrubbing.
    var scrubLabel: String {
        let moved = Int(scrubDistance.rounded())
        let size = abs(moved)
        let words = size >= 3600
            ? String(format: "%d:%02d:%02d", size / 3600, (size % 3600) / 60, size % 60)
            : String(format: "%d:%02d", size / 60, size % 60)
        return (moved < 0 ? "-" : "+") + words
    }
    /// "8×", for the badge beside the bar.
    var speedLabel: String { "\(Int(ScanRamp.speeds[level]))×" }

    @ObservationIgnored private var engine: PlayerEngine?
    @ObservationIgnored private var pressed: Direction?
    @ObservationIgnored private var pressStart = Date.distantPast
    @ObservationIgnored private var lastPress = Date.distantPast
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var startTime: Double = 0
    @ObservationIgnored private var wasPlaying = false
    @ObservationIgnored private var lastSeek = Date.distantPast
    @ObservationIgnored private var scrubStart: Double = 0
    /// Sideways and up-down movement of a touch that hasn't started scrubbing yet.
    @ObservationIgnored private var pendingX: Double = 0
    @ObservationIgnored private var pendingY: Double = 0
    @ObservationIgnored private var lastTouch = Date.distantPast
    /// Called after every jump or scan, so the screen can keep its controls up.
    @ObservationIgnored var onActivity: () -> Void = {}

    /// True for a moment around a real button press. The move command the same press
    /// sends is then left to this, so it doesn't jump twice. A swipe sends no press.
    var handlesMoves: Bool { pressed != nil || Date().timeIntervalSince(lastPress) < 0.6 }

    /// True while scrubbing and for a moment after a touch moved a paused video. The swipe the
    /// focus engine also reports is then ignored, so a scrub doesn't jump 10 seconds or open a panel.
    var touchOwnsMoves: Bool { isScrubbing || Date().timeIntervalSince(lastTouch) < 0.6 }

    func attach(_ engine: PlayerEngine?) {
        if engine !== self.engine { cancel() }
        self.engine = engine
    }

    func pressBegan(_ which: Direction) {
        guard let engine, pressed == nil else { return }
        // Scrubbing: a click nudges the landing spot 10 seconds, the same as Apple's player.
        if isScrubbing {
            nudge(which)
            lastPress = Date()
            return
        }
        pressed = which
        pressStart = Date()
        lastPress = pressStart
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ScanRamp.holdDelay))
            guard let self, !Task.isCancelled, self.pressed == which else { return }
            self.beginScan(which, engine: engine)
            while !Task.isCancelled, self.pressed == which {
                self.tick()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    func pressEnded(_ which: Direction) {
        guard pressed == which else { return }
        pressed = nil
        lastPress = Date()
        holdTask?.cancel()
        holdTask = nil
        if isScanning {
            finishScan()
        } else {
            jump(which)
        }
    }

    /// A swipe, or a press this couldn't see: the plain 10-second jump.
    func jump(_ which: Direction) {
        guard let engine else { return }
        let state = engine.state
        let to = which == .back ? state.time - ScanRamp.skip : state.time + ScanRamp.skip
        engine.seek(to: Self.clamp(to, duration: state.duration))
        onActivity()
    }

    /// Back to the very beginning, playing.
    func restart() {
        cancel()
        engine?.seek(to: 0)
        engine?.play()
        onActivity()
    }

    /// Stops a scan without moving (the player is closing or changing videos).
    func cancel() {
        holdTask?.cancel()
        holdTask = nil
        pressed = nil
        if isScanning, wasPlaying { engine?.play() }
        direction = nil
        level = 0
        isScrubbing = false
        pendingX = 0
        pendingY = 0
    }

    // MARK: Scrubbing with the touch surface

    /// The thumb moved on the touch surface. Only a paused video scrubs; while it plays,
    /// swipes keep doing what they did (the player's 10-second jump).
    func dragged(x: Double, y: Double, speed: Double) {
        guard let engine, !isScanning, pressed == nil else { return }
        let state = engine.state
        if !isScrubbing {
            guard !state.isPlaying, state.duration > 0 else {
                pendingX = 0
                pendingY = 0
                return
            }
            lastTouch = Date()
            pendingX += x
            pendingY += y
            // Mostly sideways, and far enough that it isn't a click on the clickpad's edge.
            guard abs(pendingX) >= ScrubFeel.startDistance, abs(pendingX) > abs(pendingY) else { return }
            isScrubbing = true
            scrubStart = state.time
            target = state.time
            move(by: ScrubFeel.seconds(forPoints: pendingX, speed: speed, duration: state.duration), seekNow: false)
            pendingX = 0
            pendingY = 0
            return
        }
        lastTouch = Date()
        move(by: ScrubFeel.seconds(forPoints: x, speed: speed, duration: state.duration), seekNow: false)
    }

    /// The thumb lifted. The scrub stays put until a click plays it or Back cancels it.
    func dragEnded() {
        pendingX = 0
        pendingY = 0
        if isScrubbing {
            lastTouch = Date()
            // Land the picture exactly where the bar says.
            engine?.seek(to: target)
        }
    }

    /// A click or Play while scrubbing: play from the spot on the bar.
    func commitScrub() {
        guard isScrubbing, let engine else { return }
        isScrubbing = false
        lastTouch = Date()
        engine.seek(to: target)
        engine.play()
        onActivity()
    }

    /// Back while scrubbing: return to where the video was paused.
    func cancelScrub() {
        guard isScrubbing, let engine else { return }
        isScrubbing = false
        lastTouch = Date()
        target = scrubStart
        engine.seek(to: scrubStart)
        onActivity()
    }

    private func nudge(_ which: Direction) {
        move(by: which == .back ? -ScanRamp.skip : ScanRamp.skip, seekNow: true)
    }

    private func move(by seconds: Double, seekNow: Bool) {
        guard let engine else { return }
        target = Self.clamp(target + seconds, duration: engine.state.duration)
        // Move the picture along too, a few times a second, so it shows where it is.
        if seekNow || Date().timeIntervalSince(lastSeek) > 0.25 {
            lastSeek = Date()
            engine.seek(to: target)
        }
        onActivity()
    }

    private func beginScan(_ which: Direction, engine: PlayerEngine) {
        wasPlaying = engine.state.isPlaying
        startTime = engine.state.time
        target = startTime
        level = 0
        direction = which
        engine.pause()
        onActivity()
    }

    private func tick() {
        guard let engine, let direction else { return }
        let held = Date().timeIntervalSince(pressStart) - ScanRamp.holdDelay
        let moved = ScanRamp.distance(heldFor: held)
        target = Self.clamp(direction == .back ? startTime - moved : startTime + moved, duration: engine.state.duration)
        level = ScanRamp.level(heldFor: held)
        // Move the picture along too, a few times a second, so it shows where it is.
        if Date().timeIntervalSince(lastSeek) > 0.3 {
            lastSeek = Date()
            engine.seek(to: target)
        }
        onActivity()
    }

    private func finishScan() {
        guard let engine else { direction = nil; return }
        engine.seek(to: target)
        if wasPlaying || target <= 0 { engine.play() }
        direction = nil
        level = 0
        onActivity()
    }

    /// Never past the start, and a few seconds short of the end so the video doesn't finish by accident.
    nonisolated static func clamp(_ seconds: Double, duration: Double) -> Double {
        let end = duration > 0 ? max(0, duration - 3) : max(0, seconds)
        return min(max(0, seconds), end)
    }
}
