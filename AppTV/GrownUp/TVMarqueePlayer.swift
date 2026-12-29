import AVKit
import SwiftUI

/// The grown-up player on the TV. Files Apple can play use Apple's own TV player (touch-pad
/// scrubbing, swipe down for audio and subtitles, picture in picture). Everything else plays
/// through mpv with Miru's remote controls.
struct TVMarqueePlayer: View {
    let request: MarqueePlayRequest
    /// Closes the player. It sits over the tabs rather than in a full-screen presentation,
    /// because tvOS closes those on Back before the player can put its panel away first.
    let onClose: () -> Void
    @State private var playback: TVPlayback
    @FocusState private var waitingFocused: Bool
    @State private var remoteID: UUID?
    @State private var sleepID: UUID?

    init(request: MarqueePlayRequest, session: Session, onClose: @escaping () -> Void) {
        self.request = request
        self.onClose = onClose
        _playback = State(initialValue: TVPlayback(session: session, useMPV: !Self.usesApplePlayer(request)))
    }

    /// Files Apple's player can open get Apple's standard TV player, in its own full-screen
    /// presentation (it handles Back itself). Everything else plays in mpv on a layer over
    /// the tabs, so Back can put its panel away first.
    static func usesApplePlayer(_ request: MarqueePlayRequest) -> Bool {
        request.extraURL != nil || (request.item.map(PlayerEngineChoice.playsNatively) ?? false)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let engine = playback.engine {
                if let apple = engine as? ApplePlayerEngine {
                    TVSystemPlayer(
                        playback: playback,
                        player: apple.avPlayer,
                        sleepLabel: SleepTimer.shared.isOn ? SleepTimer.shared.label : nil,
                        sleepNotice: SleepTimer.shared.noticeShowing,
                        onExit: leave
                    )
                        .id(playback.engineID)
                        .ignoresSafeArea()
                } else {
                    TVRemotePlayer(playback: playback, engine: engine, onExit: leave)
                        .id(playback.engineID)
                }
                Color.clear
                    .onChange(of: engine.state.didFinish) { _, finished in if finished { playback.finishedPlaying() } }
                    .onChange(of: engine.state.failed) { _, failed in if failed { playback.engineFailed() } }
                    .onChange(of: engine.state.tracksKnown, initial: true) { playback.applyPreferences() }
                    .onChange(of: engine.state.failedSubtitle) { _, url in playback.captionFileFailed(url) }
                    .task(id: playback.item?.ratingKey) { playback.loadSuggestions() }
                    .onChange(of: engine.state.isPlaying) { _, playing in
                        UIApplication.shared.isIdleTimerDisabled = playing
                        playback.report(playing ? .playing : .paused)
                    }
                    .allowsHitTesting(false)
            } else if playback.cantPlay {
                VStack(spacing: 30) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 90)).foregroundStyle(Marquee.gold)
                    Text("This one won't play right now.").font(.title2.weight(.bold)).foregroundStyle(.white)
                    Button("Go Back") { onClose() }
                }
            } else {
                // Something for the remote to rest on while it loads, so Back can leave.
                Button {} label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                    .buttonStyle(PlainSurface())
                    .focused($waitingFocused)
                    .onExitCommand { onClose() }
                    .ignoresSafeArea()
                    .onAppear { waitingFocused = true }
                MiruLoading()
            }
        }
        .preferredColorScheme(.dark)
        // Apple's player is its own full-screen presentation, over the code the app shows.
        .overlay(alignment: .topTrailing) { if Self.usesApplePlayer(request) { TVPairingCode() } }
        .fullScreenCover(isPresented: Binding(get: { playback.showingCaptionChoices }, set: { playback.showingCaptionChoices = $0 })) {
            TVCaptionChoices(playback: playback)
        }
        .task {
            let remote = remoteTarget()
            remoteID = remote.id
            RemoteHost.shared.target = remote
            let playback = playback
            let sleeper = SleepTarget(setVolume: { playback.engine?.setVolume($0) }, stop: { onClose() })
            sleepID = sleeper.id
            SleepTimer.shared.attach(sleeper)
            await playback.begin(request)
        }
        .task(id: playback.engineID) {
            // Tell Plex where we are every 10 seconds so Continue Watching stays right everywhere.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if playback.engine?.state.isPlaying == true { playback.report(.playing) }
            }
        }
        .onChange(of: playback.done) { _, done in if done { onClose() } }
        .onDisappear {
            if let sleepID { SleepTimer.shared.detach(sleepID) }
            if RemoteHost.shared.target?.id == remoteID { RemoteHost.shared.target = nil }
            playback.close()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func leave() { onClose() }

    private func remoteTarget() -> RemoteTarget {
        let playback = playback
        return RemoteTarget(snapshot: {
            var state = RemoteState()
            if let item = playback.item {
                state.item = RemoteItem(item)
            } else if let extra = playback.extraTitle {
                state.item = RemoteItem(ratingKey: "extra", title: extra, subtitle: nil, thumb: nil)
            } else {
                return state
            }
            state.mode = .video
            if let engine = playback.engine {
                state.position = Int(engine.state.time)
                state.duration = Int(engine.state.duration)
                state.playing = engine.state.isPlaying
            }
            state.queue = playback.upNext.prefix(100).map(RemoteItem.init)
            return state
        }, perform: { command in
            switch command {
            case .stop: onClose()
            case .next:
                guard playback.hasNext else { return "Nothing is up next" }
                playback.playNext()
            case .playItem, .tune: return RemoteHost.passToShell
            case .channelUp, .channelDown: return "Not watching Live TV"
            case .queueAdd(let key, let next):
                let found = await RemoteHost.resolve(key, session: playback.session)
                guard let picked = found.item else { return found.error }
                let titles = await RemoteHost.titlesToAdd(picked, session: playback.session)
                guard !titles.isEmpty else { return RemoteHost.cantAdd(picked) }
                playback.add(titles, next: next)
            case .queueMove, .queueRemove:
                return playback.editQueue(command)
            default:
                guard let engine = playback.engine else { return "Still getting it ready" }
                _ = RemoteHost.seek(engine, command)
            }
            return nil
        })
    }
}

