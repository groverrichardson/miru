import AVFoundation
import Combine
import MusicKit
import Observation
import os

/// What Apple's player says is on.
struct MusicNow: Equatable {
    var id: String?
    let title: String
    var artist = ""
    var artwork: Artwork?
    var duration: TimeInterval?
    var isExplicit = false
}

/// Apple's music player on a real device, a pretend one in tests.
@MainActor
protocol MusicEngine: AnyObject {
    var onChange: (() -> Void)? { get set }
    var isPlaying: Bool { get }
    var now: MusicNow? { get }
    var position: TimeInterval { get set }
    /// Gets one song ready without a sound, so a tap on it starts sooner.
    func prepare(_ song: LibrarySong) async
    /// Plays only this song. Comes back once it's playing.
    func start(_ song: LibrarySong) async throws
    /// Puts more songs after the ones already there.
    func add(_ songs: [LibrarySong]) async throws
    /// Takes out everything after the song that's on and puts these there.
    func replaceRest(_ songs: [LibrarySong]) async throws
    func resume() async throws
    func pause()
    /// Stops and empties the queue, so headphones or the lock screen have nothing to start again.
    func clear()
    func next() async throws
}

/// The one place on iPhone and iPad that starts songs: the big player and the docked bar both show
/// what's here. The tapped song starts alone and the rest of its list goes in behind it, because
/// handing Apple a whole playlist first makes a kid wait for the first note.
@Observable
@MainActor
final class MusicDeck {
    /// Tests put a pretend one here.
    static var shared = MusicDeck(engine: AppleMusicEngine())

    /// The song that's on, from the moment it's tapped. nil = no music, and the bar goes away.
    private(set) var song: LibrarySong?
    private(set) var isPlaying = false
    /// Tapped, and the first note isn't here yet.
    private(set) var isLoading = false
    /// The song wouldn't start. The big player and the bar say so for a few seconds.
    private(set) var cantPlay = false
    /// The big player is open.
    var showingPlayer = false

    private(set) var list: [LibrarySong] = []
    private(set) var index = 0

    @ObservationIgnored private let engine: MusicEngine
    /// Goes up with every tap, so a slow answer to an old one is ignored.
    @ObservationIgnored private var tap = 0
    @ObservationIgnored private var wantsSound = false
    @ObservationIgnored private var started = false
    /// The rest of the list is waiting in Apple's player.
    @ObservationIgnored private var restIsIn = false
    /// Up Next changed since it was last handed over.
    @ObservationIgnored private var restIsNew = false
    /// Only the song that's on is in Apple's player.
    @ObservationIgnored private var queueIsBare = true
    @ObservationIgnored private var handing: Task<Void, Never>?
    /// Skips on their way. Until they land, Apple's player still names the old song.
    @ObservationIgnored private var skips = 0
    @ObservationIgnored private let log = Logger(subsystem: Edition.id, category: "music")
    /// Pauses a podcast, which plays outside Apple's player. One thing plays at a time.
    @ObservationIgnored private let quietOthers: @MainActor () -> Void

    /// Gets playable copies of songs saved inside Miru.
    @ObservationIgnored private let fresh: @MainActor ([SavedSong]) async -> [LibrarySong]

    init(engine: MusicEngine, quietOthers: @escaping @MainActor () -> Void = { ListenPlayer.shared.pause() },
         fresh: @escaping @MainActor ([SavedSong]) async -> [LibrarySong] = { await AppleMusic.shared.songs(for: $0).map(LibrarySong.init(catalog:)) }) {
        self.engine = engine
        self.fresh = fresh
        self.quietOthers = quietOthers
        engine.onChange = { [weak self] in self?.follow() }
    }

    var hasNext: Bool { index + 1 < list.count }
    var duration: TimeInterval { song?.duration ?? 0 }
    func position() -> TimeInterval { started ? engine.position : 0 }

    // MARK: Starting songs

    /// Plays a list from one of its songs. Explicit songs never get in, whoever asks.
    func play(_ songs: [LibrarySong], startingAt first: LibrarySong? = nil, shuffled: Bool = false, open: Bool = true) {
        var clean = KidMusic.clean(songs)
        guard !clean.isEmpty else { return }
        // A tapped song that isn't allowed plays nothing, not some other song.
        if let first, !clean.contains(first) { return }
        if shuffled { clean.shuffle() }
        list = clean
        begin(at: shuffled ? 0 : first.flatMap { clean.firstIndex(of: $0) } ?? 0)
        if open { showingPlayer = true }
    }

