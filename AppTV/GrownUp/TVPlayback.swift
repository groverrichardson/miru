import AVFoundation
import Observation
import SwiftUI

/// Everything the grown-up TV player does that isn't drawing: what to play, where to start,
/// which audio and subtitles, captions, volume leveling, next episode and watch history.
/// The same rules as the phone's grown-up player, without downloads or touch gestures.
@Observable
@MainActor
final class TVPlayback {
    let session: Session
    private(set) var item: PlexItem?
    private(set) var details: PlexTitleDetails?
    private(set) var upNext: [PlexItem] = []
    private(set) var engine: PlayerEngine?
    private(set) var engineID = UUID()
    /// The controls show when the player first opens. After that only the remote brings them up,
    /// not the next episode starting on its own.
    var controlsShownOnce = false
    private(set) var cantPlay = false
    /// The files next to the video, and Miru's own lines when it made or moved some.
    var externals: [ExternalSubtitle] { files + (tuned.file.map { [$0] } ?? []) }
    private var files: [ExternalSubtitle] = []
    private(set) var chosenExternal: ExternalSubtitle?
    private(set) var cues: [SubtitleCue] = []
    var fetchingCaptions: Bool { fetchingFor != nil && fetchingFor == item?.ratingKey }
    private var fetchingFor: String?
    /// Goes up with every pick, Off included. Captions found online show only if nothing was picked since.
    private var captionPicks = 0
    private var picksWhenAsked = 0
    /// Something about captions that didn't work, shown in the menu until the next pick.
    private(set) var captionNote: String?
    /// Seconds later (+) or earlier (-) captions show for this title. Kept per title, like the phone.
    private(set) var captionDelay: Double = 0
    /// Checks the captions against what's being said, and lines them up or makes them.
    private let tuned = TitleCaptions()
    var madeNote: String? { chosenExternal?.id == TitleCaptions.fileID ? tuned.note : nil }
    /// The "Wrong captions?" list is open over Apple's player.
    var showingCaptionChoices = false
    /// Evens out loud and quiet parts. On unless this profile turned it off on the TV.
    private(set) var levelingOn: Bool
    /// How fast mpv plays. Kept from one episode to the next until the player closes.
    private(set) var speed: Float = 1
    /// A trailer or extra: plays from the start and leaves no watch history.
    private(set) var extraTitle: String?
    /// Set when there is nothing left to play and the screen should close.
    private(set) var done = false

    private var usedFallback = false
    private var fetchedStreams: [PlexStream]?
    private var appliedPreferences = false
    private var markedWatched = false

    var isExtra: Bool { extraTitle != nil }

    /// Always mpv: this player sits on a layer where only mpv's own controls handle Back well.
    private let useMPV: Bool

    init(session: Session, useMPV: Bool = false) {
        self.session = session
        self.useMPV = useMPV
        levelingOn = UserDefaults.standard.object(forKey: Self.levelingKey(session.user.uuid)) as? Bool ?? true
    }

    private static func levelingKey(_ profile: String) -> String { "tv.leveling.\(profile)" }

    // MARK: Starting

    func begin(_ request: MarqueePlayRequest) async {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if let url = request.extraURL {
            extraTitle = request.extraTitle ?? "Trailer"
            launch(ApplePlayerEngine(), url: url, at: 0)
            return
        }
        if let wanted = request.item {
            await start(wanted, queue: request.upNext, startOver: request.startOver)
        }
    }

    private func start(_ wanted: PlexItem, queue: [PlexItem], startOver: Bool) async {
        reset()
        upNext = queue
        // The full record has the track list and the intro and credits markers.
        async let ownerView = Captions.ownerStreams(ratingKey: wanted.ratingKey, owner: session.subtitleFetcher)
        let full = try? await session.api.details(ratingKey: wanted.ratingKey)
        let playing = full?.item ?? wanted
        item = playing
        details = full?.details
        captionDelay = Captions.delay(for: playing.ratingKey)
        // Caption files Plex downloaded only show up in the owner's view of the title.
        fetchedStreams = await ownerView
        files = Self.externalSubtitles(fetchedStreams ?? playing.captionStreams, api: session.api)
        guard let url = session.api.directPlayURL(for: playing) else { cantPlay = true; return }
        launch(useMPV ? MPVPlayerEngine() : PlayerEngineChoice.make(for: playing), url: url, at: startOver ? 0 : Self.resumePoint(offset: playing.viewOffset, duration: playing.duration))
    }

