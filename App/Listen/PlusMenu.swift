import MusicKit
import SwiftUI

/// What a plus button is for: one or more episodes, or one or more songs.
enum PlusThing {
    case episodes([PodcastEpisode])
    case songs([LibrarySong])
}

/// The plus, the same next to every episode and song, and on whole shows and playlists. For grown-ups it opens one
/// small menu: Up Next, Play next, their playlists and a new one. A check means it's in Up Next.
/// For kids, who can't read yet, one tap puts it at the end of the queue and that's all.
struct PlusButton: View {
    let thing: PlusThing
    let name: String
    var size: CGFloat = 48
    /// Shows that could be looked up from here say so in the menu.
    var showsShow = true
    /// A whole show or playlist. Kids get no plus on those, one tap would fill the queue with a hundred stories.
    var whole = false
    @Environment(Session.self) private var session: Session?
    @Environment(\.kidMetrics) private var metrics
    @State private var open = false
    /// Songs saved inside Miru need a fresh copy from Apple first. The check shows right away.
    @State private var coming = false
    @State private var frame = CGRect.zero

    private var isKid: Bool { session?.isKid ?? false }

    private var queued: Bool {
        switch thing {
        // For a kid the one that's on is in the queue too, it's the first cover.
        case .episodes(let all): return all.count == 1 && (isKid ? ListenPlayer.shared.contains(all[0]) : ListenPlayer.shared.isQueued(all[0]))
        case .songs(let all): return all.count == 1 && (coming || (isKid ? MusicDeck.shared.contains(all[0]) : MusicDeck.shared.isQueued(all[0])))
        }
    }

    var body: some View {
        if !(isKid && whole) {
            let shown = isKid ? (metrics.roomy ? 56 : 48) : size
            Button { tapped() } label: {
                Image(systemName: queued ? "checkmark" : "plus")
                    .font(.system(size: shown * 0.42, weight: .black)).foregroundStyle(Color.ink)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: shown, height: shown).background(Circle().fill(queued ? Color.mint : Color.bubblegum))
                    .keyframeAnimator(initialValue: 1.0, trigger: queued) { view, scale in view.scaleEffect(scale) } keyframes: { _ in
                        SpringKeyframe(1.25, duration: 0.14)
                        SpringKeyframe(1.0, duration: 0.3)
                    }
            }
            .buttonStyle(BouncyButtonStyle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .accessibilityLabel(queued ? (isKid ? "\(name) is in the queue" : "\(name) is in Up Next. More") : "Add \(name)")
            .sheet(isPresented: $open) { PlusMenu(thing: thing, name: name, showsShow: showsShow) }
        }
    }

    enum Tap { case menu, add, hop }

    /// What one tap does. A kid's second tap never takes it back out, so nothing goes by accident.
    static func tap(isKid: Bool, queued: Bool) -> Tap { isKid ? (queued ? .hop : .add) : .menu }

    private func tapped() {
        switch Self.tap(isKid: isKid, queued: queued) {
        case .menu: open = true
        case .hop: QueueSpot.shared.hop()
        case .add: add()
        }
    }

    /// Puts it at the end of the queue, and sends its cover flying there.
    private func add() {
        switch thing {
        case .episodes(let all):
            let player = ListenPlayer.shared
            let count = player.upNext.count + (player.current == nil ? 0 : 1)
            QueueSpot.shared.fly(CoverArt(url: all.first?.artwork, size: 100), from: frame, after: count,
                                 roomy: metrics.roomy, padding: metrics.sidePadding)
            player.add(all)
        case .songs(let all):
            let deck = MusicDeck.shared
            let count = deck.upNext.count + (deck.song == nil ? 0 : 1)
            QueueSpot.shared.fly(LibraryArt(artwork: all.first?.artwork, url: all.first?.artworkURL, size: 100, name: all.first?.title ?? ""),
                                 from: frame, after: count, roomy: metrics.roomy, padding: metrics.sidePadding)
            coming = true
            Task {
                await deck.put(all, first: false)
                coming = false
            }
        }
    }
}

