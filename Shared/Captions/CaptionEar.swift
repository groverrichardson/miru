import Foundation

/// A word somebody said, and when, in seconds from the start of the video.
struct HeardWord: Equatable, Codable, Sendable {
    let text: String
    let start: Double
    let end: Double
    /// 0 to 1. How sure the listener is.
    var confidence: Double = 1

    /// Only letters and digits, so "Don't!" and "dont" are the same word.
    var plain: String { CaptionEar.plain(text) }
}

/// A short stretch of the sound that was listened to.
struct HeardPiece: Equatable, Sendable {
    let start: Double
    let length: Double
    let words: [HeardWord]
    var middle: Double { start + length / 2 }
}

/// Compares what is being said with the lines of a caption file: whether it is the right file, and how far off
/// its times are.
enum CaptionEar {
    /// The files' speeds that turn up: made for 25, 24 or 23.976 frames a second and played at another.
    static let speeds: [Double] = {
        let ups = [25 / 23.976, 25 / 24.0, 24 / 23.976]
        return [1] + ups + ups.map { 1 / $0 }
    }()

    /// This share of the words heard has to be in the file, at the right time. Right files got 42% or more even with
    /// loud music or somebody talking over them, wrong ones never over 17%.
    static let enough = 0.4
    /// Under this the file is somebody else's words. Loud music can score this low too, so one bad piece says nothing.
    static let tooFew = 0.2
    /// Fewer words than this say nothing either way.
    static let wordsNeeded = 20
    /// Captions usually come up this much after the word is heard. Files that are fine sit here.
    static let natural = -0.15
    /// Off by less than this and nobody notices. It stays as it is.
    static let fine = 0.45
    /// How much tighter the pieces have to sit before a speed a thousandth away is believed.
    static let tighter = 0.7

