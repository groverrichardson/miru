import Foundation

/// What this device last knew about the family, so a failed or empty answer from plex.tv never turns
/// a kid into a grown-up, and "Who's watching?" still has faces with no internet.
struct FamilyMemory: Codable, Equatable {
    var users: [PlexHomeUser] = []
    /// What Plex limits each profile to, by Plex user id.
    var filters: [Int: PlexUserFilters] = [:]
    /// Profiles known to be kids. One stays here until a parent picks the grown-up look for it.
    var kids: Set<String> = []
    /// Profiles Plex clearly said have no limits.
    var grownUps: Set<String> = []
    /// When Miru was last put away on this device.
    var leftAt: Date?

    static let key = "family.memory"

    static func load(from defaults: UserDefaults) -> FamilyMemory {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(FamilyMemory.self, from: $0) } ?? FamilyMemory()
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    /// Takes in what plex.tv said. Anyone it left out keeps what was known. A kid whose limits come
    /// back blank is still a kid: that's far more likely a bad answer than a change.
    mutating func learn(_ users: [PlexHomeUser], limits: [Int: PlexUserFilters], chosen: (PlexHomeUser) -> ProfileMode?) {
        if !users.isEmpty { self.users = users }
        for user in self.users {
            if chosen(user) == .kid { kids.insert(user.uuid) }
            if chosen(user) == .grownUp { kids.remove(user.uuid) }
            guard let limit = limits[user.id] else { continue }
            if limit.isRestricted {
                filters[user.id] = limit
                if chosen(user) != .grownUp { kids.insert(user.uuid) }
                grownUps.remove(user.uuid)
            } else if !kids.contains(user.uuid) {
                filters[user.id] = limit
                grownUps.insert(user.uuid)
            }
        }
    }

    /// A parent's choice wins, then the account owner, then what Plex said. Not sure means kid.
    func mode(for user: PlexHomeUser, chosen: ProfileMode?) -> ProfileMode {
        if let chosen { return chosen }
        if user.admin { return .grownUp }
        if kids.contains(user.uuid) || filters[user.id]?.isRestricted == true { return .kid }
        return grownUps.contains(user.uuid) ? .grownUp : .kid
    }

    /// One of the family's kids for sure, for lists, allowance and exceptions. A profile that only
    /// opens in the kids' look because nobody can vouch for it (Plex's Guest) isn't one.
    func isFamilyKid(_ user: PlexHomeUser, chosen: ProfileMode?) -> Bool {
        if let chosen { return chosen == .kid }
        return !user.admin && (kids.contains(user.uuid) || filters[user.id]?.isRestricted == true)
    }
}

/// When Miru asks "Who's watching?" again instead of going back to a grown-up's profile.
enum AskAgain {
    static let after: TimeInterval = 5 * 60

    /// `own`: this device was set up in the family as a kid's (true) or a parent's (false). nil = shared,
    /// or nobody said. `away`: how long Miru was closed or the screen was off. nil = not known.
    static func asks(leftOpen: ProfileMode, own: Bool?, isPhone: Bool, away: TimeInterval?, relaunch: Bool) -> Bool {
        guard leftOpen == .grownUp, own != false else { return false }
        if own == true, relaunch { return true }
        // A phone nobody set up is a grown-up's own.
        if own == nil, isPhone { return false }
        return (away ?? .infinity) >= after
    }
}
