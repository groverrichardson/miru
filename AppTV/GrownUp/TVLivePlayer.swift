import AVFoundation
import SwiftUI

/// Live TV on the TV, played straight from the library on the guide's clock.
/// Up and down change the channel, click shows what's on, hold for captions and the guide,
/// Back leaves. Volume is always evened out so shows and ads sit at one level.
struct TVLivePlayer: View {
    @Environment(Session.self) private var session
    @Environment(LiveGuide.self) private var guide
    let startChannel: LiveChannel
    /// Leaves live TV. The player sits over the tabs rather than in its own full-screen
    /// presentation, so Back reaches it (to close the bar first) instead of closing everything.
    let onClose: () -> Void

    @State private var channel: LiveChannel?
    /// Set when you open the player or change channel, so the bar shows once the picture arrives.
    /// The next show or ad starting on its own leaves it hidden.
    @State private var showInfoWhenPictureArrives = true
    @State private var program: LiveProgram?
    @State private var segments: [LiveSegment] = []
    @State private var current: LiveSegment?
    @State private var engine: PlayerEngine?
    @State private var engineID = UUID()
    /// The next piece, loaded and paused on its first frame a few seconds early.
    @State private var standby: (id: UUID, segment: LiveSegment, engine: PlayerEngine)?
    /// The old picture stays up until the new one is moving, so a change never flashes black.
    @State private var outgoing: (id: UUID, engine: PlayerEngine)?
    @State private var shownEngine: UUID?
    @State private var infoVisible = true
    /// Opened with a click: the Captions and Guide buttons stand where the times were.
    @State private var barOpen = false
    @State private var hideTask: Task<Void, Never>?
    @State private var offAir = false
    @State private var tuneTask: Task<Void, Never>?
    @State private var fullPicturesTask: Task<Void, Never>?
    /// Times the player for the channel you're on was started over because its picture never came.
    @State private var restarts = 0
    @State private var watch = PictureWatch()
    @State private var watchedEngine: UUID?
    /// When the playing piece's picture was first shown, to check a few seconds later that it really is.
    @State private var shownAt: Date?
    @State private var captionsOn = false
    @State private var captions = LiveCaptions()
    @State private var showGuide = false
    @State private var remoteID: UUID?
    @State private var sleepID: UUID?
    @State private var showSleep = false
    @FocusState private var focus: LiveFocus?

    private enum LiveFocus: Hashable { case surface, captions, guide, sleep, sleepNotice }

    /// The bar's buttons have the remote; up and down still change the channel.
    private var onButtons: Bool { focus == .captions || focus == .guide || focus == .sleep }
    private var sleepNotice: Bool { SleepTimer.shared.noticeShowing }

    private var loading: Bool { !offAir && (engine == nil || shownEngine != engineID) }

    /// The coming channel's picture is up: from the press until its video is moving. Between two pieces
    /// of one channel the last picture stays up instead; it is let go after 4 seconds, and this covers
    /// a longer wait.
    private var showCard: Bool { offAir || (loading && outgoing == nil) }

