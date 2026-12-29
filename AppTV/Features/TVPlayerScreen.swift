import AVFoundation
import SwiftUI

/// Full-screen playback driven by the remote.
///   Click or Play/Pause: pause and play.   Left / Right: back or forward 10 seconds.
///   Hold left or right: rewind or fast-forward, faster the longer it's held.
///   Up: start over.   Down: more to watch.   Back: leave.
/// On movie night a movie started from the beginning gets the movie-night video first,
/// with one click to skip it.
struct TVPlayerScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Session.self) private var session
    let request: PlayRequest
    /// Closes the player. It sits over the tabs rather than in a full-screen presentation,
    /// because tvOS closes those on Back before the player can put the tray away first.
    let onClose: () -> Void

    private enum Focus: Hashable {
        case surface
        case tray(String)
        case trayPart(String)
        case restart
    }

    @State private var item: PlexItem?
    @State private var upNext: [PlexItem] = []
    /// Where the title that opened the player was asked to start. The ones after it go by where they were left.
    @State private var exactStart: Double?
    @State private var engine: PlayerEngine?
    @State private var engineID = UUID()
    @State private var usedFallback = false
    @State private var controlsVisible = true
    /// The controls show when the player first opens. After that only the remote brings them up.
    @State private var hasLaunched = false
    @State private var hideTask: Task<Void, Never>?
    @State private var cantPlay = false
    /// Blocked or taken away since its picture was drawn.
    @State private var gone = false
    /// Learning time just started, and this video isn't part of it.
    @State private var learningNote = false
    @State private var suggestions: [PlexItem] = []
    @State private var showTray = false
    /// True while the movie-night video is on screen ahead of the movie.
    @State private var inPreroll = false
    /// When that video's "Skip to the movie" is up.
    @State private var skip = SkipButton()
    @FocusState private var focus: Focus?
    @State private var scan = RemoteScan()
    /// The "Start over" button is up, after a press of up.
    @State private var showRestart = false

    /// The tray's two parts: what's lined up next, and other things of the same kind.
    private enum TrayPart: String { case upNext, more }
    @State private var trayPart: TrayPart = .more
    /// The phone remote's hold on this player, so leaving only lets go of our own.
    @State private var remoteID: UUID?

    /// Suggestions that aren't already lined up.
    private var more: [PlexItem] {
        suggestions.filter { item in !upNext.contains { $0.ratingKey == item.ratingKey } }
    }

    private var trayItems: [PlexItem] { trayPart == .upNext ? upNext : more }
    private var hasDrawer: Bool { !upNext.isEmpty || !more.isEmpty }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let engine {
                EngineView(engine: engine)
                    .id(engineID)
                    .ignoresSafeArea()
                TVPlayerOverlay(
                    state: engine.state,
                    title: item?.familyTitle ?? "",
                    subtitle: episodeLabel,
                    visible: controlsVisible && !showTray,
                    inPreroll: inPreroll,
                    skipShown: skip.shown,
                    hasMore: hasDrawer,
                    scan: scan
                )
            }
            TVRemotePresses { direction, down in pressed(direction, down: down) }
                .frame(width: 0, height: 0)
            TVTouchScrub(
                onDrag: { x, y, speed in
                    guard engine != nil, !inPreroll, !showTray, !showRestart, !cantPlay else { return }
                    scan.dragged(x: x, y: y, speed: speed)
                },
                onEnd: { scan.dragEnded() }
            )
            .frame(width: 0, height: 0)
            // One invisible button takes every press, from the first moment (so Back works
            // while a video is still loading) until the tray or the "won't play" page needs the remote.
            Button(action: clicked) {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(TVSurfaceStyle())
            .focused($focus, equals: .surface)
            .disabled(showTray || cantPlay || showRestart)
            .onMoveCommand(perform: moved)
            .ignoresSafeArea()
            .accessibilityLabel(inPreroll ? "Skip to the movie" : "Play or pause")
            if engine != nil, showRestart, !showTray { restartButton }
            if engine != nil, showTray { tray.transition(.move(edge: .bottom)) }
            if engine == nil, cantPlay {
                VStack(spacing: 30) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 100)).foregroundStyle(Color.sunshine)
                    Text(gone ? "That one isn't here anymore." : "This one won't play right now.").font(.kid(48)).foregroundStyle(.white)
                    TVPill(symbol: "arrow.left", label: "Go back", color: .sunshine) { onClose() }
                }
            } else if engine == nil {
                MiruLoading()
            }
        }
        .onPlayPauseCommand(perform: togglePlay)
        .onExitCommand(perform: back)
        .onChange(of: engine?.state.didFinish ?? false) { _, finished in if finished { finishedPlaying() } }
        .onChange(of: engine?.state.failed ?? false) { _, failed in if failed { engineFailed() } }
        // A parent's change, however it got here.
        .onChange(of: session.isLearningTime) { holdFromTheNextOne() }
        .onChange(of: session.agesTick) { holdFromTheNextOne() }
        .onChange(of: engine?.state.isPlaying ?? false) { _, playing in
            UIApplication.shared.isIdleTimerDisabled = playing
            report(playing ? .playing : .paused)
            // A slow start can outlast the controls' five seconds, so they count from when it really plays.
            if playing, controlsVisible { keepControls() }
            if playing, inPreroll { skip.playing() }
        }
        .task {
            // The tabs underneath let go of the remote a moment after this layer appears.
            Task { @MainActor in
                for _ in 0..<10 where focus == nil {
                    focus = .surface
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let remote = remoteTarget()
            remoteID = remote.id
            RemoteHost.shared.target = remote
            await start(request.item, queue: request.upNext, allowPreroll: true)
        }
        .defaultFocus($focus, .surface)
        .task(id: engineID) {
            scan.attach(engine)
            scan.onActivity = { keepControls() }
            focus = .surface
            // Tell Plex where we are every 10 seconds so "keep watching" stays right on every device.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if engine?.state.isPlaying == true { report(.playing) }
            }
        }
        // If the remote ever wanders off the player (to the tabs underneath, say), every button
        // but play/pause would seem dead. Bring it straight back.
        .onChange(of: focus) { _, now in
            if now == nil, !showTray, !showRestart, !cantPlay { refocus() }
        }
        .overlay(alignment: .top) {
            if learningNote { TVLearningBanner(until: session.learningEndsText).padding(.top, 50).transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .animation(.easeOut(duration: 0.3), value: learningNote)
        .onDisappear {
            if RemoteHost.shared.target?.id == remoteID { RemoteHost.shared.target = nil }
            scan.cancel()
            report(.stopped)
            engine?.shutdown()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var episodeLabel: String? {
        guard let item, item.isEpisode else { return nil }
        return item.title
    }

    // MARK: The remote

    private func clicked() {
        if inPreroll {
            if skip.clicked() { startFeature() }
        } else if scan.isScrubbing {
            scan.commitScrub()
        } else {
            togglePlay()
        }
    }

    private func togglePlay() {
        guard let engine else { return }
        if scan.isScrubbing {
            scan.commitScrub()
            return
        }
        if engine.state.isPlaying { engine.pause() } else { engine.play() }
        if inPreroll { skip.show() }
        keepControls()
    }

    private func moved(_ direction: MoveCommandDirection) {
        if inPreroll { skip.show() }
        guard let engine, !inPreroll else { return }
        // A scrub's swipe is the scrub's, not a 10-second jump or the tray.
        guard !scan.touchOwnsMoves else {
            keepControls()
            return
        }
        // A brush of the touch pad counts as a move, so the first one only wakes the controls.
        guard controlsVisible else {
            keepControls()
            return
        }
        switch direction {
        case .left:
            // A click on the clickpad is handled by its press (so a hold can rewind). A swipe jumps here.
            if !scan.handlesMoves { scan.jump(.back) }
        case .right:
            if !scan.handlesMoves { scan.jump(.forward) }
        case .up:
            openRestart()
        case .down:
            openTray()
        default:
            keepControls()
        }
    }

    private func back() {
        if scan.isScrubbing { scan.cancelScrub(); return }
        if showRestart { closeRestart() } else if showTray { closeTray() } else { onClose() }
    }

    /// A left or right press on the clickpad, going down or coming up.
    private func pressed(_ direction: RemoteScan.Direction, down: Bool) {
        if inPreroll, down { skip.show() }
        guard engine != nil, !inPreroll, !showTray, !showRestart, !cantPlay else {
            if !down { scan.pressEnded(direction) }
            return
        }
        // The first touch only wakes the controls, the same as a move.
        if down, !controlsVisible, !scan.isScanning {
            keepControls()
        }
        if down { scan.pressBegan(direction) } else { scan.pressEnded(direction) }
    }

    private func openRestart() {
        guard let engine, engine.state.time > 5 else { keepControls(); return }
        withAnimation(.easeOut(duration: 0.2)) { showRestart = true }
        focus = .restart
        keepControls()
    }

    private func closeRestart() {
        withAnimation(.easeOut(duration: 0.2)) { showRestart = false }
        refocus()
        keepControls()
    }

    /// Hands the remote back to the video. The surface is still switched off for a moment
    /// after the tray or Start over closes, so keep trying until focus lands.
    private func refocus() {
        Task { @MainActor in
            for _ in 0..<10 {
                focus = .surface
                try? await Task.sleep(for: .milliseconds(60))
                if focus == .surface { return }
            }
        }
    }

    /// Sits at the top of the screen after a press of up. Click it to go back to the very beginning.
    private var restartButton: some View {
        VStack {
            Button {
                scan.restart()
                closeRestart()
            } label: {
                TVPicture(symbol: "arrow.counterclockwise", color: .sunshine, size: 110)
            }
            .buttonStyle(TVFocusStyle(corner: 55))
            .focused($focus, equals: .restart)
            .onMoveCommand { direction in if direction == .down { closeRestart() } }
            .accessibilityLabel("Start from the beginning")
            Spacer()
        }
        .padding(.top, 150)
        .transition(.opacity)
    }

    private func openTray() {
        guard hasDrawer else { return }
        trayPart = upNext.isEmpty ? .more : .upNext
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showTray = true }
        focus = trayItems.first.map { .tray($0.id) }
    }

    private func closeTray() {
        withAnimation(.easeOut(duration: 0.2)) { showTray = false }
        refocus()
        keepControls()
    }

    private var tray: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 24) {
                    if !upNext.isEmpty { partButton("Up next", "list.bullet", count: upNext.count, .upNext) }
                    if !more.isEmpty { partButton("More to watch", "square.grid.2x2.fill", .more) }
                    if trayPart == .upNext, upNext.count > 1 {
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { upNext.shuffle() }
                        } label: {
                            Image(systemName: "shuffle").font(.system(size: 30, weight: .heavy))
                        }
                        .accessibilityLabel("Mix up")
                        .onMoveCommand { direction in if direction == .up { closeTray() } }
                    }
                }
                .padding(.horizontal, TV.side)
                .focusSection()
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: TV.gap) {
                        ForEach(Array(trayItems.enumerated()), id: \.element.id) { index, option in
                            VStack(alignment: .leading, spacing: 20) {
                                Button { trayPart == .upNext ? jumpTo(option) : pick(option) } label: {
                                    TVWidePicture(item: option, isVideo: option.isMovie, number: trayPart == .upNext ? index + 1 : nil)
                                }
                                .buttonStyle(TVFocusStyle())
                                .focused($focus, equals: .tray(option.id))
                                .contextMenu { trayMenu(option, index: index) }
                                .accessibilityLabel(trayPart == .upNext ? "Number \(index + 1), \(option.familyTitle)" : "Play \(option.familyTitle)")
                                Text(option.isEpisode ? "\(option.familyTitle): \(option.title)" : option.familyTitle)
                                    .font(.kid(26, .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                    .frame(width: TV.wide, alignment: .topLeading)
                            }
                        }
                    }
                    .padding(.horizontal, TV.side)
                    .padding(.vertical, 28)
                }
                .scrollClipDisabled()
                .frame(height: TV.wide * 9 / 16 + 150)
                .focusSection()
            }
            .padding(.top, 30)
            .padding(.bottom, 30)
            .background(
                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.85), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
        }
        .focusSection()
    }

    private func partButton(_ title: String, _ symbol: String, count: Int? = nil, _ part: TrayPart) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.2)) { trayPart = part }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                if let count { Text("\(count)") }
            }
            .font(.kid(32, trayPart == part ? .heavy : .semibold))
            .foregroundStyle(.white)
        }
        .accessibilityLabel(title)
        .focused($focus, equals: .trayPart(part.rawValue))
        .overlay(alignment: .bottom) {
            if trayPart == part { Capsule().fill(Color.sunshine).frame(height: 5).offset(y: 14) }
        }
        // Up from the top of the tray puts it away.
        .onMoveCommand { direction in if direction == .up { closeTray() } }
    }

    @ViewBuilder
    private func trayMenu(_ option: PlexItem, index: Int) -> some View {
        if trayPart == .upNext {
            Button("Watch now", systemImage: "play.fill") { jumpTo(option) }
            if index > 0 {
                Button("Watch next", systemImage: "arrow.up.to.line") { withAnimation { upNext.playNext(option) } }
                Button("Move earlier", systemImage: "arrow.left") { move(option, from: index, by: -1) }
            }
            if index < upNext.count - 1 {
                Button("Move later", systemImage: "arrow.right") { move(option, from: index, by: 1) }
            }
            Button("Take out", systemImage: "minus.circle", role: .destructive) {
                withAnimation { upNext.removeAll { $0.ratingKey == option.ratingKey } }
                if upNext.isEmpty { trayPart = .more }
            }
        } else {
            Button("Watch now", systemImage: "play.fill") { pick(option) }
            Button("Watch next", systemImage: "text.line.first.and.arrowtriangle.forward") { withAnimation { upNext.playNext(option) } }
            Button("Add to Up next", systemImage: "text.append") { withAnimation { upNext.addToQueue(option) } }
        }
    }

    /// The TV's way to change the order: one spot at a time from the long-press menu, with the
    /// highlight staying on the moved video so pressing again keeps moving it.
    private func move(_ option: PlexItem, from index: Int, by step: Int) {
        let target = index + step
        guard upNext.indices.contains(index), upNext.indices.contains(target) else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { upNext.swapAt(index, target) }
        focus = .tray(option.id)
    }

    /// A kid clicked something waiting in Up next: everything before it is skipped.
    private func jumpTo(_ picked: PlexItem) {
        guard let next = upNext.jump(to: picked) else { return }
        report(.stopped)
        showTray = false
        let rest = upNext
        Task { await start(next, queue: rest, allowPreroll: false) }
    }

    // MARK: The phone remote

    private func remoteTarget() -> RemoteTarget {
        RemoteTarget(snapshot: {
            var state = RemoteState()
            guard let item else { return state }
            state.mode = .video
            state.item = RemoteItem(item)
            if let engine, !inPreroll {
                state.position = Int(engine.state.time)
                state.duration = Int(engine.state.duration)
                state.playing = engine.state.isPlaying
            }
            state.queue = upNext.prefix(100).map(RemoteItem.init)
            return state
        }, perform: { command in await remoteCommand(command) })
    }

    /// A grown-up's phone asked for something. The kid's own rules decide what can play.
    private func remoteCommand(_ command: RemoteCommand) async -> String? {
        switch command {
        case .stop:
            onClose()
        case .next:
            guard !upNext.isEmpty else { return "Nothing is up next" }
            showTray = false
            playNext()
        case .playItem(let key):
            let found = await RemoteHost.resolve(key, session: session)
            guard let picked = found.item else { return found.error }
            let line = await RemoteHost.lineUp(picked, session: session)
            guard let first = line.first else { return "Nothing there to play" }
            report(.stopped)
            showTray = false
            await start(first, queue: Array(line.dropFirst()), allowPreroll: false)
        case .queueAdd(let key, let next):
            let found = await RemoteHost.resolve(key, session: session)
            guard let picked = found.item else { return found.error }
            let titles = await RemoteHost.titlesToAdd(picked, session: session)
            guard !titles.isEmpty else { return RemoteHost.cantAdd(picked) }
            withAnimation { if next { upNext.playNext(contentsOf: titles) } else { upNext.addToQueue(contentsOf: titles) } }
        case .queueMove, .queueRemove:
            var queue = upNext
            if let error = RemoteHost.edit(&queue, command) { return error }
            withAnimation { upNext = queue }
        case .channelUp, .channelDown, .tune:
            return "Live TV is on grown-up profiles"
        default:
            guard let engine else { return "Still getting it ready" }
            scan.cancel()
            _ = RemoteHost.seek(engine, command)
            keepControls()
        }
        return nil
    }

    // MARK: Starting and moving between videos

    private func resumePoint(_ item: PlexItem) -> Double {
        if let exactStart { return exactStart }
        // Start over when it was nearly finished, otherwise pick up where they left off.
        return (item.progress ?? 0) < 0.95 ? Double(item.viewOffset ?? 0) / 1000 : 0
    }

    private func start(_ wanted: PlexItem, queue: [PlexItem], allowPreroll: Bool) async {
        scan.cancel()
        showRestart = false
        engine?.shutdown()
        engine = nil
        cantPlay = false
        gone = false
        usedFallback = false
        inPreroll = false
        exactStart = allowPreroll ? request.startAt : nil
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
        loadSuggestions(for: full, hadQueue: !queue.isEmpty)
        guard session.api.directPlayURL(for: full) != nil else {
            cantPlay = true
            return
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if allowPreroll, let clip = await prerollClip(before: full) {
            inPreroll = true
            launch(PlayerEngineChoice.make(for: clip.item), url: clip.url, startAt: 0)
        } else {
            startFeature()
        }
    }

    /// Tonight's movie-night video, when there is one and this is a movie starting from the top.
    private func prerollClip(before movie: PlexItem) async -> MovieNight.Show? {
        let youtube = Set(await session.youtubeSections().map(\.key))
        let isYouTube = Suggestions.kind(of: movie, youtubeSectionKeys: youtube) == .video
        guard Preroll.applies(to: movie, resumeAt: resumePoint(movie), isYouTube: isYouTube) else { return nil }
        return await MovieNight.shared.show(model)
    }

    /// Plays the thing the kid picked. Also what "skip" and the end of the pre-roll lead to.
    private func startFeature() {
        engine?.shutdown()
        // The movie after the pre-roll counts as opening the player, so its controls show once.
        if inPreroll { hasLaunched = false }
        inPreroll = false
        guard let item, let url = session.api.directPlayURL(for: item) else {
            engine = nil
            cantPlay = true
            return
        }
        launch(PlayerEngineChoice.make(for: item), url: url, startAt: resumePoint(item))
    }

    private func launch(_ newEngine: PlayerEngine, url: URL, startAt seconds: Double) {
        engine = newEngine
        engineID = UUID()
        // Kids' shows jump in loudness from one to the next, so the kids' player always levels
        //.
        newEngine.setLeveling(true)
        if !inPreroll, let item { KidCaptions.lineUp(item, in: newEngine, api: session.api) }
        newEngine.load(url: url, startAt: seconds)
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
            let youtube = Set(await session.youtubeSections().map(\.key))
            if !hadQueue, upNext.isEmpty, session.playsNextVideo,
               Suggestions.kind(of: playing, youtubeSectionKeys: youtube) == .video {
                upNext = found
                suggestions = Array(found.dropFirst())
            } else {
                suggestions = found
            }
        }
    }

    /// A kid picked something from the tray.
    private func pick(_ picked: PlexItem) {
        if picked.id == upNext.first?.id {
            showTray = false
            playNext()
            return
        }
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
            await start(picked, queue: queue, allowPreroll: false)
        }
    }

    private func engineFailed() {
        // A pre-roll that won't play should never stand between a kid and the movie.
        if inPreroll {
            startFeature()
            return
        }
        guard let item, let url = session.api.directPlayURL(for: item) else { return }
        // Apple's player gave up on the file: hand it to the play-everything engine.
        if engine is ApplePlayerEngine, !usedFallback {
            usedFallback = true
            engine?.shutdown()
            launch(MPVPlayerEngine(), url: url, startAt: resumePoint(item))
        } else {
            engine?.shutdown()
            engine = nil
            cantPlay = true
        }
    }

    private func finishedPlaying() {
        if inPreroll {
            startFeature()
            return
        }
        if let item { Task { await session.api.markWatched(item: item) } }
        if upNext.isEmpty { onClose() } else { playNext() }
    }

    /// A parent changed something while this was on. The video that's running plays to its end, and from the next
    /// thing on the new setting holds.
    private func holdFromTheNextOne() {
        guard session.isKid, !inPreroll else { return }
        upNext = session.visible(upNext)
        suggestions = session.visible(suggestions)
        guard session.isLearningTime, let item, session.visible([item]).isEmpty else { return }
        learningNote = true
        Task {
            try? await Task.sleep(for: .seconds(10))
            learningNote = false
        }
    }

    private func playNext() {
        guard !upNext.isEmpty else { return }
        upNext = session.visible(upNext)
        guard !upNext.isEmpty else { return onClose() }
        report(.stopped)
        let next = upNext.removeFirst()
        let rest = upNext
        Task { await start(next, queue: rest, allowPreroll: false) }
    }

    private func report(_ state: PlexServerAPI.PlaybackState) {
        // The pre-roll is not something to keep watching later.
        guard !inPreroll, let item, let engine, engine.state.duration > 0 else { return }
        let time = Int(engine.state.time * 1000)
        let duration = Int(engine.state.duration * 1000)
        Task { await session.api.reportProgress(item: item, state: state, timeMs: time, durationMs: duration) }
    }

    private func keepControls() {
        withAnimation(.easeOut(duration: 0.2)) { controlsVisible = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, engine?.state.isPlaying == true, !scan.isScanning, !showRestart else { return }
            withAnimation(.easeOut(duration: 0.3)) { controlsVisible = false }
        }
    }
}

