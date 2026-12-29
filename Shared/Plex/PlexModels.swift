import Foundation

// Plex sends numbers as numbers in some places and as strings in others.
extension KeyedDecodingContainer {
    func flexInt(_ key: K) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return Int(d) }
        return nil
    }

    func flexString(_ key: K) -> String? {
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return String(v) }
        return nil
    }

    func flexBool(_ key: K) -> Bool? {
        if let b = try? decodeIfPresent(Bool.self, forKey: key) { return b }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s == "1" || s == "true" }
        return nil
    }
}

struct PlexEnvelope<T: Decodable>: Decodable {
    let MediaContainer: T
}

struct PlexItemList: Decodable {
    var size: Int?
    var totalSize: Int?
    var items: [PlexItem]
    /// How many titles Plex sent, before unfinished ones were left out. Paging goes by this: a page
    /// with one title hidden is not the last page.
    var received: Int
    var hubs: [PlexHub]
    var directories: [PlexSection]
    /// Plex says there are titles here, but not all of them could be read. Lists people browse make do
    /// with what came through. A list of blocked titles must not.
    var damaged = false

    enum CodingKeys: String, CodingKey { case size, totalSize, Metadata, Hub, Directory }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = c.flexInt(.size)
        totalSize = c.flexInt(.totalSize)
        let sent = (try? c.decodeIfPresent([PlexItem].self, forKey: .Metadata)) ?? []
        received = sent.count
        let unread = c.contains(.Metadata) && (try? c.decode([PlexItem].self, forKey: .Metadata)) == nil
        damaged = unread || sent.contains { $0.ratingKey.isEmpty } || (c.contains(.size) && size == nil) || (!c.contains(.Hub) && !c.contains(.Directory) && max(size ?? 0, totalSize ?? 0) > sent.count)
        items = sent.filter { !$0.isUnfinished }
        hubs = (try? c.decodeIfPresent([PlexHub].self, forKey: .Hub)) ?? []
        directories = (try? c.decodeIfPresent([PlexSection].self, forKey: .Directory)) ?? []
    }
}

extension PlexItemList {
    /// Plex had fewer titles left than were asked for.
    func isLast(asked size: Int) -> Bool { received < size }
}

struct PlexSection: Decodable, Identifiable, Hashable {
    let key: String
    let type: String
    let title: String
    var id: String { key }
}

struct PlexHub: Decodable, Identifiable {
    let title: String
    let type: String
    let hubIdentifier: String?
    let key: String?
    let items: [PlexItem]
    var id: String { hubIdentifier ?? title }

    enum CodingKeys: String, CodingKey { case title, type, hubIdentifier, key, Metadata }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.flexString(.title) ?? ""
        type = c.flexString(.type) ?? ""
        hubIdentifier = c.flexString(.hubIdentifier)
        key = c.flexString(.key)
        items = ((try? c.decodeIfPresent([PlexItem].self, forKey: .Metadata)) ?? []).filter { !$0.isUnfinished }
    }
}

/// One video, audio or subtitle track inside a file (or a subtitle file next to it).
/// The bits of a track the player needs, small enough to keep with a download.
struct SavedTrack: Codable, Hashable {
    let id: Int
    let kind: PlexStream.Kind
    let index: Int?
    let languageCode: String?
    let label: String
    let selected: Bool
    let forced: Bool
    let isExternal: Bool
}

struct PlexStream: Decodable, Hashable, Identifiable {
    enum Kind: Int, Codable { case video = 1, audio = 2, subtitle = 3, other = 0 }

    var saved: SavedTrack {
        SavedTrack(id: id, kind: kind, index: index, languageCode: languageCode, label: label,
                   selected: selected, forced: forced, isExternal: isExternal)
    }

