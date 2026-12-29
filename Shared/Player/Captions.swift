import Foundation

/// One subtitle Plex found online.
struct OnlineSubtitle: Decodable, Hashable, Identifiable {
    let key: String
    let codec: String?
    let score: String?
    let perfectMatch: String?
    /// The release it was made for, like "Edge.of.Tomorrow.2014.1080p.BluRay.x264-SPARKS.en".
    let title: String?

    var id: String { key }
    var name: String { (title?.isEmpty == false ? title : nil) ?? "Unnamed file" }
    var rank: Int { (perfectMatch == "1" ? 1_000_000_000 : 0) + (Int(score ?? "") ?? 0) }
}

struct OnlineSubtitleList: Decodable {
    let Stream: [OnlineSubtitle]?
}

/// Captions on or off (per profile), and which subtitle is best.
enum Captions {
    /// Off unless the profile turned them on. Remembered on this device.
    static func isOn(profile: String) -> Bool { UserDefaults.standard.bool(forKey: "captions.\(profile)") }
    static func set(_ on: Bool, profile: String) { UserDefaults.standard.set(on, forKey: "captions.\(profile)") }

    /// How much later (+) or earlier (-) captions show for one title, in seconds. Remembered on this device.
    static func delay(for ratingKey: String) -> Double { UserDefaults.standard.double(forKey: "captions.delay.\(ratingKey)") }
    static func setDelay(_ seconds: Double, for ratingKey: String) {
        UserDefaults.standard.set(seconds, forKey: "captions.delay.\(ratingKey)")
    }

    /// Text subtitles work everywhere. Picture subtitles (Blu-ray PGS, DVD VobSub) are skipped.
    static let textCodecs: Set<String> = ["srt", "subrip", "mov_text", "tx3g", "webvtt", "vtt", "ass", "ssa", "text"]
    private static let english: Set<String> = ["eng", "en"]

    /// English first, then: full subtitles over forced-only, SRT over other text kinds,
    /// a separate file over one inside the video (both players show those reliably).
    static func best(_ streams: [PlexStream]) -> PlexStream? {
        streams
            .filter { $0.kind == .subtitle && textCodecs.contains(($0.codec ?? "").lowercased()) }
            .filter { english.contains(($0.languageCode ?? "eng").lowercased()) }
            .max { score($0) < score($1) }
    }

    /// The best English captions for everything that's said. Forced ones only cover the foreign parts.
    static func bestFull(_ streams: [PlexStream]) -> PlexStream? { best(streams.filter { !$0.forced }) }

    private static func score(_ stream: PlexStream) -> Int {
        var points = 0
        if !stream.forced { points += 100 }
        // Checked against what's said in the video, on one of the family's devices.
        if stream.byMiru { points += stream.isLinedUp ? 60 : 50 }
        let codec = (stream.codec ?? "").lowercased()
        if codec == "srt" || codec == "subrip" { points += 10 }
        if stream.isExternal { points += 5 }
        return points
    }

    /// The subtitle Plex downloaded for this title, which the app may swap out.
    static func downloaded(_ streams: [PlexStream]) -> PlexStream? {
        streams.first { $0.kind == .subtitle && $0.providerTitle == "OpenSubtitles" && $0.isExternal }
    }

    /// Asks Plex to fetch an English SRT from OpenSubtitles and keep it with the video.
    /// Tries the files whose names fit this video best, and keeps the first whose length lines up
    /// with the video. One that doesn't is removed again. Needs the owner's sign-in.
    /// Returns the title's subtitle tracks afterward.
    static func fetch(ratingKey: String, using owner: PlexServerAPI, reader: PlexServerAPI) async -> [PlexStream] {
        guard let item = try? await reader.details(ratingKey: ratingKey)?.item else { return [] }
        let target = CaptionMatch.Target(item)
        let found = await owner.onlineSubtitles(ratingKey: ratingKey)
            .filter { ($0.codec ?? "srt").lowercased() == "srt" }
        for pick in CaptionMatch.ranked(found, for: target).filter(\.likely).prefix(3) {
            let result = await save(pick.file, ratingKey: ratingKey, owner: owner, reader: reader, duration: target.duration)
            if result.fits { return result.streams }
            if let added = result.added { _ = await owner.deleteSubtitle(streamID: added.id) }
        }
        return []
    }

