import Foundation
import Observation

/// Which look a profile gets.
enum ProfileMode: String, Codable, CaseIterable {
    case kid
    case grownUp
}

/// How a grown-up profile opens.
enum AdultLock: String, Codable, CaseIterable {
    case none, passcode, math

    var label: String {
        switch self {
        case .none: return "No Lock"
        case .passcode: return "Passcode"
        case .math: return "Math Question"
        }
    }
}

/// The app's own rules for one profile. These sit on top of whatever Plex
/// already limits the profile to. They can only take things away, never add.
struct ProfileRules: Codable, Equatable {
    /// nil means "decide from Plex" (profiles with Plex rating limits are kids).
    var mode: ProfileMode?
    /// Titles hidden from this profile. Key is the Plex guid, value is the name shown in settings.
    var hidden: [String: String] = [:]
    /// false = a YouTube video stops when it ends. nil or true = the next one from the same channel plays.
    var autoplayVideos: Bool?

    var playsNextVideo: Bool { autoplayVideos ?? true }

    /// true = only educational titles until `learningUntilMinutes` on weekdays (Monday to Friday).
    /// Saturday and Sunday have no learning time.
    /// nil = on for kids, off for grown-ups.
    var learningTime: Bool?
    /// Minutes after midnight when learning time ends. nil = 10:00 a.m.
    var learningUntilMinutes: Int?

    var learningEnds: Int { learningUntilMinutes ?? 600 }

    /// Whether learning time is switched on. Kids get it unless a parent turned it off.
    func learningOn(isKid: Bool) -> Bool { learningTime ?? (isKid && Edition.rulesOn) }

    /// Whether only educational titles should show at this moment.
    func isLearningTime(isKid: Bool, at date: Date = Date(), calendar: Calendar = .current) -> Bool {
        #if DEBUG
        // For trying it on a weekend or at night.
        if isKid, ProcessInfo.processInfo.environment["MIRU_DEV_LEARNING"] != nil { return true }
        #endif
        guard learningOn(isKid: isKid) else { return false }
        // Weekends are free. Gregorian weekday: 1 = Sunday, 7 = Saturday.
        let weekday = calendar.component(.weekday, from: date)
        if weekday == 1 || weekday == 7 { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0) < learningEnds
    }

    /// Screen breaks: nil = on for kids, off for grown-ups.
    var breaks: Bool?
    /// Minutes of screen time between breaks. nil = 20.
    var breakEveryMinutes: Int?
    /// How long a break lasts, in seconds. nil = 60.
    var breakSeconds: Int?

    func breaksOn(isKid: Bool) -> Bool { breaks ?? (isKid && Edition.rulesOn) }
    var breakEvery: Int { breakEveryMinutes ?? 20 }
    var breakLength: Int { breakSeconds ?? 60 }

    /// The kid's birthday, so the "made for kids" check fits their age and loosens as they grow.
    var birthday: Date?
    /// Titles a parent let through even though they don't look made for kids. Plex guid to name.
    var showAnyway: [String: String]?

    /// Podcast episodes this kid starred, for "play my favorites" at bedtime.
    var podcastFavorites: [PodcastEpisode]?

    /// Apple Music songs this kid saved, newest first.
    var savedSongs: [SavedSong]?
    /// This kid's own playlists.
    var songLists: [SongList]?

    func keeps(_ item: PlexItem) -> Bool {
        guard let showAnyway else { return false }
        return item.blockKeys.contains { showAnyway[$0] != nil }
    }

    func birthday(forProfileNamed name: String, calendar: Calendar = .current) -> Date? {
        birthday ?? Edition.knownBirthdays[name].flatMap { calendar.date(from: $0) }
    }

    /// When this profile last changed on any device. The phone remote's settings sync uses it to
    /// keep the newer copy of each kid's settings (remote-protocol.md, Settings sync v1.1).
    var editedAt: Date?

    /// How a grown-up profile opens. nil = not chosen yet (asked the first time).
    var lock: AdultLock?
    /// A hash of the profile's passcode, never the passcode itself.
    var passcodeHash: String?

    func hides(_ item: PlexItem) -> Bool {
        item.blockKeys.contains { hidden[$0] != nil }
    }
}

/// A kid asking for something the family doesn't have yet.
struct WishRequest: Codable, Equatable, Identifiable {
    enum Status: String, Codable {
        case asked
        /// It's on the server now.
        case arrived
        case declined
    }