// MARK: - Apple's TV player

/// Apple's own player screen, wrapped. Miru adds captions from Plex, volume leveling,
/// Skip Intro and Next Episode to it.
private struct TVSystemPlayer: UIViewControllerRepresentable {
    let playback: TVPlayback
    let player: AVPlayer
    /// The sleep timer's time left (to the minute) and its last-minute notice. Passed in so the
    /// bar's menu and buttons are rebuilt when they change.
    let sleepLabel: String?
    let sleepNotice: Bool
    let onExit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onExit: onExit) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = context.coordinator
        controller.allowsPictureInPicturePlayback = true
        // Takes Apple's own Subtitles button away. It only knew the captions inside the file, looked the
        // same as Miru's and couldn't turn off a separate file.
        controller.allowedSubtitleOptionLanguages = []
        controller.appliesPreferredDisplayCriteriaAutomatically = true
        // Plex subtitles Apple's player can't read itself are drawn on top of the picture.
        let overlay = UIHostingController(rootView: ZStack {
            SubtitleLayer(playback: playback)
            TVSleepCountdown()
        })
        overlay.view.backgroundColor = .clear
        overlay.view.frame = controller.contentOverlayView?.bounds ?? .zero
        overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.contentOverlayView?.addSubview(overlay.view)
        controller.addChild(overlay)
        context.coordinator.overlay = overlay
        context.coordinator.catchSkips(on: controller)
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        if let current = player.currentItem, context.coordinator.labelled !== current {
            context.coordinator.labelled = current
            current.externalMetadata = Self.metadata(title: playback.title, subtitle: playback.subtitle)
        }
        controller.transportBarCustomMenuItems = menus
        var actions: [UIAction] = []
        if playback.inIntro {
            actions.append(UIAction(title: "Skip Intro", image: UIImage(systemName: "forward.fill")) { _ in playback.skipIntro() })
        }
        if playback.nearEnd, playback.hasNext {
            actions.append(UIAction(title: playback.nextLabel, image: UIImage(systemName: "forward.end.fill")) { _ in playback.playNext() })
        }
        if sleepNotice {
            actions.append(UIAction(title: "15 More Minutes") { _ in SleepTimer.shared.addFifteen() })
        }
        controller.contextualActions = actions
    }

    /// Captions on or off, Plex's own subtitle files, and the volume leveler, in the player's bar.
    private var menus: [UIMenuElement] {
        var captionChoices: [UIMenuElement] = [
            UIAction(title: "Off", state: playback.captionsShowing ? .off : .on) { _ in playback.subtitlesOff(remember: true) },
        ]
        if playback.needsEnglish {
            captionChoices.append(UIAction(title: playback.fetchingCaptions ? "Finding English…" : "English (find online)") { _ in playback.findEnglish() })
        }
        for (track, name) in playback.captionTracks {
            captionChoices.append(UIAction(title: name, state: track.selected ? .on : .off) { _ in playback.pickSubtitle(track) })
        }
        for file in playback.externals {
            captionChoices.append(UIAction(title: file.label, state: playback.chosenExternal == file ? .on : .off) { _ in playback.pickExternal(file) })
        }
        if let note = playback.captionNote { captionChoices.append(UIAction(title: note, attributes: .disabled) { _ in }) }
        // Right words at the wrong moment, or the wrong words: the same fixes as the phone.
        var fixes: [UIMenuElement] = []
        if playback.canNudgeCaptions {
            var timing: [UIMenuElement] = [
                UIAction(title: "Earlier", image: UIImage(systemName: "backward.fill"), attributes: .keepsMenuPresented) { _ in playback.nudgeCaptions(-0.5) },
                UIAction(title: "Later", image: UIImage(systemName: "forward.fill"), attributes: .keepsMenuPresented) { _ in playback.nudgeCaptions(0.5) },
            ]
            if playback.captionDelay != 0 {
                timing.append(UIAction(title: "Reset", image: UIImage(systemName: "arrow.uturn.backward")) { _ in playback.nudgeCaptions(nil) })
            }
            fixes.append(UIMenu(title: "Caption Timing: \(playback.captionDelayLabel)", image: UIImage(systemName: "timer"), children: timing))
        }
        if playback.canFixCaptions {
            fixes.append(UIAction(title: "Wrong captions? Find others", image: UIImage(systemName: "text.magnifyingglass")) { _ in
                playback.showingCaptionChoices = true
            })
        }
        if !fixes.isEmpty { captionChoices.append(UIMenu(options: .displayInline, children: fixes)) }
        var queue: [UIMenuElement] = playback.upNext.prefix(15).enumerated().map { index, next in
            UIMenu(title: "\(index + 1). \(Self.queueName(next))", children: [
                UIAction(title: "Play Now", image: UIImage(systemName: "play.fill")) { _ in playback.jump(to: next) },
                UIAction(title: "Move to Top", image: UIImage(systemName: "arrow.up.to.line")) { _ in playback.moveToTop(next) },
                UIAction(title: "Remove", image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in playback.remove(next) },
            ])
        }
        if playback.upNext.count > 1 {
            queue.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Shuffle Up Next", image: UIImage(systemName: "shuffle")) { _ in playback.shuffleQueue() },
                UIAction(title: "Clear Up Next", image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { _ in playback.clearQueue() },
            ]))
        }
        let more = playback.moreLikeThis.prefix(10).map { next in
            UIMenu(title: Self.queueName(next), children: [
                UIAction(title: "Play Now", image: UIImage(systemName: "play.fill")) { _ in playback.playNow(next) },
                UIAction(title: "Play Next", image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in playback.moveToTop(next) },
                UIAction(title: "Add to Up Next", image: UIImage(systemName: "text.append")) { _ in playback.addToQueue(next) },
            ])
        }
        if !more.isEmpty { queue.append(UIMenu(title: "More Like This", children: Array(more))) }
        let upNextMenu = UIMenu(title: "Up Next", image: UIImage(systemName: "list.bullet"), children: queue)
        let leveling = UIAction(
            title: "Even Out Volume",
            image: UIImage(systemName: "speaker.wave.2"),
            state: playback.levelingOn ? .on : .off
        ) { _ in playback.setLeveling(!playback.levelingOn) }
        // Three buttons at most, like Apple's own: Start from the beginning, Up Next, and one for captions and sound.
        captionChoices.append(UIMenu(title: "Sound", options: .displayInline, children: [leveling]))
        let captions = UIMenu(title: "Captions", image: UIImage(systemName: "captions.bubble"), children: captionChoices)
        let restart = UIAction(title: "Start from the beginning", image: UIImage(systemName: "backward.end.fill")) { _ in
            playback.engine?.seek(to: 0)
            playback.engine?.play()
        }
        if playback.isExtra { return [restart, leveling, sleepMenu] }
        return playback.upNext.isEmpty && playback.moreLikeThis.isEmpty ? [restart, captions, sleepMenu] : [restart, upNextMenu, captions, sleepMenu]
    }

    /// Off, 15, 30, 45 minutes, 1 hour, 90 minutes, 2 hours. Its name shows the time left.
    private var sleepMenu: UIMenu {
        let timer = SleepTimer.shared
        let options: [Int?] = [nil] + SleepTimer.choices.map(Optional.some)
        let picks = options.map { minutes in
            UIAction(title: SleepTimer.name(minutes), state: (timer.isOn ? timer.chosen == minutes : minutes == nil) ? .on : .off) { _ in
                if let minutes { timer.start(minutes: minutes) } else { timer.turnOff() }
            }
        }
        return UIMenu(
            title: sleepLabel.map { "Sleep Timer · \($0) left" } ?? "Sleep Timer",
            image: UIImage(systemName: sleepLabel == nil ? "moon.zzz" : "moon.zzz.fill"),
            options: .singleSelection,
            children: picks
        )
    }

    static func queueName(_ item: PlexItem) -> String {
        item.isEpisode ? "\(item.familyTitle) · S\(item.parentIndex ?? 0) E\(item.index ?? 0)" : item.title
    }

    private static func metadata(title: String, subtitle: String?) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let entry = AVMutableMetadataItem()
            entry.identifier = identifier
            entry.value = value as NSString
            entry.extendedLanguageTag = "und"
            return entry.copy() as! AVMetadataItem
        }
        var items = [item(.commonIdentifierTitle, title)]
        if let subtitle { items.append(item(.iTunesMetadataTrackSubTitle, subtitle)) }
        return items
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        let onExit: () -> Void
        var overlay: UIViewController?
        weak var labelled: AVPlayerItem?

        init(onExit: @escaping () -> Void) { self.onExit = onExit }

        // MARK: Skipping without tvOS's subtitles

        /// tvOS turns subtitles on for 10 to 30 seconds whenever Apple's player skips back, and has
        /// no switch for it, and captions should be either on or off. So a
        /// click on the left or right of the clickpad jumps 10 seconds here instead, which tvOS
        /// doesn't treat as its skip. Holding still scans as Apple's player always has.
        private weak var controller: AVPlayerViewController?
        /// Whether the player's bar is up. Then left and right belong to the bar.
        fileprivate var barShowing = false

        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  willTransitionToVisibilityOfTransportBar visible: Bool,
                                  with coordinator: AVPlayerViewControllerAnimationCoordinator) {
            barShowing = visible
        }

        func catchSkips(on controller: AVPlayerViewController) {
            self.controller = controller
            for (type, step) in [(UIPress.PressType.leftArrow, -10.0), (.rightArrow, 10.0)] {
                let click = ClickCatcher(press: type, target: self, action: step < 0 ? #selector(back) : #selector(forward))
                click.delegate = self
                controller.view.addGestureRecognizer(click)
            }
        }

        @objc private func back() { jump(-10) }
        @objc private func forward() { jump(10) }

        private func jump(_ step: Double) {
            guard let player = controller?.player, let item = player.currentItem else { return }
            let now = player.currentTime().seconds
            guard now.isFinite else { return }
            var target = max(0, now + step)
            let length = item.duration.seconds
            if length.isFinite, length > 0 { target = min(target, max(0, length - 1)) }
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }
}