    private static func externalSubtitles(_ streams: [PlexStream], api: PlexServerAPI) -> [ExternalSubtitle] {
        streams.compactMap { stream in
            guard stream.kind == .subtitle, let key = stream.key, let url = api.mediaURL(path: key) else { return nil }
            return ExternalSubtitle(id: "plex-\(stream.id)", label: stream.label, language: stream.languageCode, url: url)
        }
    }

    private func reset() {
        tuned.clear()
        engine?.shutdown()
        engine = nil
        cantPlay = false
        usedFallback = false
        appliedPreferences = false
        chosenExternal = nil
        cues = []
        captionNote = nil
        fetchedStreams = nil
        markedWatched = false
    }

    /// Start over when it was nearly finished, otherwise pick up where you left off.
    static func resumePoint(offset: Int?, duration: Int?) -> Double {
        guard let offset, offset > 0 else { return 0 }
        if let duration, duration > 0, Double(offset) / Double(duration) > 0.95 { return 0 }
        return Double(offset) / 1000
    }

    private func launch(_ newEngine: PlayerEngine, url: URL, at seconds: Double) {
        engine = newEngine
        engineID = UUID()
        newEngine.setLeveling(levelingOn)
        newEngine.setSubtitleDelay(captionDelay)
        newEngine.load(url: url, startAt: seconds)
        if speed != 1 { newEngine.setSpeed(speed) }
    }

    func setSpeed(_ wanted: Float) {
        speed = wanted
        engine?.setSpeed(wanted)
    }

    /// Apple's player gave up on the file: the play-everything engine takes over at the same spot.
    func engineFailed() {
        guard let engine, engine is ApplePlayerEngine, !usedFallback, !isExtra,
              let item, let url = session.api.directPlayURL(for: item) else {
            cantPlay = true
            self.engine = nil
            return
        }
        let at = engine.state.time
        engine.shutdown()
        usedFallback = true
        appliedPreferences = false
        // mpv loads caption files itself. Lines kept from Apple's player would show on top of them.
        chosenExternal = nil
        cues = []
        launch(MPVPlayerEngine(), url: url, at: at)
    }

    // MARK: Moving on

    var hasNext: Bool { !upNext.isEmpty }
    var nextLabel: String { NextUp.label(after: item, next: upNext.first) }

    func finishedPlaying() {
        markWatched()
        if upNext.isEmpty { done = true } else { playNext() }
    }

    func playNext() {
        guard let next = upNext.first else { return }
        report(.stopped)
        markWatched()
        let rest = Array(upNext.dropFirst())
        Task { await start(next, queue: rest, startOver: false) }
    }

    /// Leaving the player. Past the credits (or 95% in) counts as watched.
    func close() {
        report(.stopped)
        let time = engine?.state.time ?? 0
        let duration = engine?.state.duration ?? 0
        if duration > 0, let credits = details?.credits, time * 1000 >= Double(credits.start) {
            markWatched()
        } else if duration > 0, time / duration > 0.95 {
            markWatched()
        }
        tuned.stop()
        engine?.shutdown()
    }

    private func markWatched() {
        guard !markedWatched, !isExtra, let key = item?.ratingKey else { return }
        markedWatched = true
        let api = session.api
        Task { await api.markWatched(ratingKey: key) }
    }