    let id: Int
    let kind: Kind
    /// Position inside the file. Matches mpv's "ff-index".
    let index: Int?
    let codec: String?
    let language: String?
    let languageCode: String?
    let title: String?
    let displayTitle: String?
    let extendedDisplayTitle: String?
    let selected: Bool
    let isDefault: Bool
    let forced: Bool
    /// Set for a subtitle file that sits next to the video. Fetch it from the server with this path.
    let key: String?
    let channels: Int?
    let doviPresent: Bool
    let colorTrc: String?
    /// The codec's tag in the file, like "hvc1" or "hev1".
    let codecID: String?
    /// "OpenSubtitles" for a subtitle Plex downloaded. Only those may be removed from the app.
    var providerTitle: String? = nil

    var isExternal: Bool { key != nil }

    /// The names of the caption tracks Miru adds to a title.
    /// They never change.
    static let linedUp = "Lined up by Miru", made = "Made by Miru"
    var byMiru: Bool { kind == .subtitle && isExternal && (isLinedUp || isMade) }
    var isLinedUp: Bool { title?.hasPrefix(Self.linedUp) ?? false }
    var isMade: Bool { title?.hasPrefix(Self.made) ?? false }

    /// "Made by Miru 1320000": the name ends with the length of the video the captions are for, in milliseconds.
    static func miruTitle(made: Bool, milliseconds: Int) -> String { "\(made ? Self.made : linedUp) \(milliseconds)" }

    /// Miru's captions for another copy of the video don't count: a replaced file can be cut differently.
    func isFor(milliseconds: Int?) -> Bool {
        guard byMiru, let milliseconds, let length = title?.split(separator: " ").last.flatMap({ Int($0) }) else { return true }
        return abs(length - milliseconds) <= 2000
    }

    /// What the track picker shows, like "English (EAC3 5.1)".
    var label: String {
        if byMiru { return "English · \(isMade ? Self.made : Self.linedUp)" }
        var text = displayTitle ?? language ?? "Unknown"
        if let title, !title.isEmpty, !text.localizedCaseInsensitiveContains(title) { text += " · \(title)" }
        if forced, !text.lowercased().contains("forced") { text += " (Forced)" }
        return text
    }

    enum CodingKeys: String, CodingKey {
        case id, streamType, index, codec, language, languageCode, title, displayTitle, extendedDisplayTitle
        case selected, `default`, forced, key, channels, DOVIPresent, colorTrc, codecID, providerTitle
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        kind = Kind(rawValue: c.flexInt(.streamType) ?? 0) ?? .other
        index = c.flexInt(.index)
        codec = c.flexString(.codec)
        language = c.flexString(.language)
        languageCode = c.flexString(.languageCode)
        title = c.flexString(.title)
        displayTitle = c.flexString(.displayTitle)
        extendedDisplayTitle = c.flexString(.extendedDisplayTitle)
        selected = c.flexBool(.selected) ?? false
        isDefault = c.flexBool(.default) ?? false
        forced = c.flexBool(.forced) ?? false
        key = c.flexString(.key)
        channels = c.flexInt(.channels)
        doviPresent = c.flexBool(.DOVIPresent) ?? false
        colorTrc = c.flexString(.colorTrc)
        providerTitle = c.flexString(.providerTitle)
        codecID = c.flexString(.codecID)
    }
}

struct PlexPart: Decodable, Hashable {
    var id: Int? = nil
    let key: String?
    let container: String?
    /// Where the file sits on the server's disk. Only the pre-roll finder reads it.
    var file: String? = nil
    /// Bytes. Shown before a download starts.
    var size: Int64? = nil
    /// Only filled when the full record was asked for.
    var streams: [PlexStream] = []

    enum CodingKeys: String, CodingKey { case id, key, container, file, size, Stream }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id)
        key = c.flexString(.key)
        container = c.flexString(.container)
        file = c.flexString(.file)
        if let bytes = try? c.decodeIfPresent(Int64.self, forKey: .size) {
            size = bytes
        } else if let text = c.flexString(.size) {
            size = Int64(text)
        }
        streams = (try? c.decodeIfPresent([PlexStream].self, forKey: .Stream)) ?? []
    }
}