    /// Plex guid plus who asked, so two kids can ask for the same thing.
    var id: String { "\(guid)|\(profileUUID)" }
    let guid: String
    let title: String
    let year: Int?
    let isShow: Bool
    let contentRating: String?
    let thumb: String?
    let profileUUID: String
    let profileName: String
    let askedAt: Date
    var status: Status = .asked
}

struct RulesDocument: Codable, Equatable {
    /// Keyed by Plex Home user uuid.
    var profiles: [String: ProfileRules] = [:]
    var requests: [WishRequest] = []
    /// Titles the account owner hid from the family request list, by guid.
    var hiddenRequests: [String: Date] = [:]
    /// The family's podcasts. Grown-ups add them, and kids can add kids' shows they find.
    var podcasts: [PodcastShow] = []
    var updatedAt: Date = .distantPast

    init() {}

    init(from decoder: Decoder) throws {
        // Written by hand so files saved before a field existed still load.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        profiles = try c.decodeIfPresent([String: ProfileRules].self, forKey: .profiles) ?? [:]
        requests = try c.decodeIfPresent([WishRequest].self, forKey: .requests) ?? []
        hiddenRequests = try c.decodeIfPresent([String: Date].self, forKey: .hiddenRequests) ?? [:]
        podcasts = try c.decodeIfPresent([PodcastShow].self, forKey: .podcasts) ?? []
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? .distantPast
    }
}

/// Per-profile rules, saved on the device and mirrored to iCloud so every
/// family device agrees. The newest copy wins.
@Observable
final class RulesStore {
    private(set) var document = RulesDocument()

    private let fileURL: URL
    private let cloud: NSUbiquitousKeyValueStore?
    private static let cloudKey = "rules.v1"

