import Foundation

/// One line of subtitles and when it shows.
struct SubtitleCue: Equatable {
    let start: Double
    let end: Double
    let text: String
}

/// Reads SRT, WebVTT and ASS/SSA subtitle files into timed lines, for the player to draw
/// itself when the engine can't load a separate subtitle file.
enum SubtitleParser {
    static func parse(_ text: String) -> [SubtitleCue] {
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if clean.contains("[Events]") || clean.contains("Dialogue:") { return parseASS(clean) }
        return parseTimedBlocks(clean)
    }

    /// SRT and WebVTT: blocks separated by blank lines, each with a "start --> end" line.
    private static func parseTimedBlocks(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let halves = lines[timing].components(separatedBy: "-->")
            guard halves.count == 2,
                  let start = seconds(halves[0]),
                  let end = seconds(halves[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ").first ?? "") else { continue }
            let body = lines[(timing + 1)...].joined(separator: "\n")
            let shown = stripTags(body).trimmingCharacters(in: .whitespacesAndNewlines)
            if !shown.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: shown)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// ASS/SSA: "Dialogue: layer,start,end,style,name,marginL,marginR,marginV,effect,text".
    private static func parseASS(_ text: String) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for line in text.split(separator: "\n") where line.hasPrefix("Dialogue:") {
            let fields = line.dropFirst("Dialogue:".count).split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
            guard fields.count == 10, let start = seconds(String(fields[1])), let end = seconds(String(fields[2])) else { continue }
            let body = String(fields[9]).replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
            let shown = stripTags(body).trimmingCharacters(in: .whitespacesAndNewlines)
            if !shown.isEmpty { cues.append(SubtitleCue(start: start, end: end, text: shown)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    /// "01:02:03,456", "02:03.456", "1:02:03.45" → seconds.
    static func seconds(_ raw: String) -> Double? {
        let value = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = value.split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count), let last = Double(parts[parts.count - 1]) else { return nil }
        let minutes = Double(parts[parts.count - 2]) ?? 0
        let hours = parts.count == 3 ? (Double(parts[0]) ?? 0) : 0
        return hours * 3600 + minutes * 60 + last
    }

    /// Drops styling like <i>, <font ...> and ASS {\an8} overrides.
    static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
    }

    /// The line showing at a moment, if any.
    static func cue(at time: Double, in cues: [SubtitleCue]) -> SubtitleCue? {
        // Binary search for the last cue that started by now.
        var low = 0, high = cues.count - 1, found = -1
        while low <= high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        guard found >= 0 else { return nil }
        // Overlapping lines: walk back a little to catch one still on screen.
        for index in stride(from: found, through: max(0, found - 3), by: -1) where cues[index].end >= time {
            return cues[index]
        }
        return nil
    }
}

/// Captions someone picked, kept so the same ones come back next time and on the next episode.
struct CaptionChoice: Codable, Equatable {
    /// "english", like TrackPreference.languageName.
    var language: String?
    var title: String?
    var forced = false
    /// A file next to the video, not inside it.
    var isExternal = false
    /// Plex's own number for it. Only the same video has it again.
    var streamID: Int?

    /// Which of these is the one that was picked, or the closest on another episode. Never forced-only
    /// captions for full ones, or another language.
    func match(in options: [CaptionChoice]) -> Int? {
        if let streamID, let same = options.firstIndex(where: { $0.streamID == streamID }) { return same }
        func points(_ option: CaptionChoice) -> Int { (option.title == title ? 2 : 0) + (option.isExternal == isExternal ? 1 : 0) }
        return options.indices
            .filter { options[$0].language == language && options[$0].forced == forced && (language != nil || options[$0].title == title) }
            .max { (points(options[$0]), $1) < (points(options[$1]), $0) }
    }
}

extension Array where Element == String {
    /// Names for a menu. The second and third "English" become "English 2" and "English 3".
    var numbered: [String] {
        var seen: [String: Int] = [:]
        return map { name in
            seen[name, default: 0] += 1
            return seen[name] == 1 ? name : "\(name) \(seen[name]!)"
        }
    }
}

/// What the button that skips ahead says.
enum NextUp {
    static func label(after now: PlexItem?, next: PlexItem?) -> String {
        guard let now, let next, now.isEpisode, next.isEpisode, let show = now.grandparentRatingKey,
              next.grandparentRatingKey == show else { return "Play Next" }
        return "Next Episode"
    }
}

/// The audio and subtitle languages a grown-up picked for a show, so the next episode matches.
struct TrackPreference: Codable, Equatable {
    /// Language name in English ("Japanese"), or nil to leave the file's default.
    var audio: String?
    /// Language name, "off", or nil to leave the default.
    var subtitle: String?
    /// Exactly which captions, since a file can have several in one language.
    var caption: CaptionChoice?

    private static func key(_ id: String) -> String { "marquee.tracks.\(id)" }

    static func load(_ id: String) -> TrackPreference? {
        guard let data = UserDefaults.standard.data(forKey: key(id)) else { return nil }
        return try? JSONDecoder().decode(TrackPreference.self, from: data)
    }

    func save(_ id: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key(id))
    }

    /// "eng", "en" and "en-US" all become "english", so tracks from any source compare.
    static func languageName(_ code: String?) -> String? {
        guard let code, !code.isEmpty, code != "und" else { return nil }
        let english = Locale(identifier: "en")
        let base = code.split(separator: "-").first.map(String.init) ?? code
        return (english.localizedString(forLanguageCode: base) ?? base).lowercased()
    }
}
