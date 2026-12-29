import AVFoundation
import GoogleCast
import MediaPlayer
import Observation
import UIKit

/// Plays podcast episodes, on this device (and AirPlay) or on a Google speaker, like Spotify:
/// play starts one now, + puts one in Up Next. One player for the whole app, so it keeps
/// going while they look around.
@Observable
@MainActor
final class ListenPlayer: NSObject {
    static let shared = ListenPlayer()

    private(set) var lineUp: [PodcastEpisode] = []
    /// A show to open under everything else. The shell takes it from here.
    var showToOpen: PodcastShow?

    func open(showOf episode: PodcastEpisode) {
        Task { if let show = await ListenLibrary.shared.show(for: episode) { showToOpen = show } }
    }

    private(set) var index = 0
    private(set) var isPlaying = false
    /// Asked to play, still fetching the sound.
    private(set) var isLoading = false
    /// The big player screen is open. Swiping it down tucks it into the bar at the bottom.
    var showingPlayer = false
    /// Whether the current episode has been started. One only added to Up Next waits for play.
    private var started = false
    private(set) var time: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// Starts over at the top when the last one ends (the favorites button).
    private(set) var repeats = false
    /// Name of the Google speaker it's playing on, nil when playing here.
    private(set) var castingTo: String?
    /// When the sleep timer stops it. nil = off.
    private(set) var sleepAt: Date?

    var current: PodcastEpisode? { lineUp.indices.contains(index) ? lineUp[index] : nil }

    /// Where it is now. A speaker only reports now and then, so ask it for its best guess.
    func position() -> TimeInterval {
        if castingTo != nil, let remote { return remote.approximateStreamPosition() }
        return time
    }
    var hasLineUp: Bool { !lineUp.isEmpty }
    /// What plays after the current one, in order.
    var upNext: [PodcastEpisode] { index + 1 < lineUp.count ? Array(lineUp[(index + 1)...]) : [] }
    func isCurrent(_ episode: PodcastEpisode) -> Bool { current?.id == episode.id }
    func isQueued(_ episode: PodcastEpisode) -> Bool { upNext.contains { $0.id == episode.id } }

    private let local = AVPlayer()
    private var timeObserver: Any?
    private var sleepTask: Task<Void, Never>?
    /// Episodes in a row that wouldn't play.
    private var failures = 0
    private var itemObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var remote: GCKRemoteMediaClient? {
        guard GCKCastContext.isSharedInstanceInitialized() else { return nil }
        return GCKCastContext.sharedInstance().sessionManager.currentCastSession?.remoteMediaClient
    }

    // MARK: Setup

    /// Turns on finding Google speakers. Called the first time the Listen tab opens, so the
    /// "find devices on your network" question only comes up for someone who wants to listen.
    static func setUpCasting() {
        guard !GCKCastContext.isSharedInstanceInitialized() else { return }
        let criteria = GCKDiscoveryCriteria(applicationID: kGCKDefaultMediaReceiverApplicationID)
        let options = GCKCastOptions(discoveryCriteria: criteria)
        options.physicalVolumeButtonsWillControlDeviceVolume = true
        options.suspendSessionsWhenBackgrounded = false
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().sessionManager.add(shared)
    }