    struct Saved {
        var streams: [PlexStream]
        /// The track Plex added for the file.
        var added: PlexStream?
        /// Whether its lines run about as long as the video.
        var fits: Bool
    }

    /// The title's tracks as the owner sees them. Restricted Plex profiles are
    /// never shown the subtitle files Plex downloaded, though they can play them. So a grown-up player
    /// reads the track list with the owner's sign-in when it has one (like
    /// a picked caption file was saved but never showed, and the menu stayed on Off).
    static func ownerStreams(ratingKey: String, owner: PlexServerAPI?) async -> [PlexStream]? {
        guard let owner, let item = try? await owner.details(ratingKey: ratingKey)?.item else { return nil }
        return item.captionStreams
    }

    /// Has Plex keep one online file, waits for it to show up and checks its length against the video.
    /// The track list is read with the owner's sign-in, since restricted profiles never see the new file.
    static func save(_ file: OnlineSubtitle, ratingKey: String, owner: PlexServerAPI, reader: PlexServerAPI,
                     duration: Double?) async -> Saved {
        let before = Set(await subtitleStreams(ratingKey, owner).map(\.id))
        guard await owner.saveSubtitle(ratingKey: ratingKey, key: file.key) else { return Saved(streams: [], fits: false) }
        // Plex adds it within a few seconds.
        for _ in 0..<8 {
            try? await Task.sleep(for: .seconds(1))
            let streams = await subtitleStreams(ratingKey, owner, all: true)
            guard let added = streams.first(where: { $0.kind == .subtitle && !before.contains($0.id) }) else { continue }
            var fits = true
            if let duration, let key = added.key, let url = reader.mediaURL(path: key),
               let data = try? await URLSession.shared.data(from: url).0 {
                let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
                fits = CaptionMatch.fits(SubtitleParser.parse(text), duration: duration)
            }
            return Saved(streams: streams, added: added, fits: fits)
        }
        return Saved(streams: [], fits: false)
    }

    /// Swaps the subtitle Plex downloaded for another online file the viewer picked.
    /// The old one is removed only after the new one arrived.
    static func replace(ratingKey: String, with file: OnlineSubtitle, owner: PlexServerAPI, reader: PlexServerAPI,
                        duration: Double?) async -> Saved {
        let old = downloaded(await subtitleStreams(ratingKey, owner))
        var result = await save(file, ratingKey: ratingKey, owner: owner, reader: reader, duration: duration)
        guard result.added != nil else { return result }
        if let old, old.id != result.added?.id {
            _ = await owner.deleteSubtitle(streamID: old.id)
            result.streams.removeAll { $0.id == old.id }
        }
        setDelay(0, for: ratingKey)
        return result
    }

    private static func subtitleStreams(_ ratingKey: String, _ reader: PlexServerAPI, all: Bool = false) async -> [PlexStream] {
        let streams = (try? await reader.details(ratingKey: ratingKey)?.item.media.first?.parts.first?.streams) ?? []
        return all ? streams : streams.filter { $0.kind == .subtitle }
    }
}

/// Decides whether an online subtitle file was made for this video, from its release name and its length.
enum CaptionMatch {
    struct Target {
        var title: String
        var year: Int?
        var season: Int?
        var episode: Int?
        /// The video's file name without folders or extension.
        var fileName: String?
        /// Seconds.
        var duration: Double?

        init(title: String, year: Int? = nil, season: Int? = nil, episode: Int? = nil,
             fileName: String? = nil, duration: Double? = nil) {
            self.title = title; self.year = year; self.season = season; self.episode = episode
            self.fileName = fileName; self.duration = duration
        }

        init(_ item: PlexItem) {
            let path = item.media.first?.parts.first?.file
            let base = path.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            self.init(
                title: item.familyTitle,
                year: item.isEpisode ? nil : item.year,
                season: item.isEpisode ? item.parentIndex : nil,
                episode: item.isEpisode ? item.index : nil,
                fileName: base,
                duration: item.duration.map { Double($0) / 1000 }
            )
        }
    }

