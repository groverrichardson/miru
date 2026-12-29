import AVFoundation
import IOSurface
#if os(iOS)
import AVKit
#endif
import Observation
import UIKit

/// What the player screen watches.
@Observable
@MainActor
final class PlayerState {
    var time: Double = 0
    var duration: Double = 0
    var isPlaying = false
    var isBuffering = true
    var didFinish = false
    var failed = false
    /// Audio and subtitle tracks the engine found in the file, with the one in use marked.
    var tracks: [EngineTrack] = []
    /// The file has been read, so `tracks` is all there is, even when that's nothing.
    var tracksKnown = false
    /// A separate subtitle file this engine couldn't load. Goes back to nil with the next one.
    var failedSubtitle: URL?
    var speed: Float = 1
    /// The video is floating in its own small window over other apps.
    var isFloating = false
}

/// The speeds a grown-up can pick, the same on the phone and the TV.
enum PlaybackSpeed {
    static let choices: [Float] = [0.75, 1, 1.25, 1.5, 2]
    static func name(_ speed: Float) -> String { speed == 1 ? "1×" : String(format: "%g×", speed) }
}

/// An audio or subtitle track as the engine sees it.
struct EngineTrack: Identifiable, Hashable {
    enum Kind: Hashable { case audio, subtitle }
    /// The engine's own id for it.
    let id: String
    let kind: Kind
    let title: String
    /// Language code as the file has it ("eng", "en", "jpn").
    let language: String?
    /// Position inside the file, when the engine knows it. Matches Plex's stream index.
    let fileIndex: Int?
    let isExternal: Bool
    var selected: Bool
    /// Only the foreign-language parts.
    var forced = false
}

/// A video engine. Two exist: Apple's (for files iOS plays natively) and mpv
/// (plays everything else as-is, with no converting on the server).
@MainActor
protocol PlayerEngine: AnyObject {
    var state: PlayerState { get }
    var view: UIView { get }
    /// `autoplay: false` gets the file ready and holds it on its first frame, for a seamless hand-over.
    func load(url: URL, startAt seconds: Double, autoplay: Bool)
    func play()
    func pause()
    func seek(to seconds: Double)
    func shutdown()
    func select(_ track: EngineTrack)
    func subtitlesOff()
    /// Loads a subtitle file that sits next to the video. Returns false when this engine
    /// can't, and the player draws those subtitles itself.
    func addSubtitleFile(url: URL, title: String, language: String?) -> Bool
    func setSpeed(_ speed: Float)
    /// The player's own sound level, 0 silent to 1 normal. The TV's sleep timer fades with it.
    func setVolume(_ level: Float)
    /// Whether this engine can shift the subtitles it draws itself. When it can't, the app draws
    /// separate subtitle files and shifts those.
    var canDelaySubtitles: Bool { get }
    /// Shows subtitles this many seconds later (+) or earlier (-).
    func setSubtitleDelay(_ seconds: Double)
    /// Moves the subtitles the engine draws up, clear of a panel at the bottom of the screen.
    func raiseSubtitles(_ up: Bool)
    /// Evens out loud and quiet parts on the device. Stays set across loads.
    func setLeveling(_ on: Bool)
    /// Whether this engine can float the video in a picture-in-picture window.
    var canFloat: Bool { get }
    /// Lets the video float on its own when the app is swiped away. Grown-up player only.
    func allowFloating()
    /// Floats the video now, or as soon as it is ready to.
    func startFloating()
    /// Whether a picture is actually reaching the screen. A player can play sound with a black
    /// picture when its video output failed to start; Live TV starts such a player over.
    var showsPicture: Bool { get }
    /// Changes whenever a new video frame reaches the screen. Nil when it can't be told. A player's
    /// clock can run on, with sound, while the picture stands still.
    var frameMark: Int? { get }
    /// Frames a second the player says it is showing. Nil when it doesn't say.
    var shownRate: Float? { get }
}

extension PlayerEngine {
    func load(url: URL, startAt seconds: Double) { load(url: url, startAt: seconds, autoplay: true) }
    func raiseSubtitles(_ up: Bool) {}
}

enum PlayerEngineChoice {
    private static let nativeContainers: Set<String> = ["mp4", "mov", "m4v"]
    private static let nativeVideo: Set<String> = ["h264", "hevc"]
    private static let nativeAudio: Set<String> = ["aac", "ac3", "eac3", "mp3", "alac"]

