import Foundation

/// Talks to the Plex Media Server as one profile. The server itself hides
/// whatever that profile isn't allowed to see.
struct PlexServerAPI {
    let baseURL: URL
    let token: String

    #if DEBUG
    /// For trying the player on the family's server: no watch history, and no caption files kept.
    static let leavesNoTrace = ProcessInfo.processInfo.environment["MIRU_DEV_QUIET"] != nil
    #else
    static let leavesNoTrace = false
    #endif

    private func url(_ path: String, _ query: [(String, String)] = []) -> URL {
        // `path` can already carry a query string (hub keys do).
        var parts = URLComponents(string: baseURL.absoluteString + path)!
        var items = parts.queryItems ?? []
        items.append(contentsOf: query.map { URLQueryItem(name: $0.0, value: $0.1) })
        parts.queryItems = items.isEmpty ? nil : items
        return parts.url!
    }

    private func list(_ path: String, _ query: [(String, String)] = []) async throws -> PlexItemList {
        let request = PlexHTTP.request(url(path, query), token: token)
        return try await PlexHTTP.json(PlexEnvelope<PlexItemList>.self, for: request).MediaContainer
    }

    private static func page(_ start: Int, _ size: Int) -> [(String, String)] {
        [("X-Plex-Container-Start", String(start)), ("X-Plex-Container-Size", String(size))]
    }

    // MARK: Browse

    func sections() async throws -> [PlexSection] {
        try await list("/library/sections").directories
    }

    func continueWatching() async throws -> [PlexItem] {
        try await list("/hubs/continueWatching/items").items
    }

    /// type: 1 = movies, 2 = shows.
    func items(
        section: String,
        type: Int,
        sort: String? = nil,
        filters: [(String, String)] = [],
        start: Int = 0,
        size: Int = 60
    ) async throws -> [PlexItem] {
        try await itemsPage(section: section, type: type, sort: sort, filters: filters, start: start, size: size).items
    }

    /// One page of a long list. To read a list to its end, go by `isLast(asked:)` and move on by the size
    /// asked for, never by `items.count`: unfinished titles are already left out of `items`.
    func itemsPage(
        section: String,
        type: Int,
        sort: String? = nil,
        filters: [(String, String)] = [],
        start: Int,
        size: Int
    ) async throws -> PlexItemList {
        var query = [("type", String(type))] + filters + Self.page(start, size)
        if let sort { query.append(("sort", sort)) }
        return try await list("/library/sections/\(section)/all", query)
    }

    func collections(section: String) async throws -> [PlexItem] {
        try await list("/library/sections/\(section)/collections").items
    }

    func collectionItems(ratingKey: String) async throws -> [PlexItem] {
        try await list("/library/collections/\(ratingKey)/children").items
    }

    // MARK: Playlists (each profile has its own)

    /// This profile's video playlists.
    func playlists() async throws -> [PlexItem] {
        try await list("/playlists", [("playlistType", "video")]).items
    }

    func playlistItems(ratingKey: String) async throws -> [PlexItem] {
        try await list("/playlists/\(ratingKey)/items").items
    }

    /// The server's own id, which playlist changes need to name a title.
    func machineIdentifier() async throws -> String {
        struct Identity: Decodable { let machineIdentifier: String }
        let request = PlexHTTP.request(url("/identity"), token: token)
        return try await PlexHTTP.json(PlexEnvelope<Identity>.self, for: request).MediaContainer.machineIdentifier
    }

    private func libraryURI(ratingKey: String, machine: String) -> String {
        "server://\(machine)/com.plexapp.plugins.library/library/metadata/\(ratingKey)"
    }

    /// Makes a new playlist for this profile holding one title (a show brings all its episodes).
    func createPlaylist(title: String, with ratingKey: String) async throws -> PlexItem? {
        let machine = try await machineIdentifier()
        let query = [("type", "video"), ("title", title), ("smart", "0"), ("uri", libraryURI(ratingKey: ratingKey, machine: machine))]
        let request = PlexHTTP.request(url("/playlists", query), method: "POST", token: token)
        return try await PlexHTTP.json(PlexEnvelope<PlexItemList>.self, for: request).MediaContainer.items.first
    }

