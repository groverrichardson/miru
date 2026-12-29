import Foundation
import Observation

/// One profile, connected to the server. Everything the screens show goes
/// through `visible(_:)` so the parent's hidden titles never appear.
@Observable
@MainActor
final class Session {
    let user: PlexHomeUser
    let api: PlexServerAPI
    let mode: ProfileMode
    let serverName: String
    /// The profile's plex.tv sign-in, for Plex's discovery catalog.
    let userToken: String
    /// What Plex limits this profile to. nil when there are no limits.
    let plexFilters: PlexUserFilters?
    let rules: RulesStore
    /// The owner's sign-in on this server, used only to have Plex fetch missing subtitles.
    var subtitleFetcher: PlexServerAPI?

    /// Every movie and show Plex gives this profile, before the app's own rules. Used for voice search.
    private(set) var catalog: [PlexItem] = []
    private var catalogTask: Task<[PlexItem], Never>?

    init(
        user: PlexHomeUser,
        api: PlexServerAPI,
        mode: ProfileMode,
        serverName: String,
        userToken: String,
        plexFilters: PlexUserFilters?,
        rules: RulesStore
    ) {
        self.userToken = userToken
        self.plexFilters = plexFilters
        self.user = user
        self.api = api
        self.mode = mode
        self.serverName = serverName
        self.rules = rules
    }

    var isKid: Bool { mode == .kid }

    /// Whether the next video from the same channel should start when one ends.
    var playsNextVideo: Bool { rules.rules(for: user.uuid).playsNextVideo }

    /// Titles tagged in Plex as blocked, for every kid ("KidBlock") or just this one ("Block-Name").
    private(set) var blockedKeys: Set<String> = []
    /// Titles in any Plex collection with "Educational" in its name.
    private(set) var educationalKeys: Set<String> = []
    private var guardsTask: Task<Void, Never>?

    /// Movies and shows that fit the rating but aren't made for kids this age, like a courtroom drama or
    /// a home-renovation show. Episodes go with their show.
    private(set) var notForKidsKeys: Set<String> = []
    /// The titles the "made for kids" check looks at: everything except YouTube and educational titles.
    private var judged: [PlexItem] = []

    /// The kid's age group, from the birthday in their settings.
    var ageBand: AgeBand { Edition.isPublic && birthday == nil ? .little : AgeBand.of(birthday: birthday) }

    var age: Int? {
        birthday.flatMap { Calendar.current.dateComponents([.year], from: $0, to: Date()).year } ?? (Edition.isPublic && isKid ? Self.unknownAge : nil)
    }

    /// In the edition for everybody a kid without a birthday sees nothing until a grown-up sets one (AgeFirst).
    var needsBirthday: Bool { Edition.isPublic && isKid && birthday == nil }
    /// And should anything ask for an age anyway, it's this one, never "no limit".
    static let unknownAge = 5

    private var birthday: Date? { rules.rules(for: user.uuid).birthday(forProfileNamed: user.title) }

    /// Works out which titles to hold back, from the genre rule, the parent's "Show anyway"
    /// list and the on-device model's double check.
    func judgeAudience() {
        let mine = rules.rules(for: user.uuid)
        let band = ageBand
        let checker = AudienceChecker.shared
        notForKidsKeys = Set(judged.filter {
            !KidAudience.fits(genres: $0.genres, band: band, keptByParent: mine.keeps($0), modelSays: checker.verdict(for: $0, band: band))
        }.map(\.ratingKey))
    }

    /// For parent settings: every title the check flags for this kid, and whether a parent let it through.
    func audienceReview() async -> [(item: PlexItem, kept: Bool, judgedBy: String)] {
        await loadGuards()
        let mine = rules.rules(for: user.uuid)
        let band = ageBand
        let checker = AudienceChecker.shared
        // Titles that are too old anyway aren't listed: letting them through here wouldn't show them.
        return judged.filter { !isKnownTooOld($0) }.compactMap { item in
            let model = checker.verdict(for: item, band: band)
            guard !KidAudience.fits(genres: item.genres, band: band, keptByParent: false, modelSays: model) else { return nil }
            return (item, mine.keeps(item), model == nil ? "Genre" : "AI")
        }
        .sorted { $0.item.title < $1.item.title }
    }