    override private init() {
        super.init()
        timeObserver = local.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self, self.castingTo == nil else { return }
                self.time = now.seconds.isFinite ? now.seconds : 0
                if let length = self.local.currentItem?.duration.seconds, length.isFinite, length != self.duration { self.duration = length }
            }
        }
        // The play button follows the real player at once, loading included.
        statusObservation = local.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in
                guard let self, self.castingTo == nil else { return }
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
        // The one playing can go in Up Next too, to hear it again after.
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
        if castingTo != nil, started, let item = castItem(episode) {
            remote?.queueInsert(item, beforeItemWithID: kGCKMediaQueueInvalidItemID)
        }
    }

    /// Several at the end of Up Next, in order. Ones already waiting there stay where they are.
    func add(_ episodes: [PodcastEpisode]) {
        let waiting = Set(upNext.map(\.id))
        let new = episodes.filter { !waiting.contains($0.id) }
        guard let first = new.first else { return }
        guard new.count > 1 else { return add(first) }
        repeats = false
        if current == nil { wait(with: new) } else { lineUp += new }
        requeue()
    }

    /// Right after what's on now, in order. Ones already waiting move up.
    func addNext(_ episodes: [PodcastEpisode]) {
        guard !episodes.isEmpty else { return }
        repeats = false
        guard current != nil else { return wait(with: episodes) }
        let moving = Set(episodes.map(\.id))
        let rest = upNext.filter { !moving.contains($0.id) }
        lineUp = Array(lineUp[...index]) + episodes + rest
        requeue()
    }

    /// Gives the speaker the new order. One that was paused stays paused.
    private func requeue() {
        guard castingTo != nil, started else { return }
        let was = isPlaying
        sendQueueToSpeaker(startAt: position())
        if !was {
            remote?.pause()
            isPlaying = false
        }
    }

    /// Nothing is on: the first one waits for play and the others come after it.
    private func wait(with episodes: [PodcastEpisode]) {
        index = lineUp.count
        lineUp += episodes
        started = false
        time = 0
        duration = episodes.first?.duration ?? 0
    }

    func contains(_ episode: PodcastEpisode) -> Bool { isCurrent(episode) || isQueued(episode) }

    /// Plays this one right now. Up Next stays as it was and carries on after it.
    /// Tapping the one already on just keeps it going, so a second tap never starts it over.
    func playNow(_ episode: PodcastEpisode) {
        if isCurrent(episode) {
            if !started { start(at: index) } else if !isPlaying { play() }
            return
        }
        repeats = false
        let ahead = lineUp.indices.dropFirst(index + 1).first { lineUp[$0].id == episode.id }
        if let at = ahead ?? lineUp.firstIndex(where: { $0.id == episode.id }) {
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

    /// Plays a story playlist from this one on, and stops after the last.
    func playList(_ episodes: [PodcastEpisode], from first: PodcastEpisode? = nil) {
        guard !episodes.isEmpty else { return }
        lineUp = episodes
        repeats = false
        failures = 0
        start(at: first.flatMap { first in episodes.firstIndex { $0.id == first.id } } ?? 0)
    }

    /// Takes episodes out of Up Next (offsets count from its first one).
    func removeUpNext(at offsets: IndexSet) {
        let base = index + 1
        lineUp.remove(atOffsets: IndexSet(offsets.map { $0 + base }))
        requeue()
    }

    /// Changes Up Next's order (offsets count from its first one).
    func moveUpNext(from source: IndexSet, to destination: Int) {
        let base = index + 1
        lineUp.move(fromOffsets: IndexSet(source.map { $0 + base }), toOffset: destination + base)
        requeue()
    }

    func clear() { stop() }

    /// Takes away the one that's on. The next one moves up, and plays if this one was playing.
    func removeCurrent() {
        guard current != nil else { return }
        let going = isPlaying
        lineUp.remove(at: index)
        if index >= lineUp.count, repeats, !lineUp.isEmpty { index = 0 }
        if current != nil, going { return start(at: index) }
        local.replaceCurrentItem(with: nil)
        if castingTo != nil, started { remote?.stop() }
        (isPlaying, isLoading, started, time) = (false, false, false, 0)
        duration = current?.duration ?? 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        // Nothing left to play: the queue is empty.
        if current == nil { (lineUp, index, repeats) = ([], 0, false) }
    }

    // MARK: Controls

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard current != nil else { return }
        if !started { start(at: index); return }
        MusicDeck.shared.putAway()
        if let remote, castingTo != nil { remote.play() } else {
            activateAudio()
            local.play()
        }
        isPlaying = true
        updateNowPlaying()
    }

    func pause() {
        if let remote, castingTo != nil { remote.pause() } else { local.pause() }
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
        defer { time = seconds }
        if let remote, castingTo != nil {
            let options = GCKMediaSeekOptions()
            options.interval = seconds
            remote.seek(with: options)
            return
        }
        local.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
    }

    func stop() {
        local.replaceCurrentItem(with: nil)
        if castingTo != nil { remote?.stop() }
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
        MusicDeck.shared.putAway()
        index = newIndex
        started = true
        time = 0
        duration = lineUp[newIndex].duration ?? 0
        if castingTo != nil {
            sendQueueToSpeaker(startAt: 0)
        } else if let url = URL(string: lineUp[newIndex].audioURL) {
            activateAudio()
            let item = AVPlayerItem(url: url)
            watch(item)
            local.replaceCurrentItem(with: item)
            local.play()
            isLoading = true
        }
        isPlaying = true
        updateNowPlaying()
    }

    /// One that's gone from the internet doesn't end the night: the next one plays. Three in a row means
    /// there's no internet, and then it stops trying.
    private func watch(_ item: AVPlayerItem) {
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in
                guard let self, item === self.local.currentItem else { return }
                if status == .readyToPlay { self.failures = 0 }
                guard status == .failed else { return }
                self.failures += 1
                if self.failures < 3, self.index + 1 < self.lineUp.count { self.start(at: self.index + 1) } else {
                    self.isPlaying = false
                    self.isLoading = false
                    self.failures = 0
                }
            }
        }
    }

    private func finishedOne() {
        if index + 1 < lineUp.count {
            start(at: index + 1)
        } else if repeats {
            start(at: 0)
        } else {
            // End of Up Next: nothing is on any more. They can tap any one to hear it again.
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

    // MARK: Google speakers

    private func castItem(_ episode: PodcastEpisode) -> GCKMediaQueueItem? {
        guard let url = URL(string: episode.audioURL) else { return nil }
        let metadata = GCKMediaMetadata(metadataType: .musicTrack)
        metadata.setString(episode.title, forKey: kGCKMetadataKeyTitle)
        metadata.setString(episode.showTitle, forKey: kGCKMetadataKeyArtist)
        if let art = episode.artwork.flatMap(URL.init) {
            metadata.addImage(GCKImage(url: art, width: 600, height: 600))
        }
        let info = GCKMediaInformationBuilder(contentURL: url)
        info.streamType = .buffered
        info.contentType = url.pathExtension.lowercased() == "m4a" ? "audio/mp4" : "audio/mpeg"
        info.metadata = metadata
        info.customData = ["episode": episode.id]
        let item = GCKMediaQueueItemBuilder()
        item.mediaInformation = info.build()
        item.autoplay = true
        return item.build()
    }

    /// Hands the line-up to the speaker, starting with the one playing now.
    private func sendQueueToSpeaker(startAt position: TimeInterval) {
        guard let remote else { return }
        // A speaker can't take hundreds at once. Forty from here on is a whole night.
        let long = lineUp.count > 40
        let items = (long ? Array(lineUp[min(index, lineUp.count - 1)...].prefix(40)) : lineUp).compactMap(castItem)
        guard !items.isEmpty else { return }
        let options = GCKMediaQueueLoadOptions()
        options.startIndex = long ? 0 : UInt(min(index, items.count - 1))
        options.playPosition = position
        options.repeatMode = repeats ? .all : .off
        remote.queueLoad(items, with: options)
        isPlaying = true
    }


    // MARK: Lock screen and headphone buttons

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

extension ListenPlayer: GCKSessionManagerListener, GCKRemoteMediaClientListener {
    nonisolated func sessionManager(_ manager: GCKSessionManager, didStart session: GCKCastSession) {
        MainActor.assumeIsolated { speakerConnected(session) }
    }

    nonisolated func sessionManager(_ manager: GCKSessionManager, didResumeCastSession session: GCKCastSession) {
        MainActor.assumeIsolated { speakerConnected(session) }
    }

    nonisolated func sessionManager(_ manager: GCKSessionManager, didEnd session: GCKCastSession, withError error: Error?) {
        MainActor.assumeIsolated { speakerDisconnected() }
    }

    nonisolated func remoteMediaClient(_ client: GCKRemoteMediaClient, didUpdate mediaStatus: GCKMediaStatus?) {
        MainActor.assumeIsolated { speakerUpdated(mediaStatus, client: client) }
    }

    private func speakerConnected(_ session: GCKCastSession) {
        castingTo = session.device.friendlyName ?? "Speaker"
        session.remoteMediaClient?.add(self)
        // Whatever was playing here moves over to the speaker, from the same spot.
        let wasPlaying = isPlaying
        local.pause()
        if started {
            sendQueueToSpeaker(startAt: time)
            if !wasPlaying { remote?.pause() }
        }
    }

    private func speakerDisconnected() {
        castingTo = nil
        isPlaying = false
        // Back on this device, paused at the same spot.
        isLoading = false
        if started, let current, let url = URL(string: current.audioURL) {
            local.replaceCurrentItem(with: AVPlayerItem(url: url))
            local.seek(to: CMTime(seconds: time, preferredTimescale: 600))
        }
        updateNowPlaying()
    }

    private func speakerUpdated(_ status: GCKMediaStatus?, client: GCKRemoteMediaClient) {
        guard let status, castingTo != nil else { return }
        isPlaying = status.playerState == .playing || status.playerState == .buffering || status.playerState == .loading
        isLoading = status.playerState == .buffering || status.playerState == .loading
        if let info = status.mediaInformation {
            if let id = (info.customData as? [String: Any])?["episode"] as? String,
               let at = lineUp.indices.dropFirst(index).first(where: { lineUp[$0].id == id }) ?? lineUp.firstIndex(where: { $0.id == id }) {
                index = at
            }
            if info.streamDuration.isFinite, info.streamDuration > 0 { duration = info.streamDuration }
        }
        time = client.approximateStreamPosition()
    }
}