/// Takes a short click of one arrow away from Apple's player. The player sees nothing of a click
/// this keeps. A press held longer than a moment goes on to the player, so it still scans.
private final class ClickCatcher: UIGestureRecognizer {
    private let press: UIPress.PressType
    private var timer: Timer?

    init(press: UIPress.PressType, target: Any, action: Selector) {
        self.press = press
        super.init(target: target, action: action)
        allowedPressTypes = [NSNumber(value: press.rawValue)]
        allowedTouchTypes = []
        // Hold the press back from the player until this decides.
        delaysTouchesBegan = true
        delaysTouchesEnded = true
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.type == press }) else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            guard let self, self.state == .possible else { return }
            self.state = .failed
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.type == press }), state == .possible else { return }
        timer?.invalidate()
        state = .recognized
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        timer?.invalidate()
        state = .failed
    }

    override func reset() {
        super.reset()
        timer?.invalidate()
        timer = nil
    }
}

extension TVSystemPlayer.Coordinator: UIGestureRecognizerDelegate {
    /// Only while the player's bar is hidden. With the bar up, left and right move along it as usual.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        !barShowing
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }

    /// The player's own press handling waits until a click has been kept or let go.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        !(other is ClickCatcher)
    }
}

/// Subtitle lines from a Plex file, over Apple's player.
private struct SubtitleLayer: View {
    let playback: TVPlayback

