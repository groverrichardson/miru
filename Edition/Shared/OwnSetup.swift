import Foundation

/// What a family puts in themselves (the page is OwnSetupView). Everything works without any of it, apart from what
/// each one is for.
enum OwnSetup {
    private static let addressKey = "own.serverAddress"

    /// The Plex server's address, when finding it by itself doesn't work.
    static var serverAddress: URL? { UserDefaults.standard.string(forKey: addressKey).flatMap(address) }
    static var typedAddress: String { UserDefaults.standard.string(forKey: addressKey) ?? "" }

    /// False when it can't be an address.
    @discardableResult
    static func setServerAddress(_ typed: String) -> Bool {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.isEmpty || address(typed) != nil else { return false }
        UserDefaults.standard.set(typed.isEmpty ? nil : typed, forKey: addressKey)
        LastHomeServer.forget()
        return true
    }

    /// "nas" and "nas:32400" count too: http, and Plex's usual port.
    static func address(_ typed: String) -> URL? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, var parts = URLComponents(string: typed.contains("://") ? typed : "http://" + typed),
              let host = parts.host, !host.isEmpty, ["http", "https"].contains(parts.scheme?.lowercased() ?? "") else { return nil }
        if parts.port == nil, parts.scheme?.lowercased() == "http" { parts.port = 32400 }
        parts.path = ""
        (parts.query, parts.fragment) = (nil, nil)
        return parts.url
    }
}

/// Whether the account the app is signed in with has Plex Pass. Plex keeps some features for it, and an app may not hand
/// them out without one.
enum PlexPass {
    private struct Account: Decodable {
        struct Subscription: Decodable { let active: Bool? }
        let subscription: Subscription?
    }

    static func isActive() async -> Bool {
        guard !Sample.isOn, let token = Keychain.get("ownerToken") else { return false }
        let request = PlexHTTP.request(URL(string: "https://plex.tv/api/v2/user")!, token: token, timeout: 10)
        return (try? await PlexHTTP.json(Account.self, for: request))?.subscription?.active == true
    }
}

/// The family's own key for Podcast Index. It's in the keychain, and goes to the family's other devices locked with the
/// family code, so a kid's iPad can search too.
struct PodcastKeys: Codable, Equatable {
    var key: String
    var secret: String

    private static let place = "own.podcastIndex", record = "keys/podcasts"

    @MainActor static var areSet: Bool { current != nil }

    @MainActor static var current: PodcastKeys? {
        if let mine = Keychain.get(place), let keys = try? JSONDecoder().decode(PodcastKeys.self, from: Data(mine.utf8)) { return keys }
        guard let family = HubCloud.shared.family, let box = HubStore.shared.carriedBoxes(record)[""],
              let data = Data(base64Encoded: box).flatMap(family.open) else { return nil }
        return try? JSONDecoder().decode(PodcastKeys.self, from: data)
    }

    @MainActor static func save(_ keys: PodcastKeys?) {
        guard let keys, let data = try? JSONEncoder().encode(keys) else {
            Keychain.set(nil, for: place)
            if HubCloud.shared.family != nil { HubStore.shared.remove(record) }
            return
        }
        Keychain.set(String(decoding: data, as: UTF8.self), for: place)
        share()
    }

    /// Also called when a family starts after the key was put in.
    @MainActor static func share() {
        guard let family = HubCloud.shared.family, let mine = Keychain.get(place) else { return }
        // A new lock each time, so only write when the family doesn't have these yet.
        if let box = HubStore.shared.carriedBoxes(record)[""], let there = Data(base64Encoded: box).flatMap(family.open), there == Data(mine.utf8) { return }
        guard let box = family.seal(Data(mine.utf8)) else { return }
        HubStore.shared.put(box.base64EncodedString(), for: record)
    }
}