    func report(_ state: PlexServerAPI.PlaybackState) {
        guard !isExtra, let engine, let item else { return }
        let timeMs = Int(engine.state.time * 1000)
        let durationMs = Int(engine.state.duration * 1000)
        guard durationMs > 0 else { return }
        let api = session.api
        Task { await api.reportProgress(ratingKey: item.ratingKey, key: item.key, state: state, timeMs: timeMs, durationMs: durationMs) }
    }

    // MARK: The queue

    /// More like what's playing, for adding to Up Next. Loaded once per title.
    private(set) var suggestions: [PlexItem] = []
    private var suggestionsFor: String?

    func loadSuggestions() {
        guard let item, !isExtra, suggestionsFor != item.ratingKey else { return }
        suggestionsFor = item.ratingKey
        let wanted = item
        Task {
            let found = await Suggestions.load(for: wanted, session: session)
            guard suggestionsFor == wanted.ratingKey else { return }
            suggestions = Array(found.prefix(30))
        }
    }

    /// Suggestions that aren't already lined up.
    var moreLikeThis: [PlexItem] {
        suggestions.filter { item in !upNext.contains { $0.ratingKey == item.ratingKey } }
    }

    /// Skips ahead to a title in the queue. What's playing now isn't marked watched.
    func jump(to picked: PlexItem) {
        guard let next = upNext.jump(to: picked) else { return }
        report(.stopped)
        let rest = upNext
        Task { await start(next, queue: rest, startOver: false) }
    }

    /// Plays a suggestion right away. The queue stays behind it.
    func playNow(_ picked: PlexItem) {
        upNext.removeAll { $0.ratingKey == picked.ratingKey }
        report(.stopped)
        let rest = upNext
        Task { await start(picked, queue: rest, startOver: false) }
    }

    func moveToTop(_ item: PlexItem) { upNext.playNext(item) }
    func addToQueue(_ item: PlexItem) { upNext.addToQueue(item) }
    /// From the phone remote: one title, or everything in a collection or playlist.
    func add(_ items: [PlexItem], next: Bool) {
        if next { upNext.playNext(contentsOf: items) } else { upNext.addToQueue(contentsOf: items) }
    }
    func remove(_ item: PlexItem) { upNext.removeAll { $0.ratingKey == item.ratingKey } }
    func shuffleQueue() { upNext.shuffle() }
    /// A move or removal from the phone remote. Nil when it worked.
    func editQueue(_ command: RemoteCommand) -> String? { RemoteHost.edit(&upNext, command) }
    func clearQueue() { upNext.removeAll() }

    // MARK: Intro and credits

    /// True while the intro is playing, so "Skip Intro" can show.
    var inIntro: Bool {
        guard let intro = details?.intro, let time = engine?.state.time else { return false }
        let ms = time * 1000
        return ms >= Double(intro.start) && ms < Double(intro.end) - 1500
    }

    func skipIntro() {
        guard let intro = details?.intro else { return }
        engine?.seek(to: Double(intro.end) / 1000)
    }

    /// The credits are rolling (or the last 30 seconds), so "Next Episode" can show.
    var nearEnd: Bool {
        guard let engine, engine.state.duration > 0 else { return false }
        if let credits = details?.credits { return engine.state.time * 1000 >= Double(credits.start) }
        return engine.state.duration - engine.state.time < 30
    }

    // MARK: Volume

    func setLeveling(_ on: Bool) {
        levelingOn = on
        UserDefaults.standard.set(on, forKey: Self.levelingKey(session.user.uuid))
        engine?.setLeveling(on)
    }

    // MARK: Tracks

    /// The show (or movie) a track choice is remembered for.
    private var preferenceKey: String? {
        guard let item else { return nil }
        return item.isEpisode ? (item.grandparentRatingKey ?? item.ratingKey) : item.ratingKey
    }

    private var plexStreams: [SavedTrack] {
        (item?.media.first?.parts.first?.streams ?? []).map(\.saved)
    }

