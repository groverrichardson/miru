import Foundation

/// The captions a title has, as the tuner sees them.
struct CaptionTrack: Equatable, Sendable, Identifiable {
    /// Plex's number for it.
    let id: Int
    /// Position inside the video file. Nil for a separate file.
    var index: Int?
    /// Where a separate file is read from.
    var url: URL?
    var forced = false
    /// Made or lined up by Miru before, on any device.
    var byMiru = false
    /// Plex downloaded it, so it may be taken off again when it turns out to be wrong.
    var downloaded = false
}

/// One video whose captions are to be checked.
struct CaptionJob: Sendable {
    let ratingKey: String
    /// The same for the same file on every device: Plex's path for it.
    let file: String
    let url: URL
    let duration: Double
    /// Megabits a second. A heavy file isn't read twice at once.
    var mbps: Double = 0
    var tracks: [CaptionTrack] = []
    /// The one that's showing.
    var chosen: Int?
    /// Somebody picked it by hand. It's never swapped for another, only lined up.
    var picked = false
}

/// What to do about the captions.
enum CaptionAnswer: Equatable {
    /// They're right, or there's no telling. They stay as they are.
    case leave
    /// Another track is the right one, and it lines up as it is.
    case use(Int)
    /// These lines, drawn by the app. `made` when they come from the speech and not from a file.
    case draw([SubtitleCue], made: Bool)
    /// A track inside the file, this many seconds later (+) or earlier (-).
    case delay(Int, Double)
}

/// Listens to a stretch of a video. Tests have one that remembers what was said.
protocol CaptionListening: Sendable {
    func ready() async -> Bool
    /// What was said, and the lines of the captions inside the file along the way. Stops when the task is cancelled.
    func listen(to url: URL, at start: Double, for length: Double) async throws -> (heard: HeardPiece, lines: [Int: [SubtitleCue]])
}

/// Reads the sound from the server and listens to it here.
actor CaptionListener: CaptionListening {
    private var reader: (url: URL, reader: SoundReader)?

    func ready() async -> Bool { await SpeechEar.shared.ready() }

    func listen(to url: URL, at start: Double, for length: Double) async throws -> (heard: HeardPiece, lines: [Int: [SubtitleCue]]) {
        if reader?.url != url { reader = (url, SoundReader(url: url)) }
        let sounds = reader!.reader
        do {
            let sound = try await withTaskCancellationHandler {
                try await sounds.piece(at: start, length: length)
            } onCancel: { sounds.cancel() }
            return (try await SpeechEar.shared.words(in: sound), sound.lines)
        } catch {
            // A reader that was stopped can't go on. The next piece opens the file again.
            reader = nil
            throw error
        }
    }
}

/// Where caption files are read, looked for and kept. Plex, or a pretend one in tests.
protocol CaptionShelving: Sendable {
    func lines(of track: CaptionTrack) async -> [SubtitleCue]?
    /// Has Plex fetch files found online, one at a time, until `fits` says yes. The ones that don't are taken off again.
    func online(_ job: CaptionJob, fits: @Sendable ([SubtitleCue]) async -> Bool) async -> (track: CaptionTrack, lines: [SubtitleCue])?
    /// Keeps lines with the title for every device.
    func keep(_ lines: [SubtitleCue], for job: CaptionJob, made: Bool) async
}

/// Checks the captions of what's playing against what is being said, and gets them right without anybody asking
///. It reads the sound on its own, never through the player, and only while the player has all
/// it needs. Not sure means nothing changes.
@MainActor
final class CaptionTuner {
    /// What the player is doing, asked for again and again.
    struct Player {
        var time: () -> Double
        /// Playing or paused with enough in hand, not waiting for the server.
        var steady: () -> Bool
    }

    /// How the tuner is timed. Tests don't wait.
    struct Pace {
        /// How long the player has to go well before the first piece, and before each one after it.
        var settle = 2.5, again = 0.9, look = 0.3, backOff = 30.0, between = 20.0, follow = 30.0
    }

    nonisolated static let piece = 20.0
    /// Two readers of a file heavier than this could be too much for the drive.
    static let heaviest = 25.0
    /// A made caption track is kept for everybody once this much of the video was listened to.
    static let wholeEnough = 0.97

