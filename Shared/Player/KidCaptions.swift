import Foundation

/// The kids' players have no captions of their own. But some MKVs bring theirs along switched on, and mpv shows them.
/// When those run off and the title has a set that Miru lined up, the good ones show instead. Captions that are off
/// stay off.
@MainActor
enum KidCaptions {
    /// Miru's lined up track, when what's showing is an ordinary English one from inside the video.
    static func better(_ streams: [PlexStream], showing: [EngineTrack]) -> PlexStream? {
        guard let on = showing.first(where: { $0.kind == .subtitle && $0.selected }), !on.isExternal, !on.forced,
              on.language.map({ ["eng", "en", "english"].contains($0.lowercased()) }) ?? true,
              let best = Captions.bestFull(streams), best.byMiru else { return nil }
        return best
    }

    static func lineUp(_ item: PlexItem, in engine: PlayerEngine, api: PlexServerAPI) {
        guard engine is MPVPlayerEngine, Captions.bestFull(item.captionStreams)?.byMiru == true else { return }
        Task { [weak engine] in
            for _ in 0..<60 {
                try? await Task.sleep(for: .milliseconds(500))
                guard let engine, !engine.state.failed else { return }
                guard engine.state.tracksKnown else { continue }
                guard let track = better(item.captionStreams, showing: engine.state.tracks), let path = track.key, let url = api.mediaURL(path: path) else { return }
                _ = engine.addSubtitleFile(url: url, title: track.label, language: "eng")
                return
            }
        }
    }
}