    /// Songs saved inside Miru before it used Apple's own playlists. Apple has to be asked for fresh copies first,
    /// so the tapped one shows as loading meanwhile.
    func play(saved: [SavedSong], startingAt first: SavedSong? = nil, shuffled: Bool = false, open: Bool = true) async {
        guard !saved.isEmpty else { return }
        let order = shuffled ? saved.shuffled() : saved
        let wanted = shuffled ? order[0] : (first ?? order[0])
        tap += 1
        let mine = tap
        engine.pause()
        quietOthers()
        list = order.map(LibrarySong.init(saved:))
        index = order.firstIndex(of: wanted) ?? 0
        song = list[index]
        (isLoading, isPlaying, cantPlay, wantsSound, started, restIsIn) = (true, false, false, true, false, false)
        if open { showingPlayer = true }
        let found = KidMusic.clean(await fresh(order))
        guard mine == tap else { return }
        guard let at = found.firstIndex(where: { $0.id == wanted.id }) else { return failed(mine) }
        list = found
        begin(at: at)
    }

    /// Gets a page's first song ready while they look at it. Never touches anything that's on.
    func getReady(_ songs: [LibrarySong]) async {
        guard song == nil, !ListenPlayer.shared.isPlaying, !AVAudioSession.sharedInstance().isOtherAudioPlaying,
              let first = KidMusic.clean(songs).first else { return }
        await engine.prepare(first)
    }

    /// Moves to a song in the list. Saved ones that never got a fresh copy are asked for again.
    private func go(to spot: Int, open: Bool = true) {
        guard list.indices.contains(spot) else { return }
        guard let wanted = list[spot].saved else { return begin(at: spot) }
        let all = list.compactMap(\.saved)
        Task { await play(saved: all, startingAt: wanted, open: open) }
    }

    private func begin(at spot: Int) {
        tap += 1
        // Held on to here: the list can be put away before the task below gets its turn.
        let mine = tap, tapped = Date(), wanted = list[spot]
        quietOthers()
        index = spot
        song = wanted
        (isLoading, isPlaying, cantPlay, wantsSound, started, restIsIn) = (true, false, false, true, false, false)
        Task {
            do {
                try await engine.start(wanted)
            } catch {
                return failed(mine)
            }
            guard mine == tap else {
                // Paused, or a podcast or video started, while it was on its way.
                if song == nil { engine.clear() } else if !wantsSound { engine.pause() }
                return
            }
            log.notice("first note after \(Date().timeIntervalSince(tapped), format: .fixed(precision: 2)) s, \(self.upNext.count) more behind it")
            started = true
            isLoading = false
            isPlaying = true
            queueIsBare = true
            handOver()
        }
    }

    /// Hands Apple's player what comes after this song. One at a time, always the newest order: a kid can move
    /// several songs before the first move has landed, and overlapping answers would leave songs in twice.
    private func handOver() {
        restIsIn = false
        restIsNew = true
        guard handing == nil else { return }
        handing = Task {
            while restIsNew, started {
                restIsNew = false
                let mine = tap, spot = index, rest = upNext
                // Apple's player sometimes turns this down in the first moments of a song.
                for wait in [0, 1, 3] {
                    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                    guard mine == tap, !restIsNew else { break }
                    do {
                        if queueIsBare { if !rest.isEmpty { try await engine.add(rest) } } else { try await engine.replaceRest(rest) }
                        guard mine == tap else { break }
                        queueIsBare = false
                        // The song ended meanwhile, so what went in no longer fits.
                        if spot != index { restIsNew = true } else if !restIsNew { restIsIn = true }
                        break
                    } catch {
                        log.error("handing over \(rest.count) songs: \(error.localizedDescription)")
                    }
                }
            }
            handing = nil
        }
    }

    private func failed(_ mine: Int) {
        guard mine == tap else { return }
        (isLoading, isPlaying, wantsSound, started) = (false, false, false, false)
        cantPlay = true
        Task {
            try? await Task.sleep(for: .seconds(6))
            if mine == tap { cantPlay = false }
        }
    }

    // MARK: Up Next

    /// What plays after this one, in order.
    var upNext: [LibrarySong] { index + 1 < list.count ? Array(list[(index + 1)...]) : [] }
    func isQueued(_ wanted: LibrarySong) -> Bool { upNext.contains { Self.same($0, wanted) } }
    /// Waiting, or the one that's on.
    func contains(_ wanted: LibrarySong) -> Bool { isQueued(wanted) || song.map { Self.same($0, wanted) } == true }

    /// Takes away the song that's on. The next one moves up, and plays if this one was playing.
    func removeCurrent() {
        guard song != nil else { return }
        guard hasNext else { return putAway() }
        let going = isPlaying || isLoading
        list.remove(at: index)
        if going { return go(to: index, open: false) }
        tap += 1
        (isLoading, isPlaying, cantPlay, wantsSound, started, restIsIn) = (false, false, false, false, false, false)
        song = list[index]
        engine.clear()
    }