    private let ear: CaptionListening
    private let shelf: CaptionShelving
    private let notes: CaptionNotes
    private let pace: Pace
    private var running: Task<Void, Never>?

    init(shelf: CaptionShelving, ear: CaptionListening = CaptionListener(), notes: CaptionNotes = .shared, pace: Pace = Pace()) {
        (self.shelf, self.ear, self.notes, self.pace) = (shelf, ear, notes, pace)
    }

    func stop() {
        running?.cancel()
        running = nil
    }

    /// Starts over for this video. `show` can be called more than once, as it learns more.
    func start(_ job: CaptionJob, player: Player, show: @escaping (CaptionAnswer) -> Void) {
        stop()
        running = Task { await self.run(job, player: player, show: show) }
    }

    /// Gets the next show's answer ready while this one plays, so its captions are right from its first line.
    func prepare(_ job: CaptionJob, player: Player) async {
        guard notes.answer(for: job) == nil else { return }
        await run(job, player: Player(time: { 0 }, steady: player.steady), ahead: true) { _ in }
    }

    // MARK: Working it out

    func run(_ job: CaptionJob, player: Player, ahead: Bool = false, show: @escaping (CaptionAnswer) -> Void) async {
        guard job.duration > 60, job.mbps <= Self.heaviest else { return }
        // Worked out before, here or on another device.
        if let track = job.tracks.first(where: { $0.id == job.chosen }), track.byMiru { return }
        if let known = notes.answer(for: job) {
            show(known)
            if case .draw(_, made: true) = known {} else { return }
        }
        guard await ear.ready(), await settled(player, for: pace.settle) else { return }

        var pieces: [HeardPiece] = []
        var inside: [Int: [SubtitleCue]] = [:]
        var files: [Int: [SubtitleCue]] = [:]
        let candidates = job.picked ? job.tracks.filter { $0.id == job.chosen } : job.tracks.filter { !$0.byMiru }
        for track in candidates where track.index == nil {
            if let lines = await shelf.lines(of: track), !lines.isEmpty { files[track.id] = lines }
        }
        func lines(of track: CaptionTrack) -> [SubtitleCue]? { track.index.map { inside[$0] ?? [] } ?? files[track.id] }

        func hear(at time: Double) async -> Bool {
            guard let got = await listen(job, at: time, player: player) else { return false }
            pieces.append(got.heard)
            for (index, more) in got.lines { inside[index, default: []] += more }
            return true
        }

        /// The track that has what's being said, and how it lines up.
        func right() -> (track: CaptionTrack, up: CaptionLineUp, lines: [SubtitleCue])? {
            let fits = candidates.compactMap { track -> (track: CaptionTrack, up: CaptionLineUp, lines: [SubtitleCue])? in
                guard let lines = lines(of: track), !lines.isEmpty, let up = CaptionLineUp.work(pieces, lines) else { return nil }
                return (track, up, lines)
            }
            guard let best = fits.max(by: { $0.up.score < $1.up.score }) else { return nil }
            // The one that's showing stays unless another is clearly better.
            if let showing = fits.first(where: { $0.track.id == job.chosen }), showing.up.score > best.up.score - 0.15 { return showing }
            return best
        }

        func answer(_ found: (track: CaptionTrack, up: CaptionLineUp, lines: [SubtitleCue])) -> CaptionAnswer {
            // Of the captions inside the file only what passed by is known. They run as long as the video.
            let ends = found.track.index == nil ? (found.lines[0].start, found.lines[found.lines.count - 1].end) : (0, job.duration)
            if found.up.isFine(from: ends.0, to: ends.1) { return found.track.id == job.chosen ? .leave : .use(found.track.id) }
            if found.track.index != nil {
                // The player can only move them all by the same. At quite another speed that's wrong again within a minute.
                guard found.up.speed == 1 || found.up.drifts else { return .leave }
                return .delay(found.track.id, ((found.up.off(at: player.time()) - CaptionEar.natural) * 10).rounded() / 10)
            }
            return .draw(found.up.moved(found.lines), made: false)
        }

        if !candidates.isEmpty {
            // Right here first, so what's on the screen is right within seconds. Quiet scenes need another try.
            var tries = 0, wait = 0.0
            var at = ahead ? min(90, job.duration * 0.1) : player.time() + 1
            while tries < 6, !Task.isCancelled {
                tries += 1
                guard await hear(at: min(at, job.duration - Self.piece - 1)) else { return }
                if right() != nil { break }
                // Enough was said, twice, and no file has it.
                if pieces.filter({ $0.words.count >= CaptionEar.wordsNeeded }).count >= 2 { break }
                at = max(pieces.last!.start + Self.piece + wait, ahead ? 0 : player.time() + 1)
                wait += 20
                if at > job.duration - Self.piece { break }
            }
            guard !Task.isCancelled else { return }
            if var found = right() {
                var said = answer(found)
                show(said)
                // Then somewhere else in the video, to see whether the file runs at another speed or was made for another cut.
                for spot in Self.checks(pieces, duration: job.duration) {
                    try? await Task.sleep(for: .seconds(pace.between))
                    guard !Task.isCancelled else { return }
                    guard await hear(at: spot) else { break }
                }
                for _ in 0..<4 {
                    guard let now = right(), let gap = now.up.gap, await hear(at: (gap.from + gap.to - Self.piece) / 2) else { break }
                }
                if right()?.up.drifts == true {
                    for spot in CaptionLineUp.nearTheEnds { guard await hear(at: spot * job.duration) else { break } }
                }
                guard !Task.isCancelled else { return }
                if let now = right() {
                    found = now
                    let final = answer(found)
                    if final != said { said = final; show(final) }
                }
                if case .delay = said, found.up.drifts {
                    // One delay isn't right for the whole video, so it isn't kept. It follows along.
                    while !ahead, !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(pace.follow))
                        guard !Task.isCancelled else { return }
                        if case .delay(_, let was) = said, case .delay(let id, let now) = answer(found), abs(now - was) >= 0.3 { said = .delay(id, now); show(said) }
                    }
                    return
                }
                notes.keep(said, for: job)
                // Other devices may not be able to listen. A file that isn't the one they'd show gets a copy they will.
                guard !job.picked, pieces.count >= 3 else { return }
                if case .draw(let lines, _) = said { await shelf.keep(lines, for: job, made: false) }
                if case .use = said, found.track.index == nil { await shelf.keep(found.lines, for: job, made: false) }
                return
            }
            // His own pick stays, right or wrong. So does everything when too little was said to be sure.
            guard !job.picked, Self.surelyWrong(pieces, candidates.compactMap(lines)) else { return }
        }
        guard !job.picked else { return }
        await make(job, player: player, ahead: ahead, heard: pieces, show: show)
    }

    /// Far apart from what was heard, where people are likely to be talking.
    nonisolated static func checks(_ pieces: [HeardPiece], duration: Double) -> [Double] {
        [0.2, 0.5, 0.8].map { $0 * duration }.filter { spot in pieces.allSatisfy { abs($0.start - spot) > 180 } }.suffix(2)
    }

    /// Loud music scores as badly as somebody else's captions, so it takes two stretches with plenty of clear words.
    nonisolated static func surelyWrong(_ pieces: [HeardPiece], _ files: [[SubtitleCue]]) -> Bool {
        let clear = pieces.filter { SpokenCaptions.goodEnough($0.words) && $0.words.count >= CaptionEar.wordsNeeded }
        guard clear.count >= 2 else { return false }
        return files.allSatisfy { CaptionEar.fit(clear, CaptionEar.words(of: $0)).isWrong || $0.isEmpty }
    }

    // MARK: Nothing fits

    /// Captions from the speech, right away and a little ahead of the picture, while Plex is asked for a file online.
    private func make(_ job: CaptionJob, player: Player, ahead: Bool, heard: [HeardPiece], show: @escaping (CaptionAnswer) -> Void) async {
        var words = notes.words(for: job)
        for piece in heard { words.add(piece) }
        var search: Task<[SubtitleCue]?, Never>?
        defer { search?.cancel() }
        var bad = 0, shown = 0
        while !Task.isCancelled {
            // A file somebody wrote beats what was heard.
            if search == nil, !notes.nothingOnline(for: job), words.clear.count >= 2 {
                let pieces = words.clear
                search = Task { [shelf, notes] in
                    let found = await shelf.online(job) { CaptionEar.fit(pieces, CaptionEar.words(of: $0)).isRight }
                    guard let found, let up = CaptionLineUp.work(pieces, found.lines) else {
                        if !Task.isCancelled { notes.noteNothingOnline(for: job) }
                        return nil
                    }
                    let fine = up.isFine(from: found.lines[0].start, to: found.lines[found.lines.count - 1].end)
                    let lines = fine ? found.lines : up.moved(found.lines)
                    if !fine { await shelf.keep(lines, for: job, made: false) }
                    return lines
                }
                Task { [weak self] in
                    guard let lines = await search?.value, let self, !Task.isCancelled else { return }
                    self.foundOnline[job.file] = lines
                }
            }
            if let lines = foundOnline.removeValue(forKey: job.file) {
                notes.keep(.draw(lines, made: false), for: job)
                show(.draw(lines, made: false))
                return
            }
            let now = ahead ? 0 : player.time()
            guard let next = words.nextGap(from: now, upTo: min(now + (ahead ? 60 : 90), job.duration)) else {
                if words.covered(of: job.duration) >= Self.wholeEnough {
                    notes.keep(words, for: job)
                    if search == nil || notes.nothingOnline(for: job) { await shelf.keep(words.cues, for: job, made: true); return }
                }
                if ahead { break }
                try? await Task.sleep(for: .seconds(min(5, pace.between)))
                continue
            }
            // A short one first, so the first lines are up quickly.
            let length = shown == 0 && !ahead ? 12.0 : 28.0
            guard let got = await listen(job, at: next, player: player, length: length) else { break }
            // The sound can end a little before the picture. That stretch is done too, or it would be asked for forever.
            words.add(HeardPiece(start: got.heard.start, length: max(got.heard.length, min(length, job.duration - next)), words: got.heard.words))
            notes.keep(words, for: job)
            // Mumbling, crowds and singing come out as nonsense. Better nothing than that.
            bad = got.heard.words.count < 8 || SpokenCaptions.goodEnough(got.heard.words) ? 0 : bad + 1
            if bad >= 4 { break }
            let cues = words.cues
            if cues.count != shown { shown = cues.count; show(.draw(cues, made: true)) }
        }
    }

    private var foundOnline: [String: [SubtitleCue]] = [:]

    // MARK: Staying out of the player's way

    /// The player has been going well for a few seconds.
    private func settled(_ player: Player, for long: Double) async -> Bool {
        var since = 0.0
        while !Task.isCancelled {
            since = player.steady() ? since + pace.look : 0
            if since > 0, since >= long { return true }
            try? await Task.sleep(for: .seconds(pace.look))
        }
        return false
    }

    /// Listens to one stretch. The moment the player has to wait for the server, this lets go and waits its turn.
    /// Nil when it keeps getting in the way, or the sound can't be read.
    private func listen(_ job: CaptionJob, at start: Double, player: Player, length: Double = piece) async -> (heard: HeardPiece, lines: [Int: [SubtitleCue]])? {
        for attempt in 0..<3 {
            guard await settled(player, for: attempt == 0 ? min(pace.again, pace.settle) : pace.settle) else { return nil }
            let ear = ear, look = pace.look
            let reading = Task { try? await ear.listen(to: job.url, at: max(0, start), for: length) }
            var gaveWay = false
            let watching = Task { @MainActor in
                while !Task.isCancelled {
                    if !player.steady() { gaveWay = true; reading.cancel(); return }
                    try? await Task.sleep(for: .seconds(look))
                }
            }
            let got = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            watching.cancel()
            #if DEBUG
            NSLog("[captions] listened at %.0f: %d words, player at %.1f%@", start, got?.heard.words.count ?? -1, player.time(), gaveWay ? ", gave way" : "")
            #endif
            guard !Task.isCancelled else { return nil }
            if let got { return got }
            guard gaveWay, attempt < 2 else { return nil }
            try? await Task.sleep(for: .seconds(pace.backOff))
        }
        return nil
    }
}
