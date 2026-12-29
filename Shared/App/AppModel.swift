import Foundation
import Observation
import UIKit

@Observable
@MainActor
final class AppModel {
    enum Phase {
        case launching
        case signedOut
        case pickingProfile
        case connecting(PlexHomeUser)
        case active(Session)
    }

    private(set) var phase: Phase = .launching
    private(set) var users: [PlexHomeUser] = []
    /// What Plex itself limits each profile to, keyed by Plex user id.
    private(set) var plexFilters: [Int: PlexUserFilters] = [:]
    var errorMessage: String?

    let rules: RulesStore

    /// Set by tests so they don't touch the Keychain.
    private let fixedOwnerToken: String?
    private let defaults: UserDefaults
    private var memory: FamilyMemory
    /// The last try at the profile list, or at Plex's limits, didn't work. The picker keeps trying.
    private(set) var profilesFailed = false

    init(ownerToken: String? = nil, rules: RulesStore? = nil, defaults: UserDefaults = .standard) {
        fixedOwnerToken = ownerToken
        self.rules = rules ?? RulesStore()
        self.defaults = defaults
        memory = FamilyMemory.load(from: defaults)
    }

    /// Whether a grown-up's profile left open should make way for "Who's watching?".
    private func asksAgain(_ mode: ProfileMode, relaunch: Bool) -> Bool {
        #if os(tvOS)
        let own: Bool? = nil, isPhone = false
        #else
        let own: Bool? = HubCloud.shared.kid != nil ? true : (HubCloud.shared.isParent ? false : nil)
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        #endif
        return AskAgain.asks(leftOpen: mode, own: own, isPhone: isPhone, away: memory.leftAt.map { Date().timeIntervalSince($0) }, relaunch: relaunch)
    }

    /// Miru was closed or the screen went to sleep.
    func left() {
        memory.leftAt = Date()
        memory.save(to: defaults)
    }

    /// Miru is back in front. A video that kept playing meanwhile (in a corner, or on another screen) means nobody left.
    func returned() {
        guard memory.leftAt != nil, let session else { return }
        let asks = !AwayVideo.wasOn && asksAgain(session.mode, relaunch: false)
        cameBack()
        if asks { leaveProfile() }
    }

    /// The time away is over. Kept any longer, a peek at Control Center tomorrow would count from today.
    private func cameBack() {
        memory.leftAt = nil
        memory.save(to: defaults)
    }

    private var ownerToken: String? {
        get { fixedOwnerToken ?? Keychain.get("ownerToken") }
        set { Keychain.set(newValue, for: "ownerToken") }
    }

    var session: Session? {
        if case .active(let session) = phase { return session }
        return nil
    }

    // MARK: Launch

    func start() async {
        #if DEBUG
        // Lets a simulator run skip the sign-in page during development.
        if ownerToken == nil, let dev = ProcessInfo.processInfo.environment["MIRU_DEV_TOKEN"], !dev.isEmpty {
            ownerToken = dev
        }
        #endif
        guard let ownerToken else {
            phase = .signedOut
            return
        }
        // The faces and limits from last time, until plex.tv answers.
        users = memory.users
        plexFilters = memory.filters
        let savedUUID = Keychain.get("profile.uuid")
        let savedToken = Keychain.get("profile.token")
        // Look for the server while the profile list loads, not after it.
        async let early: PlexServerFinder.Found? = {
            guard let savedToken else { return nil }
            return try? await PlexServerFinder.find(userToken: savedToken)
        }()
        await loadProfiles(ownerToken: ownerToken)

        #if DEBUG
        // A profile named for this run wins over the one used last.
        let named = ProcessInfo.processInfo.environment["MIRU_DEV_PROFILE"] != nil
        #else
        let named = false
        #endif
        if !named, let savedUUID, let savedToken, let user = users.first(where: { $0.uuid == savedUUID }),
           !asksAgain(mode(for: user), relaunch: true) {
            await connect(user: user, userToken: savedToken, found: await early)
            return
        }
        _ = await early
        #if DEBUG
        // For trying the passcode screens: gives the main account's profile this passcode, or none with "off".
        if let code = ProcessInfo.processInfo.environment["MIRU_DEV_PASSCODE"], let owner = users.first(where: \.admin) {
            rules.update(owner.uuid) { mine in
                (mine.lock, mine.passcodeHash) = code == "off" ? (nil, nil) : (.passcode, GrownUpCheck.hash(code, profile: owner.uuid))
            }
        }
        if let name = ProcessInfo.processInfo.environment["MIRU_DEV_PROFILE"],
           let user = users.first(where: { $0.title == name }) {
            try? await choose(user, pin: nil)
            return
        }
        #endif
        if case .launching = phase { phase = .pickingProfile }
    }