    /// The same song has another id in each list it's in.
    private static func same(_ a: LibrarySong, _ b: LibrarySong) -> Bool { a.id == b.id || (a.title == b.title && a.artist == b.artist) }

    func addLast(_ songs: [LibrarySong]) { Task { await put(songs, first: false) } }
    func addNext(_ songs: [LibrarySong]) { Task { await put(songs, first: true) } }

    /// Songs kept inside Miru need a fresh copy from Apple before they can wait in line.
    func put(_ songs: [LibrarySong], first: Bool) async {
        var ready = KidMusic.clean(songs)
        let saved = ready.compactMap(\.saved)
        if !saved.isEmpty { ready = KidMusic.clean(await fresh(saved)) }
        guard !ready.isEmpty else { return }
        guard song != nil else {
            // Nothing is on. They wait in the bar until play.
            list = ready
            index = 0
            song = ready[0]
            (isLoading, isPlaying, cantPlay, wantsSound, started, restIsIn) = (false, false, false, false, false, false)
            return
        }
        let rest = upNext
        change(first ? ready + rest.filter { old in !ready.contains { Self.same($0, old) } }
                     : rest + ready.filter { new in !rest.contains { Self.same($0, new) } })
    }

    /// Offsets count from the first one in Up Next.
    func removeUpNext(at offsets: IndexSet) {
        var rest = upNext
        rest.remove(atOffsets: offsets)
        change(rest)
    }

    func moveUpNext(from source: IndexSet, to destination: Int) {
        var rest = upNext
        rest.move(fromOffsets: source, toOffset: destination)
        change(rest)
    }

    func playUpNext(_ wanted: LibrarySong) { if let at = upNext.firstIndex(where: { $0.id == wanted.id }) { go(to: index + 1 + at) } }

    private func change(_ rest: [LibrarySong]) {
        guard !list.isEmpty else { return }
        list = Array(list[...index]) + rest
        // Not playing yet: the list goes in behind the first note, as always.
        if started { handOver() }
    }

    // MARK: Controls

    func togglePlay() {
        if isPlaying || isLoading { return pause() }
        guard song != nil else { return }
        // It never started, so this is another try.
        guard started else { return go(to: index) }
        quietOthers()
        wantsSound = true
        isPlaying = true
        let mine = tap
        Task { do { try await engine.resume() } catch { failed(mine) } }
    }

    func pause() {
        wantsSound = false
        if isLoading {
            tap += 1
            isLoading = false
        }
        isPlaying = false
        engine.pause()
    }

    func next() {
        guard hasNext else { return }
        guard started, restIsIn else { return go(to: index + 1) }
        // Shown right away. Apple's player says the same a moment later.
        index += 1
        song = list[index]
        cantPlay = false
        let mine = tap, spot = index
        skips += 1
        Task {
            do { try await engine.next() } catch { if mine == tap { begin(at: spot) } }
            skips -= 1
            follow()
        }
    }

    /// Back to the start of the song, or to the one before when it only just began.
    func previous() {
        if index > 0, position() < 4 { go(to: index - 1) } else { seek(to: 0) }
    }

    func seek(to seconds: TimeInterval) {
        guard started else { return }
        engine.position = max(0, min(seconds, max(0, duration - 1)))
    }

    /// Something else took over, like a podcast, or the kid left their profile.
    func putAway() {
        tap += 1
        engine.clear()
        (isLoading, isPlaying, cantPlay, wantsSound, started, restIsIn) = (false, false, false, false, false, false)
        song = nil
        list = []
        index = 0
        showingPlayer = false
    }

    // MARK: Following Apple's player

    /// Songs also change by themselves, from the lock screen, or from headphones.
    private func follow() {
        // Headphones started a song that was only being kept ready. Nothing plays without the bar.
        if song == nil, engine.isPlaying { return engine.clear() }
        guard started, !isLoading, skips == 0, song != nil else { return }
        isPlaying = engine.isPlaying
        guard let now = engine.now else {
            // It ran out before the new order got in.
            if !isPlaying, wantsSound, !restIsIn, hasNext { begin(at: index + 1) }
            return
        }
        if now.isExplicit {
            // Off first: stopping it is a change too, and would land right back here.
            started = false
            isPlaying = false
            engine.clear()
            if hasNext { begin(at: index + 1) }
            return
        }
        // The song ended while Apple's player still had an older order: play what Up Next says.
        if !restIsIn, hasNext, !Self.names(now, list[index]), !Self.names(now, list[index + 1]) { return begin(at: index + 1) }
        if let spot = Self.spot(of: now, in: list, from: index) {
            index = spot
            song = list[spot]
        } else {
            song = LibrarySong(id: now.id ?? now.title, title: now.title, artist: now.artist, artwork: now.artwork, duration: now.duration)
        }
    }

