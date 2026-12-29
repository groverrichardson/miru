import AVFoundation
import SwiftUI

/// Full-screen playback with a few huge buttons.
struct PlayerScreen: View {
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    let request: PlayRequest

    @State private var item: PlexItem?
    @State private var upNext: [PlexItem] = []
    @State private var engine: PlayerEngine?
    @State private var engineID = UUID()
    @State private var usedFallback = false
    @State private var controlsVisible = true
    /// The controls show when the player first opens. After that only a tap brings them up.
    @State private var hasLaunched = false
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing: Double?
    @State private var cantPlay = false
    /// Blocked or taken away since its picture was drawn.
    @State private var gone = false
    @State private var suggestions: [PlexItem] = []
    /// Learning time just started, and this video isn't part of it.
    @State private var learningNote = false
    @State private var showTray = false
    @State private var editingQueue = false
    /// The video was playing when a break began, so it picks up again after.
    @State private var pausedForBreak = false
    /// A show ended while a break was due: what comes next waits until the break is over.
    @State private var waitingForBreak = false
    /// Sliding a finger on the left side for brightness, on the right for volume.
    @State private var levels = KidLevels()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let engine {
                EngineView(engine: engine)
                    .id(engineID)
                    .ignoresSafeArea()
                PlayerGestureLayer(
                    onTap: { if showTray { showTray = false } else { toggleControls() } },
                    onSlide: { side, moved, ended in
                        if showTray { if ended { swiped(moved) } } else { levels.slide(side, moved, ended: ended) }
                    },
                    // Swipe up in the middle for more to watch, down to put it away.
                    onMiddleSlide: { moved, ended in if ended { swiped(moved) } },
                    slack: 24, upright: 1.7, middleFromEdges: true
                )
                .ignoresSafeArea()
                .accessibilityHidden(true)
                PlayerOverlay(
                    state: engine.state,
                    title: item?.familyTitle ?? "",
                    subtitle: episodeLabel,
                    visible: controlsVisible && !showTray,
                    hasNext: !upNext.isEmpty,
                    hasMore: hasDrawer,
                    moreLabel: upNext.isEmpty ? "More to watch" : "Up next",
                    onMore: { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showTray = true } },
                    scrubbing: $scrubbing,
                    onClose: close,
                    onPlayPause: { engine.state.isPlaying ? engine.pause() : engine.play(); keepControls() },
                    onSkip: { delta in engine.seek(to: max(0, min(engine.state.duration, engine.state.time + delta))); keepControls() },
                    onSeek: { engine.seek(to: $0); keepControls() },
                    onNext: playNext,
                    onTouch: keepControls
                )
                if !(controlsVisible && !showTray) {
                    BreakCountdownPill()
                        .padding(.top, 12)
                        .padding(.trailing, 20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(false)
                }
                if showTray {
                    KidQueueTray(
                        upNext: $upNext,
                        suggestions: suggestions,
                        onJump: jumpTo,
                        onPick: pick,
                        onEdit: { editingQueue = true },
                        onClose: { withAnimation(.easeOut(duration: 0.2)) { showTray = false } }
                    )
                    .transition(.move(edge: .bottom))
                }
                if let showing = levels.showing {
                    KidLevelView(showing: showing).transition(.opacity)
                }
                EmptyView()
                .onChange(of: engine.state.didFinish) { _, finished in if finished { finishedPlaying() } }
                .onChange(of: engine.state.failed) { _, failed in if failed { engineFailed() } }
                // A parent's change, however it got here.
                .onChange(of: session.isLearningTime) { holdFromTheNextOne() }
                .onChange(of: session.agesTick) { holdFromTheNextOne() }
                .onChange(of: engine.state.isPlaying) { _, playing in
                    // A slow start can outlast the controls' four seconds, so they count from when it really plays.
                    if playing, controlsVisible { keepControls() }
                    KeepAwake.set("kid-player", playing)
                    report(playing ? .playing : .paused)
                }
            } else if cantPlay {
                VStack(spacing: 20) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 60)).foregroundStyle(Color.sunshine)
                    Text(gone ? "That one isn't here anymore." : "This one won't play right now.").font(.kid(24)).foregroundStyle(.white)
                    Button(action: close) { PictureLabel(symbol: "arrow.left", color: .white, size: 72) }
                        .buttonStyle(BouncyButtonStyle())
                        .accessibilityLabel("Go back")
                }
            } else {
                MiruLoading()
            }
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $editingQueue) {
            KidQueueEditor(upNext: $upNext)
                .breakTakeover()
        }
        .task { await start(request.item, queue: request.upNext) }
        .task(id: engineID) {
            // Tell Plex where we are every 10 seconds so "keep watching" stays right on every device.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if engine?.state.isPlaying == true { report(.playing) }
            }
        }
        .task(id: engineID) {
            // The break clock lets a show that's nearly over finish before the break.
            while !Task.isCancelled {
                BreakClock.shared.watching = engine?.state.isPlaying == true
                // Pressing play from the lock screen or the AirPlay TV doesn't skip a break.
                if BreakClock.shared.onBreak, engine?.state.isPlaying == true {
                    engine?.pause()
                    pausedForBreak = true
                }
                if let state = engine?.state, state.duration > 0 {
                    BreakClock.shared.videoLeft = max(0, state.duration - state.time)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: BreakClock.shared.onBreak) { _, on in breakChanged(on) }
        // Out of the app the iPad has its own brightness. Back in the video, it's the kid's again.
        .onChange(of: phase) { _, now in if now == .active { levels.comeBack() } else { levels.letGo() } }
        .task { await levels.watchSideButtons() }
        .overlay(alignment: .top) {
            if learningNote { LearningPill(until: session.learningEndsText).padding(.top, 22).transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .animation(.easeOut(duration: 0.3), value: learningNote)
        .onDisappear {
            BreakClock.shared.videoLeft = nil
            BreakClock.shared.watching = false
            report(.stopped)
            engine?.shutdown()
            KeepAwake.set("kid-player", false)
            levels.letGo()
        }
    }

    /// A swipe up opens more to watch, a swipe down puts it away.
    private func swiped(_ moved: CGFloat) {
        if moved > 0.09, hasDrawer {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showTray = true }
        } else if moved < -0.09 {
            withAnimation(.easeOut(duration: 0.2)) { showTray = false }
        }
    }

    private var hasDrawer: Bool { !suggestions.isEmpty || !upNext.isEmpty }

    private var episodeLabel: String? {
        guard let item, item.isEpisode else { return nil }
        return item.title
    }

    // MARK: Starting and moving between videos

    private func start(_ wanted: PlexItem, queue: [PlexItem]) async {
        engine?.shutdown()
        engine = nil
        cantPlay = false
        gone = false
        usedFallback = false
        upNext = queue
        // List rows can leave out the file details, so ask for the full record. A tile can also be older
        // than a parent's block.
        guard let full = await session.readyToPlay(wanted) else {
            item = wanted
            gone = true
            cantPlay = true
            return
        }
        item = full
        ScreenClock.shared.nowOn(full)
        loadSuggestions(for: full, hadQueue: !queue.isEmpty)
        guard let url = session.api.directPlayURL(for: full) else {
            cantPlay = true
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        launch(PlayerEngineChoice.make(for: full), url: url, item: full)
    }

    private func launch(_ newEngine: PlayerEngine, url: URL, item: PlexItem) {
        // Start over when it was nearly finished, otherwise pick up where they left off.
        var resume = (item.progress ?? 0) < 0.95 ? Double(item.viewOffset ?? 0) / 1000 : 0
        if let exact = request.startAt, item.ratingKey == request.item.ratingKey { resume = exact }
        engine = newEngine
        engineID = UUID()
        // Kids' shows jump in loudness from one to the next, so the kids' player always levels
        //.
        newEngine.setLeveling(true)
        KidCaptions.lineUp(item, in: newEngine, api: session.api)
        // Reopened in the middle of a break: wait, paused, and play once it's over.
        let onBreak = BreakClock.shared.onBreak
        if onBreak { pausedForBreak = true }
        newEngine.load(url: url, startAt: resume, autoplay: !onBreak)
        if !hasLaunched {
            hasLaunched = true
            keepControls()
        }
    }

    /// Finds more to watch of the same kind. For a YouTube video with nothing queued, those
    /// also become what plays next, unless the parent switched autoplay off.
    private func loadSuggestions(for playing: PlexItem, hadQueue: Bool) {
        suggestions = []
        showTray = false
        Task {
            let found = await Suggestions.load(for: playing, session: session)
            guard item?.ratingKey == playing.ratingKey else { return }
            suggestions = found
            let youtube = Set(await session.youtubeSections().map(\.key))
            if !hadQueue, upNext.isEmpty, session.playsNextVideo,
               Suggestions.kind(of: playing, youtubeSectionKeys: youtube) == .video {
                upNext = found
            }
        }
    }

    /// A kid tapped something waiting in Up next: everything before it is skipped.
    private func jumpTo(_ picked: PlexItem) {
        if ScreenClock.shared.lettingFinish { return close() }
        guard let next = upNext.jump(to: picked) else { return }
        report(.stopped)
        showTray = false
        let rest = upNext
        Task { await start(next, queue: rest) }
    }

    /// A kid picked something from the tray.
    private func pick(_ picked: PlexItem) {
        if ScreenClock.shared.lettingFinish { return close() }
        report(.stopped)
        showTray = false
        Task {
            var queue: [PlexItem] = []
            if !upNext.isEmpty {
                // A playlist or shuffle is going: watch this now, then carry on with it.
                queue = upNext.filter { $0.ratingKey != picked.ratingKey }
            } else if picked.isEpisode, let show = picked.grandparentRatingKey {
                // Keep going through that show afterwards, like starting it from its own page.
                let episodes = session.visible((try? await session.api.episodes(showRatingKey: show)) ?? [])
                queue = Array(episodes.drop { $0.ratingKey != picked.ratingKey }.dropFirst())
            }
            await start(picked, queue: queue)
        }
    }

    private func engineFailed() {
        guard let item, let url = session.api.directPlayURL(for: item) else { return }
        // Apple's player gave up on the file: hand it to the play-everything engine.
        if engine is ApplePlayerEngine, !usedFallback {
            usedFallback = true
            engine?.shutdown()
            launch(MPVPlayerEngine(), url: url, item: item)
        } else {
            engine?.shutdown()
            engine = nil
            cantPlay = true
        }
    }

    private func finishedPlaying() {
        if let item { Task { await session.api.markWatched(item: item) } }
        // Screen time ran out during this show. They got to finish it, and nothing comes after.
        if ScreenClock.shared.lettingFinish { return close() }
        let clock = BreakClock.shared
        if clock.holding || clock.onBreak {
            // That was the show they got to finish. The break comes first, then the next one.
            waitingForBreak = true
            clock.videoLeft = nil
            clock.watching = false
            return
        }
        if upNext.isEmpty { close() } else { playNext() }
    }

    private func breakChanged(_ on: Bool) {
        if on {
            showTray = false
            if engine?.state.isPlaying == true {
                engine?.pause()
                pausedForBreak = true
            }
            // In case the app is closed before the break ends, remember this exact spot.
            if let item, let engine {
                BreakResume.save(BreakResume(profile: session.user.uuid, ratingKey: item.ratingKey,
                                             upNext: upNext.prefix(10).map(\.ratingKey),
                                             seconds: engine.state.time, savedAt: Date()))
            }
        } else if waitingForBreak {
            BreakResume.clear()
            waitingForBreak = false
            if upNext.isEmpty { close() } else { playNext() }
        } else if pausedForBreak {
            BreakResume.clear()
            pausedForBreak = false
            engine?.play()
        }
    }

    private func playNext() {
        guard !upNext.isEmpty else { return }
        if ScreenClock.shared.lettingFinish { return close() }
        // Learning time or a block may have come on since the list was made.
        upNext = session.visible(upNext)
        guard !upNext.isEmpty else { return close() }
        report(.stopped)
        let next = upNext.removeFirst()
        let rest = upNext
        Task { await start(next, queue: rest) }
    }

    /// A parent changed something while this was on. The video that's running plays to its end, and from the next
    /// thing on the new setting holds.
    private func holdFromTheNextOne() {
        guard session.isKid else { return }
        upNext = session.visible(upNext)
        suggestions = session.visible(suggestions)
        guard session.isLearningTime, let item, session.visible([item]).isEmpty else { return }
        learningNote = true
        Task {
            try? await Task.sleep(for: .seconds(10))
            learningNote = false
        }
    }

    private func close() {
        BreakResume.clear()
        dismiss()
    }

    private func report(_ state: PlexServerAPI.PlaybackState) {
        guard let item, let engine, engine.state.duration > 0 else { return }
        let time = Int(engine.state.time * 1000)
        let duration = Int(engine.state.duration * 1000)
        Task { await session.api.reportProgress(item: item, state: state, timeMs: time, durationMs: duration) }
    }

    // MARK: Controls showing and hiding

    private func toggleControls() {
        if controlsVisible {
            withAnimation(.easeOut(duration: 0.2)) { controlsVisible = false }
        } else {
            keepControls()
        }
    }

    private func keepControls() {
        withAnimation(.easeOut(duration: 0.2)) { controlsVisible = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, engine?.state.isPlaying == true, scrubbing == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { controlsVisible = false }
        }
    }
}

private struct PlayerOverlay: View {
    let state: PlayerState
    let title: String
    let subtitle: String?
    let visible: Bool
    let hasNext: Bool
    var hasMore = false
    var moreLabel = "More to watch"
    var onMore: () -> Void = {}
    @Binding var scrubbing: Double?
    let onClose: () -> Void
    let onPlayPause: () -> Void
    let onSkip: (Double) -> Void
    let onSeek: (Double) -> Void
    let onNext: () -> Void
    let onTouch: () -> Void

    var body: some View {
        ZStack {
            if state.isBuffering && !visible {
                MiruLoading()
            }
            if visible {
                Color.black.opacity(0.45).ignoresSafeArea().allowsHitTesting(false)
                VStack {
                    HStack(alignment: .top, spacing: 16) {
                        roundButton("xmark", size: 64, label: "Stop watching", action: onClose)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).font(.kid(24)).foregroundStyle(.white).lineLimit(1)
                            if let subtitle {
                                Text(subtitle).font(.kid(16, .semibold)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                            }
                        }
                        .padding(.top, 8)
                        Spacer()
                        BreakCountdownPill().padding(.top, 14)
                        if hasNext {
                            roundButton("forward.end.fill", size: 64, label: "Next", action: onNext)
                        }
                    }
                    Spacer()
                    HStack(spacing: 44) {
                        roundButton("gobackward.10", size: 84, label: "Back 10 seconds") { onSkip(-10) }
                        Button(action: onPlayPause) {
                            ZStack {
                                Circle().fill(Color.sunshine).frame(width: 128, height: 128)
                                if state.isBuffering {
                                    ProgressView().controlSize(.large).tint(Color.ink)
                                } else {
                                    Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 58, weight: .heavy))
                                        .foregroundStyle(Color.ink)
                                }
                            }
                        }
                        .buttonStyle(BouncyButtonStyle())
                        .accessibilityLabel(state.isPlaying ? "Pause" : "Play")
                        roundButton("goforward.10", size: 84, label: "Forward 10 seconds") { onSkip(10) }
                    }
                    Spacer()
                    if hasMore {
                        Button(action: onMore) {
                            HStack(spacing: 8) {
                                Image(systemName: "chevron.up")
                                Image(systemName: moreLabel == "Up next" ? "list.bullet" : "square.grid.2x2.fill")
                            }
                            .font(.system(size: 24, weight: .heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(.white.opacity(0.22)))
                        }
                        .buttonStyle(BouncyButtonStyle())
                        .accessibilityLabel(moreLabel)
                        .padding(.bottom, 6)
                    }
                    HStack(spacing: 14) {
                        Text(Self.clock(scrubbing ?? state.time))
                        Slider(
                            value: Binding(get: { scrubbing ?? state.time }, set: { scrubbing = $0; onTouch() }),
                            in: 0...max(state.duration, 1)
                        ) { editing in
                            if !editing, let target = scrubbing {
                                onSeek(target)
                                scrubbing = nil
                            }
                        }
                        .tint(Color.sunshine)
                        .accessibilityLabel("Position")
                        Text(Self.clock(state.duration))
                    }
                    .font(.kid(16, .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                            }
                .evenSides(horizontal: 24, vertical: 18)
                .transition(.opacity)
            }
        }
    }

    private func roundButton(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(.white.opacity(0.22)))
        }
        .buttonStyle(BouncyButtonStyle())
        .accessibilityLabel(label)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}
