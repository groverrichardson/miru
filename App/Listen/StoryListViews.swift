import SwiftUI

/// The kid's story playlists at the top of the Podcasts side, big enough to find half asleep.
/// Kids get only the ones they have, and none of the row when there are none: the big plus for a new one
/// looked like the queue's plus, and they can't read. `StoryListRow(.new)` goes last.
struct StoryListRow: View {
    enum Part { case all, mine, new }
    var part = Part.all
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    @State private var making = false

    var body: some View {
        let lists = part == .new ? [] : HubStore.shared.storyLists(for: session.user.uuid)
        if part != .mine || !lists.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                if part != .new { RowHeader(symbol: "moon.stars.fill", title: "My Story Playlists", color: .bubblegum) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: metrics.rowSpacing) {
                        ForEach(lists) { list in
                            NavigationLink(value: list) { StoryListTile(list: list) }.buttonStyle(BouncyButtonStyle())
                        }
                        if part != .mine { newTile }
                    }
                    .padding(.horizontal, metrics.sidePadding)
                }
            }
            .sheet(isPresented: $making) { StoryListPicker(episode: nil, kid: session.user.uuid) }
        }
    }

    private var newTile: some View {
        Button { making = true } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: "plus").font(.system(size: 54, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: metrics.posterWidth, height: metrics.posterWidth)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.15)))
                Text("New playlist").font(.kid(metrics.roomy ? 18 : 15)).foregroundStyle(.white)
            }
        }
        .buttonStyle(BouncyButtonStyle())
    }
}

private struct StoryListTile: View {
    @Environment(\.kidMetrics) private var metrics
    let list: StoryList

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StoryCover(list: list, size: metrics.posterWidth)
            Text(list.name).font(.kid(metrics.roomy ? 18 : 15)).foregroundStyle(.white).lineLimit(1)
                .frame(width: metrics.posterWidth, alignment: .leading)
            Text(StoryWords.count(list)).font(.kid(13, .bold)).foregroundStyle(.white.opacity(0.65))
        }
    }
}

private enum StoryWords {
    static func count(_ list: StoryList) -> String { list.episodes.count == 1 ? "1 story" : "\(list.episodes.count) stories" }
}

/// Up to four of its shows' pictures.
struct StoryCover: View {
    let list: StoryList
    let size: CGFloat

    private var pictures: [String] {
        var seen = Set<String>()
        return list.episodes.filter { seen.insert($0.showID).inserted }.prefix(4).compactMap(\.artwork)
    }

