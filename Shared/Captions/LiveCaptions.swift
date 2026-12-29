import Foundation
import Observation

/// Captions for Live TV, on the TV and the phone: what the title has shows at once, then it's checked against what
/// is being said and lined up. The next show is checked while this one plays.
@Observable
@MainActor
final class LiveCaptions {
    /// Lines the app draws over the picture. Empty when the player draws them itself.
    private(set) var cues: [SubtitleCue] = []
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

    @ObservationIgnored private var streams: [String: [PlexStream]] = [:]
    @ObservationIgnored private var tuner: CaptionTuner?
    @ObservationIgnored private var ahead: (key: String, tuner: CaptionTuner, task: Task<Void, Never>)?

    func stop() {
        tuner?.stop()
        ahead?.task.cancel()
        ahead = nil
    }

    /// Called again for every new piece, player and press of Captions. The task it runs in ends when the next one starts.
    func apply(on: Bool, segment: LiveSegment?, engine: PlayerEngine?, session: Session) async {
        tuner?.stop()
        (cues, made) = ([], false)
        guard let engine, let segment else { return }
        engine.setSubtitleDelay(0)
        guard on, segment.kind == .program else {
            engine.subtitlesOff()
            return
        }
        let listens = SpeechEar.mayListen
        let tracks = await self.tracks(of: segment.item, fetch: !listens, session: session)
        guard !Task.isCancelled else { return }
        let best = Captions.bestFull(tracks) ?? (listens ? nil : Captions.best(tracks))
        guard listens, let job = CaptionJob(segment.item, streams: tracks, api: session.api, chosen: best?.id) else {
            if let best { await show(best, engine: engine, session: session) }
            return
        }
        // Checked already: straight to the answer, without the wrong ones first.
        let known = CaptionNotes.shared.answer(for: job)
        if let known, known != .leave, best?.byMiru != true { await take(known, tracks, engine, session) } else if let best { await show(best, engine: engine, session: session) }
        guard !Task.isCancelled else { return }
        let tuner = CaptionTuner(shelf: PlexCaptionShelf(reader: session.api, owner: session.subtitleFetcher))
        self.tuner = tuner
        await tuner.run(job, player: Self.player(engine)) { [weak self] answer in
            guard let self, !Task.isCancelled, answer != known else { return }
            Task { await self.take(answer, tracks, engine, session) }
        }
    }

    /// The show after this one. Once, a few minutes before it starts.
    func prepare(_ next: LiveSegment, engine: PlayerEngine, session: Session) {
        let key = next.item.ratingKey
        guard SpeechEar.mayListen, ahead?.key != key else { return }
        ahead?.task.cancel()
        let tuner = CaptionTuner(shelf: PlexCaptionShelf(reader: session.api, owner: session.subtitleFetcher))
        ahead = (key, tuner, Task {
            let tracks = await self.tracks(of: next.item, fetch: false, session: session)
            let best = Captions.bestFull(tracks)
            guard !Task.isCancelled, best?.byMiru != true,
                  let job = CaptionJob(next.item, streams: tracks, api: session.api, chosen: best?.id) else { return }
            await tuner.prepare(job, player: Self.player(engine))
        })
    }

    static func player(_ engine: PlayerEngine) -> CaptionTuner.Player {
        CaptionTuner.Player(time: { [weak engine] in engine?.state.time ?? 0 },
                            steady: { [weak engine] in engine.map { !$0.state.isBuffering && !$0.state.failed && $0.state.time > 0 } ?? false })
    }

    private func take(_ answer: CaptionAnswer, _ tracks: [PlexStream], _ engine: PlayerEngine, _ session: Session) async {
        switch answer {
        case .leave: break
        case .use(let id):
            if let track = tracks.first(where: { $0.id == id }) { await show(track, engine: engine, session: session) }
        case .delay(let id, let seconds):
            guard engine.canDelaySubtitles, let track = tracks.first(where: { $0.id == id }) else { return }
            await show(track, engine: engine, session: session)
            engine.setSubtitleDelay(seconds)
        case .draw(let lines, let made):
            engine.subtitlesOff()
            (cues, self.made) = (lines, made)
        }
    }

    /// The title's caption tracks, looked up once. With `fetch`, Plex gets some online when there are none.
    private func tracks(of item: PlexItem, fetch: Bool, session: Session) async -> [PlexStream] {
        let key = item.ratingKey
        if let known = streams[key] { return known }
        // Caption files Plex downloaded only show up in the owner's view of the title.
        var found = await Captions.ownerStreams(ratingKey: key, owner: session.subtitleFetcher) ?? []
        if found.isEmpty { found = (try? await session.api.details(ratingKey: key))?.item.captionStreams ?? [] }
        if fetch, Captions.best(found) == nil, let fetcher = session.subtitleFetcher {
            let fetched = await Captions.fetch(ratingKey: key, using: fetcher, reader: session.api)
            if !fetched.isEmpty { found = fetched }
        }
        if !Task.isCancelled, !found.isEmpty { streams[key] = found }
        return found
    }

    private func show(_ track: PlexStream, engine: PlayerEngine, session: Session) async {
        (cues, made) = ([], track.isMade)
        if let path = track.key, let url = session.api.mediaURL(path: path) {
            if engine.addSubtitleFile(url: url, title: track.label, language: track.languageCode) { return }
            guard let data = try? await URLSession.shared.data(from: url).0, !Task.isCancelled else { return }
            engine.subtitlesOff()
            cues = SubtitleParser.parse(String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "")
            return
        }
        // Inside the file: wait for the player to list its tracks, then pick the same one.
        for _ in 0..<40 {
            let subtitles = engine.state.tracks.filter { $0.kind == .subtitle && !$0.isExternal }
            // mpv numbers tracks like Plex does; Apple's player doesn't, so fall back to the language.
            let english = subtitles.filter { ["eng", "en", "english"].contains(($0.language ?? "").lowercased()) }
            if let match = subtitles.first(where: { $0.fileIndex != nil && $0.fileIndex == track.index }) ?? english.first ?? (subtitles.count == 1 ? subtitles.first : nil) {
                engine.select(match)
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
        }
    }
}
