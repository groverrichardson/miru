import Foundation

/// One channel in the guide.
struct LiveChannel: Identifiable, Hashable {
    /// The channel number as the guide has it ("20").
    let id: String
    let number: Int
    let name: String
    let logo: URL?
}

/// One thing on the schedule: an episode or a movie, with when it airs.
struct LiveProgram: Identifiable, Hashable {
    let channel: String
    /// The movie's title, or the show's for an episode.
    let title: String
    let episodeTitle: String?
    let season: Int?
    let episode: Int?
    let year: Int?
    let summary: String?
    let rating: String?
    let art: URL?
    let start: Date
    let end: Date

    var id: String { "\(channel)|\(Int(start.timeIntervalSince1970))" }
    var isEpisode: Bool { episodeTitle != nil || season != nil }
    var length: TimeInterval { end.timeIntervalSince(start) }

    /// "S2 E5 · The Pie Episode" for an episode, the year for a movie.
    var detail: String? {
        if isEpisode {
            let code = (season != nil && episode != nil) ? "S\(season!) E\(episode!)" : nil
            return [code, episodeTitle].compactMap { $0 }.joined(separator: " · ")
        }
        return year.map(String.init)
    }

    func progress(at date: Date) -> Double {
        guard length > 0 else { return 0 }
        return min(1, max(0, date.timeIntervalSince(start) / length))
    }
}

/// The whole guide: channels in number order, and each channel's programs in time order.
struct LiveGuideData {
    var channels: [LiveChannel] = []
    var programs: [String: [LiveProgram]] = [:]

    var isEmpty: Bool { channels.isEmpty }

    func program(on channel: String, at date: Date) -> LiveProgram? {
        programs[channel]?.first { !(date < $0.start) && date < $0.end }
    }

    func next(on channel: String, after date: Date) -> LiveProgram? {
        programs[channel]?.first { $0.start > date }
    }

    /// Reads Plex's guide grid. Each item is a title with one or more airings.
    static func parse(_ data: Data) -> LiveGuideData {
        struct Envelope: Decodable {
            let MediaContainer: Container
            struct Container: Decodable { let Metadata: [Item]? }
        }
        struct Item: Decodable {
            let type: String?
            let title: String?
            let grandparentTitle: String?
            let parentIndex: Int?
            let index: Int?
            let year: Int?
            let summary: String?
            let contentRating: String?
            let thumb: String?
            let grandparentThumb: String?
            let art: String?
            let Media: [Airing]?
        }
        struct Airing: Decodable {
            let channelVcn: String?
            let channelCallSign: String?
            let channelThumb: String?
            let beginsAt: Double?
            let endsAt: Double?
        }
        guard let items = (try? JSONDecoder().decode(Envelope.self, from: data))?.MediaContainer.Metadata else { return LiveGuideData() }
        var channels: [String: LiveChannel] = [:]
        var programs: [String: [LiveProgram]] = [:]
        for item in items {
            let isEpisode = item.type == "episode"
            for airing in item.Media ?? [] {
                guard let vcn = airing.channelVcn, let begins = airing.beginsAt, let ends = airing.endsAt, ends > begins else { continue }
                if channels[vcn] == nil {
                    // The call sign reads "20 Disney Classics": the number, then the name.
                    var name = airing.channelCallSign ?? vcn
                    if name.hasPrefix(vcn + " ") { name = String(name.dropFirst(vcn.count + 1)) }
                    channels[vcn] = LiveChannel(id: vcn, number: Int(Double(vcn) ?? 0), name: name, logo: airing.channelThumb.flatMap(URL.init))
                }
                programs[vcn, default: []].append(LiveProgram(
                    channel: vcn,
                    title: (isEpisode ? item.grandparentTitle : item.title) ?? item.title ?? "",
                    episodeTitle: isEpisode ? item.title : nil,
                    season: isEpisode ? item.parentIndex : nil,
                    episode: isEpisode ? item.index : nil,
                    year: item.year,
                    summary: item.summary,
                    rating: item.contentRating,
                    art: (item.art ?? item.grandparentThumb ?? item.thumb).flatMap(URL.init),
                    start: Date(timeIntervalSince1970: begins),
                    end: Date(timeIntervalSince1970: ends)
                ))
            }
        }
        var guide = LiveGuideData()
        guide.channels = channels.values.sorted { ($0.number, $0.name) < ($1.number, $1.name) }
        guide.programs = programs.mapValues { $0.sorted { $0.start < $1.start } }
        return guide
    }
}