    static func plain(_ word: String) -> String {
        String(String.UnicodeScalarView(word.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// One word of the caption file, with about when it's said.
    struct Spoken: Equatable, Sendable { let word: String, at: Double }

    /// The words of the lines. Notes like [door slams], (sighs) and "MOM:" aren't said out loud.
    static func words(of cues: [SubtitleCue]) -> [Spoken] {
        var all: [Spoken] = []
        for cue in cues {
            let said = cue.text
                .replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"(?m)^[-\s]*[A-Z][A-Z .'0-9]+:"#, with: " ", options: .regularExpression)
            let parts = said.split(whereSeparator: \.isWhitespace)
            let letters = Double(max(parts.reduce(0) { $0 + $1.count + 1 }, 1))
            var before = 0.0
            for part in parts {
                let word = plain(String(part))
                if !word.isEmpty { all.append(Spoken(word: word, at: cue.start + (cue.end - cue.start) * before / letters)) }
                before += Double(part.count + 1)
            }
        }
        return all.sorted { $0.at < $1.at }
    }

    /// Where a file's times belong: heard = speed × written + shift.
    struct Fit: Equatable, Sendable {
        var speed: Double = 1
        var shift: Double = 0
        /// The share of the heard words found in the file at the right time.
        var score: Double = 0
        var words = 0

        var isRight: Bool { score >= CaptionEar.enough && words >= CaptionEar.wordsNeeded }
        var isWrong: Bool { score < CaptionEar.tooFew && words >= CaptionEar.wordsNeeded * 2 }
        func time(_ written: Double) -> Double { speed * written + shift }
    }

    /// Finds the speed and shift that most of the words agree on.
    static func fit(_ pieces: [HeardPiece], _ file: [Spoken], speeds: [Double] = speeds) -> Fit {
        let heard = pieces.map { $0.words.map { (word: $0.plain, at: $0.start) }.filter { !$0.word.isEmpty } }
        let total = heard.reduce(0) { $0 + $1.count }
        guard total > 0, file.count > 1 else { return Fit(words: total) }
        // Two words in a row, said once or a few times in the whole file, are the landmarks.
        var places: [String: [Double]] = [:]
        for i in 0..<(file.count - 1) { places[file[i].word + " " + file[i + 1].word, default: []].append(file[i].at) }
        var marks: [(heard: Double, written: Double, weight: Double, piece: Int)] = []
        for (n, piece) in heard.enumerated() where piece.count > 1 {
            for i in 0..<(piece.count - 1) {
                guard let found = places[piece[i].word + " " + piece[i + 1].word], found.count <= 6 else { continue }
                marks += found.map { (piece[i].at, $0, 1 / Double(found.count), n) }
            }
        }
        guard !marks.isEmpty else { return Fit(words: total) }
        var best = (votes: 0.0, speed: 1.0, shift: 0.0)
        for speed in speeds {
            var votes: [Int: Double] = [:]
            for mark in marks {
                let bin = Int(((mark.heard - speed * mark.written) * 2).rounded())
                votes[bin, default: 0] += mark.weight
                votes[bin - 1, default: 0] += mark.weight / 2
                votes[bin + 1, default: 0] += mark.weight / 2
            }
            // The plain speed is tried first and only a clearly better one takes over.
            if let top = votes.max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), top.value > best.votes * 1.02 {
                best = (top.value, speed, Double(top.key) / 2)
            }
        }
        /// The shift most landmarks agree on at this speed, and how far a typical piece is from it.
        func settle(_ speed: Double, from rough: Double) -> (shift: Double, apart: Double) {
            var shift = rough
            for _ in 0..<3 {
                guard let middle = median(marks.map { $0.heard - speed * $0.written }.filter { abs($0 - shift) < 1.5 }) else { break }
                shift = middle
            }
            // Word by word people's timing hides it. The middle of each piece holds still.
            var apart = 0.0, count = 0.0
            for (_, own) in Dictionary(grouping: marks, by: \.piece) {
                let offs = own.map { $0.heard - speed * $0.written - shift }.filter { abs($0) < 1.5 }
                guard offs.count >= 3, let middle = median(offs) else { continue }
                apart += abs(middle)
                count += 1
            }
            return (shift, count > 1 ? apart / count : 1.5)
        }
        // Two of the speeds are only a thousandth apart. Over one show that's about a second, which the votes can't tell
        // from people's own timing (The Powerpuff Girls was called off when it was right). The plainer one stays unless
        // the pieces sit clearly tighter on the other.
        let middle = median(marks.map(\.written)) ?? 0
        let close = speeds.filter { abs($0 / best.speed - 1) < 0.002 }
        var speed = close.contains(1) ? 1 : best.speed
        var (shift, apart) = settle(speed, from: best.shift + (best.speed - speed) * middle)
        for other in close where other != speed {
            let its = settle(other, from: best.shift + (best.speed - other) * middle)
            if its.apart < apart * tighter { (speed, shift, apart) = (other, its.shift, its.apart) }
        }
        var fit = Fit(speed: speed, shift: shift, words: total)
        fit.score = Double(found(heard, file, fit)) / Double(total)
        return fit
    }

    /// How many heard words are in the file within a little over a second of when it says.
    private static func found(_ heard: [[(word: String, at: Double)]], _ file: [Spoken], _ fit: Fit, window: Double = 1.2) -> Int {
        var used = Set<Int>()
        var count = 0
        for (word, at) in heard.joined() {
            let from = (at - fit.shift - window) / fit.speed, to = (at - fit.shift + window) / fit.speed
            var i = firstIndex(in: file, notBefore: from)
            while i < file.count, file[i].at <= to {
                if file[i].word == word, !used.contains(i) { used.insert(i); count += 1; break }
                i += 1
            }
        }
        return count
    }

    private static func firstIndex(in file: [Spoken], notBefore time: Double) -> Int {
        var low = 0, high = file.count
        while low < high {
            let mid = (low + high) / 2
            if file[mid].at < time { low = mid + 1 } else { high = mid }
        }
        return low
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

/// What has been worked out about one caption file on one video. Grows with every piece that's listened to.
struct CaptionLineUp: Equatable, Sendable {
    /// One place in the video where the captions are known to line up.
    struct Anchor: Equatable, Sendable {
        /// When it was heard.
        let at: Double
        /// What to add to `speed × written` around there.
        let shift: Double
    }

    var speed = 1.0
    var anchors: [Anchor] = []
    var score = 0.0

    /// Works from any one piece. More of them settle the speed, and show a file made for a longer or shorter version.
    static func work(_ pieces: [HeardPiece], _ cues: [SubtitleCue]) -> CaptionLineUp? {
        let file = CaptionEar.words(of: cues)
        // With pieces close together the speed can't be told, so it's taken as normal until it can.
        let spread = (pieces.map(\.middle).max() ?? 0) - (pieces.map(\.middle).min() ?? 0)
        let whole = CaptionEar.fit(pieces, file, speeds: spread < 240 ? [1] : CaptionEar.speeds)
        // One piece on its own, for the speed the whole settled on.
        func alone(_ speed: Double) -> [(piece: HeardPiece, fit: CaptionEar.Fit)] {
            pieces.map { ($0, CaptionEar.fit([$0], file, speeds: [speed])) }.filter(\.1.isRight)
        }
        if whole.isRight {
            let near = alone(whole.speed).map { Anchor(at: $0.piece.middle, shift: $0.fit.shift) }
            let agree = near.allSatisfy { abs($0.shift - whole.shift) < 0.8 }
            return CaptionLineUp(speed: whole.speed, anchors: agree || near.isEmpty ? [Anchor(at: 0, shift: whole.shift)] : near, score: whole.score)
        }
        // Lines up in parts only: made for another cut, or for another speed that one stretch can't show.
        let parts = alone(1)
        guard !parts.isEmpty else { return nil }
        let words = pieces.reduce(0) { $0 + $1.words.count }
        // A file that fits here and nowhere else is still the wrong one.
        guard parts.reduce(0, { $0 + $1.fit.words }) * 2 >= words || parts.count >= 2 else { return nil }
        return CaptionLineUp(speed: 1, anchors: parts.map { Anchor(at: $0.piece.middle, shift: $0.fit.shift) }.sorted { $0.at < $1.at },
                             score: parts.map(\.fit.score).reduce(0, +) / Double(parts.count))
    }

    /// The shift around a moment of the video: the nearest place that was listened to.
    func shift(at time: Double) -> Double {
        anchors.min { abs($0.at - time) < abs($1.at - time) }?.shift ?? 0
    }

    /// Two neighbouring places that don't agree, with room between them to listen again and find where it changes.
    var gap: (from: Double, to: Double)? {
        for (a, b) in zip(anchors, anchors.dropFirst()) where abs(a.shift - b.shift) > 0.8 && b.at - a.at > 90 { return (a.at, b.at) }
        return nil
    }

    /// Runs a thousandth fast or slow. Three pieces sometimes say so about captions that are right, so it takes a listen
    /// near both ends before it's believed. One real episode starts right and ends 1.7 s late.
    var drifts: Bool { speed != 1 && abs(speed - 1) < 0.002 }
    static let nearTheEnds = [0.05, 0.93]

    /// How much later (+) the words are said than the file has them, at a moment of the video.
    func off(at time: Double) -> Double { time - (time - shift(at: time)) / speed }

    /// Nothing needs moving: close enough to where good captions sit.
    func isFine(from first: Double, to last: Double) -> Bool {
        anchors.allSatisfy { anchor in
            [first, last].allSatisfy { abs((speed - 1) * $0 + anchor.shift - CaptionEar.natural) < CaptionEar.fine }
        }
    }

    /// The lines at the times they're said.
    func moved(_ cues: [SubtitleCue]) -> [SubtitleCue] {
        let moved = cues.map { cue -> SubtitleCue in
            let rough = speed * cue.start + shift(at: speed * cue.start)
            let by = shift(at: rough) - CaptionEar.natural
            return SubtitleCue(start: max(0, speed * cue.start + by), end: max(0.1, speed * cue.end + by), text: cue.text)
        }.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        return moved
    }
}

/// Captions made from what was heard, for a title that has none.
enum SpokenCaptions {
    static let longestLine = 40
    static let longestCue = 80

    /// Whether the listener was sure enough to put its words on the screen.
    static func goodEnough(_ words: [HeardWord]) -> Bool {
        guard words.count >= 8 else { return false }
        return words.reduce(0) { $0 + $1.confidence } / Double(words.count) >= 0.7
    }

    /// Splits at the end of a sentence, a pause, or when two lines are full.
    static func cues(from words: [HeardWord]) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        var line: [HeardWord] = []
        func finish(before next: Double?) {
            guard let first = line.first, let last = line.last else { return }
            let text = line.map(\.text).joined(separator: " ")
            // Up long enough to read, never over the next one.
            let wanted = max(last.end + 0.3, first.start + max(1, Double(text.count) / 17))
            cues.append(SubtitleCue(start: first.start, end: min(wanted, next.map { max(last.end, $0 - 0.05) } ?? wanted), text: wrap(text)))
            line = []
        }
        for word in words {
            if let last = line.last, let first = line.first {
                let length = line.reduce(0) { $0 + $1.text.count + 1 } + word.text.count
                let ended = last.text.last.map { ".?!".contains($0) } ?? false
                if word.start - last.end > 0.8 || length > longestCue || word.end - first.start > 6 || (ended && length > 24) { finish(before: word.start) }
            }
            line.append(word)
        }
        finish(before: nil)
        return cues
    }

    /// Two lines of about the same length.
    static func wrap(_ text: String) -> String {
        guard text.count > longestLine else { return text }
        let words = text.split(separator: " ").map(String.init)
        var best = (difference: Int.max, at: 1)
        for at in 1..<max(words.count, 2) {
            let top = words[..<min(at, words.count)].joined(separator: " ").count
            let difference = abs(text.count - 2 * top)
            if difference < best.difference { best = (difference, at) }
        }
        guard words.count > 1 else { return text }
        return words[..<best.at].joined(separator: " ") + "\n" + words[best.at...].joined(separator: " ")
    }

    /// Adds a newly heard piece to the words so far. Pieces overlap a little, so a word isn't cut in half between them.
    static func join(_ old: [HeardWord], _ new: HeardPiece) -> [HeardWord] {
        let cut = new.start + (old.last.map { $0.end > new.start ? min(1, ($0.end - new.start) / 2) : 0 } ?? 0)
        let after = new.start + new.length
        return old.filter { $0.start < cut } + new.words.filter { $0.start >= cut } + old.filter { $0.start >= after }
    }
}

extension SubtitleParser {
    /// The lines as an SRT file.
    static func srt(_ cues: [SubtitleCue]) -> String {
        func stamp(_ seconds: Double) -> String {
            let ms = Int((max(0, seconds) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return cues.enumerated().map { "\($0 + 1)\n\(stamp($1.start)) --> \(stamp($1.end))\n\($1.text)\n" }.joined(separator: "\n")
    }
}