private struct PlusMenu: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Session.self) private var session
    let thing: PlusThing
    let name: String
    let showsShow: Bool
    @State private var newName = ""
    @State private var working = false
    @State private var added: Set<String> = []
    @State private var problem: String?
    /// Playlists that belong to Apple or a friend. Nobody can add to those.
    @State private var closed: Set<String> = []
    private var store: HubStore { .shared }
    private var player: ListenPlayer { .shared }
    private var deck: MusicDeck { .shared }
    private var music: KidMusic { .shared }
    private var kid: String { session.user.uuid }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    line("Up Next", "list.bullet", Color.grape, checked: queued) { queued ? takeOut() : addLast(); dismiss() }
                    line("Play next", "text.line.first.and.arrowtriangle.forward", Color.skyBlue) { addNext(); dismiss() }
                }
                Section("My playlists") {
                    playlists
                    HStack(spacing: 12) {
                        SpokenField(hint: "New playlist. Say a name", text: $newName)
                        Button(action: make) { Image(systemName: "plus.circle.fill").font(.system(size: 46)).foregroundStyle(Color.mint) }
                            .buttonStyle(.borderless).disabled(working)
                            .accessibilityLabel("Make the playlist")
                    }
                    if let problem { Text(problem).font(.kid(17, .bold)).foregroundStyle(Color.coral) }
                }
                if showsShow, case .episodes(let all) = thing, all.count == 1 {
                    Section { line("See the whole show", "square.grid.2x2.fill", Color.sunshine) { dismiss(); player.open(showOf: all[0]) } }
                }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
        .task { if case .songs = thing { closed = await MusicShelf.closed() } }
    }

    @ViewBuilder private var playlists: some View {
        switch thing {
        case .episodes(let all):
            ForEach(store.storyLists(for: kid)) { list in
                let have = Set(list.episodes.map(\.id)), has = all.allSatisfy { have.contains($0.id) }
                row(list.name, checked: has) { StoryCover(list: list, size: 60) } action: {
                    if all.count == 1 { store.toggle(all[0], inStoryList: list.id, kid: kid) } else if !has { store.add(all, toStoryList: list.id, kid: kid) }
                }
            }
        case .songs(let all):
            ForEach(music.playlists.filter { !closed.contains($0.name) }) { list in
                row(list.name, checked: added.contains(list.id)) { LibraryPlaylistArt(playlist: list, music: music, size: 60) } action: {
                    guard !added.contains(list.id) else { return }
                    run("Can't add to that one. Try another, or make a new one.") { try await MusicShelf.add(all, to: list.id); added.insert(list.id) }
                }
            }
        }
    }

    private func line(_ title: String, _ symbol: String, _ color: Color, checked: Bool = false, action: @escaping () -> Void) -> some View {
        row(title, checked: checked) {
            Image(systemName: symbol).font(.system(size: 26, weight: .heavy)).foregroundStyle(Color.ink)
                .frame(width: 60, height: 60).background(RoundedRectangle(cornerRadius: 14).fill(color))
        } action: { action() }
    }

    private func row<Picture: View>(_ title: String, checked: Bool, @ViewBuilder picture: () -> Picture, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                picture()
                Text(title).font(.kid(23)).foregroundStyle(.white).lineLimit(1)
                Spacer()
                if checked { Image(systemName: "checkmark.circle.fill").font(.system(size: 32, weight: .bold)).foregroundStyle(Color.mint) }
            }
            .frame(minHeight: 68)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(working)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    // MARK: Doing it

    private var queued: Bool {
        switch thing {
        case .episodes(let all): return all.count == 1 && player.isQueued(all[0])
        case .songs(let all): return all.count == 1 && deck.isQueued(all[0])
        }
    }

    private func addLast() {
        switch thing {
        case .episodes(let all): player.add(all)
        case .songs(let all): deck.addLast(all)
        }
    }

    private func addNext() {
        switch thing {
        case .episodes(let all): player.addNext(all)
        case .songs(let all): deck.addNext(all)
        }
    }

    private func takeOut() {
        switch thing {
        case .episodes(let all): if let at = player.upNext.firstIndex(where: { $0.id == all.first?.id }) { player.removeUpNext(at: [at]) }
        case .songs(let all): if let at = deck.upNext.firstIndex(where: { $0.id == all.first?.id }) { deck.removeUpNext(at: [at]) }
        }
    }

    private func make() {
        switch thing {
        case .episodes(let all):
            let list = store.makeStoryList(named: newName, with: nil, kid: kid)
            store.add(all, toStoryList: list.id, kid: kid)
            dismiss()
        case .songs(let all):
            let wanted = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            run("That didn't work. Try again in a moment.") {
                try await MusicShelf.make(named: wanted.isEmpty ? PlaylistEditor.freshName(taken: music.playlists.map(\.name)) : wanted, with: all)
                dismiss()
            }
        }
    }

    private func run(_ trouble: String, _ work: @escaping @MainActor () async throws -> Void) {
        working = true
        problem = nil
        Task {
            do { try await work(); await music.refresh() } catch { problem = trouble }
            working = false
        }
    }
}

/// Changes the kid's own Apple Music playlists, the same ones as in the Music app.
@MainActor
enum MusicShelf {
    enum Trouble: Error { case notThere }