    // MARK: Age check

    /// Titles whose age is all right for this kid, plus everything the check doesn't cover (YouTube)
    /// or a parent let through ("KidException", "Allow-Name"). Anything else stays hidden, including
    /// titles whose age isn't known yet.
    private(set) var ageOKKeys: Set<String> = []
    /// Goes up when more ages came in, so the screens can load their rows again.
    private(set) var agesTick = 0
    private var alwaysAllowedKeys: Set<String> = []
    /// Titles seen since the list loaded, like a movie added an hour ago.
    private var lateTitles: [String: PlexItem] = [:]
    /// When a title's age was last asked for, so one Plex can't answer isn't asked about nonstop.
    private var ageAskedAt: [String: Date] = [:]
    private var agesJudgedFor: Int?

    nonisolated static let allowEveryoneLabel = "KidException"

    /// The oldest title age this profile may see. nil = no age check (grown-ups, or no birthday set).
    var ageLimit: Int? { isKid ? TitleAge.limit(forKidAged: age) : nil }

    private func judgeAges() {
        guard let limit = ageLimit else { return }
        agesJudgedFor = limit
        let store = TitleAgeStore.shared
        let fitting = (catalog + lateTitles.values).filter { item in
            guard let entry = store.entry(for: item) else { return false }
            return TitleAge.fits(score: entry.score, rating: item.contentRating, limit: limit)
        }
        ageOKKeys = youtubeKeys.union(alwaysAllowedKeys).union(fitting.map(\.ratingKey))
    }

    /// Too old for this kid, for certain. A title nobody has looked up yet isn't.
    private func isKnownTooOld(_ item: PlexItem) -> Bool {
        ageLimit != nil && !ageOKKeys.contains(item.ratingKey) && TitleAgeStore.shared.entry(for: item) != nil
    }

    /// Looks up missing ages, 20 titles at a time and four calls side by side. The first launch on a
    /// device takes a couple of minutes, so what this kid watches and what's new go first.
    private func learnAges(_ items: [PlexItem], firstBatch: (() -> Void)? = nil) async {
        defer { firstBatch?() }
        let store = TitleAgeStore.shared
        let now = Date()
        let todo = items
            .filter { store.needsLookup($0) && now.timeIntervalSince(ageAskedAt[$0.ratingKey] ?? .distantPast) > 60 }
            .sorted { ($0.lastViewedAt ?? 0, $0.addedAt ?? 0) > ($1.lastViewedAt ?? 0, $1.addedAt ?? 0) }
        guard !todo.isEmpty else { return }
        for item in todo { ageAskedAt[item.ratingKey] = now }
        let youtube = Set(await youtubeSections().map(\.key))
        var shown = ageOKKeys
        var sinceTick = 0
        for start in stride(from: 0, to: todo.count, by: 80) {
            // Another kid's profile may have looked some of these up meanwhile.
            let wave = todo[start..<min(start + 80, todo.count)].filter(store.needsLookup)
            await withTaskGroup(of: [PlexItem].self) { group in
                for from in stride(from: 0, to: wave.count, by: 20) {
                    let keys = wave[from..<min(from + 20, wave.count)].map(\.ratingKey)
                    group.addTask { [api] in
                        if let found = try? await api.fullRecords(ratingKeys: keys) { return found }
                        return (try? await api.fullRecords(ratingKeys: keys)) ?? []
                    }
                }
                for await found in group {
                    store.learn(found)
                    youtubeKeys.formUnion(found.filter { $0.librarySectionID.map { youtube.contains(String($0)) } ?? false }.map(\.ratingKey))
                    sinceTick += found.count
                }
            }
            judgeAges()
            if start == 0 { firstBatch?() }
            // Every reload asks the server for whole rows, so only now and then.
            if sinceTick >= 240, ageOKKeys != shown { agesTick += 1; shown = ageOKKeys; sinceTick = 0 }
        }
        if ageOKKeys != shown { agesTick += 1 }
    }