    /// Writes a playlist's description. Plex keeps about 32,000 characters.
    func describePlaylist(_ playlistKey: String, _ text: String) async throws {
        try await PlexHTTP.data(for: PlexHTTP.request(url("/playlists/\(playlistKey)", [("summary", text)]), method: "PUT", token: token))
    }

    func addToPlaylist(_ playlistKey: String, ratingKey: String) async throws {
        let machine = try await machineIdentifier()
        let request = PlexHTTP.request(url("/playlists/\(playlistKey)/items", [("uri", libraryURI(ratingKey: ratingKey, machine: machine))]),
                                       method: "PUT", token: token)
        try await PlexHTTP.data(for: request)
    }

    // MARK: Collections (shared by everyone on the server, so only the owner can change them)

    /// Makes a new collection in a library holding one movie or show.
    func createCollection(title: String, section: Int, type: Int, with ratingKey: String) async throws {
        let machine = try await machineIdentifier()
        let query = [("type", String(type)), ("title", title), ("smart", "0"), ("sectionId", String(section)),
                     ("uri", libraryURI(ratingKey: ratingKey, machine: machine))]
        try await PlexHTTP.data(for: PlexHTTP.request(url("/library/collections", query), method: "POST", token: token))
    }

    func addToCollection(_ collectionKey: String, ratingKey: String) async throws {
        let machine = try await machineIdentifier()
        let request = PlexHTTP.request(url("/library/collections/\(collectionKey)/items", [("uri", libraryURI(ratingKey: ratingKey, machine: machine))]),
                                       method: "PUT", token: token)
        try await PlexHTTP.data(for: request)
    }

    func deletePlaylist(_ playlistKey: String) async throws {
        try await PlexHTTP.data(for: PlexHTTP.request(url("/playlists/\(playlistKey)"), method: "DELETE", token: token))
    }

    func metadata(ratingKey: String) async throws -> PlexItem? {
        async let mine = watchState(ratingKey: ratingKey)
        let item = try await list("/library/metadata/\(ratingKey)").items.first
        guard let item, let seen = await mine else { return item }
        return item.watched(like: seen)
    }

    /// Where this profile is in a title. The first time a title's own record is asked for, Plex fills in the owner's
    /// watch state for whoever asks. Read as a list
    /// of one it's always the asker's.
    private func watchState(ratingKey: String) async -> PlexItem? {
        try? await list("/library/all", [("id", ratingKey)]).items.first { $0.ratingKey == ratingKey }
    }

    /// Full records for several titles at once, without the heavy parts. Lists leave out the
    /// Common Sense score, these have it. Titles this profile can't see are simply missing.
    func fullRecords(ratingKeys: [String]) async throws -> [PlexItem] {
        guard !ratingKeys.isEmpty else { return [] }
        let query = [
            ("excludeElements", "Media,Role,Director,Writer,Producer,Image,Rating,Guid,Country,Collection,Label,UltraBlurColors"),
            ("excludeFields", "summary,tagline"),
        ]
        // The first time Plex looks up a score it can take most of a minute for a batch.
        let request = PlexHTTP.request(url("/library/metadata/" + ratingKeys.joined(separator: ","), query), token: token, timeout: 60)
        return try await PlexHTTP.json(PlexEnvelope<PlexItemList>.self, for: request).MediaContainer.items
    }

    /// Seasons of a show, or episodes of a season.
    func children(ratingKey: String) async throws -> [PlexItem] {
        try await list("/library/metadata/\(ratingKey)/children").items
    }

    /// Every episode of a show, in order.
    func episodes(showRatingKey: String) async throws -> [PlexItem] {
        try await list("/library/metadata/\(showRatingKey)/allLeaves").items
    }

