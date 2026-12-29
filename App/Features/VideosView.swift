import SwiftUI

/// Short videos, for a library that has them.
struct VideosView: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    @Environment(FeedStore.self) private var feeds
    private var channels: [ChannelRow] { feeds.videos.channels }
    private var loaded: Bool { feeds.videos.loaded }
    @Environment(\.scenePhase) private var scenePhase
    /// YouTube collections, in a row at the top.
    var collections: [PlexItem] = []

    /// Videos a kid is partway through, most recently watched first.
    private var keepWatching: [PlexItem] {
        channels.flatMap(\.videos)
            .filter { $0.progress != nil }
            .sorted { ($0.lastViewedAt ?? 0) > ($1.lastViewedAt ?? 0) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: metrics.roomy ? 34 : 26) {
                CollectionsRow(collections: collections)
                if !keepWatching.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        RowHeader(symbol: "play.fill", title: "Keep Watching", color: .sunshine)
                        videoRow(keepWatching, channelVideos: nil)
                    }
                }
                // By topic first, mixing channels, so it reads like a big library.
                ForEach(feeds.videos.topics) { topic in
                    VStack(alignment: .leading, spacing: 14) {
                        NavigationLink(value: topic) { ChannelHeader(channel: topic, showsArrow: true) }
                            .buttonStyle(BouncyButtonStyle())
                        videoRow(Array(topic.videos.prefix(12)), channelVideos: topic.videos)
                    }
                }
                if !channels.isEmpty && !feeds.videos.topics.isEmpty {
                    RowHeader(symbol: "person.2.fill", title: "Channels", color: .grape)
                        .padding(.top, 6)
                }
                ForEach(channels) { channel in
                    VStack(alignment: .leading, spacing: 14) {
                        NavigationLink(value: channel) { ChannelHeader(channel: channel, showsArrow: true) }
                            .buttonStyle(BouncyButtonStyle())
                        videoRow(Array(channel.videos.prefix(12)), channelVideos: channel.videos)
                    }
                }
                if !loaded {
                    MiruLoading().frame(height: 1)
                } else if channels.isEmpty {
                    Text("No videos yet.")
                        .font(.kid(22, .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 130)
        }
        .showsWhenReady(loaded, kid: true)
        // A new store means learning time just started or ended, so this page loads again.
        .task(id: ObjectIdentifier(feeds)) { if !loaded { await load() } }
        .onChange(of: router.refreshTick) { Task { await load() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, loaded { Task { await load() } }
        }
        .refreshable { await load() }
    }

    private func videoRow(_ videos: [PlexItem], channelVideos: [PlexItem]?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                ForEach(videos) { video in
                    Button {
                        router.playVideo(video, session: session)
                    } label: {
                        WideCard(item: video, isVideo: true)
                    }
                    .buttonStyle(BouncyButtonStyle())
                    .parentWatchMenu(video)
                }
            }
            .padding(.horizontal, metrics.sidePadding)
            .padding(.bottom, 8)
        }
    }

    private func load() async {
        await feeds.videos.load(session)
    }
}

/// The channel's round picture and name.
struct ChannelHeader: View {
    @Environment(\.kidMetrics) private var metrics
    let channel: ChannelRow
    var showsArrow = false

    var body: some View {
        let size = metrics.headerSize * 1.9
        HStack(spacing: 12) {
            if let symbol = channel.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.45, weight: .heavy))
                    .foregroundStyle(Color.ink)
                    .frame(width: size, height: size)
                    .background(Circle().fill(Color.sunshine))
            } else {
                PlexPicture(path: channel.picture, width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(.white.opacity(0.7), lineWidth: 2))
            }
            Text(channel.name)
                .font(.kid(metrics.headerSize))
                .foregroundStyle(.white)
                .lineLimit(1)
            if showsArrow {
                Image(systemName: "chevron.right.circle.fill")
                    .font(.system(size: metrics.headerSize * 0.9, weight: .heavy))
                    .foregroundStyle(Color.grape)
            }
        }
        .padding(.horizontal, metrics.sidePadding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(showsArrow ? "\(channel.name), see all videos" : channel.name)
        .accessibilityAddTraits(showsArrow ? .isButton : .isHeader)
    }
}

/// Every video from one channel, as a wall.
struct ChannelPage: View {
    @Environment(Session.self) private var session
    @Environment(Router.self) private var router
    @Environment(\.kidMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss
    let channel: ChannelRow

    var body: some View {
        ZStack {
            SkyBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 4) {
                        Button { dismiss() } label: {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 26, weight: .heavy))
                                .foregroundStyle(Color.ink)
                                .frame(width: metrics.navButton, height: metrics.navButton)
                                .background(Circle().fill(.white))
                        }
                        .buttonStyle(BouncyButtonStyle())
                        .padding(.leading, metrics.sidePadding)
                        .accessibilityLabel("Back")
                        ChannelHeader(channel: channel)
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: metrics.wideWidth * 0.8), spacing: metrics.rowSpacing)],
                        alignment: .leading,
                        spacing: 22
                    ) {
                        ForEach(channel.videos) { video in
                            Button {
                                router.playVideo(video, session: session)
                            } label: {
                                ChannelVideoTile(video: video)
                            }
                            .buttonStyle(BouncyButtonStyle())
                            .parentWatchMenu(video)
                        }
                    }
                    .padding(.horizontal, metrics.sidePadding)
                }
                .padding(.top, 10)
                .padding(.bottom, 60)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct ChannelVideoTile: View {
    let video: PlexItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                PlexPicture(path: video.thumb, width: proxy.size.width, height: proxy.size.width * 9 / 16)
                    .overlay(alignment: .bottom) {
                        if let progress = video.progress { ProgressStripe(progress: progress).padding(8) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if video.isWatched {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white, Color.mint)
                                .padding(8)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            Text(video.title)
                .font(.kid(15, .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Play \(video.title)")
    }
}
