import Foundation
// Apple TV has no on-device language model, so the "blue dog" guesswork is left out there.
#if !os(tvOS)
import FoundationModels
#endif

/// Plain word matching between what a kid said and the titles in the library.
enum TitleMatcher {
    private static let filler: Set<String> = [
        "i", "want", "to", "watch", "play", "show", "me", "the", "a", "an", "please", "can", "you", "put", "on",
        "find", "some", "something", "with", "about", "one", "that", "and", "of", "movie", "movies", "shows",
        "episode", "episodes", "cartoon", "cartoons", "is", "it", "my", "favorite", "wanna", "see", "lets", "let's",
    ]

    static func words(_ text: String) -> [String] {
        text.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func keywords(_ text: String) -> [String] {
        words(text).filter { !filler.contains($0) }
    }

    /// 0...1, how well `spoken` names `title`.
    static func score(spoken: String, title: String) -> Double {
        let said = keywords(spoken)
        // "Dotty (2018)" is just "Dotty" to a kid.
        let plainTitle = title.replacingOccurrences(of: #"\s*\((19|20)\d\d\)\s*$"#, with: "", options: .regularExpression)
        let titleWords = words(plainTitle).filter { $0 != "the" && $0 != "a" }
        guard !said.isEmpty, !titleWords.isEmpty else { return 0 }

        let saidJoined = said.joined()
        let titleJoined = titleWords.joined()
        if saidJoined == titleJoined { return 1 }
        if saidJoined.contains(titleJoined), titleJoined.count >= 4 { return 0.95 }
        if titleJoined.contains(saidJoined), saidJoined.count >= 4 { return 0.85 }

        // YouTube titles run long: "how to draw a kitten" names "How To Draw A Tree Running Away From A Kitten".
        if said.count >= 2, said.allSatisfy({ word in titleWords.contains { $0 == word || $0 == word + "s" || $0 + "s" == word } }) { return 0.86 }

        // Share of the title's words that were said (speech-to-text slips allowed).
        var hits = 0.0
        for word in titleWords {
            if said.contains(word) {
                hits += 1
            } else if said.contains(where: { isClose($0, word) }) {
                hits += 0.8
            }
        }
        let coverage = hits / Double(titleWords.count)
        // Whole-phrase closeness catches "blew" for "blue".
        let closeness = 1 - Double(editDistance(saidJoined, titleJoined)) / Double(max(saidJoined.count, titleJoined.count))
        return max(coverage * 0.9, closeness >= 0.6 ? closeness * 0.95 : 0)
    }

    private static func isClose(_ a: String, _ b: String) -> Bool {
        guard a.count >= 4, b.count >= 4 else { return false }
        // Both have to be long for two slips: "kitten" isn't "kitchen".
        return editDistance(a, b) <= (min(a.count, b.count) >= 7 ? 2 : 1)
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}

#if !os(tvOS)
@Generable
struct SpokenRequest {
    @Guide(description: "Names of kids' movies or TV shows the child most likely means. Best guess first. Up to 4.")
    var titles: [String]
    @Guide(description: "Single words for what the child wants, like dinosaurs, dogs, princess, cars, funny, christmas. Up to 5.")
    var topics: [String]
}
#else
struct SpokenRequest {
    var titles: [String]
    var topics: [String]
}
#endif

/// Works out what a kid meant, using Apple's on-device model when the device has it.
/// Nothing leaves the device, and results only ever come from the profile's own library.
@MainActor
struct VoiceSearch {
    let session: Session

    static var smartModelAvailable: Bool {
        #if os(tvOS)
        return false
        #else
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
        #endif
    }

    /// What a kid sees, in this order. Never an episode.
    struct Results {
        /// Shows and movies, on whole posters.
        var titles: [PlexItem] = []
        /// YouTube videos, on whole wide pictures.
        var videos: [PlexItem] = []
        /// Shows that only matched by an episode's name.
        var moreShows: [PlexItem] = []

        var all: [PlexItem] { titles + videos + moreShows }

        init() {}

        /// At most 12 of each, so a pile of videos can't push out a movie. Each show comes up once.
        init(_ matches: [PlexItem], byEpisode: [PlexItem] = [], isVideo: (PlexItem) -> Bool) {
            titles = Array(matches.filter { !isVideo($0) && ($0.isShow || $0.isMovie) }.prefix(12))
            videos = Array(matches.filter(isVideo).prefix(12))
            let shown = Set(titles.map(\.ratingKey))
            moreShows = Array(byEpisode.filter { $0.isShow && !shown.contains($0.ratingKey) }.prefix(12))
        }
    }

    func find(_ spoken: String) async -> [PlexItem] { await results(for: spoken).all }

    func results(for spoken: String) async -> Results {
        let said = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return Results() }
        let catalog = await session.loadCatalog()

        // 1. Titles that match by their own name, from the list already in memory. Then shows that only
        //    matched by an episode's name, which Plex has to be asked for.
        async let byEpisode = episodeMatches(said, within: .milliseconds(2500))
        let ranked = rank(catalog, against: [said], floor: 0.55)
        let named = Results(ranked, byEpisode: Self.shows(named: said, from: await byEpisode, in: catalog), isVideo: session.isVideo)
        if !named.all.isEmpty { return named }

        // 2. Not a name at all: "dinosaurs" finds titles about them.
        let topical = topicMatches(TitleMatcher.keywords(said), in: catalog)
        if !topical.isEmpty { return Results(topical, isVideo: session.isVideo) }

        // 3. Last resort: "the one with the blue dog" needs a model that knows kids' shows.
        //    It gets three seconds, so a slow model never leaves a kid staring at a spinner.
        guard let request = await interpret(said, within: .seconds(3)) else { return Results() }
        let guessed = rank(catalog, against: request.titles, floor: 0.7)
        return Results(Self.merge(guessed, topicMatches(request.topics, in: catalog)), isVideo: session.isVideo)
    }

    /// Titles Plex knows that the family doesn't have, inside this profile's ratings and age limit.
    /// Only close name matches, so a kid isn't shown a wall of random results.
    func findWishes(_ spoken: String) async -> [WishItem] {
        let words = TitleMatcher.keywords(spoken).joined(separator: " ")
        guard !words.isEmpty, !NeverForKids.blocks(spoken) else { return [] }
        let filter = await session.wishFilter()
        let discover = PlexDiscoverAPI(userToken: session.userToken)
        let found = (try? await discover.search(words)) ?? []
        let close = found.filter(filter.allows).filter { TitleMatcher.score(spoken: spoken, title: $0.title) >= 0.55 }
        guard session.ageLimit != nil, !close.isEmpty else { return Array(close.prefix(6)) }
        let records = await discover.fullRecords(for: close.map(\.ratingKey))
        return Array(session.oldEnough(for: close, records: records).prefix(6))
    }

    private func rank(_ catalog: [PlexItem], against phrases: [String], floor: Double) -> [PlexItem] {
        let scored = catalog
            .map { item in (item, phrases.map { TitleMatcher.score(spoken: $0, title: item.title) }.max() ?? 0) }
            .filter { $0.1 >= floor }
        // Near misses only when nothing matches by name, so "kung fu panda" doesn't bring up King Kong.
        let named = scored.filter { $0.1 >= 0.85 }
        return (named.isEmpty ? scored : named).sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Titles whose genre or description mentions what the kid asked for.
    private func topicMatches(_ topics: [String], in catalog: [PlexItem]) -> [PlexItem] {
        let wanted = Set(topics.map { $0.lowercased() }.filter { $0.count >= 3 })
        guard !wanted.isEmpty else { return [] }
        let scored: [(PlexItem, Int)] = catalog.compactMap { item in
            let haystack = Set(TitleMatcher.words(item.title + " " + (item.summary ?? "") + " " + item.genres.joined(separator: " ")))
            let hits = wanted.filter { topic in
                haystack.contains(topic) || haystack.contains(topic + "s") || (topic.hasSuffix("s") && haystack.contains(String(topic.dropLast())))
            }.count
            return hits > 0 ? (item, hits) : nil
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// How to ask Plex for what was said. Speech writes an episode called "Sleepytime" as "sleepy time", and Plex
    /// only finds it without the space, so it's asked both ways.
    static func questions(for spoken: String) -> [String] {
        let words = TitleMatcher.keywords(spoken)
        guard !words.isEmpty else { return [] }
        return words.count == 1 ? words : [words.joined(separator: " "), words.joined()]
    }

    /// What Plex finds for these words. A slow server never holds up the titles already found.
    private func episodeMatches(_ said: String, within limit: Duration) async -> [PlexItem] {
        let api = session.api
        return await withTaskGroup(of: [PlexItem]?.self) { group in
            let questions = Self.questions(for: said)
            for question in questions { group.addTask { (try? await api.search(question)) ?? [] } }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            var found: [PlexItem] = []
            var answers = 0
            while answers < questions.count, let next = await group.next(), let items = next {
                found += items
                answers += 1
            }
            group.cancelAll()
            return found
        }
    }

    /// An episode's name brings up its show, once, so kids see one familiar poster. Plex's other
    /// guesses (an actor, a loose word) are left out, and so is any show this profile can't have.
    static func shows(named spoken: String, from found: [PlexItem], in catalog: [PlexItem]) -> [PlexItem] {
        let episodes = found.filter { $0.isEpisode && TitleMatcher.score(spoken: spoken, title: $0.title) >= 0.55 }
        return merge([], episodes.compactMap { episode in catalog.first { $0.ratingKey == episode.grandparentRatingKey } })
    }

    private static func merge(_ first: [PlexItem], _ second: [PlexItem]) -> [PlexItem] {
        var seen = Set(first.map(\.ratingKey))
        return first + second.filter { seen.insert($0.ratingKey).inserted }
    }

    private static let instructions = """
        A young child is asking a family video app for something to watch. \
        Work out which kids' movies or TV shows they mean, even from a rough description \
        like "the one with the blue dog". Only suggest content made for children.
        """

    /// Loads the on-device model ahead of time so the first question isn't slow.
    static func warmUp() {
        #if !os(tvOS)
        guard smartModelAvailable else { return }
        LanguageModelSession(instructions: instructions).prewarm()
        #endif
    }

    private func interpret(_ spoken: String, within limit: Duration) async -> SpokenRequest? {
        #if os(tvOS)
        return nil
        #else
        guard Self.smartModelAvailable else { return nil }
        return await withTaskGroup(of: SpokenRequest?.self) { group in
            group.addTask {
                let model = LanguageModelSession(instructions: Self.instructions)
                return try? await model.respond(to: "The child said: \"\(spoken)\"", generating: SpokenRequest.self).content
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        #endif
    }
}