struct PlexMedia: Decodable, Hashable {
    let container: String?
    let videoCodec: String?
    let audioCodec: String?
    let videoResolution: String?
    let videoProfile: String?
    let audioChannels: Int?
    let duration: Int?
    let parts: [PlexPart]

    enum CodingKeys: String, CodingKey { case container, videoCodec, audioCodec, videoResolution, videoProfile, audioChannels, duration, Part }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        container = c.flexString(.container)
        videoCodec = c.flexString(.videoCodec)
        audioCodec = c.flexString(.audioCodec)
        videoResolution = c.flexString(.videoResolution)
        videoProfile = c.flexString(.videoProfile)
        audioChannels = c.flexInt(.audioChannels)
        duration = c.flexInt(.duration)
        parts = (try? c.decodeIfPresent([PlexPart].self, forKey: .Part)) ?? []
    }

    /// Plex couldn't read the file: no container, length or video. That is how it lists a file still arriving.
    var isUnfinished: Bool { container == nil && videoCodec == nil && duration == nil }

    /// Short quality badges, like ["4K", "Dolby Vision", "7.1"].
    var badges: [String] {
        var out: [String] = []
        let resolution = (videoResolution ?? "").lowercased()
        if resolution == "sd" {
            out.append("SD")
        } else if resolution.hasSuffix("k") {
            out.append(resolution.uppercased())
        } else if !resolution.isEmpty {
            out.append("\(resolution)p")
        }
        let video = parts.first?.streams.first { $0.kind == .video }
        if video?.doviPresent == true {
            out.append("Dolby Vision")
        } else if let trc = video?.colorTrc?.lowercased(), trc == "smpte2084" || trc == "arib-std-b67" {
            out.append("HDR")
        }
        if let channels = audioChannels {
            switch channels {
            case 8: out.append("7.1")
            case 6: out.append("5.1")
            case 2: out.append("Stereo")
            case 1: out.append("Mono")
            default: break
            }
        }
        return out
    }
}

struct PlexTag: Decodable, Hashable {
    let tag: String
}

struct PlexImage: Decodable, Hashable {
    let type: String?
    let url: String?
}

/// Common Sense Media's own score for a title: the youngest age it suits, stars out of five and
/// one line on why. Plex sends it only with a title's full record, never in lists. Kid profiles
/// also use the age to decide what shows up (TitleAge.swift).
struct CommonSense: Decodable, Hashable {
    let age: Int
    /// 1 to 5, nil when Common Sense gave an age but no stars.
    let stars: Int?
    let oneLiner: String?

    private struct Rating: Decodable {
        let type: String?
        let age: Int?
        let rating: Int?
        enum CodingKeys: String, CodingKey { case type, age, rating }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = c.flexString(.type)
            age = c.flexInt(.age)
            rating = c.flexInt(.rating)
        }
    }

    enum CodingKeys: String, CodingKey { case oneLiner, AgeRating }

    /// Fails without an official age, so a half-empty record shows nothing instead of a guess.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ratings = try c.decode([Rating].self, forKey: .AgeRating)
        guard let official = ratings.first(where: { $0.type == "official" }), let age = official.age, age > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .AgeRating, in: c, debugDescription: "No official age")
        }
        self.age = age
        stars = official.rating.flatMap { (1...5).contains($0) ? $0 : nil }
        let line = c.flexString(.oneLiner)?.trimmingCharacters(in: .whitespacesAndNewlines)
        oneLiner = line?.isEmpty == false ? line : nil
    }

    var ageText: String { "\(age)+" }

    /// For VoiceOver.
    var spoken: String {
        "Common Sense, ages \(age) and up" + (stars.map { ", \($0) out of 5 stars" } ?? "")
    }
}

extension KeyedDecodingContainer {
    /// Plex sends the score as a list of one.
    func commonSense(_ key: K) -> CommonSense? {
        (try? decodeIfPresent([CommonSense].self, forKey: key))?.first
    }
}

