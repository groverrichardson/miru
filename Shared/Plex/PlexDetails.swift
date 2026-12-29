import Foundation

/// A person in the cast or crew.
struct PlexPerson: Decodable, Hashable, Identifiable {
    let name: String
    let role: String?
    /// A full web address (Plex hosts the photos), not a server path.
    let thumb: String?
    var id: String { name + (role ?? "") }

    enum CodingKeys: String, CodingKey { case tag, role, thumb }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.flexString(.tag) ?? ""
        role = c.flexString(.role)
        thumb = c.flexString(.thumb)
    }
}

/// One score, like Rotten Tomatoes critics or IMDb.
struct PlexScore: Decodable, Hashable, Identifiable {
    let image: String
    let value: Double
    let type: String?
    var id: String { image }

    enum CodingKeys: String, CodingKey { case image, value, type }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        image = c.flexString(.image) ?? ""
        if let v = try? c.decodeIfPresent(Double.self, forKey: .value) {
            value = v
        } else {
            value = Double(c.flexString(.value) ?? "") ?? 0
        }
        type = c.flexString(.type)
    }

    /// Where the score comes from, in words.
    var source: String? {
        if image.hasPrefix("rottentomatoes") { return type == "critic" ? "Critics" : "Audience" }
        if image.hasPrefix("imdb") { return "IMDb" }
        if image.hasPrefix("themoviedb") { return "TMDB" }
        return nil
    }

    var isRottenTomatoes: Bool { image.hasPrefix("rottentomatoes") }
    /// Rotten Tomatoes' good scores: fresh, certified fresh, or a full popcorn bucket.
    var isFresh: Bool { image.hasSuffix("ripe") || image.hasSuffix("upright") || image.hasSuffix("certified") }

    /// "91%" for Rotten Tomatoes, "7.6" for the rest.
    var text: String {
        isRottenTomatoes ? "\(Int((value * 10).rounded()))%" : String(format: "%.1f", value)
    }
}

/// Intro or credits, with where it starts and ends in milliseconds.
struct PlexMarker: Decodable, Hashable {
    let type: String
    let start: Int
    let end: Int

    enum CodingKeys: String, CodingKey { case type, startTimeOffset, endTimeOffset }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.flexString(.type) ?? ""
        start = c.flexInt(.startTimeOffset) ?? 0
        end = c.flexInt(.endTimeOffset) ?? 0
    }

    init(type: String, start: Int, end: Int) {
        self.type = type
        self.start = start
        self.end = end
    }

    var isIntro: Bool { type == "intro" }
    var isCredits: Bool { type == "credits" }
}

/// Everything a grown-up title page shows beyond the basics: scores, cast, trailers,
/// related titles, intro and credits markers. Read from the server's full record, or from
/// Plex's catalog for a title that isn't on the server.
struct PlexTitleDetails: Decodable {
    let tagline: String?
    let releaseDate: String?
    let studio: String?
    let scores: [PlexScore]
    let cast: [PlexPerson]
    let directors: [PlexPerson]
    let writers: [PlexPerson]
    let genres: [String]
    /// Trailers, featurettes and other extras.
    let extras: [PlexItem]
    /// "More like this" style shelves.
    let related: [PlexHub]
    let markers: [PlexMarker]

    enum CodingKeys: String, CodingKey {
        case tagline, originallyAvailableAt, studio, Rating, Role, Director, Writer, Genre, Extras, Related, Marker
    }

    private struct Wrapped<T: Decodable>: Decodable {
        let Metadata: [T]?
        let Hub: [T]?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tagline = c.flexString(.tagline)
        releaseDate = c.flexString(.originallyAvailableAt)
        studio = c.flexString(.studio)
        scores = (try? c.decodeIfPresent([PlexScore].self, forKey: .Rating)) ?? []
        cast = (try? c.decodeIfPresent([PlexPerson].self, forKey: .Role)) ?? []
        directors = (try? c.decodeIfPresent([PlexPerson].self, forKey: .Director)) ?? []
        writers = (try? c.decodeIfPresent([PlexPerson].self, forKey: .Writer)) ?? []
        genres = ((try? c.decodeIfPresent([PlexTag].self, forKey: .Genre)) ?? []).map(\.tag)
        extras = (try? c.decodeIfPresent(Wrapped<PlexItem>.self, forKey: .Extras))?.Metadata ?? []
        related = (try? c.decodeIfPresent(Wrapped<PlexHub>.self, forKey: .Related))?.Hub ?? []
        markers = (try? c.decodeIfPresent([PlexMarker].self, forKey: .Marker)) ?? []
    }

    /// Scores in the order people look for them: Rotten Tomatoes first, then IMDb.
    var orderedScores: [PlexScore] {
        let rank: (PlexScore) -> Int = { score in
            if score.isRottenTomatoes { return score.type == "critic" ? 0 : 1 }
            if score.image.hasPrefix("imdb") { return 2 }
            return 3
        }
        return scores.filter { $0.source != nil && $0.value > 0 }.sorted { rank($0) < rank($1) }
    }

    var trailers: [PlexItem] { extras.filter { $0.subtype == "trailer" } }

    var intro: PlexMarker? { markers.first(where: \.isIntro) }
    /// The last credits marker. Shows can have a mid-episode one.
    var credits: PlexMarker? { markers.filter(\.isCredits).max { $0.start < $1.start } }
}

struct PlexGenre: Decodable, Hashable, Identifiable {
    let key: String
    let title: String
    var id: String { key }

    enum CodingKeys: String, CodingKey { case key, title }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.flexString(.key) ?? ""
        title = c.flexString(.title) ?? ""
    }
}

struct PlexGenreList: Decodable {
    let genres: [PlexGenre]
    enum CodingKeys: String, CodingKey { case Directory }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        genres = (try? c.decodeIfPresent([PlexGenre].self, forKey: .Directory)) ?? []
    }
}

struct PlexDetailsList: Decodable {
    let details: [PlexTitleDetails]
    enum CodingKeys: String, CodingKey { case Metadata }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        details = (try? c.decodeIfPresent([PlexTitleDetails].self, forKey: .Metadata)) ?? []
    }
}