    static func add(_ songs: [LibrarySong], to id: String) async throws {
        var request = MusicLibraryRequest<Playlist>()
        request.filter(matching: \.id, equalTo: MusicItemID(id))
        guard let playlist = try await request.response().items.first else { throw Trouble.notThere }
        var went = 0
        for song in KidMusic.clean(songs) {
            do {
                switch song.playable {
                case .song(let it): try await MusicLibrary.shared.add(it, to: playlist)
                case .entry(let it): try await MusicLibrary.shared.add(it, to: playlist)
                case .saved(let saved):
                    guard let it = await AppleMusic.shared.songs(for: [saved]).first else { continue }
                    try await MusicLibrary.shared.add(it, to: playlist)
                case .pretend: continue
                }
                went += 1
            } catch MusicLibrary.Error.itemAlreadyAdded {
                went += 1
            }
        }
        if went == 0 { throw Trouble.notThere }
    }

    static func make(named name: String, with songs: [LibrarySong]) async throws {
        var plain: [Song] = [], entries: [Playlist.Entry] = []
        for song in KidMusic.clean(songs) {
            switch song.playable {
            case .song(let it): plain.append(it)
            case .entry(let it): entries.append(it)
            case .saved(let saved): plain += await AppleMusic.shared.songs(for: [saved])
            case .pretend: break
            }
        }
        // A page's songs are all one kind or all the other.
        if !entries.isEmpty {
            try await MusicLibrary.shared.createPlaylist(name: name, items: entries)
        } else if !plain.isEmpty {
            try await MusicLibrary.shared.createPlaylist(name: name, items: plain)
        } else { throw Trouble.notThere }
    }

    /// Names of playlists nobody here can change. Apple only tells this online, and by name: its number for a
    /// playlist there isn't the one on the iPad. No answer means none, and then adding says so itself.
    static func closed() async -> Set<String> {
        struct Page: Decodable {
            struct Item: Decodable { struct About: Decodable { let name: String?; let canEdit: Bool? }; let attributes: About? }
            let data: [Item]
            let next: String?
        }
        var path: String? = "/v1/me/library/playlists?limit=100", closed = Set<String>(), open = Set<String>()
        for _ in 0..<5 {
            guard let here = path, let url = URL(string: "https://api.music.apple.com" + here),
                  let answer = try? await MusicDataRequest(urlRequest: URLRequest(url: url)).response(),
                  let page = try? JSONDecoder().decode(Page.self, from: answer.data) else { break }
            for about in page.data.compactMap(\.attributes) {
                guard let name = about.name else { continue }
                if about.canEdit == false { closed.insert(name) } else { open.insert(name) }
            }
            path = page.next
        }
        return closed.subtracting(open)
    }
}

/// A line in Up Next, for podcasts and songs: tap to play it, the grip on the right moves it right away,
/// the minus takes it out.
struct UpNextLine<Picture: View>: View {
    let title: String
    let from: String
    var onFrom: (() -> Void)?
    let play: () -> Void
    let remove: () -> Void
    @ViewBuilder let picture: Picture

    var body: some View {
        HStack(spacing: 14) {
            Button(action: play) { picture }.buttonStyle(.plain).accessibilityLabel("Play \(title)")
            VStack(alignment: .leading, spacing: 2) {
                Button(action: play) {
                    Text(title).font(.kid(19)).foregroundStyle(.white.opacity(0.92)).lineLimit(3).multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                if let onFrom {
                    Button(action: onFrom) {
                        Label(from, systemImage: "chevron.right").labelStyle(TrailingIcon())
                            .font(.kid(15, .bold)).foregroundStyle(Color.skyBlue.opacity(0.9)).lineLimit(1).frame(minHeight: 30)
                    }
                    .buttonStyle(.plain).accessibilityLabel("See all of \(from)")
                } else {
                    Text(from).font(.kid(15, .bold)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
            }
            Button(action: remove) {
                Image(systemName: "minus.circle.fill").font(.system(size: 28, weight: .bold)).foregroundStyle(Color.coral.opacity(0.9))
                    .frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Take \(title) out")
        }
        .frame(minHeight: 76)
        // The system's grip is nearly black on black. This one sits right on it and lets the finger through.
        .overlay(alignment: .trailing) {
            Image(systemName: "line.3.horizontal").font(.system(size: 24, weight: .heavy)).foregroundStyle(.white.opacity(0.75))
                .offset(x: 37).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.title; configuration.icon.imageScale(.small) }
    }
}

/// "Up Next" with how many, stuck to the top once the player has scrolled away.
struct UpNextTitle: View {
    let count: Int
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "list.bullet").font(.system(size: 22, weight: .heavy)).foregroundStyle(Color.sunshine)
            Text("Up Next").font(.kid(28)).foregroundStyle(.white)
            Spacer()
            if count > 0 { Text("\(count)").font(.kid(20, .bold)).monospacedDigit().foregroundStyle(.white.opacity(0.6)) }
        }
        .textCase(nil)
        .padding(.horizontal, 24).frame(height: 64).frame(maxWidth: .infinity)
        .background(Color(red: 0.03, green: 0.03, blue: 0.09))
        .listRowInsets(EdgeInsets())
    }
}