    func loadProfiles(ownerToken: String) async {
        // Limits first: a new face shows only once it's known whether it's a kid's.
        async let limits = try? await PlexAccountAPI.userFilters(ownerToken: ownerToken)
        do {
            let found = try await PlexAccountAPI.homeUsers(token: ownerToken)
            let read = await limits ?? [:]
            memory.learn(found, limits: read) { rules.rules(for: $0.uuid).mode }
            memory.save(to: defaults)
            plexFilters = memory.filters
            users = memory.users
            profilesFailed = found.isEmpty || (read.isEmpty && found.count > 1)
        } catch PlexError.badStatus(let code) where code == 401 {
            signOut()
        } catch {
            // The picker says so and keeps trying.
            if users.isEmpty {
                users = memory.users
                plexFilters = memory.filters
            }
            profilesFailed = true
        }
    }

    /// Asks plex.tv for the profiles again, after somebody changed them there.
    func reloadProfiles() async { if let ownerToken { await loadProfiles(ownerToken: ownerToken) } }

    /// Runs while "Who's watching?" is up: keeps asking until the profiles and their limits are in.
    func keepTryingProfiles(first: Duration = .seconds(3)) async {
        var wait = first
        while !Task.isCancelled, profilesFailed || users.isEmpty {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let ownerToken else { return }
            await loadProfiles(ownerToken: ownerToken)
            wait = min(wait * 2, .seconds(20))
        }
    }

    // MARK: Sign-in

    /// Makes a link code and returns the Plex page to approve it on.
    func beginSignIn() async throws -> (pin: PlexPin, url: URL) {
        let pin = try await PlexAccountAPI.createPin()
        return (pin, PlexAccountAPI.authURL(for: pin))
    }

    /// Makes a short code for the TV to show. The owner types it at plex.tv/link on a phone.
    func beginLinkSignIn() async throws -> PlexPin {
        try await PlexAccountAPI.createPin(strong: false)
    }

    /// Waits until the owner approves the code on Plex's page.
    func finishSignIn(pin: PlexPin) async throws {
        for _ in 0..<150 {
            try await Task.sleep(for: .seconds(2))
            if let token = try await PlexAccountAPI.checkPin(id: pin.id).authToken, !token.isEmpty {
                ownerToken = token
                await loadProfiles(ownerToken: token)
                phase = .pickingProfile
                return
            }
        }
        throw PlexError.notSignedIn
    }

    func signOut() {
        ownerToken = nil
        LastHomeServer.forget()
        Keychain.set(nil, for: "profile.uuid")
        Keychain.set(nil, for: "profile.token")
        users = []
        plexFilters = [:]
        memory = FamilyMemory()
        memory.save(to: defaults)
        session?.retire()
        phase = .signedOut
    }

    // MARK: Profiles

    func mode(for user: PlexHomeUser) -> ProfileMode {
        memory.mode(for: user, chosen: rules.rules(for: user.uuid).mode)
    }

    func choose(_ user: PlexHomeUser, pin: String?) async throws {
        guard let ownerToken else { throw PlexError.notSignedIn }
        GrownUpCheck.used()
        let userToken = try await PlexAccountAPI.switchUser(uuid: user.uuid, pin: pin, token: ownerToken)
        Keychain.set(user.uuid, for: "profile.uuid")
        Keychain.set(userToken, for: "profile.token")
        await connect(user: user, userToken: userToken)
    }