    /// True when Apple's player can play the original file untouched.
    static func playsNatively(_ item: PlexItem) -> Bool {
        guard let media = item.media.first else { return false }
        // HEVC tagged "hev1" plays in Apple's player with sound and a black picture.
        // Only "hvc1" HEVC is safe there; mpv plays either.
        let videoTags = media.parts.first?.streams.filter { $0.kind == .video }.compactMap(\.codecID) ?? []
        if videoTags.contains(where: { $0.lowercased() == "hev1" }) { return false }
        return playsNatively(container: media.parts.first?.container ?? media.container, video: media.videoCodec, audio: media.audioCodec)
    }

    static func playsNatively(container: String?, video: String?, audio: String?) -> Bool {
        nativeContainers.contains((container ?? "").lowercased())
            && nativeVideo.contains((video ?? "").lowercased())
            && nativeAudio.contains((audio ?? "").lowercased())
    }

    /// Not playable as-is by Apple's player (an MKV, say), but its video and audio are, so Plex can
    /// rewrap it on the fly, no re-encoding, and Apple's player can then float it.
    static func rewrapsForApple(_ item: PlexItem) -> Bool {
        guard let media = item.media.first, !playsNatively(item) else { return false }
        return nativeVideo.contains((media.videoCodec ?? "").lowercased())
            && nativeAudio.contains((media.audioCodec ?? "").lowercased())
    }

    @MainActor static func make(for item: PlexItem) -> PlayerEngine {
        playsNatively(item) ? ApplePlayerEngine() : MPVPlayerEngine()
    }
}

/// Tells one video frame from the next by the id and edit count of the memory it sits in. Never
/// reads the picture itself: a real Apple TV, iPhone or iPad can keep frames compressed, and reading
/// those by rows runs past the end of memory. That crashed Live TV; the simulator
/// didn't show it.
enum FrameMark {
    static func of(_ frame: CVPixelBuffer) -> Int? {
        guard let surface = CVPixelBufferGetIOSurface(frame)?.takeUnretainedValue() else { return nil }
        var hasher = Hasher()
        hasher.combine(IOSurfaceGetID(surface))
        hasher.combine(IOSurfaceGetSeed(surface))
        return hasher.finalize()
    }
}

// MARK: - Apple's player

private final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

@MainActor
final class ApplePlayerEngine: PlayerEngine {
    let state = PlayerState()
    #if os(iOS)
    private var pip: AVPictureInPictureController?
    private var pipObservations: [NSKeyValueObservation] = []
    private let pipDelegate = FloatingDelegate()
    private var floatWhenReady = false
    #endif
    private let player = AVPlayer()
    private let layerView = PlayerLayerView()
    var showsPicture: Bool { layerView.playerLayer.isReadyForDisplay }

    /// Changes with each frame that reaches the screen.
    var frameMark: Int? {
        #if DEBUG
        // For testing the check: this player's picture always looks frozen.
        if ProcessInfo.processInfo.environment["MIRU_DEV_FREEZE"] != nil { return 1 }
        #endif
        guard !player.isExternalPlaybackActive, let frame = layerView.playerLayer.displayedPixelBuffer() else { return nil }
        return FrameMark.of(frame)
    }