/// One movie, show, season, episode or collection.
struct PlexItem: Decodable, Identifiable, Hashable {
    let ratingKey: String
    let key: String
    let guid: String?
    let type: String
    let title: String
    let summary: String?
    let contentRating: String?
    let year: Int?
    let thumb: String?
    let art: String?
    let duration: Int?
    private(set) var viewOffset: Int?
    private(set) var viewCount: Int?
    let index: Int?
    let parentIndex: Int?
    let parentTitle: String?
    let parentRatingKey: String?
    let parentThumb: String?
    let grandparentTitle: String?
    let grandparentRatingKey: String?
    let grandparentGuid: String?
    let grandparentThumb: String?
    let grandparentArt: String?
    let leafCount: Int?
    private(set) var viewedLeafCount: Int?
    let childCount: Int?
    let addedAt: Int?
    /// When Plex last changed the title's record.
    let updatedAt: Int?
    private(set) var lastViewedAt: Int?
    /// For a YouTube video this is the channel name.
    let studio: String?
    /// For an extra: "trailer", "behindTheScenes" and so on.
    let subtype: String?
    let librarySectionID: Int?
    /// A playlist's picture made from its first few titles.
    let composite: String?
    /// "video" or "audio", for a playlist.
    let playlistType: String?
    /// A smart playlist or collection fills itself from a filter.
    let smart: Bool
    private(set) var media: [PlexMedia]
    let genres: [String]
    let images: [PlexImage]
    /// Only on a title's full record.
    let commonSense: CommonSense?

    var id: String { ratingKey }

    enum CodingKeys: String, CodingKey {
        case ratingKey, key, guid, type, title, summary, contentRating, year, thumb, art, duration
        case viewOffset, viewCount, index, parentIndex, parentTitle, parentRatingKey, parentThumb
        case grandparentTitle, grandparentRatingKey, grandparentGuid, grandparentThumb, grandparentArt
        case leafCount, viewedLeafCount, childCount, addedAt, updatedAt, lastViewedAt, studio, subtype, librarySectionID, Media, Genre, Image
        case composite, playlistType, smart, CommonSenseMedia
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = c.flexString(.ratingKey) ?? ""
        key = c.flexString(.key) ?? ""
        guid = c.flexString(.guid)
        type = c.flexString(.type) ?? ""
        title = c.flexString(.title) ?? ""
        summary = c.flexString(.summary)
        contentRating = c.flexString(.contentRating)
        year = c.flexInt(.year)
        thumb = c.flexString(.thumb)
        art = c.flexString(.art)
        duration = c.flexInt(.duration)
        viewOffset = c.flexInt(.viewOffset)
        viewCount = c.flexInt(.viewCount)
        index = c.flexInt(.index)
        parentIndex = c.flexInt(.parentIndex)
        parentTitle = c.flexString(.parentTitle)
        parentRatingKey = c.flexString(.parentRatingKey)
        parentThumb = c.flexString(.parentThumb)
        grandparentTitle = c.flexString(.grandparentTitle)
        grandparentRatingKey = c.flexString(.grandparentRatingKey)
        grandparentGuid = c.flexString(.grandparentGuid)
        grandparentThumb = c.flexString(.grandparentThumb)
        grandparentArt = c.flexString(.grandparentArt)
        leafCount = c.flexInt(.leafCount)
        viewedLeafCount = c.flexInt(.viewedLeafCount)
        childCount = c.flexInt(.childCount)
        addedAt = c.flexInt(.addedAt)
        updatedAt = c.flexInt(.updatedAt)
        lastViewedAt = c.flexInt(.lastViewedAt)
        studio = c.flexString(.studio)
        subtype = c.flexString(.subtype)
        librarySectionID = c.flexInt(.librarySectionID)
        composite = c.flexString(.composite)
        playlistType = c.flexString(.playlistType)
        smart = c.flexBool(.smart) ?? false
        let copies = (try? c.decodeIfPresent([PlexMedia].self, forKey: .Media)) ?? []
        // A finished copy next to an unfinished one is the one to play.
        let whole = copies.filter { !$0.isUnfinished }
        media = whole.isEmpty ? copies : whole
        genres = ((try? c.decodeIfPresent([PlexTag].self, forKey: .Genre)) ?? []).map(\.tag)
        images = (try? c.decodeIfPresent([PlexImage].self, forKey: .Image)) ?? []
        commonSense = c.commonSense(.CommonSenseMedia)
    }

