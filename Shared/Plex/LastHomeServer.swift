import CryptoKit
import Foundation

/// The home address that worked last time, for each sign-in on this device, so opening Miru doesn't wait for a lookup.
/// Addresses over the internet are never kept: a movie must not go that way because of an old answer.
enum LastHomeServer {
    private struct Kept: Codable {
        let id: String
        let name: String
        let url: URL
        let token: String
        /// The server a parent had picked in settings at the time, if any.
        let pick: String?
        let at: Date
    }

    /// Kept in the Keychain because it holds server tokens. Tests bring their own.
    nonisolated(unsafe) static var read: () -> String? = { Keychain.get("home.servers") }
    nonisolated(unsafe) static var write: (String?) -> Void = { Keychain.set($0, for: "home.servers") }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var rounds = 0

    /// Goes up at sign-out, so a lookup that was still running can't bring anything back.
    static var round: Int { lock.withLock { rounds } }

    static func last(userToken: String, pick: String?) -> PlexServerFinder.Found? {
        guard let kept = lock.withLock({ all()[key(userToken)] }), kept.pick == pick else { return nil }
        return .init(id: kept.id, name: kept.name, baseURL: kept.url, token: kept.token, isHome: true)
    }

    /// An unsure answer may only refresh the server that's already kept. Otherwise the Live TV box would be remembered
    /// as the family's server whenever the main one is off for a moment.
    static func learn(_ server: PlexServerFinder.Found, sure: Bool, userToken: String, pick: String?, round: Int) {
        guard server.isHome else { return }
        lock.withLock {
            guard round == rounds else { return }
            var known = all()
            let before = known[key(userToken)]
            guard sure || (before?.id == server.id && before?.pick == pick) else { return }
            known[key(userToken)] = Kept(id: server.id, name: server.name, url: server.baseURL, token: server.token, pick: pick, at: .now)
            // Old sign-ins drop off.
            let newest = known.sorted { $0.value.at > $1.value.at }.prefix(10)
            let data = try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) }))
            write(data.flatMap { String(data: $0, encoding: .utf8) })
        }
    }

    static func forget() {
        lock.withLock {
            rounds += 1
            write(nil)
        }
    }

    private static func all() -> [String: Kept] {
        read().flatMap { try? JSONDecoder().decode([String: Kept].self, from: Data($0.utf8)) } ?? [:]
    }

    private static func key(_ userToken: String) -> String {
        SHA256.hash(data: Data(userToken.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