    var body: some View {
        if let engine = playback.engine, !playback.cues.isEmpty {
            TVSubtitleText(state: engine.state, cues: playback.cues, delay: playback.captionDelay, note: playback.madeNote)
        }
    }
}

struct TVSubtitleText: View {
    let state: PlayerState
    let cues: [SubtitleCue]
    var raised = false
    /// Seconds later (+) or earlier (-) than the file says.
    var delay: Double = 0
    /// Shown small over the line, like who made the captions.
    var note: String?

    var body: some View {
        VStack(spacing: 10) {
            Spacer()
            if let cue = SubtitleParser.cue(at: state.time - delay, in: cues) {
                if let note {
                    Text(note).font(.system(size: 26, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.45)))
                }
                Text(cue.text)
                    .font(.system(size: 44, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 3)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.45)))
            }
        }
        .padding(.horizontal, 160)
        .padding(.bottom, raised ? 220 : 70)
        .allowsHitTesting(false)
    }
}

// MARK: - mpv with Miru's controls

/// For files only mpv plays. Works like Apple's player and Infuse: click pauses, a click on
/// left or right jumps 10 seconds, holding left or right rewinds or fast-forwards (faster the
/// longer it's held), up offers Start Over, down opens a short panel, Back leaves. Paused, a
/// slide on the touch surface scrubs along the bar; a click plays from there, Back cancels.
private struct TVRemotePlayer: View {
    let playback: TVPlayback
    let engine: PlayerEngine
    let onExit: () -> Void

    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showPanel = false
    @State private var showRestart = false
    @State private var scan = RemoteScan()
    @FocusState private var focus: Spot?

    private enum Spot: Hashable { case surface, restart, sleepNotice }