    /// A movie or episode Plex lists but whose file isn't all there yet. Left out of every list as
    /// it is read, so it shows up by itself once Plex has read the finished file.
    var isUnfinished: Bool { (isMovie || isEpisode) && !media.isEmpty && media.allSatisfy(\.isUnfinished) }

    /// The same title with only some of its versions, so playing it picks one of those.
    func only(_ keep: (PlexMedia) -> Bool) -> PlexItem {
        var copy = self
        copy.media = media.filter(keep)
        return copy
    }

    /// The same title with how far it was watched taken from another reading of it.
    func watched(like other: PlexItem) -> PlexItem {
        var copy = self
        (copy.viewOffset, copy.viewCount, copy.lastViewedAt) = (other.viewOffset, other.viewCount, other.lastViewedAt)
        if other.viewedLeafCount != nil { copy.viewedLeafCount = other.viewedLeafCount }
        return copy
    }

    /// A movie, episode or video this profile has ever started, finished or not.
    var wasStarted: Bool { isPlayable && (progress != nil || (viewCount ?? 0) > 0) }

    var isMovie: Bool { type == "movie" }
    var isShow: Bool { type == "show" }
    var isEpisode: Bool { type == "episode" }
    var isPlayable: Bool { isMovie || isEpisode || type == "clip" }
    var isPlaylist: Bool { type == "playlist" }

    /// A collection or playlist name without a trailing note in brackets, so it fits on one line:
    /// "Classic Cartoons (circa 1900-1980)" becomes "Classic Cartoons".
    var shortTitle: String {
        guard let open = title.lastIndex(of: "("), title.hasSuffix(")"), open > title.startIndex else { return title }
        let trimmed = title[..<open].trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? title : trimmed
    }
    var isCollection: Bool { type == "collection" }
    /// A collection or playlist: something that holds other titles.
    var isList: Bool { isPlaylist || isCollection }

    /// The name a kid knows it by: the show for an episode, the title otherwise.
    var familyTitle: String { isEpisode ? (grandparentTitle ?? title) : title }

    /// Poster for the thing a kid would recognise (the show's poster for an episode).
    var posterPath: String? {
        if isPlaylist { return thumb ?? composite }
        return isEpisode ? (grandparentThumb ?? parentThumb ?? thumb) : thumb
    }

    /// Wide picture: the episode still, else the background art.
    var widePath: String? { isEpisode ? (thumb ?? grandparentArt ?? art) : (art ?? thumb) }

    var backdropPath: String? { isEpisode ? (grandparentArt ?? art ?? thumb) : (art ?? thumb) }

    var clearLogoPath: String? { images.first { $0.type == "clearLogo" }?.url }

    /// 0...1 progress through the video, nil when not started.
    var progress: Double? {
        guard let viewOffset, let duration, duration > 0, viewOffset > 0 else { return nil }
        return min(1, Double(viewOffset) / Double(duration))
    }

    var isWatched: Bool {
        if isShow { return (leafCount ?? 0) > 0 && viewedLeafCount == leafCount }
        return (viewCount ?? 0) > 0 && (viewOffset ?? 0) == 0
    }

    /// Ids that identify this title (and the show it belongs to) across libraries.
    var blockKeys: [String] {
        [guid, grandparentGuid, ratingKey, grandparentRatingKey].compactMap { $0 }
    }
}

// MARK: - plex.tv account models