    init(fileURL: URL? = nil, cloud: NSUbiquitousKeyValueStore? = .default) {
        // Apple TV gives apps no lasting folder of their own, only one the system may empty.
        // That is fine here: iCloud holds the real copy and the TV is never where rules are made.
        #if os(tvOS)
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.fileURL = fileURL ?? folder.appendingPathComponent("rules.json")
        self.cloud = cloud

        if let data = try? Data(contentsOf: self.fileURL),
           let saved = try? JSONDecoder().decode(RulesDocument.self, from: data) {
            document = saved
        }
        if let cloud {
            NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: cloud,
                queue: .main
            ) { [weak self] _ in self?.pullFromCloud() }
            cloud.synchronize()
            pullFromCloud()
        }
    }

    func rules(for profileUUID: String) -> ProfileRules {
        document.profiles[profileUUID] ?? ProfileRules()
    }

    func update(_ profileUUID: String, _ change: (inout ProfileRules) -> Void) {
        var rules = rules(for: profileUUID)
        change(&rules)
        rules.editedAt = Self.stamp(after: rules.editedAt)
        document.profiles[profileUUID] = rules
        touch()
    }

    /// Now, or a second after the last stamp if this device's clock is behind it. A stamp never
    /// goes backward, so a clock running ahead on another device can't bury a later edit here.
    static func stamp(after last: Date?, now: Date = Date()) -> Date {
        guard let last else { return now }
        return max(now, last.addingTimeInterval(1))
    }

    /// Marks the whole document as changed and saves it.
    private func touch() {
        document.updatedAt = Self.stamp(after: document.updatedAt)
        save()
    }

    func hide(_ item: PlexItem, from profileUUID: String) {
        // Hiding an episode hides its whole show: that's what a parent means.
        let key = item.isEpisode ? (item.grandparentGuid ?? item.grandparentRatingKey) : (item.guid ?? item.ratingKey)
        guard let key else { return }
        update(profileUUID) { $0.hidden[key] = item.familyTitle }
    }

    func unhide(key: String, from profileUUID: String) {
        update(profileUUID) { $0.hidden[key] = nil }
    }

    // MARK: Wish requests

    var pendingRequests: [WishRequest] {
        document.requests.filter { $0.status == .asked }.sorted { $0.askedAt > $1.askedAt }
    }

    func hasAsked(_ guid: String, profileUUID: String) -> Bool {
        document.requests.contains { $0.guid == guid && $0.profileUUID == profileUUID && $0.status != .declined }
    }

    func ask(for item: WishItem, by user: PlexHomeUser) {
        guard !hasAsked(item.guid, profileUUID: user.uuid) else { return }
        document.requests.removeAll { $0.guid == item.guid && $0.profileUUID == user.uuid }
        document.requests.append(WishRequest(
            guid: item.guid,
            title: item.title,
            year: item.year,
            isShow: item.isShow,
            contentRating: item.contentRating,
            thumb: item.thumb,
            profileUUID: user.uuid,
            profileName: user.title,
            askedAt: Date()
        ))
        touch()
    }

    func setStatus(_ status: WishRequest.Status, for requestID: String) {
        guard let index = document.requests.firstIndex(where: { $0.id == requestID }) else { return }
        document.requests[index].status = status
        touch()
    }

    func removeRequest(_ requestID: String) {
        document.requests.removeAll { $0.id == requestID }
        touch()
    }

    /// Takes a title off the family request list (it stays on the asker's own watchlist).
    func hideRequest(guid: String) {
        document.hiddenRequests[guid] = Date()
        touch()
    }

    func unhideRequest(guid: String) {
        document.hiddenRequests[guid] = nil
        touch()
    }

    /// Marks wishes as arrived once the title shows up on the server.
    func markArrived(ownedGuids: Set<String>) {
        var changed = false
        for index in document.requests.indices
        where document.requests[index].status == .asked && ownedGuids.contains(document.requests[index].guid) {
            document.requests[index].status = .arrived
            changed = true
        }
        guard changed else { return }
        touch()
    }

    // MARK: Podcasts

    var podcasts: [PodcastShow] { document.podcasts.filter { !NeverForKids.blocks($0.title, $0.author) } }

    func addPodcast(_ show: PodcastShow) {
        guard !document.podcasts.contains(where: { $0.id == show.id }) else { return }
        document.podcasts.append(show)
        touch()
    }

    func removePodcast(id: String) {
        document.podcasts.removeAll { $0.id == id }
        touch()
    }

    func isFavorite(_ episode: PodcastEpisode, profileUUID: String) -> Bool {
        rules(for: profileUUID).podcastFavorites?.contains { $0.id == episode.id } ?? false
    }

    func toggleFavorite(_ episode: PodcastEpisode, profileUUID: String) {
        update(profileUUID) { rules in
            var list = rules.podcastFavorites ?? []
            if let index = list.firstIndex(where: { $0.id == episode.id }) { list.remove(at: index) } else { list.append(episode) }
            rules.podcastFavorites = list
        }
    }

    // MARK: Music

    func hasSaved(_ song: SavedSong, profileUUID: String) -> Bool {
        rules(for: profileUUID).savedSongs?.contains { $0.id == song.id } ?? false
    }

    func toggleSaved(_ song: SavedSong, profileUUID: String) {
        update(profileUUID) { rules in
            var list = rules.savedSongs ?? []
            if let index = list.firstIndex(where: { $0.id == song.id }) { list.remove(at: index) } else { list.insert(song, at: 0) }
            rules.savedSongs = list
        }
    }

    /// Makes a new playlist and returns its id.
    @discardableResult
    func makeSongList(named name: String, with song: SavedSong?, profileUUID: String) -> String {
        let list = SongList(name: name, songs: song.map { [$0] } ?? [])
        update(profileUUID) { rules in rules.songLists = (rules.songLists ?? []) + [list] }
        return list.id
    }

    func add(_ song: SavedSong, toList listID: String, profileUUID: String) {
        update(profileUUID) { rules in
            guard var lists = rules.songLists, let index = lists.firstIndex(where: { $0.id == listID }),
                  !lists[index].songs.contains(where: { $0.id == song.id }) else { return }
            lists[index].songs.append(song)
            rules.songLists = lists
        }
    }

    func changeSongList(_ listID: String, profileUUID: String, _ change: (inout SongList) -> Void) {
        update(profileUUID) { rules in
            guard var lists = rules.songLists, let index = lists.firstIndex(where: { $0.id == listID }) else { return }
            change(&lists[index])
            rules.songLists = lists
        }
    }

    func removeSongList(_ listID: String, profileUUID: String) {
        update(profileUUID) { rules in rules.songLists?.removeAll { $0.id == listID } }
    }

    /// Posted after the document changes, here or from iCloud. The phone remote sends it to a TV that syncs.
    static let changed = Notification.Name("RulesStore.changed")

    private func save() {
        guard let data = try? JSONEncoder().encode(document) else { return }
        try? data.write(to: fileURL, options: .atomic)
        cloud?.set(data, forKey: Self.cloudKey)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }

    // MARK: Settings sync with a TV (remote-protocol.md, Settings sync v1.1)

    /// Takes the newer kids' settings from a TV that can't read iCloud (Google TV), profile by profile.
    /// Returns whether anything changed.
    @discardableResult
    func merge(fromTV tv: RulesDocument) -> Bool {
        let merged = RulesSync.merge(phone: document, tv: tv)
        guard merged != document else { return false }
        document = merged
        touch()
        return true
    }

    // MARK: Between Apple Accounts (the kids' hub carries these)

    /// Takes a kid's settings from another family device when they're newer than the ones here.
    func adopt(_ theirs: ProfileRules, for profileUUID: String) {
        guard (theirs.editedAt ?? .distantPast) > (document.profiles[profileUUID]?.editedAt ?? .distantPast) else { return }
        document.profiles[profileUUID] = theirs
        touch()
    }

    /// Takes a kid's ask from another device, or its newer answer.
    func adopt(_ request: WishRequest) {
        if let index = document.requests.firstIndex(where: { $0.id == request.id }) {
            guard document.requests[index] != request else { return }
            document.requests[index] = request
        } else {
            document.requests.append(request)
        }
        touch()
    }

    private func pullFromCloud() {
        guard let data = cloud?.data(forKey: Self.cloudKey),
              let remote = try? JSONDecoder().decode(RulesDocument.self, from: data),
              remote.updatedAt > document.updatedAt else { return }
        document = remote
        if let data = try? JSONEncoder().encode(document) {
            try? data.write(to: fileURL, options: .atomic)
        }
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}

