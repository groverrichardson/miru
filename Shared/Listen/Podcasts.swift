import Foundation

/// A podcast the family listens to. Added by a grown-up, or found by a kid in the kids' charts.
struct PodcastShow: Codable, Hashable, Identifiable {
    /// The directory's number for it, so the same show is never added twice.
    let id: String
    let title: String
    let author: String
    let artwork: String?
    let feedURL: String
    /// Who added it, for the list in parent settings. nil = a grown-up.
    var addedBy: String?
}

/// One episode, with everything needed to play it later without the feed.
struct PodcastEpisode: Codable, Hashable, Identifiable {
    let id: String
    let showID: String
    let showTitle: String
    let title: String
    let audioURL: String
    let artwork: String?
    let published: Date?
    let duration: TimeInterval?
}


/// Reads a podcast's RSS feed into episodes, newest first. Explicit episodes are left out.
final class PodcastFeedParser: NSObject, XMLParserDelegate {
    private let show: PodcastShow
    private(set) var episodes: [PodcastEpisode] = []
    private(set) var showArtwork: String?

    private var inItem = false
    private var text = ""
    private var item: [String: String] = [:]

    init(show: PodcastShow) { self.show = show }

    static func episodes(for show: PodcastShow) async -> [PodcastEpisode] {
        guard let url = URL(string: show.feedURL),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return [] }
        return parse(data, show: show)
    }

    static func parse(_ data: Data, show: PodcastShow) -> [PodcastEpisode] {
        let reader = PodcastFeedParser(show: show)
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.parse()
        return reader.episodes
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "item":
            inItem = true
            item = [:]
        case "enclosure" where inItem:
            if let url = attributes["url"], (attributes["type"] ?? "audio").hasPrefix("audio") || url.contains(".mp3") || url.contains(".m4a") {
                item["audio"] = url
            }
        case "itunes:image":
            if inItem { item["image"] = attributes["href"] } else if showArtwork == nil { showArtwork = attributes["href"] }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { text += String(decoding: CDATABlock, as: UTF8.self) }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard inItem else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title": item["title"] = value
        case "guid": item["guid"] = value
        case "pubDate": item["date"] = value
        case "itunes:duration": item["duration"] = value
        case "itunes:explicit": item["explicit"] = value.lowercased()
        case "item":
            inItem = false
            if let audio = item["audio"], let title = item["title"], !NeverForKids.blocks(title, show.title), !["yes", "true", "explicit"].contains(item["explicit"] ?? "") {
                episodes.append(PodcastEpisode(
                    id: item["guid"].flatMap { $0.isEmpty ? nil : $0 } ?? audio,
                    showID: show.id,
                    showTitle: show.title,
                    title: title,
                    audioURL: audio,
                    artwork: item["image"] ?? show.artwork,
                    published: item["date"].flatMap(Self.date),
                    duration: item["duration"].flatMap(Self.seconds)
                ))
            }
        default: break
        }
    }

    private static let dateFormats = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z"]

    static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in dateFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// "3600", "1:00:00" or "59:30" to seconds.
    static func seconds(_ text: String) -> TimeInterval? {
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty, parts.count == text.split(separator: ":").count else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}

extension PodcastEpisode {
    /// Finding one by voice, on the phone and the TV. Episodes whose title, or show and title together, fit what was said. Best first.
    static func match(_ spoken: String, in all: [PodcastEpisode]) -> [PodcastEpisode] {
        let scored = all.map { episode -> (PodcastEpisode, Double) in
            let title = TitleMatcher.score(spoken: spoken, title: episode.title)
            let both = TitleMatcher.score(spoken: spoken, title: "\(episode.showTitle) \(episode.title)")
            let show = TitleMatcher.score(spoken: spoken, title: episode.showTitle) * 0.6
            return (episode, max(title, both, show))
        }
        let good = scored.filter { $0.1 >= 0.5 }.sorted { $0.1 > $1.1 }
        var seen = Set<String>()
        return good.map(\.0).filter { seen.insert($0.id).inserted }.prefix(24).map { $0 }
    }
}
