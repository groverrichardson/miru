import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Plays podcast episodes on the TV, like the phone's player: play starts one now, + puts one in
/// Up Next. One player for the whole app, so it keeps going while they look around. The TV is
/// the speaker, so there's no Google speaker casting here.
@Observable
@MainActor
final class ListenPlayer: NSObject {
    static let shared = ListenPlayer()

    private(set) var lineUp: [PodcastEpisode] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    /// Asked to play, still fetching the sound.
    private(set) var isLoading = false
    /// The big player screen is open.
    var showingPlayer = false
    /// Whether the current episode has been started. One only added to Up Next waits for play.
    private var started = false
    private(set) var time: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Starts over at the top when the last one ends (the favorites button).
    private(set) var repeats = false
    /// When the sleep timer stops it. nil = off.
    private(set) var sleepAt: Date?

    var current: PodcastEpisode? { lineUp.indices.contains(index) ? lineUp[index] : nil }
    func position() -> TimeInterval { time }
    var hasLineUp: Bool { !lineUp.isEmpty }
    /// What plays after the current one, in order.
    var upNext: [PodcastEpisode] { index + 1 < lineUp.count ? Array(lineUp[(index + 1)...]) : [] }
    func isCurrent(_ episode: PodcastEpisode) -> Bool { current?.id == episode.id }
    func isQueued(_ episode: PodcastEpisode) -> Bool { upNext.contains { $0.id == episode.id } }

    private let local = AVPlayer()
    private var timeObserver: Any?
    private var sleepTask: Task<Void, Never>?
    private var statusObservation: NSKeyValueObservation?

    override private init() {
        super.init()
        timeObserver = local.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = now.seconds.isFinite ? now.seconds : 0
                if let length = self.local.currentItem?.duration.seconds, length.isFinite, length != self.duration { self.duration = length }
            }
        }
        // The play button follows the real player at once, loading included.
        statusObservation = local.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = status != .paused
                self.isLoading = status == .waitingToPlayAtSpecifiedRate
            }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, (note.object as? AVPlayerItem) === self.local.currentItem else { return }
                self.finishedOne()
            }
        }
        setUpRemoteCommands()
    }

    // MARK: The line-up

    /// Puts one at the end of Up Next. With nothing on, it waits as the current one until play.
    func add(_ episode: PodcastEpisode) {
        guard !isQueued(episode) else { return }
        repeats = false
        if current == nil {
            // Nothing on (or the last one finished): it becomes the one to play next.
            lineUp.append(episode)
            index = lineUp.count - 1
            started = false
            time = 0
            duration = episode.duration ?? 0
            return
        }
        lineUp.append(episode)
    }

    func contains(_ episode: PodcastEpisode) -> Bool { isCurrent(episode) || isQueued(episode) }

    /// Plays this one right now. Up Next stays as it was and carries on after it.
    /// Pressing the one already on just keeps it going, so a second press never starts it over.
    func playNow(_ episode: PodcastEpisode) {
        if isCurrent(episode) {
            if !started { start(at: index) } else if !isPlaying { play() }
            return
        }
        repeats = false
        if let at = lineUp.firstIndex(where: { $0.id == episode.id }) {
            lineUp.remove(at: at)
            if at < index { index -= 1 }
        }
        // A current one that never started goes back to the front of Up Next.
        let spot = current == nil ? lineUp.count : (started ? index + 1 : index)
        lineUp.insert(episode, at: spot)
        start(at: spot)
    }

    /// Plays a whole list over and over, like their favorites at bedtime.
    func playLooping(_ episodes: [PodcastEpisode]) {
        guard !episodes.isEmpty else { return }
        lineUp = episodes
        repeats = true
        start(at: 0)
    }

    /// Takes episodes out of Up Next (offsets count from its first one).
    func removeUpNext(at offsets: IndexSet) {
        let base = index + 1
        lineUp.remove(atOffsets: IndexSet(offsets.map { $0 + base }))
    }

    /// Changes Up Next's order (offsets count from its first one).
    func moveUpNext(from source: IndexSet, to destination: Int) {
        let base = index + 1
        lineUp.move(fromOffsets: IndexSet(source.map { $0 + base }), toOffset: destination + base)
    }

    func clear() { stop() }

    // MARK: Controls

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard current != nil else { return }
        if !started { start(at: index); return }
        AppleMusic.shared.pause()
        activateAudio()
        local.play()
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        local.pause()
        isPlaying = false
        updateNowPlaying()
    }

    func next() {
        guard !lineUp.isEmpty else { return }
        if index + 1 < lineUp.count { start(at: index + 1) } else if repeats { start(at: 0) }
    }

    func previous() {
        if time > 5 || index == 0 { seek(to: 0) } else { start(at: index - 1) }
    }

    func skip(_ seconds: TimeInterval) { seek(to: max(0, min(duration, time + seconds))) }

    func seek(to seconds: TimeInterval) {
        local.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        time = seconds
    }

    func stop() {
        local.replaceCurrentItem(with: nil)
        lineUp = []
        index = 0
        isPlaying = false
        isLoading = false
        started = false
        showingPlayer = false
        time = 0
        duration = 0
        repeats = false
        setSleepTimer(minutes: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// Stops playing after this many minutes. nil turns the timer off.
    func setSleepTimer(minutes: Int?) {
        sleepTask?.cancel()
        guard let minutes else { sleepAt = nil; return }
        let at = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepAt = at
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(at.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            self?.pause()
            self?.sleepAt = nil
        }
    }

    // MARK: Playing

    private func start(at newIndex: Int) {
        guard lineUp.indices.contains(newIndex) else { return }
        AppleMusic.shared.pause()
        index = newIndex
        started = true
        time = 0
        duration = lineUp[newIndex].duration ?? 0
        if let url = URL(string: lineUp[newIndex].audioURL) {
            activateAudio()
            local.replaceCurrentItem(with: AVPlayerItem(url: url))
            local.play()
            isLoading = true
        }
        isPlaying = true
        updateNowPlaying()
    }

    private func finishedOne() {
        if index + 1 < lineUp.count {
            start(at: index + 1)
        } else if repeats {
            start(at: 0)
        } else {
            // End of Up Next: nothing is on any more. They can press any one to hear it again.
            local.replaceCurrentItem(with: nil)
            index = lineUp.count
            started = false
            isPlaying = false
            isLoading = false
            time = 0
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    private func activateAudio() {
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
        try? audio.setActive(true)
    }

    // MARK: Remote and Control Center

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.previous(); return .success }
    }

    private func updateNowPlaying() {
        guard let current else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.showTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1 : 0,
        ]
    }
}