/// The merge rule for the phone remote's settings sync, kept apart so it can be tested.
/// Only the settings a TV can edit come from the TV, and only for a profile the TV changed more
/// recently. Everything else (breaks, hidden titles, songs, requests, podcasts, locks) stays the
/// phone's. Nothing here touches Plex, so a sync never repeats or undoes a Plex change.
enum RulesSync {
    static func merge(phone: RulesDocument, tv: RulesDocument) -> RulesDocument {
        var result = phone
        for (uuid, theirs) in tv.profiles {
            let mine = phone.profiles[uuid]
            guard (theirs.editedAt ?? .distantPast) > (mine?.editedAt ?? .distantPast) else { continue }
            var rules = mine ?? ProfileRules()
            rules.mode = theirs.mode
            rules.learningTime = theirs.learningTime
            rules.learningUntilMinutes = theirs.learningUntilMinutes
            rules.autoplayVideos = theirs.autoplayVideos
            rules.birthday = theirs.birthday
            rules.showAnyway = theirs.showAnyway
            rules.editedAt = theirs.editedAt
            result.profiles[uuid] = rules
        }
        return result
    }

    /// The phone's message to the TV. The hub's learning time switch rides beside the document, one way.
    static func message(_ doc: Any, educationalMornings: Bool?, plex: Double? = nil) -> [String: Any] {
        var message: [String: Any] = ["type": "rules", "doc": doc]
        message["educationalMornings"] = educationalMornings
        // Different from last time: a block, an exception or a yes to a video changed in Plex.
        message["plex"] = plex
        return message
    }

    /// Reads a document a TV sent. Fills in what an older or other-platform copy may leave out.
    static func decode(_ object: Any) -> RulesDocument? {
        guard var doc = object as? [String: Any] else { return nil }
        if var profiles = doc["profiles"] as? [String: Any] {
            for (uuid, value) in profiles {
                guard var profile = value as? [String: Any] else { continue }
                if profile["hidden"] == nil { profile["hidden"] = [String: String]() }
                profiles[uuid] = profile
            }
            doc["profiles"] = profiles
        }
        guard let data = try? JSONSerialization.data(withJSONObject: doc) else { return nil }
        return try? JSONDecoder().decode(RulesDocument.self, from: data)
    }

    /// The document as the protocol sends it: the same JSON iCloud holds.
    static func encode(_ document: RulesDocument) -> Any? {
        guard let data = try? JSONEncoder().encode(document) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}