    private var videoLayers: [(id: UUID, engine: PlayerEngine)] {
        var layers: [(id: UUID, engine: PlayerEngine)] = []
        // The next piece gets ready behind the one that's playing, on the real screen at its real
        // size. Made ready off screen, it took over with sound and no picture.
        if let standby { layers.append((standby.id, standby.engine)) }
        if let outgoing { layers.append(outgoing) }
        if let engine { layers.append((engineID, engine)) }
        return layers
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ForEach(videoLayers, id: \.id) { layer in
                EngineView(engine: layer.engine)
                    .ignoresSafeArea()
                    .opacity(layer.id == engineID && shownEngine != engineID && outgoing != nil ? 0 : 1)
            }
            // The coming channel, edge to edge, the same as the phone. It is always here over the video and
            // only its opacity changes: up at once, so nothing black shows first, then a fade to the moving video.
            if let channel {
                TVChannelScreen(channel: channel, program: program)
                    .opacity(showCard ? 1 : 0)
                    .animation(showCard ? nil : .easeOut(duration: 0.3), value: showCard)
                    .accessibilityHidden(!showCard)
                    .allowsHitTesting(false)
                    .ignoresSafeArea()
            }
            if showCard && !offAir { MiruLoading() }
            if !captions.cues.isEmpty, let engine, !loading {
                TVSubtitleText(state: engine.state, cues: captions.cues, raised: infoVisible, note: captions.note)
            }
            if offAir {
                VStack(spacing: 18) {
                    Image(systemName: "tv.slash").font(.system(size: 80)).foregroundStyle(Marquee.gold)
                    Text("This one isn't in the library").font(.title2.weight(.bold)).foregroundStyle(.white)
                    Text("Press up or down for another channel.").font(.headline).foregroundStyle(Marquee.dim)
                }
            }
            Button { openBar() } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .buttonStyle(LiveSurface())
                .focused($focus, equals: .surface)
                .disabled(onButtons || sleepNotice)
                .onMoveCommand(perform: moved)
                .ignoresSafeArea()
            if infoVisible && !loading { info.transition(.opacity) }
            if sleepNotice { TVSleepNotice(isKid: false, focus: $focus, spot: .sleepNotice) }
        }
        .animation(.easeOut(duration: 0.25), value: infoVisible)
        .animation(.easeOut(duration: 0.3), value: shownEngine)
        // Back puts the bar away first; with the bar gone, Back leaves.
        .onExitCommand { if onButtons { closeBar() } else { onClose() } }
        .defaultFocus($focus, .surface)
        .fullScreenCover(isPresented: $showGuide) {
            ZStack {
                TVGBackground()
                TVOnNowGrid { picked in
                    showGuide = false
                    closeBar()
                    tune(to: picked)
                }
            }
            .environment(guide)
        }
        .fullScreenCover(isPresented: $showSleep) { TVSleepChooser(isKid: false) }
        // The bar may have timed out under the chooser or the guide, so the picture takes the remote back.
        .onChange(of: showSleep || showGuide) { _, open in
            guard !open else { return }
            Task { @MainActor in
                for _ in 0..<10 {
                    if focus == .surface || focus == .sleepNotice { return }
                    if sleepNotice { focus = .sleepNotice } else if !onButtons { closeBar() }
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        }
        // A minute before the sleep timer ends, its notice takes the remote; then the picture gets it back.
        .onChange(of: sleepNotice) { _, showing in
            if showing {
                barOpen = false
                Task { @MainActor in focus = .sleepNotice }
            } else {
                Task { @MainActor in focus = .surface }
            }
        }
        .task(id: engineID) {
            // Show the new picture once it is moving; then let the old one go.
            let startedAt = engine?.state.time
            let firstMark = engine?.frameMark
            var clockRanAt: Date?
            let began = Date()
            while !Task.isCancelled {
                if outgoing != nil, Date().timeIntervalSince(began) > 4 { retireOutgoing() }
                // A player that never gets going (easy to cause by flipping through channels fast)
                // is started over on the same piece, the same as changing away and back. Twice at most.
                if engine != nil, shownEngine != engineID, Date().timeIntervalSince(began) > 6, restarts < 2, let current {
                    restarts += 1
                    // The second time, mpv plays it: unlike Apple's player it reconnects by itself.
                    start(current, forceMPV: restarts == 2)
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
                    Task { try? await Task.sleep(for: .milliseconds(350)); retireOutgoing() }
                    if showInfoWhenPictureArrives {
                        showInfoWhenPictureArrives = false
                        showInfo()
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .task(id: "\(engineID)|\(current?.id ?? "")|\(captionsOn)") { await captions.apply(on: captionsOn, segment: current, engine: engine, session: session) }
        .task {
            captionsOn = Captions.isOn(profile: session.user.uuid)
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)
            tune(to: startChannel)
            let remote = remoteTarget()
            remoteID = remote.id
            RemoteHost.shared.target = remote
            let sleeper = SleepTarget(setVolume: { engine?.setVolume($0) }, stop: { onClose() })
            sleepID = sleeper.id
            SleepTimer.shared.attach(sleeper)
            // The tabs underneath let go of the remote a moment after this layer appears.
            for _ in 0..<10 where focus == nil {
                focus = .surface
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .task {
            // The clock drives everything: a quiet check twice a second.
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                tick()
            }
        }
        .onDisappear {
            if let sleepID { SleepTimer.shared.detach(sleepID) }
            if RemoteHost.shared.target?.id == remoteID { RemoteHost.shared.target = nil }
            tuneTask?.cancel()
            fullPicturesTask?.cancel()
            captions.stop()
            engine?.shutdown()
            standby?.engine.shutdown()
            retireOutgoing()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: What's on

    /// What's on, as one bar across the bottom: the channel on the left, the show in the middle,
    /// the time and what's next on the right. Two lines at most, so the picture stays the star.
    private var info: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 22) {
                HStack(alignment: .center, spacing: 36) {
                    if let channel {
                        HStack(spacing: 16) {
                            WebPicture(url: channel.logo, contentMode: .fit).frame(width: 110, height: 62)
                            Text(String(channel.number))
                                .font(.title3.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Marquee.dim)
                        }
                        Rectangle().fill(.white.opacity(0.25)).frame(width: 2, height: 60)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 14) {
                            Text("LIVE")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 9).padding(.vertical, 3)
                                .background(Capsule().fill(Marquee.gold))
                            Text(program?.title ?? channel?.name ?? "")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        Text(secondLine)
                            .font(.callout)
                            .foregroundStyle(Marquee.dim)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 30)
                    if !barOpen {
                    VStack(alignment: .trailing, spacing: 6) {
                        if let program {
                            Text("\(program.start.formatted(date: .omitted, time: .shortened)) – \(program.end.formatted(date: .omitted, time: .shortened))")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        if let channel, let next = guide.data.next(on: channel.id, after: Date()) {
                            Text("Next  \(next.title)")
                                .font(.callout)
                                .foregroundStyle(Marquee.faint)
                                .lineLimit(1)
                        }
                        if SleepTimer.shared.isOn {
                            Label("Sleep in \(SleepTimer.shared.label)", systemImage: "moon.zzz.fill")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(Marquee.gold)
                        }
                    }
                    .frame(maxWidth: 520, alignment: .trailing)
                    .allowsHitTesting(false)
                    } else {
                    HStack(spacing: 20) {
                        Button { toggleCaptions() } label: {
                            Label(captionsOn ? "Captions On" : "Captions Off", systemImage: captionsOn ? "captions.bubble.fill" : "captions.bubble")
                        }
                        .focused($focus, equals: .captions)
                        Button { showGuide = true } label: {
                            Label("Guide", systemImage: "list.bullet.rectangle").padding(.horizontal, 10)
                        }
                        .focused($focus, equals: .guide)
                        Button { showSleep = true } label: {
                            Label(SleepTimer.shared.isOn ? "Sleep · \(SleepTimer.shared.label)" : "Sleep Timer", systemImage: "moon.zzz")
                                .monospacedDigit()
                        }
                        .focused($focus, equals: .sleep)
                    }
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    // The buttons keep their full width; the show's name gives way first.
                    .fixedSize()
                    .onExitCommand { closeBar() }
                    .onMoveCommand { direction in
                        if direction == .up { surf(1) }
                        if direction == .down { surf(-1) }
                        keepBar()
                    }
                    }
                }
                if let program {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.18))
                            Capsule().fill(Marquee.gold).frame(width: max(6, proxy.size.width * program.progress(at: Date())))
                        }
                    }
                    .frame(height: 5)
                }
            }
            .padding(.horizontal, 100)
            .padding(.top, 70)
            .padding(.bottom, 56)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
        }
    }

