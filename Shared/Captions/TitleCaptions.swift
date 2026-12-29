import Foundation
import Observation

/// Keeps the captions of a movie or an episode right while it plays, for the grown-up players on the TV and the phone.
/// The player shows captions as always and says which; this checks them and hands back something better, or nothing.
@Observable
@MainActor
final class TitleCaptions {
    /// Lines worked out here, drawn by the app.
    private(set) var lines: [SubtitleCue] = []
    /// They come from the speech, not from a file.
    private(set) var made = false { didSet { if made != oldValue { sayMade() } } }
    /// A small "Made by Miru" over the first lines of captions made from the speech.
    private(set) var note: String?

    private func sayMade() {
        note = made ? PlexStream.made : nil
        guard made else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            self?.note = nil
        }
    }

    @ObservationIgnored private var tuner: CaptionTuner?
    @ObservationIgnored private var task: Task<Void, Never>?

    static let fileID = "miru-lines"
    /// How the lines are listed with the other captions. It only changes when its name does, so a menu that's open
    /// isn't redrawn with every new line.
    private(set) var file: ExternalSubtitle?
    var isChecking: Bool { task != nil }

    private func take(_ lines: [SubtitleCue], made: Bool) {
        (self.lines, self.made) = (lines, made)
        let now = ExternalSubtitle(id: Self.fileID, label: "English · " + (made ? PlexStream.made : PlexStream.linedUp), language: "eng", url: URL(string: "miru:lines")!)
        if file != now { file = now }
    }

    func stop() {
        task?.cancel()
        tuner?.stop()
        (task, tuner) = (nil, nil)
    }

    func clear() {
        stop()
        (lines, made, file) = ([], false, nil)
    }

    /// `chosen` is Plex's number for the captions that are showing, nil when there are none. `picked` when somebody chose them by hand.
    func check(_ item: PlexItem, streams: [PlexStream], chosen: Int?, picked: Bool, engine: PlayerEngine, session: Session,
               use: @escaping (PlexStream) -> Void, draw: @escaping () -> Void, delay: @escaping (PlexStream, Double) -> Void) {
        stop()
        guard SpeechEar.mayListen, let job = CaptionJob(item, streams: streams, api: session.api, chosen: chosen, picked: picked) else { return }
        // Pictures, foreign parts and other languages aren't in the job. They're left alone.
        if let chosen, !job.tracks.contains(where: { $0.id == chosen }) { return }
        let tuner = CaptionTuner(shelf: PlexCaptionShelf(reader: session.api, owner: session.subtitleFetcher))
        self.tuner = tuner
        task = Task { [weak self] in
            await tuner.run(job, player: LiveCaptions.player(engine)) { answer in
                guard let self, !Task.isCancelled else { return }
                switch answer {
                case .leave: break
                case .use(let id):
                    if let track = streams.first(where: { $0.id == id }) { use(track) }
                case .delay(let id, let seconds):
                    if let track = streams.first(where: { $0.id == id }) { delay(track, seconds) }
                case .draw(let lines, let made):
                    self.take(lines, made: made)
                    draw()
                }
            }
        }
    }
}