    func search(_ text: String, limit: Int = 12) async throws -> [PlexItem] {
        let hubs = try await list("/hubs/search", [("query", text), ("limit", String(limit))]).hubs
        let wanted = ["show", "movie", "episode"]
        return wanted.flatMap { kind in hubs.first { $0.type == kind }?.items ?? [] }
    }

    /// When movies were last watched to the end, by title key, in milliseconds. Plex writes one of these when a
    /// playing movie is finished, never for one stopped partway. Only the owner's token sees every profile's.
    func finishedMovies(by accounts: Set<Int>, since: Int) async throws -> [String: Int] {
        struct Rows: Decodable {
            struct Row: Decodable { let ratingKey: String?; let viewedAt: Int?; let accountID: Int? }
            let Metadata: [Row]?
        }
        let movies = try await sections().filter { $0.type == "movie" && !Session.isYouTube($0) }.map(\.key)
        func all(_ ids: [String]) -> String { ids.sorted().joined(separator: ",") }
        let query = [("accountID", all(accounts.map(String.init))), ("librarySectionID", all(movies)), ("viewedAt>", String(since / 1000)), ("sort", "viewedAt:desc")]
        let request = PlexHTTP.request(url("/status/sessions/history/all", query + Self.page(0, 5000)), token: token)
        let rows = try await PlexHTTP.json(PlexEnvelope<Rows>.self, for: request).MediaContainer.Metadata ?? []
        return rows.reduce(into: [:]) { found, row in
            guard let key = row.ratingKey, let at = row.viewedAt, let who = row.accountID, accounts.contains(who) else { return }
            found[key] = max(found[key] ?? 0, at * 1000)
        }
    }

    // MARK: Grown-up side

    /// The server's own home shelves (Recently Added, Popular, curated lists and so on), as the
    /// server sent them so they can be saved and shown at once next time. Plex can take ten
    /// seconds to build these when it hasn't for a while.
    func homeHubsData(count: Int = 16) async throws -> Data {
        try await PlexHTTP.data(for: PlexHTTP.request(url("/hubs", [("count", String(count))]), token: token, timeout: 40))
    }

    static func hubs(from data: Data) -> [PlexHub] {
        (try? JSONDecoder().decode(PlexEnvelope<PlexItemList>.self, from: data).MediaContainer.hubs) ?? []
    }

    /// Every item on one shelf. `key` comes from the shelf itself and may carry a query.
    func hubItems(key: String, size: Int = 40) async throws -> [PlexItem] {
        try await list(key, Self.page(0, size)).items
    }

    /// The full record with cast, scores, extras, related shelves and intro/credits markers.
    func details(ratingKey: String) async throws -> (item: PlexItem, details: PlexTitleDetails)? {
        let query = [("includeExtras", "1"), ("includeRelated", "1"), ("includeMarkers", "1"), ("includeChapters", "1")]
        let request = PlexHTTP.request(url("/library/metadata/\(ratingKey)", query), token: token)
        async let mine = watchState(ratingKey: ratingKey)
        let data = try await PlexHTTP.data(for: request)
        let items = try JSONDecoder().decode(PlexEnvelope<PlexItemList>.self, from: data).MediaContainer.items
        let details = try JSONDecoder().decode(PlexEnvelope<PlexDetailsList>.self, from: data).MediaContainer.details
        guard let item = items.first, let detail = details.first else { return nil }
        return (await mine.map(item.watched) ?? item, detail)
    }