/// The Plex server that carries the Live TV guide (a second server next to the main library).
struct LiveTVAPI {
    let baseURL: URL
    let token: String

    /// The guide's id on this server ("tv.plex.providers.epg.xmltv:2"), or nil when it has no Live TV.
    func guideID() async -> String? {
        struct Envelope: Decodable {
            let MediaContainer: Container
            struct Container: Decodable { let Dvr: [Dvr]? }
            struct Dvr: Decodable { let epgIdentifier: String? }
        }
        let request = PlexHTTP.request(baseURL.appendingPathComponent("livetv/dvrs"), token: token, timeout: 8)
        return (try? await PlexHTTP.json(Envelope.self, for: request))?.MediaContainer.Dvr?.first?.epgIdentifier
    }

    /// The raw guide between two times, as the server sent it (so it can be kept for later).
    func grid(guideID: String, from: Date, to: Date) async throws -> Data {
        // Built by hand: the filter operators (>= and <=) sit inside the parameter names.
        let query = "type=1,4&sort=beginsAt&endsAt%3E=\(Int(from.timeIntervalSince1970))&beginsAt%3C=\(Int(to.timeIntervalSince1970))"
        let url = URL(string: baseURL.absoluteString + "/\(guideID)/grid?" + query)!
        return try await PlexHTTP.data(for: PlexHTTP.request(url, token: token, timeout: 30))
    }

    /// Looks through the profile's servers for one with a Live TV guide.
    static func find(userToken: String) async -> (api: LiveTVAPI, guideID: String)? {
        guard let servers = try? await PlexServerFinder.reachable(userToken: userToken) else { return nil }
        for server in servers {
            let api = LiveTVAPI(baseURL: server.baseURL, token: server.token)
            if let id = await api.guideID() { return (api, id) }
        }
        return nil
    }
}

/// One stretch of a channel: a title or an ad, with when it starts on the clock.
struct LiveSegment: Identifiable, Hashable {
    enum Kind: Hashable { case program, ad }
    let kind: Kind
    let item: PlexItem
    let start: Date
    let end: Date
    /// Where in the file this stretch begins (0 unless joining mid-way).
    var id: String { "\(item.ratingKey)|\(Int(start.timeIntervalSince1970))" }
}

/// Fills the time left in a block after its episode with ads, the same way for everybody.
enum AdBreaks {
    /// Which ad collection a channel uses, by channel name. Channels not listed here have no ads.
    static let collections = Edition.adCollections

    /// A small repeatable random number maker, so every device picks the same ads for the same break.
    struct Seeded: RandomNumberGenerator {
        private var state: UInt64
        init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    static func seed(channel: String, start: Date) -> UInt64 {
        var hash: UInt64 = 1469598103934665603
        for byte in "\(channel)|\(Int(start.timeIntervalSince1970))".utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return hash
    }

    /// Ads to cover `from` up to `until`. The last one is cut off when the next show starts.
    /// `stationID` plays first when the channel has one.
    static func fill(from: Date, until: Date, channel: String, ads: [PlexItem], stationID: PlexItem? = nil) -> [LiveSegment] {
        var gap = until.timeIntervalSince(from)
        // Not worth starting an ad for a couple of seconds.
        guard gap >= 5 else { return [] }
        var generator = Seeded(seed: seed(channel: channel, start: from))
        // Sorted first so the shuffle starts from the same order on every device.
        var pool = ads.filter { ($0.duration ?? 0) > 3000 }.sorted { $0.ratingKey < $1.ratingKey }
        pool.shuffle(using: &generator)
        var queue: [PlexItem] = (stationID.map { [$0] } ?? []) + pool
        var segments: [LiveSegment] = []
        var cursor = from
        while gap >= 5, !queue.isEmpty {
            let ad = queue.removeFirst()
            let length = min(Double(ad.duration ?? 0) / 1000, gap)
            segments.append(LiveSegment(kind: .ad, item: ad, start: cursor, end: cursor.addingTimeInterval(length)))
            cursor = cursor.addingTimeInterval(length)
            gap -= length
        }
        return segments
    }
}