    /// Picks the YouTube videos out of what a search found, for a grown-up whose title list isn't loaded yet.
    func noteVideos(in found: [PlexItem]) async {
        let youtube = Set(await youtubeSections().map(\.key))
        noteVideos(found.filter { $0.librarySectionID.map { youtube.contains(String($0)) } ?? false })
    }

    /// Remembers videos from the YouTube library, which the age check leaves alone.
    func noteVideos(_ videos: [PlexItem]) {
        let keys = Set(videos.map(\.ratingKey))
        youtubeKeys.formUnion(keys)
        if ageLimit != nil { ageOKKeys.formUnion(keys) }
    }

    /// A movie or show that landed on the server after the title list loaded: hidden until its age is in.
    private func lookUpLateTitles(_ items: [PlexItem]) {
        guard ageLimit != nil, !catalog.isEmpty else { return }
        let known = Set(catalog.map(\.ratingKey))
        let store = TitleAgeStore.shared
        let new = items.filter { item in
            guard item.isMovie || item.isShow, !ageOKKeys.contains(item.ratingKey) else { return false }
            if !known.contains(item.ratingKey), lateTitles[item.ratingKey] == nil { return true }
            // Plex didn't answer for this one last time.
            return store.entry(for: item) == nil && Date().timeIntervalSince(ageAskedAt[item.ratingKey] ?? .distantPast) > 60
        }
        guard !new.isEmpty else { return }
        Task {
            for item in new where !known.contains(item.ratingKey) { lateTitles[item.ratingKey] = item }
            // Already looked up for another kid: judge it right away.
            let before = ageOKKeys
            judgeAges()
            if ageOKKeys != before { agesTick += 1 }
            await learnAges(new)
        }
    }

    nonisolated static func blockLabel(for user: PlexHomeUser) -> String {
        "Block-" + user.title.filter { $0.isLetter || $0.isNumber }
    }

    nonisolated static let blockEveryoneLabel = "KidBlock"

    var isLearningTime: Bool {
        rules.rules(for: user.uuid).isLearningTime(isKid: isKid) && (!isKid || HubStore.shared.learningAllowed)
    }

