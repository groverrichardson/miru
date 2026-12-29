import CryptoKit
import Foundation

/// Podcast Index (podcastindex.org), an open directory of podcasts. Everybody uses their own free key. Without one
/// there's no search and no "new shows", and podcasts are added by their address.
enum PodcastDirectory {
    enum Trouble: LocalizedError {
        case wrongKey, noAnswer
        var errorDescription: String? {
            switch self {
            case .wrongKey: "Podcast Index doesn't know this key and secret."
            case .noAnswer: "Podcast Index isn't answering right now."
            }
        }
    }

    private struct Feeds: Decodable { let feeds: [Feed] }
    private struct One: Decodable { let feed: Feed }
    struct Feed: Decodable {
        let id: Int
        let title: String?
        let url: String?
        let author: String?
        let artwork: String?
        let image: String?
        let explicit: Bool?
        let categories: [String: String]?
    }

    /// Filed under something for kids, and not under parenting, which is for grown-ups.
    static func isForKids(_ feed: Feed) -> Bool {
        let kinds = Set((feed.categories ?? [:]).values.map { $0.lowercased() })
        return feed.explicit != true && !kinds.contains("parenting") && !kinds.isDisjoint(with: ["kids", "stories", "pets"])
    }

    static func show(_ feed: Feed) -> PodcastShow? {
        guard let title = feed.title, !title.isEmpty, let url = feed.url, feed.explicit != true, !NeverForKids.blocks(title, feed.author) else { return nil }
        let picture = [feed.artwork, feed.image].compactMap { $0 }.first { !$0.isEmpty }
        return PodcastShow(id: String(feed.id), title: title, author: feed.author ?? "", artwork: picture, feedURL: url)
    }

    /// Search every podcast. `kidsOnly` keeps it to clean kids' shows.
    static func search(_ term: String, kidsOnly: Bool) async -> [PodcastShow] {
        guard !NeverForKids.blocks(term), let keys = await PodcastKeys.current else { return [] }
        let found = (try? await ask(Feeds.self, "search/byterm", ["q": term, "max": "60", "clean": ""], keys))?.feeds ?? []
        return found.filter { !kidsOnly || isForKids($0) }.prefix(40).compactMap(show)
    }

    /// One show by its number.
    static func show(id: String) async -> PodcastShow? {
        guard Int(id) != nil, let keys = await PodcastKeys.current else { return nil }
        return (try? await ask(One.self, "podcasts/byfeedid", ["id": id], keys)).flatMap { show($0.feed) }
    }

    /// The kids' podcasts people are listening to most right now.
    static func kidsChart() async -> [PodcastShow] {
        guard let keys = await PodcastKeys.current else { return [] }
        let trending = (try? await ask(Feeds.self, "podcasts/trending", ["cat": "Kids", "notcat": "Parenting", "lang": "en", "max": "20"], keys))?.feeds ?? []
        // This list doesn't say which ones are explicit, so each show is asked about, and one that can't say stays out.
        return await withTaskGroup(of: (Int, PodcastShow?).self) { group in
            for (place, feed) in trending.enumerated() {
                group.addTask {
                    let full = (try? await ask(One.self, "podcasts/byfeedid", ["id": String(feed.id)], keys))?.feed
                    return (place, full.flatMap { $0.explicit == false && isForKids($0) ? show($0) : nil })
                }
            }
            var found: [(Int, PodcastShow)] = []
            for await (place, one) in group { if let one { found.append((place, one)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Throws when the key is wrong or nobody answers.
    static func check(_ keys: PodcastKeys) async throws {
        _ = try await ask(Feeds.self, "search/byterm", ["q": "stories", "max": "1"], keys)
    }

    /// The headers Podcast Index wants: the key, the time, and both locked together with the secret.
    static func headers(_ keys: PodcastKeys, at time: Date = Date()) -> [String: String] {
        let now = String(Int(time.timeIntervalSince1970))
        let lock = Insecure.SHA1.hash(data: Data((keys.key + keys.secret + now).utf8)).map { String(format: "%02x", $0) }.joined()
        return ["X-Auth-Key": keys.key, "X-Auth-Date": now, "Authorization": lock, "User-Agent": "Miru/1.0"]
    }

    private static func ask<T: Decodable>(_ type: T.Type, _ path: String, _ query: [String: String], _ keys: PodcastKeys) async throws -> T {
        var parts = URLComponents(string: "https://api.podcastindex.org/api/1.0/" + path)!
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value.isEmpty ? nil : $0.value) }
        // A plus would arrive as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        var request = URLRequest(url: parts.url!, timeoutInterval: 15)
        for (name, value) in headers(keys) { request.setValue(value, forHTTPHeaderField: name) }
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { throw Trouble.noAnswer }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: break
        case 401, 403: throw Trouble.wrongKey
        default: throw Trouble.noAnswer
        }
        guard let answer = try? JSONDecoder().decode(type, from: data) else { throw Trouble.noAnswer }
        return answer
    }
}

/// A podcast from its own address, the way every podcast app can add one. No directory and no key.
enum PodcastAddress {
    static func show(at typed: String) async -> PodcastShow? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: typed.contains("://") ? typed : "https://" + typed), url.host() != nil,
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return read(data, url: url)
    }

    static func read(_ data: Data, url: URL) -> PodcastShow? {
        let head = Head(), parser = XMLParser(data: data)
        parser.delegate = head
        parser.parse()
        guard let title = head.found["title"], !title.isEmpty, !["yes", "true", "explicit"].contains(head.found["itunes:explicit"]?.lowercased() ?? ""),
              !NeverForKids.blocks(title, head.found["itunes:author"]) else { return nil }
        let id = SHA256.hash(data: Data(url.absoluteString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return PodcastShow(id: "address-" + id, title: title, author: head.found["itunes:author"] ?? "", artwork: head.found["picture"], feedURL: url.absoluteString)
    }

    /// What the feed says about the show itself, before its first episode.
    private final class Head: NSObject, XMLParserDelegate {
        var found: [String: String] = [:]
        private var path: [String] = [], text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if name == "item" { return parser.abortParsing() }
            path.append(name)
            text = ""
            if name == "itunes:image", let picture = attributes["href"] { found["picture"] = picture }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if path.count == 3, path[1] == "channel", ["title", "itunes:author", "itunes:explicit"].contains(name), found[name] == nil {
                found[name] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            path.removeLast()
        }
    }
}