    private var sleepNotice: Bool { SleepTimer.shared.noticeShowing }

    private var shownTime: Double { scan.showsTarget ? scan.target : engine.state.time }

    var body: some View {
        ZStack {
            EngineView(engine: engine).ignoresSafeArea()
            if !playback.cues.isEmpty { TVSubtitleText(state: engine.state, cues: playback.cues, raised: controlsVisible, delay: playback.captionDelay, note: playback.madeNote) }
            if controlsVisible && !showPanel { controls.transition(.opacity) }
            TVRemotePresses { direction, down in pressed(direction, down: down) }
                .frame(width: 0, height: 0)
            TVTouchScrub(
                onDrag: { x, y, speed in
                    guard !showPanel, !showRestart, !sleepNotice else { return }
                    scan.dragged(x: x, y: y, speed: speed)
                },
                onEnd: { scan.dragEnded() }
            )
            .frame(width: 0, height: 0)
            Button(action: togglePlay) { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                .buttonStyle(SurfaceStyle())
                .focused($focus, equals: .surface)
                .disabled(showPanel || showRestart || sleepNotice)
                .onMoveCommand(perform: moved)
                .ignoresSafeArea()
            if showRestart && !showPanel { restartButton }
            if sleepNotice { TVSleepNotice(isKid: false, focus: $focus, spot: .sleepNotice) }
            if showPanel {
                TVTrackPanel(playback: playback) { closePanel() }
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeOut(duration: 0.2), value: controlsVisible)
        // So a change of captions can be seen while the panel is still open.
        .onChange(of: showPanel) { _, open in engine.raiseSubtitles(open) }
        .onPlayPauseCommand(perform: togglePlay)
        .onExitCommand {
            if scan.isScrubbing { scan.cancelScrub() } else if showPanel { closePanel() } else if showRestart { closeRestart() } else { onExit() }
        }
        .onAppear {
            focus = .surface
            scan.attach(engine)
            scan.onActivity = { keepControls() }
            if playback.controlsShownOnce {
                controlsVisible = false
            } else {
                playback.controlsShownOnce = true
                keepControls()
            }
        }
        .onDisappear { scan.cancel() }
        // If the remote ever wanders off the player, every button but play/pause would seem dead.
        .onChange(of: focus) { _, now in
            if now == nil, !showPanel, !showRestart, !sleepNotice { refocus() }
        }
        // A minute before the sleep timer ends, its notice takes the remote; then the video gets it back.
        .onChange(of: sleepNotice) { _, showing in
            if showing {
                scan.cancelScrub()
                showPanel = false
                showRestart = false
                Task { @MainActor in focus = .sleepNotice }
            } else {
                refocus()
            }
        }
    }

    private var controls: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.65), .clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Text(playback.title).font(.title2.weight(.bold)).foregroundStyle(.white)
                    Spacer()
                    TVSleepBadge()
                }
                if let subtitle = playback.subtitle { Text(subtitle).font(.headline).foregroundStyle(Marquee.dim) }
                Spacer()
                if playback.inIntro || (playback.nearEnd && playback.hasNext) {
                    Text(playback.inIntro ? "↓ Skip Intro" : "↓ \(playback.nextLabel)")
                        .font(.callout).foregroundStyle(Marquee.gold)
                }
                HStack(spacing: 20) {
                    if let direction = scan.direction {
                        HStack(spacing: 6) {
                            Image(systemName: direction == .back ? "backward.fill" : "forward.fill")
                            Text(scan.speedLabel)
                        }
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Marquee.gold)
                    } else {
                        Image(systemName: engine.state.isPlaying ? "pause.fill" : "play.fill").font(.title3)
                    }
                    Text(Self.clock(shownTime))
                    if scan.isScrubbing {
                        Text(scan.scrubLabel).foregroundStyle(Marquee.gold)
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.3))
                            Capsule().fill(Marquee.gold)
                                .frame(width: max(8, proxy.size.width * (engine.state.duration > 0 ? min(1, shownTime / engine.state.duration) : 0)))
                        }
                    }
                    .frame(height: 10)
                    Text("-" + Self.clock(max(0, engine.state.duration - shownTime)))
                    if playback.speed != 1 {
                        Text(PlaybackSpeed.name(playback.speed)).foregroundStyle(Marquee.gold)
                    }
                }
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
                Text(hintLine)
                    .font(.callout).foregroundStyle(scan.isScrubbing ? .white : Marquee.faint)
            }
            .padding(.horizontal, 90)
            .padding(.vertical, 60)
        }
        .allowsHitTesting(false)
    }

    private var hintLine: String {
        if scan.isScrubbing { return "Click to play from here    ← → 10 sec    Back to stay where you were" }
        let rest = "↑ Start from the beginning    ↓ Up Next, captions, audio, speed, sleep timer"
        return engine.state.isPlaying
            ? "← → click 10 sec, hold to rewind or fast-forward    " + rest
            : "Swipe on the touch surface to scrub    ← → click 10 sec    " + rest
    }

    private var restartButton: some View {
        VStack(spacing: 12) {
            Button {
                scan.restart()
                closeRestart()
            } label: {
                Label("Start from the beginning", systemImage: "backward.end.fill").font(.headline)
            }
            .focused($focus, equals: .restart)
            .onMoveCommand { direction in if direction == .down { closeRestart() } }
            Text("Click to start again. Press down to go back.").font(.callout).foregroundStyle(Marquee.dim)
            Spacer()
        }
        .padding(.top, 140)
        .transition(.opacity)
    }

    private func togglePlay() {
        if scan.isScrubbing {
            scan.commitScrub()
            keepControls()
            return
        }
        guard !scan.isScanning else { return }
        if engine.state.isPlaying { engine.pause() } else { engine.play() }
        keepControls()
    }

    private func pressed(_ direction: RemoteScan.Direction, down: Bool) {
        guard !showPanel, !showRestart, !sleepNotice else {
            if !down { scan.pressEnded(direction) }
            return
        }
        if down { scan.pressBegan(direction) } else { scan.pressEnded(direction) }
    }

    private func moved(_ direction: MoveCommandDirection) {
        // A scrub's swipe is the scrub's, not a 10-second jump or a panel.
        guard !scan.touchOwnsMoves else { keepControls(); return }
        // A brush of the touch pad counts as a move, so the first one only wakes the controls.
        guard controlsVisible else { keepControls(); return }
        switch direction {
        // A click is handled by its press, so holding can rewind. A swipe jumps here.
        case .left: if !scan.handlesMoves { scan.jump(.back) }
        case .right: if !scan.handlesMoves { scan.jump(.forward) }
        case .up:
            if engine.state.time > 5 {
                withAnimation(.easeOut(duration: 0.2)) { showRestart = true }
                focus = .restart
            }
        case .down:
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showPanel = true }
        default: break
        }
        keepControls()
    }

    private func closePanel() {
        withAnimation(.easeOut(duration: 0.2)) { showPanel = false }
        refocus()
        keepControls()
    }

    private func closeRestart() {
        withAnimation(.easeOut(duration: 0.2)) { showRestart = false }
        refocus()
        keepControls()
    }

    /// Hands the remote back to the player. The surface is still switched off for a moment
    /// after a panel closes, so it keeps trying until focus lands; otherwise nothing would have
    /// the remote and every button would seem dead.
    private func refocus() {
        Task { @MainActor in
            for _ in 0..<10 {
                focus = .surface
                try? await Task.sleep(for: .milliseconds(60))
                if focus == .surface { return }
            }
        }
    }

    private func keepControls() {
        controlsVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, engine.state.isPlaying, !scan.showsTarget, !showRestart else { return }
            controlsVisible = false
        }
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }
}