    struct Ranked: Identifiable, Hashable {
        let file: OnlineSubtitle
        /// False when the name points at another episode, year or title.
        let likely: Bool
        /// Why it looks wrong, for the picker.
        let problem: String?
        let points: Int
        var id: String { file.id }
    }

    /// Best fits first, ones that look wrong last.
    static func ranked(_ files: [OnlineSubtitle], for target: Target) -> [Ranked] {
        files.map { judge($0, for: target) }
            .sorted { a, b in
                if a.likely != b.likely { return a.likely }
                if a.points != b.points { return a.points > b.points }
                return a.file.rank > b.file.rank
            }
    }

    static func judge(_ file: OnlineSubtitle, for target: Target) -> Ranked {
        let name = file.name
        let words = tokens(name)
        var points = 0
        var problem: String?

        // Episode: a different SxxEyy means another episode.
        if let season = target.season, let episode = target.episode, let found = episodeCode(in: name) {
            if found.season == season && found.episode == episode {
                points += 50
            } else {
                problem = "Made for S\(found.season) E\(found.episode)"
            }
        }
        // Year: a movie released in another year is another movie (remakes, sequels).
        if problem == nil, let year = target.year {
            let years = words.compactMap(Int.init).filter { (1920...2100).contains($0) }
            if !years.isEmpty {
                if years.contains(where: { abs($0 - year) <= 1 }) { points += 20 } else { problem = "Made for a \(years[0]) release" }
            }
        }
        // Title: none of the title's words in the name means another title.
        let titleWords = Set(tokens(target.title)).subtracting(stopWords)
        if problem == nil, !titleWords.isEmpty {
            let shared = titleWords.intersection(words).count
            if shared == 0, words.contains(where: { $0.count > 2 && Int($0) == nil }) {
                problem = "Name doesn't match the title"
            } else {
                points += 30 * shared / titleWords.count
            }
        }
        // Same release as the video file (resolution, source, group): its timing almost always matches.
        if let fileName = target.fileName {
            if normalized(fileName) == normalized(stripLanguage(name)) {
                points += 100
            } else {
                let fileWords = Set(tokens(fileName)).subtracting(titleWords).subtracting(stopWords)
                if !fileWords.isEmpty {
                    points += 40 * fileWords.intersection(words).count / fileWords.count
                }
            }
        }
        return Ranked(file: file, likely: problem == nil, problem: problem, points: points)
    }

    /// Whether the lines run about as long as the video: not past its end, and not ending well before it.
    /// Credits can be long, so ending at 60% still counts.
    static func fits(_ cues: [SubtitleCue], duration: Double) -> Bool {
        guard duration > 0, cues.count >= 10, let last = cues.map(\.end).max() else { return false }
        return last <= duration + 120 && last >= duration * 0.6
    }

    static func episodeCode(in name: String) -> (season: Int, episode: Int)? {
        let lower = name.lowercased()
        for pattern in [#"s(\d{1,2})[ ._-]?e(\d{1,3})"#, #"\b(\d{1,2})x(\d{2,3})\b"#] {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let s = Range(match.range(at: 1), in: lower), let e = Range(match.range(at: 2), in: lower),
                  let season = Int(lower[s]), let episode = Int(lower[e]) else { continue }
            return (season, episode)
        }
        return nil
    }

    private static let stopWords: Set<String> = ["the", "a", "an", "of", "and", "en", "eng", "english", "srt", "sdh", "hi"]

    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func normalized(_ text: String) -> String { tokens(text).joined(separator: " ") }

    /// "Movie.2014.1080p.en" → "Movie.2014.1080p".
    private static func stripLanguage(_ name: String) -> String {
        for suffix in [".en", ".eng", ".english"] where name.lowercased().hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }
}

extension PlexItem {
    /// The video's tracks, without captions Miru made for an earlier copy of it.
    var captionStreams: [PlexStream] { (media.first?.parts.first?.streams ?? []).filter { $0.isFor(milliseconds: duration) } }
}