    /// The Plex stream that an engine track is, matched by position in the file.
    private func plexStream(for track: EngineTrack) -> SavedTrack? {
        let kind: PlexStream.Kind = track.kind == .audio ? .audio : .subtitle
        if let index = track.fileIndex { return plexStreams.first { $0.kind == kind && $0.index == index } }
        // Apple's player doesn't say where a track sits, so match by order.
        let sameKind = track.kind == .audio ? audioTracks : subtitleTracks
        guard let position = sameKind.firstIndex(where: { $0.id == track.id }) else { return nil }
        let streams = plexStreams.filter { $0.kind == kind && !$0.isExternal }
        // Apple's player leaves out kinds it can't show, which shifts the order. The language tells.
        func fits(_ stream: SavedTrack) -> Bool {
            guard let a = TrackPreference.languageName(stream.languageCode), let b = TrackPreference.languageName(track.language) else { return true }
            return a == b
        }
        if streams.indices.contains(position), fits(streams[position]) { return streams[position] }
        return streams.first { fits($0) && $0.languageCode != nil && track.language != nil && $0.forced == track.forced }
    }

    private func engineTrack(for stream: SavedTrack) -> EngineTrack? {
        engine?.state.tracks.first { plexStream(for: $0)?.id == stream.id }
    }

    private func language(of track: EngineTrack) -> String? {
        TrackPreference.languageName(plexStream(for: track)?.languageCode ?? track.language)
    }

    /// Once the engine lists its tracks: the show's remembered languages, else what Plex picked.
    func applyPreferences() {
        // Known, not "some": a file with nothing to choose from still gets its caption file.
        guard !appliedPreferences, !isExtra, let engine, engine.state.tracksKnown else { return }
        appliedPreferences = true
        let tracks = engine.state.tracks
        let saved = preferenceKey.flatMap(TrackPreference.load)

        if let wanted = saved?.audio {
            if let match = tracks.first(where: { $0.kind == .audio && language(of: $0) == wanted }), !match.selected { engine.select(match) }
        } else if let chosen = plexStreams.first(where: { $0.kind == .audio && $0.selected }),
                  let match = engineTrack(for: chosen), !match.selected {
            engine.select(match)
        }

        if let wanted = saved?.subtitle {
            if wanted == "off" {
                subtitlesOff(remember: false)
            } else if !show(saved?.caption ?? CaptionChoice(language: wanted)), wanted == "english" {
                showBestCaptions()
            }
        } else if let caption = saved?.caption, show(caption) {
            // A track that doesn't say its language.
        } else if captionsWanted {
            showBestCaptions()
        } else if let chosen = plexStreams.first(where: { $0.kind == .subtitle && $0.selected && $0.forced }) {
            // Captions are off, but Plex's forced subtitles (for foreign-language parts) stay.
            apply(chosen)
        } else if !plexStreams.isEmpty,
                  let shown = tracks.first(where: { $0.kind == .subtitle && $0.selected }),
                  !shown.forced, plexStream(for: shown)?.forced != true {
            subtitlesOff(remember: false)
        }
        checkSoon()
    }

    // MARK: Captions

    /// Plex's number for the captions on screen, unless they're Miru's own lines.
    private var showingStream: PlexStream? {
        if let file = chosenExternal { return streams.first { "plex-\($0.id)" == file.id } }
        guard let id = subtitleTracks.first(where: \.selected).flatMap(plexStream)?.id else { return nil }
        return streams.first { $0.id == id }
    }

