#if DEBUG
import Foundation

/// For testing that long lists load to the end: runs the app's own loaders for the open profile and logs
/// what they hold next to what Plex has. Launch with MIRU_DEV_COUNTS=1.
@MainActor
enum ListCounts {
    static func log(_ session: Session) async {
        let who = session.user.title
        await session.loadGuards()
        _ = await session.loadCatalog()
        // Kids' ages are worked out right after the first load.
        try? await Task.sleep(for: .seconds(6))
        let catalog = await session.loadCatalog()
        for section in await session.videoSections() + session.youtubeSections() {
            let type = section.type == "movie" ? 1 : 2
            let total = (try? await session.api.count(section: section.key, type: type)) ?? -1
            // Every title Miru is allowed to hold, asked for by position so nothing can cut it short.
            var held: [PlexItem] = []
            for start in stride(from: 0, to: total, by: 100) {
                held += (try? await session.api.items(section: section.key, type: type, start: start, size: 100)) ?? []
            }
            let right = Set(session.visible(held).map(\.ratingKey))
            let inCatalog = Set(catalog.map(\.ratingKey)).intersection(held.map(\.ratingKey))
            NSLog("[count] %@ | %@ | Plex %d, not hidden %d, profile sees %d | catalog %d", who, section.title, total, held.count, right.count, inCatalog.count)
            let library = LibraryModel()
            await library.reload(section: section, sort: .title, unwatchedOnly: false, genre: nil, session: session)
            var asks = 1
            while asks < 40 {
                let before = library.items.count
                await library.loadMore(section: section, sort: .title, unwatchedOnly: false, genre: nil, session: session)
                if library.items.count == before { break }
                asks += 1
            }
            let keys = library.items.map(\.ratingKey)
            NSLog("[count] %@ | %@ | library grid %d, of them repeated %d, missing %d, asks %d", who, section.title, keys.count, keys.count - Set(keys).count, right.subtracting(keys).count, asks)
        }
        let feeds = FeedStore()
        for kind in [LibraryKind.movies, .shows] {
            await feeds.loadLibrary(kind, session: session)
            NSLog("[count] %@ | kids' wall of %@ %d", who, kind == .movies ? "movies" : "shows", feeds.items(for: kind)?.count ?? -1)
        }
        let videos = VideosModel()
        await videos.load(session)
        NSLog("[count] %@ | videos in channels %d", who, videos.channels.map(\.videos.count).reduce(0, +))
        NSLog("[count] %@ done", who)
    }
}
#endif
