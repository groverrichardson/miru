import AVFoundation
import Foundation
import Libmpv
import os
import UIKit

/// In MiruLeveler.c. 1 when Miru's own sound filter is in the player's library and fits its version.
@_silgen_name("miru_leveler_ready") private func miruLevelerReady() -> Int32

/// CAMetalLayer with the two workarounds mpv's Vulkan output needs on Apple devices.
private final class MPVMetalLayer: CAMetalLayer {
    /// Frames mpv has asked to draw. Read by the black-picture check, from another thread.
    private let drawn = OSAllocatedUnfairLock(initialState: 0)
    var framesDrawn: Int { drawn.withLock { $0 } }

    override func nextDrawable() -> CAMetalDrawable? {
        drawn.withLock { $0 += 1 }
        return super.nextDrawable()
    }

    // MoltenVK briefly sets a 1x1 size to finish presenting, which flickers.
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 { super.drawableSize = newValue }
        }
    }

    #if !os(tvOS)
    // HDR mode can only be switched on from the main thread.
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread {
                super.wantsExtendedDynamicRangeContent = newValue
            } else {
                DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue }
            }
        }
    }
    #endif
}

private final class MPVHostView: UIView {
    let metalLayer = MPVMetalLayer()
    /// Called on each layout once this view is on a screen at a real size.
    var onScreen: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        // A starting size, so mpv can set up its picture even if it starts before this view has
        // been laid out (flipping fast through Live TV). Layout sets the real size right after.
        metalLayer.drawableSize = CGSize(width: 1920, height: 1080)
        layer.addSublayer(metalLayer)
        // Opening or closing the Duo moves the app to the other screen, which can change the size
        // and sharpness without the usual layout pass that a rotation gets. Lay out again then too.
        registerForTraitChanges([UITraitDisplayScale.self, UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) {
            (view: MPVHostView, _: UITraitCollection) in
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()
    }

    override var bounds: CGRect {
        didSet { if bounds.size != oldValue.size { setNeedsLayout() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // No animation: a resize should take effect at once, not slide into place.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.frame = bounds
        // The screen this view is on (the Duo's two screens can differ). Before the view is on a
        // screen there is nothing to match; layout runs again once it is.
        if let screen = window?.windowScene?.screen {
            metalLayer.contentsScale = screen.nativeScale
        }
        // The drawing surface doesn't follow the frame on its own. Without this, turning the
        // device leaves the picture at its old size, stuck in a corner.
        metalLayer.drawableSize = CGSize(width: bounds.width * metalLayer.contentsScale,
                                         height: bounds.height * metalLayer.contentsScale)
        CATransaction.commit()
        if window != nil, bounds.width > 1, bounds.height > 1 { onScreen?() }
    }
}

/// Plays any file as-is using mpv (MKV, HEVC, DTS, image subtitles and the rest).
@MainActor
final class MPVPlayerEngine: PlayerEngine {
    let state = PlayerState()
    private let host = MPVHostView(frame: CGRect(x: 0, y: 0, width: 640, height: 360))
    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "mpv.events", qos: .userInitiated)
    private var observers: [NSObjectProtocol] = []
    /// What mpv's wake-up call holds: a weak line back to this player, kept alive until mpv is
    /// gone. mpv can call in on its own thread just as a player closes; holding the player itself
    /// unretained crashed when Live TV handed over to another video.
    private final class WakeBox {
        weak var engine: MPVPlayerEngine?
        init(_ engine: MPVPlayerEngine) { self.engine = engine }
    }
    private var wakeBox: Unmanaged<WakeBox>?
    /// mpv's picture is only opened once the view is on a screen. Opened on a view that isn't, it
    /// draws into a surface of no size and stays black for good, with sound, while mpv says all is
    /// well.
    private var pictureOpen = false
    private var pictureCheck: Task<Void, Never>?
    private var pictureRepairs = 0
    private var pictureIsBlack = false
    /// Reading the screen has worked at least once, so "black" can be believed.
    private static var hasSeenPicture = false

    var view: UIView { host }

    init() {
        setUp()
    }

    /// A player let go without shutdown() (a screen closing mid-start) must still stop mpv, or mpv
    /// keeps drawing into a view that no longer exists and the app crashes.
    isolated deinit {
        shutdown()
    }

    private func setUp() {
        guard let handle = mpv_create() else {
            state.failed = true
            return
        }
        mpv = handle
        mpv_request_log_messages(handle, "warn")

        var layerPointer = host.metalLayer
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layerPointer)
        mpv_set_option_string(handle, "vo", "gpu-next")
        mpv_set_option_string(handle, "gpu-api", "vulkan")
        mpv_set_option_string(handle, "gpu-context", "moltenvk")
        mpv_set_option_string(handle, "hwdec", "videotoolbox")
        mpv_set_option_string(handle, "video-rotate", "no")
        mpv_set_option_string(handle, "subs-match-os-language", "yes")
        mpv_set_option_string(handle, "subs-fallback", "yes")
        mpv_set_option_string(handle, "keep-open", "yes")
        if !Self.opensPictureOffScreen { mpv_set_option_string(handle, "vid", "no") }
        mpv_set_option_string(handle, "cache", "yes")
        mpv_set_option_string(handle, "demuxer-max-bytes", "150MiB")

        guard mpv_initialize(handle) >= 0 else {
            state.failed = true
            return
        }

        mpv_observe_property(handle, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "paused-for-cache", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "eof-reached", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "track-list/count", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "aid", MPV_FORMAT_INT64)
        mpv_observe_property(handle, 0, "sid", MPV_FORMAT_INT64)

        let box = Unmanaged.passRetained(WakeBox(self))
        wakeBox = box
        mpv_set_wakeup_callback(handle, { context in
            guard let context else { return }
            Unmanaged<WakeBox>.fromOpaque(context).takeUnretainedValue().engine?.drainEvents()
        }, box.toOpaque())

        host.onScreen = { [weak self] in self?.openPicture() }

        let center = NotificationCenter.default
        observers = [
            // Headphones came off or AirPods went back in their case. Apple's player pauses by itself; mpv went on out loud.
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
                let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
                guard reason == .oldDeviceUnavailable else { return }
                MainActor.assumeIsolated { self?.pause() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Avoids a black picture when the app comes back.
                    self?.pause()
                    self?.setString("vid", "no")
                }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.pictureOpen else { return }
                    self.setString("vid", "auto")
                    self.watchPicture()
                }
            },
        ]
    }

    // MARK: The picture

    #if DEBUG
    /// For testing the black-picture check: opens the picture too early, as early builds did.
    private static let opensPictureOffScreen = ProcessInfo.processInfo.environment["MIRU_DEV_BLACK"] != nil
    #else
    private static let opensPictureOffScreen = false
    #endif

    private func openPicture() {
        guard !pictureOpen, mpv != nil else { return }
        pictureOpen = true
        if !Self.opensPictureOffScreen { setString("vid", "auto") }
        watchPicture()
    }

    /// Looks at what is really on screen until a picture is seen. mpv reports a working output even
    /// when nothing shows, so its word isn't enough. Black for three seconds while the video plays:
    /// restart only the picture (the sound carries on), twice at most. In a scene that really is
    /// black, that can't be seen.
    private func watchPicture() {
        pictureCheck?.cancel()
        pictureRepairs = 0
        pictureIsBlack = false
        pictureCheck = Task { [weak self] in
            var blackLooks = 0
            var lastFrames = self?.host.metalLayer.framesDrawn ?? 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.mpv != nil else { return }
                // Only counts while frames are being drawn: a slow start isn't a black picture.
                let frames = self.host.metalLayer.framesDrawn
                let moving = self.state.isPlaying && !self.state.isBuffering && frames - lastFrames >= 5
                lastFrames = frames
                guard moving, UIApplication.shared.applicationState == .active, let black = self.screenIsBlack() else {
                    blackLooks = 0
                    continue
                }
                guard black else {
                    Self.hasSeenPicture = true
                    self.pictureIsBlack = false
                    return
                }
                blackLooks += 1
                guard blackLooks >= 3 else { continue }
                blackLooks = 0
                guard self.pictureRepairs < 2 else {
                    self.pictureIsBlack = true
                    return
                }
                self.pictureRepairs += 1
                #if DEBUG
                NSLog("[picture] black with sound, restarting the picture (%d)", self.pictureRepairs)
                #endif
                // The old output has to be gone first, or mpv keeps using it.
                self.setString("vid", "no")
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled, self.mpv != nil else { return }
                    if self.string("vo-configured") != "yes" { break }
                }
                self.setString("vid", "auto")
                lastFrames = self.host.metalLayer.framesDrawn
            }
        }
    }

    /// Whether the video area is black all over, read from the screen itself. Nil when it can't be read.
    private func screenIsBlack() -> Bool? {
        guard let window = host.window, !window.isHidden, host.bounds.width > 1 else { return nil }
        let width = 48, height = 27
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var drawn = false
        pixels.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            UIGraphicsPushContext(context)
            drawn = host.drawHierarchy(in: CGRect(x: 0, y: 0, width: width, height: height), afterScreenUpdates: false)
            UIGraphicsPopContext()
        }
        guard drawn else { return nil }
        return !pixels.enumerated().contains { $0.offset % 4 != 3 && $0.element > 6 }
    }

    func load(url: URL, startAt seconds: Double, autoplay: Bool) {
        guard mpv != nil else { return }
        var (url, seconds) = (url, seconds)
        #if DEBUG
        if let file = ProcessInfo.processInfo.environment["MIRU_DEV_FILE"] { (url, seconds) = (URL(fileURLWithPath: file), min(seconds, 5)) }
        #endif
        if pictureOpen { watchPicture() }
        if levelingBroke {
            // Another file, another try.
            levelingBroke = false
            setLeveling(leveling)
        }
        watchSound()
        setString("start", seconds > 1 ? String(format: "%.1f", seconds) : "0")
        // Paused before loading, so a file being made ready doesn't start by itself.
        // Out of the app (a fallback taking over after it was left), it waits for the person to come back.
        setFlag("pause", !autoplay || UIApplication.shared.applicationState == .background)
        command(["loadfile", url.absoluteString, "replace"])
    }

    func play() { setFlag("pause", false) }
    func pause() { setFlag("pause", true) }

    func seek(to seconds: Double) {
        state.time = seconds
        command(["seek", String(format: "%.2f", seconds), "absolute"])
    }

    func select(_ track: EngineTrack) {
        if track.kind == .subtitle { (wantedFile, wantedTrack) = (nil, track.id) }
        setString(track.kind == .audio ? "aid" : "sid", track.id)
        refreshTracks()
    }

    func subtitlesOff() {
        (wantedFile, wantedTrack) = (nil, "no")
        setString("sid", "no")
        refreshTracks()
    }

    func addSubtitleFile(url: URL, title: String, language: String?) -> Bool {
        wantedFile = (url, title, language)
        state.failedSubtitle = nil
        addWantedFile()
        return true
    }

    /// The subtitles last asked for: a separate file, or a track number or "no".
    private var wantedFile: (url: URL, title: String, language: String?)?
    private var wantedTrack = "no"
    private var filesAsked: [UInt64: URL] = [:]

    /// mpv fetches the file in the background, so the picture and the remote never wait for the server.
    /// "cached" shows one that's already loaded instead of adding it a second time.
    private func addWantedFile() {
        guard let mpv, let file = wantedFile else { return }
        let ask = UInt64(filesAsked.count + 1)
        filesAsked[ask] = file.url
        withCommand(["sub-add", file.url.absoluteString, "cached", file.title, file.language ?? ""]) { mpv_command_async(mpv, ask, $0) }
    }

    /// A file arrived, maybe after something else was picked. The last pick is what shows.
    private func fileAnswered(_ ask: UInt64, worked: Bool) {
        guard let url = filesAsked[ask] else { return }
        if wantedFile?.url == url {
            if !worked { wantedFile = nil; state.failedSubtitle = url }
        } else if worked {
            if wantedFile != nil { addWantedFile() } else { setString("sid", wantedTrack) }
        }
        refreshTracks()
    }

    /// mpv draws with its own graphics, which Apple's floating window can't show.
    var canFloat: Bool { false }
    func allowFloating() {}
    func startFloating() {}

    /// MPVKit's audio-filter library has no filter that levels, and asking for one it doesn't have made mpv play with
    /// no sound at all. So Miru brings its own (MiruLeveler.c), with the same rule as VolumeLeveler. Asked for only
    /// when it's really there.
    static let canLevel = miruLevelerReady() == 1

    private var leveling = false
    /// The filter failed on this file. mpv stops dead then, so the rest of it plays without.
    private(set) var levelingBroke = false
    private var soundCheck: Task<Void, Never>?

    func setLeveling(_ on: Bool) {
        guard Self.canLevel else { return }
        leveling = on
        guard !levelingBroke else { return }
        setString("af", on ? "lavfi=[mirulevel]" : "")
    }

    /// Takes the filter out and starts the sound again. Once per file.
    private func dropLeveling() {
        guard leveling, !levelingBroke, mpv != nil else { return }
        levelingBroke = true
        #if DEBUG
        NSLog("[sound] the filter broke at %.1f, going on without it", state.time)
        #endif
        let track = string("aid") ?? "auto"
        setString("af", "")
        setString("aid", "no")
        setString("aid", track == "no" ? "auto" : track)
    }

    /// mpv says so when a filter fails. In case it ever doesn't: sound that stands still while the video should be playing.
    private func watchSound() {
        soundCheck?.cancel()
        guard leveling else { return }
        soundCheck = Task { [weak self] in
            var last = "", still = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.mpv != nil, !self.levelingBroke else { return }
                let now = self.string("audio-pts") ?? "none"
                let playing = self.state.isPlaying && !self.state.isBuffering && self.string("aid") != "no" && self.string("seeking") != "yes"
                still = playing && now == last ? still + 1 : 0
                last = now
                if still >= 3 { return self.dropLeveling() }
            }
        }
    }

    var canDelaySubtitles: Bool { true }
    func setSubtitleDelay(_ seconds: Double) {
        setString("sub-delay", String(format: "%.2f", seconds))
    }

    func raiseSubtitles(_ up: Bool) { setString("sub-pos", up ? "62" : "100") }

    func setSpeed(_ speed: Float) {
        state.speed = speed
        setString("speed", String(format: "%.2f", speed))
    }

    func setVolume(_ level: Float) {
        setString("volume", String(format: "%.0f", max(0, min(1, level)) * 100))
    }

    var showsPicture: Bool { string("vo-configured") == "yes" && !(pictureIsBlack && Self.hasSeenPicture) }

    /// mpv only draws when it has a new frame.
    var frameMark: Int? { host.metalLayer.framesDrawn }
    var shownRate: Float? { nil }

    private func string(_ name: String) -> String? {
        guard let mpv, let raw = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(raw) }
        return String(cString: raw)
    }

    /// Reads mpv's track list one field at a time.
    private func refreshTracks() {
        let count = Int(string("track-list/count") ?? "") ?? 0
        var found: [EngineTrack] = []
        for number in 0..<count {
            let base = "track-list/\(number)/"
            guard let type = string(base + "type"), type == "audio" || type == "sub",
                  let id = string(base + "id") else { continue }
            let language = string(base + "lang")
            let codec = string(base + "codec")
            var title = string(base + "title") ?? ""
            if title.isEmpty {
                title = [language.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }, codec?.uppercased()]
                    .compactMap { $0 }.joined(separator: " · ")
            }
            found.append(EngineTrack(
                id: id, kind: type == "audio" ? .audio : .subtitle, title: title.isEmpty ? "Track \(id)" : title,
                language: language, fileIndex: string(base + "ff-index").flatMap(Int.init),
                isExternal: string(base + "external") == "yes", selected: string(base + "selected") == "yes",
                forced: string(base + "forced") == "yes"
            ))
        }
        state.tracks = found
        if !found.isEmpty { state.tracksKnown = true }
    }

    func shutdown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        pictureCheck?.cancel()
        soundCheck?.cancel()
        host.onScreen = nil
        guard let handle = mpv else { return }
        mpv = nil
        mpv_set_wakeup_callback(handle, nil, nil)
        let box = wakeBox
        wakeBox = nil
        // mpv draws into the host's layer by address, and may still be setting it up when a player
        // closes moments after it opened (flipping Live TV, or the phone remote starting something).
        // Keep the view alive until mpv is gone, then let it go on the main thread.
        let keep = host
        queue.async {
            mpv_terminate_destroy(handle)
            // No more wake-up calls can come once mpv is destroyed.
            box?.release()
            DispatchQueue.main.async { withExtendedLifetime(keep) {} }
        }
    }

    // MARK: mpv plumbing

    private func command(_ arguments: [String]) {
        guard let mpv else { return }
        withCommand(arguments) { mpv_command(mpv, $0) }
    }

    /// mpv copies the words before this returns.
    private func withCommand(_ arguments: [String], _ send: (UnsafeMutablePointer<UnsafePointer<CChar>?>) -> Int32) {
        var pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        defer { pointers.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        _ = pointers.withUnsafeMutableBufferPointer { send($0.baseAddress!) }
    }

    private func setString(_ name: String, _ value: String) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, name, value)
    }

    private func setFlag(_ name: String, _ value: Bool) {
        guard let mpv else { return }
        var flag: Int32 = value ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &flag)
    }

    /// Called by mpv on its own thread whenever it has news.
    private nonisolated func drainEvents() {
        queue.async { [weak self] in
            guard let self else { return }
            let handle: OpaquePointer? = DispatchQueue.main.sync { MainActor.assumeIsolated { self.mpv } }
            guard let handle else { return }
            while true {
                guard let event = mpv_wait_event(handle, 0)?.pointee, event.event_id != MPV_EVENT_NONE else { break }
                switch event.event_id {
                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let property = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee else { break }
                    let name = String(cString: property.name)
                    switch property.format {
                    case MPV_FORMAT_DOUBLE:
                        guard let value = property.data?.assumingMemoryBound(to: Double.self).pointee else { break }
                        DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(name, number: value) } }
                    case MPV_FORMAT_FLAG:
                        guard let value = property.data?.assumingMemoryBound(to: Int32.self).pointee else { break }
                        DispatchQueue.main.async { MainActor.assumeIsolated { self.apply(name, flag: value != 0) } }
                    case MPV_FORMAT_INT64, MPV_FORMAT_NONE:
                        // The track list changed, or a different track is in use (NONE means "no" subtitle).
                        if name == "track-list/count" || name == "aid" || name == "sid" {
                            DispatchQueue.main.async { MainActor.assumeIsolated { self.refreshTracks() } }
                        }
                    default:
                        break
                    }
                case MPV_EVENT_COMMAND_REPLY:
                    let (ask, worked) = (event.reply_userdata, event.error >= 0)
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.fileAnswered(ask, worked: worked) } }
                case MPV_EVENT_END_FILE:
                    guard let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee else { break }
                    if end.reason == MPV_END_FILE_REASON_ERROR {
                        DispatchQueue.main.async { MainActor.assumeIsolated { self.state.failed = true } }
                    }
                case MPV_EVENT_LOG_MESSAGE:
                    guard let message = event.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee else { break }
                    #if DEBUG
                    print("[mpv] \(String(cString: message.text))", terminator: "")
                    #endif
                    if message.log_level.rawValue <= MPV_LOG_LEVEL_ERROR.rawValue, String(cString: message.prefix).contains("lavfi") {
                        DispatchQueue.main.async { MainActor.assumeIsolated { self.dropLeveling() } }
                    }
                default:
                    break
                }
            }
        }
    }

    private func apply(_ name: String, number: Double) {
        switch name {
        case "time-pos":
            state.time = number
            state.isBuffering = false
        case "duration":
            state.duration = number
            #if DEBUG
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self else { return }
                NSLog("[sound] filter %@, going out as %@ at %@", self.string("af") ?? "", self.string("audio-out-params/channels") ?? "nothing", self.string("time-pos") ?? "")
            }
            #endif
        default: break
        }
    }

    private func apply(_ name: String, flag: Bool) {
        switch name {
        case "pause": state.isPlaying = !flag
        case "paused-for-cache": state.isBuffering = flag
        case "eof-reached": if flag { state.didFinish = true }
        default: break
        }
    }
}