    /// Players take a moment to say which captions they put on.
    private func checkSoon() {
        let picks = captionPicks, playing = engineID
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard captionPicks == picks, engineID == playing, captionsShowing, !tuned.isChecking else { return }
            checkCaptions(picked: false)
        }
    }

    /// Listens to what's being said and gets the captions right, without anybody asking. Leaves them alone when
    /// they aren't full English ones in words, or when somebody moved them by hand.
    private func checkCaptions(picked: Bool) {
        tuned.stop()
        guard !isExtra, captionDelay == 0, chosenExternal?.id != TitleCaptions.fileID, let item, let engine else { return }
        let showing = showingStream
        guard showing != nil || !captionsShowing else { return }
        let picks = captionPicks
        func still() -> Bool { captionPicks == picks && self.engine === engine }
        tuned.check(item, streams: streams, chosen: showing?.id, picked: picked, engine: engine, session: session, use: { [weak self] track in
            guard let self, still() else { return }
            self.apply(track.saved)
        }, draw: { [weak self] in
            guard let self, still(), let file = self.tuned.file else { return }
            self.loadExternal(file)
        }, delay: { [weak self] track, seconds in
            guard let self, still(), engine.canDelaySubtitles else { return }
            self.apply(track.saved)
            engine.setSubtitleDelay(seconds)
        })
    }

    private var captionsWanted: Bool { Captions.isOn(profile: session.user.uuid) }

    var captionsShowing: Bool {
        chosenExternal != nil || subtitleTracks.contains(where: \.selected)
    }

    /// No English captions in words here (pictures don't count), so the menu offers to look for some.
    /// Forced ones only cover the foreign parts, so they don't count either.
    var needsEnglish: Bool { Captions.bestFull(streams) == nil }

    /// The best English captions, asking Plex to find some if there are none.
    func findEnglish() {
        Captions.set(true, profile: session.user.uuid)
        remember(subtitle: .some(nil), caption: .some(nil))
        showBestCaptions(asked: true)
    }

    private var streams: [PlexStream] { fetchedStreams ?? item?.captionStreams ?? [] }

    private func choice(_ track: EngineTrack) -> CaptionChoice {
        let stream = plexStream(for: track)
        return CaptionChoice(language: language(of: track), title: label(for: track),
                             forced: track.forced || stream?.forced == true, isExternal: false, streamID: stream?.id)
    }

    private func choice(_ file: ExternalSubtitle) -> CaptionChoice {
        let stream = streams.first { "plex-\($0.id)" == file.id }
        return CaptionChoice(language: TrackPreference.languageName(file.language), title: file.label,
                             forced: stream?.forced == true, isExternal: true, streamID: stream?.id)
    }

    /// Shows the captions picked before, or the closest there is. False when nothing here fits.
    private func show(_ wanted: CaptionChoice) -> Bool {
        let tracks = subtitleTracks, files = externals
        guard let index = wanted.match(in: tracks.map(choice) + files.map(choice)) else { return false }
        if index < tracks.count { engine?.select(tracks[index]) } else { loadExternal(files[index - tracks.count]) }
        return true
    }

    private func apply(_ stream: SavedTrack) {
        if stream.isExternal, let file = externals.first(where: { $0.id == "plex-\(stream.id)" }) {
            loadExternal(file)
        } else if let match = engineTrack(for: stream) {
            chosenExternal = nil
            cues = []
            engine?.select(match)
        } else {
            // Plex lists it, but this player doesn't have it. Any other in the same language will do.
            _ = show(CaptionChoice(language: TrackPreference.languageName(stream.languageCode), forced: stream.forced))
        }
    }

    /// `asked` when somebody pressed the button to look online, so that's what it does.
    private func showBestCaptions(asked: Bool = false) {
        captionNote = nil
        if let best = Captions.bestFull(streams) {
            apply(best.saved)
            return
        }
        if !asked, SpeechEar.mayListen {
            // Picture captions in the file come from the disc, so they're right. Without any, they're made from the
            // speech while Plex looks for a file online.
            if !show(CaptionChoice(language: "english")) { checkCaptions(picked: false) }
            return
        }
        guard let fetcher = session.subtitleFetcher, let item else { showAnyEnglish(); return }
        picksWhenAsked = captionPicks
        guard !fetchingCaptions else { return }
        fetchingFor = item.ratingKey
        let wanted = item.ratingKey
        let api = session.api
        Task {
            let streams = await Captions.fetch(ratingKey: wanted, using: fetcher, reader: api)
            if fetchingFor == wanted { fetchingFor = nil }
            guard self.item?.ratingKey == wanted, captionPicks == picksWhenAsked else { return }
            guard !streams.isEmpty else { showAnyEnglish(); return }
            files = Self.externalSubtitles(streams, api: api)
            fetchedStreams = streams
            if let best = Captions.bestFull(streams) { apply(best.saved); checkSoon() } else { showAnyEnglish() }
        }
    }

    /// Nothing better to be had: English picture captions in the file, if it has some.
    private func showAnyEnglish() {
        if show(CaptionChoice(language: "english")) { return }
        captionNote = "None found online"
        // Better than nothing, and the check mark says which.
        _ = show(CaptionChoice(language: "english", forced: true))
        if captionsShowing { captionNote = "Only foreign parts" }
    }

    private func remember(audio: String?? = nil, subtitle: String?? = nil, caption: CaptionChoice?? = nil) {
        guard let key = preferenceKey else { return }
        var preference = TrackPreference.load(key) ?? TrackPreference()
        if let audio { preference.audio = audio }
        if let subtitle { preference.subtitle = subtitle }
        if let caption { preference.caption = caption }
        preference.save(key)
    }

    var audioTracks: [EngineTrack] { engine?.state.tracks.filter { $0.kind == .audio } ?? [] }
    /// The captions inside the file. Apple's player adds a "Forced" twin to every track, which isn't in the file
    /// and mostly shows nothing, so one only counts when Plex lists forced captions too.
    var subtitleTracks: [EngineTrack] {
        let all = engine?.state.tracks.filter { $0.kind == .subtitle && !$0.isExternal } ?? []
        guard engine is ApplePlayerEngine, !plexStreams.contains(where: { $0.kind == .subtitle && $0.forced && !$0.isExternal }) else { return all }
        return all.filter { !$0.forced }
    }

    /// A readable name for a track: Plex's label when it knows the track, else the engine's.
    func label(for track: EngineTrack) -> String {
        // Plex says "Unknown" when a track doesn't name its language. The player may know more.
        guard let stream = plexStream(for: track), stream.languageCode != nil || track.language == nil else { return track.title }
        return stream.label
    }

    /// The captions inside the file with the names the menu shows.
    var captionTracks: [(track: EngineTrack, name: String)] {
        let tracks = subtitleTracks
        return Array(zip(tracks, tracks.map(label).numbered))
    }

    func pickAudio(_ track: EngineTrack) {
        engine?.select(track)
        remember(audio: .some(language(of: track)))
    }

    func pickSubtitle(_ track: EngineTrack) {
        chosenExternal = nil
        cues = []
        captionNote = nil
        captionPicks += 1
        engine?.setSubtitleDelay(captionDelay)
        engine?.select(track)
        remember(choice(track))
        checkCaptions(picked: true)
    }

    func pickExternal(_ file: ExternalSubtitle) {
        captionPicks += 1
        engine?.setSubtitleDelay(captionDelay)
        loadExternal(file)
        remember(choice(file))
        checkCaptions(picked: true)
    }

    private func remember(_ picked: CaptionChoice) {
        remember(subtitle: .some(picked.language), caption: .some(picked))
        // Full English captions mean captions are on for everything. Foreign parts or another language, just here.
        if picked.language == "english", !picked.forced { Captions.set(true, profile: session.user.uuid) }
    }

    /// Off is off for whatever plays next too, not only for this title.
    func subtitlesOff(remember shouldRemember: Bool) {
        captionPicks += 1
        tuned.stop()
        engine?.subtitlesOff()
        chosenExternal = nil
        cues = []
        captionNote = nil
        if shouldRemember {
            remember(subtitle: .some("off"), caption: .some(nil))
            Captions.set(false, profile: session.user.uuid)
        }
    }

    /// mpv loads a separate subtitle file itself. With Apple's player the app reads the file and draws the lines.
    private func loadExternal(_ file: ExternalSubtitle) {
        guard let engine else { return }
        chosenExternal = file
        captionNote = nil
        cues = []
        if file.id == TitleCaptions.fileID {
            engine.subtitlesOff()
            cues = tuned.lines
            return
        }
        if engine.addSubtitleFile(url: file.url, title: file.label, language: file.language) { return }
        engine.subtitlesOff()
        Task {
            let data = try? await URLSession.shared.data(from: file.url).0
            guard chosenExternal == file, self.engine === engine else { return }
            let text = data.map { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .isoLatin1) ?? "" } ?? ""
            cues = SubtitleParser.parse(text)
            if cues.isEmpty { captionFileFailed(file.url) }
        }
    }

    /// The file didn't load, so the check mark goes back to Off and the menu says why.
    func captionFileFailed(_ url: URL?) {
        guard let url, chosenExternal?.url == url else { return }
        engine?.subtitlesOff()
        chosenExternal = nil
        captionNote = "That caption file didn't load"
    }

    // MARK: Fixing captions

    /// Captions are showing in a way that can be moved: a file the app draws, or mpv's own.
    var canNudgeCaptions: Bool {
        captionsShowing && (!cues.isEmpty || (engine?.canDelaySubtitles ?? false))
    }

    /// Moves captions half a second at a time. nil puts them back where the file has them.
    func nudgeCaptions(_ step: Double?) {
        tuned.stop()
        captionDelay = step.map { ((captionDelay + $0) * 10).rounded() / 10 } ?? 0
        engine?.setSubtitleDelay(captionDelay)
        if let key = item?.ratingKey { Captions.setDelay(captionDelay, for: key) }
    }

    var captionDelayLabel: String {
        if captionDelay == 0 { return "As the file has it" }
        return String(format: "%@%.1f s", captionDelay > 0 ? "+" : "−", abs(captionDelay))
    }

    /// Grown-ups streaming from the server can swap a wrong caption file for another one online.
    var canFixCaptions: Bool { !isExtra && session.subtitleFetcher != nil && item != nil }

    /// Release name of the caption file Plex downloaded for this title, if any.
    var currentCaptionName: String? {
        Captions.downloaded(streams)?.title
    }

    /// That file is the one on screen now.
    var currentCaptionShowing: Bool { Captions.downloaded(streams).map { "plex-\($0.id)" == chosenExternal?.id } ?? false }

    /// Every English caption file online for this title, the ones made for this video first.
    func captionChoices() async -> [CaptionMatch.Ranked] {
        guard let owner = session.subtitleFetcher, let item else { return [] }
        let target = CaptionMatch.Target(item)
        let found = await owner.onlineSubtitles(ratingKey: item.ratingKey).filter { ($0.codec ?? "srt").lowercased() == "srt" }
        return CaptionMatch.ranked(found, for: target)
    }

    /// Keeps the picked file on the server in place of the old one and shows it now.
    /// Returns whether its length lines up with the video, or nil when it couldn't be kept.
    func useCaption(_ file: OnlineSubtitle) async -> Bool? {
        guard let owner = session.subtitleFetcher, let item else { return nil }
        // Already on the server, only not showing.
        if file.title == currentCaptionName, let kept = Captions.downloaded(streams),
           let old = externals.first(where: { $0.id == "plex-\(kept.id)" }) {
            pickExternal(old)
            return true
        }
        let ratingKey = item.ratingKey
        let result = await Captions.replace(ratingKey: ratingKey, with: file, owner: owner, reader: session.api,
                                            duration: CaptionMatch.Target(item).duration)
        guard let added = result.added, self.item?.ratingKey == ratingKey else { return nil }
        files = Self.externalSubtitles(result.streams, api: session.api)
        fetchedStreams = result.streams
        nudgeCaptions(nil)
        if let file = externals.first(where: { $0.id == "plex-\(added.id)" }) { pickExternal(file) }
        return result.fits
    }

    // MARK: Labels

    var title: String {
        if let extraTitle { return extraTitle }
        return item?.familyTitle ?? ""
    }

    var subtitle: String? {
        guard let item, item.isEpisode else { return nil }
        return "S\(item.parentIndex ?? 0) E\(item.index ?? 0) · \(item.title)"
    }
}