    private func connect(user: PlexHomeUser, userToken: String, found: PlexServerFinder.Found? = nil) async {
        if found == nil { phase = .connecting(user) }
        do {
            let server: PlexServerFinder.Found
            if let found { server = found } else { server = try await PlexServerFinder.find(userToken: userToken) }
            let api = PlexServerAPI(baseURL: server.baseURL, token: server.token)
            let session = Session(
                user: user,
                api: api,
                mode: mode(for: user),
                serverName: server.name,
                userToken: userToken,
                plexFilters: plexFilters[user.id],
                rules: rules
            )
            session.subtitleFetcher = ownerToken.map { PlexServerAPI(baseURL: server.baseURL, token: $0) }
            self.session?.retire()
            cameBack()
            phase = .active(session)
            #if DEBUG
            if ProcessInfo.processInfo.environment["MIRU_DEV_COUNTS"] != nil { Task { await ListCounts.log(session) } }
            #endif
        } catch {
            errorMessage = error.localizedDescription
            phase = .pickingProfile
        }
    }

    /// A kid's view of the library, for reviewing in parent settings what the "made for kids"
    /// check holds back. Reuses the open session when it's that kid's.
    func reviewSession(for user: PlexHomeUser) async -> Session? {
        if case .active(let current) = phase, current.user.uuid == user.uuid { return current }
        guard let ownerToken else { return nil }
        do {
            let token: String
            if let saved = Keychain.get("family.\(user.uuid)") {
                token = saved
            } else {
                token = try await PlexAccountAPI.switchUser(uuid: user.uuid, pin: nil, token: ownerToken)
                Keychain.set(token, for: "family.\(user.uuid)")
            }
            let server = try await PlexServerFinder.find(userToken: token)
            return Session(
                user: user,
                api: PlexServerAPI(baseURL: server.baseURL, token: server.token),
                mode: .kid,
                serverName: server.name,
                userToken: token,
                plexFilters: plexFilters[user.id],
                rules: rules
            )
        } catch {
            forgetFamilyToken(for: user)
            return nil
        }
    }

    // MARK: Everyone's watchlists (account owner only)

    /// Every Home profile with a plex.tv sign-in for it, for reading everyone's watchlist.
    /// Sign-ins are kept in the Keychain, so profiles are switched into once, one at a time:
    /// plex.tv refuses a burst of switches. Profiles locked with a Plex PIN are left out.
    func familyProfiles(current: Session) async -> [(user: PlexHomeUser, token: String)] {
        guard let ownerToken else { return [] }
        if users.isEmpty { await loadProfiles(ownerToken: ownerToken) }
        var found: [(user: PlexHomeUser, token: String)] = []
        for user in users {
            if user.uuid == current.user.uuid {
                found.append((user, current.userToken))
                continue
            }
            guard !user.protected else { continue }
            if let saved = Keychain.get("family.\(user.uuid)") {
                found.append((user, saved))
                continue
            }
            for attempt in 0..<3 {
                do {
                    let token = try await PlexAccountAPI.switchUser(uuid: user.uuid, pin: nil, token: ownerToken)
                    Keychain.set(token, for: "family.\(user.uuid)")
                    found.append((user, token))
                    break
                } catch PlexError.badStatus(429) {
                    try? await Task.sleep(for: .seconds(2 * (attempt + 1)))
                } catch {
                    break
                }
            }
        }
        return found
    }

    /// Drops a kept sign-in that plex.tv no longer accepts. The next load makes a fresh one.
    func forgetFamilyToken(for user: PlexHomeUser) {
        Keychain.set(nil, for: "family.\(user.uuid)")
    }

    /// Back to the profile picker. Callers put the parent gate in front of this for kids.
    func leaveProfile() {
        if session?.isKid == true { GrownUpCheck.leftAKidsProfile() } else { GrownUpCheck.used() }
        Keychain.set(nil, for: "profile.uuid")
        Keychain.set(nil, for: "profile.token")
        session?.retire()
        phase = .pickingProfile
        if let ownerToken { Task { await loadProfiles(ownerToken: ownerToken) } }
    }

    // MARK: Changing what Plex allows (parent settings only)

    /// The Plex label that marks a title as always allowed for one profile.
    nonisolated static func allowLabel(for user: PlexHomeUser) -> String {
        "Allow-" + user.title.filter { $0.isLetter || $0.isNumber }
    }