    /// The server's copy of a title by its Plex id ("plex://show/..."), if it has one. A direct
    /// check that doesn't depend on a title list loaded earlier.
    func item(guid: String) async throws -> PlexItem? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = guid.addingPercentEncoding(withAllowedCharacters: allowed) ?? guid
        // With the type, Plex includes the file details, which tell an unfinished download apart.
        let types = ["movie": 1, "show": 2, "season": 3, "episode": 4]
        let type = types.first { guid.hasPrefix("plex://\($0.key)/") }.map { "&type=\($0.value)" } ?? ""
        let request = PlexHTTP.request(URL(string: baseURL.absoluteString + "/library/all?guid=" + encoded + type)!, token: token)
        return try await PlexHTTP.json(PlexEnvelope<PlexItemList>.self, for: request).MediaContainer.items.first
    }

    /// Which of these Plex ids the server has, checked one by one, eight at a time.
    func itemsOnServer(guids: [String]) async -> [String: PlexItem] {
        var found: [String: PlexItem] = [:]
        let unique = Array(Set(guids))
        for start in stride(from: 0, to: unique.count, by: 8) {
            await withTaskGroup(of: (String, PlexItem?).self) { group in
                for guid in unique[start..<min(start + 8, unique.count)] {
                    group.addTask { (guid, try? await self.item(guid: guid)) }
                }
                for await (guid, item) in group { if let item { found[guid] = item } }
            }
        }
        return found
    }

    /// Genres used in one library, for the filter menu.
    func genres(section: String, type: Int) async throws -> [PlexGenre] {
        let request = PlexHTTP.request(url("/library/sections/\(section)/genre", [("type", String(type))]), token: token)
        return try await PlexHTTP.json(PlexEnvelope<PlexGenreList>.self, for: request).MediaContainer.genres
    }

    /// How many titles a library listing has in all, for paging.
    func count(section: String, type: Int, filters: [(String, String)] = []) async throws -> Int {
        let page = try await list("/library/sections/\(section)/all", [("type", String(type))] + filters + Self.page(0, 0))
        return page.totalSize ?? page.size ?? 0
    }

    /// A server path (a trailer, a subtitle file) as a full address the player can open.
    func mediaURL(path: String) -> URL? {
        guard !path.isEmpty else { return nil }
        if Sample.isOn { return Sample.film(path) }
        if path.hasPrefix("http") { return URL(string: path) }
        return url(path, [("X-Plex-Token", token)])
    }

    // MARK: Repackaging (for the floating window)

    /// Tells Plex this player takes HEVC, EAC3 and AC3 inside its stream, so the picture and
    /// most sound are copied as they are and only the wrapper changes.
    /// The pieces must be MP4: Plex's usual ones (MPEG-TS) give Apple's player sound and no picture
    /// when the video is HEVC.
    static let repackageProfile = "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4"
        + "&videoCodec=hevc,h264&audioCodec=aac,ac3,eac3&replace=true)"

    /// A stream Apple's player can float: the server rewraps the file (an MKV, say) on the fly,
    /// starting at `offset` seconds. Times in it match the file's own.
    func repackagedURL(for item: PlexItem, offset: Double, session: String) -> URL {
        streamURL(for: item, offset: offset, session: session, resolution: "3840x2160", maxKbps: 200_000)
    }

    /// A smaller stream for a weak connection away from home: Plex shrinks the picture to 720p
    /// and about 2 Mbps when the file is bigger than that, and sends it in short pieces that
    /// ride out a bad patch better than one long download of the original file.
    func lightStreamURL(for item: PlexItem, offset: Double, session: String) -> URL {
        streamURL(for: item, offset: offset, session: session, resolution: "1280x720", maxKbps: 2_000)
    }

    /// True when this server is reached over the internet (cell data, someone else's Wi-Fi)
    /// rather than the home network.
    var isAwayFromHome: Bool { !Self.isHomeAddress(baseURL.host ?? "") }

    static func isHomeAddress(_ host: String) -> Bool {
        // plex.direct names spell the address with dashes: 192-168-68-64.<id>.plex.direct
        let address = host.hasSuffix(".plex.direct")
            ? (host.split(separator: ".").first.map(String.init) ?? "").replacingOccurrences(of: "-", with: ".")
            : host
        let parts = address.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return address == "localhost" || address.hasSuffix(".local") }
        switch (parts[0], parts[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    private func streamURL(for item: PlexItem, offset: Double, session: String, resolution: String, maxKbps: Int) -> URL {
        // The profile hint is full of "&", "=" and "+", which a normal query leaves as they are,
        // so every value is escaped strictly here.
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let query: [(String, String)] = [
            ("path", "/library/metadata/\(item.ratingKey)"),
            ("mediaIndex", "0"), ("partIndex", "0"),
            ("protocol", "hls"), ("directPlay", "0"), ("directStream", "1"), ("directStreamAudio", "1"),
            ("fastSeek", "1"), ("offset", String(Int(max(0, offset)))), ("subtitles", "none"),
            ("videoResolution", resolution), ("maxVideoBitrate", String(maxKbps)),
            ("session", session),
            ("X-Plex-Client-Profile-Extra", Self.repackageProfile),
            ("X-Plex-Token", token),
            ("X-Plex-Client-Identifier", PlexClientInfo.clientIdentifier),
            ("X-Plex-Product", PlexClientInfo.product),
            ("X-Plex-Platform", "iOS"),
            ("X-Plex-Device", "iPhone"),
        ]
        let encoded = query.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&")
        return URL(string: baseURL.absoluteString + "/video/:/transcode/universal/start.m3u8?" + encoded)!
    }

    /// Asks Plex to agree to a stream before it is opened, as Plex's own apps do. Without this it
    /// refuses (400) a title whose last stream only just ended.
    func approveStream(_ stream: URL) async {
        guard var parts = URLComponents(url: stream, resolvingAgainstBaseURL: false) else { return }
        parts.path = parts.path.replacingOccurrences(of: "start.m3u8", with: "decision")
        guard let decision = parts.url else { return }
        var request = PlexHTTP.request(decision, token: token)
        request.timeoutInterval = 5
        _ = try? await PlexHTTP.data(for: request)
    }

    /// Ends a repackaged stream so the server stops working on it.
    func stopRepackaging(session: String) async {
        let request = PlexHTTP.request(url("/video/:/transcode/universal/stop", [("session", session)]), token: token)
        _ = try? await PlexHTTP.data(for: request)
    }

    /// Makes an audio track this profile's pick for a file, the way other Plex apps do when you choose one.
    func selectAudio(partID: Int, streamID: Int) async {
        let request = PlexHTTP.request(url("/library/parts/\(partID)", [("audioStreamID", String(streamID)), ("allParts", "1")]),
                                       method: "PUT", token: token)
        _ = try? await PlexHTTP.data(for: request)
    }

    // MARK: Subtitles from OpenSubtitles (owner only)

    /// English subtitles Plex can fetch online for a title, best first.
    func onlineSubtitles(ratingKey: String) async -> [OnlineSubtitle] {
        let request = PlexHTTP.request(url("/library/metadata/\(ratingKey)/subtitles",
                                           [("language", "en"), ("hearingImpaired", "0"), ("forced", "0")]), token: token)
        guard let found = try? await PlexHTTP.json(PlexEnvelope<OnlineSubtitleList>.self, for: request) else { return [] }
        return found.MediaContainer.Stream ?? []
    }

    /// Has Plex download one and keep it next to the video, so every device gets it.
    func saveSubtitle(ratingKey: String, key: String) async -> Bool {
        if Self.leavesNoTrace { return false }
        let request = PlexHTTP.request(url("/library/metadata/\(ratingKey)/subtitles", [
            ("key", key), ("codec", "srt"), ("language", "en"), ("hearingImpaired", "0"), ("forced", "0"), ("providerTitle", "OpenSubtitles"),
        ]), method: "PUT", token: token)
        return (try? await PlexHTTP.data(for: request)) != nil
    }

    /// Adds a caption file to a title, next to the ones it has. With its language, or Plex lists it as Unknown.
    /// It also turns the new one on for the owner, so what was on before is put back.
    func addSubtitle(ratingKey: String, title: String, srt: String) async -> Bool {
        if Self.leavesNoTrace { return false }
        func files() async throws -> [PlexStream] {
            try await details(ratingKey: ratingKey)?.item.media.first?.parts.first?.streams.filter { $0.kind == .subtitle && $0.key != nil } ?? []
        }
        func post(_ title: String, _ words: Data, language: String = "eng") async -> Bool {
            var request = PlexHTTP.request(url("/library/metadata/\(ratingKey)/subtitles", [("title", title + ".srt"), ("format", "srt"), ("language", language)]), method: "POST", token: token)
            request.httpBody = words
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            request.setValue("text/plain, */*", forHTTPHeaderField: "Accept")
            return (try? await PlexHTTP.data(for: request)) != nil
        }
        let before = try? await details(ratingKey: ratingKey)?.item.media.first?.parts.first
        // Plex throws out a file it downloaded itself when another is added. A copy
        // of each comes first, and without one nothing is added.
        var copies: [(stream: PlexStream, words: Data)] = []
        for stream in before?.streams ?? [] where stream.kind == .subtitle && !stream.byMiru {
            guard let key = stream.key else { continue }
            guard let words = try? await PlexHTTP.data(for: PlexHTTP.request(url(key), token: token)), !words.isEmpty else { return false }
            copies.append((stream, words))
        }
        guard await post(title, Data(srt.utf8)) else { return false }
        var moved: [Int: Int] = [:]
        for copy in copies {
            guard let have = try? await files(), !have.contains(where: { $0.id == copy.stream.id }) else { continue }
            guard await post(copy.stream.title ?? "English", copy.words, language: copy.stream.languageCode ?? "eng") else { continue }
            moved[copy.stream.id] = (try? await files())?.first { new in !have.contains { $0.id == new.id } }?.id
        }
        if let part = before?.id {
            let was = before?.streams.first { $0.kind == .subtitle && $0.selected }?.id ?? 0
            let on = moved[was] ?? was
            let back = PlexHTTP.request(url("/library/parts/\(part)", [("subtitleStreamID", String(on)), ("allParts", "1")]), method: "PUT", token: token)
            _ = try? await PlexHTTP.data(for: back)
        }
        return true
    }

    /// Removes a subtitle Plex downloaded or Miru added. Only call it for ones whose provider is OpenSubtitles or
    /// that are `byMiru`, never for a file someone put next to the video.
    func deleteSubtitle(streamID: Int) async -> Bool {
        let request = PlexHTTP.request(url("/library/streams/\(streamID)"), method: "DELETE", token: token)
        return (try? await PlexHTTP.data(for: request)) != nil
    }

    
    // MARK: Labels (owner only)

    /// Movies or shows carrying a label. type: 1 = movies, 2 = shows.
    func items(section: String, type: Int, label: String) async throws -> [PlexItem] {
        try await list("/library/sections/\(section)/all", [("type", String(type)), ("label", label)]).items
    }

    /// The keys of everything carrying a label, or an error if any of it couldn't be read.
    func keys(section: String, type: Int, label: String) async throws -> [String] {
        let list = try await list("/library/sections/\(section)/all", [("type", String(type)), ("label", label)])
        guard !list.damaged else { throw PlexError.damaged }
        return list.items.map(\.ratingKey)
    }

    /// Adds or removes one label on a movie or show. Its other labels are kept.
    func setLabel(_ label: String, on item: PlexItem, present: Bool) async throws {
        var sectionID = item.librarySectionID
        if sectionID == nil { sectionID = try await metadata(ratingKey: item.ratingKey)?.librarySectionID }
        guard let sectionID else { throw PlexError.noServer }
        let request = PlexHTTP.request(
            url("/library/sections/\(sectionID)/all", [
                ("type", item.isShow ? "2" : "1"),
                ("id", item.ratingKey),
                (present ? "label[0].tag.tag" : "label[].tag.tag-", label),
                ("label.locked", "1"),
            ]),
            method: "PUT",
            token: token
        )
        try await PlexHTTP.data(for: request)
    }

    /// The same change to many videos of one library in one call.
    func editVideos(_ keys: [String], section: String, _ changes: [(String, String)]) async throws {
        guard !keys.isEmpty else { return }
        let query = [("type", "1"), ("id", keys.joined(separator: ","))] + changes
        try await PlexHTTP.data(for: PlexHTTP.request(url("/library/sections/\(section)/all", query), method: "PUT", token: token))
    }

    /// Sets a movie's or video's rating and keeps Plex from changing it back.
    func setRating(_ rating: String, on item: PlexItem) async throws {
        var sectionID = item.librarySectionID
        if sectionID == nil { sectionID = try await metadata(ratingKey: item.ratingKey)?.librarySectionID }
        guard let sectionID else { throw PlexError.noServer }
        let request = PlexHTTP.request(
            url("/library/sections/\(sectionID)/all", [
                ("type", "1"), ("id", item.ratingKey), ("contentRating.value", rating), ("contentRating.locked", "1"),
            ]),
            method: "PUT",
            token: token
        )
        try await PlexHTTP.data(for: request)
    }

    // MARK: Watch state

    enum PlaybackState: String { case playing, paused, stopped }

    func reportProgress(item: PlexItem, state: PlaybackState, timeMs: Int, durationMs: Int) async {
        await reportProgress(ratingKey: item.ratingKey, key: item.key, state: state, timeMs: timeMs, durationMs: durationMs)
    }

    func reportProgress(ratingKey: String, key: String, state: PlaybackState, timeMs: Int, durationMs: Int) async {
        if Self.leavesNoTrace { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["MIRU_DEV_FILE"] != nil { return }
        #endif
        let request = PlexHTTP.request(
            url("/:/timeline", [
                ("ratingKey", ratingKey),
                ("key", key),
                ("identifier", "com.plexapp.plugins.library"),
                ("state", state.rawValue),
                ("time", String(max(0, timeMs))),
                ("duration", String(durationMs)),
            ]),
            token: token
        )
        _ = try? await PlexHTTP.data(for: request)
    }

    func markWatched(item: PlexItem) async {
        await markWatched(ratingKey: item.ratingKey)
    }

    /// Clears the watched mark and any saved spot. On a show or season it covers every episode.
    func markUnwatched(ratingKey: String) async {
        if Self.leavesNoTrace { return }
        let request = PlexHTTP.request(
            url("/:/unscrobble", [("key", ratingKey), ("identifier", "com.plexapp.plugins.library")]),
            token: token
        )
        _ = try? await PlexHTTP.data(for: request)
    }

    /// Marks as watched. On a show or season it covers every episode.
    func markWatched(ratingKey: String) async {
        if Self.leavesNoTrace { return }
        let request = PlexHTTP.request(
            url("/:/scrobble", [("key", ratingKey), ("identifier", "com.plexapp.plugins.library")]),
            token: token
        )
        _ = try? await PlexHTTP.data(for: request)
    }

    // MARK: URLs

    func imageURL(_ path: String?, width: Int, height: Int) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if Sample.isOn { return Sample.picture(path) }
        return url("/photo/:/transcode", [
            ("width", String(width)),
            ("height", String(height)),
            ("minSize", "1"),
            ("upscale", "1"),
            ("url", path),
            ("X-Plex-Token", token),
        ])
    }

    /// The original file, untouched. No converting on the server.
    func directPlayURL(for item: PlexItem) -> URL? {
        guard let partKey = item.media.first?.parts.first?.key else { return nil }
        if Sample.isOn { return Sample.film(partKey) }
        #if DEBUG
        // For testing slow files: video comes through this address instead.
        if let relay = ProcessInfo.processInfo.environment["MIRU_DEV_RELAY"] { return URL(string: relay + partKey) }
        #endif
        return url(partKey, [("X-Plex-Token", token)])
    }
}