    /// "S5 E11 · Luck of the Irish", or a note during ads. Never repeats the channel's own name.
    private var secondLine: String {
        guard let program else { return "" }
        if current?.kind == .ad { return "Back after this" }
        if let detail = program.detail, !detail.isEmpty { return detail }
        return [program.year.map(String.init)].compactMap { $0 }.joined()
    }

    /// Shows what's on for a few seconds, without taking the remote.
    private func showInfo() {
        infoVisible = true
        keepBar()
    }

    /// A click: the bar comes up with the remote on Captions.
    private func openBar() {
        infoVisible = true
        barOpen = true
        keepBar()
        // The buttons are on screen from the next moment; then the remote moves onto Captions.
        Task { @MainActor in focus = .captions }
    }

    private func closeBar() {
        infoVisible = false
        barOpen = false
        focus = .surface
    }

    /// Fades the bar after a quiet spell, longer while its buttons have the remote.
    private func keepBar() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(barOpen ? 8 : 5))
            guard !Task.isCancelled else { return }
            closeBar()
        }
    }

    private func moved(_ direction: MoveCommandDirection) {
        switch direction {
        case .up: surf(1)
        case .down: surf(-1)
        default: showInfo()
        }
    }

    // MARK: The phone remote

    private func remoteTarget() -> RemoteTarget {
        RemoteTarget(snapshot: {
            var state = RemoteState()
            state.mode = .live
            state.channels = guide.data.channels.map { RemoteChannel(id: $0.id, number: $0.number, name: $0.name) }
            guard let channel else { return state }
            state.channel = RemoteChannel(id: channel.id, number: channel.number, name: channel.name)
            let base = current.map { RemoteItem($0.item) }
            state.item = RemoteItem(ratingKey: base?.ratingKey ?? "live-\(channel.id)", title: program?.title ?? base?.title ?? channel.name,
                                    subtitle: base?.subtitle, thumb: base?.thumb)
            state.playing = engine?.state.isPlaying ?? false
            return state
        }, perform: { command in
            switch command {
            case .channelUp: surf(1)
            case .channelDown: surf(-1)
            case .tune(let id):
                guard let picked = guide.data.channels.first(where: { $0.id == id }) else { return "No channel \(id)" }
                tune(to: picked)
            case .stop: onClose()
            case .playItem: return RemoteHost.passToShell
            default: return "Live TV keeps going. Change the channel or stop it"
            }
            return nil
        })
    }

    // MARK: Tuning

    private func neighbor(_ step: Int) -> LiveChannel? {
        let channels = guide.data.channels
        guard !channels.isEmpty, let index = channels.firstIndex(where: { $0.id == channel?.id }) else { return nil }
        return channels[(index + step + channels.count) % channels.count]
    }

    private func surf(_ step: Int) {
        guard let next = neighbor(step) else { return }
        tune(to: next)
    }

    private func tune(to next: LiveChannel) {
        tuneTask?.cancel()
        channel = next
        program = guide.data.program(on: next.id, at: Date())
        offAir = false
        segments = []
        current = nil
        standby?.engine.shutdown()
        standby = nil
        engine?.shutdown()
        engine = nil
        retireOutgoing()
        // The bar's buttons go away under the coming channel's picture, so they give the remote back
        // first. Otherwise the bar came back open with nothing in it highlighted.
        if barOpen, !showGuide, !showSleep {
            barOpen = false
            focus = .surface
        }
        showInfo()
        showInfoWhenPictureArrives = true
        restarts = 0
        shownAt = nil
        // The card changes at once, but the video only starts once you've stopped on a channel for a
        // moment, so flipping through six channels doesn't start and stop six players.
        tuneTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await fillSchedule(startingAt: Date())
        }
        // The channels above and below, so their cards are ready before you get there.
        let nearby = [neighbor(1), neighbor(-1)].compactMap { $0 }.map { guide.data.program(on: $0.id, at: Date()) }
        let small = nearby.compactMap { guide.picture($0, .card, session: session) }
        Task { await PictureCache.shared.prefetch(small, limit: .seconds(10)) }
        // Their full pictures too, once you've stopped on a channel.
        let full = nearby.compactMap { guide.picture($0, .wide, session: session) }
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

    private func start(_ segment: LiveSegment, forceMPV: Bool = false) {
        guard let url = url(for: segment) else { return }
        let newEngine: PlayerEngine = forceMPV ? MPVPlayerEngine() : PlayerEngineChoice.make(for: segment.item)
        newEngine.setLeveling(true)
        // Join mid-way, on the guide's clock.
        newEngine.load(url: url, startAt: max(0, Date().timeIntervalSince(segment.start)), autoplay: true)
        handOver(to: newEngine)
        current = segment
        offAir = false
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func handOver(to next: PlayerEngine, id: UUID = UUID()) {
        retireOutgoing()
        if let engine {
            // Only a picture that made it to the screen is worth keeping up. One that never came is
            // black, and would hide the channel's picture.
            if shownEngine == engineID { outgoing = (engineID, engine) } else { engine.shutdown() }
        }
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
        // changing away and back. Twice at most per channel. Same as the phone.
        if let shownAt, now.timeIntervalSince(shownAt) > 3, let engine,
           UIApplication.shared.applicationState == .active, !engine.showsPicture {
            self.shownAt = nil
            // What's up is black, so the channel's picture comes back while the piece starts over.
            if engine is ApplePlayerEngine || restarts < 2 { shownEngine = nil }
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
            start(current, forceMPV: true)
            return
        }
        // The sound can run on over a picture that stands still, or everything can stop. Start the
        // piece over at the guide's time; the last picture stays up until the new one moves.
        if let engine, shownEngine == engineID, !showGuide, !showSleep, !SleepTimer.shared.asleep, engine.state.isPlaying || engine.state.isBuffering, !engine.state.didFinish,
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
                    // mpv reads the file its own way, so whatever stopped Apple's player doesn't stop it.
                    start(current, forceMPV: true)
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

        if let next, standby?.segment != next, next.start.timeIntervalSince(now) < 6, let url = url(for: next) {
            standby?.engine.shutdown()
            let waiting = PlayerEngineChoice.make(for: next.item)
            waiting.setLeveling(true)
            waiting.load(url: url, startAt: 0, autoplay: false)
            standby = (UUID(), next, waiting)
        }

        if !(now < current.end) {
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

        if index >= segments.count - 2, let last = segments.last, last.end.timeIntervalSince(now) < 120,
           let upcoming = guide.data.next(on: channel.id, after: last.start), !segments.contains(where: { $0.start == upcoming.start }) {
            let channelNow = channel
            Task {
                let more = await guide.segments(for: upcoming, channel: channelNow, session: session)
                if channelNow.id == self.channel?.id { segments += more }
            }
        }
    }

    // MARK: Captions

    private func toggleCaptions() {
        captionsOn.toggle()
        Captions.set(captionsOn, profile: session.user.uuid)
        keepBar()
    }
}

/// A channel filling the TV: the show's artwork, darkened, with the channel and what's on.
/// The phone's ChannelCard at TV size.
private struct TVChannelScreen: View {
    let channel: LiveChannel
    let program: LiveProgram?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.black
            ChannelArt(program: program)
                .overlay(LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.68), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 20) {
                    WebPicture(url: channel.logo, contentMode: .fit).frame(width: 130, height: 74)
                    Text("\(channel.number)  \(channel.name)").font(.title3.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                }
                if let program {
                    Text(program.title).font(.largeTitle.weight(.heavy)).foregroundStyle(.white).lineLimit(2)
                    if let detail = program.detail, !detail.isEmpty {
                        Text(detail).font(.title3).foregroundStyle(Marquee.dim).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 100)
            .padding(.bottom, 90)
        }
        .clipped()
    }
}

private struct LiveSurface: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
