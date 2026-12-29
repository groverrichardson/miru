import AVFoundation
import Observation

/// The chore timer's music and sounds, with one button that quiets all of it. All of it was made for this app.
@Observable
@MainActor
final class ChoreSounds {
    static let shared = ChoreSounds()

    enum Music: String { case song = "chore-music", night = "chore-music-night" }
    enum Effect: String { case pop = "chore-pop", chime = "chore-chime", wiggle = "chore-wiggle", crack = "chore-crack", hatch = "chore-hatch" }

    /// true = the calm bedtime piece plays at bedtime. false = the usual song plays for every timer.
    static let calmBedtime = false
    static func music(bedtime: Bool) -> Music { calmBedtime && bedtime ? .night : .song }

    private static let key = "chore.muted"
    private(set) var muted = UserDefaults.standard.bool(forKey: key)

    @ObservationIgnored private var music: AVAudioPlayer?
    @ObservationIgnored private var playing: Music?
    @ObservationIgnored private var effects: [AVAudioPlayer] = []
    @ObservationIgnored private var back: Task<Void, Never>?
    private static let loudness: Float = 0.4

    func setMuted(_ on: Bool) {
        muted = on
        UserDefaults.standard.set(on, forKey: Self.key)
        if on {
            Speaker.shared.stop()
            effects = []
            music?.pause()
        } else if let playing {
            music == nil ? play(playing) : resume()
        }
    }

    func play(_ which: Music) {
        guard playing != which || music == nil else { return resume() }
        music?.stop()
        music = nil
        playing = which
        guard !muted, let url = Bundle.main.url(forResource: which.rawValue, withExtension: "m4a"), let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.numberOfLoops = -1
        player.volume = 0
        music = player
        resume()
    }

    private func resume() {
        guard !muted, let music else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        music.play()
        music.setVolume(Self.loudness, fadeDuration: 2)
    }

    /// Quieter while somebody talks.
    func duck() {
        music?.setVolume(0.1, fadeDuration: 0.3)
        back?.cancel()
        back = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            music?.setVolume(Self.loudness, fadeDuration: 2)
        }
    }

    func play(_ effect: Effect) {
        guard !muted, let url = Bundle.main.url(forResource: effect.rawValue, withExtension: "caf"), let player = try? AVAudioPlayer(contentsOf: url) else { return }
        effects.removeAll { !$0.isPlaying }
        player.volume = 0.7
        effects.append(player)
        player.play()
    }

    func stop() {
        back?.cancel()
        music?.stop()
        music = nil
        playing = nil
        effects = []
    }
}