/// The surface button draws nothing of its own.
struct TVSurfaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// What is drawn over the video. Nothing here takes focus; it only shows what the remote will do.
private struct TVPlayerOverlay: View {
    let state: PlayerState
    let title: String
    let subtitle: String?
    let visible: Bool
    let inPreroll: Bool
    let skipShown: Bool
    let hasMore: Bool
    let scan: RemoteScan

    /// Where the bar and clock point: the landing spot while rewinding or fast-forwarding.
    private var shownTime: Double { scan.showsTarget ? scan.target : state.time }

    var body: some View {
        ZStack {
            if inPreroll {
                TVSkipToMovieBadge(shown: skipShown, buffering: state.isBuffering)
            } else if visible {
                LinearGradient(colors: [.black.opacity(0.6), .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                controls.transition(.opacity)
            } else if state.isBuffering {
                MiruLoading()
            }
        }
        .allowsHitTesting(false)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.kid(48)).foregroundStyle(.white).lineLimit(1)
            if let subtitle {
                Text(subtitle).font(.kid(30, .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            }
            Spacer()
            HStack {
                Spacer()
                ZStack {
                    Circle().fill(Color.sunshine).frame(width: 190, height: 190)
                    if let direction = scan.direction {
                        VStack(spacing: 4) {
                            Image(systemName: direction == .back ? "backward.fill" : "forward.fill")
                                .font(.system(size: 70, weight: .heavy))
                            Text(scan.speedLabel).font(.kid(34))
                        }
                        .foregroundStyle(Color.ink)
                    } else if state.isBuffering {
                        ProgressView().controlSize(.large).tint(Color.ink)
                    } else {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 86, weight: .heavy))
                            .foregroundStyle(Color.ink)
                    }
                }
                Spacer()
            }
            Spacer()
            HStack(spacing: 26) {
                if scan.isScrubbing {
                    hint("checkmark", "play.fill")
                    hint("arrow.uturn.backward", "xmark")
                } else {
                    // Paused, the row has room for one more, so sliding takes the place of holding.
                    if state.isPlaying {
                        hint("arrow.left", "backward.fill")
                        hint("arrow.right", "forward.fill")
                    } else {
                        hint("hand.draw.fill", "arrow.left.and.right")
                    }
                    if state.time > 5 { hint("arrow.up", "arrow.counterclockwise") }
                    if hasMore { hint("arrow.down", "square.grid.2x2.fill") }
                }
            }
            .padding(.bottom, 22)
            HStack(spacing: 22) {
                Text(Self.clock(shownTime))
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.3))
                        Capsule().fill(Color.sunshine)
                            .frame(width: max(14, proxy.size.width * (state.duration > 0 ? min(1, shownTime / state.duration) : 0)))
                    }
                }
                .frame(height: 14)
                Text(Self.clock(state.duration))
            }
            .font(.kid(30, .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
        }
        .padding(.horizontal, TV.side)
        .padding(.vertical, 60)
    }

    /// What to press, and a picture of what it does.
    private func hint(_ symbol: String, _ does: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .heavy))
                .foregroundStyle(Color.ink)
                .frame(width: 46, height: 46)
                .background(Circle().fill(.white))
            Image(systemName: does)
        }
        .font(.system(size: 28, weight: .heavy))
        .foregroundStyle(.white)
        .padding(.trailing, 22)
        .padding(.leading, 8)
        .padding(.vertical, 8)
        .background(Capsule().fill(.white.opacity(0.2)))
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

/// "Skip to the movie", in the corner for a few seconds while the movie night show plays.
struct TVSkipToMovieBadge: View {
    let shown: Bool
    let buffering: Bool

    var body: some View {
        VStack {
            Spacer()
            HStack {
                if buffering { ProgressView().tint(.white) }
                Spacer()
                HStack(spacing: 16) {
                    Image(systemName: "forward.end.fill")
                    Text("Skip to the movie")
                }
                .font(.kid(34))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 40)
                .padding(.vertical, 22)
                .background(Capsule().fill(Color.sunshine))
                .overlay(Capsule().stroke(.white, lineWidth: 5))
                .shadow(color: .black.opacity(0.6), radius: 18, y: 8)
                .opacity(shown ? 1 : 0)
            }
        }
        .padding(.horizontal, TV.side)
        .padding(.bottom, 60)
    }
}