    private func saveFilters(_ filters: PlexUserFilters, for user: PlexHomeUser) async throws {
        guard let ownerToken else { throw PlexError.notSignedIn }
        try await PlexAccountAPI.updateFilters(userID: user.id, filters: filters, ownerToken: ownerToken)
        memory.learn([], limits: [user.id: filters]) { rules.rules(for: $0.uuid).mode }
        memory.save(to: defaults)
        plexFilters[user.id] = filters
        refreshCurrentSession()
    }

    /// Sets which ratings a profile may watch. Labels on the profile are kept.
    func setRatings(movies: [String], television: [String], for user: PlexHomeUser) async throws {
        let current = plexFilters[user.id] ?? PlexUserFilters(movies: "", television: "")
        var movieFilter = PlexFilterString(current.movies)
        var showFilter = PlexFilterString(current.television)
        movieFilter.set("contentRating", movies)
        showFilter.set("contentRating", television)
        try await saveFilters(PlexUserFilters(movies: movieFilter.raw, television: showFilter.raw), for: user)
    }

    /// Lets one profile watch a title its ratings would block: tags the title in Plex
    /// and makes sure the profile's Plex limits accept that tag.
    func allow(_ item: PlexItem, for user: PlexHomeUser) async throws {
        guard let api = await ownerServerAPI() else { throw PlexError.noServer }
        let label = Self.allowLabel(for: user)
        try await api.setLabel(label, on: item, present: true)

        let current = plexFilters[user.id] ?? PlexUserFilters(movies: "", television: "")
        var filter = PlexFilterString(item.isShow ? current.television : current.movies)
        // A profile with no rating limit already sees everything. Adding a label there would lock it down.
        guard !filter.values("contentRating").isEmpty, !filter.values("label").contains(label) else { return }
        filter.set("label", filter.values("label") + [label])
        let updated = item.isShow
            ? PlexUserFilters(movies: current.movies, television: filter.raw)
            : PlexUserFilters(movies: filter.raw, television: current.television)
        try await saveFilters(updated, for: user)
        HubStore.shared.poke()
    }

    func removeAllowance(_ item: PlexItem, for user: PlexHomeUser) async throws {
        guard let api = await ownerServerAPI() else { throw PlexError.noServer }
        try await api.setLabel(Self.allowLabel(for: user), on: item, present: false)
        HubStore.shared.poke()
    }

    /// Titles tagged as always allowed for this profile.
    func allowedTitles(for user: PlexHomeUser) async -> [PlexItem] {
        guard let api = await ownerServerAPI() else { return [] }
        let label = Self.allowLabel(for: user)
        var found: [PlexItem] = []
        for section in (try? await api.sections()) ?? [] where section.type == "movie" || section.type == "show" {
            found += (try? await api.items(section: section.key, type: section.type == "movie" ? 1 : 2, label: label)) ?? []
        }
        return found.sorted { $0.title < $1.title }
    }

    // MARK: Exceptions

    /// The family's kids, for "who's it for", the hub's lists and YouTube approvals.
    var kids: [PlexHomeUser] { users.filter { memory.isFamilyKid($0, chosen: rules.rules(for: $0.uuid).mode) } }

    /// Every movie and show a parent let past the age rule. The Plex tags are the only list.
    func exceptions() async throws -> [KidExceptionTitle] {
        guard let api = await ownerServerAPI() else { throw PlexError.noServer }
        let kids = kids
        var items: [String: PlexItem] = [:]
        var labels: [String: Set<String>] = [:]
        let wanted = [Session.allowEveryoneLabel, Session.blockEveryoneLabel]
            + kids.flatMap { [Self.allowLabel(for: $0), Session.blockLabel(for: $0)] }
        for section in try await api.sections() where (section.type == "movie" || section.type == "show") && !Session.isYouTube(section) {
            for label in wanted {
                for item in try await api.items(section: section.key, type: section.type == "movie" ? 1 : 2, label: label) {
                    items[item.ratingKey] = item
                    labels[item.ratingKey, default: []].insert(label)
                }
            }
        }
        let found = items.values.compactMap { KidExceptionTitle(item: $0, labels: labels[$0.ratingKey] ?? [], kids: kids) }
        let unknown = found.map(\.item).filter(TitleAgeStore.shared.needsLookup).map(\.ratingKey)
        for start in stride(from: 0, to: unknown.count, by: 20) {
            TitleAgeStore.shared.learn((try? await api.fullRecords(ratingKeys: Array(unknown[start..<min(start + 20, unknown.count)]))) ?? [])
        }
        return found.sorted {
            let order = $0.item.title.localizedStandardCompare($1.item.title)
            return order == .orderedSame ? ($0.item.year ?? 0) < ($1.item.year ?? 0) : order == .orderedAscending
        }
    }

