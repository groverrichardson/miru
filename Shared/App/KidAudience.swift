import Foundation
#if !os(tvOS)
import FoundationModels
#endif

/// Which age group a kid is in. The "made for kids" check loosens as they get older.
enum AgeBand: Int, Codable, CaseIterable {
    /// Under 7.
    case little
    /// 7 to 9.
    case young
    /// 10 to 12.
    case older
    /// 13 and up: no check, ratings alone decide.
    case teen

    static func of(birthday: Date?, on date: Date = Date(), calendar: Calendar = .current) -> AgeBand {
        // No birthday yet: judge like a 7 to 9 year old.
        guard let birthday else { return .young }
        let age = calendar.dateComponents([.year], from: birthday, to: date).year ?? 0
        switch age {
        case ..<7: return .little
        case 7...9: return .young
        case 10...12: return .older
        default: return .teen
        }
    }

    var label: String {
        switch self {
        case .little: return "under 7"
        case .young: return "7 to 9"
        case .older: return "10 to 12"
        case .teen: return "13 and up"
        }
    }
}

/// Decides whether a movie or show is aimed at kids, on top of its rating.
/// A PG drama like a courtroom drama or a home-renovation show fits the rating but isn't for kids.
enum KidAudience {
    /// Genres that mark a title as something kids of this age watch. A title needs at least one.
    static func kidGenres(for band: AgeBand) -> Set<String> {
        // Action and monster movies stay for every age. Their rating already decides how intense is OK.
        var genres: Set<String> = [
            "Animation", "Family", "Kids", "Children", "Anime", "Musical", "Fantasy", "Adventure",
            "Action", "Action & Adventure", "Science Fiction", "Sci-Fi & Fantasy",
        ]
        if band.rawValue >= AgeBand.young.rawValue {
            genres.formUnion(["Mystery", "Music", "Sport"])
        }
        if band.rawValue >= AgeBand.older.rawValue {
            genres.formUnion(["Comedy", "Documentary"])
        }
        return genres
    }

    /// The genre rule alone. Titles with no genres pass, since there is nothing to judge by.
    static func genresFit(_ genres: [String], band: AgeBand) -> Bool {
        if band == .teen || genres.isEmpty { return true }
        return !kidGenres(for: band).isDisjoint(with: genres)
    }

    /// The verdict for one title. A parent's "Show anyway" wins, then the on-device model's
    /// double check if this device has one, then the genre rule.
    static func fits(genres: [String], band: AgeBand, keptByParent: Bool, modelSays: Bool?) -> Bool {
        if keptByParent || band == .teen { return true }
        if let modelSays { return modelSays }
        return genresFit(genres, band: band)
    }

    /// Cache key for a model verdict. A title is judged again when the kid moves up an age group.
    static func verdictKey(_ item: PlexItem, band: AgeBand) -> String {
        "\(item.guid ?? item.ratingKey)|\(band.rawValue)"
    }
}

/// The on-device model's verdicts, kept on this device so each title is judged once per age group.
@MainActor
final class AudienceChecker {
    static let shared = AudienceChecker()

    private(set) var verdicts: [String: Bool] = [:]
    private let fileURL: URL
    private var running = false

    init(fileURL: URL? = nil) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.fileURL = fileURL ?? folder.appendingPathComponent("audience-verdicts.json")
        if let data = try? Data(contentsOf: self.fileURL),
           let saved = try? JSONDecoder().decode([String: Bool].self, from: data) {
            verdicts = saved
        }
    }

    func verdict(for item: PlexItem, band: AgeBand) -> Bool? {
        verdicts[KidAudience.verdictKey(item, band: band)]
    }

    static var available: Bool {
        #if os(tvOS)
        return false
        #else
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
        #endif
    }

    /// Judges every title not yet judged for this age group, one at a time in the background.
    /// Titles the genre rule hides go first, since those are the likeliest mistakes.
    /// Calls `changed` after each batch so the session can update what it hides.
    func check(_ items: [PlexItem], band: AgeBand, age: Int?, changed: @escaping @MainActor () -> Void) {
        guard Self.available, !running, band != .teen else { return }
        // Everybody who looks around sees the same thing.
        if Sample.isOn { return }
        let todo = items
            .filter { verdict(for: $0, band: band) == nil }
            .sorted { !KidAudience.genresFit($0.genres, band: band) && KidAudience.genresFit($1.genres, band: band) }
        guard !todo.isEmpty else { return }
        running = true
        Task(priority: .background) {
            var sinceSave = 0
            for item in todo {
                guard let answer = await Self.ask(about: item, band: band, age: age) else { continue }
                verdicts[KidAudience.verdictKey(item, band: band)] = answer
                sinceSave += 1
                if sinceSave >= 20 {
                    save()
                    changed()
                    sinceSave = 0
                }
            }
            save()
            changed()
            running = false
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(verdicts) { try? data.write(to: fileURL, options: .atomic) }
    }

    private static let instructions = """
        You help a parent decide which movies and TV shows belong in their child's kids' app. \
        Every title already fits the child's age rating. Your only job is to say whether it is \
        made for or commonly enjoyed by kids of the given age. \
        Say yes for family films, cartoons, kids' and tween shows, musicals kids love, and monster, \
        superhero, adventure or action blockbusters that kids often watch. \
        Say no for titles made for adults even when they are mild: political or religious dramas, \
        prestige dramas, romance, adult sitcoms, crime and police shows, home renovation, cooking \
        competitions, talk shows, and documentaries made for adults.
        """

    private static func ask(about item: PlexItem, band: AgeBand, age: Int?) async -> Bool? {
        #if os(tvOS)
        return nil
        #else
        let ageText = age.map { "\($0) years old" } ?? "between \(band.label) years old"
        let prompt = """
            Child: \(ageText).
            Title: \(item.title)\(item.year.map { " (\($0))" } ?? "")
            Rating: \(item.contentRating ?? "unknown")
            Genres: \(item.genres.joined(separator: ", "))
            Summary: \(String((item.summary ?? "").prefix(600)))
            """
        let model = LanguageModelSession(instructions: instructions)
        return try? await model.respond(to: prompt, generating: AudienceVerdict.self).content.madeForKids
        #endif
    }
}

#if !os(tvOS)
@Generable
struct AudienceVerdict {
    @Guide(description: "true if this title is made for or commonly enjoyed by kids of this age, false if it is made for adults")
    var madeForKids: Bool
}
#endif