    /// When learning time ends today, for the banner.
    var learningEndsText: String {
        let minutes = rules.rules(for: user.uuid).learningEnds
        let date = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// Loads the blocked and educational lists once. Every feed waits on this before showing anything.
    func loadGuards() async {
        // Blocks and learning time are for kids. Grown-ups skip the lookups and see everything.
        guard isKid else { return }
        if guardsTask == nil {
            guardsTask = Task {
                // Plex can take ten seconds over the educational list, so it's read alongside the rest.
                let learningList = Task { await self.readEducational() }
                // Nothing shows until the blocks are in. A read that fails is tried again for as long as it
                // takes, because "couldn't read" must never look like "nothing is blocked".
                var wait = Self.firstLabelWait
                var labels = try? await self.readLabels()
                while labels == nil {
                    self.waitingForServer = true
                    try? await Task.sleep(for: wait)
                    guard !self.retired else { return }
                    wait = min(wait * 2, .seconds(20))
                    labels = try? await self.readLabels()
                }
                self.waitingForServer = false
                guard let (blocked, allowed) = labels else { return }
                self.labelsReadAt = Date()
                self.blockedKeys = blocked
                // Only learning time has to wait for it. Any other time it joins in when it arrives.
                let waits = self.isLearningTime
                if waits { self.educationalKeys = await learningList.value }
                self.blocksAreIn = true
                // The "made for kids" check needs every title's genres.
                let titles = await self.rawCatalog()
                self.alwaysAllowedKeys = allowed
                await self.startAges(titles)
                self.judge(titles)
                if waits { return self.doubleCheck() }
                Task {
                    let educational = await learningList.value
                    guard !self.retired else { return }
                    self.educationalKeys = educational
                    let held = self.notForKidsKeys
                    self.judge(titles)
                    self.doubleCheck()
                    // Something educational was held back until now.
                    if self.notForKidsKeys != held { self.agesTick += 1 }
                }
            }
        }
        await guardsTask?.value
        // A birthday, or a new one typed in, while the app was open.
        if agesJudgedFor != ageLimit { judgeAges() }
    }

    /// Everything in a collection with "Educational" in its name, all libraries side by side.
    private func readEducational() async -> Set<String> {
        let sections = await allSections().filter { $0.type == "movie" || $0.type == "show" }
        return await withTaskGroup(of: Set<String>.self) { [api] group in
            for section in sections {
                group.addTask {
                    var found: Set<String> = []
                    let collections = (try? await api.collections(section: section.key)) ?? []
                    for collection in collections where collection.title.lowercased().contains("educational") {
                        found.formUnion(((try? await api.collectionItems(ratingKey: collection.ratingKey)) ?? []).map(\.ratingKey))
                    }
                    return found
                }
            }
            var all: Set<String> = []
            for await found in group { all.formUnion(found) }
            return all
        }
    }

    /// Everything but YouTube and educational titles goes through the "made for kids" check.
    private func judge(_ titles: [PlexItem]) {
        judged = titles.filter { !youtubeKeys.contains($0.ratingKey) && !educationalKeys.contains($0.ratingKey) }
        judgeAudience()
    }

    /// The on-device model's second look at them, in the background.
    private func doubleCheck() {
        AudienceChecker.shared.check(judged, band: ageBand, age: age) { [weak self] in self?.judgeAudience() }
    }

    private var labelsReadAt = Date.distantPast
    /// The block list has been read. Until then a kid sees nothing.
    private(set) var blocksAreIn = false
    /// The server isn't answering, so the kid's shows are on hold. The page says so.
    private(set) var waitingForServer = false
    /// Another profile is open now, so stop asking.
    private var retired = false
    func retire() { retired = true }
    /// Tests make this short.
    static var firstLabelWait: Duration = .seconds(2)

    /// Every block and exception tag for this kid, from every library. Throws if any part fails.
    private func readLabels() async throws -> (blocked: Set<String>, allowed: Set<String>) {
        let sections = try await api.sections().filter { $0.type == "movie" || $0.type == "show" }
        // A server with no libraries at all is one that hasn't finished starting.
        guard !sections.isEmpty else { throw PlexError.noServer }
        let blockLabels = [Self.blockEveryoneLabel, Self.blockLabel(for: user)]
        let allowLabels = [Self.allowEveryoneLabel, AppModel.allowLabel(for: user)]
        return try await withThrowingTaskGroup(of: (Bool, [String]).self) { [api] group in
            for section in sections {
                let type = section.type == "movie" ? 1 : 2
                for label in blockLabels + allowLabels {
                    group.addTask {
                        (blockLabels.contains(label), try await api.keys(section: section.key, type: type, label: label))
                    }
                }
            }
            var blocked: Set<String> = [], allowed: Set<String> = []
            for try await (isBlock, keys) in group { if isBlock { blocked.formUnion(keys) } else { allowed.formUnion(keys) } }
            return (blocked, allowed)
        }
    }

    /// Reads the block and exception tags again, so a change on a parent's phone reaches a device that
    /// already has Miru open. Called on coming back to the app or to Home, at most once a minute, and now and then on a TV.
    /// If any part of the read fails, nothing changes, so a hiccup never shows a blocked title.
    func refreshLabels(every seconds: TimeInterval = 60) async {
        guard isKid, let guardsTask, Date().timeIntervalSince(labelsReadAt) > seconds else { return }
        labelsReadAt = Date()
        await guardsTask.value
        guard let (blocked, allowed) = try? await readLabels() else { return }
        guard blocked != blockedKeys || allowed != alwaysAllowedKeys else { return }
        blockedKeys = blocked
        alwaysAllowedKeys = allowed
        // A new exception can be a title Plex didn't give this kid before, so the title list needs it too.
        if !allowed.isSubset(of: Set(catalog.map(\.ratingKey))) {
            catalogIsPartial = true
            _ = await rawCatalog()
        }
        judgeAges()
        agesTick += 1
    }

    /// Judges every title by its saved age and fetches the missing ones in the background. Only a
    /// device that knows hardly any ages yet waits, for the first titles, so Home doesn't open empty.
    private func startAges(_ titles: [PlexItem]) async {
        guard ageLimit != nil else { return }
        judgeAges()
        let judgeable = titles.filter { !youtubeKeys.contains($0.ratingKey) }
        let store = TitleAgeStore.shared
        let known = judgeable.count { store.entry(for: $0) != nil }
        var firstOnesIn = false
        Task { await self.learnAges(judgeable) { firstOnesIn = true } }
        guard known < judgeable.count / 2 else { return }
        let giveUp = Date().addingTimeInterval(25)
        while !firstOnesIn, Date() < giveUp { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// The full record of something about to play, or nil when this profile can't have it anymore: a parent
    /// blocked it, or Plex took it away, after the page with its picture loaded. The page then loads again.
    func readyToPlay(_ wanted: PlexItem) async -> PlexItem? {
        var full = wanted
        do {
            guard let found = try await api.metadata(ratingKey: wanted.ratingKey) else { return goneStale() }
            full = found
        } catch PlexError.badStatus(let code) where [401, 403, 404].contains(code) {
            return goneStale()
        } catch {}
        guard isKid else { return full }
        // The newest blocks, but a slow server doesn't keep a kid waiting for them.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.refreshLabels(every: 20) }
            group.addTask { try? await Task.sleep(for: .seconds(1.5)) }
            await group.next()
            group.cancelAll()
        }
        return visible([full]).isEmpty ? goneStale() : full
    }

    private func goneStale() -> PlexItem? {
        agesTick += 1
        return nil
    }

    /// A show's episodes this profile may see. nil when the server didn't answer, which is not the same as none.
    func episodes(of show: String) async -> [PlexItem]? {
        guard let found = try? await api.episodes(showRatingKey: show) else { return nil }
        await loadGuards()
        return visible(found)
    }

    /// What this profile may see right now: nothing a parent hid or blocked, and during
    /// learning time only educational titles.
    func visible(_ items: [PlexItem]) -> [PlexItem] {
        guard !isKid || blocksAreIn, !needsBirthday else { return [] }
        let mine = rules.rules(for: user.uuid)
        let learning = isLearningTime
        let ageOK = ageLimit == nil ? nil : ageOKKeys
        if ageOK != nil { lookUpLateTitles(items) }
        return items.filter { item in
            if isKid, NeverForKids.blocks(item.title, item.parentTitle, item.grandparentTitle) { return false }
            return Self.allows(
                item, hiddenByRules: mine.hides(item), blocked: blockedKeys, educational: educationalKeys,
                learning: learning, notForKids: notForKidsKeys, ageOK: ageOK
            )
        }
    }

    nonisolated static func allows(
        _ item: PlexItem, hiddenByRules: Bool, blocked: Set<String>, educational: Set<String>, learning: Bool,
        notForKids: Set<String> = [], ageOK: Set<String>? = nil
    ) -> Bool {
        if hiddenByRules { return false }
        // An episode or season belongs to its show.
        let keys = [item.ratingKey, item.parentRatingKey, item.grandparentRatingKey].compactMap { $0 }
        if keys.contains(where: blocked.contains) { return false }
        if keys.contains(where: notForKids.contains) { return false }
        // Collections and playlists are judged by what's in them. Clips have no age of their own.
        if let ageOK, !item.isList, item.type != "clip", !keys.contains(where: ageOK.contains) { return false }
        if learning && !keys.contains(where: educational.contains) { return false }
        return true
    }

    /// What this profile likes, from its own watch history. Built when the title list loads.
    private(set) var taste = TasteProfile(history: [])

    /// Things they haven't watched that fit what they like. A fresh mix of the best fits each time.
    func picksForYou(limit: Int = 24) async -> [PlexItem] {
        let titles = await loadCatalog()
        let fresh = titles.filter { TasteProfile.timesWatched($0) == 0 && $0.progress == nil }
        let best = fresh.map { ($0, taste.score($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(limit * 3)
        return Array(best.map(\.0).shuffled().prefix(limit))
    }

    /// "Because you watched X": unwatched titles that share most of X's genres. X is one of
    /// the three things they watched most recently.
    func becauseYouWatched(limit: Int = 20) async -> (seed: PlexItem, items: [PlexItem])? {
        let titles = await loadCatalog()
        let recent = titles
            .filter { TasteProfile.timesWatched($0) > 0 && !$0.genres.isEmpty && $0.lastViewedAt != nil }
            .sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }
            .prefix(3)
        guard let seed = recent.randomElement() else { return nil }
        let matches = titles
            .filter { TasteProfile.timesWatched($0) == 0 && $0.ratingKey != seed.ratingKey }
            .map { ($0, TasteProfile.overlap($0, with: seed), taste.score($0)) }
            .filter { $0.1 >= 0.5 }
            .sorted { ($0.1, $0.2) > ($1.1, $1.2) }
            .prefix(limit)
            .map(\.0)
        return matches.count >= 4 ? (seed, Array(matches)) : nil
    }

    /// How well a title fits. An episode is judged by its show.
    func fit(_ item: PlexItem) -> Double {
        if item.isEpisode, let show = item.grandparentRatingKey, let parent = catalog.first(where: { $0.ratingKey == show }) {
            return taste.score(parent)
        }
        return taste.score(item)
    }

    /// A kid's "Ask for it": goes in the app's request inbox only. Never onto a Plex
    /// watchlist, because the family picks movie nights from those.
    func askForIt(_ item: WishItem) {
        rules.ask(for: item, by: user)
    }

    /// Titles this profile may wish for: inside its Plex ratings and not already at home.
    func wishFilter() async -> WishFilter {
        await loadCatalog()
        // Everything on the server counts as owned, including titles a parent blocked or that are
        // held back for learning time. Otherwise a blocked show would come back as something to wish for.
        let owned = Set(catalog.compactMap(\.guid))
        rules.markArrived(ownedGuids: owned)
        // A title a parent hid at home shouldn't come back as something to wish for.
        let hidden = Set(rules.rules(for: user.uuid).hidden.keys)
        return WishFilter(filters: plexFilters, owned: owned.union(hidden))
    }

    /// Wishes this profile is old enough for, by the same age rule as titles at home. `records` are
    /// the titles' full catalog records. A title without one stays out, since its age isn't known.
    func oldEnough(for items: [WishItem], records: [String: WishItem]) -> [WishItem] {
        guard !needsBirthday else { return [] }
        guard let limit = ageLimit else { return items }
        return items.filter { Self.oldEnough(for: $0, record: records[$0.ratingKey], limit: limit) }
    }

    nonisolated static func oldEnough(for item: WishItem, record: WishItem?, limit: Int) -> Bool {
        guard let record else { return false }
        return TitleAge.fits(score: record.commonSense?.age, rating: item.contentRating ?? record.contentRating, limit: limit)
    }

    private var sectionCache: (list: [PlexSection], at: Date)?

    /// The server's libraries. Asked for once, then reused for five minutes.
    private func allSections() async -> [PlexSection] {
        if let sectionCache, Date().timeIntervalSince(sectionCache.at) < 300 { return sectionCache.list }
        let list = (try? await api.sections()) ?? []
        if !list.isEmpty { sectionCache = (list, Date()) }
        return list
    }

    /// Movie and show libraries. Leaves out Trailers, the pre-roll library and the YouTube library, which has its own tab.
    func videoSections() async -> [PlexSection] {
        let all = await allSections()
        return all.filter {
            ($0.type == "movie" || $0.type == "show") && $0.title.lowercased() != "trailers"
                && !Self.isYouTube($0) && !Preroll.isPrerollLibrary($0) && !Self.isCommercials($0)
        }
    }

    /// Libraries filled by the trusted-channel downloader on the Mac.
    func youtubeSections() async -> [PlexSection] {
        await allSections().filter(Self.isYouTube)
    }

    /// The ad clips live TV uses for its breaks. Never shown as something to browse.
    static func isCommercials(_ section: PlexSection) -> Bool {
        !Edition.isPublic && section.title.lowercased().contains("commercial")
    }

    /// The commercials library, if this profile can see one.
    func commercialsSection() async -> PlexSection? {
        await allSections().first(where: Self.isCommercials)
    }

    nonisolated static func isYouTube(_ section: PlexSection) -> Bool {
        !Edition.isPublic && section.type == "movie" && section.title.lowercased().contains("youtube")
    }

    /// Set when part of the title list couldn't be read. The next ask tries again.
    private var catalogIsPartial = false
    /// The server gave its whole title list, so a title that isn't in it isn't there.
    var hasWholeCatalog: Bool { !catalog.isEmpty && !catalogIsPartial }

    @discardableResult
    func loadCatalog() async -> [PlexItem] {
        // The block lists and the title list load side by side.
        let guards = Task { await self.loadGuards() }
        let everything = await rawCatalog()
        await guards.value
        return visible(everything)
    }

    /// Every title Plex gives this profile, fetched once and shared by everyone who asks.
    private func rawCatalog() async -> [PlexItem] {
        if !catalog.isEmpty, !catalogIsPartial { return catalog }
        let task: Task<[PlexItem], Never>
        if let catalogTask {
            task = catalogTask
        } else {
            catalogIsPartial = false
            task = fetchCatalog()
            catalogTask = task
        }
        let everything = await task.value
        if catalogTask == task {
            catalog = everything
            taste = TasteProfile(history: everything)
            catalogTask = nil
            judgeAges()
        }
        return everything
    }

    /// YouTube videos in the title list. Their channels are hand-picked, so the "made for kids" check skips them.
    private var youtubeKeys: Set<String> = []

    /// A downloaded YouTube video, which has a wide picture rather than a poster.
    func isVideo(_ item: PlexItem) -> Bool { youtubeKeys.contains(item.ratingKey) || item.type == "clip" }

    /// A list of nothing but YouTube videos, like a channel's, which shows wide pictures.
    func areAllVideos(_ items: [PlexItem]) async -> Bool {
        let youtube = Set(await youtubeSections().map(\.key))
        return !items.isEmpty && items.allSatisfy { isVideo($0) || $0.librarySectionID.map { youtube.contains(String($0)) } == true }
    }

    private func fetchCatalog() -> Task<[PlexItem], Never> {
        Task { [api] () -> [PlexItem] in
            var everything: [PlexItem] = []
            // Voice search should find YouTube videos too.
            let youtube = await self.youtubeSections()
            let sections = await self.videoSections() + youtube
            for section in sections {
                let type = section.type == "movie" ? 1 : 2
                var start = 0
                while true {
                    // A page that fails is asked for again, so a slow connection doesn't cut the list short.
                    var page: PlexItemList?
                    for attempt in 0..<3 {
                        if let fetched = try? await api.itemsPage(section: section.key, type: type, start: start, size: 300) {
                            page = fetched
                            break
                        }
                        try? await Task.sleep(for: .milliseconds(600 * (attempt + 1)))
                    }
                    guard let page else {
                        self.catalogIsPartial = true
                        break
                    }
                    everything += page.items
                    if youtube.contains(section) { self.youtubeKeys.formUnion(page.items.map(\.ratingKey)) }
                    if page.isLast(asked: 300) { break }
                    start += 300
                }
            }
            return everything
        }
    }
}
