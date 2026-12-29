import CryptoKit
import Foundation

/// Everything heard in one video so far, in pieces, for captions made from the speech.
struct SpokenWords: Codable, Equatable, Sendable {
    struct Stretch: Codable, Equatable, Sendable { var from: Double, to: Double }

    private(set) var words: [HeardWord] = []
    private(set) var stretches: [Stretch] = []

    /// Pieces overlap by a second, so a word on the seam is whole in one of them.
    static let overlap = 1.0

    mutating func add(_ piece: HeardPiece) {
        let end = piece.start + piece.length
        // A stretch that came out as nonsense is remembered as listened to, without its words.
        let said = piece.words.count < 8 || SpokenCaptions.goodEnough(piece.words) ? piece.words : []
        words = SpokenCaptions.join(words, HeardPiece(start: piece.start, length: piece.length, words: said))
        var all = stretches + [Stretch(from: piece.start, to: end)]
        all.sort { $0.from < $1.from }
        stretches = all.reduce(into: []) { sum, next in
            if let last = sum.last, next.from <= last.to + 0.5 { sum[sum.count - 1].to = max(last.to, next.to) } else { sum.append(next) }
        }
    }

    /// Where to listen next: the first moment from here on that hasn't been heard.
    func nextGap(from time: Double, upTo limit: Double) -> Double? {
        var at = max(0, time)
        for stretch in stretches where stretch.from <= at + 0.5 && stretch.to > at { at = stretch.to }
        guard at < limit - 2 else { return nil }
        // Only a real neighbour gets the overlap.
        return at > time ? at - Self.overlap : at
    }

    func covered(of duration: Double) -> Double {
        guard duration > 0 else { return 0 }
        return stretches.reduce(0) { $0 + min($1.to, duration) - min($1.from, duration) } / duration
    }

    var cues: [SubtitleCue] { SpokenCaptions.cues(from: words) }

    /// Half-minute pieces with plenty of clear words, for checking a caption file against.
    var clear: [HeardPiece] {
        Dictionary(grouping: words) { Int($0.start / 30) }
            .filter { $1.count >= CaptionEar.wordsNeeded }
            .sorted { $0.key < $1.key }
            .map { HeardPiece(start: Double($0.key) * 30, length: 30, words: $0.value) }
    }
}

/// What this device has worked out, so the second time is instant and nothing is listened to twice.
/// Kept in the caches folder. What other devices need goes to Plex.
final class CaptionNotes: @unchecked Sendable {
    static let shared = CaptionNotes(folder: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "caption-notes"))

    private struct Page: Codable {
        /// How it was worked out. Answers from an early version could move captions that were right, so they're worked out again.
        var rules: Int?
        /// "leave", "use", "delay" or "lines".
        var kind: String?
        var track: Int?
        var delay: Double?
        var srt: String?
        var made = false
        /// The tracks there were. When they change, the answer is worked out again.
        var tracks: [Int] = []
        var heard: SpokenWords?
        var nothingOnline: Date?
    }

    private static let rules = 2
    private let folder: URL
    private let lock = NSLock()

    init(folder: URL) { self.folder = folder }

    private func place(_ job: CaptionJob) -> URL {
        let name = SHA256.hash(data: Data("\(job.ratingKey)|\(job.file)|\(Int(job.duration))".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: name + ".json")
    }

    private func page(_ job: CaptionJob) -> Page {
        guard let data = try? Data(contentsOf: place(job)) else { return Page() }
        return (try? JSONDecoder().decode(Page.self, from: data)) ?? Page()
    }

    private func change(_ job: CaptionJob, _ edit: (inout Page) -> Void) {
        lock.withLock {
            var page = page(job)
            edit(&page)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(page).write(to: place(job), options: .atomic)
        }
    }

    /// Nil when it hasn't been worked out, or was for other captions than there are now.
    func answer(for job: CaptionJob) -> CaptionAnswer? {
        let page = lock.withLock { page(job) }
        if let kind = page.kind, page.rules == Self.rules, page.tracks == Self.names(job) {
            switch kind {
            case "leave": return .leave
            case "use": if let track = page.track { return .use(track) }
            case "delay": if let track = page.track, let delay = page.delay { return .delay(track, delay) }
            default: if let srt = page.srt { return .draw(SubtitleParser.parse(srt), made: page.made) }
            }
        }
        // Captions being made go on from what was heard last time.
        if !job.picked, job.tracks.allSatisfy(\.byMiru), let heard = page.heard, !heard.words.isEmpty { return .draw(heard.cues, made: true) }
        return nil
    }

    func keep(_ answer: CaptionAnswer, for job: CaptionJob) {
        change(job) { page in
            page.tracks = Self.names(job)
            page.rules = Self.rules
            (page.track, page.delay, page.srt, page.made) = (nil, nil, nil, false)
            switch answer {
            case .leave: page.kind = "leave"
            case .use(let track): (page.kind, page.track) = ("use", track)
            case .delay(let track, let delay): (page.kind, page.track, page.delay) = ("delay", track, delay)
            case .draw(let lines, let made): (page.kind, page.srt, page.made) = ("lines", SubtitleParser.srt(lines), made)
            }
        }
    }

    /// A pick by hand has its own answer.
    private static func names(_ job: CaptionJob) -> [Int] { (job.picked ? [-1, job.chosen ?? 0] : []) + job.tracks.map(\.id).sorted() }

    func words(for job: CaptionJob) -> SpokenWords { lock.withLock { page(job) }.heard ?? SpokenWords() }
    func keep(_ words: SpokenWords, for job: CaptionJob) { change(job) { $0.heard = words } }

    /// Looked online and nothing matched. It's worth another look after a month.
    func nothingOnline(for job: CaptionJob) -> Bool {
        lock.withLock { page(job) }.nothingOnline.map { Date().timeIntervalSince($0) < 30 * 86400 } ?? false
    }
    func noteNothingOnline(for job: CaptionJob) { change(job) { $0.nothingOnline = Date() } }
}