    /// Lets every kid, one kid or no kid see a title past the age rule. The new tag goes on before
    /// the old ones come off, so nobody loses the title halfway.
    func setException(_ item: PlexItem, for audience: KidExceptionTitle.Audience?, had labels: Set<String>) async throws {
        guard let api = await ownerServerAPI() else { throw PlexError.noServer }
        var keep: String?
        switch audience {
        case .everyone:
            keep = Session.allowEveryoneLabel
            try await api.setLabel(Session.allowEveryoneLabel, on: item, present: true)
        case .only(let kid):
            keep = Self.allowLabel(for: kid)
            try await allow(item, for: kid)
        case nil: break
        }
        let mine = Set([Session.allowEveryoneLabel] + kids.map(Self.allowLabel(for:)))
        for label in labels where mine.contains(label) && label != keep {
            try await api.setLabel(label, on: item, present: false)
        }
        HubStore.shared.poke()
    }

    /// Servers the owner can reach, for the picker in parent settings.
    func ownerServers() async -> [PlexServerFinder.Found] {
        guard let ownerToken else { return [] }
        return (try? await PlexServerFinder.reachable(userToken: ownerToken)) ?? []
    }

    /// Remembers which server is the family's and reconnects to it.
    func chooseServer(id: String) async {
        PlexServerFinder.chosenServerID = id
        ownerAPI = nil
        guard let current = session else { return }
        await connect(user: current.user, userToken: current.userToken)
    }

    /// Hides a title from one profile by tagging it in Plex, so every family device agrees.
    func block(_ item: PlexItem, for user: PlexHomeUser) async throws {
        guard let api = await ownerServerAPI() else { throw PlexError.noServer }
        try await api.setLabel(Session.blockLabel(for: user), on: item, present: true)
        HubStore.shared.poke()
    }

    func unblock(_ item: PlexItem, label: String) async throws {
        guard let api = await ownerServerAPI() else { throw PlexError.noServer }
        try await api.setLabel(label, on: item, present: false)
        HubStore.shared.poke()
    }

    /// Titles blocked for this profile, each with the Plex tag that blocks it.
    func blockedTitles(for user: PlexHomeUser) async -> [(item: PlexItem, label: String)] {
        guard let api = await ownerServerAPI() else { return [] }
        var found: [(PlexItem, String)] = []
        for section in (try? await api.sections()) ?? [] where section.type == "movie" || section.type == "show" {
            for label in [Session.blockLabel(for: user), Session.blockEveryoneLabel] {
                let items = (try? await api.items(section: section.key, type: section.type == "movie" ? 1 : 2, label: label)) ?? []
                found += items.map { ($0, label) }
            }
        }
        return found.sorted { $0.0.title < $1.0.title }.map { (item: $0.0, label: $0.1) }
    }

    private var ownerAPI: PlexServerAPI?

    /// The server as the account owner sees it (everything). Only parent settings use this.
    func ownerServerAPI() async -> PlexServerAPI? {
        if let ownerAPI { return ownerAPI }
        guard let ownerToken, let server = try? await PlexServerFinder.find(userToken: ownerToken) else { return nil }
        ownerAPI = PlexServerAPI(baseURL: server.baseURL, token: server.token)
        return ownerAPI
    }

    /// Rebuilds the current session after a parent changes this profile's rules.
    func refreshCurrentSession() {
        guard let current = session else { return }
        let session = Session(
            user: current.user,
            api: current.api,
            mode: mode(for: current.user),
            serverName: current.serverName,
            userToken: current.userToken,
            plexFilters: current.plexFilters,
            rules: rules
        )
        session.subtitleFetcher = current.subtitleFetcher
        current.retire()
        phase = .active(session)
    }
}