private struct SurfaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// The panel under the mpv player, laid out like Infuse's: one row of tabs, and under it only
/// the chosen tab's choices. It opens on the first button (Skip Intro when that's showing),
/// left and right move along a row, down goes into the choices, up from the tabs closes it.
private struct TVTrackPanel: View {
    let playback: TVPlayback
    let onClose: () -> Void

    enum Tab: String, Hashable, CaseIterable {
        case upNext = "Up Next", captions = "Captions", audio = "Audio", speed = "Speed", sleep = "Sleep"
    }

    private enum Spot: Hashable {
        case action(String)
        case tab(Tab)
        case choice(String)
    }

    @State private var tab: Tab = .captions
    @FocusState private var focus: Spot?

    /// The remote is on one menu's choices, so the other menus can't take it until it goes back up.
    private var inChoices: Bool {
        if case .choice? = focus { return true }
        return false
    }

    private var tabs: [Tab] {
        Tab.allCases.filter { tab in
            switch tab {
            case .upNext: !playback.upNext.isEmpty || !playback.moreLikeThis.isEmpty
            case .captions: true
            case .audio: playback.audioTracks.count > 1 || MPVPlayerEngine.canLevel || playback.engine is ApplePlayerEngine
            case .speed, .sleep: true
            }
        }
    }

    /// Where focus lands when the panel opens.
    private var firstSpot: Spot {
        if playback.inIntro { return .action("intro") }
        if playback.hasNext && playback.nearEnd { return .action("next") }
        return .tab(tabs.first ?? .captions)
    }

