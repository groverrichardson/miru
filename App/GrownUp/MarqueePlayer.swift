import AVFoundation
import AVKit
import SwiftUI

/// A subtitle file to offer that isn't inside the video: next to it on the server, or saved with a download.
/// The grown-up player: every file plays untouched, with track picking, skip intro,
/// next episode, speed and AirPlay. Plays downloads with no server at all.
struct MarqueePlayer: View {
    @Environment(Session.self) private var session: Session?
    @Environment(\.dismiss) private var dismiss
    let request: MarqueePlayRequest

    @State private var item: PlexItem?
    @State private var details: PlexTitleDetails?
    @State private var upNext: [PlexItem] = []
    @State private var download: DownloadRecord?
    @State private var engine: PlayerEngine?
    @State private var engineID = UUID()
    @State private var usedFallback = false
    @State private var cantPlay = false
    @State private var controlsVisible = true
    /// The controls show when the player first opens. After that only a tap brings them up,
    /// not the next episode starting on its own.
    @State private var hasLaunched = false
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing: Double?
    @State private var showTracks = false
    @State private var externals: [ExternalSubtitle] = []
    @State private var chosenExternal: ExternalSubtitle?
    @State private var cues: [SubtitleCue] = []
    /// Checks the captions against what's being said, and lines them up or makes them.
    @State private var tuned = TitleCaptions()
    /// Goes up with every pick, Off included, so an answer that comes late doesn't undo one.
    @State private var captionPicks = 0
    /// Seconds later (+) or earlier (-) captions show for this title.
    @State private var captionDelay: Double = 0
    /// Volume leveling for shows and movies: off unless this profile turned it on.
    @State private var levelingOn = false
    @State private var fetchingCaptions = false
    /// Subtitle tracks after Plex fetched one, since the title's record is from before.
    @State private var fetchedStreams: [PlexStream]?
    @State private var appliedPreferences = false
    @State private var markedWatched = false
    /// Set while Plex is rewrapping an MKV so it can float. Stopped when playback ends.
    @State private var repackageSession: String?
    /// Away from home a stalled file switches to Plex's smaller 720p stream, once.
    @State private var onLightStream = false
    /// Where the current engine was asked to start, for when it stalls before getting there.
    @State private var startPoint: Double = 0
    @State private var notice: String?
    // Touch controls
    @State private var feedback: GestureFeedback?
    @State private var feedbackTask: Task<Void, Never>?
    @State private var scanTask: Task<Void, Never>?
    /// The speed to go back to when a hold on the right side ends.
    @State private var speedBeforeHold: Float?
    @State private var speedLock = SpeedLock()
    @State private var slideStartVolume: Float?
    @State private var slideStartBrightness: CGFloat?
    @State private var brightnessBefore: CGFloat?
    // The queue drawer
    @State private var showQueue = false
    @State private var suggestions: [PlexItem] = []
    @State private var suggestionsFor: String?

