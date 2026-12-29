import Foundation

/// Titles someone put on their watchlist, or a kid asked for in the app, that have
/// now landed on the server. They lead that person's banner for a week, or until they start them.
enum WishCameTrue {
    static let window: TimeInterval = 7 * 24 * 3600

    @MainActor
    static func items(for session: Session, now: Date = Date()) async -> [PlexItem] {
        let list = (try? await PlexDiscoverAPI(userToken: session.userToken).watchlist()) ?? []
        // A kid's asks live in the app's request list, not on their Plex watchlist, newest first.
        let asked = session.rules.document.requests
            .filter { $0.profileUUID == session.user.uuid && $0.status != .declined }
            .sorted { $0.askedAt > $1.askedAt }
            .map(\.guid)
        var guids: [String] = []
        for guid in asked + list.map(\.guid) where !guids.contains(guid) { guids.append(guid) }
        guard !guids.isEmpty else { return [] }
        let found = await session.api.itemsOnServer(guids: guids)
        // Asks first, then watchlist order, newest wishes first.
        let fresh = guids.compactMap { found[$0] }.filter { qualifies($0, now: now) }
        return session.visible(fresh)
    }

    /// Arrived in the last week, has banner art, and nobody on this profile has started it.
    static func qualifies(_ item: PlexItem, now: Date = Date()) -> Bool {
        guard let added = item.addedAt, item.art != nil else { return false }
        let arrived = Date(timeIntervalSince1970: TimeInterval(added))
        guard now.timeIntervalSince(arrived) < window else { return false }
        let started = (item.viewCount ?? 0) > 0 || (item.viewOffset ?? 0) > 0 || (item.viewedLeafCount ?? 0) > 0
        return !started
    }

    /// The banner's order: wishes first, then the usual picks without repeats.
    static func lead(_ wishes: [PlexItem], before others: [PlexItem], limit: Int = 7) -> [PlexItem] {
        let keys = Set(wishes.map(\.ratingKey))
        return Array((wishes + others.filter { !keys.contains($0.ratingKey) }).prefix(limit))
    }
}