    var body: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 18) {
                    if playback.inIntro {
                        actionButton("Skip Intro", symbol: "forward.fill", id: "intro") { playback.skipIntro(); onClose() }
                    }
                    if playback.hasNext {
                        actionButton(playback.nextLabel, symbol: "forward.end.fill", id: "next") { playback.playNext(); onClose() }
                    }
                    ForEach(tabs, id: \.self) { item in
                        Button { tab = item } label: {
                            Text(item == .sleep && SleepTimer.shared.isOn ? "Sleep · \(SleepTimer.shared.label)" : item.rawValue)
                                .font(.headline)
                                // Skip Intro and Next Episode can join the row, so names shrink before they cut off.
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .monospacedDigit()
                                .padding(.bottom, 4)
                                .overlay(alignment: .bottom) {
                                    if tab == item { Capsule().fill(Marquee.gold).frame(height: 4).offset(y: 8) }
                                }
                        }
                        .focused($focus, equals: .tab(item))
                        .disabled(inChoices && tab != item)
                    }
                }
                .onMoveCommand { direction in if direction == .up { onClose() } }
                .focusSection()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 20) { choices }.padding(.vertical, 16)
                }
                .scrollClipDisabled()
                // Up goes back to this menu's own tab, even from a choice with nothing right above it.
                .onMoveCommand { direction in if direction == .up { focus = .tab(tab) } }
                .focusSection()
                Text(hint).font(.callout).foregroundStyle(Marquee.faint)
            }
            .padding(.horizontal, 90)
            .padding(.vertical, 50)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [.black.opacity(0), .black.opacity(0.9), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom))
        }
        .defaultFocus($focus, firstSpot)
        .onChange(of: focus) { _, spot in
            // Moving along the tabs switches what's under them, as in Infuse.
            if case .tab(let picked)? = spot { tab = picked }
        }
        .onAppear {
            tab = tabs.first ?? .captions
            let start = firstSpot
            // The player surface lets go of the remote a moment after the panel appears.
            Task { @MainActor in
                for _ in 0..<8 where focus == nil {
                    focus = start
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        }
    }

    private var hint: String {
        switch tab {
        case .upNext: "Click to play. Hold one to play next or add it. Press Back to close."
        case .captions, .audio, .speed, .sleep: "Press down to choose. Press Back to close."
        }
    }

    @ViewBuilder
    private var choices: some View {
        switch tab {
        case .upNext:
            ForEach(Array(playback.upNext.prefix(20).enumerated()), id: \.element.id) { index, next in
                Button { playback.jump(to: next); onClose() } label: {
                    Text("\(index + 1). \(TVSystemPlayerNames.name(next))").lineLimit(1).font(.callout.weight(.semibold))
                }
                .focused($focus, equals: .choice("queue \(next.id)"))
                .contextMenu {
                    Button("Play Now", systemImage: "play.fill") { playback.jump(to: next); onClose() }
                    Button("Move to Top", systemImage: "arrow.up.to.line") { playback.moveToTop(next) }
                    Button("Remove", systemImage: "minus.circle", role: .destructive) { playback.remove(next) }
                }
            }
            if playback.upNext.count > 1 {
                chip("Shuffle", symbol: "shuffle", on: false) { playback.shuffleQueue() }
            }
            ForEach(playback.moreLikeThis.prefix(15)) { next in
                Button { playback.playNow(next); onClose() } label: {
                    Label(TVSystemPlayerNames.name(next), systemImage: "sparkles").lineLimit(1).font(.callout.weight(.semibold))
                }
                .focused($focus, equals: .choice("more \(next.id)"))
                .contextMenu {
                    Button("Play Now", systemImage: "play.fill") { playback.playNow(next); onClose() }
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { playback.moveToTop(next) }
                    Button("Add to Up Next", systemImage: "text.append") { playback.addToQueue(next) }
                }
            }
        case .captions:
            chip("Off", symbol: nil, on: !playback.captionsShowing) { playback.subtitlesOff(remember: true) }
            if playback.needsEnglish {
                chip(playback.fetchingCaptions ? "Finding English…" : "English (find online)", symbol: nil, on: false, id: "find") { playback.findEnglish() }
            }
            ForEach(playback.captionTracks, id: \.track.id) { track, name in
                chip(name, symbol: nil, on: track.selected, id: "track \(track.id)") { playback.pickSubtitle(track) }
            }
            ForEach(playback.externals) { file in
                chip(file.label, symbol: nil, on: playback.chosenExternal == file, id: "file \(file.id)") { playback.pickExternal(file) }
            }
            if let note = playback.captionNote { Text(note).font(.callout).foregroundStyle(.orange) }
            if playback.canNudgeCaptions {
                chip("Earlier", symbol: "backward.fill", on: false) { playback.nudgeCaptions(-0.5) }
                chip("Later · \(playback.captionDelayLabel)", symbol: "forward.fill", on: false, id: "later") { playback.nudgeCaptions(0.5) }
                if playback.captionDelay != 0 {
                    chip("Reset Timing", symbol: "arrow.uturn.backward", on: false) { playback.nudgeCaptions(nil) }
                }
            }
            if playback.canFixCaptions {
                chip("Wrong captions? Find others", symbol: "text.magnifyingglass", on: false) {
                    playback.showingCaptionChoices = true
                }
            }
        case .audio:
            ForEach(playback.audioTracks) { track in
                chip(playback.label(for: track), symbol: nil, on: track.selected, id: "track \(track.id)") { playback.pickAudio(track) }
            }
            // mpv can't level the volume (see MPVPlayerEngine.canLevel), so the switch only shows when it would work.
            if MPVPlayerEngine.canLevel || playback.engine is ApplePlayerEngine {
                chip("Even Out Volume", symbol: "speaker.wave.2", on: playback.levelingOn) {
                    playback.setLeveling(!playback.levelingOn)
                }
            }
        case .speed:
            ForEach(PlaybackSpeed.choices, id: \.self) { speed in
                chip(PlaybackSpeed.name(speed), symbol: nil, on: playback.speed == speed) { playback.setSpeed(speed) }
            }
        case .sleep:
            let timer = SleepTimer.shared
            chip("Off", symbol: nil, on: !timer.isOn) { timer.turnOff() }
            ForEach(SleepTimer.choices, id: \.self) { minutes in
                chip(SleepTimer.name(minutes), symbol: nil, on: timer.isOn && timer.chosen == minutes) { timer.start(minutes: minutes) }
            }
        }
    }

    private func actionButton(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.headline)
        }
        .focused($focus, equals: .action(id))
        .disabled(inChoices)
    }

    private func chip(_ title: String, symbol: String?, on: Bool, id: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol { Image(systemName: symbol) }
                Text(title).lineLimit(1)
                if on { Image(systemName: "checkmark") }
            }
            .font(.callout.weight(.semibold))
        }
        // The menu's name keeps two menus' "Off" apart.
        .focused($focus, equals: .choice("\(tab.rawValue) \(id ?? title)"))
    }
}

