import SwiftUI

/// Videos from the trusted YouTube channels: topic rows across channels, then a row per channel.
struct TVVideosView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(FeedStore.self) private var feeds
    @Environment(\.scenePhase) private var scenePhase
    /// YouTube collections, in a row at the top.
    var collections: [PlexItem] = []
    private var channels: [ChannelRow] { feeds.videos.channels }
    private var loaded: Bool { feeds.videos.loaded }

    /// Videos a kid is partway through, most recently watched first.
    private var keepWatching: [PlexItem] {
        channels.flatMap(\.videos)
            .filter { $0.progress != nil }
            .sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                TVCollectionsRow(collections: collections)
                if !keepWatching.isEmpty {
                    TVRow {
                        TVRowHeader(symbol: "play.fill", title: "Keep Watching", color: .sunshine)
                    } content: {
                        ForEach(keepWatching) { video in
                            TVPlayCard(item: video, isVideo: true) { router.playVideo(video, session: session) }
                        }
                    }
                }
                // By topic first, mixing channels, so it reads like a big library. Same as the phone.
                ForEach(feeds.videos.topics) { topic in
                    TVRow {
                        NavigationLink(value: topic) { TVChannelHeader(channel: topic, showsArrow: true) }
                            .buttonStyle(TVFocusStyle(corner: 50, scale: 1.04))
                            .padding(.horizontal, TV.side - 16)
                            .accessibilityLabel("\(topic.name), see all videos")
                    } content: {
                        ForEach(topic.videos.prefix(12)) { video in
                            TVPlayCard(item: video, isVideo: true) { router.playVideo(video, session: session) }
                        }
                    }
                }
                if !channels.isEmpty && !feeds.videos.topics.isEmpty {
                    TVRowHeader(symbol: "person.2.fill", title: "Channels", color: .grape)
                        .padding(.top, 10)
                }
                ForEach(channels) { channel in
                    TVRow {
                        NavigationLink(value: channel) { TVChannelHeader(channel: channel, showsArrow: true) }
                            .buttonStyle(TVFocusStyle(corner: 50, scale: 1.04))
                            .padding(.horizontal, TV.side - 16)
                            .accessibilityLabel("\(channel.name), see all videos")
                    } content: {
                        ForEach(channel.videos.prefix(12)) { video in
                            TVPlayCard(item: video, isVideo: true) { router.playVideo(video, session: session) }
                        }
                    }
                }
                if loaded && channels.isEmpty {
                    Text("No videos yet.")
                        .font(.kid(40, .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 120)
                }
            }
            .padding(.vertical, 30)
        }
        .tvShowsWhenReady(loaded)
        // A new store means learning time just started or ended, so this page loads again.
        .task(id: ObjectIdentifier(feeds)) { if !loaded { await feeds.videos.load(session) } }
        .onChange(of: router.refreshTick) { Task { await feeds.videos.load(session) } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, loaded { Task { await feeds.videos.load(session) } }
        }
    }
}

/// The channel's round picture and name.
struct TVChannelHeader: View {
    let channel: ChannelRow
    var showsArrow = false

    var body: some View {
        HStack(spacing: 18) {
            if let symbol = channel.symbol {
                // A topic row (Animals, Quick Ones...) has a symbol instead of a channel picture.
                Image(systemName: symbol)
                    .font(.system(size: 32, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: 70, height: 70)
                    .background(Circle().fill(Color.sunshine))
            } else {
                PlexPicture(path: channel.picture, width: 70, height: 70)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 3))
            }
            Text(channel.name)
                .font(.kid(40))
                .foregroundStyle(.white)
                .lineLimit(1)
            if showsArrow {
                Image(systemName: "chevron.right.circle.fill")
                    .font(.system(size: 36, weight: .heavy))
                    .foregroundStyle(Color.grape)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// Every video from one channel, as a wall.
struct TVChannelPage: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    let channel: ChannelRow

    var body: some View {
        ZStack {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    TVChannelHeader(channel: channel)
                        .padding(.horizontal, TV.side - 16)
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(TV.wide), spacing: 46, alignment: .top), count: 4), spacing: 50) {
                        ForEach(channel.videos) { video in
                            TVPlayCard(item: video, isVideo: true, title: video.title) {
                                router.playVideo(video, session: session)
                            }
                        }
                    }
                    .padding(.horizontal, TV.side)
                }
                .padding(.vertical, 40)
            }
        }
    }
}