    /// Nil on AirPlay: the frames are on the other screen, and none here isn't a fault.
    var shownRate: Float? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["MIRU_DEV_FREEZE"] != nil { return 0 }
        #endif
        return player.isExternalPlaybackActive ? nil : player.currentItem?.tracks.map(\.currentVideoFrameRate).max()
    }
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var selectionObserver: NSObjectProtocol?
    private var audible: AVMediaSelectionGroup?
    private var legible: AVMediaSelectionGroup?

    var view: UIView { layerView }

    /// The player itself, for Apple's standard TV player screen to drive.
    var avPlayer: AVPlayer { player }

    #if os(iOS)
    private var backgroundObserver: NSObjectProtocol?
    private var quietObservation: NSKeyValueObservation?
    private var otherScreenObservation: NSKeyValueObservation?
    #endif

    init() {
        layerView.backgroundColor = .black
        layerView.playerLayer.player = player
        layerView.playerLayer.videoGravity = .resizeAspect
        #if os(iOS)
        // Out of the app, a video only keeps going in its floating window or on AirPlay. Without
        // this, a movie still loading when the app was left started talking once it was ready.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.quietIfHidden() }
        }
        otherScreenObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { player, _ in
            let active = player.isExternalPlaybackActive
            Task { @MainActor in AwayVideo.set(.otherScreen, active) }
        }
        quietObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            guard player.timeControlStatus == .playing else { return }
            Task { @MainActor in self?.quietIfHidden() }
        }
        #endif
    }

    #if os(iOS)
    /// Pauses when the app is in the background with no floating window and no AirPlay. Waits a
    /// moment first, since the floating window starts just after the app is left.
    private func quietIfHidden() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, UIApplication.shared.applicationState == .background,
                  self.player.timeControlStatus != .paused,
                  self.pip?.isPictureInPictureActive != true, !self.floatWhenReady,
                  !self.player.isExternalPlaybackActive else { return }
            self.player.pause()
        }
    }
    #endif

    func load(url: URL, startAt seconds: Double, autoplay: Bool) {
        var (url, seconds) = (url, seconds)
        #if DEBUG
        // For testing without a stream from the server.
        if let file = ProcessInfo.processInfo.environment["MIRU_DEV_FILE"] { (url, seconds) = (URL(fileURLWithPath: file), min(seconds, 5)) }
        #endif
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        applyLeveling()
        if seconds > 1 {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.state.time = time.seconds.isFinite ? time.seconds : 0
                if let length = self.player.currentItem?.duration.seconds, length.isFinite, length > 0 {
                    self.state.duration = length
                }
            }
        }
        observations = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let status = player.timeControlStatus
                Task { @MainActor in
                    self?.state.isPlaying = status == .playing
                    self?.state.isBuffering = status == .waitingToPlayAtSpecifiedRate
                }
            },
            item.observe(\.status, options: [.new]) { [weak self] item, _ in
                let failed = item.status == .failed
                #if DEBUG
                if failed { NSLog("[player] failed: %@ %@", item.error.map { "\($0)" } ?? "?", item.errorLog()?.events.last?.errorComment ?? "") }
                #endif
                Task { @MainActor in if failed { self?.state.failed = true } }
            },
        ]
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.state.didFinish = true }
        }
        // tvOS can change the captions by itself (its own settings do). The check mark follows.
        selectionObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.mediaSelectionDidChangeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.selectionChanged() }
        }
        if autoplay { player.play() }
        Task { await loadTracks(of: item) }
        #if DEBUG
        // For testing: this player gives up after so many seconds.
        if let after = ProcessInfo.processInfo.environment["MIRU_DEV_FAIL_AFTER"].flatMap(Double.init) {
            Task { try? await Task.sleep(for: .seconds(after)); player.replaceCurrentItem(with: nil); state.failed = true }
        }
        #endif
    }

    private func loadTracks(of item: AVPlayerItem) async {
        let asset = item.asset
        audible = try? await asset.loadMediaSelectionGroup(for: .audible)
        legible = try? await asset.loadMediaSelectionGroup(for: .legible)
        guard player.currentItem === item else { return }
        refreshTracks()
        state.tracksKnown = true
    }

    /// The captions last asked for here. The outer nil is "nothing asked yet", the inner one "off".
    private var wantedCaptions: AVMediaSelectionOption??
    private var putBack = 0
    private var lastPutBack = Date.distantPast

    private func selectionChanged() {
        guard state.tracksKnown, let item = player.currentItem else { return }
        #if os(tvOS)
        // Apple's player screen changes the captions by itself, like when a video starts. What was picked
        // here goes back. Not endlessly in one go, in case it insists.
        if Date().timeIntervalSince(lastPutBack) > 5 { putBack = 0 }
        if let wanted = wantedCaptions, let legible, putBack < 20,
           item.currentMediaSelection.selectedMediaOption(in: legible) != wanted {
            putBack += 1
            lastPutBack = Date()
            #if DEBUG
            NSLog("[captions] changed by tvOS to %@, putting back %@", item.currentMediaSelection.selectedMediaOption(in: legible)?.displayName ?? "off", wanted?.displayName ?? "off")
            #endif
            item.select(wanted, in: legible)
        }
        #endif
        refreshTracks()
    }

    private func refreshTracks() {
        guard let item = player.currentItem else { return }
        var found: [EngineTrack] = []
        func add(_ group: AVMediaSelectionGroup?, _ kind: EngineTrack.Kind, _ prefix: String) {
            guard let group else { return }
            let chosen = item.currentMediaSelection.selectedMediaOption(in: group)
            for (number, option) in group.options.enumerated() {
                found.append(EngineTrack(
                    id: "\(prefix)\(number)", kind: kind, title: option.displayName,
                    language: option.extendedLanguageTag ?? option.locale?.language.languageCode?.identifier,
                    fileIndex: nil, isExternal: false, selected: option == chosen,
                    forced: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
                ))
            }
        }
        add(audible, .audio, "a")
        add(legible, .subtitle, "s")
        state.tracks = found
    }

    func select(_ track: EngineTrack) {
        guard let item = player.currentItem, let number = Int(track.id.dropFirst()) else { return }
        let group = track.kind == .audio ? audible : legible
        guard let group, group.options.indices.contains(number) else { return }
        if track.kind == .subtitle { (wantedCaptions, putBack) = (.some(group.options[number]), 0) }
        item.select(group.options[number], in: group)
        refreshTracks()
    }

    func subtitlesOff() {
        guard let item = player.currentItem, let legible else { return }
        (wantedCaptions, putBack) = (.some(nil), 0)
        item.select(nil, in: legible)
        refreshTracks()
    }

    func addSubtitleFile(url: URL, title: String, language: String?) -> Bool { false }

    #if os(iOS)
    var canFloat: Bool { AVPictureInPictureController.isPictureInPictureSupported() }

    func allowFloating() {
        guard pip == nil, canFloat, let controller = AVPictureInPictureController(playerLayer: layerView.playerLayer) else { return }
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.delegate = pipDelegate
        pip = controller
        pipObservations = [
            controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] controller, _ in
                let possible = controller.isPictureInPicturePossible
                Task { @MainActor in
                    guard let self, possible, self.floatWhenReady else { return }
                    self.floatWhenReady = false
                    controller.startPictureInPicture()
                }
            },
            controller.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] controller, _ in
                let active = controller.isPictureInPictureActive
                Task { @MainActor in
                    self?.state.isFloating = active
                    AwayVideo.set(.floating, active)
                }
            },
        ]
    }

    func startFloating() {
        allowFloating()
        guard let pip else { return }
        if pip.isPictureInPicturePossible { pip.startPictureInPicture() } else { floatWhenReady = true }
    }
    #else
    var canFloat: Bool { false }
    func allowFloating() {}
    func startFloating() {}
    #endif

    private var leveling = false

    func setLeveling(_ on: Bool) {
        leveling = on
        applyLeveling()
    }

    /// Works on files played directly. A rewrapped stream (for picture in picture) plays as is.
    private func applyLeveling() {
        guard let item = player.currentItem else { return }
        guard leveling else {
            item.audioMix = nil
            return
        }
        guard let asset = item.asset as? AVURLAsset, !asset.url.absoluteString.contains(".m3u8") else { return }
        Task { @MainActor [weak self] in
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
                  let self, self.leveling, self.player.currentItem === item else { return }
            item.audioMix = VolumeLeveler.audioMix(for: tracks)
        }
    }

    var canDelaySubtitles: Bool { false }
    func setSubtitleDelay(_ seconds: Double) {}

    func setSpeed(_ speed: Float) {
        state.speed = speed
        player.defaultRate = speed
        if player.timeControlStatus != .paused { player.rate = speed }
    }

    func setVolume(_ level: Float) { player.volume = level }

    func play() { player.play() }
    func pause() { player.pause() }

    func seek(to seconds: Double) {
        state.time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    #if DEBUG
    /// Players and videos not let go yet, for finding ones that pile up.
    private static var alive = 0
    @MainActor private final class Tracker { init() { ApplePlayerEngine.alive += 1 }; deinit { MainActor.assumeIsolated { ApplePlayerEngine.alive -= 1 } } }
    private let tracker = Tracker()
    static var aliveCount: Int { alive }
    #endif

    func shutdown() {
        #if os(iOS)
        if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
        backgroundObserver = nil
        quietObservation = nil
        otherScreenObservation = nil
        AwayVideo.set(.floating, false)
        AwayVideo.set(.otherScreen, false)
        pip?.stopPictureInPicture()
        pipObservations = []
        pip = nil
        #endif
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observations = []
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        player.replaceCurrentItem(with: nil)
    }
}

#if os(iOS)
/// Brings the full player back when the floating window's "return" button is tapped. The player
/// screen never went away, so there's nothing to rebuild.
private final class FloatingDelegate: NSObject, AVPictureInPictureControllerDelegate {
    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(true)
    }
}
#endif