    var body: some View {
        let pictures = pictures
        Group {
            if pictures.count == 4 {
                VStack(spacing: 0) {
                    ForEach([0, 2], id: \.self) { row in
                        HStack(spacing: 0) { ForEach(row..<(row + 2), id: \.self) { CoverArt(url: pictures[$0], size: size / 2, corner: 0) } }
                    }
                }
            } else if let first = pictures.first {
                CoverArt(url: first, size: size, corner: 0)
            } else {
                Image(systemName: "moon.stars.fill").font(.system(size: size * 0.35, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: size, height: size).background(Color.grape.opacity(0.55))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// One story playlist: a big play button, then every story. Tap one to start there, hold and drag to move it,
/// swipe to take it out.
struct StoryListPage: View {
    @Environment(Session.self) private var session
    @Environment(\.kidMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss
    let listID: String
    @State private var deleting = false
    private var store: HubStore { .shared }
    private var player: ListenPlayer { .shared }
    private var kid: String { session.user.uuid }
    private var list: StoryList? { store.storyLists(for: kid).first { $0.id == listID } }

    var body: some View {
        ZStack(alignment: .topLeading) {
            SkyBackground()
            if let list {
                List {
                    header(list)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    ForEach(list.episodes) { episode in
                        row(episode, in: list)
                            .listRowBackground(Color.white.opacity(player.isCurrent(episode) ? 0.2 : 0.06))
                    }
                    .onMove { from, to in
                        guard let first = from.first else { return }
                        store.moveStory(list.episodes[first].id, before: to < list.episodes.count ? list.episodes[to].id : nil, inStoryList: listID, kid: kid)
                    }
                    .onDelete { offsets in
                        let gone = Set(offsets.map { list.episodes[$0].id })
                        store.changeStoryList(listID, kid: kid) { $0.episodes.removeAll { gone.contains($0.id) } }
                    }
                    if list.episodes.isEmpty && !session.isKid {
                        Text("No stories yet. Tap + on any episode to put it here.")
                            .font(.kid(20, .bold)).foregroundStyle(.white.opacity(0.85)).listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.top, 84, for: .scrollContent)
                .contentMargins(.bottom, 120, for: .scrollContent)
            }
            Button { dismiss() } label: {
                Image(systemName: "arrow.left").font(.system(size: 28, weight: .heavy)).foregroundStyle(Color.ink)
                    .frame(width: 64, height: 64).background(Circle().fill(.white))
            }
            .buttonStyle(BouncyButtonStyle())
            .padding(18)
            .accessibilityLabel("Back")
        }
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog("Take this playlist away?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Take it away", role: .destructive) {
                store.removeStoryList(listID, kid: kid)
                dismiss()
            }
            Button("Keep it", role: .cancel) {}
        }
    }

    private func play(_ list: StoryList, from episode: PodcastEpisode? = nil, mixed: Bool = false) {
        player.playList(mixed ? list.episodes.shuffled() : list.episodes, from: episode)
        player.showingPlayer = true
    }

    private func header(_ list: StoryList) -> some View {
        HStack(alignment: .center, spacing: 20) {
            StoryCover(list: list, size: metrics.roomy ? 170 : 110)
            VStack(alignment: .leading, spacing: 12) {
                Text(list.name).font(.kid(metrics.roomy ? 34 : 25)).foregroundStyle(.white).lineLimit(2)
                Text(StoryWords.count(list)).font(.kid(16, .bold)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 14) {
                    round("play.fill", "Play", Color.mint, 76) { play(list) }
                    round("shuffle", "Mix them up", Color.bubblegum, 60) { play(list, mixed: true) }
                    if !list.episodes.isEmpty { PlusButton(thing: .episodes(list.episodes), name: list.name, size: 60, whole: true) }
                    round("trash.fill", "Take this playlist away", Color.white.opacity(0.35), 48) { deleting = true }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func round(_ symbol: String, _ label: String, _ color: Color, _ size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.42, weight: .heavy)).foregroundStyle(Color.ink)
                .frame(width: size, height: size).background(Circle().fill(color))
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(label)
    }

    private func row(_ episode: PodcastEpisode, in list: StoryList) -> some View {
        HStack(spacing: 6) {
            words(episode, in: list)
            PlusButton(thing: .episodes([episode]), name: episode.title)
        }
    }

    private func words(_ episode: PodcastEpisode, in list: StoryList) -> some View {
        HStack(spacing: 14) {
            Button { play(list, from: episode) } label: { CoverArt(url: episode.artwork, size: 64, corner: 12) }.buttonStyle(.plain)
                .accessibilityLabel("Play \(episode.title)")
            VStack(alignment: .leading, spacing: 2) {
                Button { play(list, from: episode) } label: {
                    Text(episode.title).font(.kid(19)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                Button { player.open(showOf: episode) } label: {
                    Label(episode.showTitle, systemImage: "chevron.right").labelStyle(TrailingIcon())
                        .font(.kid(15, .bold)).foregroundStyle(Color.skyBlue).lineLimit(1).frame(minHeight: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("See all of \(episode.showTitle)")
            }
            if player.isCurrent(episode) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 20, weight: .heavy)).foregroundStyle(Color.sunshine).accessibilityHidden(true)
            }
        }
        .frame(minHeight: 76)
    }
}

/// Puts an episode in the kid's playlists, or starts a new one. No typing: they say a name, or skip it.
struct StoryListPicker: View {
    @Environment(\.dismiss) private var dismiss
    /// nil = just make an empty one.
    let episode: PodcastEpisode?
    let kid: String
    @State private var name = ""
    private var store: HubStore { .shared }

    var body: some View {
        NavigationStack {
            List {
                if let episode {
                    Section {
                        ForEach(store.storyLists(for: kid)) { list in
                            let has = list.episodes.contains { $0.id == episode.id }
                            Button { store.toggle(episode, inStoryList: list.id, kid: kid) } label: {
                                HStack(spacing: 14) {
                                    StoryCover(list: list, size: 56)
                                    Text(list.name).font(.kid(21)).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: has ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.system(size: 32, weight: .bold)).foregroundStyle(has ? Color.mint : .secondary)
                                }
                                .frame(minHeight: 60)
                            }
                            .accessibilityValue(has ? "In this playlist" : "")
                        }
                    } header: { Text("My Story Playlists") }
                }
                Section {
                    HStack(spacing: 10) {
                        SpokenField(hint: "Say a name for it", text: $name)
                        Button {
                            store.makeStoryList(named: name, with: episode, kid: kid)
                            dismiss()
                        } label: { Image(systemName: "plus.circle.fill").font(.system(size: 44)) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Make the playlist")
                    }
                } header: { Text("New playlist") }
            }
            .navigationTitle(episode?.title ?? "New playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}
