import Observation
import SwiftUI

/// The live TV guide and the link from each program to the same title in the library.
/// The guide comes from the Live TV Plex server; the video comes from the main library.
@Observable
@MainActor
final class LiveGuide {
    private(set) var data = LiveGuideData()
    private(set) var loaded = false
    /// True when the Live TV server didn't answer and a saved guide is showing.
    private(set) var usingSavedCopy = false
    private(set) var loadedAt = Date.distantPast

    private var server: (api: LiveTVAPI, guideID: String)?
    private var episodesByShow: [String: [PlexItem]] = [:]
    private var adsByCollection: [String: [PlexItem]] = [:]
    /// The one load of the ad lists, shared by every channel that asks while it runs.
    @ObservationIgnored private var adsTask: Task<Void, Never>?

    /// The library's titles by name, for their pictures. Nil until the title list has been read.
    private var library: Titles?

    var isStale: Bool { Date().timeIntervalSince(loadedAt) > 15 * 60 }

    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "live-guide.json")
    }

    /// Shows the saved guide at once, then fetches a fresh one (the next 36 hours).
    func load(session: Session) async {
        // The title list loads alongside, so the cards open with their pictures.
        let titles = Task { await loadTitles(session: session) }
        defer { loaded = true }
        if data.isEmpty, let saved = savedGuide {
            let guide = LiveGuideData.parse(saved)
            if !guide.isEmpty {
                data = guide
                usingSavedCopy = true
                loaded = true
            }
        }
        if server == nil { server = await LiveTVAPI.find(userToken: session.userToken) }
        if let server, let fresh = try? await server.api.grid(guideID: server.guideID, from: Date(), to: Date().addingTimeInterval(36 * 3600)) {
            let guide = LiveGuideData.parse(fresh)
            if !guide.isEmpty {
                data = guide
                usingSavedCopy = false
                loadedAt = Date()
                keep(fresh)
            }
        } else {
            // The laptop may be asleep. Look for it again next time.
            server = nil
        }
        await titles.value
    }

    /// The made-up guide is never saved, and a saved real one never shows while somebody looks around.
    private var savedGuide: Data? {
        if Sample.isOn { return nil }
        return try? Data(contentsOf: Self.cacheURL)
    }

    private func keep(_ guide: Data) {
        if Sample.isOn { return }
        try? guide.write(to: Self.cacheURL, options: .atomic)
    }

    // MARK: Pictures

    /// Reads the family library's titles, so `picture` can answer. Quick once the title list is in.
    func loadTitles(session: Session) async {
        library = Titles(await session.loadCatalog())
    }

    /// The shape and size of a picture. A screen taller than it is wide shows the poster, everything else
    /// the wide picture, whichever loses less at the edges. The small ones are for cards, and stand in until a full one arrives.
    enum PictureSize {
        case card, wide, smallTall, tall

        static func full(for space: CGSize) -> PictureSize { isTall(space) ? .tall : .wide }
        static func small(for space: CGSize) -> PictureSize { isTall(space) ? .smallTall : .card }
        static func isTall(_ space: CGSize) -> Bool { space.width < space.height }

        var pixels: (width: Int, height: Int) {
            switch self {
            case .card: (800, 450)
            case .wide: (1280, 720)
            case .smallTall: (480, 720)
            case .tall: (860, 1280)
            }
        }
        var isTall: Bool { self == .tall || self == .smallTall }
    }

    /// The guide only sends small posters (342 pixels wide), and some addresses only the Live TV computer
    /// can open, so the family library's picture of the same title comes first. Nothing until the library
    /// is known, so a card never changes its picture.
    func picture(_ program: LiveProgram?, _ size: PictureSize, session: Session) -> URL? {
        guard let library, let program else { return nil }
        let item = library.title(for: program)
        let path = size.isTall ? item?.thumb ?? item?.art : item?.art
        return session.api.imageURL(path, width: size.pixels.width, height: size.pixels.height) ?? program.art
    }

    /// Shows by name, and movies by name with the year settling two of one name.
    struct Titles {
        private var shows: [String: PlexItem] = [:]
        private var movies: [String: [PlexItem]] = [:]

        @MainActor init(_ catalog: [PlexItem]) {
            for item in catalog {
                let name = LiveGuide.normal(item.title)
                if item.isShow {
                    // Two shows of one name: the first with a wide picture.
                    if shows[name]?.art == nil { shows[name] = item }
                } else if item.isMovie {
                    movies[name, default: []].append(item)
                }
            }
        }

        @MainActor func title(for program: LiveProgram) -> PlexItem? {
            let name = LiveGuide.normal(program.title)
            if program.isEpisode { return shows[name] }
            let named = movies[name] ?? []
            return named.first { $0.year == program.year } ?? named.first
        }
    }

    // MARK: Finding a program in the library

    private static func normal(_ title: String) -> String {
        title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The library's copy of what the guide lists: the movie, or that episode of the show.
    func libraryItem(for program: LiveProgram, session: Session) async -> PlexItem? {
        let catalog = await session.loadCatalog()
        return await Self.match(program, in: catalog) { show in
            if let cached = self.episodesByShow[show.ratingKey] { return cached }
            let episodes = (try? await session.api.episodes(showRatingKey: show.ratingKey)) ?? []
            if !episodes.isEmpty { self.episodesByShow[show.ratingKey] = episodes }
            return episodes
        }
    }

    /// Titles in the guide come from the same Plex library, so names match exactly.
    /// The year settles two movies with one name.
    static func match(_ program: LiveProgram, in catalog: [PlexItem], episodes: (PlexItem) async -> [PlexItem]) async -> PlexItem? {
        let wanted = normal(program.title)
        if program.isEpisode {
            for show in catalog where show.isShow && normal(show.title) == wanted {
                let list = await episodes(show)
                if let season = program.season, let number = program.episode,
                   let found = list.first(where: { $0.parentIndex == season && $0.index == number }) {
                    return found
                }
                if let name = program.episodeTitle, let found = list.first(where: { normal($0.title) == normal(name) }) {
                    return found
                }
            }
            return nil
        }
        let movies = catalog.filter { $0.isMovie && normal($0.title) == wanted }
        if let year = program.year, let exact = movies.first(where: { $0.year == year }) { return exact }
        return movies.first
    }

    // MARK: Ads

    /// Reads the ad clips once: every collection in the Commercials library.
    /// Loads the ad lists once. It runs on its own, so switching channels mid-load can't cut it short,
    /// and a load that came back empty is tried again next time.
    private func loadAds(session: Session) async {
        if adsTask == nil || (adsTaskDone && adsByCollection.isEmpty) {
            adsTaskDone = false
            adsTask = Task { @MainActor in
                defer { self.adsTaskDone = true }
                guard let section = await session.commercialsSection() else { return }
                let collections = (try? await session.api.collections(section: section.key)) ?? []
                for collection in collections {
                    let items = (try? await session.api.collectionItems(ratingKey: collection.ratingKey)) ?? []
                    if !items.isEmpty { self.adsByCollection[collection.title] = items }
                }
            }
        }
        await adsTask?.value
    }

    @ObservationIgnored private var adsTaskDone = false

    #if DEBUG
    /// For testing changeovers: these titles, by rating key, back to back in short pieces from now on.
    /// MIRU_DEV_PIECES="19912,19154" with MIRU_DEV_PIECE_SECONDS="20".
    func devPieces(session: Session) async -> [LiveSegment]? {
        let env = ProcessInfo.processInfo.environment
        guard let keys = env["MIRU_DEV_PIECES"]?.split(separator: ","), !keys.isEmpty else { return nil }
        let seconds = env["MIRU_DEV_PIECE_SECONDS"].flatMap(Double.init) ?? 20
        var pieces: [LiveSegment] = []
        var start = Date()
        for key in keys {
            guard let item = try? await session.api.metadata(ratingKey: String(key)) else { continue }
            pieces.append(LiveSegment(kind: .program, item: item, start: start, end: start.addingTimeInterval(seconds)))
            start += seconds
        }
        return pieces
    }
    #endif

    /// Everything that plays during one program's slot: the title, then ads when the channel has them.
    func segments(for program: LiveProgram, channel: LiveChannel, session: Session) async -> [LiveSegment] {
        guard let item = await libraryItem(for: program, session: session) else { return [] }
        let length = min(Double(item.duration ?? 0) / 1000, program.length)
        guard length > 0 else { return [] }
        let showEnd = program.start.addingTimeInterval(length)
        var segments = [LiveSegment(kind: .program, item: item, start: program.start, end: showEnd)]
        if let collection = AdBreaks.collections[channel.name] {
            await loadAds(session: session)
            segments += AdBreaks.fill(
                from: showEnd, until: program.end, channel: channel.id,
                ads: adsByCollection[collection] ?? [],
                stationID: adsByCollection["Station ID \(channel.name)"]?.first
            )
        }
        return segments
    }
}