private struct PlainSurface: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// Names for queue entries, shared by both player screens.
enum TVSystemPlayerNames {
    static func name(_ item: PlexItem) -> String {
        item.isEpisode ? "\(item.familyTitle) · S\(item.parentIndex ?? 0) E\(item.index ?? 0)" : item.title
    }
}

/// Every English caption file online for this title, the ones made for this video first.
/// Picking one replaces the old file on the server, so every device gets the fix. Same as the phone.
struct TVCaptionChoices: View {
    let playback: TVPlayback
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [CaptionMatch.Ranked]?
    @State private var working: String?
    @State private var note: String?

    var body: some View {
        ZStack {
            Marquee.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                Text("Caption Files").font(.title2.weight(.bold)).foregroundStyle(.white)
                if let note { Text(note).font(.headline).foregroundStyle(.orange) }
                if let choices {
                    if choices.isEmpty {
                        Text("No other English captions online for this one.").foregroundStyle(Marquee.dim)
                    } else {
                        List {
                            let likely = choices.filter(\.likely)
                            let unlikely = choices.filter { !$0.likely }
                            if !likely.isEmpty {
                                Section {
                                    ForEach(Array(likely.enumerated()), id: \.element.id) { index, choice in row(choice, best: index == 0) }
                                } footer: {
                                    Text("Names closest to your video file come first. Their timing usually matches best.")
                                }
                            }
                            if !unlikely.isEmpty {
                                Section("Probably for something else") {
                                    ForEach(unlikely) { row($0, best: false) }
                                }
                            }
                        }
                    }
                } else {
                    HStack(spacing: 20) {
                        ProgressView()
                        Text("Looking online…").foregroundStyle(Marquee.dim)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 160)
            .padding(.top, 70)
        }
        .disabled(working != nil)
        .task { if choices == nil { choices = await playback.captionChoices() } }
    }

    private func row(_ choice: CaptionMatch.Ranked, best: Bool) -> some View {
        Button { use(choice) } label: {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(choice.file.name).font(.headline).lineLimit(2)
                    if best {
                        Text("Best match for your file").font(.caption.weight(.semibold)).foregroundStyle(Marquee.gold)
                    } else if let problem = choice.problem {
                        Text(problem).font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 12)
                if working == choice.id {
                    ProgressView()
                } else if isShowing(choice) {
                    Image(systemName: "checkmark").foregroundStyle(Marquee.gold)
                }
            }
        }
    }

    private func isShowing(_ choice: CaptionMatch.Ranked) -> Bool {
        playback.currentCaptionShowing && choice.file.title == playback.currentCaptionName
    }

    private func use(_ choice: CaptionMatch.Ranked) {
        guard working == nil, !isShowing(choice) else { return }
        working = choice.id
        note = nil
        Task {
            let fits = await playback.useCaption(choice.file)
            working = nil
            switch fits {
            case .some(true): dismiss()
            case .some(false): note = "Switched, but this file's length doesn't line up with the video. If the words don't match, try another."
            case .none: note = "Couldn't get that file right now. Try another."
            }
        }
    }
}
