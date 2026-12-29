import Observation
import SwiftUI

/// Holds what each tab has loaded, so switching tabs is instant instead of a fresh download every time.
@Observable
@MainActor
final class FeedStore {
    let home = HomeModel()
    let wishes = WishModel()
    let videos = VideosModel()
    private(set) var library: [LibraryKind: [PlexItem]] = [:]
    private var libraryLoadedAt: [LibraryKind: Date] = [:]

    func items(for kind: LibraryKind) -> [PlexItem]? { library[kind] }

    /// Loads a whole wall of posters once, then only again when it is older than 30 minutes.
    func loadLibrary(_ kind: LibraryKind, session: Session, force: Bool = false) async {
        if !force, let loaded = libraryLoadedAt[kind], Date().timeIntervalSince(loaded) < 30 * 60 { return }
        await session.loadGuards()
        var all: [PlexItem] = []
        for section in await session.videoSections() where section.type == kind.sectionType {
            var start = 0
            while !Task.isCancelled {
                let page = try? await session.api.itemsPage(section: section.key, type: kind.plexType, sort: "titleSort", start: start, size: 200)
                all += session.visible(page?.items ?? [])
                // Show the first screenful right away on the first load.
                if library[kind] == nil || libraryLoadedAt[kind] == nil { library[kind] = all }
                if page?.isLast(asked: 200) ?? true { break }
                start += 200
            }
        }
        library[kind] = all
        libraryLoadedAt[kind] = Date()
    }
}

@Observable
@MainActor
final class VideosModel {
    private(set) var channels: [ChannelRow] = []
    /// New this week, quick ones and topics across every channel.
    private(set) var topics: [ChannelRow] = []
    private(set) var loaded = false

    func load(_ session: Session) async {
        let api = session.api
        await session.loadGuards()
        // Rows come from the videos themselves, grouped by their channel. A kid's Plex account
        // can see a channel's videos without seeing that channel's collection, so collections
        // only lend their picture when they're visible.
        var videos: [PlexItem] = []
        var pictures: [String: String] = [:]
        for section in await session.youtubeSections() {
            var start = 0
            while !Task.isCancelled {
                let page = try? await api.itemsPage(section: section.key, type: 1, sort: "addedAt:desc", start: start, size: 200)
                videos += page?.items ?? []
                if page?.isLast(asked: 200) ?? true { break }
                start += 200
            }
            for collection in (try? await api.collections(section: section.key)) ?? [] {
                if let thumb = collection.thumb { pictures[collection.title.lowercased()] = thumb }
            }
        }
        session.noteVideos(videos)
        var byChannel = Dictionary(grouping: session.visible(videos)) { $0.studio ?? "Videos" }
        #if DEBUG
        // For seeing a longer list before it's real: deals the videos out to these made up channels
        // (MIRU_DEV_CHANNELS="One Channel|Another Channel|...").
        if let names = ProcessInfo.processInfo.environment["MIRU_DEV_CHANNELS"]?.split(separator: "|").map(String.init), !names.isEmpty {
            byChannel = Dictionary(grouping: session.visible(videos).enumerated()) { names[$0.offset % names.count] }.mapValues { $0.map(\.element) }
        }
        #endif
        let rows: [ChannelRow] = byChannel.map { name, items in
            let sorted = items.sorted { ($0.addedAt ?? 0) > ($1.addedAt ?? 0) }
            return ChannelRow(id: "channel-\(name)", name: name, picture: pictures[name.lowercased()] ?? sorted.first?.thumb, videos: sorted)
        }
        channels = rows.sorted { ($0.videos.first?.addedAt ?? 0) > ($1.videos.first?.addedAt ?? 0) }
        topics = VideoTopics.rows(from: session.visible(videos))
        loaded = true
    }
}

/// Which wall of posters: every show or every movie.
enum LibraryKind {
    case shows, movies

    var plexType: Int { self == .movies ? 1 : 2 }
    var sectionType: String { self == .movies ? "movie" : "show" }
}