    private static func names(_ now: MusicNow, _ song: LibrarySong) -> Bool { now.id == song.id || now.title == song.title }

    /// Where a song is in the list. It looks forward first, since the same song can be in twice.
    static func spot(of now: MusicNow, in list: [LibrarySong], from index: Int) -> Int? {
        let order = Array(list.indices.dropFirst(index)) + list.indices.prefix(index).reversed()
        return order.first { now.id != nil && list[$0].id == now.id && list[$0].title == now.title }
            ?? order.first { list[$0].title == now.title }
    }
}

/// Apple Music's own player, kept to this app.
@MainActor
final class AppleMusicEngine: MusicEngine {
    var onChange: (() -> Void)?
    private var player: ApplicationMusicPlayer { .shared }
    private var watching: Set<AnyCancellable> = []
    private var ready: String?

    /// Both only say "about to change", so it looks a moment later.
    private func watch() {
        watching = []
        let tell: (Any) -> Void = { [weak self] _ in
            Task { @MainActor in
                self?.onChange?()
                try? await Task.sleep(for: .milliseconds(300))
                self?.onChange?()
            }
        }
        player.state.objectWillChange.sink(receiveValue: tell).store(in: &watching)
        player.queue.objectWillChange.sink(receiveValue: tell).store(in: &watching)
    }

    var isPlaying: Bool { player.state.playbackStatus == .playing }

    var now: MusicNow? {
        guard let entry = player.queue.currentEntry else { return nil }
        var now = MusicNow(title: entry.title, artist: entry.subtitle ?? "", artwork: entry.artwork)
        if case .song(let song)? = entry.item {
            now.id = song.id.rawValue
            now.duration = song.duration
            now.isExplicit = song.contentRating == .explicit
        }
        return now
    }

    var position: TimeInterval {
        get { player.playbackTime }
        set { player.playbackTime = newValue }
    }

    private func load(_ song: LibrarySong) -> Bool {
        switch song.playable {
        case .song(let it): player.queue = ApplicationMusicPlayer.Queue(for: [it])
        case .entry(let it): player.queue = ApplicationMusicPlayer.Queue(for: [it])
        case .saved, .pretend: return false
        }
        player.state.shuffleMode = .off
        watch()
        return true
    }

    func prepare(_ song: LibrarySong) async {
        guard ready != song.id, load(song) else { return }
        ready = song.id
        do { try await player.prepareToPlay() } catch { if ready == song.id { ready = nil } }
    }

    func start(_ song: LibrarySong) async throws {
        let waiting = ready == song.id
        ready = nil
        if !waiting, !load(song) { throw MusicDeckError.nothingToPlay }
        try await player.play()
    }

    func add(_ songs: [LibrarySong]) async throws {
        let queue = player.queue
        // Apple takes one kind at a time. Up Next can mix them, so each stretch goes in by itself, in order.
        var plain: [Song] = [], entries: [Playlist.Entry] = []
        func flush() async throws {
            if !plain.isEmpty { try await queue.insert(plain, position: .tail) }
            if !entries.isEmpty { try await queue.insert(entries, position: .tail) }
            (plain, entries) = ([], [])
        }
        for song in songs {
            switch song.playable {
            case .song(let it):
                if !entries.isEmpty { try await flush() }
                plain.append(it)
            case .entry(let it):
                if !plain.isEmpty { try await flush() }
                entries.append(it)
            case .saved, .pretend: break
            }
        }
        try await flush()
    }

    func replaceRest(_ songs: [LibrarySong]) async throws {
        let queue = player.queue
        if let on = queue.currentEntry, let at = queue.entries.firstIndex(where: { $0.id == on.id }) {
            let after = queue.entries.index(after: at)
            if after < queue.entries.endIndex { queue.entries.removeSubrange(after...) }
        }
        try await add(songs)
    }

    func resume() async throws { try await player.play() }
    func pause() { if player.state.playbackStatus != .paused, player.state.playbackStatus != .stopped { player.pause() } }
    func clear() {
        ready = nil
        watching = []
        guard player.queue.currentEntry != nil || player.state.playbackStatus != .stopped else { return }
        player.stop()
        player.queue = []
    }
    func next() async throws { try await player.skipToNextEntry() }
}

enum MusicDeckError: Error { case nothingToPlay }