    private var isExtra: Bool { request.extraURL != nil }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let engine {
                EngineView(engine: engine)
                    .id(engineID)
                    .ignoresSafeArea()
                    .sheet(isPresented: $showQueue) {
                        QueueSheet(
                            nowPlaying: item,
                            upNext: $upNext,
                            suggestions: suggestions,
                            onJump: { jumpTo($0) },
                            onPlayNow: { playNow($0) }
                        )
                        .presentationDetents([.medium, .large])
                        .presentationBackground(.ultraThinMaterial)
                        .preferredColorScheme(.dark)
                    }
                PlayerGestureLayer(
                    onTap: toggleControls,
                    onJump: jump,
                    onHold: scan,
                    onHoldMove: moveHold,
                    onSlide: slide,
                    // Pull up from the middle for what's next. The outer strips still do volume and brightness.
                    onMiddleSlide: isExtra ? nil : { amount, ended in
                        if ended, amount > 0.12 { openQueue() }
                    }
                )
                .ignoresSafeArea()
                if let feedback {
                    GestureFeedbackView(feedback: feedback, time: Self.clock(engine.state.time))
                        .evenSides(horizontal: 0, vertical: 0)
                        .transition(.opacity)
                }
                SpeedLockView(lock: speedLock) { unlockSpeed() }
                    .evenSides(horizontal: 0, vertical: 0)
                if let notice {
                    VStack {
                        Text(notice)
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.black.opacity(0.7), in: Capsule())
                            .padding(.top, 70)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
                if !cues.isEmpty {
                    SubtitleOverlay(state: engine.state, cues: cues, raised: controlsVisible, delay: captionDelay,
                                    note: chosenExternal?.id == TitleCaptions.fileID ? tuned.note : nil)
                }
                MarqueeControls(
                    state: engine.state,
                    title: titleLine,
                    subtitle: subtitleLine,
                    visible: controlsVisible,
                    scrubbing: $scrubbing,
                    hasTracks: !isExtra,
                    captionsOn: captionsShowing,
                    canFloat: canFloat,
                    hasNext: !upNext.isEmpty,
                    hasQueue: !isExtra && session != nil,
                    nextLabel: upNext.first?.isEpisode == false ? "Next" : "Next Episode",
                    intro: isExtra ? nil : details?.intro,
                    credits: isExtra ? nil : details?.credits,
                    onClose: close,
                    onPlayPause: { engine.state.isPlaying ? engine.pause() : engine.play(); keepControls() },
                    onSkip: { delta in engine.seek(to: max(0, min(engine.state.duration, engine.state.time + delta))); keepControls() },
                    onSeek: { engine.seek(to: $0); keepControls() },
                    onTracks: { showTracks = true },
                    onCaptions: toggleCaptions,
                    onFloat: floatNow,
                    onNext: playNext,
                    onQueue: openQueue,
                    onTouch: keepControls
                )
                EmptyView()
                    .onChange(of: engine.state.didFinish) { _, finished in if finished { finishedPlaying() } }
                    .onChange(of: engine.state.failed) { _, failed in if failed { engineFailed() } }
                    .onChange(of: engine.state.tracks) { _, _ in applyPreferences() }
                    .onChange(of: engine.state.isPlaying) { _, playing in
                        KeepAwake.set("marquee", playing)
                        report(playing ? .playing : .paused)
                    }
            } else if cantPlay {
                VStack(spacing: 16) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 44)).foregroundStyle(Marquee.gold)
                    Text("This won't play right now.").font(.headline).foregroundStyle(.white)
                    Text(session == nil ? "The server is out of reach." : "Check that the server is on, then try again.")
                        .font(.subheadline).foregroundStyle(Marquee.dim)
                    Button("Close", action: close).buttonStyle(MarqueeButtonStyle(prominent: true))
                }
            } else {
                MiruLoading()
            }
        }
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showTracks) {
            if let engine {
                TrackSheet(
                    state: engine.state,
                    streams: plexStreams,
                    externals: listedFiles,
                    chosenExternal: chosenExternal,
                    onAudio: { pickAudio($0) },
                    onSubtitle: { pickSubtitle($0) },
                    onExternal: { pickExternal($0) },
                    onOff: { subtitlesOff(remember: true) },
                    onSpeed: { speed in
                        // Their own pick ends a locked 2×.
                        speedLock.unlock()
                        speedBeforeHold = nil
                        engine.setSpeed(speed)
                    },
                    captionDelay: captionDelay,
                    canNudge: captionsShowing && (!cues.isEmpty || engine.canDelaySubtitles),
                    onNudge: nudgeCaptions,
                    captionFixer: captionFixer,
                    leveling: Binding(get: { levelingOn }, set: { on in
                        levelingOn = on
                        if let profile = session?.user.uuid { UserDefaults.standard.set(on, forKey: "leveling.\(profile)") }
                        engine.setLeveling(on)
                    })
                )
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
                .preferredColorScheme(.dark)
            }
        }
        .task { await begin() }
        .task(id: engineID) { await watchForStall() }
        .task(id: engineID) {
            // Tell Plex where we are every 10 seconds so Continue Watching is right on every device.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if engine?.state.isPlaying == true { report(.playing) }
            }
        }
        .onDisappear {
            // Put the screen back the way it was before a slide on the left changed it.
            if let brightnessBefore { ScreenBrightness.level = brightnessBefore }
            scanTask?.cancel()
            report(.stopped)
            stopRepackaging()
            tuned.stop()
            engine?.shutdown()
            KeepAwake.set("marquee", false)
        }
    }

    private var titleLine: String {
        if let extra = request.extraTitle { return extra }
        if let item { return item.familyTitle }
        return download?.displayTitle ?? ""
    }

    private var subtitleLine: String? {
        if let item, item.isEpisode { return "S\(item.parentIndex ?? 0) E\(item.index ?? 0) · \(item.title)" }
        if let download, let season = download.season, let episode = download.episode { return "S\(season) E\(episode) · \(download.title)" }
        return nil
    }

    // MARK: Starting

    private func begin() async {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if let profile = session?.user.uuid { levelingOn = UserDefaults.standard.bool(forKey: "leveling.\(profile)") }
        if let url = request.extraURL {
            launch(ApplePlayerEngine(), url: url, at: 0)
            return
        }
        if let saved = request.download {
            upNext = request.upNext
            await startDownload(saved, item: request.item)
        } else if let wanted = request.item {
            await startStreaming(wanted, queue: request.upNext, startOver: request.startOver)
        }
    }

    private func startStreaming(_ wanted: PlexItem, queue: [PlexItem], startOver: Bool) async {
        reset()
        upNext = queue
        guard let session else { cantPlay = true; return }
        // The full record has the track list and the intro and credits markers.
        async let ownerView = Captions.ownerStreams(ratingKey: wanted.ratingKey, owner: session.subtitleFetcher)
        let full = try? await session.api.details(ratingKey: wanted.ratingKey)
        let playing = full?.item ?? wanted
        item = playing
        details = full?.details
        // Caption files Plex downloaded only show up in the owner's view of the title.
        fetchedStreams = await ownerView
        externals = (fetchedStreams ?? playing.captionStreams).compactMap { stream in
            guard stream.kind == .subtitle, let key = stream.key, let url = session.api.mediaURL(path: key) else { return nil }
            return ExternalSubtitle(id: "plex-\(stream.id)", label: stream.label, language: stream.languageCode, url: url)
        }
        guard let url = session.api.directPlayURL(for: playing) else { cantPlay = true; return }
        captionDelay = Captions.delay(for: playing.ratingKey)
        launch(PlayerEngineChoice.make(for: playing), url: url, at: (playing.ratingKey == request.item?.ratingKey ? request.startAt : nil)
               ?? (startOver ? 0 : resumePoint(offset: playing.viewOffset, duration: playing.duration)))
    }

    private func startDownload(_ saved: DownloadRecord, item known: PlexItem?) async {
        reset()
        download = saved
        item = known
        externals = saved.subtitles.map {
            ExternalSubtitle(id: "saved-\($0.fileName)", label: $0.label, language: $0.language, url: DownloadCenter.shared.subtitleURL($0))
        }
        let file = DownloadCenter.shared.fileURL(saved)
        captionDelay = Captions.delay(for: saved.id)
        let engine: PlayerEngine = saved.playsNatively ? ApplePlayerEngine() : MPVPlayerEngine()
        let offset = max(saved.offsetMs, known?.viewOffset ?? 0)
        launch(engine, url: file, at: request.startOver ? 0 : resumePoint(offset: offset, duration: saved.durationMs))
        // Markers for skip intro, when the server is around. Playback doesn't wait for them.
        if let session, details == nil {
            Task {
                if let found = try? await session.api.details(ratingKey: saved.id) {
                    details = found.details
                    if item == nil { item = found.item }
                }
            }
        }
    }

    private func reset() {
        tuned.clear()
        stopRepackaging()
        engine?.shutdown()
        engine = nil
        cantPlay = false
        usedFallback = false
        onLightStream = false
        appliedPreferences = false
        chosenExternal = nil
        cues = []
        fetchedStreams = nil
        markedWatched = false
    }

    /// Start over when it was nearly finished, otherwise pick up where you left off.
    private func resumePoint(offset: Int?, duration: Int?) -> Double {
        guard let offset, offset > 0 else { return 0 }
        if let duration, duration > 0, Double(offset) / Double(duration) > 0.95 { return 0 }
        return Double(offset) / 1000
    }

    private func launch(_ newEngine: PlayerEngine, url: URL, at seconds: Double) {
        engine = newEngine
        engineID = UUID()
        startPoint = seconds
        newEngine.setLeveling(levelingOn)
        newEngine.setSubtitleDelay(captionDelay)
        newEngine.load(url: url, startAt: seconds)
        // A locked 2× goes on into the next episode.
        if speedLock.locked { newEngine.setSpeed(2) }
        // Swiping out of the app floats the video in a small window (Apple's player only).
        newEngine.allowFloating()
        if !hasLaunched {
            hasLaunched = true
            keepControls()
        }
    }

    // MARK: Floating window

    /// Apple's player floats any time. An MKV streaming through mpv can float once Plex rewraps it.
    private var canFloat: Bool {
        guard let engine else { return false }
        if engine.canFloat { return true }
        return download == nil && item != nil && session != nil && !isExtra
    }

    private func floatNow() {
        guard let engine else { return }
        if engine.canFloat {
            engine.startFloating()
            return
        }
        guard let session, let item, download == nil else { return }
        let at = engine.state.time
        let chosenAudio = engine.state.tracks.first { $0.kind == .audio && $0.selected }.flatMap(plexStream(for:))
        let partID = item.media.first?.parts.first?.id
        let sessionID = UUID().uuidString
        Task {
            // The rewrapped copy carries one audio track: make it the one picked here.
            if let chosenAudio, !chosenAudio.selected, let partID {
                await session.api.selectAudio(partID: partID, streamID: chosenAudio.id)
            }
            engine.shutdown()
            usedFallback = true
            appliedPreferences = true
            repackageSession = sessionID
            let apple = ApplePlayerEngine()
            // The stream starts where mpv was, on the file's own clock, so no extra seek.
            let stream = session.api.repackagedURL(for: item, offset: at, session: sessionID)
            await session.api.approveStream(stream)
            guard repackageSession == sessionID else { return }
            launch(apple, url: stream, at: 0)
            apple.startFloating()
        }
    }

    private func stopRepackaging() {
        guard let id = repackageSession, let session else { return }
        repackageSession = nil
        Task { await session.api.stopRepackaging(session: id) }
    }

    /// Apple's player can refuse a file it thought it could play. mpv takes over from the same spot.
    // MARK: Weak connection

    /// Streaming the original file over the internet, so a smaller stream could still help.
    private var canGoLight: Bool {
        !onLightStream && download == nil && !isExtra && item != nil && session?.api.isAwayFromHome == true
    }

    /// Away from home, 12 seconds of loading with nothing playing means the connection can't
    /// keep up with the original file. Swap to the smaller stream from the same spot.
    private func watchForStall() async {
        var stuck = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard let engine, canGoLight else { return }
            if engine.state.isBuffering && !engine.state.isPlaying { stuck += 1 } else { stuck = 0 }
            if stuck >= 12 {
                goLight()
                return
            }
        }
    }

    private func goLight() {
        guard let engine, let session, let item else { return }
        let at = max(engine.state.time, startPoint)
        engine.shutdown()
        stopRepackaging()
        onLightStream = true
        usedFallback = true
        // The smaller stream carries one audio track, the profile's pick.
        appliedPreferences = true
        let id = UUID().uuidString
        repackageSession = id
        // Its clock matches the file's, so it starts where the file was meant to.
        let stream = session.api.lightStreamURL(for: item, offset: at, session: id)
        startPoint = at
        Task {
            await session.api.approveStream(stream)
            guard repackageSession == id else { return }
            launch(ApplePlayerEngine(), url: stream, at: 0)
            startPoint = at
        }
        showNotice("Slow connection, switching to a smaller stream")
    }

    private func showNotice(_ text: String) {
        withAnimation { notice = text }
        Task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation { if notice == text { notice = nil } }
        }
    }

    private func engineFailed() {
        // Away from home a failure is usually the connection, and mpv would fetch the same big file.
        if canGoLight {
            goLight()
            return
        }
        guard let engine, engine is ApplePlayerEngine, !usedFallback, !isExtra else {
            cantPlay = true
            self.engine = nil
            return
        }
        let at = engine.state.time
        engine.shutdown()
        usedFallback = true
        let url: URL?
        if let download { url = DownloadCenter.shared.fileURL(download) } else { url = item.flatMap { session?.api.directPlayURL(for: $0) } }
        guard let url else { cantPlay = true; return }
        appliedPreferences = false
        launch(MPVPlayerEngine(), url: url, at: at)
    }

    // MARK: Moving on

    private func finishedPlaying() {
        markWatched()
        if !upNext.isEmpty {
            playNext()
        } else {
            close()
        }
    }

    private func playNext() {
        guard let next = upNext.first else { return }
        report(.stopped)
        markWatched()
        let rest = Array(upNext.dropFirst())
        Task {
            if let saved = DownloadCenter.shared.finished(next.ratingKey) {
                upNext = rest
                await startDownload(saved, item: next)
            } else {
                await startStreaming(next, queue: rest, startOver: false)
            }
        }
    }

    // MARK: The queue

    private func openQueue() {
        showQueue = true
        loadSuggestions()
    }

    /// More like what's playing, for the bottom of the queue drawer. Loaded once per title.
    private func loadSuggestions() {
        guard let session, let item, suggestionsFor != item.ratingKey else { return }
        suggestionsFor = item.ratingKey
        Task {
            let found = await Suggestions.load(for: item, session: session)
            guard suggestionsFor == item.ratingKey else { return }
            suggestions = Array(found.prefix(30))
        }
    }

    /// Skips ahead to a title in the queue. What's playing now isn't marked watched.
    private func jumpTo(_ picked: PlexItem) {
        unlockSpeed()
        guard let next = upNext.jump(to: picked) else { return }
        showQueue = false
        start(next, rest: upNext)
    }

    /// Plays a suggestion right away. The queue stays behind it.
    private func playNow(_ picked: PlexItem) {
        unlockSpeed()
        showQueue = false
        upNext.removeAll { $0.ratingKey == picked.ratingKey }
        start(picked, rest: upNext)
    }

    private func start(_ next: PlexItem, rest: [PlexItem]) {
        report(.stopped)
        Task {
            if let saved = DownloadCenter.shared.finished(next.ratingKey) {
                upNext = rest
                await startDownload(saved, item: next)
            } else {
                await startStreaming(next, queue: rest, startOver: false)
            }
        }
    }

    private func close() {
        let time = engine?.state.time ?? 0
        let duration = engine?.state.duration ?? 0
        // Past the credits (or 95% in) counts as watched.
        if duration > 0, let credits = details?.credits, time * 1000 >= Double(credits.start) {
            markWatched()
        } else if duration > 0, time / duration > 0.95 {
            markWatched()
        }
        dismiss()
    }

    private func markWatched() {
        guard !markedWatched, !isExtra, let key = item?.ratingKey ?? download?.id else { return }
        markedWatched = true
        if let download { DownloadCenter.shared.saveOffset(download.id, ms: 0) }
        guard let session else { return }
        Task { await session.api.markWatched(ratingKey: key) }
    }

    private func report(_ state: PlexServerAPI.PlaybackState) {
        guard !isExtra, let engine else { return }
        let timeMs = Int(engine.state.time * 1000)
        let durationMs = Int(engine.state.duration * 1000)
        if let download { DownloadCenter.shared.saveOffset(download.id, ms: timeMs) }
        guard let session, let ratingKey = item?.ratingKey ?? download?.id, let key = item?.key ?? download?.itemKey, durationMs > 0 else { return }
        Task { await session.api.reportProgress(ratingKey: ratingKey, key: key, state: state, timeMs: timeMs, durationMs: durationMs) }
    }

    // MARK: Tracks

    /// The show (or movie) a track choice is remembered for.
    private var preferenceKey: String? {
        if let item { return item.isEpisode ? (item.grandparentRatingKey ?? item.ratingKey) : item.ratingKey }
        return download?.id
    }

    /// Plex's tracks for what's playing: from the server, or saved with the download.
    private var plexStreams: [SavedTrack] {
        if let streams = item?.media.first?.parts.first?.streams, !streams.isEmpty { return streams.map(\.saved) }
        return download?.tracks ?? []
    }

    /// The Plex stream that an engine track is, matched by position in the file.
    private func plexStream(for track: EngineTrack) -> SavedTrack? {
        let kind: PlexStream.Kind = track.kind == .audio ? .audio : .subtitle
        if let index = track.fileIndex { return plexStreams.first { $0.kind == kind && $0.index == index } }
        // Apple's player doesn't say where a track sits, so match by order.
        let sameKind = engine?.state.tracks.filter { $0.kind == track.kind } ?? []
        guard let position = sameKind.firstIndex(of: track) else { return nil }
        let streams = plexStreams.filter { $0.kind == kind && !$0.isExternal }
        return streams.indices.contains(position) ? streams[position] : nil
    }

    private func engineTrack(for stream: SavedTrack) -> EngineTrack? {
        engine?.state.tracks.first { plexStream(for: $0)?.id == stream.id }
    }

    private func language(of track: EngineTrack) -> String? {
        TrackPreference.languageName(plexStream(for: track)?.languageCode ?? track.language)
    }

    /// Once the engine lists its tracks: the show's remembered languages, else what Plex picked.
    private func applyPreferences() {
        guard !appliedPreferences, !isExtra, let engine, !engine.state.tracks.isEmpty else { return }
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
            } else if let match = tracks.first(where: { $0.kind == .subtitle && !$0.isExternal && language(of: $0) == wanted }) {
                engine.select(match)
            } else if let file = externals.first(where: { TrackPreference.languageName($0.language) == wanted }) {
                loadExternal(file)
            }
        } else if captionsWanted {
            showBestCaptions()
        } else if let chosen = plexStreams.first(where: { $0.kind == .subtitle && $0.selected && $0.forced }) {
            // Captions are off, but Plex's forced subtitles (for foreign-language parts) stay.
            apply(chosen)
        } else if !plexStreams.isEmpty,
                  let shown = tracks.first(where: { $0.kind == .subtitle && $0.selected }),
                  plexStream(for: shown)?.forced != true {
            // Plex picked no subtitles. mpv may have turned some on because the file's default
            // audio was another language before the audio above was switched.
            subtitlesOff(remember: false)
        }
        checkSoon()
    }

    // MARK: Captions

    private var streams: [PlexStream] { fetchedStreams ?? item?.captionStreams ?? [] }

    /// Miru's own lines, when it made or moved some, are listed with the files.
    private var listedFiles: [ExternalSubtitle] { externals + (tuned.file.map { [$0] } ?? []) }

    private var showingStream: PlexStream? {
        if let file = chosenExternal { return streams.first { "plex-\($0.id)" == file.id } }
        guard let track = engine?.state.tracks.first(where: { $0.kind == .subtitle && $0.selected }), let id = plexStream(for: track)?.id else { return nil }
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

    /// Listens to what's being said and gets the captions right, without anybody asking. The same as on the TV.
    /// Not for downloads: away from home there's nothing to look things up with.
    private func checkCaptions(picked: Bool) {
        tuned.stop()
        guard !isExtra, download == nil, captionDelay == 0, chosenExternal?.id != TitleCaptions.fileID, let session, let item, let engine else { return }
        let showing = showingStream
        guard showing != nil || !captionsShowing else { return }
        let picks = captionPicks, playing = engineID
        func still() -> Bool { captionPicks == picks && engineID == playing }
        tuned.check(item, streams: streams, chosen: showing?.id, picked: picked, engine: engine, session: session, use: { track in
            if still() { apply(track.saved) }
        }, draw: {
            if still(), let file = tuned.file { loadExternal(file) }
        }, delay: { track, seconds in
            guard still(), engine.canDelaySubtitles else { return }
            apply(track.saved)
            engine.setSubtitleDelay(seconds)
        })
    }

    private var captionsWanted: Bool { session.map { Captions.isOn(profile: $0.user.uuid) } ?? false }

    private var captionsShowing: Bool {
        chosenExternal != nil || (engine?.state.tracks.contains { $0.kind == .subtitle && $0.selected } ?? false)
    }

    /// The CC button: on picks the best English subtitle (fetching one if there are none), off hides them.
    private func toggleCaptions() {
        keepControls()
        let on = !captionsShowing
        if let profile = session?.user.uuid { Captions.set(on, profile: profile) }
        if on {
            remember(subtitle: .some(nil))
            showBestCaptions()
        } else {
            subtitlesOff(remember: true)
        }
    }

    private func apply(_ stream: SavedTrack) {
        if stream.isExternal, let file = externals.first(where: { $0.id == "plex-\(stream.id)" }) {
            loadExternal(file)
        } else if let match = engineTrack(for: stream) {
            chosenExternal = nil
            cues = []
            engine?.select(match)
        }
    }

    // MARK: Fixing captions

    /// Moves captions half a second at a time. nil puts them back where the file has them.
    private func nudgeCaptions(_ step: Double?) {
        tuned.stop()
        let key = item?.ratingKey ?? download?.id
        captionDelay = step.map { ((captionDelay + $0) * 10).rounded() / 10 } ?? 0
        engine?.setSubtitleDelay(captionDelay)
        if let key { Captions.setDelay(captionDelay, for: key) }
    }

    /// Grown-ups streaming from the server can swap a wrong caption file for another one online.
    private var captionFixer: CaptionFixer? {
        guard !isExtra, download == nil, let session, let owner = session.subtitleFetcher, let item else { return nil }
        let ratingKey = item.ratingKey
        let target = CaptionMatch.Target(item)
        let current = Captions.downloaded(fetchedStreams ?? item.captionStreams)
        return CaptionFixer(
            currentName: current?.title,
            load: {
                let found = await owner.onlineSubtitles(ratingKey: ratingKey).filter { ($0.codec ?? "srt").lowercased() == "srt" }
                return CaptionMatch.ranked(found, for: target)
            },
            pick: { file in await useCaption(file, ratingKey: ratingKey, owner: owner, duration: target.duration) }
        )
    }

    /// Keeps the picked file on the server in place of the old one and shows it now.
    /// Returns whether its length lines up with the video.
    private func useCaption(_ file: OnlineSubtitle, ratingKey: String, owner: PlexServerAPI, duration: Double?) async -> Bool? {
        guard let session else { return nil }
        let result = await Captions.replace(ratingKey: ratingKey, with: file, owner: owner, reader: session.api, duration: duration)
        guard let added = result.added, item?.ratingKey == ratingKey else { return nil }
        externals = result.streams.compactMap { stream in
            guard stream.kind == .subtitle, let key = stream.key, let url = session.api.mediaURL(path: key) else { return nil }
            return ExternalSubtitle(id: "plex-\(stream.id)", label: stream.label, language: stream.languageCode, url: url)
        }
        fetchedStreams = result.streams
        nudgeCaptions(nil)
        Captions.set(true, profile: session.user.uuid)
        remember(subtitle: .some(nil))
        apply(added.saved)
        return result.fits
    }

    private func showBestCaptions() {
        if download != nil {
            // Offline: whatever English subtitle came with the download.
            if let file = externals.first(where: { ["eng", "en", nil].contains($0.language) }) {
                loadExternal(file)
            } else if let track = engine?.state.tracks.first(where: { $0.kind == .subtitle && ["English", "eng", "en"].contains(language(of: $0)) }) {
                engine?.select(track)
            }
            return
        }
        if let best = Captions.best(fetchedStreams ?? item?.captionStreams ?? []) {
            apply(best.saved)
            checkSoon()
            return
        }
        // Made from the speech, while Plex looks for a file online. Picture captions in the file are right already.
        if SpeechEar.mayListen {
            if let pictures = engine?.state.tracks.first(where: { $0.kind == .subtitle && !$0.forced && language(of: $0) == "english" }) {
                engine?.select(pictures)
            } else {
                checkCaptions(picked: false)
            }
            return
        }
        guard let session, let fetcher = session.subtitleFetcher, let item, !fetchingCaptions else { return }
        fetchingCaptions = true
        let wanted = item.ratingKey
        Task {
            let streams = await Captions.fetch(ratingKey: wanted, using: fetcher, reader: session.api)
            fetchingCaptions = false
            guard self.item?.ratingKey == wanted, captionsWanted, !streams.isEmpty else { return }
            externals = streams.compactMap { stream in
                guard stream.kind == .subtitle, let key = stream.key, let url = session.api.mediaURL(path: key) else { return nil }
                return ExternalSubtitle(id: "plex-\(stream.id)", label: stream.label, language: stream.languageCode, url: url)
            }
            fetchedStreams = streams
            if let best = Captions.best(streams) { apply(best.saved); checkSoon() }
        }
    }

    private func remember(audio: String?? = nil, subtitle: String?? = nil) {
        guard let key = preferenceKey else { return }
        var preference = TrackPreference.load(key) ?? TrackPreference()
        if let audio { preference.audio = audio }
        if let subtitle { preference.subtitle = subtitle }
        preference.save(key)
    }

    private func pickAudio(_ track: EngineTrack) {
        engine?.select(track)
        remember(audio: .some(language(of: track)))
    }

    private func pickSubtitle(_ track: EngineTrack) {
        chosenExternal = nil
        cues = []
        captionPicks += 1
        engine?.setSubtitleDelay(captionDelay)
        engine?.select(track)
        remember(subtitle: .some(language(of: track)))
        checkCaptions(picked: true)
    }

    private func pickExternal(_ file: ExternalSubtitle) {
        captionPicks += 1
        engine?.setSubtitleDelay(captionDelay)
        loadExternal(file)
        remember(subtitle: .some(TrackPreference.languageName(file.language)))
        checkCaptions(picked: true)
    }

    private func subtitlesOff(remember shouldRemember: Bool) {
        captionPicks += 1
        tuned.stop()
        engine?.subtitlesOff()
        chosenExternal = nil
        cues = []
        if shouldRemember { remember(subtitle: .some("off")) }
    }

    /// mpv loads a separate subtitle file itself. With Apple's player the app reads the file and draws the lines.
    private func loadExternal(_ file: ExternalSubtitle) {
        guard let engine else { return }
        chosenExternal = file
        if file.id == TitleCaptions.fileID {
            engine.subtitlesOff()
            cues = tuned.lines
            return
        }
        if engine.addSubtitleFile(url: file.url, title: file.label, language: file.language) {
            cues = []
            return
        }
        engine.subtitlesOff()
        Task {
            let data: Data?
            if file.url.isFileURL {
                data = try? Data(contentsOf: file.url)
            } else {
                data = try? await URLSession.shared.data(from: file.url).0
            }
            guard chosenExternal == file, let data else { return }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            cues = SubtitleParser.parse(text)
        }
    }

    // MARK: Touch controls

    /// Double-tap a side: 30 seconds forward on the right, back on the left. Taps in a row add up.
    private func jump(_ side: ScreenSide) {
        guard let engine else { return }
        let delta: Double = side == .right ? 30 : -30
        engine.seek(to: max(0, min(engine.state.duration, engine.state.time + delta)))
        var count = 1
        if case .jump(let shownSide, let shown) = feedback, shownSide == side { count = shown + 1 }
        show(.jump(side, count), for: 0.9)
    }

    /// Hold a side to scan through, faster the longer you hold.
    private func scan(_ side: ScreenSide, _ began: Bool) {
        scanTask?.cancel()
        // Holding the right side plays at double speed until you let go.
        if (began && side == .right) || speedLock.holding {
            fastForward(began)
            return
        }
        guard began, let engine else {
            withAnimation(.easeOut(duration: 0.2)) { feedback = nil }
            return
        }
        feedbackTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { feedback = .scan(side) }
        scanTask = Task {
            let started = Date()
            while !Task.isCancelled {
                let held = Date().timeIntervalSince(started)
                let step: Double = held < 2 ? 5 : (held < 4 ? 10 : 20)
                engine.seek(to: max(0, engine.state.time - step))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// 2× while the right side is held, then back to the speed it was at, unless it was locked on the way.
    private func fastForward(_ on: Bool) {
        guard let engine else { return speedLock.end() }
        feedbackTask?.cancel()
        feedback = nil
        withAnimation(.easeOut(duration: 0.15)) { on ? speedLock.begin() : speedLock.end() }
        if on {
            if speedBeforeHold == nil { speedBeforeHold = engine.state.speed }
            engine.setSpeed(2)
            if !engine.state.isPlaying { engine.play() }
        } else if !speedLock.locked { normalSpeed() }
    }

    /// Down from the hold locks 2×, up undoes it.
    private func moveHold(_ down: CGFloat) {
        guard speedLock.move(down: down) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if !speedLock.locked { normalSpeed() }
    }

    private func unlockSpeed() {
        guard speedLock.locked else { return }
        withAnimation(.easeOut(duration: 0.2)) { speedLock.unlock() }
        normalSpeed()
    }

    private func normalSpeed() {
        engine?.setSpeed(speedBeforeHold ?? 1)
        speedBeforeHold = nil
    }

    /// Slide up or down: volume on the right, brightness on the left.
    private func slide(_ side: ScreenSide, _ moved: CGFloat, _ ended: Bool) {
        // A full-height slide covers the whole range, with a little extra so it's easy to reach the ends.
        let change = moved * 1.3
        switch side {
        case .right:
            if slideStartVolume == nil { slideStartVolume = SystemVolume.level }
            let level = min(1, max(0, (slideStartVolume ?? 0) + Float(change)))
            SystemVolume.set(level)
            feedbackTask?.cancel()
            feedback = .volume(level)
        case .left:
            if slideStartBrightness == nil {
                slideStartBrightness = ScreenBrightness.level
                if brightnessBefore == nil { brightnessBefore = ScreenBrightness.level }
            }
            let level = min(1, max(0, (slideStartBrightness ?? 0.5) + change))
            ScreenBrightness.level = level
            feedbackTask?.cancel()
            feedback = .brightness(level)
        }
        if ended {
            slideStartVolume = nil
            slideStartBrightness = nil
            show(feedback, for: 0.6)
        }
    }

    private func show(_ shown: GestureFeedback?, for seconds: Double) {
        feedbackTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { feedback = shown }
        feedbackTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { feedback = nil }
        }
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(max(0, seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    // MARK: Controls

    private func toggleControls() {
        controlsVisible.toggle()
        if controlsVisible { keepControls() }
    }

    private func keepControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, engine?.state.isPlaying == true, scrubbing == nil, !showTracks else { return }
            withAnimation(.easeOut(duration: 0.25)) { controlsVisible = false }
        }
    }
}

// MARK: - On-screen controls

private struct MarqueeControls: View {
    let state: PlayerState
    let title: String
    let subtitle: String?
    let visible: Bool
    @Binding var scrubbing: Double?
    let hasTracks: Bool
    let captionsOn: Bool
    let canFloat: Bool
    let hasNext: Bool
    var hasQueue = false
    var nextLabel = "Next Episode"
    let intro: PlexMarker?
    let credits: PlexMarker?
    let onClose: () -> Void
    let onPlayPause: () -> Void
    let onSkip: (Double) -> Void
    let onSeek: (Double) -> Void
    let onTracks: () -> Void
    let onCaptions: () -> Void
    let onFloat: () -> Void
    let onNext: () -> Void
    var onQueue: () -> Void = {}
    let onTouch: () -> Void

    var body: some View {
        ZStack {
            if visible {
                LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    scrubber
                }
                .evenSides(horizontal: 20, vertical: 12)
                .transition(.opacity)
                // In the exact middle, so play and pause appear right where the loading icon was.
                centerButtons
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
            skipButtons
        }
        .animation(.easeOut(duration: 0.2), value: visible)
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 16) {
            Button(action: onClose) {
                Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Marquee.dim).lineLimit(1) }
            }
            Spacer()
            if canFloat {
                Button(action: onFloat) {
                    Image(systemName: "pip.enter").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Picture in picture")
            }
            AirPlayButton().frame(width: 44, height: 44)
            if hasTracks {
                Button(action: onCaptions) {
                    Image(systemName: captionsOn ? "captions.bubble.fill" : "captions.bubble").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel(captionsOn ? "Captions on" : "Captions off")
                Button(action: onTracks) {
                    Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Audio and subtitles")
            }
        }
        .foregroundStyle(.white)
    }

    private var centerButtons: some View {
        HStack(spacing: 56) {
            Button { onSkip(-10) } label: { Image(systemName: "gobackward.10").font(.system(size: 34, weight: .regular)) }
                .accessibilityLabel("Back 10 seconds")
            Button(action: onPlayPause) {
                Group {
                    if state.isBuffering && !state.isPlaying {
                        MiruLoading()
                    } else {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 50))
                    }
                }
                .frame(width: 70, height: 70)
            }
            .accessibilityLabel(state.isPlaying ? "Pause" : "Play")
            Button { onSkip(30) } label: { Image(systemName: "goforward.30").font(.system(size: 34, weight: .regular)) }
                .accessibilityLabel("Forward 30 seconds")
        }
        .foregroundStyle(.white)
    }

    private var scrubber: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(get: { scrubbing ?? state.time }, set: { scrubbing = $0; onTouch() }),
                in: 0...max(1, state.duration),
                onEditingChanged: { editing in
                    if !editing, let target = scrubbing {
                        onSeek(target)
                        scrubbing = nil
                    }
                }
            )
            .tint(Marquee.gold)
            HStack {
                Text(clock(scrubbing ?? state.time))
                Spacer()
                if hasQueue {
                    Button(action: onQueue) {
                        Label("Up Next", systemImage: "list.bullet").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.trailing, hasNext ? 18 : 0)
                }
                if hasNext {
                    Button(action: onNext) {
                        Label(nextLabel, systemImage: "forward.end.fill").font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                }
                if hasQueue || hasNext { Spacer() }
                Text("-" + clock(max(0, state.duration - (scrubbing ?? state.time))))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Marquee.dim)
        }
    }

    /// "Skip Intro" during the intro; "Next Episode" once the credits roll.
    @ViewBuilder
    private var skipButtons: some View {
        let time = state.time * 1000
        let inIntro = intro.map { time >= Double($0.start) && time < Double($0.end) - 1500 } ?? false
        let inCredits = hasNext && (credits.map { time >= Double($0.start) } ?? false)
        if inIntro || inCredits {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        if inIntro, let intro { onSeek(Double(intro.end) / 1000) } else { onNext() }
                    } label: {
                        Label(inIntro ? "Skip Intro" : nextLabel, systemImage: inIntro ? "forward.fill" : "forward.end.fill")
                    }
                    .buttonStyle(MarqueeButtonStyle(prominent: true))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, visible ? 86 : 30)
            .transition(.opacity)
        }
    }

    private func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