struct PlexPin: Decodable {
    let id: Int
    let code: String
    let authToken: String?
}

struct PlexHomeUser: Codable, Identifiable, Hashable {
    let id: Int
    let uuid: String
    let title: String
    let thumb: String?
    let admin: Bool
    let restricted: Bool
    let protected: Bool
    let guest: Bool

    enum CodingKeys: String, CodingKey { case id, uuid, title, thumb, admin, restricted, protected, guest }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexInt(.id) ?? 0
        uuid = c.flexString(.uuid) ?? ""
        #if DEBUG
        // For pictures and recordings: another name and no photo (MIRU_DEV_ALIAS=Theo=Sam).
        let real = c.flexString(.title) ?? "", stand = (ProcessInfo.processInfo.environment["MIRU_DEV_ALIAS"] ?? "").split(separator: "=").map(String.init)
        title = stand.count == 2 && real == stand[0] ? stand[1] : real
        thumb = stand.count == 2 ? nil : c.flexString(.thumb)
        #else
        title = c.flexString(.title) ?? ""
        thumb = c.flexString(.thumb)
        #endif
        admin = c.flexBool(.admin) ?? false
        restricted = c.flexBool(.restricted) ?? false
        protected = c.flexBool(.protected) ?? false
        guest = c.flexBool(.guest) ?? false
    }
}

struct PlexHomeUsers: Decodable {
    let users: [PlexHomeUser]
}

struct PlexSwitchedUser: Decodable {
    let authToken: String
}

struct PlexConnection: Decodable, Hashable {
    let uri: String
    let local: Bool
    let relay: Bool
}

struct PlexResource: Decodable {
    let name: String
    let provides: String
    let clientIdentifier: String
    let accessToken: String?
    let owned: Bool?
    let connections: [PlexConnection]
}

/// One Plex restriction string, like "contentRating=G%2CPG|label=KidException".
/// A title is allowed when it matches the rating list OR carries one of the labels.
struct PlexFilterString: Equatable {
    private(set) var clauses: [(key: String, values: [String])] = []

    static func == (a: PlexFilterString, b: PlexFilterString) -> Bool { a.raw == b.raw }

    init(_ raw: String) {
        for clause in raw.split(separator: "|") {
            let parts = clause.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let decoded = String(parts[1]).removingPercentEncoding ?? String(parts[1])
            clauses.append((String(parts[0]), decoded.split(separator: ",").map(String.init)))
        }
    }

    func values(_ key: String) -> [String] {
        clauses.first { $0.key == key }?.values ?? []
    }

    /// Replaces a clause. An empty list removes it. Other clauses are left alone.
    mutating func set(_ key: String, _ values: [String]) {
        if let index = clauses.firstIndex(where: { $0.key == key }) {
            if values.isEmpty { clauses.remove(at: index) } else { clauses[index].values = values }
        } else if !values.isEmpty {
            clauses.append((key, values))
        }
    }

    var raw: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return clauses.map { clause in
            let values = clause.values.map { $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0 }
            return "\(clause.key)=\(values.joined(separator: "%2C"))"
        }.joined(separator: "|")
    }
}

/// What Plex already limits a profile to (set in Plex's own settings).
struct PlexUserFilters: Codable, Hashable {
    var movies: String
    var television: String

    var isRestricted: Bool { !movies.isEmpty || !television.isEmpty }

    static func ratings(in filter: String) -> [String] {
        // Looks like "contentRating=G%2CPG|label=KidException"
        for clause in filter.split(separator: "|") {
            let parts = clause.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0] == "contentRating" else { continue }
            let decoded = String(parts[1]).removingPercentEncoding ?? String(parts[1])
            return decoded.split(separator: ",").map(String.init)
        }
        return []
    }

    static func labels(in filter: String) -> [String] {
        filter.split(separator: "|").compactMap { clause in
            let parts = clause.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0] == "label" else { return nil }
            return String(parts[1]).removingPercentEncoding ?? String(parts[1])
        }
    }
}
