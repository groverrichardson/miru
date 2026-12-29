import AVFoundation
import AVKit
import SwiftUI

/// Watching a channel. It plays the library's own files on the guide's clock, so tuning in
/// lands mid-show at the right second. The next piece is loaded in the background and
/// swapped in the moment the current one ends, so there's no loading pause between shows
/// and ads. Leaves no watch history. Swipe sideways to change channel.
struct LivePlayer: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var guide
    @Environment(\.dismiss) private var dismiss
    let startChannel: LiveChannel

    @State private var channel: LiveChannel?
    @State private var program: LiveProgram?
    @State private var segments: [LiveSegment] = []
    @State private var current: LiveSegment?
    @State private var engine: PlayerEngine?
    @State private var engineID = UUID()
    /// The next piece, already loaded and paused, waiting to take over.
    @State private var standby: (id: UUID, segment: LiveSegment, engine: PlayerEngine)?
    @State private var controlsVisible = true
    /// Set when you open the player or change channel, so the controls show once the picture arrives.
    /// The next show or ad starting on its own leaves them hidden.
    @State private var showControlsWhenPictureArrives = true
    @State private var hideTask: Task<Void, Never>?
    @State private var offAir = false
    @State private var showGuide = false
    @State private var feedback: GestureFeedback?
    @State private var slideStartVolume: Float?
    @State private var slideStartBrightness: CGFloat?
    @State private var brightnessBefore: CGFloat?
    @State private var tuneTask: Task<Void, Never>?
    /// Times the player for the channel you're on was started over because its picture never came.
    @State private var restarts = 0
    @State private var watch = PictureWatch()
    @State private var watchedEngine: UUID?
    /// When the playing piece's picture was first shown, to check a few seconds later that it really is.
    @State private var shownAt: Date?
    /// When the picture went missing while the sound kept playing. A blip (a seek, a rebuffer) clears
    /// itself; only a picture missing for a few seconds in a row counts as black.
    @State private var blackSince: Date?
    /// How far a channel swipe has moved the picture.
    @State private var dragY: CGFloat = 0
    /// The engine whose picture is up. Until then only the channel card shows, with no controls on top.
    @State private var shownEngine: UUID?
    /// The Plex rewrap under way for picture in picture, if any, so it can be stopped.
    @State private var repackSession: String?
    /// The piece that just finished, kept on screen until the next one has started moving.
    @State private var outgoing: (id: UUID, engine: PlayerEngine)?

    private var videoLayers: [(id: UUID, engine: PlayerEngine)] {
        var layers: [(id: UUID, engine: PlayerEngine)] = []
        // The next piece gets ready behind the one that's playing, on the real screen at its real
        // size. Made ready off screen, it took over with sound and no picture.
        if let standby { layers.append((standby.id, standby.engine)) }
        if let outgoing { layers.append(outgoing) }
        if let engine { layers.append((engineID, engine)) }
        return layers
    }

    /// Between two pieces on the same channel, with the old picture still up.
    private var handingOver: Bool { outgoing != nil }
    @State private var captionsOn = false
    @State private var captions = LiveCaptions()

    /// The player's size, which picks the poster or the wide picture for the channels beside this one.
    @State private var screenSize = CGSize.zero
    @State private var fullPicturesTask: Task<Void, Never>?

    /// True from tuning in until the video's first frames are playing.
    private var loading: Bool { !offAir && (engine == nil || shownEngine != engineID) }

    var body: some View {
        GeometryReader { screen in
        ZStack {
            Color.black.ignoresSafeArea()
            // What's on, as a picture, while the video gets going (and as the page you swipe to).
            if let channel {
                ChannelCard(channel: channel, program: program)
                    .offset(y: dragY)
                    .ignoresSafeArea()
            }
            // The show that just ended stays up underneath until the next one is moving, then the
            // next fades in over it: no black gap. Same identity as it moves down a layer, so it isn't rebuilt.
            ForEach(videoLayers, id: \.id) { layer in
                EngineView(engine: layer.engine)
                    .opacity(layer.id == engineID && loading ? 0 : 1)
                    .animation(.easeOut(duration: 0.3), value: loading)
                    .offset(y: dragY)
                    .ignoresSafeArea()
            }
            // The neighbor channel slides in behind your finger, like a feed.
            if dragY < 0, let next = neighbor(1) {
                ChannelCard(channel: next, program: guide.data.program(on: next.id, at: Date()))
                    .offset(y: screen.size.height + dragY)
                    .ignoresSafeArea()
            } else if dragY > 0, let previous = neighbor(-1) {
                ChannelCard(channel: previous, program: guide.data.program(on: previous.id, at: Date()))
                    .offset(y: dragY - screen.size.height)
                    .ignoresSafeArea()
            }
            PlayerGestureLayer(
                onTap: toggleControls,
                onJump: { _ in },
                onHold: { _, _ in },
                onSlide: { side, moved, ended in slide(side, moved, ended) },
                onSwipe: nil,
                onMiddleSlide: { moved, ended in drag(moved, ended, height: screen.size.height) }
            )
            .ignoresSafeArea()
            if !captions.cues.isEmpty, let engine, !loading, dragY == 0 {
                SubtitleOverlay(state: engine.state, cues: captions.cues, raised: controlsVisible, note: captions.note)
            }
            if let feedback {
                GestureFeedbackView(feedback: feedback, time: "").transition(.opacity).allowsHitTesting(false)
            }
            if offAir {
                VStack(spacing: 12) {
                    Image(systemName: "tv.slash").font(.system(size: 44)).foregroundStyle(Marquee.gold)
                    Text("This one isn't in the library").font(.headline).foregroundStyle(.white)
                    Text("Swipe up or down for another channel.").font(.subheadline).foregroundStyle(Marquee.dim)
                }
                .allowsHitTesting(false)
            } else if loading && !handingOver {
                // Over the channel card, in the same spot as every other loading screen.
                MiruLoading()
            } else if dragY == 0, engine?.state.isBuffering == true {
                MiruLoading()
            }
            if controlsVisible && dragY == 0 && (!loading || handingOver) { overlay.transition(.opacity) }
        }
        .onChange(of: screen.size, initial: true) { _, size in screenSize = size }
        }
        .statusBarHidden(!controlsVisible)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        .task(id: engineID) {
            // Watch the new engine until its picture is moving, then show it. "Moving" means its
            // clock has run on from where it started, which both players report the same way.
            let startedAt = engine?.state.time
            let firstMark = engine?.frameMark
            var clockRanAt: Date?
            let began = Date()
            while !Task.isCancelled {
                if handingOver, Date().timeIntervalSince(began) > 4 { retireOutgoing() }
                // A player that never gets going (easy to cause by flipping through channels fast)
                // is started over on the same piece, the same as swiping away and back. Twice at most.
                if engine != nil, shownEngine != engineID, Date().timeIntervalSince(began) > 6, restarts < 2, let current {
                    restarts += 1
                    // The second time, mpv plays the original file instead of Plex's rewrapped one.
                    start(current, forceMPV: restarts == 2 && engine is ApplePlayerEngine)
                    return
                }
                if let engine, let startedAt, !engine.state.isBuffering, abs(engine.state.time - startedAt) > 0.3, clockRanAt == nil {
                    clockRanAt = Date()
                }
                // The old picture stays until the new one has frames arriving, not only a running
                // clock. If that can't be told, the clock has to do.
                if let engine, let clockRanAt, !engine.state.isBuffering,
                   engine.frameMark != firstMark || (engine.frameMark == nil && (engine.shownRate ?? 0) >= 1) || Date().timeIntervalSince(clockRanAt) > 2 {
                    shownEngine = engineID
                    shownAt = Date()
                    // Let the fade finish, then let go of the old one.
                    Task { try? await Task.sleep(for: .milliseconds(350)); retireOutgoing() }
                    // Now that its picture is on screen, it can float when the app is swiped away.
                    engine.allowFloating()
                    if showControlsWhenPictureArrives {
                        showControlsWhenPictureArrives = false
                        keepControls()
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .sheet(isPresented: $showGuide) {
            NavigationStack {
                LiveGuideList(onPick: { picked in
                    showGuide = false
                    tune(to: picked)
                })
                .navigationTitle("Channels")
                .navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
            .preferredColorScheme(.dark)
        }
        .task(id: "\(engineID)|\(current?.id ?? "")|\(captionsOn)") { await captions.apply(on: captionsOn, segment: current, engine: engine, session: session) }
        .task {
            captionsOn = Captions.isOn(profile: session.user.uuid)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            tune(to: startChannel)
        }
        .task {
            // The clock drives everything: a quiet check twice a second.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                tick()
            }
        }
        .onDisappear {
            tuneTask?.cancel()
            fullPicturesTask?.cancel()
            captions.stop()
            engine?.shutdown()
            standby?.engine.shutdown()
            retireOutgoing()
            stopRepack()
            if let brightnessBefore { ScreenBrightness.level = brightnessBefore }
            KeepAwake.set("live", false)
        }
    }

    // MARK: Overlay

    private func channelTitle(_ channel: LiveChannel, logo: Bool) -> some View {
        HStack(spacing: 12) {
            if logo {
                WebPicture(url: channel.logo, contentMode: .fit)
                    .frame(width: 64, height: 36)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("\(channel.number)  \(channel.name)")
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(minWidth: logo ? 120 : 60, alignment: .leading)
                Text("LIVE").font(.caption2.weight(.heavy)).foregroundStyle(.red).fixedSize()
            }
        }
    }

    private var overlay: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.75), .clear, .clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            // Centered on the whole screen, not the safe area (which is lopsided on an open Duo).
            HStack(spacing: 48) {
                Button { surf(-1) } label: { Image(systemName: "chevron.up.circle").font(.system(size: 40)) }
                    .accessibilityLabel("Previous channel")
                Button { surf(1) } label: { Image(systemName: "chevron.down.circle").font(.system(size: 40)) }
                    .accessibilityLabel("Next channel")
            }
            .foregroundStyle(.white.opacity(0.9))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Close")
                    if let channel {
                        // On a narrow screen the logo goes first, then the name shortens; "LIVE" never wraps.
                        ViewThatFits(in: .horizontal) {
                            channelTitle(channel, logo: true)
                            channelTitle(channel, logo: false)
                        }
                        .layoutPriority(1)
                    }
                    Spacer()
                    Button(action: toggleCaptions) {
                        Image(systemName: captionsOn ? "captions.bubble.fill" : "captions.bubble").font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(captionsOn ? (captions.made ? "Captions on, made by Miru" : "Captions on") : "Captions off")
                    if AVPictureInPictureController.isPictureInPictureSupported() {
                        Button { floatNow() } label: {
                            Image(systemName: "pip.enter").font(.title3).frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Picture in picture")
                    }
                    Button { showGuide = true } label: {
                        Image(systemName: "list.bullet.rectangle").font(.title3).frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Channel guide")
                }
                .foregroundStyle(.white)
                Spacer()
                if let program {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(program.title).font(.title3.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                        if let detail = program.detail, !detail.isEmpty {
                            Text(detail).font(.subheadline).foregroundStyle(Marquee.dim).lineLimit(1)
                        }
                        ThinProgress(progress: program.progress(at: Date()))
                        HStack {
                            Text(program.start.formatted(date: .omitted, time: .shortened))
                            Spacer()
                            if let next = channel.flatMap({ guide.data.next(on: $0.id, after: Date()) }) {
                                Text("Next: \(next.title)").lineLimit(1)
                                Spacer()
                            }
                            Text(program.end.formatted(date: .omitted, time: .shortened))
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Marquee.dim)
                    }
                }
            }
            .evenSides(horizontal: 20, vertical: 12)
        }
    }

    // MARK: Tuning

    private func surf(_ step: Int) {
        let channels = guide.data.channels
        guard !channels.isEmpty, let index = channels.firstIndex(where: { $0.id == channel?.id }) else { return }
        tune(to: channels[(index + step + channels.count) % channels.count])
        keepControls()
    }

    private func tune(to next: LiveChannel) {
        tuneTask?.cancel()
        channel = next
        // The card shows the new channel's show at once, before the video is ready.
        program = guide.data.program(on: next.id, at: Date())
        offAir = false
        segments = []
        current = nil
        standby?.engine.shutdown()
        standby = nil
        engine?.shutdown()
        engine = nil
        retireOutgoing()
        stopRepack()
        keepControls()
        showControlsWhenPictureArrives = true
        restarts = 0
        // The card changes at once, but the video only starts once you've stopped on a channel for a
        // moment, so flipping through six channels doesn't start and stop six players.
        tuneTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await fillSchedule(startingAt: Date())
        }
        // The channels above and below, so their cards are ready before you swipe or tap to them.
        let nearby = [neighbor(1), neighbor(-1)].compactMap { $0 }.map { guide.data.program(on: $0.id, at: Date()) }
        let small = nearby.compactMap { guide.picture($0, .small(for: screenSize), session: session) }
        Task { await PictureCache.shared.prefetch(small, limit: .seconds(10)) }
        // Their full pictures too, once you've stopped on a channel.
        let full = nearby.compactMap { guide.picture($0, .full(for: screenSize), session: session) }
        fullPicturesTask?.cancel()
        fullPicturesTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await PictureCache.shared.prefetch(full, limit: .seconds(10))
        }
    }

    /// Works out what's on now and right after, and starts the right piece at the right second.
    private func fillSchedule(startingAt date: Date) async {
        guard let channel else { return }
        guard let now = guide.data.program(on: channel.id, at: date) else {
            offAir = true
            return
        }
        program = now
        var lined = await guide.segments(for: now, channel: channel, session: session)
        if let after = guide.data.next(on: channel.id, after: now.start) {
            lined += await guide.segments(for: after, channel: channel, session: session)
        }
        #if DEBUG
        if let pieces = await guide.devPieces(session: session) { lined = pieces }
        #endif
        guard !Task.isCancelled, channel.id == self.channel?.id else { return }
        segments = lined
        if let playing = lined.first(where: { !(Date() < $0.start) && Date() < $0.end }) {
            start(playing)
        } else if lined.isEmpty {
            offAir = true
        }
    }

    private func url(for segment: LiveSegment) -> URL? { session.api.directPlayURL(for: segment.item) }

    // MARK: Hand-over

    /// Makes `next` the playing engine. The old one stays on screen underneath until the new one moves.
    private func handOver(to next: PlayerEngine, id: UUID = UUID()) {
        retireOutgoing()
        if let engine { outgoing = (engineID, engine) }
        engine = next
        engineID = id
        // The checks start fresh with each player: the last one's times say nothing about this one.
        shownAt = nil
    }

    private func retireOutgoing() {
        guard let old = outgoing else { return }
        outgoing = nil
        old.engine.shutdown()
    }

    // MARK: Captions

    private func toggleCaptions() {
        captionsOn.toggle()
        Captions.set(captionsOn, profile: session.user.uuid)
        keepControls()
    }

    // MARK: Picture in picture

    /// Files Apple's player can't open are rewrapped by Plex on the server (no re-encoding) so they can float.
    private func floatingURL(for segment: LiveSegment, offset: Double) -> URL? {
        if PlayerEngineChoice.playsNatively(segment.item) {
            return url(for: segment)
        }
        stopRepack()
        let id = UUID().uuidString
        repackSession = id
        return session.api.repackagedURL(for: segment.item, offset: offset, session: id)
    }

    private func floatNow() {
        guard let engine, let current else { return }
        // Floating on purpose: the picture leaves this screen, which isn't a fault to fix.
        shownAt = nil
        if engine.canFloat {
            engine.startFloating()
            return
        }
        let offset = max(0, Date().timeIntervalSince(current.start))
        guard let url = floatingURL(for: current, offset: offset) else { return }
        let apple = ApplePlayerEngine()
        apple.setLeveling(true)
        // A rewrapped stream already starts at the right second. A file Apple plays as is (an MP4 the
        // black-picture check had moved to mpv) starts at its beginning, so join it at the guide's time.
        let native = PlayerEngineChoice.playsNatively(current.item)
        engine.shutdown()
        self.engine = apple
        if native { apple.load(url: url, startAt: offset, autoplay: true) } else { loadRewrapped(url, into: apple) }
        engineID = UUID()
        apple.startFloating()
    }

    /// While floating, the next piece loads into the same player so the window stays open.
    private func continueFloating(_ engine: PlayerEngine, with next: LiveSegment) {
        let offset = max(0, Date().timeIntervalSince(next.start))
        let native = PlayerEngineChoice.playsNatively(next.item)
        guard let url = native ? url(for: next) : floatingURL(for: next, offset: offset) else { return }
        if native { stopRepack() }
        if native { engine.load(url: url, startAt: offset, autoplay: true) } else { loadRewrapped(url, into: engine) }
        current = next
    }

    /// Opens Plex's rewrapped stream once Plex has agreed to it, unless something else has started since.
    private func loadRewrapped(_ url: URL, into player: PlayerEngine) {
        let id = repackSession
        Task {
            await session.api.approveStream(url)
            guard engine === player, repackSession == id else { return }
            player.load(url: url, startAt: 0, autoplay: true)
        }
    }

    private func stopRepack() {
        guard let id = repackSession else { return }
        repackSession = nil
        let api = session.api
        Task { await api.stopRepackaging(session: id) }
    }

    private func start(_ segment: LiveSegment, forceMPV: Bool = false) {
        let offset = max(0, Date().timeIntervalSince(segment.start))
        let newEngine: PlayerEngine
        if !forceMPV, PlayerEngineChoice.rewrapsForApple(segment.item), let rewrapped = floatingURL(for: segment, offset: offset) {
            // An MKV with Apple-friendly video and audio: Plex rewraps it, Apple's
            // player plays it, and it floats when you swipe home like an MP4 does. The stream starts
            // at the right second already. floatingURL ended the last rewrap.
            newEngine = ApplePlayerEngine()
            newEngine.setLeveling(true)
            loadRewrapped(rewrapped, into: newEngine)
        } else {
            guard let url = url(for: segment) else { return }
            newEngine = forceMPV ? MPVPlayerEngine() : PlayerEngineChoice.make(for: segment.item)
            // Live TV always evens out the volume, so shows and ads sit at one level.
            newEngine.setLeveling(true)
            // Join mid-way, on the guide's clock.
            newEngine.load(url: url, startAt: offset, autoplay: true)
            stopRepack()
        }
        handOver(to: newEngine)
        current = segment
        offAir = false
        KeepAwake.set("live", true)
    }

    /// Twice a second: get the next piece ready a few seconds early, swap it in on time,
    /// and line up the next program when this one is nearly done.
    private func tick() {
        guard let channel, let current else { return }
        let now = Date()
        #if DEBUG
        if let engine, ProcessInfo.processInfo.environment["MIRU_DEV_PIECES"] != nil {
            NSLog("[alive] %d", ApplePlayerEngine.aliveCount)
            NSLog("[live] %@ %@ t %.1f mark %d rate %.0f playing %d buffering %d shown %d", String(current.item.title.prefix(14)), engine is ApplePlayerEngine ? "apple" : "mpv",
                  engine.state.time, (engine.frameMark ?? 0) % 10000, engine.shownRate ?? -1, engine.state.isPlaying ? 1 : 0, engine.state.isBuffering ? 1 : 0, shownEngine == engineID ? 1 : 0)
        }
        #endif
        // Sound but a black picture: the video output didn't start. Start the piece over, the same as
        // swiping away and back. Twice at most per channel.
        // Never while floating or in the background: the picture is in the floating window then, not
        // on this screen, and swapping players would close the window.
        if let shownAt, now.timeIntervalSince(shownAt) > 3, dragY == 0, let engine, !engine.state.isFloating,
           UIApplication.shared.applicationState == .active, !engine.showsPicture,
           engine.state.isPlaying, !engine.state.isBuffering {
            // Picture missing while the sound plays. Wait for it to stay missing before acting: a
            // brief gap swapped the movie to mpv, which can't float on swipe-home.
            if blackSince == nil { blackSince = now }
        } else {
            blackSince = nil
        }
        if let blackSince, now.timeIntervalSince(blackSince) > 2.5, let engine {
            self.blackSince = nil
            self.shownAt = nil
            #if DEBUG
            NSLog("[pip] watchdog: no picture on %@ for %.1fs", String(describing: type(of: engine)), now.timeIntervalSince(blackSince))
            #endif
            if engine is ApplePlayerEngine {
                // Apple's player can't show this file (HEVC tagged "hev1" does this): play it with mpv.
                start(current, forceMPV: true)
                return
            }
            if restarts < 2 {
                restarts += 1
                start(current, forceMPV: engine is MPVPlayerEngine)
                return
            }
        }
        // The player gave up (a dropped connection, say). It never comes back by itself.
        if let engine, engine.state.failed, restarts < 2, now < current.end, UIApplication.shared.applicationState == .active {
            #if DEBUG
            NSLog("[live] fault failed on %@, restart %d", engine is ApplePlayerEngine ? "apple" : "mpv", restarts + 1)
            #endif
            restarts += 1
            start(current, forceMPV: restarts == 2 || engine is MPVPlayerEngine)
            return
        }
        // The sound can run on over a picture that stands still, or everything can stop. Start the
        // piece over at the guide's time; the last picture stays up until the new one moves.
        if let engine, shownEngine == engineID, !showGuide, dragY == 0, !engine.state.isFloating, engine.state.isPlaying || engine.state.isBuffering, !engine.state.didFinish,
           UIApplication.shared.applicationState == .active {
            if watchedEngine != engineID {
                watchedEngine = engineID
                watch = PictureWatch()
            }
            if let fault = watch.look(time: engine.state.time, mark: engine.frameMark, rate: engine.shownRate, now: now) {
                #if DEBUG
                NSLog("[live] fault %@ on %@, restart %d", "\(fault)", engine is ApplePlayerEngine ? "apple" : "mpv", restarts + 1)
                #endif
                watch = PictureWatch()
                if restarts < 2, now < current.end {
                    restarts += 1
                    // A frozen picture in Apple's player tends to freeze again, so mpv takes it, though it
                    // can't float. If it only stopped, Apple's player gets one more go first.
                    start(current, forceMPV: fault == .frozen || restarts == 2 || engine is MPVPlayerEngine)
                    return
                }
            }
        } else {
            watchedEngine = nil
        }
        if let program, !(now < program.end) {
            self.program = guide.data.program(on: channel.id, at: now)
        }
        // A waiting piece can lose its connection too. Make a new one rather than hand over to a dead player.
        if let standby, standby.engine.state.failed {
            standby.engine.shutdown()
            self.standby = nil
        }
        guard let index = segments.firstIndex(of: current) else { return }
        let next = segments.indices.contains(index + 1) ? segments[index + 1] : nil

        // The next show's captions, checked while there's time.
        if captionsOn, let engine, shownEngine == engineID, let coming = segments.dropFirst(index + 1).first(where: { $0.kind == .program }),
           coming.start.timeIntervalSince(now) < 240 {
            captions.prepare(coming, engine: engine, session: session)
        }

        // Floating: everything plays through the one floating player, piece after piece.
        if let engine, engine.state.isFloating {
            standby?.engine.shutdown()
            standby = nil
            if !(now < current.end), let next { continueFloating(engine, with: next) }
        } else
        // Ready the next piece 6 seconds before it's due, paused on its first frame.
        // A piece that needs rewrapping starts at its time instead; the last picture stays up meanwhile.
        if let next, standby?.segment != next, next.start.timeIntervalSince(now) < 6, !PlayerEngineChoice.rewrapsForApple(next.item),
           let url = url(for: next) {
            standby?.engine.shutdown()
            let waiting = PlayerEngineChoice.make(for: next.item)
            waiting.setLeveling(true)
            waiting.load(url: url, startAt: 0, autoplay: false)
            standby = (UUID(), next, waiting)
        }

        // Its time has come: hand over.
        if !(now < current.end), engine?.state.isFloating != true {
            if let ready = standby, ready.segment == next {
                ready.engine.play()
                handOver(to: ready.engine, id: ready.id)
                self.current = ready.segment
                standby = nil
                restarts = 0
            } else if let next {
                restarts = 0
                start(next)
            }
        }

        // Nearly through what's lined up: add the program after.
        if index >= segments.count - 2, let last = segments.last, last.end.timeIntervalSince(now) < 120,
           let upcoming = guide.data.next(on: channel.id, after: last.start), !segments.contains(where: { $0.start == upcoming.start }) {
            let channelNow = channel
            Task {
                let more = await guide.segments(for: upcoming, channel: channelNow, session: session)
                if channelNow.id == self.channel?.id { segments += more }
            }
        }
    }

    // MARK: Swiping channels

    private func neighbor(_ step: Int) -> LiveChannel? {
        let channels = guide.data.channels
        guard !channels.isEmpty, let index = channels.firstIndex(where: { $0.id == channel?.id }) else { return nil }
        return channels[(index + step + channels.count) % channels.count]
    }

    /// Swipe up for the next channel, down for the one before, like a feed.
    private func drag(_ moved: CGFloat, _ ended: Bool, height: CGFloat) {
        let offset = -moved * height
        guard ended else {
            dragY = offset
            return
        }
        let step = moved > 0.12 ? 1 : (moved < -0.12 ? -1 : 0)
        guard step != 0, let target = neighbor(step) else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { dragY = 0 }
            return
        }
        withAnimation(.easeOut(duration: 0.22)) { dragY = step == 1 ? -height : height }
        Task {
            try? await Task.sleep(for: .milliseconds(230))
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                tune(to: target)
                dragY = 0
            }
        }
    }

    // MARK: Controls

    private func slide(_ side: ScreenSide, _ moved: CGFloat, _ ended: Bool) {
        let change = moved * 1.3
        switch side {
        case .right:
            if slideStartVolume == nil { slideStartVolume = SystemVolume.level }
            let level = min(1, max(0, (slideStartVolume ?? 0) + Float(change)))
            SystemVolume.set(level)
            feedback = .volume(level)
        case .left:
            if slideStartBrightness == nil {
                slideStartBrightness = ScreenBrightness.level
                if brightnessBefore == nil { brightnessBefore = ScreenBrightness.level }
            }
            let level = min(1, max(0, (slideStartBrightness ?? 0.5) + change))
            ScreenBrightness.level = level
            feedback = .brightness(level)
        }
        if ended {
            slideStartVolume = nil
            slideStartBrightness = nil
            Task {
                try? await Task.sleep(for: .seconds(0.6))
                withAnimation { feedback = nil }
            }
        }
    }

    private func toggleControls() {
        controlsVisible.toggle()
        if controlsVisible { keepControls() }
    }

    private func keepControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, !showGuide else { return }
            controlsVisible = false
        }
    }
}


/// A channel as a picture: the show's artwork, darkened, with the channel and what's on.
struct ChannelCard: View {
    let channel: LiveChannel
    let program: LiveProgram?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            ChannelArt(program: program)
                .overlay(LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.68), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    WebPicture(url: channel.logo, contentMode: .fit).frame(width: 70, height: 40)
                    Text("\(channel.number)  \(channel.name)").font(.headline).foregroundStyle(.white)
                }
                if let program {
                    Text(program.title).font(.largeTitle.weight(.heavy)).foregroundStyle(.white).lineLimit(2)
                    if let detail = program.detail, !detail.isEmpty {
                        Text(detail).font(.title3).foregroundStyle(Marquee.dim).lineLimit(1)
                    }
                }
            }
            .padding(28)
            .padding(.bottom, 40)
        }
        .clipped()
    }
}