/// Subtitles the app draws itself (a separate subtitle file with Apple's player).
private struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = UIColor(Marquee.gold)
        picker.prioritizesVideoDevices = true
        return picker
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

// MARK: - Audio, subtitles and speed

private struct TrackSheet: View {
    let state: PlayerState
    let streams: [SavedTrack]
    let externals: [ExternalSubtitle]
    let chosenExternal: ExternalSubtitle?
    let onAudio: (EngineTrack) -> Void
    let onSubtitle: (EngineTrack) -> Void
    let onExternal: (ExternalSubtitle) -> Void
    let onOff: () -> Void
    let onSpeed: (Float) -> Void
    let captionDelay: Double
    let canNudge: Bool
    let onNudge: (Double?) -> Void
    let captionFixer: CaptionFixer?
    let leveling: Binding<Bool>

    var body: some View {
        NavigationStack {
            List {
                let audio = state.tracks.filter { $0.kind == .audio }
                if !audio.isEmpty {
                    Section("Audio") {
                        ForEach(audio) { track in
                            row(label(for: track), selected: track.selected) { onAudio(track) }
                        }
                    }
                }
                Section("Subtitles") {
                    let embedded = state.tracks.filter { $0.kind == .subtitle && !$0.isExternal }
                    let anyOn = chosenExternal != nil || embedded.contains(where: \.selected)
                    row("Off", selected: !anyOn, action: onOff)
                    ForEach(embedded) { track in
                        row(label(for: track), selected: chosenExternal == nil && track.selected) { onSubtitle(track) }
                    }
                    ForEach(externals) { file in
                        row(file.label + " (file)", selected: chosenExternal == file) { onExternal(file) }
                    }
                    if let captionFixer {
                        NavigationLink {
                            CaptionChoices(fixer: captionFixer)
                        } label: {
                            Label("Wrong captions? Find others", systemImage: "text.magnifyingglass")
                                .foregroundStyle(Marquee.gold)
                        }
                    }
                }
                if canNudge {
                    Section {
                        CaptionTiming(delay: captionDelay, onNudge: onNudge)
                    } header: {
                        Text("Caption Timing")
                    } footer: {
                        Text("Right words, wrong moment? Move them until they match the voices.")
                    }
                }
                Section("Sound") {
                    Toggle("Even Out Volume", isOn: leveling)
                }
                Section("Speed") {
                    Picker("Speed", selection: Binding(get: { state.speed }, set: { onSpeed($0) })) {
                        ForEach(PlaybackSpeed.choices, id: \.self) { Text(PlaybackSpeed.name($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Audio & Subtitles")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(_ text: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(text).foregroundStyle(.white)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Marquee.gold) }
            }
        }
    }

    /// Plex's name for a track when it knows the file ("English (EAC3 5.1)"), else the engine's.
    private func label(for track: EngineTrack) -> String {
        let kind: PlexStream.Kind = track.kind == .audio ? .audio : .subtitle
        if let index = track.fileIndex, let stream = streams.first(where: { $0.kind == kind && $0.index == index }) {
            return stream.label
        }
        return track.title
    }
}
